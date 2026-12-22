import Foundation

// 独立运行：cat VoiceAgent/CloseCrab/HeadGestureDetector.swift Tests/HeadGestureDetectorTests.swift | xcrun swift -
// （本测试只用纯逻辑部分，不依赖 CoreMotion / UIKit）

private var passed = 0
private var failed = 0

private func check(_ cond: Bool, _ msg: String, line: Int = #line) {
    if cond {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL [L\(line)]: \(msg)\n", stderr)
    }
}

/// 生成一段正弦半波往返轨迹（约 25 Hz，每帧 0.04s）。
private func makeSwing(
    axis: HeadGestureKind,
    startTime: TimeInterval,
    duration: Double,
    amplitude: Double,
    otherAxisAmplitude: Double = 0.0,
    steps: Int = 16
) -> [HeadGestureSample] {
    var out: [HeadGestureSample] = []
    let dt = duration / Double(steps)
    for i in 0 ... steps {
        let t = startTime + Double(i) * dt
        let u = Double(i) / Double(steps) // 0 -> 1
        // 完整往返：angle(u) = A * sin(pi * u), rate(u) = A * (pi / duration) * cos(pi * u)
        // u=0 -> angle=0, rate=+peak; u=0.5 -> angle=A, rate=0; u=1.0 -> angle=0, rate=-peak
        // 再补两帧静止让回摆 settle
        let angle = amplitude * sin(.pi * u)
        let rate = amplitude * (.pi / duration) * cos(.pi * u)
        let otherAngle = otherAxisAmplitude * sin(.pi * u)
        let otherRate = otherAxisAmplitude * (.pi / duration) * cos(.pi * u)
        if axis == .nod {
            out.append(HeadGestureSample(
                timestamp: t, pitch: angle, yaw: otherAngle, rotX: rate, rotY: 0, rotZ: otherRate
            ))
        } else {
            out.append(HeadGestureSample(
                timestamp: t, pitch: otherAngle, yaw: angle, rotX: otherRate, rotY: 0, rotZ: rate
            ))
        }
    }
    // 末尾补 2 帧回稳（角速度归零）
    let tEnd = startTime + duration
    out.append(HeadGestureSample(timestamp: tEnd + 0.04, pitch: 0, yaw: 0, rotX: 0, rotY: 0, rotZ: 0))
    out.append(HeadGestureSample(timestamp: tEnd + 0.08, pitch: 0, yaw: 0, rotX: 0, rotY: 0, rotZ: 0))
    return out
}

private func feed(_ c: inout HeadGestureClassifier, _ samples: [HeadGestureSample]) -> [HeadGestureEvent] {
    samples.compactMap { c.process($0) }
}

// 1. 标准点头识别：0.40s，摆幅 0.35 rad（峰值角速度 ~2.75 rad/s）
do {
    var c = HeadGestureClassifier()
    let events = feed(&c, makeSwing(axis: .nod, startTime: 1.0, duration: 0.40, amplitude: 0.35))
    check(events.count == 1, "标准点头应识别 1 次，实际 \(events.count)")
    check(events.first?.kind == .nod, "类型应为 nod")
    check((events.first?.peakRateRadPerSec ?? 0) >= 2.5, "峰值角速度应 >= 2.5 rad/s")
    check((events.first?.durationMs ?? 0) >= 300 && (events.first?.durationMs ?? 0) <= 500, "时长应在 300..500ms")
}

// 2. 标准摇头识别：0.40s，摆幅 0.42 rad（峰值角速度 ~3.30 rad/s）
do {
    var c = HeadGestureClassifier()
    let events = feed(&c, makeSwing(axis: .shake, startTime: 1.0, duration: 0.40, amplitude: 0.42))
    check(events.count == 1, "标准摇头应识别 1 次，实际 \(events.count)")
    check(events.first?.kind == .shake, "类型应为 shake")
    check((events.first?.peakRateRadPerSec ?? 0) >= 3.0, "摇头峰值应 >= 3.0 rad/s")
}

// 3. 单程转头不回转：不应误报
do {
    var c = HeadGestureClassifier()
    var samples: [HeadGestureSample] = []
    for i in 0 ... 20 {
        let t = 1.0 + Double(i) * 0.04
        let u = min(1.0, Double(i) / 8.0)
        let yaw = 0.5 * sin(0.5 * .pi * u)
        let rotZ = i < 8 ? 3.2 * cos(0.5 * .pi * u) : 0.0
        samples.append(HeadGestureSample(timestamp: t, pitch: 0, yaw: yaw, rotX: 0, rotY: 0, rotZ: rotZ))
    }
    let events = feed(&c, samples)
    check(events.isEmpty, "单程转头不回转不应触发，实际 \(events)")
}

// 4. 慢低头看手机再抬头（1.6s 超出 maxGestureDurationSec=0.85s）：不应误报
do {
    var c = HeadGestureClassifier()
    let events = feed(&c, makeSwing(axis: .nod, startTime: 1.0, duration: 1.60, amplitude: 0.60, steps: 40))
    check(events.isEmpty, "慢低头再抬头不应误报，实际 \(events)")
}

// 5. 说话轻晃（幅度和角速度低于保守阈值）：1 分钟模拟 0 误报
do {
    var c = HeadGestureClassifier()
    var events: [HeadGestureEvent] = []
    for i in 0 ..< 1500 { // 60s @ 25Hz
        let t = Double(i) * 0.04
        let pitch = 0.09 * sin(2.5 * t)
        let rotX = 0.09 * 2.5 * cos(2.5 * t) // 峰值 0.225 rad/s
        let yaw = 0.12 * sin(1.9 * t)
        let rotZ = 0.12 * 1.9 * cos(1.9 * t) // 峰值 0.228 rad/s
        if let e = c.process(HeadGestureSample(timestamp: t, pitch: pitch, yaw: yaw, rotX: rotX, rotY: 0, rotZ: rotZ)) {
            events.append(e)
        }
    }
    check(events.isEmpty, "60 秒说话轻晃不应误报，实际 \(events.count)")
}

// 6. 极短瞬态冲击（碰耳机，0.06s）：不应误报
do {
    var c = HeadGestureClassifier()
    let events = feed(&c, makeSwing(axis: .nod, startTime: 1.0, duration: 0.06, amplitude: 0.25, steps: 4))
    check(events.isEmpty, "极短瞬态毛刺不应误报，实际 \(events)")
}

// 7. 斜向双轴同时大幅晃动（不满足主轴优势比 1.6）：不应误报
do {
    var c = HeadGestureClassifier()
    let events = feed(&c, makeSwing(axis: .nod, startTime: 1.0, duration: 0.40, amplitude: 0.40, otherAxisAmplitude: 0.35))
    check(events.isEmpty, "双轴等幅斜向晃动不应误报，实际 \(events)")
}

// 8. 冷却期（0.90s）内连续两次点头只报 1 次；过冷却期后再点能再次识别
do {
    var c = HeadGestureClassifier()
    let e1 = feed(&c, makeSwing(axis: .nod, startTime: 1.0, duration: 0.36, amplitude: 0.35))
    let e2 = feed(&c, makeSwing(axis: .nod, startTime: 1.6, duration: 0.36, amplitude: 0.35)) // 在冷却期内
    let e3 = feed(&c, makeSwing(axis: .nod, startTime: 3.0, duration: 0.36, amplitude: 0.35)) // 过冷却期
    check(e1.count == 1, "第 1 次点头应触发")
    check(e2.isEmpty, "冷却期内第 2 次点头不应重复触发，实际 \(e2)")
    check(e3.count == 1, "冷却期后第 3 次点头应触发")
}

// 9. 后台采样窗口统计（有样本与零样本）
do {
    var w = HeadGestureTelemetryWindow(stateLabel: "普通后台", locked: true, startWall: 100.0)
    let empty = w.snapshot(wallNow: 110.0)
    check(empty.sampleCount == 0 && empty.hz == 0 && empty.maxGapMs == 0, "零样本统计应全为 0")

    w.reset(stateLabel: "语音常开(耳机静音模式)", locked: true, startWall: 200.0)
    for i in 0 ..< 250 {
        w.recordSample(wallNow: 200.0 + Double(i) * 0.04)
    }
    let s = w.snapshot(wallNow: 210.0)
    check(s.sampleCount == 250, "样本数应为 250，实际 \(s.sampleCount)")
    check(abs(s.hz - 25.0) < 0.1, "采样率应约 25Hz，实际 \(s.hz)")
    check(s.maxGapMs == 40, "最大间隔应为 40ms，实际 \(s.maxGapMs)")
}

print("HeadGestureDetectorTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
