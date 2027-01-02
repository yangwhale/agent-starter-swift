import Foundation

nonisolated enum HeadGestureKind: String, Sendable, Equatable {
    case nod
    case shake
    case wobble
    case circleULDR
    case circleURDL
    case tiltLeft
    case tiltRight
    case chinUp
}

nonisolated enum HeadGestureRejectReason: String, Sendable, Equatable {
    case timeout = "超时"
    case tooSlow = "太慢"
    case lowAmplitude = "幅度不够"
    case excessiveAmplitude = "幅度过大"
    case lowSpeed = "速度不够"
    case cooldown = "冷却中"
    case notStill = "未静止"
    case lowDominance = "主轴优势不够"
    case insufficientReversals = "反向次数不够"
    case outlier = "野值"
    case singleNod = "single_nod"
    case singleShake = "single_shake"
    case singleWobble = "single_wobble"
    case walkingGait = "走路抑制"
}

/// 50Hz 头部画圈识别器（纯 Foundation，离线可测）。
///
/// 数学与实测核对（CoreMotion 右手系：+X 仰头 +rx，+Z 左转 +rz）：
/// - 「上→左→下→右」：y = ∫rx ≈ A cos(ωt)、x = ∫rz ≈ A sin(ωt)，pitch 相对 yaw 超前 +90°（实测 +89°）；
/// - 开放鞋带公式有向面积 `0.5 * Σ(x_i y_{i+1} - x_{i+1} y_i) ≈ -0.5 * A² * ω * T < 0`（实测 26/26 窗口为负）；
/// - 反方向（「上→右→下→左」）：pitch 相对 yaw 滞后 -90°（实测 -103°），有向面积 `> 0`（实测 23/24 窗口为正）；
/// - 要求 pitch/yaw 双轴 RMS 达标且能量均衡、有向面积同号且方向一致性高、累计扫角接近一圈并持续 `circleSustainSec`，
///   天然与单轴主导的 nod / shake / wobble 互斥。
nonisolated struct HeadGestureCircleTracker: Sendable {
    struct Entry: Sendable {
        let t: TimeInterval
        let rotX: Double
        let rotY: Double
        let rotZ: Double
    }

    struct Detection: Sendable, Equatable {
        let kind: HeadGestureKind
        let signedArea: Double
        let coherence: Double
        let sweptAngleRad: Double
        let rmsPitch: Double
        let rmsYaw: Double
        let rmsRoll: Double
        let peakRate: Double
        let durationMs: Int
    }

    private var entries: [Entry] = []
    private var sustainSign: Int = 0
    private var sustainStartTime: TimeInterval = -.infinity

    mutating func reset() {
        entries.removeAll(keepingCapacity: true)
        sustainSign = 0
        sustainStartTime = -.infinity
    }

    mutating func appendAndEvaluate(
        t: TimeInterval,
        rotX: Double,
        rotY: Double,
        rotZ: Double,
        config: HeadGestureConfig
    ) -> Detection? {
        if let last = entries.last, t < last.t || t - last.t > 0.5 {
            reset()
        }
        entries.append(Entry(t: t, rotX: rotX, rotY: rotY, rotZ: rotZ))

        let keepCutoff = t - (config.circleWindowSec + 0.6)
        if entries.count > 200, let firstKeep = entries.firstIndex(where: { $0.t >= keepCutoff }) {
            if firstKeep > 0 { entries.removeFirst(firstKeep) }
        }

        let winStart = t - config.circleWindowSec
        guard let startIdx = entries.firstIndex(where: { $0.t >= winStart }) else {
            sustainSign = 0
            return nil
        }
        let n = entries.count - startIdx
        let span = t - entries[startIdx].t
        let minSpan = min(config.circleWindowSec * 0.85, 1.20)
        guard n >= 25, span >= minSpan else {
            sustainSign = 0
            return nil
        }

        var sumX2 = 0.0
        var sumY2 = 0.0
        var sumZ2 = 0.0
        var peakRate = 0.0

        // 梯形积分得到 x = ∫rz dt, y = ∫rx dt
        var xs = [Double](repeating: 0, count: n)
        var ys = [Double](repeating: 0, count: n)
        var meanX = 0.0
        var meanY = 0.0

        for k in 0 ..< n {
            let e = entries[startIdx + k]
            sumX2 += e.rotX * e.rotX
            sumY2 += e.rotY * e.rotY
            sumZ2 += e.rotZ * e.rotZ
            let pr = sqrt(e.rotX * e.rotX + e.rotZ * e.rotZ)
            if pr > peakRate { peakRate = pr }
            if k > 0 {
                let prev = entries[startIdx + k - 1]
                let dt = max(0, min(0.1, e.t - prev.t))
                xs[k] = xs[k - 1] + 0.5 * (prev.rotZ + e.rotZ) * dt
                ys[k] = ys[k - 1] + 0.5 * (prev.rotX + e.rotX) * dt
            }
            meanX += xs[k]
            meanY += ys[k]
        }

        let invN = 1.0 / Double(n)
        let rmsPitch = sqrt(sumX2 * invN)
        let rmsRoll = sqrt(sumY2 * invN)
        let rmsYaw = sqrt(sumZ2 * invN)

        let minPY = min(rmsPitch, rmsYaw)
        let maxPY = max(rmsPitch, rmsYaw)
        guard minPY >= config.circleMinAxisRms,
              maxPY > 1e-6,
              (minPY / maxPY) >= config.circleMinAxisBalance,
              rmsRoll <= maxPY * config.circleMaxRollRatio
        else {
            sustainSign = 0
            return nil
        }

        meanX *= invN
        meanY *= invN

        var varX = 0.0
        var varY = 0.0
        for k in 0 ..< n {
            xs[k] -= meanX
            ys[k] -= meanY
            varX += xs[k] * xs[k]
            varY += ys[k] * ys[k]
        }
        let stdX = sqrt(varX * invN)
        let stdY = sqrt(varY * invN)
        guard stdX > 1e-4, stdY > 1e-4 else {
            sustainSign = 0
            return nil
        }

        // 开放鞋带公式有向面积 + 归一化轨迹累计扫角
        var signedArea2 = 0.0
        var unsignedArea2 = 0.0
        var swept = 0.0
        for k in 0 ..< (n - 1) {
            let cross = xs[k] * ys[k + 1] - xs[k + 1] * ys[k]
            signedArea2 += cross
            unsignedArea2 += abs(cross)

            let u0 = xs[k] / stdX
            let v0 = ys[k] / stdY
            let u1 = xs[k + 1] / stdX
            let v1 = ys[k + 1] / stdY
            let nCross = u0 * v1 - v0 * u1
            let nDot = u0 * u1 + v0 * v1
            if abs(nCross) + abs(nDot) > 1e-9 {
                swept += atan2(nCross, nDot)
            }
        }

        let signedArea = 0.5 * signedArea2
        let unsignedArea = 0.5 * unsignedArea2
        let coherence = unsignedArea > 1e-9 ? abs(signedArea) / unsignedArea : 0
        let areaSign = signedArea < 0 ? -1 : (signedArea > 0 ? 1 : 0)
        let sweptSign = swept < 0 ? -1 : (swept > 0 ? 1 : 0)

        guard areaSign != 0,
              areaSign == sweptSign,
              abs(signedArea) >= config.circleMinSignedArea,
              coherence >= config.circleMinCoherence,
              abs(swept) >= config.circleMinSweptAngleRad
        else {
            sustainSign = 0
            return nil
        }

        if sustainSign != areaSign {
            sustainSign = areaSign
            sustainStartTime = t
        }
        guard t - sustainStartTime >= config.circleSustainSec else { return nil }

        let kind: HeadGestureKind = areaSign < 0 ? .circleULDR : .circleURDL
        let totalDurMs = Int(((span + (t - sustainStartTime)) * 1000.0).rounded())
        return Detection(
            kind: kind,
            signedArea: signedArea,
            coherence: coherence,
            sweptAngleRad: swept,
            rmsPitch: rmsPitch,
            rmsYaw: rmsYaw,
            rmsRoll: rmsRoll,
            peakRate: peakRate,
            durationMs: totalDurMs
        )
    }
}

nonisolated struct HeadGestureEvent: Sendable, Equatable {
    let kind: HeadGestureKind
    let timestamp: TimeInterval
    let peakRateRadPerSec: Double
    let durationMs: Int
    let amplitudeRad: Double
    let dominanceRatio: Double
    let reversals: Int
    let detail: String
}

nonisolated struct HeadGestureRejection: Sendable, Equatable {
    let candidate: HeadGestureKind
    let reason: HeadGestureRejectReason
    let timestamp: TimeInterval
    let peakRateRadPerSec: Double
    let amplitudeRad: Double
    let durationMs: Int
    let dominanceRatio: Double
    let reversals: Int
}

nonisolated struct HeadGestureStepOutput: Sendable, Equatable {
    var events: [HeadGestureEvent] = []
    var rejections: [HeadGestureRejection] = []
}

/// 极简四步头部动作分类器（nod / shake / wobble + 冻结保留的一圈半画圈）。
///
/// 四步结构：
/// 1. 输入层：`HeadGestureGravityProjection` 唯一世界竖直正交基 + `HeadGestureOneEuroFilter3D` 低通平滑；
/// 2. 动作判定层（三轴统一逻辑）：主轴峰值触发 → 积分位移确认弧度并回正（≥45%）→ 短窗内零交叉确认（默认翻转 2 次）→ 三轴累计位移纯度择优；
/// 3. 走路抑制：单一总开关（OS 走路态 或 竖直脚步冲击，保留高速甩头离心伪影排除），真走路统一抑制所有头部手势；
/// 4. 冷却：触发后统一 0.80s 简单冷却，无多级静止重武装/合并状态机。
nonisolated struct HeadGestureClassifier: Sendable {
    var config: HeadGestureConfig

    private struct AxisSpec: Sendable {
        let kind: HeadGestureKind
        let peakRate: Double
        let minAmplitude: Double
        let maxAmplitude: Double?
        let maxDuration: Double
        let dominanceRatio: Double
        let label: String
    }

    private struct AxisTrack: Sendable {
        var startTime: TimeInterval
        var lastDir: Double
        var lastReversalTime: TimeInterval
        var reversals: Int
        var peakPrimaryRate: Double
        var pos: Double
        var peakExcursion: Double
        var peakSign: Double
        var returnedTowardCenter: Bool
        var cumNod: Double
        var cumWobble: Double
        var cumShake: Double
        var pauseSince: TimeInterval?
    }

    private struct AxisCandidate: Sendable {
        let event: HeadGestureEvent
        let cumPrimary: Double
    }

    private var filter = HeadGestureOneEuroFilter3D()
    private var lastTimestamp: TimeInterval?
    private var nodTrack: AxisTrack?
    private var wobbleTrack: AxisTrack?
    private var shakeTrack: AxisTrack?

    // 统一简单冷却 + 画圈冻结状态
    private var lastTriggerTime: TimeInterval = -.infinity
    private var circleTracker = HeadGestureCircleTracker()
    private var lastCircleMergeUntil: TimeInterval = -.infinity
    private var suppressShakeAfterCircleUntil: TimeInterval = -.infinity

    // 单一走路总开关状态（OS + 竖直步频前窗 + 高速甩头伪影排除）
    private var walkingState = HeadGestureWalkingState()
    private var gaitBuffer = HeadGestureGaitBuffer()
    private(set) var isRecording: Bool = false

    // 被拒日志节流（防 50Hz 刷屏）
    private var lastRejectLogTimes: [String: TimeInterval] = [:]

    init(config: HeadGestureConfig = .round2) {
        self.config = config
    }

    var isPhoneWalking: Bool {
        walkingState.phoneWalking
    }

    func isRecentHighSpinArtifact(at t: TimeInterval? = nil) -> Bool {
        let ts = t ?? lastTimestamp ?? 0
        return gaitBuffer.isRecentHighSpinArtifact(at: ts, config: config)
    }

    /// 更新 OS 活动状态；若耳机单方在原地高速水平甩头期间触发 walking=true 上升沿误报，则忽略并返回 false。
    @discardableResult
    mutating func setOSWalking(_ walking: Bool, source: HeadGestureActivitySource, at t: TimeInterval? = nil) -> Bool {
        let ts = t ?? lastTimestamp ?? 0
        if source == .headphone,
           walking,
           !walkingState.headphoneWalking,
           !walkingState.phoneWalking,
           gaitBuffer.isRecentHighSpinArtifact(at: ts, config: config) {
            return false
        }
        walkingState.update(source: source, walking: walking, at: ts)
        return true
    }

    mutating func setRecording(_ recording: Bool) {
        isRecording = recording
    }

    func currentWalkingTag(at t: TimeInterval? = nil) -> String {
        let ts = t ?? lastTimestamp ?? 0
        let pre = gaitBuffer.analyzePreWindow(before: ts + config.gaitPreGuardSec, config: config)
        return walkingState.tag(at: ts, holdSec: config.walkingHoldSec, verticalStepActive: pre.verticalStepActive)
    }

    mutating func reset(preserveOSActivity: Bool = true) {
        filter.reset()
        lastTimestamp = nil
        nodTrack = nil
        wobbleTrack = nil
        shakeTrack = nil
        lastTriggerTime = -.infinity
        circleTracker.reset()
        lastCircleMergeUntil = -.infinity
        suppressShakeAfterCircleUntil = -.infinity
        gaitBuffer.reset()
        if !preserveOSActivity {
            walkingState.reset()
        }
        lastRejectLogTimes.removeAll(keepingCapacity: true)
    }

    mutating func process(_ s: HeadGestureSample) -> HeadGestureStepOutput {
        var out = HeadGestureStepOutput()
        let t = s.timestamp
        guard t.isFinite, s.rotX.isFinite, s.rotY.isFinite, s.rotZ.isFinite else {
            return out
        }

        // 时间跳变（断连重启）自动复位内部窗口
        let dt: Double
        if let prev = lastTimestamp {
            let rawDt = t - prev
            if rawDt < 0 || rawDt > 0.5 {
                filter.reset()
                nodTrack = nil
                wobbleTrack = nil
                shakeTrack = nil
                circleTracker.reset()
                dt = 0.02
            } else {
                dt = max(0.002, min(0.10, rawDt))
            }
        } else {
            dt = 0.02
        }
        lastTimestamp = t

        // Step 1: 输入层 — 唯一世界竖直正交基投影 + 1-Euro Filter 平滑
        let proj = HeadGestureGravityProjection.project(
            rotX: s.rotX,
            rotY: s.rotY,
            rotZ: s.rotZ,
            gravityX: s.gravityX,
            gravityY: s.gravityY,
            gravityZ: s.gravityZ
        )
        let smoothed = filter.filter(
            t: t,
            nod: proj.omegaNod,
            wobble: proj.omegaWobble,
            shake: proj.omegaShake,
            config: config
        )
        let wNod = smoothed.nod
        let wWobble = smoothed.wobble
        let wShake = smoothed.shake

        let vertAcc = s.verticalAccelG.isFinite ? s.verticalAccelG : 0
        // gaitBuffer 喂入投影后的原始角速度，保证 4–6 rad/s 甩头高速伪影判定不因平滑衰减
        gaitBuffer.append(t: t, rotX: proj.omegaNod, rotY: proj.omegaWobble, rotZ: proj.omegaShake, verticalAccelG: vertAcc)
        walkingState.tick(at: t)

        // 统一简单冷却：触发后 cooldownSec（0.80s）内静默吸收尾段
        if t - lastTriggerTime < config.cooldownSec {
            return out
        }

        // 冻结保留：画圈（一圈半，受单一走路总开关与 2.80s 合并冷却保护）
        if t > lastCircleMergeUntil {
            if let det = circleTracker.appendAndEvaluate(t: t, rotX: wNod, rotY: wWobble, rotZ: wShake, config: config) {
                let balance = min(det.rmsPitch, det.rmsYaw) / max(max(det.rmsPitch, det.rmsYaw), 1e-4)
                let isWalking = isWalkingActive(at: t, preAnchor: t - config.circleWindowSec, includeCurrentWindow: true)
                if isWalking {
                    emitRejection(HeadGestureRejection(
                        candidate: det.kind,
                        reason: .walkingGait,
                        timestamp: t,
                        peakRateRadPerSec: det.peakRate,
                        amplitudeRad: abs(det.signedArea),
                        durationMs: det.durationMs,
                        dominanceRatio: balance,
                        reversals: 0
                    ), out: &out)
                } else {
                    let detail = String(
                        format: "area=%.3f coh=%.2f swept=%.2frad rmsP=%.2f rmsY=%.2f rmsR=%.2f walk=否",
                        det.signedArea, det.coherence, det.sweptAngleRad, det.rmsPitch, det.rmsYaw, det.rmsRoll
                    )
                    let event = HeadGestureEvent(
                        kind: det.kind,
                        timestamp: t,
                        peakRateRadPerSec: det.peakRate,
                        durationMs: det.durationMs,
                        amplitudeRad: abs(det.signedArea),
                        dominanceRatio: balance,
                        reversals: 0,
                        detail: detail
                    )
                    commitTrigger(event, out: &out)
                    return out
                }
            }
        }

        // Step 2 & 3: 三主轴统一四步判定（峰值触发 → 积分位移并回正 → 短窗零交叉 → 主轴纯度择优）
        let nodSpec = AxisSpec(
            kind: .nod,
            peakRate: config.nodPeakRate,
            minAmplitude: config.nodMinAmplitudeRad,
            maxAmplitude: config.nodMaxAmplitudeRad,
            maxDuration: config.nodMaxDurationSec,
            dominanceRatio: config.nodDominanceRatio,
            label: "点头"
        )
        let wobbleSpec = AxisSpec(
            kind: .wobble,
            peakRate: config.wobblePeakRate,
            minAmplitude: config.wobbleMinAmplitudeRad,
            maxAmplitude: nil,
            maxDuration: config.wobbleMaxDurationSec,
            dominanceRatio: config.wobbleDominanceRatio,
            label: "摆头"
        )
        let shakeSpec = AxisSpec(
            kind: .shake,
            peakRate: config.shakePeakRate,
            minAmplitude: config.shakeMinAmplitudeRad,
            maxAmplitude: config.shakeMaxAmplitudeRad,
            maxDuration: config.shakeMaxDurationSec,
            dominanceRatio: config.shakeDominanceRatio,
            label: "摇头"
        )

        let nodCand = stepAxis(spec: nodSpec, t: t, dt: dt, wNod: wNod, wWobble: wWobble, wShake: wShake, out: &out)
        let wobbleCand = stepAxis(spec: wobbleSpec, t: t, dt: dt, wNod: wNod, wWobble: wWobble, wShake: wShake, out: &out)
        let shakeCand = stepAxis(spec: shakeSpec, t: t, dt: dt, wNod: wNod, wWobble: wWobble, wShake: wShake, out: &out)

        // Step 4: 三轴择优 + 走路总开关最终裁决 + 统一 0.80s 冷却
        let ready = [nodCand, wobbleCand, shakeCand].compactMap { $0 }
        if let winner = ready.max(by: { $0.cumPrimary < $1.cumPrimary }) {
            if !otherAxisDominantInFlight(for: winner.event.kind) {
                commitTrigger(winner.event, out: &out)
                return out
            }
        }

        return out
    }

    // MARK: - 走路单一总开关

    private func isWalkingActive(at t: TimeInterval, preAnchor: TimeInterval, includeCurrentWindow: Bool = false) -> Bool {
        if walkingState.isOSWalking(at: t, holdSec: config.walkingHoldSec) {
            return true
        }
        if gaitBuffer.analyzePreWindow(before: preAnchor, config: config).verticalStepActive {
            return true
        }
        if includeCurrentWindow, gaitBuffer.analyzePreWindow(before: t, config: config).verticalStepActive {
            return true
        }
        return false
    }

    // MARK: - 三主轴统一四步核心

    private func track(for kind: HeadGestureKind) -> AxisTrack? {
        switch kind {
        case .nod: nodTrack
        case .wobble: wobbleTrack
        case .shake: shakeTrack
        default: nil
        }
    }

    private mutating func setTrack(_ v: AxisTrack?, for kind: HeadGestureKind) {
        switch kind {
        case .nod: nodTrack = v
        case .wobble: wobbleTrack = v
        case .shake: shakeTrack = v
        default: break
        }
    }

    private func otherAxisDominantInFlight(for winnerKind: HeadGestureKind) -> Bool {
        func axisCum(_ tr: AxisTrack, _ kind: HeadGestureKind) -> Double {
            switch kind {
            case .nod: tr.cumNod
            case .wobble: tr.cumWobble
            case .shake: tr.cumShake
            default: 0
            }
        }
        let checks: [(HeadGestureKind, AxisTrack?, Double)] = [
            (.nod, nodTrack, config.nodPeakRate),
            (.wobble, wobbleTrack, config.wobblePeakRate),
            (.shake, shakeTrack, config.shakePeakRate),
        ]
        for (otherKind, maybeTr, otherThresh) in checks {
            guard otherKind != winnerKind, let tr = maybeTr else { continue }
            if axisCum(tr, otherKind) > axisCum(tr, winnerKind) * 1.15 && tr.peakPrimaryRate >= otherThresh * 0.75 {
                return true
            }
        }
        return false
    }

    private mutating func stepAxis(
        spec: AxisSpec,
        t: TimeInterval,
        dt: Double,
        wNod: Double,
        wWobble: Double,
        wShake: Double,
        out: inout HeadGestureStepOutput
    ) -> AxisCandidate? {
        let primaryRate: Double = switch spec.kind {
        case .nod: wNod
        case .wobble: wWobble
        case .shake: wShake
        default: 0
        }
        let absPrimary = abs(primaryRate)
        let startRate = spec.peakRate * config.startRateRatio
        let revRate = spec.peakRate * config.reversalRateRatio
        let pauseRate = spec.peakRate * 0.30
        let minRev = config.requireDoubleGesture ? 2 : 1

        guard var tr = track(for: spec.kind) else {
            guard absPrimary >= startRate else { return nil }
            let dir: Double = primaryRate >= 0 ? 1 : -1
            let d0 = primaryRate * dt
            setTrack(AxisTrack(
                startTime: t,
                lastDir: dir,
                lastReversalTime: t,
                reversals: 0,
                peakPrimaryRate: absPrimary,
                pos: d0,
                peakExcursion: abs(d0),
                peakSign: dir,
                returnedTowardCenter: false,
                cumNod: abs(wNod * dt),
                cumWobble: abs(wWobble * dt),
                cumShake: abs(wShake * dt),
                pauseSince: nil
            ), for: spec.kind)
            return nil
        }

        let elapsed = t - tr.startTime
        if elapsed < 0 {
            setTrack(nil, for: spec.kind)
            return nil
        }

        // 1) 积分位移并检查回正（确认确实转够弧度并回摆）
        tr.pos += primaryRate * dt
        tr.peakPrimaryRate = max(tr.peakPrimaryRate, absPrimary)
        tr.cumNod += abs(wNod * dt)
        tr.cumWobble += abs(wWobble * dt)
        tr.cumShake += abs(wShake * dt)

        if abs(tr.pos) > tr.peakExcursion {
            tr.peakExcursion = abs(tr.pos)
            tr.peakSign = tr.pos >= 0 ? 1 : -1
        }
        if tr.peakExcursion >= spec.minAmplitude * 0.60 {
            let returnDrop = tr.peakExcursion - (tr.pos * tr.peakSign)
            if returnDrop >= tr.peakExcursion * config.returnToCenterRatio {
                tr.returnedTowardCenter = true
            }
        }

        // 2) 段间低速停顿检测（超过 maxPauseSec 即清零，防断续拼凑）
        let currentPause: Double
        if absPrimary <= pauseRate {
            if tr.pauseSince == nil { tr.pauseSince = t }
            currentPause = t - (tr.pauseSince ?? t)
        } else {
            tr.pauseSince = nil
            currentPause = 0
        }
        let pausedTooLong = currentPause > config.maxPauseSec
        let timedOut = elapsed > spec.maxDuration

        // 3) 短窗零交叉（速度反号）计数
        if !pausedTooLong, !timedOut,
           -tr.lastDir * primaryRate >= revRate,
           t - tr.lastReversalTime >= config.minReversalGapSec {
            tr.reversals += 1
            tr.lastDir = -tr.lastDir
            tr.lastReversalTime = t
            tr.pauseSince = nil
        }

        let cumPrimary: Double
        let cumOther: Double
        switch spec.kind {
        case .nod:
            cumPrimary = tr.cumNod
            cumOther = max(tr.cumWobble, tr.cumShake)
        case .wobble:
            cumPrimary = tr.cumWobble
            cumOther = max(tr.cumNod, tr.cumShake)
        case .shake:
            cumPrimary = tr.cumShake
            cumOther = max(tr.cumNod, tr.cumWobble)
        default:
            cumPrimary = 0
            cumOther = 0
        }
        let ratio = cumPrimary / max(cumOther, 1e-4)
        let amp = tr.peakExcursion
        let ampTooWide = spec.maxAmplitude.map { amp > $0 } ?? false

        // 4) 确认命中：峰值 + 位移在上下限内并回正 + 零交叉 + 主轴纯度
        let ready = tr.reversals >= minRev
            && tr.returnedTowardCenter
            && !pausedTooLong
            && !ampTooWide
            && elapsed >= config.minDurationSec
            && elapsed <= spec.maxDuration
            && tr.peakPrimaryRate >= spec.peakRate
            && amp >= spec.minAmplitude
            && cumPrimary >= spec.minAmplitude * 1.5
            && ratio >= spec.dominanceRatio

        if ready {
            setTrack(nil, for: spec.kind)
            let durMs = Int((elapsed * 1000).rounded())

            // 画圈后 1.5s 短冷却抑制 shake 收势余波
            if spec.kind == .shake, t < suppressShakeAfterCircleUntil {
                emitRejection(HeadGestureRejection(
                    candidate: .shake,
                    reason: .cooldown,
                    timestamp: t,
                    peakRateRadPerSec: tr.peakPrimaryRate,
                    amplitudeRad: amp,
                    durationMs: durMs,
                    dominanceRatio: ratio,
                    reversals: tr.reversals
                ), out: &out)
                return nil
            }

            // 单一走路总开关：真走路时统一拦截全部头部手势
            if isWalkingActive(at: t, preAnchor: tr.startTime) {
                emitRejection(HeadGestureRejection(
                    candidate: spec.kind,
                    reason: .walkingGait,
                    timestamp: t,
                    peakRateRadPerSec: tr.peakPrimaryRate,
                    amplitudeRad: amp,
                    durationMs: durMs,
                    dominanceRatio: ratio,
                    reversals: tr.reversals
                ), out: &out)
                return nil
            }

            let detail = String(
                format: "%@ rev=%d cumP=%.2f cumY=%.2f cumR=%.2f walk=否",
                spec.label, tr.reversals, tr.cumNod, tr.cumShake, tr.cumWobble
            )
            let ev = HeadGestureEvent(
                kind: spec.kind,
                timestamp: t,
                peakRateRadPerSec: tr.peakPrimaryRate,
                durationMs: durMs,
                amplitudeRad: amp,
                dominanceRatio: ratio,
                reversals: tr.reversals,
                detail: detail
            )
            return AxisCandidate(event: ev, cumPrimary: cumPrimary)
        }

        // 窗口超时或停顿过长 → 清理并在达到候选线时记一行被拒原因
        if pausedTooLong || timedOut {
            setTrack(nil, for: spec.kind)
            let isCandidate = tr.peakPrimaryRate >= spec.peakRate * config.candidateLogRatio
                || amp >= spec.minAmplitude * config.candidateLogRatio
            if isCandidate {
                let reason: HeadGestureRejectReason
                if isWalkingActive(at: t, preAnchor: tr.startTime) {
                    reason = .walkingGait
                } else if ampTooWide {
                    reason = spec.kind == .nod ? .excessiveAmplitude : .outlier
                } else if spec.kind == .nod && timedOut && !pausedTooLong
                    && tr.reversals >= 1
                    && tr.peakPrimaryRate >= spec.peakRate
                    && amp >= spec.minAmplitude
                    && ratio >= spec.dominanceRatio {
                    reason = .tooSlow
                } else if tr.reversals < minRev || !tr.returnedTowardCenter {
                    reason = .insufficientReversals
                } else if amp < spec.minAmplitude || cumPrimary < spec.minAmplitude * 1.5 {
                    reason = .lowAmplitude
                } else if tr.peakPrimaryRate < spec.peakRate {
                    reason = .lowSpeed
                } else if ratio < spec.dominanceRatio {
                    reason = .lowDominance
                } else {
                    reason = (spec.kind == .nod && timedOut) ? .tooSlow : .timeout
                }
                emitRejection(HeadGestureRejection(
                    candidate: spec.kind,
                    reason: reason,
                    timestamp: t,
                    peakRateRadPerSec: tr.peakPrimaryRate,
                    amplitudeRad: amp,
                    durationMs: Int((elapsed * 1000).rounded()),
                    dominanceRatio: ratio,
                    reversals: tr.reversals
                ), out: &out)
            }
            return nil
        }

        setTrack(tr, for: spec.kind)
        return nil
    }

    private mutating func commitTrigger(_ event: HeadGestureEvent, out: inout HeadGestureStepOutput) {
        out.events.append(event)
        nodTrack = nil
        wobbleTrack = nil
        shakeTrack = nil
        if event.kind == .circleULDR {
            lastTriggerTime = event.timestamp
            circleTracker.reset()
            lastCircleMergeUntil = event.timestamp + config.circleMergeWindowSec
            suppressShakeAfterCircleUntil = event.timestamp + config.circlePostSuppressShakeSec
        } else if event.kind == .circleURDL {
            circleTracker.reset()
            lastCircleMergeUntil = event.timestamp + config.circleMergeWindowSec
            suppressShakeAfterCircleUntil = event.timestamp + config.circlePostSuppressShakeSec
        } else {
            lastTriggerTime = event.timestamp
            circleTracker.reset()
        }
    }

    private mutating func emitRejection(_ rej: HeadGestureRejection, out: inout HeadGestureStepOutput) {
        let key = "\(rej.candidate.rawValue):\(rej.reason.rawValue)"
        if let prev = lastRejectLogTimes[key], rej.timestamp - prev < 0.35 {
            return
        }
        lastRejectLogTimes[key] = rej.timestamp
        out.rejections.append(rej)
    }
}
