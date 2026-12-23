import Foundation

// 独立运行：cat VoiceAgent/CloseCrab/HeadGestureDetector.swift Tests/HeadGestureDetectorTests.swift | xcrun swift -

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

private func deg(_ d: Double) -> Double { d * .pi / 180.0 }

private func feed(_ c: inout HeadGestureClassifier, _ samples: [HeadGestureSample]) -> (events: [HeadGestureEvent], rejections: [HeadGestureRejection]) {
    var evs: [HeadGestureEvent] = []
    var rejs: [HeadGestureRejection] = []
    for s in samples {
        let r = c.process(s)
        evs.append(contentsOf: r.events)
        rejs.append(contentsOf: r.rejections)
    }
    return (evs, rejs)
}

/// 生成 50Hz 静止基线初始化帧。
private func prime(_ c: inout HeadGestureClassifier, at t0: Double = 0.0, pitch: Double = -0.5, yaw: Double = 2.8, roll: Double = 0.0) {
    for i in 0 ..< 5 {
        _ = c.process(HeadGestureSample(timestamp: t0 + Double(i) * 0.02, pitch: pitch, yaw: yaw, roll: roll, rotX: 0, rotY: 0, rotZ: 0))
    }
}

/// 生成一次低头再回位的点头轨迹（50Hz）。
private func makeNod(
    startTime: Double,
    duration: Double,
    amplitude: Double,
    basePitch: Double = -0.5,
    baseYaw: Double = 2.8,
    yawCoupling: Double = 0.0,
    returnEndRatio: Double = 0.1
) -> [HeadGestureSample] {
    var out: [HeadGestureSample] = []
    let steps = max(8, Int((duration / 0.02).rounded()))
    for i in 0 ... steps {
        let u = Double(i) / Double(steps)
        let t = startTime + u * duration
        // 低头：负向 sin 半波，末尾停在 returnEndRatio * amplitude
        let shape: Double
        let dShape: Double
        if u <= 0.5 {
            shape = -amplitude * sin(.pi * u)
            dShape = -amplitude * (.pi / duration) * cos(.pi * u)
        } else {
            let v = (u - 0.5) * 2.0 // 0 -> 1
            let span = amplitude * (1.0 - returnEndRatio)
            shape = -amplitude + span * (0.5 - 0.5 * cos(.pi * v))
            dShape = span * 0.5 * .pi * sin(.pi * v) / (duration * 0.5)
        }
        let dy = yawCoupling * sin(.pi * u)
        let rz = yawCoupling * (.pi / duration) * cos(.pi * u)
        out.append(HeadGestureSample(
            timestamp: t, pitch: basePitch + shape, yaw: baseYaw + dy, roll: 0,
            rotX: dShape, rotY: 0, rotZ: rz
        ))
    }
    return out
}

/// 生成摇头轨迹：halfCycles = 2 表示扭头看一眼再回（仅 1 次反向）；halfCycles = 3 表示左→右→左（2 次反向）。
private func makeShake(
    startTime: Double,
    duration: Double,
    amplitude: Double,
    halfCycles: Int,
    basePitch: Double = -0.5,
    baseYaw: Double = 2.8,
    pitchCoupling: Double = 0.0,
    settleSec: Double = 0.20
) -> [HeadGestureSample] {
    var out: [HeadGestureSample] = []
    let steps = max(12, Int((duration / 0.02).rounded()))
    let omega = Double(halfCycles) * .pi / duration
    for i in 0 ... steps {
        let t = startTime + Double(i) * (duration / Double(steps))
        let dt = t - startTime
        let dy = amplitude * sin(omega * dt)
        let rz = amplitude * omega * cos(omega * dt)
        let dp = pitchCoupling * sin(omega * dt)
        let rx = pitchCoupling * omega * cos(omega * dt)
        out.append(HeadGestureSample(
            timestamp: t, pitch: basePitch + dp, yaw: baseYaw + dy, roll: 0,
            rotX: rx, rotY: 0, rotZ: rz
        ))
    }
    let settleSteps = Int((settleSec / 0.02).rounded())
    let tEnd = startTime + duration
    if settleSteps > 0 {
        for i in 1 ... settleSteps {
            out.append(HeadGestureSample(
                timestamp: tEnd + Double(i) * 0.02, pitch: basePitch, yaw: baseYaw, roll: 0,
                rotX: 0, rotY: 0, rotZ: 0
            ))
        }
    }
    return out
}

// 1. 常规点头 + 45% 回位完成（允许回到 35% 即触发）
do {
    var c = HeadGestureClassifier()
    prime(&c)
    let r = feed(&c, makeNod(startTime: 1.0, duration: 0.50, amplitude: 0.35, returnEndRatio: 0.35))
    check(r.events.count == 1 && r.events[0].kind == .nod, "常规点头回到 35% 应识别 1 次，实际 \(r.events)")
    check(r.events.first?.detail == "常规", "常规点头应标 常规")
}

// 2. 慢点头兜底（在 1.32s 回到 45%，落在 1.2..1.5s）应触发，超过 1.5s 未回位应记超时被拒
do {
    var c = HeadGestureClassifier()
    prime(&c)
    // 总轨迹 1.75s，在约 1.32s 处回到 45% → 触发慢点头兜底
    let ok = feed(&c, makeNod(startTime: 1.0, duration: 1.75, amplitude: 0.90, returnEndRatio: 0.1))
    check(ok.events.count == 1 && ok.events[0].kind == .nod, "慢点头兜底应识别，实际 \(ok.events) / \(ok.rejections)")
    check(ok.events.first?.detail == "慢点头兜底", "慢点头应标 慢点头兜底，实际 \(ok.events.first?.detail ?? "nil")")

    var c2 = HeadGestureClassifier()
    prime(&c2)
    // 总轨迹 2.40s，到 1.5s 时仍未回到 45% → 超时被拒
    let bad = feed(&c2, makeNod(startTime: 1.0, duration: 2.40, amplitude: 0.90, returnEndRatio: 0.1))
    check(bad.events.isEmpty, "2.40s 超时不应触发")
    check(bad.rejections.contains { $0.candidate == .nod && $0.reason == .timeout }, "超时应记录被拒原因=超时")
}

// 3. 摇头：至少 2 次反向才触发；扭头看一眼再回（半波：+→- 仅 1 次反向）被拒「反向次数不够」
do {
    var c = HeadGestureClassifier()
    prime(&c)
    let oneGlance = feed(&c, makeShake(startTime: 1.0, duration: 0.45, amplitude: 0.45, halfCycles: 1))
    check(oneGlance.events.isEmpty, "扭头看一眼再回（仅 1 次反向）不应触发摇头，实际 \(oneGlance.events)")
    check(oneGlance.rejections.contains { $0.candidate == .shake && $0.reason == .insufficientReversals },
          "单次扭头应记被拒原因=反向次数不够，实际 \(oneGlance.rejections)")

    var c2 = HeadGestureClassifier()
    prime(&c2)
    let realShake = feed(&c2, makeShake(startTime: 1.0, duration: 0.55, amplitude: 0.40, halfCycles: 2))
    check(realShake.events.count == 1 && realShake.events[0].kind == .shake, "左→右→左（2 次反向）应识别摇头，实际 \(realShake.events) / \(realShake.rejections)")
    check((realShake.events.first?.reversals ?? 0) >= 2, "反向次数应 >= 2")
}

// 4. 0.9s 内连续摇头合并成一次
do {
    var c = HeadGestureClassifier()
    prime(&c)
    let first = feed(&c, makeShake(startTime: 1.0, duration: 0.55, amplitude: 0.40, halfCycles: 2, settleSec: 0.22))
    check(first.events.count == 1, "第一次摇头应触发，实际 \(first.events) / \(first.rejections)")
    let t1 = first.events.first?.timestamp ?? 1.7
    // 触发后 0.25s（仍在 0.9s 合并窗内）继续摇头：应被合并吞掉，不拆成第二次
    let cont = feed(&c, makeShake(startTime: t1 + 0.25, duration: 0.45, amplitude: 0.40, halfCycles: 2, settleSec: 0.20))
    check(cont.events.isEmpty, "0.9s 内连续摇头应合并成一次，实际 \(cont.events)")
}

// 5. 主轴优势比 1.25（幅度比 1.4 放行，1.05 拒为「主轴优势不够」）
do {
    var c = HeadGestureClassifier()
    prime(&c)
    let pass = feed(&c, makeShake(startTime: 1.0, duration: 0.60, amplitude: 0.42, halfCycles: 3, pitchCoupling: 0.30))
    check(pass.events.count == 1 && pass.events[0].kind == .shake, "幅度比 1.40 >= 1.25 应放行，实际 \(pass.events) / \(pass.rejections)")

    var c2 = HeadGestureClassifier()
    prime(&c2)
    let rej = feed(&c2, makeShake(startTime: 1.0, duration: 0.60, amplitude: 0.42, halfCycles: 3, pitchCoupling: 0.40))
    check(rej.events.isEmpty, "幅度比 1.05 < 1.25 不应触发")
    check(rej.rejections.contains { $0.candidate == .shake && $0.reason == .lowDominance },
          "幅度比不足应记被拒原因=主轴优势不够，实际 \(rej.rejections)")
}

// 6. 冷却 0.5s + 静止 0.3s 后才重新武装
do {
    var c = HeadGestureClassifier()
    prime(&c)
    let e1 = feed(&c, makeNod(startTime: 1.0, duration: 0.40, amplitude: 0.35))
    check(e1.events.count == 1, "第 1 次点头应触发")
    let t1 = e1.events[0].timestamp

    // 冷却期内（+0.20s）：被拒「冷却中」
    let inCooldown = feed(&c, makeNod(startTime: t1 + 0.05, duration: 0.30, amplitude: 0.35))
    check(inCooldown.events.isEmpty, "冷却期内不应触发")
    check(inCooldown.rejections.contains { $0.reason == .cooldown }, "冷却期内应记 冷却中，实际 \(inCooldown.rejections)")

    // 过冷却期（+0.55s），但期间一直在大幅晃动（rotX=0.65 >= 0.45 相对静止阈值），未静止满 0.3s → 被拒「未静止」
    var jitter: [HeadGestureSample] = []
    for i in 1 ... 30 {
        let t = t1 + 0.40 + Double(i) * 0.02
        jitter.append(HeadGestureSample(timestamp: t, pitch: -0.5, yaw: 2.8, roll: 0, rotX: 0.65, rotY: 0, rotZ: 0))
    }
    _ = feed(&c, jitter)
    let notStill = feed(&c, makeNod(startTime: t1 + 1.05, duration: 0.40, amplitude: 0.35))
    check(notStill.events.isEmpty, "未静止满 0.3s 不应重新武装触发")
    check(notStill.rejections.contains { $0.reason == .notStill }, "未静止应记 未静止，实际 \(notStill.rejections)")

    // 自然微晃/静止满 0.36s（rotX=0.22 < 0.45, rotZ=0.25 < 0.56）后再点头 → 相对静止重武装成功触发
    var still: [HeadGestureSample] = []
    for i in 1 ... 20 {
        let t = t1 + 1.50 + Double(i) * 0.02
        still.append(HeadGestureSample(timestamp: t, pitch: -0.5, yaw: 2.8, roll: 0, rotX: 0.22, rotY: 0, rotZ: 0.25))
    }
    _ = feed(&c, still)
    let armedAgain = feed(&c, makeNod(startTime: t1 + 2.00, duration: 0.40, amplitude: 0.35))
    check(armedAgain.events.count == 1 && armedAgain.events[0].kind == .nod, "相对静止满 0.3s 后应重新武装成功，实际 \(armedAgain.events) / \(armedAgain.rejections)")
}

// 7. 野值丢弃（|Δpitch| > 60° 或 |Δyaw| > 90°）
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0.0, yaw: 0.0)
    let r = c.process(HeadGestureSample(timestamp: 1.0, pitch: deg(65), yaw: 0, roll: 0, rotX: 3.0, rotY: 0, rotZ: 0))
    check(r.events.isEmpty, "pitch > 60° 野值不应触发")
    check(r.rejections.contains { $0.reason == .outlier }, "pitch > 60° 应记 野值")

    let r2 = c.process(HeadGestureSample(timestamp: 2.0, pitch: 0, yaw: deg(95), roll: 0, rotX: 0, rotY: 0, rotZ: 3.0))
    check(r2.events.isEmpty, "yaw > 90° 野值不应触发")
    check(r2.rejections.contains { $0.reason == .outlier }, "yaw > 90° 应记 野值")
}

// 8. 左右歪头 tiltLeft / tiltRight（>=20° 保持 >=350ms + 10° 迟滞退出 + 副轴 <12°）
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    var samples: [HeadGestureSample] = []
    // 左歪 24° 持续 0.44s（22 帧）
    for i in 0 ... 22 {
        samples.append(HeadGestureSample(timestamp: 1.0 + Double(i) * 0.02, pitch: deg(3), yaw: deg(2), roll: -deg(24), rotX: 0, rotY: -1.0, rotZ: 0))
    }
    // 仍在 15°（高于 10° 退出迟滞）再保持 0.44s：不应重复触发
    for i in 1 ... 22 {
        samples.append(HeadGestureSample(timestamp: 1.44 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: -deg(22), rotX: 0, rotY: 0, rotZ: 0))
    }
    let r = feed(&c, samples)
    check(r.events.count == 1 && r.events[0].kind == .tiltLeft, "左歪 24° 保持 440ms 应仅触发 1 次 tiltLeft（迟滞防连发），实际 \(r.events)")

    // 回正到 5° 并静止 0.9s 后右歪 25° 保持 0.44s → 触发 tiltRight
    var s2: [HeadGestureSample] = []
    for i in 0 ..< 45 {
        s2.append(HeadGestureSample(timestamp: 2.0 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: deg(4), rotX: 0, rotY: 0, rotZ: 0))
    }
    for i in 0 ... 22 {
        s2.append(HeadGestureSample(timestamp: 3.0 + Double(i) * 0.02, pitch: deg(2), yaw: deg(2), roll: deg(25), rotX: 0, rotY: 1.0, rotZ: 0))
    }
    let r2 = feed(&c, s2)
    check(r2.events.count == 1 && r2.events[0].kind == .tiltRight, "回正并重武装后右歪应触发 tiltRight，实际 \(r2.events) / \(r2.rejections)")

    // 歪头期间 yaw 偏 15° (>12°) → 作废记 主轴优势不够
    var c3 = HeadGestureClassifier()
    prime(&c3, pitch: 0, yaw: 0, roll: 0)
    var s3: [HeadGestureSample] = []
    for i in 0 ... 10 {
        s3.append(HeadGestureSample(timestamp: 1.0 + Double(i) * 0.02, pitch: 0, yaw: deg(15), roll: deg(24), rotX: 0, rotY: 1.0, rotZ: 0))
    }
    let r3 = feed(&c3, s3)
    check(r3.events.isEmpty && r3.rejections.contains { $0.candidate == .tiltRight && $0.reason == .lowDominance },
          "歪头带 15° yaw 应被拒为 主轴优势不够，实际 \(r3.rejections)")
}

// 9. 抬下巴再放回 chinUp（抬起 >=15° 停留 0.25-1.8s，0.8s 内回落至 45% 以内，yaw<=11° roll<=15°）
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    var samples: [HeadGestureSample] = []
    // 抬起到 +20° 并保持 0.50s
    for i in 0 ... 25 {
        samples.append(HeadGestureSample(timestamp: 1.0 + Double(i) * 0.02, pitch: deg(20), yaw: deg(3), roll: deg(2), rotX: 0.5, rotY: 0, rotZ: 0))
    }
    // 0.30s 内平滑放回 5°（<= 20° * 45% = 9°）
    for i in 1 ... 15 {
        let p = deg(20) * (1.0 - Double(i) / 15.0)
        samples.append(HeadGestureSample(timestamp: 1.50 + Double(i) * 0.02, pitch: p, yaw: deg(2), roll: deg(2), rotX: -1.0, rotY: 0, rotZ: 0))
    }
    let r = feed(&c, samples)
    check(r.events.count == 1 && r.events[0].kind == .chinUp, "抬下巴 20° 停 0.5s 后 0.3s 放回应触发 chinUp，实际 \(r.events) / \(r.rejections)")

    // 抬下巴期间 yaw 偏 14° (>11°) → 作废
    var c2 = HeadGestureClassifier()
    prime(&c2, pitch: 0, yaw: 0, roll: 0)
    var s2: [HeadGestureSample] = []
    for i in 0 ... 10 {
        s2.append(HeadGestureSample(timestamp: 1.0 + Double(i) * 0.02, pitch: deg(19), yaw: deg(14), roll: 0, rotX: 0.4, rotY: 0, rotZ: 0))
    }
    let r2 = feed(&c2, s2)
    check(r2.events.isEmpty && r2.rejections.contains { $0.candidate == .chinUp && $0.reason == .lowDominance },
          "抬下巴带 14° yaw 应被拒为 主轴优势不够，实际 \(r2.rejections)")
}

// 10. 60 秒正常说话轻晃：0 误报
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    var events: [HeadGestureEvent] = []
    for i in 0 ..< 3000 { // 60s @ 50Hz
        let t = 1.0 + Double(i) * 0.02
        let pitch = deg(4.5) * sin(2.3 * t)
        let rotX = deg(4.5) * 2.3 * cos(2.3 * t)
        let yaw = deg(6.0) * sin(1.7 * t)
        let rotZ = deg(6.0) * 1.7 * cos(1.7 * t)
        let roll = deg(5.0) * sin(1.1 * t)
        let rotY = deg(5.0) * 1.1 * cos(1.1 * t)
        let r = c.process(HeadGestureSample(timestamp: t, pitch: pitch, yaw: yaw, roll: roll, rotX: rotX, rotY: rotY, rotZ: rotZ))
        events.append(contentsOf: r.events)
    }
    check(events.isEmpty, "60 秒正常说话晃动应 0 误报，实际 \(events.count): \(events)")
}

// 11. 10 秒 timestamp 采样率核对（50Hz = 20ms 中位 dt）
do {
    var audit = HeadGestureRateAudit(intervalSec: 10.0)
    var reports: [HeadGestureRateAudit.Report] = []
    for i in 0 ... 505 {
        let t = 100.0 + Double(i) * 0.02 + (i == 200 ? 0.005 : 0.0)
        if let rep = audit.record(timestamp: t) {
            reports.append(rep)
        }
    }
    check(reports.count == 1, "10.1s 应产出 1 份采样率核对报告，实际 \(reports.count)")
    check(abs((reports.first?.hz ?? 0) - 50.0) < 0.5, "50Hz 采样推算应约 50Hz，实际 \(reports.first?.hz ?? 0)")
    check(abs((reports.first?.medianDtMs ?? 0) - 20.0) < 0.5, "50Hz 中位 dt 应约 20ms，实际 \(reports.first?.medianDtMs ?? 0)")
    check((reports.first?.maxDtMs ?? 0) >= 24.5, "最大 dt 应反映 25ms 抖动，实际 \(reports.first?.maxDtMs ?? 0)")
}

// 12. 头部手势回答：语音播完后开始 10s 武装，nod 发 opts[0] + optl[0]，发一次立即解除（绝不发二次）
do {
    var armer = HeadGestureAnswerArmer()
    let playing = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "要继续部署吗？", opts: ["好的，继续部署", "先等等别部署"], optl: ["继续部署", "先等等"],
        logID: "log-1", voicePlaying: true, holdingToTalk: false
    )
    let a1 = armer.reconcile(rooms: [playing], now: 100.0)
    if case .waitingVoiceEnd = armer.phase {
        check(true, "语音播放中应进入等待播完")
    } else {
        check(false, "语音播放中应进入 waitingVoiceEnd，实际 \(armer.phase)")
    }
    // 播语音期间点头不触发
    let midNod = armer.handleGesture(.nod, now: 103.0)
    check(midNod.isEmpty, "语音未播完前点头不应触发发送，实际 \(midNod)")
    check(!a1.isEmpty, "待武装应输出日志")

    // 语音在 t=108.0 播完 → 持续武装（无超时上限）
    let doneVoice = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "要继续部署吗？", opts: ["好的，继续部署", "先等等别部署"], optl: ["继续部署", "先等等"],
        logID: "log-1", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [doneVoice], now: 108.0)
    check(armer.isArmed && armer.nextExpiry == nil, "播完后应持续武装且无超时，实际 \(armer.phase)")

    // 歪头、抬下巴在武装期间也绝不触发
    check(armer.handleGesture(.tiltLeft, now: 110.0).isEmpty, "tiltLeft 不应触发回答")
    check(armer.handleGesture(.tiltRight, now: 110.5).isEmpty, "tiltRight 不应触发回答")
    check(armer.handleGesture(.chinUp, now: 111.0).isEmpty, "chinUp 不应触发回答")

    // 过 120 秒后点头仍能触发 opts[0] / optl[0]，并立刻解除武装
    let fire = armer.handleGesture(.nod, now: 228.0)
    check(fire.contains(.send(room: "jarvis", gesture: .nod, text: "好的，继续部署", label: "继续部署")),
          "nod 应发 opts[0] 和 optl[0]，实际 \(fire)")
    check(armer.phase == .idle, "发完一次应立即解除武装")

    // 再次点头不会发第二次；同一 wait 也不再重新武装
    check(armer.handleGesture(.nod, now: 229.0).isEmpty, "解除武装后再点头不应发送")
    _ = armer.reconcile(rooms: [doneVoice], now: 229.5)
    check(armer.phase == .idle, "同一个 wait 已回答后不应重新武装")
}

// 13. 头部手势回答：无语音立即持续武装，长时间后 shake 仍发 opts[1] + optl[1]；发一次即解除
do {
    var armer = HeadGestureAnswerArmer()
    let silent = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "要合并 PR 吗？", opts: ["合并", "暂不合并"], optl: ["合并", "不合并"],
        logID: "log-2", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [silent], now: 200.0)
    check(armer.isArmed && armer.nextExpiry == nil, "无语音时应立即持续武装")
    // 过 600 秒仍保持武装，shake 正常发送
    _ = armer.reconcile(rooms: [silent], now: 800.0)
    check(armer.isArmed, "持续武装 600 秒后不应超时解除")
    let fire = armer.handleGesture(.shake, now: 805.0)
    check(fire.contains(.send(room: "jarvis", gesture: .shake, text: "暂不合并", label: "不合并")),
          "shake 应发 opts[1] 和 optl[1]，实际 \(fire)")
    check(armer.phase == .idle, "shake 发送后应立即解除武装")
}

// 14. 头部手势回答：用户操作 / 按住说话 / wait 清掉 / 新一轮开始 / opts 不足 2 个均解除或不武装
do {
    // opts 只有 1 个：不武装
    var armer = HeadGestureAnswerArmer()
    let oneOpt = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "确认？", opts: ["确认"], optl: ["确认"],
        logID: "log-4", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [oneOpt], now: 400.0)
    check(armer.phase == .idle, "opts < 2 不应武装")

    // 用户点击/打字 → 解除且消费
    let twoOpts = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "选哪个？", opts: ["方案A", "方案B"], optl: ["A", "B"],
        logID: "log-5", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [twoOpts], now: 410.0)
    check(armer.isArmed, "应进入武装")
    let userDisarm = armer.disarmForUserAction(room: "jarvis", reason: "打字发送")
    check(armer.phase == .idle && !userDisarm.isEmpty, "用户打字应立刻解除武装")
    _ = armer.reconcile(rooms: [twoOpts], now: 411.0)
    check(armer.phase == .idle, "用户打字消费后同一问题不应再武装")

    // 说话后选项卡仍在（未清 wait）→ 松手后自动恢复武装，照样能手势回答（Chris 08:17 规则 1）
    let twoOptsPtt = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "继续吗？", opts: ["继续", "算了"], optl: ["继续", "算了"],
        logID: "log-5b", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [twoOptsPtt], now: 420.0)
    let holding = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "继续吗？", opts: ["继续", "算了"], optl: ["继续", "算了"],
        logID: "log-5b", voicePlaying: false, holdingToTalk: true
    )
    _ = armer.reconcile(rooms: [holding], now: 421.0)
    check(armer.phase == .idle, "按住说话期间应暂时避让")
    _ = armer.reconcile(rooms: [twoOptsPtt], now: 425.0)
    check(armer.isArmed, "说话结束选项卡仍在应恢复武装，实际 \(armer.phase)")
    let fireAfterTalk = armer.handleGesture(.nod, now: 426.0)
    check(fireAfterTalk.contains(.send(room: "jarvis", gesture: .nod, text: "继续", label: "继续")),
          "说话后选项卡仍在应照样能手势回答，实际 \(fireAfterTalk)")
    // 同一个 waitKey 手势发过一次后不再重复武装
    _ = armer.reconcile(rooms: [twoOptsPtt], now: 427.0)
    check(armer.phase == .idle, "同一 waitKey 手势发过一次后不应再武装")

    // wait 清掉 → 解除
    let twoOpts2 = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "要重启吗？", opts: ["重启", "先不"], optl: ["重启", "先不"],
        logID: "log-6", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [twoOpts2], now: 430.0)
    let cleared = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "", opts: [], optl: [],
        logID: "log-6", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [cleared], now: 432.0)
    check(armer.phase == .idle, "wait 清掉应立刻解除武装")

    // 新一轮开始（logID 变化）→ 解除
    let twoOpts3 = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "发飞书吗？", opts: ["发", "不发"], optl: ["发", "不发"],
        logID: "log-7", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [twoOpts3], now: 440.0)
    let newRound = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: true,
        wait: "", opts: [], optl: [],
        logID: "log-8", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [newRound], now: 442.0)
    check(armer.phase == .idle, "新一轮开始应立刻解除武装")
}

// 15. 耳机断开暂停武装（不消费），重戴后继续持续武装并正常响应
do {
    var armer = HeadGestureAnswerArmer()
    let playing = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "明天视觉塔先做哪个？", opts: ["先讲第六节", "先改讲义"], optl: ["讲第六节", "改讲义"],
        logID: "log-9", voicePlaying: true, holdingToTalk: false
    )
    let idleWait = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "明天视觉塔先做哪个？", opts: ["先讲第六节", "先改讲义"], optl: ["讲第六节", "改讲义"],
        logID: "log-9", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [playing], headphoneConnected: true, now: 500.0)
    // 语音播完前摘下耳机 → 暂停不消费
    _ = armer.reconcile(rooms: [idleWait], headphoneConnected: false, now: 510.0)
    check(armer.phase == .idle, "耳机未连时播完应暂停武装，实际 \(armer.phase)")

    // 重新戴上耳机，继续武装
    _ = armer.reconcile(rooms: [idleWait], headphoneConnected: true, now: 10510.0)
    check(armer.isArmed && armer.nextExpiry == nil, "重戴耳机应恢复持续武装，实际 \(armer.phase)")

    // 武装中再次摘下再戴上：仍然暂停不消费、重戴继续
    _ = armer.reconcile(rooms: [idleWait], headphoneConnected: false, now: 10520.0)
    check(armer.phase == .idle, "武装中摘下耳机应暂停")
    _ = armer.reconcile(rooms: [idleWait], headphoneConnected: true, now: 11000.0)
    check(armer.isArmed, "再次重戴应恢复武装")
    let fire = armer.handleGesture(.nod, now: 11200.0)
    check(fire.contains(.send(room: "jarvis", gesture: .nod, text: "先讲第六节", label: "讲第六节")),
          "重戴恢复武装后点头应发 opts[0]，实际 \(fire)")
}

// 16. 换姿势/转身 >95° 不锁死基线、不刷静止被拒，且原地 nod 不被静态偏角误杀为「主轴优势不够」
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: -0.45, yaw: 0.0, roll: 0.0)
    // 1.5s 内平滑抬头 25° + 转身 105°
    var turn: [HeadGestureSample] = []
    for i in 1 ... 75 {
        let u = Double(i) / 75.0
        let t = 0.2 + Double(i) * 0.02
        turn.append(HeadGestureSample(
            timestamp: t,
            pitch: -0.45 + deg(25) * u,
            yaw: deg(105) * u,
            roll: 0,
            rotX: deg(25) / 1.5,
            rotY: 0,
            rotZ: deg(105) / 1.5
        ))
    }
    let turnRes = feed(&c, turn)
    check(!turnRes.rejections.contains { $0.reason == .outlier }, "平滑转身 105° 不应误判为野值")

    // 静止 1.2s，不应刷 shake 反向次数不够
    var calm: [HeadGestureSample] = []
    for i in 1 ... 60 {
        calm.append(HeadGestureSample(
            timestamp: 1.7 + Double(i) * 0.02,
            pitch: -0.45 + deg(25), yaw: deg(105), roll: 0,
            rotX: 0, rotY: 0, rotZ: 0
        ))
    }
    let calmRes = feed(&c, calm)
    check(!calmRes.rejections.contains { $0.timestamp >= 2.0 && $0.candidate == .shake && $0.reason == .insufficientReversals },
          "静止偏角不应刷 shake 反向次数不够，实际 \(calmRes.rejections)")

    // 在新姿势下做一次 nod：应直接识别，不被旧基线 yaw 偏角误杀
    let nodRes = feed(&c, makeNod(startTime: 3.0, duration: 0.45, amplitude: 0.35, basePitch: -0.45 + deg(25), baseYaw: deg(105)))
    check(nodRes.events.count == 1 && nodRes.events[0].kind == .nod,
          "转身 105° 后新姿势点头应正常识别，实际 \(nodRes.events) / \(nodRes.rejections)")
}

// 17. 纯日志 chinUp 不锁死随后的 nod（修复 01:49:49 实测问题）
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    var seq: [HeadGestureSample] = []
    for i in 0 ... 16 {
        seq.append(HeadGestureSample(timestamp: 1.0 + Double(i) * 0.02, pitch: deg(20), yaw: 0, roll: 0, rotX: 0.5, rotY: 0, rotZ: 0))
    }
    for i in 1 ... 8 {
        let p = deg(20) * (1.0 - Double(i) / 8.0)
        seq.append(HeadGestureSample(timestamp: 1.32 + Double(i) * 0.02, pitch: p, yaw: 0, roll: 0, rotX: -1.0, rotY: 0, rotZ: 0))
    }
    let r1 = feed(&c, seq)
    check(r1.events.contains { $0.kind == .chinUp }, "应先识别 chinUp，实际 \(r1.events)")
    // 0.12s 后立刻做一次 nod：不应被 chinUp 的冷却锁死
    let r2 = feed(&c, makeNod(startTime: 1.60, duration: 0.40, amplitude: 0.35, basePitch: 0, baseYaw: 0))
    check(r2.events.count == 1 && r2.events[0].kind == .nod,
          "chinUp 后 0.12s 的 nod 不应被冷却/未静止拦掉，实际 \(r2.events) / \(r2.rejections)")
}

// 18. 连续猛烈摇头（4 次反向、持续 1.6s）应提前/正常识别，不再因未停稳拖到超时作废（复现 01:53:21）
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    let continuousShake = feed(&c, makeShake(startTime: 1.0, duration: 1.60, amplitude: 0.70, halfCycles: 5, basePitch: 0, baseYaw: 0, settleSec: 0.0))
    check(continuousShake.events.count == 1 && continuousShake.events[0].kind == .shake,
          "连续 4+ 次反向大力摇头应立刻识别 1 次 shake（且后续由 0.9s 合并窗吞掉），实际 \(continuousShake.events) / \(continuousShake.rejections)")
}

// 19. 利落小幅点头（amp=0.15 rad, peak>=1.6 rad/s）第一下即认出；回中稍缓的摇头（尾段 1.0 rad/s）也数够 rev=2
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    let crispNod = feed(&c, makeNod(startTime: 1.0, duration: 0.24, amplitude: 0.15, basePitch: 0, baseYaw: 0))
    check(crispNod.events.count == 1 && crispNod.events[0].kind == .nod,
          "利落小幅点头(0.15rad)应第一下识别，实际 \(crispNod.events) / \(crispNod.rejections)")

    // 衰减摇头：首摆 +2.5rad/s、反摆 -2.2rad/s、回中摆 +1.05rad/s（落在 0.90..1.20 区间）
    var c2 = HeadGestureClassifier()
    prime(&c2, pitch: 0, yaw: 0, roll: 0)
    var s: [HeadGestureSample] = []
    var y = 0.0
    for i in 0 ... 45 {
        let t = 1.0 + Double(i) * 0.02
        let rz: Double
        if i < 10 { rz = 2.5 * sin(.pi * Double(i) / 10.0) }
        else if i < 22 { rz = -2.2 * sin(.pi * Double(i - 10) / 12.0) }
        else if i < 32 { rz = 1.05 * sin(.pi * Double(i - 22) / 10.0) }
        else { rz = 0.0 }
        y += rz * 0.02
        s.append(HeadGestureSample(timestamp: t, pitch: 0, yaw: y, roll: 0, rotX: 0, rotY: 0, rotZ: rz))
    }
    let decelShake = feed(&c2, s)
    check(decelShake.events.count == 1 && decelShake.events[0].kind == .shake,
          "回中略缓的摇头(尾段 1.05 rad/s)应数够 2 次反向并第一下识别，实际 \(decelShake.events) / \(decelShake.rejections)")
}

// 20. 走路微晃场景下连续点头与摇头均能正常重武装并识别（相对静止阈值 28% + 2.0s 兜底）
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    let first = feed(&c, makeNod(startTime: 1.0, duration: 0.35, amplitude: 0.25, basePitch: 0, baseYaw: 0))
    check(first.events.count == 1 && first.events[0].kind == .nod, "走路中第 1 次点头应识别")
    let t1 = first.events[0].timestamp
    // 走路自然微晃 0.65s（rotX=0.25 < 0.45, rotZ=0.30 < 0.56：在相对静止阈值内，远不必等 2.0s）
    var walk1: [HeadGestureSample] = []
    for i in 1 ... 33 {
        let t = t1 + Double(i) * 0.02
        walk1.append(HeadGestureSample(
            timestamp: t,
            pitch: deg(2) * sin(4 * t),
            yaw: deg(3) * sin(3 * t),
            roll: 0,
            rotX: 0.25 * cos(4 * t),
            rotY: 0,
            rotZ: 0.30 * cos(3 * t)
        ))
    }
    _ = feed(&c, walk1)
    let secondNod = feed(&c, makeNod(startTime: t1 + 0.72, duration: 0.35, amplitude: 0.25, basePitch: 0, baseYaw: 0))
    check(secondNod.events.count == 1 && secondNod.events[0].kind == .nod,
          "走路微晃 0.72s 后第 2 次点头应立刻重武装识别，实际 \(secondNod.events) / \(secondNod.rejections)")

    let t2 = secondNod.events.first?.timestamp ?? (t1 + 1.1)
    var walk2: [HeadGestureSample] = []
    for i in 1 ... 33 {
        let t = t2 + Double(i) * 0.02
        walk2.append(HeadGestureSample(
            timestamp: t,
            pitch: deg(2) * sin(4 * t),
            yaw: deg(3) * sin(3 * t),
            roll: 0,
            rotX: 0.25 * cos(4 * t),
            rotY: 0,
            rotZ: 0.30 * cos(3 * t)
        ))
    }
    _ = feed(&c, walk2)
    let thenShake = feed(&c, makeShake(startTime: t2 + 0.72, duration: 0.55, amplitude: 0.40, halfCycles: 2, basePitch: 0, baseYaw: 0))
    check(thenShake.events.count == 1 && thenShake.events[0].kind == .shake,
          "走路微晃 0.72s 后紧接摇头应立刻识别，实际 \(thenShake.events) / \(thenShake.rejections)")

    // 即使剧烈晃动（> 相对静止阈值）超过 2.0s，maxRearmWaitSec 兜底也能恢复武装
    let t3 = thenShake.events.first?.timestamp ?? (t2 + 1.4)
    var rough: [HeadGestureSample] = []
    for i in 1 ... 105 {
        rough.append(HeadGestureSample(timestamp: t3 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0.70, rotY: 0, rotZ: 0.70))
    }
    _ = feed(&c, rough)
    let afterRough = feed(&c, makeNod(startTime: t3 + 2.20, duration: 0.35, amplitude: 0.25, basePitch: 0, baseYaw: 0))
    check(afterRough.events.count == 1 && afterRough.events[0].kind == .nod,
          "剧烈晃动超 2.0s 后兜底重武装应识别 nod，实际 \(afterRough.events) / \(afterRough.rejections)")
}

print("HeadGestureDetectorTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
