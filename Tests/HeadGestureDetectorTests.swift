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

/// 生成摆头（印度式点头，roll 轴）轨迹：halfCycles = 1 表示单次歪头再回（1 次反向）；halfCycles = 2 表示左歪→右歪→左歪（2 次反向）。
private func makeWobble(
    startTime: Double,
    duration: Double,
    amplitude: Double,
    halfCycles: Int,
    basePitch: Double = 0.0,
    baseYaw: Double = 0.0,
    baseRoll: Double = 0.0,
    pitchCoupling: Double = 0.0,
    yawCoupling: Double = 0.0,
    settleSec: Double = 0.20
) -> [HeadGestureSample] {
    var out: [HeadGestureSample] = []
    let steps = max(12, Int((duration / 0.02).rounded()))
    let omega = Double(halfCycles) * .pi / duration
    for i in 0 ... steps {
        let t = startTime + Double(i) * (duration / Double(steps))
        let dt = t - startTime
        let dr = amplitude * sin(omega * dt)
        let ry = amplitude * omega * cos(omega * dt)
        let dp = pitchCoupling * sin(omega * dt)
        let rx = pitchCoupling * omega * cos(omega * dt)
        let dy = yawCoupling * sin(omega * dt)
        let rz = yawCoupling * omega * cos(omega * dt)
        out.append(HeadGestureSample(
            timestamp: t, pitch: basePitch + dp, yaw: baseYaw + dy, roll: baseRoll + dr,
            rotX: rx, rotY: ry, rotZ: rz
        ))
    }
    let settleSteps = Int((settleSec / 0.02).rounded())
    let tEnd = startTime + duration
    if settleSteps > 0 {
        for i in 1 ... settleSteps {
            out.append(HeadGestureSample(
                timestamp: tEnd + Double(i) * 0.02, pitch: basePitch, yaw: baseYaw, roll: baseRoll,
                rotX: 0, rotY: 0, rotZ: 0
            ))
        }
    }
    return out
}

// 1. 常规点头 + 45% 回位完成（允许回到 35% 即触发）
do {
    var c = HeadGestureClassifier(config: .singleMode)
    prime(&c)
    let r = feed(&c, makeNod(startTime: 1.0, duration: 0.50, amplitude: 0.35, returnEndRatio: 0.35))
    check(r.events.count == 1 && r.events[0].kind == .nod, "常规点头回到 35% 应识别 1 次，实际 \(r.events)")
    check(r.events.first?.detail.hasPrefix("常规") == true, "常规点头应标 常规")
}

// 2. 慢点头兜底（在约 1.06s 回到 45%，落在 0.95..1.20s）应触发，超过 1.20s 未回位应记超时被拒
do {
    var c = HeadGestureClassifier(config: .singleMode)
    prime(&c)
    // 总轨迹 1.40s，在约 1.06s 处回到 45% → 触发慢点头兜底
    let ok = feed(&c, makeNod(startTime: 1.0, duration: 1.40, amplitude: 0.70, returnEndRatio: 0.1))
    check(ok.events.count == 1 && ok.events[0].kind == .nod, "慢点头兜底应识别，实际 \(ok.events) / \(ok.rejections)")
    check(ok.events.first?.detail.hasPrefix("慢点头兜底") == true, "慢点头应标 慢点头兜底，实际 \(ok.events.first?.detail ?? "nil")")

    var c2 = HeadGestureClassifier(config: .singleMode)
    prime(&c2)
    // 总轨迹 2.00s，到 1.20s 时仍未回到 45% → 超时被拒（过滤说话/看屏慢漂移）
    let bad = feed(&c2, makeNod(startTime: 1.0, duration: 2.00, amplitude: 0.70, returnEndRatio: 0.1))
    check(bad.events.isEmpty, "2.00s 超时不应触发")
    check(bad.rejections.contains { $0.candidate == .nod && $0.reason == .timeout }, "超时应记录被拒原因=超时")
}

// 3. 摇头：至少 2 次反向才触发；扭头看一眼再回（半波：+→- 仅 1 次反向）被拒「反向次数不够」
do {
    var c = HeadGestureClassifier(config: .singleMode)
    prime(&c)
    let oneGlance = feed(&c, makeShake(startTime: 1.0, duration: 0.45, amplitude: 0.45, halfCycles: 1))
    check(oneGlance.events.isEmpty, "扭头看一眼再回（仅 1 次反向）不应触发摇头，实际 \(oneGlance.events)")
    check(oneGlance.rejections.contains { $0.candidate == .shake && $0.reason == .insufficientReversals },
          "单次扭头应记被拒原因=反向次数不够，实际 \(oneGlance.rejections)")

    var c2 = HeadGestureClassifier(config: .singleMode)
    prime(&c2)
    let realShake = feed(&c2, makeShake(startTime: 1.0, duration: 0.55, amplitude: 0.40, halfCycles: 2))
    check(realShake.events.count == 1 && realShake.events[0].kind == .shake, "左→右→左（2 次反向）应识别摇头，实际 \(realShake.events) / \(realShake.rejections)")
    check((realShake.events.first?.reversals ?? 0) >= 2, "反向次数应 >= 2")
}

// 4. 0.9s 内连续摇头合并成一次
do {
    var c = HeadGestureClassifier(config: .singleMode)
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
    var c = HeadGestureClassifier(config: .singleMode)
    prime(&c)
    let pass = feed(&c, makeShake(startTime: 1.0, duration: 0.60, amplitude: 0.42, halfCycles: 3, pitchCoupling: 0.30))
    check(pass.events.count == 1 && pass.events[0].kind == .shake, "幅度比 1.40 >= 1.25 应放行，实际 \(pass.events) / \(pass.rejections)")

    var c2 = HeadGestureClassifier(config: .singleMode)
    prime(&c2)
    let rej = feed(&c2, makeShake(startTime: 1.0, duration: 0.60, amplitude: 0.42, halfCycles: 3, pitchCoupling: 0.40))
    check(rej.events.isEmpty, "幅度比 1.05 < 1.25 不应触发")
    check(rej.rejections.contains { $0.candidate == .shake && $0.reason == .lowDominance },
          "幅度比不足应记被拒原因=主轴优势不够，实际 \(rej.rejections)")
}

// 6. 冷却 0.5s + 静止 0.3s 后才重新武装
do {
    var c = HeadGestureClassifier(config: .singleMode)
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
    var c = HeadGestureClassifier(config: .singleMode)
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
    var c = HeadGestureClassifier(config: .singleMode)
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
    var c3 = HeadGestureClassifier(config: .singleMode)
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
    var c = HeadGestureClassifier(config: .singleMode)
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
    var c2 = HeadGestureClassifier(config: .singleMode)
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
    var c = HeadGestureClassifier(config: .singleMode)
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

// 12. 头部手势回答：语音播放中有选项卡就立刻武装，nod 立即发 opts[0] + optl[0]，同 waitKey 只发一次
do {
    var armer = HeadGestureAnswerArmer()
    let playing = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "要继续部署吗？", opts: ["好的，继续部署", "先等等别部署"], optl: ["继续部署", "先等等"],
        logID: "log-1", voicePlaying: true, holdingToTalk: false
    )
    let a1 = armer.reconcile(rooms: [playing], now: 100.0)
    check(armer.isArmed && !a1.isEmpty, "语音播放中只要有选项卡应立刻武装，实际 \(armer.phase)")

    // 歪头、抬下巴绝不触发
    check(armer.handleGesture(.tiltLeft, now: 101.0).isEmpty, "tiltLeft 不应触发回答")
    check(armer.handleGesture(.tiltRight, now: 101.5).isEmpty, "tiltRight 不应触发回答")
    check(armer.handleGesture(.chinUp, now: 102.0).isEmpty, "chinUp 不应触发回答")

    // 语音仍在播放中：点头立即触发 opts[0] / optl[0]，并立刻解除武装
    let fire = armer.handleGesture(.nod, now: 103.0)
    check(fire.contains(.send(room: "jarvis", gesture: .nod, text: "好的，继续部署", label: "继续部署")),
          "语音播放中点头应立即发 opts[0] 和 optl[0]，实际 \(fire)")
    check(armer.phase == .idle, "发完一次应立即解除武装")

    // 再次点头不会发第二次；同一 waitKey 也不再重新武装
    check(armer.handleGesture(.nod, now: 104.0).isEmpty, "解除武装后再点头不应发送")
    _ = armer.reconcile(rooms: [playing], now: 105.0)
    check(armer.phase == .idle, "同一个 waitKey 已手势回答后不应重新武装")
}

// 13. 头部手势回答：无超时、长时间后 shake 仍发 opts[1] + optl[1]；没有选项卡时手势不做任何事
do {
    var armer = HeadGestureAnswerArmer()
    // 没有选项卡时 nod / shake 均不发
    check(armer.handleGesture(.nod, now: 190.0).isEmpty, "无选项卡时 nod 不应触发")
    check(armer.handleGesture(.shake, now: 191.0).isEmpty, "无选项卡时 shake 不应触发")

    let silent = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "要合并 PR 吗？", opts: ["合并", "暂不合并"], optl: ["合并", "不合并"],
        logID: "log-2", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [silent], now: 200.0)
    check(armer.isArmed, "有选项卡应立即武装")
    // 过 600 秒仍保持武装，shake 正常发送
    _ = armer.reconcile(rooms: [silent], now: 800.0)
    check(armer.isArmed, "无窗口限制，600 秒后仍应保持武装")
    let fire = armer.handleGesture(.shake, now: 805.0)
    check(fire.contains(.send(room: "jarvis", gesture: .shake, text: "暂不合并", label: "不合并")),
          "shake 应发 opts[1] 和 optl[1]，实际 \(fire)")
    check(armer.phase == .idle, "shake 发送后应立即解除武装")
}

// 14. 头部手势回答：说话后卡仍在照样可手势回答；wait 清掉 / 新一轮开始 / opts 不足 2 个均解除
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

// 15. 耳机断开暂停武装（不消费），重戴后继续武装并正常响应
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
    check(armer.isArmed, "语音播放中戴着耳机应直接武装")
    // 摘下耳机 → 暂停不消费
    _ = armer.reconcile(rooms: [idleWait], headphoneConnected: false, now: 510.0)
    check(armer.phase == .idle, "摘下耳机应暂停武装，实际 \(armer.phase)")

    // 重新戴上耳机，继续武装
    _ = armer.reconcile(rooms: [idleWait], headphoneConnected: true, now: 10510.0)
    check(armer.isArmed, "重戴耳机应恢复武装，实际 \(armer.phase)")

    let fire = armer.handleGesture(.nod, now: 10520.0)
    check(fire.contains(.send(room: "jarvis", gesture: .nod, text: "先讲第六节", label: "讲第六节")),
          "重戴恢复武装后点头应发 opts[0]，实际 \(fire)")
}

// 16. 换姿势/转身 >95° 不锁死基线、不刷静止被拒，且原地 nod 不被静态偏角误杀为「主轴优势不够」
do {
    var c = HeadGestureClassifier(config: .singleMode)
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
    var c = HeadGestureClassifier(config: .singleMode)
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
    var c = HeadGestureClassifier(config: .singleMode)
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    let continuousShake = feed(&c, makeShake(startTime: 1.0, duration: 1.60, amplitude: 0.70, halfCycles: 5, basePitch: 0, baseYaw: 0, settleSec: 0.0))
    check(continuousShake.events.count == 1 && continuousShake.events[0].kind == .shake,
          "连续 4+ 次反向大力摇头应立刻识别 1 次 shake（且后续由 0.9s 合并窗吞掉），实际 \(continuousShake.events) / \(continuousShake.rejections)")
}

// 19. 利落小幅点头（amp=0.15 rad, peak>=1.6 rad/s）第一下即认出；回中稍缓的摇头（尾段 1.0 rad/s）也数够 rev=2
do {
    var c = HeadGestureClassifier(config: .singleMode)
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    let crispNod = feed(&c, makeNod(startTime: 1.0, duration: 0.24, amplitude: 0.15, basePitch: 0, baseYaw: 0))
    check(crispNod.events.count == 1 && crispNod.events[0].kind == .nod,
          "利落小幅点头(0.15rad)应第一下识别，实际 \(crispNod.events) / \(crispNod.rejections)")

    // 衰减摇头：首摆 +2.5rad/s、反摆 -2.2rad/s、回中摆 +1.05rad/s（落在 0.90..1.20 区间）
    var c2 = HeadGestureClassifier(config: .singleMode)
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
    var c = HeadGestureClassifier(config: .singleMode)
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

// 21. 轻幅小点头（amp=0.10 rad, peak≈1.43 rad/s, dur=0.22s）与轻幅摇头（amp=0.18 rad, rev>=2）第一下即识别；慢漂移 1.4s 仍被拦截
do {
    var c1 = HeadGestureClassifier(config: .singleMode)
    prime(&c1, pitch: 0, yaw: 0, roll: 0)
    let gentleNod = feed(&c1, makeNod(startTime: 1.0, duration: 0.22, amplitude: 0.10, basePitch: 0, baseYaw: 0))
    check(gentleNod.events.count == 1 && gentleNod.events[0].kind == .nod,
          "轻幅小点头(0.10rad/0.22s)应第一下识别，实际 \(gentleNod.events) / \(gentleNod.rejections)")

    var c2 = HeadGestureClassifier(config: .singleMode)
    prime(&c2, pitch: 0, yaw: 0, roll: 0)
    let gentleShake = feed(&c2, makeShake(startTime: 1.0, duration: 0.85, amplitude: 0.18, halfCycles: 3, basePitch: 0, baseYaw: 0))
    check(gentleShake.events.count == 1 && gentleShake.events[0].kind == .shake,
          "轻幅 3 半周摇头(0.18rad)应第一下识别，实际 \(gentleShake.events) / \(gentleShake.rejections)")

    var c3 = HeadGestureClassifier(config: .singleMode)
    prime(&c3, pitch: 0, yaw: 0, roll: 0)
    // 模拟 19:05:48 慢低头漂移：幅小且耗时长（1.8s 才回正，到 1.20s 仍未回位）
    let slowDrift = feed(&c3, makeNod(startTime: 1.0, duration: 1.90, amplitude: 0.12, basePitch: 0, baseYaw: 0))
    check(slowDrift.events.isEmpty, "慢低头漂移(1.9s)不应误触发 nod，实际 \(slowDrift.events)")
}

// 22. 手势选择提示音 WAV 合成校验（左/中/右三音均 <=0.30s、格式有效且波形两两不同）
do {
    let nodWav = HeadGestureEarconRules.makeWAV(for: .nod)
    let wobbleWav = HeadGestureEarconRules.makeWAV(for: .wobble)
    let shakeWav = HeadGestureEarconRules.makeWAV(for: .shake)
    check(nodWav != nil && wobbleWav != nil && shakeWav != nil, "nod / wobble / shake 都应生成提示音 WAV")
    check(HeadGestureEarconRules.makeWAV(for: .tiltLeft) == nil, "非选择手势不应生成提示音")
    check(
        HeadGestureEarconRules.nodDurationSec <= 0.30
            && HeadGestureEarconRules.wobbleDurationSec <= 0.30
            && HeadGestureEarconRules.shakeDurationSec <= 0.30,
        "左中右提示音时长都必须 <= 0.30s"
    )
    if let n = nodWav, let w = wobbleWav, let s = shakeWav {
        check(String(data: n.prefix(4), encoding: .ascii) == "RIFF", "nod WAV 头部应为 RIFF")
        check(String(data: n.subdata(in: 8 ..< 12), encoding: .ascii) == "WAVE", "nod WAV 格式应为 WAVE")
        check(String(data: w.prefix(4), encoding: .ascii) == "RIFF", "wobble WAV 头部应为 RIFF")
        check(String(data: w.subdata(in: 8 ..< 12), encoding: .ascii) == "WAVE", "wobble WAV 格式应为 WAVE")
        check(String(data: s.prefix(4), encoding: .ascii) == "RIFF", "shake WAV 头部应为 RIFF")
        check(n != s && w != n && w != s, "左/中/右三个提示音波形必须两两不同")
        // 核对非静音且采样数与时长一致
        let expectedNodBytes = 44 + Int((HeadGestureEarconRules.nodDurationSec * Double(HeadGestureEarconRules.sampleRate)).rounded()) * 2
        let expectedWobbleBytes = 44 + Int((HeadGestureEarconRules.wobbleDurationSec * Double(HeadGestureEarconRules.sampleRate)).rounded()) * 2
        let expectedShakeBytes = 44 + Int((HeadGestureEarconRules.shakeDurationSec * Double(HeadGestureEarconRules.sampleRate)).rounded()) * 2
        check(n.count == expectedNodBytes, "nod WAV 字节数不符：\(n.count) vs \(expectedNodBytes)")
        check(w.count == expectedWobbleBytes, "wobble WAV 字节数不符：\(w.count) vs \(expectedWobbleBytes)")
        check(s.count == expectedShakeBytes, "shake WAV 字节数不符：\(s.count) vs \(expectedShakeBytes)")
        let hasSignal = n.dropFirst(44).contains { $0 != 0 }
            && w.dropFirst(44).contains { $0 != 0 }
            && s.dropFirst(44).contains { $0 != 0 }
        check(hasSignal, "提示音 PCM 不能全静音")
    }
}

// 23. 摇头开头带出小幅 pitch 耦合时，nod 不得抢跑吞掉正在进行的 shake；纯轻点头仍第一下即认
do {
    var c = HeadGestureClassifier(config: .singleMode)
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    // 构造 0.65s 的摇头，前 0.22s 同时耦合了一个 0.12rad/1.5rad/s 的快速 pitch 抖动
    var samples: [HeadGestureSample] = []
    let dur = 0.66
    let steps = 33
    let omega = 3.0 * .pi / dur
    for i in 0 ... steps {
        let t = 1.0 + Double(i) * 0.02
        let dt = t - 1.0
        let yaw = 0.30 * sin(omega * dt)
        let rz = 0.30 * omega * cos(omega * dt)
        var pitch = 0.0
        var rx = 0.0
        if dt <= 0.22 {
            let u = dt / 0.22
            pitch = -0.12 * sin(.pi * u)
            rx = -0.12 * (.pi / 0.22) * cos(.pi * u)
        }
        samples.append(HeadGestureSample(timestamp: t, pitch: pitch, yaw: yaw, roll: 0, rotX: rx, rotY: 0, rotZ: rz))
    }
    for i in 1 ... 10 {
        samples.append(HeadGestureSample(timestamp: 1.66 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    let res = feed(&c, samples)
    check(res.events.count == 1 && res.events[0].kind == .shake,
          "摇头开头带 pitch 耦合应识别为 shake 而非抢跑成 nod，实际 \(res.events) / \(res.rejections)")
}

// 24. 默认重复/一次半模式：单次点头不触发（记 single_nod），轻幅下-上-下（3 段 / 2 次反向，amp=0.07rad，无需回中位）立刻触发 nod
do {
    var c = HeadGestureClassifier() // 默认 requireDoubleGesture = true
    check(c.config.requireDoubleGesture == true, "默认应开启重复手势模式")
    prime(&c, pitch: 0, yaw: 0, roll: 0)

    // 单次点头（0 -> down -> 0，仅 1 次反向），随后静止超 1.2s → 不触发，记 single_nod
    var single = makeNod(startTime: 1.0, duration: 0.25, amplitude: 0.10, basePitch: 0, baseYaw: 0)
    for i in 1 ... 70 {
        single.append(HeadGestureSample(timestamp: 1.25 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    let rSingle = feed(&c, single)
    check(rSingle.events.isEmpty, "重复模式下单次点头不应触发，实际 \(rSingle.events)")
    check(rSingle.rejections.contains { $0.candidate == .nod && $0.reason == .singleNod },
          "单次点头应记录 single_nod 候选日志，实际 \(rSingle.rejections)")

    // 一次半轻幅点头（下-上-下，3 段 / 2 次反向，幅度仅 0.07 rad ≈ 4°，peak≈1.0 rad/s）→ 立刻触发 1 次 nod
    var c2 = HeadGestureClassifier()
    prime(&c2, pitch: 0, yaw: 0, roll: 0)
    var oneHalfNod: [HeadGestureSample] = []
    let dur = 0.56
    let steps = 28
    let omega = 2.5 * .pi / dur
    for i in 0 ... steps {
        let t = 1.0 + Double(i) * 0.02
        let dt = t - 1.0
        let dp = -0.07 * sin(omega * dt)
        let rx = -0.07 * omega * cos(omega * dt)
        oneHalfNod.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0))
    }
    let rHalf = feed(&c2, oneHalfNod)
    check(rHalf.events.count == 1 && rHalf.events[0].kind == .nod,
          "轻幅一次半点头(下-上-下, 0.07rad)应立刻触发 nod，实际 \(rHalf.events) / \(rHalf.rejections)")
    check((rHalf.events.first?.reversals ?? 0) >= 2, "一次半点头反向次数应 >= 2")

    // 停顿超过 0.22s 的「下-上，停一下(0.35s)，再下」不得触发（中间停顿清零重来）
    var c3 = HeadGestureClassifier()
    prime(&c3, pitch: 0, yaw: 0, roll: 0)
    var pausedNod = makeNod(startTime: 1.0, duration: 0.22, amplitude: 0.12, basePitch: 0, baseYaw: 0)
    for i in 1 ... 18 { // 0.36s 静止停顿（> 0.22s）
        pausedNod.append(HeadGestureSample(timestamp: 1.22 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    // 停顿后再低一下头（仅单段）
    for i in 1 ... 10 {
        let u = Double(i) / 10.0
        pausedNod.append(HeadGestureSample(timestamp: 1.58 + Double(i) * 0.02, pitch: -0.12 * sin(0.5 * .pi * u), yaw: 0, roll: 0, rotX: -0.12 * (0.5 * .pi / 0.20) * cos(0.5 * .pi * u), rotY: 0, rotZ: 0))
    }
    let rPausedNod = feed(&c3, pausedNod)
    check(rPausedNod.events.isEmpty, "下-上后停顿 0.36s 再下不应触发 nod，实际 \(rPausedNod.events)")
}

// 25. 重复模式：连续一次半轻幅摇头（左-右-左，0.14rad）立刻触发；「左-右，停 0.36s，再左」与慢速转脖子均不触发
do {
    var c1 = HeadGestureClassifier()
    prime(&c1, pitch: 0, yaw: 0, roll: 0)
    var glance = makeShake(startTime: 1.0, duration: 0.40, amplitude: 0.30, halfCycles: 1, basePitch: 0, baseYaw: 0, settleSec: 0)
    for i in 1 ... 25 { // 0.50s 停顿（> 0.22s）
        glance.append(HeadGestureSample(timestamp: 1.40 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    let rGlance = feed(&c1, glance)
    check(rGlance.events.isEmpty, "扭头看一眼再回(仅 1 次反向)不应触发 shake，实际 \(rGlance.events)")
    check(rGlance.rejections.contains { $0.candidate == .shake && $0.reason == .singleShake },
          "单次扭头应记 single_shake，实际 \(rGlance.rejections)")

    var c2 = HeadGestureClassifier()
    prime(&c2, pitch: 0, yaw: 0, roll: 0)
    // 连续轻幅左-右-左（halfCycles=2 → 2 次反向，幅度 0.14 rad ≈ 8°，peak≈1.25 rad/s）→ 立刻触发 shake
    let gentleShake = feed(&c2, makeShake(startTime: 1.0, duration: 0.70, amplitude: 0.14, halfCycles: 2, basePitch: 0, baseYaw: 0, settleSec: 0.10))
    check(gentleShake.events.count == 1 && gentleShake.events[0].kind == .shake,
          "连续轻幅一次半摇头(左-右-左, 0.14rad)应立刻触发 shake，实际 \(gentleShake.events) / \(gentleShake.rejections)")

    // 「左-右，停顿 0.36s，再左」不得凑成一次半摇头
    var c3 = HeadGestureClassifier()
    prime(&c3, pitch: 0, yaw: 0, roll: 0)
    var pausedShake = makeShake(startTime: 1.0, duration: 0.40, amplitude: 0.30, halfCycles: 1, basePitch: 0, baseYaw: 0, settleSec: 0)
    for i in 1 ... 18 { // 0.36s 停顿（> 0.22s）
        pausedShake.append(HeadGestureSample(timestamp: 1.40 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    // 停顿后再往左转一下
    for i in 1 ... 12 {
        let u = Double(i) / 12.0
        pausedShake.append(HeadGestureSample(timestamp: 1.76 + Double(i) * 0.02, pitch: 0, yaw: 0.28 * sin(0.5 * .pi * u), roll: 0, rotX: 0, rotY: 0, rotZ: 0.28 * (0.5 * .pi / 0.24) * cos(0.5 * .pi * u)))
    }
    let rPausedShake = feed(&c3, pausedShake)
    check(rPausedShake.events.isEmpty, "左-右后停顿 0.36s 再左不应触发 shake，实际 \(rPausedShake.events)")

    // 慢速活动脖子（1.9s 慢悠悠左-右-左，峰值仅 0.65 rad/s < 0.85 且总时长 > 1.2s）不得触发
    var c4 = HeadGestureClassifier()
    prime(&c4, pitch: 0, yaw: 0, roll: 0)
    let slowNeck = feed(&c4, makeShake(startTime: 1.0, duration: 1.90, amplitude: 0.20, halfCycles: 2, basePitch: 0, baseYaw: 0, settleSec: 0.20))
    check(slowNeck.events.isEmpty, "慢速活动脖子(1.9s, peak=0.66rad/s)不应触发 shake，实际 \(slowNeck.events)")
}

// 26. 重复模式防串类：摇头带入 pitch 耦合时，按累计位移选主轴大的 shake，绝不误认成 nod；60s 正常说话轻晃 0 误报
do {
    var c = HeadGestureClassifier()
    prime(&c, pitch: 0, yaw: 0, roll: 0)
    // 摇头（yaw amp=0.28 rad）同时耦合 0.11 rad 同频 pitch 晃动（cumYaw / cumPitch ≈ 2.55）
    let coupled = feed(&c, makeShake(startTime: 1.0, duration: 0.70, amplitude: 0.28, halfCycles: 3, basePitch: 0, baseYaw: 0, pitchCoupling: 0.11, settleSec: 0.10))
    check(coupled.events.count == 1 && coupled.events[0].kind == .shake,
          "摇头夹带 0.11rad pitch 耦合应识别为 shake 而非 nod，实际 \(coupled.events) / \(coupled.rejections)")

    // 60 秒正常说话晃动在重复模式下 0 误报（含 roll 微晃）
    var cSpeak = HeadGestureClassifier()
    prime(&cSpeak, pitch: 0, yaw: 0, roll: 0)
    var evs: [HeadGestureEvent] = []
    for i in 0 ..< 3000 {
        let t = 1.0 + Double(i) * 0.02
        let pitch = deg(4.5) * sin(2.3 * t)
        let rotX = deg(4.5) * 2.3 * cos(2.3 * t)
        let yaw = deg(6.0) * sin(1.7 * t)
        let rotZ = deg(6.0) * 1.7 * cos(1.7 * t)
        let roll = deg(5.0) * sin(1.1 * t)
        let rotY = deg(5.0) * 1.1 * cos(1.1 * t)
        evs.append(contentsOf: cSpeak.process(HeadGestureSample(timestamp: t, pitch: pitch, yaw: yaw, roll: roll, rotX: rotX, rotY: rotY, rotZ: rotZ)).events)
    }
    check(evs.isEmpty, "重复模式下 60 秒正常说话轻晃应 0 误报，实际 \(evs)")
}

// 27. 摆头 wobble（roll 轴一次半）：连续左歪-右歪-左歪立刻触发；单次歪头记 single_wobble 不触发；段间停顿 / 慢速活动脖子不触发
do {
    var c1 = HeadGestureClassifier()
    prime(&c1, pitch: 0, yaw: 0, roll: 0)
    let continuous = feed(&c1, makeWobble(startTime: 1.0, duration: 0.66, amplitude: 0.11, halfCycles: 2, settleSec: 0.10))
    check(continuous.events.count == 1 && continuous.events[0].kind == .wobble,
          "连续轻幅一次半摆头(左歪-右歪-左歪, 0.11rad)应立刻触发 wobble，实际 \(continuous.events) / \(continuous.rejections)")
    check((continuous.events.first?.reversals ?? 0) >= 2, "摆头反向次数应 >= 2")

    // 0.9s 内继续摆头应合并为一次，不连发
    let t1 = continuous.events.first?.timestamp ?? 1.7
    let cont = feed(&c1, makeWobble(startTime: t1 + 0.20, duration: 0.55, amplitude: 0.14, halfCycles: 2, settleSec: 0.10))
    check(cont.events.isEmpty, "0.9s 内连续摆头应合并为一次，实际 \(cont.events)")

    // 单次歪头再回正（仅 1 次反向）后停顿 → 不触发，记 single_wobble
    var c2 = HeadGestureClassifier()
    prime(&c2, pitch: 0, yaw: 0, roll: 0)
    var singleWobble = makeWobble(startTime: 1.0, duration: 0.36, amplitude: 0.18, halfCycles: 1, settleSec: 0)
    for i in 1 ... 25 {
        singleWobble.append(HeadGestureSample(timestamp: 1.36 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    let rSingle = feed(&c2, singleWobble)
    check(rSingle.events.isEmpty, "单次歪头再回不应触发 wobble，实际 \(rSingle.events)")
    check(rSingle.rejections.contains { $0.candidate == .wobble && $0.reason == .singleWobble },
          "单次歪头应记 single_wobble，实际 \(rSingle.rejections)")

    // 摆头断续（左歪-右歪，停 0.36s，再左歪）不得触发
    var c3 = HeadGestureClassifier()
    prime(&c3, pitch: 0, yaw: 0, roll: 0)
    var pausedWobble = makeWobble(startTime: 1.0, duration: 0.36, amplitude: 0.18, halfCycles: 1, settleSec: 0)
    for i in 1 ... 18 { // 0.36s 停顿（> 0.22s）
        pausedWobble.append(HeadGestureSample(timestamp: 1.36 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    for i in 1 ... 12 {
        let u = Double(i) / 12.0
        pausedWobble.append(HeadGestureSample(
            timestamp: 1.72 + Double(i) * 0.02,
            pitch: 0, yaw: 0, roll: 0.18 * sin(0.5 * .pi * u),
            rotX: 0, rotY: 0.18 * (0.5 * .pi / 0.24) * cos(0.5 * .pi * u), rotZ: 0
        ))
    }
    let rPaused = feed(&c3, pausedWobble)
    check(rPaused.events.isEmpty, "左歪-右歪后停顿 0.36s 再左歪不应触发 wobble，实际 \(rPaused.events)")

    // 慢速歪脖子（1.9s 慢悠悠左歪-右歪-左歪）不得触发
    var c4 = HeadGestureClassifier()
    prime(&c4, pitch: 0, yaw: 0, roll: 0)
    let slowWobble = feed(&c4, makeWobble(startTime: 1.0, duration: 1.90, amplitude: 0.16, halfCycles: 2, settleSec: 0.10))
    check(slowWobble.events.isEmpty, "慢速歪脖子(1.9s)不应触发 wobble，实际 \(slowWobble.events)")
}

// 28. 三轴防串类（nod / shake / wobble 各自夹带另两轴耦合时，按累计位移选主轴，绝不串类）且纯日志 tiltLeft 保持工作
do {
    // 摆头主轴（roll=0.22rad）夹带 pitch=0.09 + yaw=0.09 → 只认 wobble
    var cW = HeadGestureClassifier()
    prime(&cW, pitch: 0, yaw: 0, roll: 0)
    let rW = feed(&cW, makeWobble(startTime: 1.0, duration: 0.68, amplitude: 0.22, halfCycles: 3, pitchCoupling: 0.09, yawCoupling: 0.09, settleSec: 0.10))
    check(rW.events.count == 1 && rW.events[0].kind == .wobble,
          "摆头夹带 pitch/yaw 耦合应识别为 wobble 而非 nod/shake，实际 \(rW.events) / \(rW.rejections)")

    // 摇头主轴（yaw=0.26rad）夹带 roll=0.10 → 只认 shake
    var cS = HeadGestureClassifier()
    prime(&cS, pitch: 0, yaw: 0, roll: 0)
    var shakeWithRoll: [HeadGestureSample] = []
    let durS = 0.68
    let omegaS = 3.0 * .pi / durS
    for i in 0 ... 34 {
        let t = 1.0 + Double(i) * 0.02
        let dt = t - 1.0
        shakeWithRoll.append(HeadGestureSample(
            timestamp: t,
            pitch: 0,
            yaw: 0.26 * sin(omegaS * dt),
            roll: 0.10 * sin(omegaS * dt),
            rotX: 0,
            rotY: 0.10 * omegaS * cos(omegaS * dt),
            rotZ: 0.26 * omegaS * cos(omegaS * dt)
        ))
    }
    let rS = feed(&cS, shakeWithRoll)
    check(rS.events.count == 1 && rS.events[0].kind == .shake,
          "摇头夹带 roll 耦合应识别为 shake 而非 wobble，实际 \(rS.events) / \(rS.rejections)")

    // 点头主轴（pitch=0.14rad）夹带 roll=0.06 → 只认 nod
    var cN = HeadGestureClassifier()
    prime(&cN, pitch: 0, yaw: 0, roll: 0)
    var nodWithRoll: [HeadGestureSample] = []
    let durN = 0.56
    let omegaN = 2.5 * .pi / durN
    for i in 0 ... 28 {
        let t = 1.0 + Double(i) * 0.02
        let dt = t - 1.0
        nodWithRoll.append(HeadGestureSample(
            timestamp: t,
            pitch: -0.14 * sin(omegaN * dt),
            yaw: 0,
            roll: 0.06 * sin(omegaN * dt),
            rotX: -0.14 * omegaN * cos(omegaN * dt),
            rotY: 0.06 * omegaN * cos(omegaN * dt),
            rotZ: 0
        ))
    }
    let rN = feed(&cN, nodWithRoll)
    check(rN.events.count == 1 && rN.events[0].kind == .nod,
          "点头夹带 roll 耦合应识别为 nod 而非 wobble，实际 \(rN.events) / \(rN.rejections)")

    // 纯日志静态左歪头（24° 保持 440ms）仍正常输出 tiltLeft 且不误触发 wobble
    var cT = HeadGestureClassifier()
    prime(&cT, pitch: 0, yaw: 0, roll: 0)
    var tiltSamples: [HeadGestureSample] = []
    for i in 0 ... 22 {
        tiltSamples.append(HeadGestureSample(timestamp: 1.0 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: -deg(24), rotX: 0, rotY: -0.9, rotZ: 0))
    }
    let rT = feed(&cT, tiltSamples)
    check(rT.events.count == 1 && rT.events[0].kind == .tiltLeft,
          "静态歪头保持应仍只识别 tiltLeft 不误触 wobble，实际 \(rT.events)")
}

// 29. 选项卡映射：2 选项 wobble 不做事且保持武装；3 选项 nod=左 / wobble=中 / shake=右；>=4 选项 nod=第一 / wobble=第二 / shake=最后
do {
    // 2 个选项：wobble 不做事且不解除武装，随后 shake 仍正常发 opts[1]
    var a2 = HeadGestureAnswerArmer()
    let two = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "喝什么？", opts: ["喝温水", "喝热茶"], optl: ["温水", "热茶"],
        logID: "map-2", voicePlaying: false, holdingToTalk: false
    )
    _ = a2.reconcile(rooms: [two], now: 100.0)
    check(a2.isArmed, "2 选项卡应武装")
    let wob2 = a2.handleGesture(.wobble, now: 101.0)
    check(wob2.isEmpty, "2 选项卡下 wobble 不应发送任何动作，实际 \(wob2)")
    check(a2.isArmed, "2 选项卡下 wobble 不应解除或消费武装")
    let sh2 = a2.handleGesture(.shake, now: 102.0)
    check(sh2.contains(.send(room: "jarvis", gesture: .shake, text: "喝热茶", label: "热茶")),
          "2 选项卡下 shake 应发 opts[1]，实际 \(sh2)")

    // 3 个选项：nod=opts[0]（左）、wobble=opts[1]（中）、shake=opts[2]（右）
    let three = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "选哪个方案？", opts: ["方案A", "方案B", "方案C"], optl: ["左A", "中B", "右C"],
        logID: "map-3", voicePlaying: false, holdingToTalk: false
    )
    var a3Nod = HeadGestureAnswerArmer()
    _ = a3Nod.reconcile(rooms: [three], now: 200.0)
    check(a3Nod.handleGesture(.nod, now: 201.0).contains(.send(room: "jarvis", gesture: .nod, text: "方案A", label: "左A")),
          "3 选项卡 nod 应发 opts[0]")

    var a3Wob = HeadGestureAnswerArmer()
    _ = a3Wob.reconcile(rooms: [three], now: 200.0)
    check(a3Wob.handleGesture(.wobble, now: 201.0).contains(.send(room: "jarvis", gesture: .wobble, text: "方案B", label: "中B")),
          "3 选项卡 wobble 应发 opts[1]")
    check(a3Wob.phase == .idle, "3 选项卡 wobble 发送后应解除武装")

    var a3Sh = HeadGestureAnswerArmer()
    _ = a3Sh.reconcile(rooms: [three], now: 200.0)
    check(a3Sh.handleGesture(.shake, now: 201.0).contains(.send(room: "jarvis", gesture: .shake, text: "方案C", label: "右C")),
          "3 选项卡 shake 应发 opts[2]")

    // 4 个选项：nod=第1个（opts[0]）、wobble=第2个（opts[1]）、shake=最后一个（opts[3]）
    let four = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "选城市？", opts: ["北京", "上海", "深圳", "香港"], optl: ["京", "沪", "深", "港"],
        logID: "map-4", voicePlaying: false, holdingToTalk: false
    )
    var a4Nod = HeadGestureAnswerArmer()
    _ = a4Nod.reconcile(rooms: [four], now: 300.0)
    check(a4Nod.handleGesture(.nod, now: 301.0).contains(.send(room: "jarvis", gesture: .nod, text: "北京", label: "京")),
          "4 选项卡 nod 应发第 1 个")

    var a4Wob = HeadGestureAnswerArmer()
    _ = a4Wob.reconcile(rooms: [four], now: 300.0)
    check(a4Wob.handleGesture(.wobble, now: 301.0).contains(.send(room: "jarvis", gesture: .wobble, text: "上海", label: "沪")),
          "4 选项卡 wobble 应发第 2 个")

    var a4Sh = HeadGestureAnswerArmer()
    _ = a4Sh.reconcile(rooms: [four], now: 300.0)
    check(a4Sh.handleGesture(.shake, now: 301.0).contains(.send(room: "jarvis", gesture: .shake, text: "香港", label: "港")),
          "4 选项卡 shake 应发最后 1 个（opts[3]）")
}

// 30. 无手模式一（12-24 22:23 重排）：点头开始/结束说话、摆头选推荐项 opts[0](cc.gesture=wobble)、摇头跳过当前音频、画圈(上左下右)重播、反方向画圈仅打日志、录音中禁用摇头/摆头/画圈；选择题模式不受影响
do {
    // 模式解析与开关独立性：两开关互不依赖，单独开无手模式一也生效独占持麦，两开关都开以无手模式一为准
    check(HeadGestureMode.resolve(handsFreeMode1: false) == .multipleChoice, "无手模式一关时应为选择题模式")
    check(HeadGestureMode.resolve(handsFreeMode1: true) == .handsFree1, "无手模式一开时应为无手模式一（覆盖选择题手势）")
    check(HeadGestureMode.effectiveExclusive(audioExclusive: false, handsFreeMode1: false) == false, "两开关都关时不独占")
    check(HeadGestureMode.effectiveExclusive(audioExclusive: true, handsFreeMode1: false) == true, "仅独占音频开时独占持麦")
    check(HeadGestureMode.effectiveExclusive(audioExclusive: false, handsFreeMode1: true) == true, "仅无手模式一开（独占音频关）时仍独占持麦")
    check(HeadGestureMode.effectiveExclusive(audioExclusive: true, handsFreeMode1: true) == true, "两开关都开时独占持麦")

    var armer = HeadGestureAnswerArmer(mode: .handsFree1)
    let noCardSilent = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "", opts: [], optl: [],
        logID: "hf-0", voicePlaying: false, holdingToTalk: false
    )
    let noCardPlaying = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "", opts: [], optl: [],
        logID: "hf-0", voicePlaying: true, holdingToTalk: false
    )
    let recording = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "继续执行推荐方案吗？", opts: ["按推荐继续", "先停一下", "改方案"], optl: ["按推荐", "先停", "改方案"],
        logID: "hf-1", voicePlaying: true, holdingToTalk: true
    )
    let withCard = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "继续执行推荐方案吗？", opts: ["按推荐继续", "先停一下", "改方案"], optl: ["按推荐", "先停", "改方案"],
        logID: "hf-1", voicePlaying: false, holdingToTalk: false
    )

    // 1) 无选项卡且无音频在播时：点头开始说话、摆头忽略打日志、摇头忽略打日志、画圈(上左下右)重播、反方向画圈仅打日志
    _ = armer.reconcile(rooms: [noCardSilent], now: 400.0)
    let startAct = armer.handleGesture(.nod, rooms: [noCardSilent], now: 401.0)
    check(startAct.contains(.startTalking(room: "jarvis")), "无手模式一未录音点头应触发 startTalking，实际 \(startAct)")
    check(!startAct.contains { if case .send = $0 { return true }; return false }, "无手模式一点头不应发选项卡答案")

    let wobbleNoCard = armer.handleGesture(.wobble, rooms: [noCardSilent], now: 402.0)
    check(!wobbleNoCard.contains { if case .send = $0 { return true }; if case .replay = $0 { return true }; return false },
          "无手模式一无选项卡时摆头不应发送或重播，实际 \(wobbleNoCard)")
    check(wobbleNoCard.contains { if case .log = $0 { return true }; return false },
          "无手模式一无选项卡时摆头应打日志")

    let shakeSilent = armer.handleGesture(.shake, rooms: [noCardSilent], now: 402.5)
    check(!shakeSilent.contains { if case .skipAudio = $0 { return true }; if case .send = $0 { return true }; return false },
          "无手模式一无音频在播时摇头不应跳过也不应发送，实际 \(shakeSilent)")
    check(shakeSilent.contains { if case .log = $0 { return true }; return false },
          "无手模式一无音频在播时摇头应打日志")

    let shakePlaying = armer.handleGesture(.shake, rooms: [noCardPlaying], now: 402.8)
    check(shakePlaying.contains(.skipAudio(room: "jarvis")),
          "无手模式一有音频在播时摇头应触发 skipAudio，实际 \(shakePlaying)")

    let circleReplay = armer.handleGesture(.circleULDR, rooms: [noCardSilent], now: 403.0)
    check(circleReplay.contains(.replay(room: "jarvis")),
          "无手模式一画圈(上左下右)应触发 replay，实际 \(circleReplay)")

    let circleReverse = armer.handleGesture(.circleURDL, rooms: [noCardSilent], now: 403.5)
    check(!circleReverse.contains { if case .replay = $0 { return true }; if case .skipAudio = $0 { return true }; if case .send = $0 { return true }; return false },
          "无手模式一反方向画圈应只打日志不绑功能，实际 \(circleReverse)")
    check(circleReverse.contains { if case .log = $0 { return true }; return false },
          "无手模式一反方向画圈应打日志")

    // 2) 录音中：禁用摇头、摆头、画圈（防止说话晃头误触），点头只结束发送（绝不开新段）
    _ = armer.reconcile(rooms: [recording], now: 404.0)
    let shakeRec = armer.handleGesture(.shake, rooms: [recording], now: 405.0)
    check(!shakeRec.contains { if case .skipAudio = $0 { return true }; if case .send = $0 { return true }; return false },
          "录音中摇头必须禁用，实际 \(shakeRec)")
    let wobbleRec = armer.handleGesture(.wobble, rooms: [recording], now: 406.0)
    check(!wobbleRec.contains { if case .send = $0 { return true }; if case .replay = $0 { return true }; return false },
          "录音中摆头必须禁用，实际 \(wobbleRec)")
    let circleRec = armer.handleGesture(.circleULDR, rooms: [recording], now: 406.5)
    check(!circleRec.contains { if case .replay = $0 { return true }; return false },
          "录音中画圈必须禁用，实际 \(circleRec)")
    let nodStop = armer.handleGesture(.nod, rooms: [recording], now: 407.0)
    check(nodStop.contains(.stopTalking(room: "jarvis")) && !nodStop.contains(.startTalking(room: "jarvis")),
          "录音中点头应只触发 stopTalking 发送、绝不再开新段，实际 \(nodStop)")

    // 3) 有选项卡（未录音）：点头仍开始说话，摇头不再发推荐项，摆头发推荐项 opts[0] (cc.gesture=wobble) 且只发一次
    _ = armer.reconcile(rooms: [withCard], now: 410.0)
    check(armer.isArmed, "无手模式一有选项卡应武装待摆头")
    let nodWithCard = armer.handleGesture(.nod, rooms: [withCard], now: 411.0)
    check(nodWithCard.contains(.startTalking(room: "jarvis"))
          && !nodWithCard.contains { if case .send = $0 { return true }; return false },
          "无手模式一开着时即使有选项卡，点头也应开始说话而非选左项，实际 \(nodWithCard)")

    let shakeWithCardSilent = armer.handleGesture(.shake, rooms: [withCard], now: 411.5)
    check(!shakeWithCardSilent.contains { if case .send = $0 { return true }; return false },
          "无手模式一有选项卡时摇头不再发推荐项，实际 \(shakeWithCardSilent)")
    check(armer.isArmed, "摇头不消费选项卡武装")

    let wobbleWithCard = armer.handleGesture(.wobble, rooms: [withCard], now: 412.0)
    check(wobbleWithCard.contains(.send(room: "jarvis", gesture: .wobble, text: "按推荐继续", label: "按推荐")),
          "无手模式一有选项卡时摆头应发推荐项 opts[0]（cc.gesture=wobble），实际 \(wobbleWithCard)")
    check(armer.phase == .idle, "发完推荐项后应解除武装并消费 waitKey")
    _ = armer.reconcile(rooms: [withCard], now: 413.0)
    check(armer.phase == .idle, "同一选项卡摆头发过后不应重复武装")

    // 4) 单选项推荐卡（opts.count == 1）在无手模式一下也可摆头确认
    let singleOptCard = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "确认继续？", opts: ["没意见，继续"], optl: ["继续"],
        logID: "hf-2", voicePlaying: false, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [singleOptCard], now: 420.0)
    check(armer.isArmed, "无手模式一单选项推荐卡应允许武装")
    let wobbleSingle = armer.handleGesture(.wobble, rooms: [singleOptCard], now: 421.0)
    check(wobbleSingle.contains(.send(room: "jarvis", gesture: .wobble, text: "没意见，继续", label: "继续")),
          "无手模式一单选项卡摆头应发 opts[0]（cc.gesture=wobble），实际 \(wobbleSingle)")

    // 5) 动态切换模式：从无手模式一切回选择题模式，不消费未答选项卡且恢复 nod=左/wobble=中/shake=右，画圈不动作
    let freshCard = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "选哪个？", opts: ["左1", "中2", "右3"], optl: ["左", "中", "右"],
        logID: "hf-3", voicePlaying: true, holdingToTalk: false
    )
    _ = armer.reconcile(rooms: [freshCard], now: 430.0)
    check(armer.isArmed, "切模式前应处于武装态")
    _ = armer.setMode(.multipleChoice)
    check(armer.mode == .multipleChoice && armer.phase == .idle, "切模式应清回 idle 但不消费 waitKey")
    _ = armer.reconcile(rooms: [freshCard], now: 431.0)
    check(armer.isArmed, "切回选择题模式后未答选项卡应自动重新武装")
    check(armer.handleGesture(.circleULDR, rooms: [freshCard], now: 431.5).isEmpty,
          "选择题模式下画圈不应触发任何动作")
    let mcWobble = armer.handleGesture(.wobble, rooms: [freshCard], now: 432.0)
    check(mcWobble.contains(.send(room: "jarvis", gesture: .wobble, text: "中2", label: "中")),
          "切回选择题模式后摆头应恢复选中间项 opts[1]，实际 \(mcWobble)")
}

// 31. 走路检测与步态抑制：2Hz 周期步态信号与快步多轴颠簸不误触 nod/shake；走路中刻意点头/摇头/摆头仍可正常识别
do {
    let omega2Hz = 2.0 * .pi * 2.0

    // (a1) OS 报告 walking=true 时，从第 1 步起 6 秒 2.0Hz 走路起伏（amp=0.11rad, peak≈1.38rad/s）→ 全程 0 误触
    var cOsWalk = HeadGestureClassifier()
    prime(&cOsWalk, pitch: 0, yaw: 0, roll: 0)
    cOsWalk.setOSWalking(true, source: .headphone, at: 0.1)
    var osWalkSamples: [HeadGestureSample] = []
    for i in 0 ..< 300 {
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.11 * sin(omega2Hz * t)
        let rx = 0.11 * omega2Hz * cos(omega2Hz * t)
        let dr = 0.04 * sin(omega2Hz * t + 0.4)
        let ry = 0.04 * omega2Hz * cos(omega2Hz * t + 0.4)
        osWalkSamples.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: dr, rotX: rx, rotY: ry, rotZ: 0))
    }
    let rOsWalk = feed(&cOsWalk, osWalkSamples)
    check(rOsWalk.events.isEmpty, "OS walking 下 2Hz 走路步态从第 1 步起应 0 误触，实际 \(rOsWalk.events)")
    check(rOsWalk.rejections.contains { $0.candidate == .nod && $0.reason == .walkingGait },
          "OS walking 下 2Hz 步态应记录 走路抑制，实际 \(rOsWalk.rejections.prefix(5))")

    // (a2) 纯信号独立走路证据（OS 未报 walking，但有 2Hz 竖直加速度步频冲击 verticalAccelG=0.25g）：前 2.2s 建立步态前窗后，后续 6 秒步态起伏 → 0 误触
    var cGait = HeadGestureClassifier()
    prime(&cGait, pitch: 0, yaw: 0, roll: 0)
    var warmupSamples: [HeadGestureSample] = []
    for i in 0 ..< 110 { // 2.2s 稳定步态建立前窗（带真实脚步竖直冲击）
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.16 * sin(omega2Hz * t)
        let rx = 0.16 * omega2Hz * cos(omega2Hz * t)
        let vz = 0.25 * sin(omega2Hz * t)
        warmupSamples.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0, verticalAccelG: vz))
    }
    _ = feed(&cGait, warmupSamples)
    var steadyGait: [HeadGestureSample] = []
    for i in 110 ..< 410 { // 连续 6.0s 稳定步态（带竖直冲击）
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.16 * sin(omega2Hz * t)
        let rx = 0.16 * omega2Hz * cos(omega2Hz * t)
        let vz = 0.25 * sin(omega2Hz * t)
        steadyGait.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0, verticalAccelG: vz))
    }
    let rGait = feed(&cGait, steadyGait)
    check(rGait.events.isEmpty, "无 OS 信号但有竖直步频冲击的稳定 2Hz 步态应 0 误触，实际 \(rGait.events)")
    check(rGait.rejections.contains { $0.candidate == .nod && $0.reason == .walkingGait },
          "竖直步频冲击走路应记录 走路抑制 被拒日志，实际 \(rGait.rejections.prefix(5))")

    // (b) 复现今天 11:22 快步强颠簸（pitch 3.5rad/s 但同时 roll 耦合高 ratio≈1.7 + OS walking）→ 0 误触
    var cBrisk = HeadGestureClassifier()
    prime(&cBrisk, pitch: 0, yaw: 0, roll: 0)
    cBrisk.setOSWalking(true, source: .headphone, at: 0.1)
    var briskSamples: [HeadGestureSample] = []
    let omegaBrisk = 2.0 * .pi * 2.1
    for i in 0 ..< 180 { // 3.6s @ 50Hz
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.28 * sin(omegaBrisk * t)
        let rx = 0.28 * omegaBrisk * cos(omegaBrisk * t)
        let dr = 0.16 * sin(omegaBrisk * t + 0.2) // ratio ≈ 1.75 < 2.10
        let ry = 0.16 * omegaBrisk * cos(omegaBrisk * t + 0.2)
        briskSamples.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: dr, rotX: rx, rotY: ry, rotZ: 0))
    }
    let rBrisk = feed(&cBrisk, briskSamples)
    check(rBrisk.events.isEmpty, "快步强颠簸(ratio≈1.75)不应误触 nod，实际 \(rBrisk.events)")

    // (c) 走路中刻意点头（OS walking=true + 前 2.5s 有 2Hz 轻步态 peak=0.75rad/s，随后刻意快速清晰点头 peak≈2.5rad/s amp=0.18rad ratio>3）→ 仍能触发 nod
    var cWalkNod = HeadGestureClassifier()
    prime(&cWalkNod, pitch: 0, yaw: 0, roll: 0)
    cWalkNod.setOSWalking(true, source: .headphone, at: 0.1)
    var walkThenNod: [HeadGestureSample] = []
    // 前 2.6s 温和步态（amp=0.06rad, peak≈0.75rad/s）
    for i in 0 ..< 130 {
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.06 * sin(omega2Hz * t)
        let rx = 0.06 * omega2Hz * cos(omega2Hz * t)
        walkThenNod.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0))
    }
    // 紧接 0.40s 刻意清晰一次半点头（下-上-下，amp=0.18rad, peak≈3.5rad/s, ratio>>2.1）
    let nodStart = 1.0 + 130 * 0.02
    let nodDur = 0.40
    let nodOmega = 2.5 * .pi / nodDur
    for i in 0 ... 20 {
        let dt = Double(i) * 0.02
        let dp = -0.18 * sin(nodOmega * dt)
        let rx = -0.18 * nodOmega * cos(nodOmega * dt)
        walkThenNod.append(HeadGestureSample(timestamp: nodStart + dt, pitch: dp, yaw: 0, roll: 0.02 * sin(nodOmega * dt), rotX: rx, rotY: 0.02 * nodOmega * cos(nodOmega * dt), rotZ: 0))
    }
    let rWalkNod = feed(&cWalkNod, walkThenNod)
    check(rWalkNod.events.count == 1 && rWalkNod.events[0].kind == .nod,
          "走路中刻意清晰点头应仍能正常触发 nod，实际 \(rWalkNod.events) / \(rWalkNod.rejections)")
    check(rWalkNod.events.first?.detail.contains("walk=是(") == true,
          "走路中触发的动作日志应标出走路状态，实际 \(rWalkNod.events.first?.detail ?? "nil")")

    // (d) 走路中摆头照常可用（不抬高 wobble 门槛）
    var cWalkWob = HeadGestureClassifier()
    prime(&cWalkWob, pitch: 0, yaw: 0, roll: 0)
    cWalkWob.setOSWalking(true, source: .phone, at: 0.1)
    let rWalkWob = feed(&cWalkWob, makeWobble(startTime: 1.0, duration: 0.66, amplitude: 0.11, halfCycles: 2, settleSec: 0.10))
    check(rWalkWob.events.count == 1 && rWalkWob.events[0].kind == .wobble,
          "走路中轻幅摆头应照常触发 wobble，实际 \(rWalkWob.events) / \(rWalkWob.rejections)")
}

// 32. 21:08 Bug 回归：坐着连续快速点头 3–5 下能结束录音、无独立走路证据绝不判走路、当前手势串排除、录音中走路只抬门槛、静止与 e701ea2 一致
do {
    let omega2Hz = 2.0 * .pi * 2.0

    // (a) 坐着录音中连续快速点头 4 下（无 OS 走路、无竖直冲击；先略小幅再连点 4 下）→ 立刻触发 nod 并结束录音，0 次走路抑制
    var cSitRec = HeadGestureClassifier()
    prime(&cSitRec, pitch: 0, yaw: 0, roll: 0)
    cSitRec.setRecording(true)
    var armer = HeadGestureAnswerArmer(config: .round2, mode: .handsFree1)
    let recordingRoom = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "", opts: [], optl: [], logID: nil, voicePlaying: false, holdingToTalk: true
    )
    _ = armer.reconcile(rooms: [recordingRoom], now: 1.0)

    var rapidNods: [HeadGestureSample] = []
    // 先来 0.5s 轻微头部晃动（模拟说话），紧接 2.0s 连续快速点头 4 下（2Hz pitch，无竖直冲击）
    for i in 0 ..< 25 {
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.03 * sin(2.0 * .pi * 1.5 * t)
        let rx = 0.03 * 2.0 * .pi * 1.5 * cos(2.0 * .pi * 1.5 * t)
        rapidNods.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0))
    }
    for i in 0 ..< 100 { // 2.0s 连续快速点头（约 4 完整下-上周期，amp=0.16rad, peak≈2.0rad/s）
        let t = 1.5 + Double(i) * 0.02
        let dt = Double(i) * 0.02
        let dp = -0.16 * sin(omega2Hz * dt)
        let rx = -0.16 * omega2Hz * cos(omega2Hz * dt)
        rapidNods.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0))
    }
    let rSitRec = feed(&cSitRec, rapidNods)
    check(rSitRec.events.contains { $0.kind == .nod },
          "坐着录音中连续快速点头 3–5 下应触发 nod，实际 \(rSitRec.events) / \(rSitRec.rejections)")
    check(rSitRec.rejections.allSatisfy { $0.reason != .walkingGait },
          "坐着连续快速点头绝不应出现走路抑制，实际 \(rSitRec.rejections)")
    check(rSitRec.events.first?.detail.contains("walk=否") == true,
          "无独立走路证据时日志应标 walk=否，实际 \(rSitRec.events.first?.detail ?? "nil")")
    if let firstNod = rSitRec.events.first(where: { $0.kind == .nod }) {
        let acts = armer.handleGesture(firstNod.kind, rooms: [recordingRoom], now: firstNod.timestamp)
        check(acts.contains(.stopTalking(room: "jarvis")),
              "无手模式一录音中识别到 nod 应触发结束并发送，实际 \(acts)")
    }

    // (b) 复现 21:08 场景：非录音/录音下，仅 pitch 2Hz 连续起伏 3 秒（无 OS 走路、无竖直冲击）也绝不判成走路
    var cPitchOnly = HeadGestureClassifier()
    prime(&cPitchOnly, pitch: 0, yaw: 0, roll: 0)
    var pitchOnlySamples: [HeadGestureSample] = []
    for i in 0 ..< 150 {
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.14 * sin(omega2Hz * t)
        let rx = 0.14 * omega2Hz * cos(omega2Hz * t)
        pitchOnlySamples.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0))
    }
    let rPitchOnly = feed(&cPitchOnly, pitchOnlySamples)
    check(rPitchOnly.events.contains { $0.kind == .nod },
          "无独立走路证据的纯 pitch 连续点头应能触发 nod，实际 \(rPitchOnly.events) / \(rPitchOnly.rejections)")
    check(rPitchOnly.rejections.allSatisfy { $0.reason != .walkingGait },
          "无独立走路证据时绝不能触发走路抑制，实际 \(rPitchOnly.rejections)")
    check(cPitchOnly.currentWalkingTag(at: 4.0) == "否",
          "无 OS 走路且无竖直冲击时 currentWalkingTag 应为 否，实际 \(cPitchOnly.currentWalkingTag(at: 4.0))")

    // (c) 当前正在识别的一串点头本身不污染步态前窗：走路中先做 1 次未达走路门槛的重试点头（peak≈1.50），
    //     紧接 0.12s 后做 1 次达标点头（peak≈2.05）；若前一次点头进前窗，prominence(1.50*1.55=2.32) 会误杀第二次，排除手势串后应放行
    var cBurst = HeadGestureClassifier()
    prime(&cBurst, pitch: 0, yaw: 0, roll: 0)
    cBurst.setOSWalking(true, source: .headphone, at: 0.1)
    var burstSamples: [HeadGestureSample] = []
    // 前 2.5s 温和走路步态（peak≈0.63 rad/s，带竖直冲击）
    for i in 0 ..< 125 {
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.05 * sin(omega2Hz * t)
        let rx = 0.05 * omega2Hz * cos(omega2Hz * t)
        let vz = 0.22 * sin(omega2Hz * t)
        burstSamples.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0, verticalAccelG: vz))
    }
    // Attempt 1：略软的一次半点头（peak≈1.45 < walkingNodRateThreshold 1.60，会被走路门槛挡掉）
    let a1Start = 1.0 + 125 * 0.02
    let a1Dur = 0.48
    let a1Omega = 2.5 * .pi / a1Dur
    for i in 0 ... 24 {
        let dt = Double(i) * 0.02
        let dp = -0.09 * sin(a1Omega * dt)
        let rx = -0.09 * a1Omega * cos(a1Omega * dt)
        burstSamples.append(HeadGestureSample(timestamp: a1Start + dt, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0))
    }
    // 间隔 0.22s（<= 0.55s，同串重试，但足以结算 Attempt 1）后 Attempt 2：peak≈2.15, amp=0.16（>1.60 且 >0.63*1.55，但 <1.45*1.55=2.25）
    for i in 1 ... 11 {
        let t = a1Start + a1Dur + Double(i) * 0.02
        burstSamples.append(HeadGestureSample(timestamp: t, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    let a2Start = a1Start + a1Dur + 0.22
    let a2Dur = 0.54
    let a2Omega = 2.5 * .pi / a2Dur
    for i in 0 ... 27 {
        let dt = Double(i) * 0.02
        let dp = -0.15 * sin(a2Omega * dt)
        let rx = -0.15 * a2Omega * cos(a2Omega * dt)
        burstSamples.append(HeadGestureSample(timestamp: a2Start + dt, pitch: dp, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0))
    }
    let rBurst = feed(&cBurst, burstSamples)
    check(rBurst.events.count == 1 && rBurst.events[0].kind == .nod,
          "同一点头串内重试不应被前一下点头自污染 prominence，实际 \(rBurst.events) / \(rBurst.rejections)")

    // (d) 录音中真实走路：步伐起伏（普通 2Hz 步态与快步低优势比颠簸）仍抑制不误停；但刻意点头（含连续多点）只抬门槛、不整段禁用，能结束录音
    var cWalkRec = HeadGestureClassifier()
    prime(&cWalkRec, pitch: 0, yaw: 0, roll: 0)
    cWalkRec.setOSWalking(true, source: .headphone, at: 0.1)
    cWalkRec.setRecording(true)
    var walkOnlyWhileRec: [HeadGestureSample] = []
    for i in 0 ..< 150 { // 3.0s 真实走路步态（amp=0.09, peak≈1.13 < 1.40, 带竖直冲击）
        let t = 1.0 + Double(i) * 0.02
        let dp = 0.09 * sin(omega2Hz * t)
        let rx = 0.09 * omega2Hz * cos(omega2Hz * t)
        let dr = 0.04 * sin(omega2Hz * t + 0.3)
        let ry = 0.04 * omega2Hz * cos(omega2Hz * t + 0.3)
        let vz = 0.28 * sin(omega2Hz * t)
        walkOnlyWhileRec.append(HeadGestureSample(timestamp: t, pitch: dp, yaw: 0, roll: dr, rotX: rx, rotY: ry, rotZ: 0, verticalAccelG: vz))
    }
    let rWalkOnlyRec = feed(&cWalkRec, walkOnlyWhileRec)
    check(rWalkOnlyRec.events.isEmpty, "录音中正常走路起伏不应误停录音，实际 \(rWalkOnlyRec.events)")

    // 紧接着在走路中刻意连续点头结束录音（amp=0.14, peak≈2.2, ratio>3）→ 应触发 nod
    var stopNodSamples: [HeadGestureSample] = []
    let stopStart = 1.0 + 150 * 0.02
    let stopDur = 0.50
    let stopOmega = 2.5 * .pi / stopDur
    for i in 0 ... 25 {
        let dt = Double(i) * 0.02
        let dp = -0.14 * sin(stopOmega * dt)
        let rx = -0.14 * stopOmega * cos(stopOmega * dt)
        let vz = 0.25 * sin(omega2Hz * (stopStart + dt))
        stopNodSamples.append(HeadGestureSample(timestamp: stopStart + dt, pitch: dp, yaw: 0, roll: 0.01 * sin(stopOmega * dt), rotX: rx, rotY: 0.01 * stopOmega * cos(stopOmega * dt), rotZ: 0, verticalAccelG: vz))
    }
    let rWalkStop = feed(&cWalkRec, stopNodSamples)
    check(rWalkStop.events.count == 1 && rWalkStop.events[0].kind == .nod,
          "录音中走路时刻意点头应能突破抬高门槛结束录音，实际 \(rWalkStop.events) / \(rWalkStop.rejections)")

    // (e) 静止时（无 OS 走路、无竖直冲击）回归：轻幅点头 / 摇头 / 摆头行为与 e701ea2 逐项一致
    var cStill = HeadGestureClassifier()
    prime(&cStill, pitch: 0, yaw: 0, roll: 0)
    var stillNodSamples: [HeadGestureSample] = []
    let snDur = 0.56
    let snOmega = 2.5 * .pi / snDur
    for i in 0 ... 28 {
        let dt = Double(i) * 0.02
        stillNodSamples.append(HeadGestureSample(
            timestamp: 1.0 + dt,
            pitch: -0.075 * sin(snOmega * dt),
            yaw: 0, roll: 0,
            rotX: -0.075 * snOmega * cos(snOmega * dt),
            rotY: 0, rotZ: 0
        ))
    }
    let rStillNod = feed(&cStill, stillNodSamples)
    check(rStillNod.events.count == 1 && rStillNod.events[0].kind == .nod,
          "静止时轻幅点头应与 e701ea2 一致首试命中，实际 \(rStillNod.events) / \(rStillNod.rejections)")
    check(rStillNod.events.first?.detail.contains("walk=否") == true,
          "静止时轻幅点头 walk 应为 否，实际 \(rStillNod.events.first?.detail ?? "nil")")
    // 间隔 0.9s 静止重武装后再测轻幅摇头与摆头
    for i in 0 ..< 45 {
        _ = cStill.process(HeadGestureSample(timestamp: 1.8 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    let rStillShake = feed(&cStill, makeShake(startTime: 3.0, duration: 0.56, amplitude: 0.12, halfCycles: 2, basePitch: 0, baseYaw: 0, settleSec: 0.10))
    check(rStillShake.events.count == 1 && rStillShake.events[0].kind == .shake,
          "静止时轻幅摇头应与 e701ea2 一致首试命中，实际 \(rStillShake.events) / \(rStillShake.rejections)")
    for i in 0 ..< 45 {
        _ = cStill.process(HeadGestureSample(timestamp: 3.9 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    let rStillWob = feed(&cStill, makeWobble(startTime: 5.0, duration: 0.60, amplitude: 0.10, halfCycles: 2, settleSec: 0.10))
    check(rStillWob.events.count == 1 && rStillWob.events[0].kind == .wobble,
          "静止时轻幅摆头应与 e701ea2 一致首试命中，实际 \(rStillWob.events) / \(rStillWob.rejections)")
}

// 35. 画圈识别（上→左→下→右 circleULDR / 反方向 circleURDL）与防串类回放（按 22:20 实测参数：0.68Hz, RMS 0.7-1.1 rad/s, +89°/-103°）
do {
    func synthCircle(
        durationSec: Double,
        freqHz: Double,
        rmsPitch: Double,
        rmsYaw: Double,
        rmsRoll: Double,
        pitchPhaseLeadDeg: Double,
        startT: Double = 1.0
    ) -> [HeadGestureSample] {
        let dt = 0.02
        let steps = Int((durationSec / dt).rounded())
        let omega = 2.0 * .pi * freqHz
        let ampRateP = rmsPitch * sqrt(2.0)
        let ampRateY = rmsYaw * sqrt(2.0)
        let ampRateR = rmsRoll * sqrt(2.0)
        let leadRad = pitchPhaseLeadDeg * .pi / 180.0
        var pitch = 0.0
        var yaw = 0.0
        var roll = 0.0
        var out: [HeadGestureSample] = []
        for i in 0 ... steps {
            let localT = Double(i) * dt
            let t = startT + localT
            let rz = ampRateY * cos(omega * localT)
            let rx = ampRateP * cos(omega * localT + leadRad)
            let ry = ampRateR * sin(omega * localT)
            if i > 0 {
                pitch += rx * dt
                yaw += rz * dt
                roll += ry * dt
            }
            out.append(HeadGestureSample(timestamp: t, pitch: pitch, yaw: yaw, roll: roll, rotX: rx, rotY: ry, rotZ: rz))
        }
        return out
    }

    // (a) 上→左→下→右（+89° 相位超前，2.5s ≈ 1.7 圈）→ 精准触发 1 次 circleULDR，0 误触发 nod/shake/wobble
    var cULDR = HeadGestureClassifier()
    prime(&cULDR, pitch: 0, yaw: 0, roll: 0)
    let rULDR = feed(&cULDR, synthCircle(durationSec: 2.55, freqHz: 0.68, rmsPitch: 0.90, rmsYaw: 0.90, rmsRoll: 0.45, pitchPhaseLeadDeg: 89.0))
    let uldrPrimary = rULDR.events.filter { $0.kind == .nod || $0.kind == .shake || $0.kind == .wobble }
    check(uldrPrimary.isEmpty, "上左下右画一圈半不能误触发 nod/shake/wobble，实际 \(uldrPrimary)")
    check(rULDR.events.filter { $0.kind == .circleULDR }.count == 1,
          "上左下右画一圈半应触发 1 次 circleULDR，实际 \(rULDR.events)")
    check(rULDR.events.filter { $0.kind == .circleURDL }.isEmpty,
          "上左下右画圈不应触发反方向 circleURDL")
    check(rULDR.events.first?.detail.contains("walk=否") == true,
          "静止画圈日志应标出 walk=否，实际 \(rULDR.events.first?.detail ?? "nil")")

    // (b) 上→左→下→右 13 秒连续画圈（复现 22:20 实测下界 RMS 0.72 rad/s）→ 多次 circleULDR，相邻间隔 >= 2.8s 防连发，0 串类
    var cULDRLong = HeadGestureClassifier()
    prime(&cULDRLong, pitch: 0, yaw: 0, roll: 0)
    let rULDRLong = feed(&cULDRLong, synthCircle(durationSec: 13.0, freqHz: 0.66, rmsPitch: 0.72, rmsYaw: 0.75, rmsRoll: 0.36, pitchPhaseLeadDeg: 89.0))
    let uldrLongWrong = rULDRLong.events.filter { $0.kind == .nod || $0.kind == .shake || $0.kind == .wobble || $0.kind == .circleURDL }
    check(uldrLongWrong.isEmpty, "13秒上左下右画圈不能误触发 nod/shake/wobble/circleURDL，实际 \(uldrLongWrong)")
    let uldrEvents = rULDRLong.events.filter { $0.kind == .circleULDR }
    check(uldrEvents.count >= 2,
          "13秒连续上左下右画圈应稳定识别 >=2 次 circleULDR，实际 \(uldrEvents.count)")
    if uldrEvents.count >= 2 {
        let gap = uldrEvents[1].timestamp - uldrEvents[0].timestamp
        check(gap >= 2.80, "相邻两次画圈触发间隔应受 2.8s 冷却保护防刷屏，实际 \(gap)s")
    }

    // (c) 反方向画圈（-103° 相位，13 秒）→ 稳定触发 circleURDL，全程 0 误触 circleULDR/nod/shake/wobble
    var cURDL = HeadGestureClassifier()
    prime(&cURDL, pitch: 0, yaw: 0, roll: 0)
    let rURDL = feed(&cURDL, synthCircle(durationSec: 13.0, freqHz: 0.71, rmsPitch: 0.95, rmsYaw: 0.92, rmsRoll: 0.45, pitchPhaseLeadDeg: -103.0))
    let urdlWrong = rURDL.events.filter { $0.kind == .nod || $0.kind == .shake || $0.kind == .wobble || $0.kind == .circleULDR }
    check(urdlWrong.isEmpty, "13秒反方向画圈不能误触发 nod/shake/wobble/circleULDR，实际 \(urdlWrong)")
    check(rURDL.events.filter { $0.kind == .circleURDL }.count >= 2,
          "13秒反方向画圈应稳定识别 circleURDL，实际 \(rURDL.events)")

    // (d) 稍快画圈（1.0Hz，1.8s = 1.8 圈）→ 仍只触发 circleULDR，不串类 nod/shake/wobble
    var cFastCircle = HeadGestureClassifier()
    prime(&cFastCircle, pitch: 0, yaw: 0, roll: 0)
    let rFast = feed(&cFastCircle, synthCircle(durationSec: 1.9, freqHz: 1.0, rmsPitch: 1.05, rmsYaw: 1.05, rmsRoll: 0.40, pitchPhaseLeadDeg: 90.0))
    let fastWrong = rFast.events.filter { $0.kind == .nod || $0.kind == .shake || $0.kind == .wobble }
    check(fastWrong.isEmpty, "1Hz 较快画圈不应误触 nod/shake/wobble，实际 \(fastWrong)")
    check(rFast.events.contains { $0.kind == .circleULDR }, "1Hz 画一圈半应触发 circleULDR，实际 \(rFast.events)")

    // (e) 同相斜向晃头（0° 相位差）+ 半圈（0.65s）+ 不满一圈 300° 弯弧（1.25s）+ 完整单圈 360°（1.50s）→ 全部 0 误触画圈
    var cDiag = HeadGestureClassifier()
    prime(&cDiag, pitch: 0, yaw: 0, roll: 0)
    let rDiag = feed(&cDiag, synthCircle(durationSec: 3.0, freqHz: 0.68, rmsPitch: 0.90, rmsYaw: 0.90, rmsRoll: 0.20, pitchPhaseLeadDeg: 0.0))
    check(rDiag.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty,
          "同相斜向晃头（有向面积≈0）绝不能误触画圈，实际 \(rDiag.events)")

    var cHalf = HeadGestureClassifier()
    prime(&cHalf, pitch: 0, yaw: 0, roll: 0)
    let rHalf = feed(&cHalf, synthCircle(durationSec: 0.65, freqHz: 0.68, rmsPitch: 0.90, rmsYaw: 0.90, rmsRoll: 0.40, pitchPhaseLeadDeg: 90.0))
    check(rHalf.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty,
          "只画半圈不应触发画圈，实际 \(rHalf.events)")

    var cArc300 = HeadGestureClassifier()
    prime(&cArc300, pitch: 0, yaw: 0, roll: 0)
    let rArc300 = feed(&cArc300, synthCircle(durationSec: 1.25, freqHz: 0.68, rmsPitch: 0.95, rmsYaw: 0.95, rmsRoll: 0.40, pitchPhaseLeadDeg: 89.0))
    check(rArc300.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty,
          "不满一圈 300° 弯弧绝不能触发画圈，实际 \(rArc300.events)")

    var cOneTurn = HeadGestureClassifier()
    prime(&cOneTurn, pitch: 0, yaw: 0, roll: 0)
    var oneTurn = synthCircle(durationSec: 1.50, freqHz: 0.68, rmsPitch: 0.95, rmsYaw: 0.95, rmsRoll: 0.40, pitchPhaseLeadDeg: 89.0)
    let oneTurnEnd = oneTurn.last!
    for i in 1 ... 30 {
        oneTurn.append(HeadGestureSample(
            timestamp: oneTurnEnd.timestamp + Double(i) * 0.02,
            pitch: oneTurnEnd.pitch, yaw: oneTurnEnd.yaw, roll: oneTurnEnd.roll,
            rotX: 0, rotY: 0, rotZ: 0
        ))
    }
    let rOneTurn = feed(&cOneTurn, oneTurn)
    check(rOneTurn.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty,
          "只画一圈（360°）不应触发画圈（需至少一圈半），实际 \(rOneTurn.events)")

    // (e2) 扁弧拒绝（rmsP=0.68 vs rmsY=1.40，均衡度 0.49 < 0.62）+ 小面积擦边弧拒绝（|area| < 0.15）
    var cFlat = HeadGestureClassifier()
    prime(&cFlat, pitch: 0, yaw: 0, roll: 0)
    let rFlat = feed(&cFlat, synthCircle(durationSec: 2.8, freqHz: 0.68, rmsPitch: 0.68, rmsYaw: 1.40, rmsRoll: 0.40, pitchPhaseLeadDeg: 89.0))
    check(rFlat.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty,
          "扁弧（rmsP=0.68 vs rmsY=1.40, balance≈0.49）应被拒绝，实际 \(rFlat.events)")

    var cTinyArea = HeadGestureClassifier()
    prime(&cTinyArea, pitch: 0, yaw: 0, roll: 0)
    let rTiny = feed(&cTinyArea, synthCircle(durationSec: 2.8, freqHz: 0.68, rmsPitch: 0.48, rmsYaw: 0.48, rmsRoll: 0.18, pitchPhaseLeadDeg: 89.0))
    check(rTiny.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty,
          "极小面积擦边画圈（area≈0.12 < 0.15）应被拒绝，实际 \(rTiny.events)")

    // (e3) 走路抑制：OS walking=true 与竖直步频冲击走路态下，circleULDR / circleURDL 均被拦截并记 walkingGait
    var cWalkCirULDR = HeadGestureClassifier()
    prime(&cWalkCirULDR, pitch: 0, yaw: 0, roll: 0)
    cWalkCirULDR.setOSWalking(true, source: .headphone, at: 0.5)
    let rWalkULDR = feed(&cWalkCirULDR, synthCircle(durationSec: 2.7, freqHz: 0.68, rmsPitch: 0.95, rmsYaw: 0.95, rmsRoll: 0.40, pitchPhaseLeadDeg: 89.0))
    check(rWalkULDR.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty,
          "走路态（OS walking）下 circleULDR 应被抑制，实际 \(rWalkULDR.events)")
    check(rWalkULDR.rejections.contains { $0.candidate == .circleULDR && $0.reason == .walkingGait },
          "走路态被抑的 circleULDR 应记 走路抑制，实际 \(rWalkULDR.rejections)")

    var cWalkCirURDL = HeadGestureClassifier()
    prime(&cWalkCirURDL, pitch: 0, yaw: 0, roll: 0)
    let rawWalkURDL = synthCircle(durationSec: 2.7, freqHz: 0.68, rmsPitch: 0.95, rmsYaw: 0.95, rmsRoll: 0.40, pitchPhaseLeadDeg: -103.0)
    let walkURDLSamples = rawWalkURDL.map { s in
        HeadGestureSample(
            timestamp: s.timestamp, pitch: s.pitch, yaw: s.yaw, roll: s.roll,
            rotX: s.rotX, rotY: s.rotY, rotZ: s.rotZ,
            verticalAccelG: 0.25 * sin(2.0 * .pi * 2.0 * s.timestamp)
        )
    }
    let rWalkURDL = feed(&cWalkCirURDL, walkURDLSamples)
    check(rWalkURDL.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty,
          "走路态（竖直步频冲击）下 circleURDL 应被抑制，实际 \(rWalkURDL.events)")
    check(rWalkURDL.rejections.contains { $0.candidate == .circleURDL && $0.reason == .walkingGait },
          "走路态被抑的 circleURDL 应记 走路抑制，实际 \(rWalkURDL.rejections)")

    // (f) 画圈提示音 WAV 有效且与 nod/wobble/shake 不同
    let circleWav = HeadGestureEarconRules.makeWAV(for: .circleULDR)
    let wobbleWav = HeadGestureEarconRules.makeWAV(for: .wobble)
    check(circleWav != nil && (circleWav?.count ?? 0) > 44, "circleULDR 提示音 WAV 应有效")
    check(circleWav != wobbleWav, "circleULDR 提示音应与 wobble 明显不同")
    check(HeadGestureEarconRules.makeWAV(for: .circleURDL) == nil, "反方向画圈不应有提示音")
}

// 36. 12-25 09:43 实证 shake 温和防误触与 DEBUG 气泡格式化：
//     - 挡掉低纯度三轴混动 (ratio 1.51/1.82/1.83)、走路中低纯度/长停顿晃头 (09:31:59)、画圈后 1.5s 内余波 shake；
//     - 放过 09:42:54 干脆短摇头 (dur=400ms, pause=20ms, ratio=3.82)、09:28:42 真摇头 (ratio=2.47) 及走路中干脆真摇头；
//     - 验证 DEBUG 气泡文案包含时间戳、动作名、结果、peak/amp/dur/ratio/walk。
do {
    func synthShakeWithCoupling(
        startT: Double = 1.0,
        segDur: Double = 0.14,
        yawAmp: Double = 0.30,
        pitchCoupling: Double = 0.0,
        rollCoupling: Double = 0.0,
        pauseSec: Double = 0.0,
        vertG: Double = 0.0
    ) -> [HeadGestureSample] {
        let dt = 0.02
        var samples: [HeadGestureSample] = []
        var t = startT
        var y = 0.0
        var p = 0.0
        var r = 0.0
        let segs: [Double] = [1.0, -1.0, 1.0]
        for (idx, sign) in segs.enumerated() {
            let steps = max(2, Int((segDur / dt).rounded()))
            for i in 1 ... steps {
                t += dt
                let u = Double(i) / Double(steps)
                let rate = sign * (yawAmp / segDur) * (.pi / 2.0) * sin(.pi * u)
                let rz = rate
                let rx = rate * pitchCoupling
                let ry = rate * rollCoupling
                y += rz * dt
                p += rx * dt
                r += ry * dt
                let va = vertG * sin(2.0 * .pi * 2.0 * t)
                samples.append(HeadGestureSample(timestamp: t, pitch: p, yaw: y, roll: r, rotX: rx, rotY: ry, rotZ: rz, verticalAccelG: va))
            }
            if idx < segs.count - 1, pauseSec > 0 {
                let pSteps = Int((pauseSec / dt).rounded())
                for _ in 0 ..< pSteps {
                    t += dt
                    let va = vertG * sin(2.0 * .pi * 2.0 * t)
                    samples.append(HeadGestureSample(timestamp: t, pitch: p, yaw: y, roll: r, rotX: 0, rotY: 0, rotZ: 0, verticalAccelG: va))
                }
            }
        }
        return samples
    }

    // (a) 低纯度三轴混动（复现 09:32:06 ratio≈1.51 & 09:36:59 ratio≈1.83）→ 必须拦截
    var cMix15 = HeadGestureClassifier()
    prime(&cMix15, pitch: 0, yaw: 0, roll: 0)
    let rMix15 = feed(&cMix15, synthShakeWithCoupling(segDur: 0.24, yawAmp: 0.45, pitchCoupling: 0.58, rollCoupling: 0.65))
    check(rMix15.events.filter { $0.kind == .shake }.isEmpty, "三轴混动 ratio≈1.51 不应触发 shake，实际 \(rMix15.events)")

    var cMix18 = HeadGestureClassifier()
    prime(&cMix18, pitch: 0, yaw: 0, roll: 0)
    let rMix18 = feed(&cMix18, synthShakeWithCoupling(segDur: 0.14, yawAmp: 0.31, pitchCoupling: 0.36, rollCoupling: 0.55))
    check(rMix18.events.filter { $0.kind == .shake }.isEmpty, "急抖低纯度 ratio≈1.82 不应触发 shake，实际 \(rMix18.events)")

    // (b) 09:42:54 干脆短真摇头 (dur≈400ms, pause=20ms, ratio≈3.82) → 必须放行！
    var cCrisp = HeadGestureClassifier()
    prime(&cCrisp, pitch: 0, yaw: 0, roll: 0)
    let rCrisp = feed(&cCrisp, synthShakeWithCoupling(segDur: 0.13, yawAmp: 0.30, pitchCoupling: 0.08, rollCoupling: 0.24, pauseSec: 0.02))
    check(rCrisp.events.count == 1 && rCrisp.events[0].kind == .shake,
          "09:42:54 干脆短真摇头 (dur≈400ms, ratio≈3.8) 必须正常识别，实际 \(rCrisp.events) / \(rCrisp.rejections)")

    // (c) 09:28:42 温和真摇头 (ratio≈2.47, dur≈840ms) → 必须放行！
    var cNormalTrue = HeadGestureClassifier()
    prime(&cNormalTrue, pitch: 0, yaw: 0, roll: 0)
    let rNormalTrue = feed(&cNormalTrue, synthShakeWithCoupling(segDur: 0.24, yawAmp: 0.35, pitchCoupling: 0.40, rollCoupling: 0.34, pauseSec: 0.04))
    check(rNormalTrue.events.count == 1 && rNormalTrue.events[0].kind == .shake,
          "09:28:42 真摇头 (ratio≈2.5) 必须正常识别，实际 \(rNormalTrue.events) / \(rNormalTrue.rejections)")

    // (d) 走路态中 09:31:59 类晃头 (walk=是, dur=700ms, ratio≈2.7, pause=100ms) → 拦截；
    //     走路态中干脆真摇头 (dur≈420ms, ratio≈4.0, pause=20ms, peak≈3.6) → 仍可识别（不死锁）！
    var cWalkFalse = HeadGestureClassifier()
    prime(&cWalkFalse, pitch: 0, yaw: 0, roll: 0)
    cWalkFalse.setOSWalking(true, source: .headphone, at: 1.0)
    let rWalkFalse = feed(&cWalkFalse, synthShakeWithCoupling(startT: 1.0, segDur: 0.18, yawAmp: 0.36, pitchCoupling: 0.36, rollCoupling: 0.22, pauseSec: 0.10, vertG: 0.22))
    check(rWalkFalse.events.filter { $0.kind == .shake }.isEmpty,
          "走路中 09:31:59 类晃头 (dur=700ms, ratio≈2.7, pause=100ms) 不应误触 shake，实际 \(rWalkFalse.events)")

    var cWalkTrue = HeadGestureClassifier()
    prime(&cWalkTrue, pitch: 0, yaw: 0, roll: 0)
    cWalkTrue.setOSWalking(true, source: .headphone, at: 1.0)
    let rWalkTrue = feed(&cWalkTrue, synthShakeWithCoupling(startT: 1.0, segDur: 0.14, yawAmp: 0.34, pitchCoupling: 0.15, rollCoupling: 0.18, pauseSec: 0.02, vertG: 0.20))
    check(rWalkTrue.events.count == 1 && rWalkTrue.events[0].kind == .shake,
          "走路中干脆真摇头 (dur≈440ms, ratio≈4.5, peak>3) 应仍可识别，实际 \(rWalkTrue.events) / \(rWalkTrue.rejections)")

    // (e) 画圈触发后 1.5s 短冷却内抑制 shake（防止画圈收势余波误触 shake），冷却结束后真摇头恢复正常
    var cPostCircle = HeadGestureClassifier()
    prime(&cPostCircle, pitch: 0, yaw: 0, roll: 0)
    var circleSamples: [HeadGestureSample] = []
    let omega = 2.0 * .pi * 0.68
    var cp = 0.0, cy = 0.0, cr = 0.0
    for i in 0 ... 130 {
        let lt = Double(i) * 0.02
        let rz = 0.90 * sqrt(2.0) * cos(omega * lt)
        let rx = 0.90 * sqrt(2.0) * cos(omega * lt + 89.0 * .pi / 180.0)
        let ry = 0.40 * sqrt(2.0) * sin(omega * lt)
        if i > 0 { cp += rx * 0.02; cy += rz * 0.02; cr += ry * 0.02 }
        circleSamples.append(HeadGestureSample(timestamp: 1.0 + lt, pitch: cp, yaw: cy, roll: cr, rotX: rx, rotY: ry, rotZ: rz))
    }
    let rCir = feed(&cPostCircle, circleSamples)
    check(rCir.events.contains { $0.kind == .circleULDR }, "应先触发 circleULDR")
    let circleAt = rCir.events.first(where: { $0.kind == .circleULDR })!.timestamp
    // 紧跟画圈后 0.8s 内出现 shake 余波 → 必须被抑制
    let rTailShake = feed(&cPostCircle, synthShakeWithCoupling(startT: circleAt + 0.50, segDur: 0.13, yawAmp: 0.32, pitchCoupling: 0.05, rollCoupling: 0.10))
    check(rTailShake.events.filter { $0.kind == .shake }.isEmpty,
          "画圈后 1.5s 冷却内不应触发 shake 余波，实际 \(rTailShake.events)")
    // 静止满 0.5s 且过 1.5s 冷却后再做真摇头 → 恢复正常
    var restSamples: [HeadGestureSample] = []
    for i in 1 ... 30 {
        restSamples.append(HeadGestureSample(timestamp: circleAt + 1.40 + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0))
    }
    _ = feed(&cPostCircle, restSamples)
    let rAfterCool = feed(&cPostCircle, synthShakeWithCoupling(startT: circleAt + 2.10, segDur: 0.13, yawAmp: 0.32, pitchCoupling: 0.05, rollCoupling: 0.10))
    check(rAfterCool.events.count == 1 && rAfterCool.events[0].kind == .shake,
          "画圈冷却结束后真摇头应正常触发，实际 \(rAfterCool.events) / \(rAfterCool.rejections)")

    // (f) DEBUG 气泡格式化：包含时间戳、动作名、执行结果、数值
    let sampleEv = HeadGestureEvent(
        kind: .shake, timestamp: 100.0, peakRateRadPerSec: 3.99, durationMs: 400,
        amplitudeRad: 0.27, dominanceRatio: 3.82, reversals: 2,
        detail: "repeat_shake rev=2 pause=20ms cumP=0.07 cumY=0.85 cumR=0.22 walk=否"
    )
    let outInfo = HeadGestureDebugLine.summarizeOutcome(kind: .shake, actions: [.skipAudio(room: "jarvis")], mode: .handsFree1)
    check(outInfo.room == "jarvis" && outInfo.summary == "跳过音频", "应提取 skipAudio 结果，实际 \(outInfo)")
    let dbgLine = HeadGestureDebugLine.format(event: sampleEv, outcome: outInfo.summary, timeText: "09:42:54")
    check(dbgLine.contains("09:42:54") && dbgLine.contains("摇头(shake)") && dbgLine.contains("跳过音频")
          && dbgLine.contains("peak=3.99") && dbgLine.contains("amp=0.27") && dbgLine.contains("dur=400ms")
          && dbgLine.contains("ratio=3.82") && dbgLine.contains("walk=否"),
          "DEBUG 气泡文案字段不完整：\(dbgLine)")
}

// 37. 重力世界竖直轴投影 + 原地快速摇头不误触走路抑制（12-25 10:23 低头看手机实证）：
//     - 低头 30° / 45° / 60° 静态俯仰下绕世界竖直轴纯左右摇头：未投影时 yaw/roll 劈半 (ratio≈1.0)，
//       投影后稳稳识别 shake 且 ratio >> 2.05，nod/wobble 0 串类；
//     - 低头 45° 下纯点头 / 纯摆头 / 画圈照常准确识别不串类；
//     - 奇异点保护（侧躺 85° 耳朵朝下 / 低头 89° / 无效重力 0）无 NaN 且保持正交；
//     - 原地 4–6 rad/s 快速连续摇头产生的偏心离心加速度 + 耳机误报 walking=true 不再误触走路抑制，
//       而真实低角速度走路步态抑制保持完好。
do {
    // (a) 纯投影正交性与奇异点退化保护验证
    for deg in [0.0, 30.0, 45.0, 60.0, 88.0] {
        let th = deg * .pi / 180.0
        // 低头 th 弧度：重力在耳机局部坐标系下 g = (0, sin(th), -cos(th))，世界向上 û = (0, -sin(th), cos(th))
        let gx = 0.0, gy = sin(th), gz = -cos(th)
        let omega = 4.0
        // 绕世界竖直轴纯水平摇头：局部陀螺读数 ω = omega * û
        let pShake = HeadGestureGravityProjection.project(
            rotX: 0.0, rotY: -omega * sin(th), rotZ: omega * cos(th),
            gravityX: gx, gravityY: gy, gravityZ: gz
        )
        check(pShake.usedGravity, "低头 \(Int(deg))° 应启用重力投影")
        check(abs(pShake.omegaShake - omega) < 1e-6 && abs(pShake.omegaNod) < 1e-6 && abs(pShake.omegaWobble) < 1e-6,
              "低头 \(Int(deg))° 纯水平摇头投影应 100% 落在 shake 轴，实际 \(pShake)")

        // 低头 th 下的纯点头（绕耳机局部 +X 轴）
        let pNod = HeadGestureGravityProjection.project(
            rotX: 2.5, rotY: 0.0, rotZ: 0.0,
            gravityX: gx, gravityY: gy, gravityZ: gz
        )
        check(abs(pNod.omegaNod - 2.5) < 1e-6 && abs(pNod.omegaShake) < 1e-6 && abs(pNod.omegaWobble) < 1e-6,
              "低头 \(Int(deg))° 纯点头应 100% 落在 nod 轴，实际 \(pNod)")

        // 低头 th 下的纯水平前向摆头（绕水平面 ê_wobble = (0, cos(th), sin(th))）
        let pWob = HeadGestureGravityProjection.project(
            rotX: 0.0, rotY: 2.0 * cos(th), rotZ: 2.0 * sin(th),
            gravityX: gx, gravityY: gy, gravityZ: gz
        )
        check(abs(pWob.omegaWobble - 2.0) < 1e-6 && abs(pWob.omegaShake) < 1e-6 && abs(pWob.omegaNod) < 1e-6,
              "低头 \(Int(deg))° 纯摆头应 100% 落在 wobble 轴，实际 \(pWob)")
    }

    // 侧躺耳朵朝下（85° / 90°，|u_x| > 0.99）奇异点退化保护
    let pSide = HeadGestureGravityProjection.project(
        rotX: 3.0, rotY: 0.5, rotZ: -0.2,
        gravityX: -0.996, gravityY: 0.0, gravityZ: -0.087
    )
    check(pSide.usedGravity && pSide.omegaShake.isFinite && pSide.omegaNod.isFinite && pSide.omegaWobble.isFinite,
          "侧躺奇异点投影必须有限且不崩溃，实际 \(pSide)")
    check(abs(pSide.omegaShake - (3.0 * 0.996 - 0.2 * 0.087)) < 1e-3,
          "侧躺时 ω_shake 仍应严格等于 ω · û，实际 \(pSide)")

    // 无效重力（‖g‖ < 0.2）安全退回原始局部坐标
    let pZeroG = HeadGestureGravityProjection.project(rotX: 1.1, rotY: 2.2, rotZ: 3.3, gravityX: 0.01, gravityY: 0.0, gravityZ: 0.0)
    check(!pZeroG.usedGravity && pZeroG.omegaNod == 1.1 && pZeroG.omegaWobble == 2.2 && pZeroG.omegaShake == 3.3,
          "无效重力应安全退回原始角速度，实际 \(pZeroG)")

    // (b) 端到端分类器：低头 30° / 45° / 60° 静态俯仰下纯左右摇头（含耦合进局部 roll 的真实陀螺读数）
    func synthTiltedWorldShake(pitchDownDeg: Double, startT: Double = 1.0, segDur: Double = 0.14, worldAmp: Double = 0.35, vertG: Double = 0.0) -> [HeadGestureSample] {
        let th = pitchDownDeg * .pi / 180.0
        let gx = 0.0, gy = sin(th), gz = -cos(th)
        let dt = 0.02
        var samples: [HeadGestureSample] = []
        var t = startT
        var p = -th, y = 0.0, r = 0.0
        for sign in [1.0, -1.0, 1.0] {
            let steps = max(2, Int((segDur / dt).rounded()))
            for i in 1 ... steps {
                t += dt
                let u = Double(i) / Double(steps)
                let wWorld = sign * (worldAmp / segDur) * (.pi / 2.0) * sin(.pi * u)
                // 局部陀螺读数被静态低头角劈成 rotZ = w*cos(th), rotY = -w*sin(th)
                let rx = 0.08 * wWorld // 模拟真实轻微点头抖动
                let ry = -wWorld * sin(th)
                let rz = wWorld * cos(th)
                p += rx * dt
                y += rz * dt
                r += ry * dt
                let va = vertG * sin(2.0 * .pi * 2.5 * t)
                samples.append(HeadGestureSample(
                    timestamp: t, pitch: p, yaw: y, roll: r,
                    rotX: rx, rotY: ry, rotZ: rz,
                    verticalAccelG: va,
                    gravityX: gx, gravityY: gy, gravityZ: gz
                ))
            }
        }
        return samples
    }

    for deg in [30.0, 45.0, 60.0] {
        var cTilt = HeadGestureClassifier()
        let th = deg * .pi / 180.0
        let gx = 0.0, gy = sin(th), gz = -cos(th)
        for i in 0 ..< 15 {
            _ = cTilt.process(HeadGestureSample(
                timestamp: 0.02 * Double(i), pitch: -th, yaw: 0, roll: 0,
                rotX: 0, rotY: 0, rotZ: 0,
                gravityX: gx, gravityY: gy, gravityZ: gz
            ))
        }
        let res = feed(&cTilt, synthTiltedWorldShake(pitchDownDeg: deg, startT: 1.0, segDur: 0.14, worldAmp: 0.35))
        check(res.events.count == 1 && res.events[0].kind == .shake,
              "低头 \(Int(deg))° 纯左右摇头应稳稳识别 shake（无 wobble/nod 串类），实际 \(res.events) / \(res.rejections)")
        if let ev = res.events.first {
            check(ev.dominanceRatio > 5.0,
                  "低头 \(Int(deg))° 投影后 shake ratio 应远高于 2.05，实际 \(ev.dominanceRatio)")
        }
    }

    // (c) 低头 45° 下纯点头与纯摆头均正常识别且不串类 shake
    do {
        let deg = 45.0
        let th = deg * .pi / 180.0
        let gx = 0.0, gy = sin(th), gz = -cos(th)
        let dt = 0.02

        var cTiltNod = HeadGestureClassifier()
        for i in 0 ..< 15 {
            _ = cTiltNod.process(HeadGestureSample(timestamp: 0.02 * Double(i), pitch: -th, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: gx, gravityY: gy, gravityZ: gz))
        }
        var nodSamples: [HeadGestureSample] = []
        var t = 1.0, p = -th
        for sign in [-1.0, 1.0, -1.0] {
            for i in 1 ... 8 {
                t += dt
                let rx = sign * (0.20 / 0.16) * (.pi / 2.0) * sin(.pi * Double(i) / 8.0)
                p += rx * dt
                nodSamples.append(HeadGestureSample(timestamp: t, pitch: p, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0, gravityX: gx, gravityY: gy, gravityZ: gz))
            }
        }
        let rNod = feed(&cTiltNod, nodSamples)
        check(rNod.events.count == 1 && rNod.events[0].kind == .nod, "低头 45° 纯点头应识别 nod，实际 \(rNod.events)")

        var cTiltWob = HeadGestureClassifier()
        for i in 0 ..< 15 {
            _ = cTiltWob.process(HeadGestureSample(timestamp: 0.02 * Double(i), pitch: -th, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: gx, gravityY: gy, gravityZ: gz))
        }
        var wobSamples: [HeadGestureSample] = []
        t = 1.0
        var y = 0.0, r = 0.0
        for sign in [1.0, -1.0, 1.0] {
            for i in 1 ... 8 {
                t += dt
                let wW = sign * (0.22 / 0.16) * (.pi / 2.0) * sin(.pi * Double(i) / 8.0)
                let ry = wW * cos(th), rz = wW * sin(th)
                y += rz * dt; r += ry * dt
                wobSamples.append(HeadGestureSample(timestamp: t, pitch: -th, yaw: y, roll: r, rotX: 0, rotY: ry, rotZ: rz, gravityX: gx, gravityY: gy, gravityZ: gz))
            }
        }
        let rWob = feed(&cTiltWob, wobSamples)
        check(rWob.events.count == 1 && rWob.events[0].kind == .wobble, "低头 45° 纯摆头应识别 wobble，实际 \(rWob.events)")
    }

    // (d) 原地快速连续猛烈摇头（4–6 rad/s）伴随偏心离心加速度 (0.25g) + 耳机误报 walking=true → 不误触走路抑制！
    do {
        var cSpin = HeadGestureClassifier()
        let th = 45.0 * .pi / 180.0
        let gx = 0.0, gy = sin(th), gz = -cos(th)
        for i in 0 ..< 15 {
            _ = cSpin.process(HeadGestureSample(timestamp: 0.02 * Double(i), pitch: -th, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: gx, gravityY: gy, gravityZ: gz))
        }
        // 先连续猛烈甩头 2.2s（模拟 10:23:14–10:23:17 高速 4.5 rad/s 伴 0.24g 离心加速度），期间耳机误报 walking=true
        var spinPre: [HeadGestureSample] = []
        var t = 1.0
        for i in 1 ... 110 {
            t = 1.0 + Double(i) * 0.02
            let wWorld = 4.8 * sin(2.0 * .pi * 2.2 * (t - 1.0))
            let va = 0.24 * sin(2.0 * .pi * 2.2 * (t - 1.0))
            spinPre.append(HeadGestureSample(
                timestamp: t, pitch: -th, yaw: 0, roll: 0,
                rotX: 0.1, rotY: -wWorld * sin(th), rotZ: wWorld * cos(th),
                verticalAccelG: va,
                gravityX: gx, gravityY: gy, gravityZ: gz
            ))
        }
        _ = feed(&cSpin, spinPre)
        check(cSpin.isRecentHighSpinArtifact(at: t), "高速原地甩头窗口应被识别为旋转伪影")
        // 模拟耳机活动分类器上升沿误报 walking=true（手机未报）→ 必须被忽略
        let accepted = cSpin.setOSWalking(true, source: .headphone, at: t)
        check(!accepted, "高速原地甩头期间耳机单方 walking=true 上升沿误报必须被拦截")
        // 短暂停顿 0.35s 重武装后再做一次干净的 45° 低头摇头 → 绝不应被走路抑制拦截！
        for i in 1 ... 22 {
            t += 0.02
            _ = cSpin.process(HeadGestureSample(timestamp: t, pitch: -th, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: gx, gravityY: gy, gravityZ: gz))
        }
        let rAfterSpin = feed(&cSpin, synthTiltedWorldShake(pitchDownDeg: 45.0, startT: t, segDur: 0.14, worldAmp: 0.35, vertG: 0.20))
        check(rAfterSpin.events.contains { $0.kind == .shake },
              "原地快速甩头后即使耳机误报 walking=true 也不应被走路抑制锁死，实际 \(rAfterSpin.events) / \(rAfterSpin.rejections)")
        check(!rAfterSpin.rejections.contains { $0.reason == .walkingGait },
              "原地甩头伪影不应产生 walkingGait 拒因，实际 \(rAfterSpin.rejections)")
    }
}

print("HeadGestureDetectorTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
