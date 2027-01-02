// 跑法：python3 tools/run-offline-tests.py HeadGestureDetectorTests
// deps: HeadGestureConfig.swift HeadGestureFilters.swift HeadGestureGait.swift HeadGestureClassifier.swift HeadGestureAnswer.swift HeadGestureTelemetry.swift
import Foundation

// 独立离线测试（和 HeadGestureDetector.swift 一起编）
// 覆盖：1-Euro Filter 平滑、重力对齐 3D 正交投影与奇异点保护、极简四步判定（平视/低头 30°–60° 摇头、慢摇不漏、
// 轻幅点头/摆头、三轴防串类、0.8s 统一冷却）、单一走路总开关与高速甩头防误触、冻结保留的一圈半画圈、
// 默认模式与无手模式一统一映射、DEBUG 引用气泡与提示音。

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if cond() {
        passed += 1
    } else {
        failed += 1
        print("FAIL [L\(line)]: \(msg)")
    }
}

func deg(_ d: Double) -> Double { d * .pi / 180.0 }

func feed(_ c: inout HeadGestureClassifier, _ samples: [HeadGestureSample]) -> HeadGestureStepOutput {
    var total = HeadGestureStepOutput()
    for s in samples {
        let out = c.process(s)
        total.events.append(contentsOf: out.events)
        total.rejections.append(contentsOf: out.rejections)
    }
    return total
}

func prime(_ c: inout HeadGestureClassifier, pitchDownDeg: Double = 0.0, durationSec: Double = 0.30) {
    let th = deg(pitchDownDeg)
    let gx: Double? = pitchDownDeg == 0 ? 0.0 : 0.0
    let gy: Double? = sin(th)
    let gz: Double? = -cos(th)
    let steps = max(1, Int((durationSec / 0.02).rounded()))
    for i in 0 ..< steps {
        _ = c.process(HeadGestureSample(
            timestamp: Double(i) * 0.02,
            pitch: -th, yaw: 0, roll: 0,
            rotX: 0, rotY: 0, rotZ: 0,
            gravityX: gx, gravityY: gy, gravityZ: gz
        ))
    }
}

func synthTiltedAxisGesture(
    axis: HeadGestureKind,
    pitchDownDeg: Double = 0.0,
    startT: Double = 1.0,
    segDur: Double = 0.16,
    worldAmp: Double = 0.25,
    segments: [Double] = [1.0, -1.0, 1.0],
    pauseSec: Double = 0.0,
    otherCoupling: Double = 0.0,
    vertG: Double = 0.0
) -> [HeadGestureSample] {
    let th = deg(pitchDownDeg)
    let gx = 0.0, gy = sin(th), gz = -cos(th)
    // 世界正交基在耳机局部坐标下的向量：
    // ê_nod = (1, 0, 0), ê_wobble = (0, cos(th), sin(th)), û_shake = (0, -sin(th), cos(th))
    let dt = 0.02
    var samples: [HeadGestureSample] = []
    var t = startT
    var p = -th, y = 0.0, r = 0.0
    for (idx, sign) in segments.enumerated() {
        let steps = max(2, Int((segDur / dt).rounded()))
        for i in 1 ... steps {
            t += dt
            let u = Double(i) / Double(steps)
            let wMain = sign * (worldAmp / segDur) * (.pi / 2.0) * sin(.pi * u)
            let wOther = wMain * otherCoupling
            let wN: Double
            let wW: Double
            let wS: Double
            switch axis {
            case .nod: (wN, wW, wS) = (wMain, wOther, wOther * 0.5)
            case .wobble: (wN, wW, wS) = (wOther, wMain, wOther * 0.5)
            case .shake: (wN, wW, wS) = (wOther, wOther * 0.5, wMain)
            default: (wN, wW, wS) = (0, 0, 0)
            }
            let rx = wN
            let ry = wW * cos(th) - wS * sin(th)
            let rz = wW * sin(th) + wS * cos(th)
            p += rx * dt
            y += rz * dt
            r += ry * dt
            let va = vertG * sin(2.0 * .pi * 2.0 * t)
            samples.append(HeadGestureSample(
                timestamp: t, pitch: p, yaw: y, roll: r,
                rotX: rx, rotY: ry, rotZ: rz,
                verticalAccelG: va,
                gravityX: gx, gravityY: gy, gravityZ: gz
            ))
        }
        if idx < segments.count - 1, pauseSec > 0 {
            let pSteps = Int((pauseSec / dt).rounded())
            for _ in 0 ..< pSteps {
                t += dt
                let va = vertG * sin(2.0 * .pi * 2.0 * t)
                samples.append(HeadGestureSample(
                    timestamp: t, pitch: p, yaw: y, roll: r,
                    rotX: 0, rotY: 0, rotZ: 0,
                    verticalAccelG: va,
                    gravityX: gx, gravityY: gy, gravityZ: gz
                ))
            }
        }
    }
    return samples
}

func synthCircle(
    durationSec: Double,
    freqHz: Double,
    rmsPitch: Double,
    rmsYaw: Double,
    rmsRoll: Double,
    pitchPhaseLeadDeg: Double,
    startPhaseDeg: Double = 0.0,
    startT: Double = 1.0,
    vertG: Double = 0.0
) -> [HeadGestureSample] {
    let dt = 0.02
    let steps = Int((durationSec / dt).rounded())
    let omega = 2.0 * .pi * freqHz
    let ampRateP = rmsPitch * sqrt(2.0)
    let ampRateY = rmsYaw * sqrt(2.0)
    let ampRateR = rmsRoll * sqrt(2.0)
    let leadRad = deg(pitchPhaseLeadDeg)
    let startPhaseRad = deg(startPhaseDeg)
    var pitch = 0.0, yaw = 0.0, roll = 0.0
    var out: [HeadGestureSample] = []
    for i in 0 ... steps {
        let lt = Double(i) * dt
        let t = startT + lt
        let phase = omega * lt + startPhaseRad
        let rz = ampRateY * cos(phase)
        let rx = ampRateP * cos(phase + leadRad)
        let ry = ampRateR * sin(phase)
        if i > 0 { pitch += rx * dt; yaw += rz * dt; roll += ry * dt }
        let va = vertG * sin(2.0 * .pi * 2.0 * t)
        out.append(HeadGestureSample(
            timestamp: t, pitch: pitch, yaw: yaw, roll: roll,
            rotX: rx, rotY: ry, rotZ: rz,
            verticalAccelG: va,
            gravityX: 0, gravityY: 0, gravityZ: -1
        ))
    }
    return out
}

// 1. 1-Euro Filter 平滑：高频 25Hz 毛刺显著衰减，同时 1.5Hz 有效摆头几乎无衰减、无明显滞后，时间跳变自动复位
do {
    var f = HeadGestureOneEuroFilter3D()
    let cfg = HeadGestureConfig.round2
    var rawNoiseMax = 0.0
    var filtNoiseMax = 0.0
    for i in 0 ..< 50 {
        let t = Double(i) * 0.02
        let raw = (i % 2 == 0 ? 0.40 : -0.40) // 25Hz 交替毛刺
        let out = f.filter(t: t, nod: raw, wobble: 0, shake: 0, config: cfg)
        if i >= 10 {
            rawNoiseMax = max(rawNoiseMax, abs(raw))
            filtNoiseMax = max(filtNoiseMax, abs(out.nod))
        }
    }
    check(filtNoiseMax < rawNoiseMax * 0.55,
          "1-Euro Filter 应明显压低 25Hz 高频毛刺（raw=\(rawNoiseMax), filt=\(filtNoiseMax)）")

    // 快速 1.5Hz 真信号（峰值 2.5 rad/s）保持 >85% 幅度
    f.reset()
    var filtSigPeak = 0.0
    for i in 0 ..< 60 {
        let t = Double(i) * 0.02
        let sig = 2.5 * sin(2.0 * .pi * 1.5 * t)
        let out = f.filter(t: t, nod: 0, wobble: 0, shake: sig, config: cfg)
        filtSigPeak = max(filtSigPeak, abs(out.shake))
    }
    check(filtSigPeak > 2.5 * 0.85, "1-Euro Filter 对 1.5Hz 真摆头峰值衰减应 <15%，实际 \(filtSigPeak)")

    // 时间跳变 >0.5s 自动复位不 NaN
    let jumped = f.filter(t: 10.0, nod: 1.2, wobble: -0.5, shake: 2.0, config: cfg)
    check(jumped.nod == 1.2 && jumped.wobble == -0.5 && jumped.shake == 2.0, "时间跳变应立即复位为当前值")
}

// 2. 重力对齐 3D 投影：0°/30°/45°/60°/88° 正交性、侧躺 85° 奇异点退化保护、零重力安全回退
do {
    for d in [0.0, 30.0, 45.0, 60.0, 88.0] {
        let th = deg(d)
        let gx = 0.0, gy = sin(th), gz = -cos(th)
        let pS = HeadGestureGravityProjection.project(
            rotX: 0, rotY: -4.0 * sin(th), rotZ: 4.0 * cos(th),
            gravityX: gx, gravityY: gy, gravityZ: gz
        )
        check(pS.usedGravity && abs(pS.omegaShake - 4.0) < 1e-6 && abs(pS.omegaNod) < 1e-6 && abs(pS.omegaWobble) < 1e-6,
              "低头 \(Int(d))° 纯水平摇头应 100% 落在 shake 轴，实际 \(pS)")

        let pN = HeadGestureGravityProjection.project(rotX: 2.5, rotY: 0, rotZ: 0, gravityX: gx, gravityY: gy, gravityZ: gz)
        check(abs(pN.omegaNod - 2.5) < 1e-6 && abs(pN.omegaShake) < 1e-6 && abs(pN.omegaWobble) < 1e-6,
              "低头 \(Int(d))° 纯点头应 100% 落在 nod 轴，实际 \(pN)")

        let pW = HeadGestureGravityProjection.project(
            rotX: 0, rotY: 2.0 * cos(th), rotZ: 2.0 * sin(th),
            gravityX: gx, gravityY: gy, gravityZ: gz
        )
        check(abs(pW.omegaWobble - 2.0) < 1e-6 && abs(pW.omegaShake) < 1e-6 && abs(pW.omegaNod) < 1e-6,
              "低头 \(Int(d))° 纯摆头应 100% 落在 wobble 轴，实际 \(pW)")
    }

    let pSide = HeadGestureGravityProjection.project(rotX: 3.0, rotY: 0.5, rotZ: -0.2, gravityX: -0.996, gravityY: 0.0, gravityZ: -0.087)
    check(pSide.usedGravity && pSide.omegaShake.isFinite && pSide.omegaNod.isFinite && pSide.omegaWobble.isFinite,
          "侧躺奇异点投影必须有限，实际 \(pSide)")
    check(abs(pSide.omegaShake - (3.0 * 0.996 - 0.2 * 0.087)) < 1e-3, "侧躺 ω_shake 应严格等于 ω · û")

    let pZero = HeadGestureGravityProjection.project(rotX: 1.1, rotY: 2.2, rotZ: 3.3, gravityX: 0.01, gravityY: 0, gravityZ: 0)
    check(!pZero.usedGravity && pZero.omegaNod == 1.1 && pZero.omegaWobble == 2.2 && pZero.omegaShake == 3.3,
          "无效重力应退回原始局部角速度")
}

// 3. 平视及低头 30°/45°/60° 纯左右摇头稳稳识别（无 nod/wobble 串类，ratio 远高于 1.95）
do {
    for d in [0.0, 30.0, 45.0, 60.0] {
        var c = HeadGestureClassifier()
        prime(&c, pitchDownDeg: d)
        let res = feed(&c, synthTiltedAxisGesture(
            axis: .shake, pitchDownDeg: d, startT: 1.0, segDur: 0.16, worldAmp: 0.34, otherCoupling: 0.08
        ))
        check(res.events.count == 1 && res.events[0].kind == .shake,
              "低头 \(Int(d))° 纯左右摇头应识别为 1 次 shake，实际 \(res.events) / \(res.rejections)")
        if let ev = res.events.first {
            check(ev.dominanceRatio > 5.0, "低头 \(Int(d))° 投影后 shake ratio 应 >5.0，实际 \(ev.dominanceRatio)")
            check(ev.detail.contains("walk=否"), "静止摇头应标明 walk=否，实际 \(ev.detail)")
        }
    }
}

// 4. 实证真摇头全通过（0.38–0.90s, 0.27–0.65 rad）+ 大幅/慢速「转头看路」拒绝（1.52s / 1.03 rad）
do {
    // (a) 09:42 / 10:34 / 10:52 真摇头实证 + 低头温和慢摇（<=0.95s, <=0.78 rad）全部稳稳通过
    for (label, d, segDur, amp, coupling) in [
        ("09:42真摇头(dur≈0.40s, amp=0.27)", 0.0, 0.16, 0.27, 0.15),
        ("10:52真摇头(dur≈0.42s, amp=0.40)", 35.0, 0.18, 0.40, 0.18),
        ("10:52真摇头(dur≈0.48s, amp=0.58)", 45.0, 0.20, 0.58, 0.15),
        ("10:34真摇头(dur≈0.38s, amp=0.65)", 45.0, 0.16, 0.65, 0.12),
        ("低头35°温和慢摇(dur≈0.76s, amp=0.32)", 35.0, 0.34, 0.32, 0.22),
    ] {
        var c = HeadGestureClassifier()
        prime(&c, pitchDownDeg: d)
        let res = feed(&c, synthTiltedAxisGesture(
            axis: .shake, pitchDownDeg: d, startT: 1.0, segDur: segDur, worldAmp: amp, otherCoupling: coupling
        ))
        check(res.events.count == 1 && res.events[0].kind == .shake,
              "\(label) 必须稳稳识别 shake，实际 \(res.events) / \(res.rejections)")
    }

    // (b) 11:55 误触复现：大幅慢速转头看路（1.52s / 1.03 rad）→ 必须拒绝
    var cLookBoth = HeadGestureClassifier()
    prime(&cLookBoth)
    let rLookBoth = feed(&cLookBoth, synthTiltedAxisGesture(
        axis: .shake, startT: 1.0, segDur: 0.66, worldAmp: 1.03, otherCoupling: 0.10
    ))
    check(rLookBoth.events.filter { $0.kind == .shake }.isEmpty,
          "11:55 大幅慢速转头看路(dur≈1.5s, amp=1.03rad)必须拒绝，实际 \(rLookBoth.events)")

    // (c) 单边超幅快速转头（dur≈0.50s <= 0.95s，但 amp=1.03 rad > 0.78 rad）→ 必须拒绝
    var cWideFast = HeadGestureClassifier()
    prime(&cWideFast)
    var wideFast = synthTiltedAxisGesture(axis: .shake, startT: 1.0, segDur: 0.24, worldAmp: 1.03, otherCoupling: 0.10)
    let wfEnd = wideFast.last!.timestamp
    for i in 1 ... 30 {
        wideFast.append(HeadGestureSample(timestamp: wfEnd + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1))
    }
    let rWideFast = feed(&cWideFast, wideFast)
    check(rWideFast.events.filter { $0.kind == .shake }.isEmpty,
          "单边大幅转头(amp=1.03rad > 0.78rad)必须拒绝，实际 \(rWideFast.events)")
    check(rWideFast.rejections.contains { $0.candidate == .shake && $0.reason == .outlier },
          "超幅转头应记录 outlier 被拒原因，实际 \(rWideFast.rejections)")

    // (d) 超时慢转头（amp=0.40 rad <= 0.78 rad，但两段耗时 ~1.20s > 0.95s）→ 必须拒绝
    var cSlowLook = HeadGestureClassifier()
    prime(&cSlowLook)
    let rSlowLook = feed(&cSlowLook, synthTiltedAxisGesture(
        axis: .shake, startT: 1.0, segDur: 0.56, worldAmp: 0.40, otherCoupling: 0.12
    ))
    check(rSlowLook.events.filter { $0.kind == .shake }.isEmpty,
          "超时慢速转头(dur>0.95s)必须拒绝，实际 \(rSlowLook.events)")
}

// 5. 低头 45° 纯点头、轻幅点头与摆头均正常识别，且三轴夹带耦合时不串类
do {
    var cNod = HeadGestureClassifier()
    prime(&cNod, pitchDownDeg: 45.0)
    let rNod = feed(&cNod, synthTiltedAxisGesture(
        axis: .nod, pitchDownDeg: 45.0, startT: 1.0, segDur: 0.16, worldAmp: 0.11, segments: [-1.0, 1.0, -1.0], otherCoupling: 0.20
    ))
    check(rNod.events.count == 1 && rNod.events[0].kind == .nod,
          "低头 45° 轻幅点头应识别 nod，实际 \(rNod.events) / \(rNod.rejections)")

    var cWob = HeadGestureClassifier()
    prime(&cWob, pitchDownDeg: 45.0)
    let rWob = feed(&cWob, synthTiltedAxisGesture(
        axis: .wobble, pitchDownDeg: 45.0, startT: 1.0, segDur: 0.18, worldAmp: 0.15, otherCoupling: 0.20
    ))
    check(rWob.events.count == 1 && rWob.events[0].kind == .wobble,
          "低头 45° 摆头应识别 wobble，实际 \(rWob.events) / \(rWob.rejections)")

    // 5b. wobble 收紧实证：300–700ms 真摆头通过（含 12:35 滤波真样本 2.87 rad/s / 520ms），
    //     18:56 / 18:59 两条停步慢歪误触（peak=1.00/0.86, dur=1140/1060ms）及单独超低速/超时慢歪均拒绝
    for (label, d, segDur, amp, coupling) in [
        ("11:57滤波真摆头(dur≈0.38s, amp=0.23)", 0.0, 0.16, 0.23, 0.22),
        ("12:35滤波真摆头(dur≈0.52s, amp=0.38)", 25.0, 0.22, 0.38, 0.18),
        ("温和真摆头(dur≈0.64s, amp=0.28)", 0.0, 0.28, 0.28, 0.20),
    ] {
        var cTrueWob = HeadGestureClassifier()
        prime(&cTrueWob, pitchDownDeg: d)
        let rTrueWob = feed(&cTrueWob, synthTiltedAxisGesture(
            axis: .wobble, pitchDownDeg: d, startT: 1.0, segDur: segDur, worldAmp: amp, otherCoupling: coupling
        ))
        check(rTrueWob.events.count == 1 && rTrueWob.events[0].kind == .wobble,
              "\(label) 必须稳稳通过 wobble，实际 \(rTrueWob.events) / \(rTrueWob.rejections)")
    }

    // 误触 1：18:56:13 类（peak≈1.00 rad/s, amp=0.23, dur≈1140ms, ratio≈1.77）→ 拒绝
    var cFalseWob1 = HeadGestureClassifier()
    prime(&cFalseWob1)
    let rFW1 = feed(&cFalseWob1, synthTiltedAxisGesture(
        axis: .wobble, startT: 1.0, segDur: 0.50, worldAmp: 0.32, otherCoupling: 0.45
    ))
    check(rFW1.events.filter { $0.kind == .wobble }.isEmpty,
          "18:56 误触 1 (peak≈1.00, dur≈1140ms) 必须被拒，实际 \(rFW1.events)")

    // 误触 2：18:59:44 类（peak≈0.86 rad/s, amp=0.32, dur≈1060ms, ratio≈2.16）→ 拒绝
    var cFalseWob2 = HeadGestureClassifier()
    prime(&cFalseWob2)
    let rFW2 = feed(&cFalseWob2, synthTiltedAxisGesture(
        axis: .wobble, startT: 1.0, segDur: 0.48, worldAmp: 0.27, otherCoupling: 0.35
    ))
    check(rFW2.events.filter { $0.kind == .wobble }.isEmpty,
          "18:59 误触 2 (peak≈0.86, dur≈1060ms) 必须被拒，实际 \(rFW2.events)")

    // 单独卡峰值：快但低速（dur≈0.60s <= 0.85s，peak≈0.96 < 1.10）→ 拒绝
    var cLowPeakWob = HeadGestureClassifier()
    prime(&cLowPeakWob)
    let rLPW = feed(&cLowPeakWob, synthTiltedAxisGesture(
        axis: .wobble, startT: 1.0, segDur: 0.28, worldAmp: 0.17, otherCoupling: 0.20
    ))
    check(rLPW.events.filter { $0.kind == .wobble }.isEmpty,
          "低速摆头 (peak<1.10 rad/s) 必须被拒，实际 \(rLPW.events)")

    // 单独卡时长：峰够高但拖长（peak≈1.30 >= 1.10，但两段耗时 ~1.00s > 0.85s）→ 拒绝
    var cSlowWob = HeadGestureClassifier()
    prime(&cSlowWob)
    let rSW = feed(&cSlowWob, synthTiltedAxisGesture(
        axis: .wobble, startT: 1.0, segDur: 0.48, worldAmp: 0.40, otherCoupling: 0.20
    ))
    check(rSW.events.filter { $0.kind == .wobble }.isEmpty,
          "超时慢摆头 (dur>0.85s) 必须被拒，实际 \(rSW.events)")

    // 5c. 12-27 09:45–09:49 nod 收紧实证（时长 <= 800ms、幅度 <= 0.20 rad）：
    //     第 5/6 次快速小幅真点头及 12-24 正常 500–700ms 小幅点头通过；第 1–4 次大幅/慢速误触全部拒绝并记「幅度过大 / 太慢」；wobble/shake/circle 参数不变
    for (label, segDur, amp) in [
        ("09:46:02真点头#5(dur≈280ms, amp=0.11)", 0.12, 0.11),
        ("09:46:03真点头#6(dur≈260ms, amp=0.13)", 0.11, 0.13),
        ("12-24正常小幅点头(dur≈600ms, amp=0.16)", 0.24, 0.16),
    ] {
        var cTrueNod = HeadGestureClassifier()
        prime(&cTrueNod)
        let rTN = feed(&cTrueNod, synthTiltedAxisGesture(
            axis: .nod, startT: 1.0, segDur: segDur, worldAmp: amp, segments: [-1.0, 1.0, -1.0], otherCoupling: 0.15
        ))
        check(rTN.events.count == 1 && rTN.events[0].kind == .nod,
              "\(label) 必须稳稳通过 nod，实际 \(rTN.events) / \(rTN.rejections)")
    }

    // 误触 #1–#3（#1 1200ms/0.60、#3 960ms/0.22 超时长且超幅；#2 780ms/0.27 时长内但超幅）→ 全部拒绝
    for (label, segDur, amp) in [
        ("09:45:09误触#1(dur≈1200ms, amp=0.60)", 0.52, 0.60),
        ("09:45:14误触#2(dur≈780ms, amp=0.27)", 0.34, 0.27),
        ("09:45:46误触#3(dur≈960ms, amp=0.22)", 0.42, 0.22),
    ] {
        var cFN = HeadGestureClassifier()
        prime(&cFN)
        var seq = synthTiltedAxisGesture(axis: .nod, startT: 1.0, segDur: segDur, worldAmp: amp, segments: [-1.0, 1.0, -1.0], otherCoupling: 0.15)
        let end = seq.last!.timestamp
        for i in 1 ... 30 {
            seq.append(HeadGestureSample(timestamp: end + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1))
        }
        let rFN = feed(&cFN, seq)
        check(rFN.events.filter { $0.kind == .nod }.isEmpty,
              "\(label) 必须被拒，实际 \(rFN.events)")
    }

    // 误触 #4（时长 <= 800ms 但幅度过大：dur≈420ms, amp=0.28 > 0.20）→ 拒绝并记「幅度过大」
    var cWideNod = HeadGestureClassifier()
    prime(&cWideNod)
    var wideNodSeq = synthTiltedAxisGesture(axis: .nod, startT: 1.0, segDur: 0.18, worldAmp: 0.28, segments: [-1.0, 1.0, -1.0], otherCoupling: 0.15)
    let wnEnd = wideNodSeq.last!.timestamp
    for i in 1 ... 30 {
        wideNodSeq.append(HeadGestureSample(timestamp: wnEnd + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1))
    }
    let rWN = feed(&cWideNod, wideNodSeq)
    check(rWN.events.filter { $0.kind == .nod }.isEmpty,
          "09:45:56 误触#4 (dur≈420ms, amp=0.28 > 0.20) 必须被拒，实际 \(rWN.events)")
    check(rWN.rejections.contains { $0.candidate == .nod && $0.reason == .excessiveAmplitude },
          "超幅点头应记「幅度过大」，实际 \(rWN.rejections)")

    // 单独卡时长：小幅够速但拖长超 800ms（amp=0.18 <= 0.20、peak>=0.85、段间停顿 0.18s <= 0.40s，总时长 > 800ms）→ 拒绝并记「太慢」
    var cSlowNod = HeadGestureClassifier()
    prime(&cSlowNod)
    var slowNodSeq = synthTiltedAxisGesture(axis: .nod, startT: 1.0, segDur: 0.24, worldAmp: 0.18, segments: [-1.0, 1.0, -1.0], pauseSec: 0.24, otherCoupling: 0.15)
    let snEnd = slowNodSeq.last!.timestamp
    for i in 1 ... 30 {
        slowNodSeq.append(HeadGestureSample(timestamp: snEnd + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1))
    }
    let rSN = feed(&cSlowNod, slowNodSeq)
    check(rSN.events.filter { $0.kind == .nod }.isEmpty,
          "小幅慢点头 (dur>800ms) 必须被拒，实际 \(rSN.events)")
    check(rSN.rejections.contains { $0.candidate == .nod && $0.reason == .tooSlow },
          "超时慢点头应记「太慢」，实际 \(rSN.rejections)")

    // 确认 wobble / shake / circle 门槛保持不变
    let cfgCheck = HeadGestureConfig.round2
    check(cfgCheck.nodMaxDurationSec == 0.80 && cfgCheck.nodMaxAmplitudeRad == 0.20
          && cfgCheck.wobblePeakRate == 1.10 && cfgCheck.wobbleMaxDurationSec == 0.85
          && cfgCheck.shakeMaxDurationSec == 0.95 && cfgCheck.shakeMaxAmplitudeRad == 0.78
          && cfgCheck.circleMinSweptAngleRad == 6.15,
          "收紧 nod 不应改动 wobble/shake/circle 门槛")
}

// 6. 误触拦截：扭头看一眼再回（仅 1 次零交叉）、段间停顿 >0.40s、单向偏头不回正、慢拧脖子、低纯度三轴混动、60s 说话轻晃
do {
    // (a) 扭头看一眼再回（仅 1 次零交叉）
    var cGlance = HeadGestureClassifier()
    prime(&cGlance)
    var glance = synthTiltedAxisGesture(axis: .shake, startT: 1.0, segDur: 0.24, worldAmp: 0.35, segments: [1.0, -1.0])
    let gEnd = glance.last!.timestamp
    for i in 1 ... 30 {
        glance.append(HeadGestureSample(timestamp: gEnd + Double(i) * 0.02, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1))
    }
    let rGlance = feed(&cGlance, glance)
    check(rGlance.events.isEmpty, "扭头看一眼再回（1 次零交叉）不应触发 shake，实际 \(rGlance.events)")

    // (b) 段间长停顿（0.55s > 0.40s）
    var cPause = HeadGestureClassifier()
    prime(&cPause)
    let rPause = feed(&cPause, synthTiltedAxisGesture(axis: .shake, startT: 1.0, segDur: 0.18, worldAmp: 0.30, segments: [1.0, -1.0, 1.0], pauseSec: 0.55))
    check(rPause.events.isEmpty, "段间停顿 0.55s 不应触发 shake，实际 \(rPause.events)")

    // (c) 单向偏头不回正（左-微顿-再左）
    var cMono = HeadGestureClassifier()
    prime(&cMono)
    let rMono = feed(&cMono, synthTiltedAxisGesture(axis: .shake, startT: 1.0, segDur: 0.20, worldAmp: 0.22, segments: [1.0, 1.0, 1.0], pauseSec: 0.06))
    check(rMono.events.isEmpty, "单向偏头未回正不应触发 shake，实际 \(rMono.events)")

    // (d) 慢拧脖子（peak < 0.70 rad/s 且总时长 > 1.6s）
    var cSlow = HeadGestureClassifier()
    prime(&cSlow)
    let rSlow = feed(&cSlow, synthTiltedAxisGesture(axis: .shake, startT: 1.0, segDur: 0.70, worldAmp: 0.25, segments: [1.0, -1.0, 1.0]))
    check(rSlow.events.isEmpty, "慢速活动脖子（>1.6s, peak≈0.56）不应触发 shake，实际 \(rSlow.events)")

    // (e) 低纯度三轴混动（ratio ≈ 1.5 < 1.95）
    var cMix = HeadGestureClassifier()
    prime(&cMix)
    let rMix = feed(&cMix, synthTiltedAxisGesture(axis: .shake, startT: 1.0, segDur: 0.16, worldAmp: 0.32, otherCoupling: 0.68))
    check(rMix.events.filter { $0.kind == .shake }.isEmpty, "低纯度三轴混动(ratio≈1.5)不应触发 shake，实际 \(rMix.events)")

    // (f) 60 秒正常说话微晃 0 误报
    var cSpeak = HeadGestureClassifier()
    prime(&cSpeak)
    var evs: [HeadGestureEvent] = []
    for i in 0 ..< 3000 {
        let t = 1.0 + Double(i) * 0.02
        let rx = deg(4.5) * 2.3 * cos(2.3 * t)
        let rz = deg(6.0) * 1.7 * cos(1.7 * t)
        let ry = deg(5.0) * 1.1 * cos(1.1 * t)
        evs.append(contentsOf: cSpeak.process(HeadGestureSample(
            timestamp: t, pitch: 0, yaw: 0, roll: 0, rotX: rx, rotY: ry, rotZ: rz, gravityX: 0, gravityY: 0, gravityZ: -1
        )).events)
    }
    check(evs.isEmpty, "60 秒正常说话微晃应 0 误报，实际 \(evs)")
}

// 7. 统一简单冷却 0.80s（0.8s 内余波吸收不连发；过 0.85s 后立刻可再触发）+ 单次模式开关兼容
do {
    var c = HeadGestureClassifier()
    prime(&c)
    let r1 = feed(&c, synthTiltedAxisGesture(axis: .nod, startT: 1.0, segDur: 0.14, worldAmp: 0.16, segments: [-1.0, 1.0, -1.0]))
    check(r1.events.count == 1 && r1.events[0].kind == .nod, "第一次点头应命中")
    let t1 = r1.events[0].timestamp

    // 冷却期内（+0.15s）连做一次点头 → 被 0.80s 简单冷却吸收
    let seq2 = synthTiltedAxisGesture(axis: .nod, startT: t1 + 0.15, segDur: 0.14, worldAmp: 0.15, segments: [-1.0, 1.0, -1.0])
    let r2 = feed(&c, seq2)
    check(r2.events.isEmpty, "0.80s 冷却期内不应重复触发，实际 \(r2.events)")

    // 补 50Hz 静止过渡帧到冷却结束（避免 280ms 时间戳跳变夸大首帧位移积分），再做一次快速小幅点头 → 立刻命中
    var tFill = seq2.last!.timestamp
    while tFill + 0.02 < t1 + 0.85 {
        tFill += 0.02
        _ = c.process(HeadGestureSample(timestamp: tFill, pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1))
    }
    let r3 = feed(&c, synthTiltedAxisGesture(axis: .nod, startT: t1 + 0.85, segDur: 0.14, worldAmp: 0.15, segments: [-1.0, 1.0, -1.0]))
    check(r3.events.count == 1 && r3.events[0].kind == .nod, "0.80s 冷却结束后应立即恢复识别，实际 \(r3.events) / \(r3.rejections)")

    // 单次模式（requireDoubleGesture = false）：1 次零交叉 + 回正即可触发
    var cSingle = HeadGestureClassifier(config: .singleMode)
    prime(&cSingle)
    let rS = feed(&cSingle, synthTiltedAxisGesture(axis: .nod, startT: 1.0, segDur: 0.16, worldAmp: 0.16, segments: [-1.0, 1.0]))
    check(rS.events.count == 1 && rS.events[0].kind == .nod, "单次模式下一次往返应触发 nod，实际 \(rS.events)")
}

// 8. 走路抑制单一总开关：真走路（OS walking 或 竖直步频冲击）统一抑制 nod/shake/wobble/circle，高速甩头伪影不误触走路
do {
    // (a) OS walking=true 统一抑制 nod / shake / wobble / circleULDR
    for kind in [HeadGestureKind.nod, .shake, .wobble] {
        var cw = HeadGestureClassifier()
        prime(&cw)
        cw.setOSWalking(true, source: .phone, at: 0.1)
        let amp: Double = (kind == .nod) ? 0.14 : 0.30
        let res = feed(&cw, synthTiltedAxisGesture(axis: kind, startT: 1.0, segDur: 0.14, worldAmp: amp))
        check(res.events.isEmpty, "OS 走路态总开关必须拦截 \(kind.rawValue)，实际 \(res.events)")
        check(res.rejections.contains { $0.candidate == kind && $0.reason == .walkingGait },
              "OS 走路态拦截 \(kind.rawValue) 应记 走路抑制，实际 \(res.rejections)")
    }

    // (b) 纯竖直脚步冲击（无 OS 信号，2Hz 0.25g 步态前窗）统一抑制 nod / shake / wobble
    var cVert = HeadGestureClassifier()
    prime(&cVert)
    var walkWarmup: [HeadGestureSample] = []
    for i in 0 ..< 120 {
        let t = 1.0 + Double(i) * 0.02
        let rx = 0.8 * cos(2.0 * .pi * 2.0 * t)
        let va = 0.25 * sin(2.0 * .pi * 2.0 * t)
        walkWarmup.append(HeadGestureSample(timestamp: t, pitch: 0, yaw: 0, roll: 0, rotX: rx, rotY: 0, rotZ: 0, verticalAccelG: va, gravityX: 0, gravityY: 0, gravityZ: -1))
    }
    let rWarm = feed(&cVert, walkWarmup)
    check(rWarm.events.isEmpty, "纯 2Hz 竖直步频走路起伏不应误触，实际 \(rWarm.events)")
    let rWalkShake = feed(&cVert, synthTiltedAxisGesture(axis: .shake, startT: 3.5, segDur: 0.14, worldAmp: 0.32, vertG: 0.25))
    check(rWalkShake.events.isEmpty && rWalkShake.rejections.contains { $0.candidate == .shake && $0.reason == .walkingGait },
          "竖直步频走路态总开关应拦截 shake 并记 走路抑制，实际 \(rWalkShake.events) / \(rWalkShake.rejections)")

    // (c) 原地 4.8 rad/s 高速连续甩头 + 0.24g 偏心离心加速度 + 耳机单方误报 walking=true → 绝不误触走路抑制！
    var cSpin = HeadGestureClassifier()
    prime(&cSpin, pitchDownDeg: 45.0)
    let th = deg(45.0)
    let gx = 0.0, gy = sin(th), gz = -cos(th)
    var t = 1.0
    for i in 1 ... 110 {
        t = 1.0 + Double(i) * 0.02
        let wWorld = 4.8 * sin(2.0 * .pi * 2.2 * (t - 1.0))
        let va = 0.24 * sin(2.0 * .pi * 2.2 * (t - 1.0))
        _ = cSpin.process(HeadGestureSample(
            timestamp: t, pitch: -th, yaw: 0, roll: 0,
            rotX: 0.1, rotY: -wWorld * sin(th), rotZ: wWorld * cos(th),
            verticalAccelG: va, gravityX: gx, gravityY: gy, gravityZ: gz
        ))
    }
    check(cSpin.isRecentHighSpinArtifact(at: t), "高速原地甩头窗口应识别为旋转伪影")
    let accepted = cSpin.setOSWalking(true, source: .headphone, at: t)
    check(!accepted, "高速原地甩头期间耳机单方 walking=true 上升沿误报必须拦截")
    // 过 0.85s 冷却后做一次低头 45° 摇头 → 正常命中，0 走路抑制
    for i in 1 ... 45 {
        t += 0.02
        _ = cSpin.process(HeadGestureSample(timestamp: t, pitch: -th, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0, gravityX: gx, gravityY: gy, gravityZ: gz))
    }
    let rAfter = feed(&cSpin, synthTiltedAxisGesture(axis: .shake, pitchDownDeg: 45.0, startT: t, segDur: 0.16, worldAmp: 0.34, vertG: 0.20))
    check(rAfter.events.contains { $0.kind == .shake } && !rAfter.rejections.contains { $0.reason == .walkingGait },
          "原地高速甩头伪影不应误触走路抑制，实际 \(rAfter.events) / \(rAfter.rejections)")
}

// 9. 画圈（完整一圈 360°，保留全部防护）：完整一圈通过、240°/290° 残圈与扁弧/小面积拒绝、2.8s 冷却、走路总开关拦截、画圈后 1.5s 抑制 shake 余波
do {
    // (a) 稳态静坐 3s 后：240° (0.67 圈) 与 290° (0.80 圈) 残圈拒，完整一圈 (1.00 圈 / 360°) 命中 circleULDR 且不串类 nod/shake/wobble
    var baseC = HeadGestureClassifier()
    prime(&baseC, durationSec: 3.0)
    for (turns, expectHit) in [(0.67, false), (0.80, false), (1.00, true)] {
        var c = baseC
        var seq = synthCircle(durationSec: turns / 0.68, freqHz: 0.68, rmsPitch: 0.88, rmsYaw: 0.88, rmsRoll: 0.40, pitchPhaseLeadDeg: 89.0, startT: 3.0)
        let end = seq.last!
        for i in 1 ... 18 {
            seq.append(HeadGestureSample(timestamp: end.timestamp + Double(i) * 0.02, pitch: end.pitch, yaw: end.yaw, roll: end.roll, rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1))
        }
        let r = feed(&c, seq)
        let wrong = r.events.filter { $0.kind == .nod || $0.kind == .shake || $0.kind == .wobble || $0.kind == .circleURDL }
        check(wrong.isEmpty, "画圈(\(turns)圈)不应串类其他手势，实际 \(wrong)")
        let hits = r.events.filter { $0.kind == .circleULDR }.count
        check(expectHit ? hits == 1 : hits == 0,
              "稳态画圈 \(turns) 圈期望命中=\(expectHit)，实际 \(r.events)")
    }

    // (b) 13s 连续画圈（下界 0.72 rad/s & 反方向）+ 2.8s 冷却间隔
    var cLong = HeadGestureClassifier()
    prime(&cLong)
    let rLong = feed(&cLong, synthCircle(durationSec: 13.0, freqHz: 0.66, rmsPitch: 0.72, rmsYaw: 0.75, rmsRoll: 0.36, pitchPhaseLeadDeg: 89.0))
    let uldrEvs = rLong.events.filter { $0.kind == .circleULDR }
    check(uldrEvs.count >= 2 && (uldrEvs[1].timestamp - uldrEvs[0].timestamp) >= 2.80,
          "13s 连续画圈应多次命中且受 2.8s 冷却防刷屏，实际 \(uldrEvs)")

    var cRev = HeadGestureClassifier()
    prime(&cRev)
    let rRev = feed(&cRev, synthCircle(durationSec: 13.0, freqHz: 0.71, rmsPitch: 0.95, rmsYaw: 0.92, rmsRoll: 0.45, pitchPhaseLeadDeg: -103.0))
    check(rRev.events.filter { $0.kind == .circleURDL }.count >= 2 && rRev.events.filter { $0.kind == .circleULDR }.isEmpty,
          "反方向画圈应识别 circleURDL，实际 \(rRev.events)")

    // (c) 扁弧 & 小面积擦边弧 & 走路态全部拒绝
    var cFlat = HeadGestureClassifier()
    prime(&cFlat)
    let rFlat = feed(&cFlat, synthCircle(durationSec: 2.2, freqHz: 0.68, rmsPitch: 0.68, rmsYaw: 1.40, rmsRoll: 0.40, pitchPhaseLeadDeg: 89.0))
    check(rFlat.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty, "扁弧应拒绝，实际 \(rFlat.events)")

    var cTiny = HeadGestureClassifier()
    prime(&cTiny)
    let rTiny = feed(&cTiny, synthCircle(durationSec: 2.2, freqHz: 0.68, rmsPitch: 0.48, rmsYaw: 0.48, rmsRoll: 0.18, pitchPhaseLeadDeg: 89.0))
    check(rTiny.events.filter { $0.kind == .circleULDR || $0.kind == .circleURDL }.isEmpty, "小面积擦边弧应拒绝，实际 \(rTiny.events)")

    var cWalkCir = HeadGestureClassifier()
    prime(&cWalkCir)
    cWalkCir.setOSWalking(true, source: .headphone, at: 0.5)
    let rWalkCir = feed(&cWalkCir, synthCircle(durationSec: 2.2, freqHz: 0.68, rmsPitch: 0.95, rmsYaw: 0.95, rmsRoll: 0.40, pitchPhaseLeadDeg: 89.0))
    check(rWalkCir.events.isEmpty && rWalkCir.rejections.contains { $0.candidate == .circleULDR && $0.reason == .walkingGait },
          "走路态应抑制 circleULDR 并记 走路抑制，实际 \(rWalkCir.events) / \(rWalkCir.rejections)")

    // (d) 画圈后 1.5s 内抑制 shake 收势余波，冷却后恢复
    var cPost = HeadGestureClassifier()
    prime(&cPost)
    let rCir = feed(&cPost, synthCircle(durationSec: 2.0, freqHz: 0.68, rmsPitch: 0.90, rmsYaw: 0.90, rmsRoll: 0.40, pitchPhaseLeadDeg: 89.0))
    check(rCir.events.contains { $0.kind == .circleULDR }, "应先触发 circleULDR")
    let circleAt = rCir.events.first(where: { $0.kind == .circleULDR })!.timestamp
    let rTail = feed(&cPost, synthTiltedAxisGesture(axis: .shake, startT: circleAt + 0.90, segDur: 0.14, worldAmp: 0.34))
    check(rTail.events.filter { $0.kind == .shake }.isEmpty, "画圈后 1.5s 内不应触发 shake 余波，实际 \(rTail.events)")
    // 50Hz 正常静止过渡 0.50s 越过 1.5s 冷却后，再做真摇头应恢复
    for i in 1 ... 25 {
        _ = cPost.process(HeadGestureSample(
            timestamp: circleAt + 1.34 + Double(i) * 0.02,
            pitch: 0, yaw: 0, roll: 0, rotX: 0, rotY: 0, rotZ: 0,
            gravityX: 0, gravityY: 0, gravityZ: -1
        ))
    }
    let rAfter = feed(&cPost, synthTiltedAxisGesture(axis: .shake, startT: circleAt + 1.86, segDur: 0.14, worldAmp: 0.34))
    check(rAfter.events.count == 1 && rAfter.events[0].kind == .shake, "画圈冷却结束后 shake 应恢复，实际 \(rAfter.events) / \(rAfter.rejections)")

    // (e) 方向对称性钉死（Chris 12-27 19:05）：
    // - 点头先抬头(+)与先低头(-)、摇头先左(+)与先右(-)、摆头先左(+)与先右(-)，均需一视同仁触发且不串类；
    // - 画圈从上/左/下/右四个起笔点（0° / 90° / 180° / 270°）画满一圈，同一旋转方向均能准确识别。
    let axisSpecs: [(HeadGestureKind, Double, Double, String)] = [
        (.nod,    0.13, 0.14, "点头"),
        (.shake,  0.34, 0.15, "摇头"),
        (.wobble, 0.24, 0.15, "摆头"),
    ]
    for (axis, amp, segDur, name) in axisSpecs {
        for (segs, dirLabel) in [([1.0, -1.0, 1.0], "正向起笔"), ([-1.0, 1.0, -1.0], "反向起笔")] {
            var cSym = HeadGestureClassifier()
            prime(&cSym)
            let rSym = feed(&cSym, synthTiltedAxisGesture(axis: axis, startT: 1.0, segDur: segDur, worldAmp: amp, segments: segs))
            check(rSym.events.count == 1 && rSym.events[0].kind == axis,
                  "\(name)（\(dirLabel)）应准确触发 \(axis.rawValue)，实际 \(rSym.events) / \(rSym.rejections)")
        }
    }

    // 同一套对称性在「手势要做完整=关」(minRev=1) 下也成立
    for (axis, amp, segDur, name) in axisSpecs {
        for (segs, dirLabel) in [([1.0, -1.0], "半动正向"), ([-1.0, 1.0], "半动反向")] {
            var cHalf = HeadGestureClassifier(config: .singleMode)
            prime(&cHalf)
            let rHalf = feed(&cHalf, synthTiltedAxisGesture(axis: axis, startT: 1.0, segDur: segDur, worldAmp: amp, segments: segs))
            check(rHalf.events.count == 1 && rHalf.events[0].kind == axis,
                  "\(name)（完整关/\(dirLabel)）应准确触发 \(axis.rawValue)，实际 \(rHalf.events) / \(rHalf.rejections)")
        }
    }

    // 画圈 4 个起点（上 / 左 / 下 / 右：startPhaseDeg = 0° / 90° / 180° / 270°）：
    // - 正向（上→左→下→右）从任意起点开始均唯一识别 circleULDR，并在头部控制档触发重播；
    // - 反方向从任意起点开始均唯一识别 circleURDL，并在头部控制档只记日志、绝不触发任何动作（Chris 12-27 19:16 确认）。
    let circleRoom = HeadGestureAnswerRoomState(
        room: "jarvis", isActiveRoom: true, connected: true, botOn: false,
        wait: "", opts: [], optl: [],
        logID: "cir-1", voicePlaying: false, holdingToTalk: false
    )
    let startPoints: [(Double, String)] = [(0.0, "上起点"), (90.0, "左起点"), (180.0, "下起点"), (270.0, "右起点")]
    for (phaseDeg, label) in startPoints {
        var cUldr = HeadGestureClassifier()
        prime(&cUldr, durationSec: 3.0)
        var seqUldr = synthCircle(
            durationSec: 1.05 / 0.68, freqHz: 0.68,
            rmsPitch: 0.88, rmsYaw: 0.88, rmsRoll: 0.40,
            pitchPhaseLeadDeg: 89.0, startPhaseDeg: phaseDeg, startT: 3.0
        )
        let lastU = seqUldr.last!
        for i in 1 ... 18 {
            seqUldr.append(HeadGestureSample(
                timestamp: lastU.timestamp + Double(i) * 0.02,
                pitch: lastU.pitch, yaw: lastU.yaw, roll: lastU.roll,
                rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1
            ))
        }
        let rU = feed(&cUldr, seqUldr)
        let wrongU = rU.events.filter { $0.kind != .circleULDR }
        check(rU.events.filter { $0.kind == .circleULDR }.count == 1 && wrongU.isEmpty,
              "画圈正向（\(label) \(Int(phaseDeg))°）应唯一识别 circleULDR，实际 \(rU.events)")
        var armerU = HeadGestureAnswerArmer(mode: .headControl, toggles: .allOn)
        let actsU = rU.events.flatMap { armerU.handleGesture($0.kind, rooms: [circleRoom], now: $0.timestamp) }
        check(actsU.contains(.replay(room: "jarvis")),
              "画圈正向（\(label) \(Int(phaseDeg))°）在头部控制档应触发重播，实际 \(actsU)")

        var cUrdl = HeadGestureClassifier()
        prime(&cUrdl, durationSec: 3.0)
        var seqUrdl = synthCircle(
            durationSec: 1.05 / 0.68, freqHz: 0.68,
            rmsPitch: 0.90, rmsYaw: 0.90, rmsRoll: 0.40,
            pitchPhaseLeadDeg: -103.0, startPhaseDeg: phaseDeg, startT: 3.0
        )
        let lastR = seqUrdl.last!
        for i in 1 ... 18 {
            seqUrdl.append(HeadGestureSample(
                timestamp: lastR.timestamp + Double(i) * 0.02,
                pitch: lastR.pitch, yaw: lastR.yaw, roll: lastR.roll,
                rotX: 0, rotY: 0, rotZ: 0, gravityX: 0, gravityY: 0, gravityZ: -1
            ))
        }
        let rR = feed(&cUrdl, seqUrdl)
        let wrongR = rR.events.filter { $0.kind != .circleURDL }
        check(rR.events.filter { $0.kind == .circleURDL }.count == 1 && wrongR.isEmpty,
              "画圈反向（\(label) \(Int(phaseDeg))°）应唯一识别 circleURDL，实际 \(rR.events)")
        var armerR = HeadGestureAnswerArmer(mode: .headControl, toggles: .allOn)
        let actsR = rR.events.flatMap { armerR.handleGesture($0.kind, rooms: [circleRoom], now: $0.timestamp) }
        let hasActionR = actsR.contains { act in
            if case .log = act { return false }
            return true
        }
        check(!hasActionR && !actsR.isEmpty,
              "画圈反向（\(label) \(Int(phaseDeg))°）在头部控制档必须只记日志不触发动作，实际 \(actsR)")
    }
}

// 10. 三档语音模式（默认模式 / 语音常开 / 头部控制）+ 四手势独立勾选 + DEBUG 引用气泡、提示音、采样率审计
do {
    func hasSideEffect(_ actions: [HeadGestureAnswerArmer.Action]) -> Bool {
        actions.contains { action in
            switch action {
            case .send, .startTalking, .stopTalking, .skipAudio, .replay: return true
            case .log: return false
            }
        }
    }

    check(!HeadGestureMode.defaultMode.enablesHeadControl && HeadGestureMode.defaultMode.displayName == "默认模式", "默认模式不响应手势")
    check(!HeadGestureMode.voiceAlwaysOn.enablesHeadControl && HeadGestureMode.voiceAlwaysOn.displayName == "语音常开", "语音常开不响应手势")
    check(HeadGestureMode.headControl.enablesHeadControl && HeadGestureMode.headControl.displayName == "头部控制", "头部控制响应勾选手势")
    check(HeadGestureToggles().enabledCount == 4, "四个手势默认应全部勾上")

    let withCard3 = HeadGestureAnswerRoomState(
        room: "tiemu", isActiveRoom: true, connected: true, botOn: false,
        wait: "继续吗？", opts: ["按推荐继续", "先停一下", "换方案"], optl: ["继续", "先停", "换方案"],
        logID: "std-1", voicePlaying: true, holdingToTalk: false
    )
    let silentWithCard1 = HeadGestureAnswerRoomState(
        room: "tiemu", isActiveRoom: true, connected: true, botOn: false,
        wait: "就这么办？", opts: ["按推荐办"], optl: ["推荐办"],
        logID: "std-2", voicePlaying: false, holdingToTalk: false
    )
    let noCardPlaying = HeadGestureAnswerRoomState(
        room: "tiemu", isActiveRoom: true, connected: true, botOn: false,
        wait: "", opts: [], optl: [],
        logID: "std-3", voicePlaying: true, holdingToTalk: false
    )
    let recordingCard = HeadGestureAnswerRoomState(
        room: "tiemu", isActiveRoom: true, connected: true, botOn: false,
        wait: "继续吗？", opts: ["按推荐继续", "先停一下"], optl: ["继续", "先停"],
        logID: "std-1", voicePlaying: true, holdingToTalk: true
    )

    // (a) 默认模式 & 语音常开：所有手势一律只记日志，不武装选项卡，不触发任何动作
    for passiveMode in [HeadGestureMode.defaultMode, HeadGestureMode.voiceAlwaysOn] {
        var passiveArmer = HeadGestureAnswerArmer(mode: passiveMode, toggles: .allOn)
        _ = passiveArmer.reconcile(rooms: [withCard3], now: 100.0)
        check(!passiveArmer.isArmed, "\(passiveMode.displayName)下不应武装选项卡")
        for g in [HeadGestureKind.nod, .shake, .wobble, .circleULDR, .circleURDL] {
            let res = passiveArmer.handleGesture(g, rooms: [withCard3], now: 101.0)
            check(!hasSideEffect(res), "\(passiveMode.displayName)下 \(g.rawValue) 必须仅记日志，实际 \(res)")
            check(HeadGestureDebugLine.summarizeOutcome(kind: g, actions: res, mode: passiveMode).summary == "仅记录",
                  "\(passiveMode.displayName)下 \(g.rawValue) DEBUG 摘要应为仅记录")
        }
        let recNod = passiveArmer.handleGesture(.nod, rooms: [recordingCard], now: 102.0)
        check(!hasSideEffect(recNod), "\(passiveMode.displayName)下录音中点头也不应触发 stopTalking")
    }

    // (b) 头部控制（四项全勾）：点头说话/发送、摇头跳过、摆头选推荐项 opts[0]、画圈重播
    var armer = HeadGestureAnswerArmer(mode: .headControl, toggles: .allOn)
    _ = armer.reconcile(rooms: [withCard3], now: 100.0)
    check(armer.isArmed, "头部控制+摆头勾选时有选项卡应武装")
    check(armer.handleGesture(.nod, rooms: [withCard3], now: 101.0).contains(.startTalking(room: "tiemu")), "头部控制点头应开始说话")
    check(armer.handleGesture(.shake, rooms: [withCard3], now: 102.0).contains(.skipAudio(room: "tiemu")), "头部控制摇头播放中应跳过音频")
    check(!hasSideEffect(armer.handleGesture(.shake, rooms: [silentWithCard1], now: 102.5)), "头部控制无音频在播时摇头应忽略")
    check(armer.handleGesture(.circleULDR, rooms: [withCard3], now: 103.0).contains(.replay(room: "tiemu")), "头部控制画圈(上左下右)应重播")
    check(!hasSideEffect(armer.handleGesture(.circleURDL, rooms: [withCard3], now: 103.5)), "头部控制反方向画圈应仅记日志")
    check(armer.handleGesture(.wobble, rooms: [withCard3], now: 104.0).contains(.send(room: "tiemu", gesture: .wobble, text: "按推荐继续", label: "继续")),
          "头部控制摆头应选推荐项 opts[0]")
    check(!armer.isArmed, "摆头发送后应解除武装")
    _ = armer.reconcile(rooms: [withCard3], now: 104.5)
    check(!armer.isArmed, "同一 waitKey 摆头发送后不应重复武装")

    // 录音中：点头发送，其余禁用
    check(armer.handleGesture(.nod, rooms: [recordingCard], now: 105.0).contains(.stopTalking(room: "tiemu")), "头部控制录音中点头应结束发送")
    check(!hasSideEffect(armer.handleGesture(.shake, rooms: [recordingCard], now: 105.5)), "头部控制录音中禁用摇头")
    check(!hasSideEffect(armer.handleGesture(.wobble, rooms: [recordingCard], now: 105.6)), "头部控制录音中禁用摆头")
    check(!hasSideEffect(armer.handleGesture(.circleULDR, rooms: [recordingCard], now: 105.7)), "头部控制录音中禁用画圈")

    // 无选项卡时摆头忽略
    _ = armer.reconcile(rooms: [noCardPlaying], now: 106.0)
    check(!hasSideEffect(armer.handleGesture(.wobble, rooms: [noCardPlaying], now: 106.5)), "头部控制无选项卡时摆头应忽略")

    // (c) 四个手势各自独立开关：取消勾的仅记日志，其余仍生效
    let toggleCard = HeadGestureAnswerRoomState(
        room: "tiemu", isActiveRoom: true, connected: true, botOn: false,
        wait: "独立开关测试？", opts: ["推荐项", "另一项"], optl: ["推荐", "另一"],
        logID: "tg-1", voicePlaying: true, holdingToTalk: false
    )
    var tgArmer = HeadGestureAnswerArmer(mode: .headControl, toggles: .allOn)
    _ = tgArmer.reconcile(rooms: [toggleCard], now: 110.0)
    check(tgArmer.isArmed, "独立开关测试前应已武装")

    // 关掉点头：点头仅记日志（含录音中），摇头/画圈照常
    _ = tgArmer.setToggles(HeadGestureToggles(nod: false, shake: true, wobble: true, circle: true))
    let nodOff = tgArmer.handleGesture(.nod, rooms: [toggleCard], now: 111.0)
    check(!hasSideEffect(nodOff), "取消勾选点头后点头应仅记日志")
    check(HeadGestureDebugLine.summarizeOutcome(kind: .nod, actions: nodOff, mode: .headControl).summary == "仅记录(未勾选)",
          "未勾选手势 DEBUG 摘要应标明未勾选")
    check(!hasSideEffect(tgArmer.handleGesture(.nod, rooms: [recordingCard], now: 111.2)), "取消勾选点头后录音中点头也不应触发")
    check(tgArmer.handleGesture(.shake, rooms: [toggleCard], now: 111.4).contains(.skipAudio(room: "tiemu")), "仅关点头时摇头仍应生效")

    // 关掉摇头、画圈：摇头/画圈仅记日志
    _ = tgArmer.setToggles(HeadGestureToggles(nod: true, shake: false, wobble: true, circle: false))
    check(!hasSideEffect(tgArmer.handleGesture(.shake, rooms: [toggleCard], now: 112.0)), "取消勾选摇头后摇头应仅记日志")
    check(!hasSideEffect(tgArmer.handleGesture(.circleULDR, rooms: [toggleCard], now: 112.2)), "取消勾选画圈后画圈应仅记日志")
    check(tgArmer.handleGesture(.nod, rooms: [toggleCard], now: 112.4).contains(.startTalking(room: "tiemu")), "关摇头画圈时点头仍应生效")

    // 关掉摆头：撤武装但不消费 waitKey，摆头仅记日志；重新勾上后同一张卡恢复武装并可发
    _ = tgArmer.setToggles(HeadGestureToggles(nod: true, shake: true, wobble: false, circle: true))
    check(!tgArmer.isArmed, "取消勾选摆头应立即撤掉卡片武装")
    check(!hasSideEffect(tgArmer.handleGesture(.wobble, rooms: [toggleCard], now: 113.0)), "取消勾选摆头后摆头应仅记日志")
    _ = tgArmer.setToggles(.allOn)
    _ = tgArmer.reconcile(rooms: [toggleCard], now: 113.5)
    check(tgArmer.isArmed, "重新勾选摆头后未答选项卡应重新武装")

    // (d) 切离头部控制再切回来，不消费未答选项卡
    _ = tgArmer.setMode(.voiceAlwaysOn)
    check(!tgArmer.isArmed, "切到语音常开后应撤掉武装")
    _ = tgArmer.setMode(.defaultMode)
    check(!tgArmer.isArmed, "切到默认模式后仍不武装")
    _ = tgArmer.setMode(.headControl)
    _ = tgArmer.reconcile(rooms: [toggleCard], now: 114.0)
    check(tgArmer.isArmed, "切回头部控制后未答选项卡应恢复武装")
    check(tgArmer.handleGesture(.wobble, rooms: [toggleCard], now: 114.5).contains(.send(room: "tiemu", gesture: .wobble, text: "推荐项", label: "推荐")),
          "切回头部控制后摆头应正常选中推荐项")

    let dbgEv = HeadGestureEvent(
        kind: .shake, timestamp: 100.0, peakRateRadPerSec: 1.65, durationMs: 920,
        amplitudeRad: 0.42, dominanceRatio: 3.85, reversals: 2,
        detail: "摇头 rev=2 cumP=0.14 cumY=0.82 cumR=0.21 walk=否"
    )
    let outInfo = HeadGestureDebugLine.summarizeOutcome(kind: .shake, actions: [.skipAudio(room: "tiemu")], mode: .headControl)
    let line = HeadGestureDebugLine.format(event: dbgEv, outcome: outInfo.summary, timeText: "11:25:00")
    check(line.contains("11:25:00") && line.contains("摇头(shake)") && line.contains("跳过音频") && line.contains("ratio=3.85") && line.contains("walk=否"),
          "DEBUG 引用气泡格式不完整：\(line)")
    check(HeadGestureDebugLine.shouldAppendBubble(debugBubbleEnabled: true, chatPipelineEnabled: true), "显示头部动作调试信息开时应写气泡")
    check(!HeadGestureDebugLine.shouldAppendBubble(debugBubbleEnabled: false, chatPipelineEnabled: true), "显示头部动作调试信息关时不应写气泡")
    check(!HeadGestureDebugLine.shouldAppendBubble(debugBubbleEnabled: true, chatPipelineEnabled: false), "聊天管线关时不应写气泡")

    check(HeadGestureEarconRules.makeWAV(for: .nod) != nil && HeadGestureEarconRules.makeWAV(for: .shake) != nil
          && HeadGestureEarconRules.makeWAV(for: .wobble) != nil && HeadGestureEarconRules.makeWAV(for: .circleULDR) != nil
          && HeadGestureEarconRules.makeWAV(for: .circleURDL) == nil, "提示音 WAV 生成异常")

    var audit = HeadGestureRateAudit(intervalSec: 10.0)
    var report: HeadGestureRateAudit.Report?
    for i in 0 ... 500 {
        if let r = audit.record(timestamp: Double(i) * 0.02) { report = r }
    }
    check(report != nil && abs((report?.hz ?? 0) - 50.0) < 0.5, "50Hz 采样率审计应准确，实际 \(String(describing: report))")
}

print("HeadGestureDetectorTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
