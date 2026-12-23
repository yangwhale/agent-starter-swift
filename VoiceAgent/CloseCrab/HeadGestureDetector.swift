import Foundation

/// AirPods 头部动作识别原型配置（第二轮，全部参数集中在一处，方便调参）。
///
/// 基线策略：**慢跟随指数平滑基线（每帧 α = 0.01，约 2s 时间常数 @50Hz）**。
/// - 首帧直接用当前姿态初始化基线，避免冷启动收敛延迟；
/// - 仅在未处于活动动作跟踪态时缓慢更新，避免把真实点头/歪头/抬下巴漂进基线；
/// - 全部角度与野值判定均基于相对基线的 wrap-safe 偏移量（处理 yaw ±π 边界）。
nonisolated struct HeadGestureConfig: Sendable, Equatable {
    // MARK: 基线与野值
    /// 慢跟随基线平滑系数（每帧 α = 0.01）。
    var baselineAlpha: Double = 0.01
    /// pitch 相对基线超过该弧度（60°）判为野值并丢弃。
    var outlierMaxPitchRad: Double = 60.0 * .pi / 180.0
    /// yaw 相对基线超过该弧度（90°）判为野值并丢弃。
    var outlierMaxYawRad: Double = 90.0 * .pi / 180.0

    // MARK: 点头 nod
    /// 点头峰值角速度下限（rad/s）。
    var nodRateThreshold: Double = 1.6
    /// 点头最小角度幅度（rad，0.14 rad ≈ 8.0°；实测快利落点头常在 0.14–0.17 rad，保持 peak>=1.60 与优势比>=1.25 防误报）。
    var nodMinAmplitudeRad: Double = 0.14
    /// 点头常规时长上限（秒）。
    var nodMaxDurationSec: Double = 1.2
    /// 慢点头兜底时长上限（秒）。
    var nodSlowMaxDurationSec: Double = 1.5
    /// 点头最短总时长（秒），过滤触碰耳机毛刺。
    var nodMinDurationSec: Double = 0.12
    /// 回位判据：相对基线偏移回到峰值偏移的该比例以内即算完成（0.45 = 45%）。
    var returnToPeakRatio: Double = 0.45

    // MARK: 摇头 shake
    /// 摇头峰值角速度下限（rad/s）。
    var shakeRateThreshold: Double = 2.0
    /// 摇头最小角度幅度（rad，约 14.3°）。
    var shakeMinAmplitudeRad: Double = 0.25
    /// 摇头至少需要的反向次数（2 = 左→右→左 或 右→左→右，排除扭头看一眼再回来）。
    var shakeMinReversals: Int = 2
    /// 摇头总时长上限（秒）：略放宽到 1.8s，避免连续多来回摇头被 1.5s 误杀。
    var shakeMaxDurationSec: Double = 1.8
    /// 摇头最短总时长（秒）。
    var shakeMinDurationSec: Double = 0.16
    /// 0.9s 内的连续摇头合并成一次。
    var shakeMergeWindowSec: Double = 0.90
    /// 两次反向之间的最短时间间隔（秒），过滤高频抖动。
    var minReversalGapSec: Double = 0.06
    /// 摇头反向计数角速度比例（0.45 × 2.0 = 0.90 rad/s）：回中减速段比首摆稍缓，
    /// 单独放宽反向计数门槛可减少真摇头只数到 rev=1 的漏检，同时保持峰值 >= 2.0 与 rev >= 2 防扭头误报。
    var shakeReversalRateRatio: Double = 0.45
    /// 判定摇头收尾的静止/减速角速度比例。
    var shakeEndRateRatio: Double = 0.35
    /// 摇头最后一次反向后等待确认不再继续摇晃的收尾静默窗口（秒）。
    var shakeSettleHoldSec: Double = 0.12

    // MARK: 主轴优势与被拒候选门槛
    /// 主轴优势比（按幅度比：主轴幅度 / 副轴幅度 >= 1.25）。
    var axisDominanceRatio: Double = 1.25
    /// 候选门槛比例：任一轴幅度或角速度达到该手势阈值的 60% 以上未触发时记录被拒原因。
    var candidateLogRatio: Double = 0.60

    // MARK: 冷却与静止重武装
    /// 识别成功后的固定冷却时长（秒）。
    var cooldownSec: Double = 0.50
    /// 动作结束后需连续相对静止满该时长（秒）才重新武装。
    var rearmStillSec: Double = 0.30
    /// 走路/晃动场景兜底重武装时长（秒）。
    var maxRearmWaitSec: Double = 2.0
    /// 相对静止阈值比例（占动作触发角速度阈值的比例，0.28 ⇒ pitch < 0.45 rad/s, yaw < 0.56 rad/s）：
    /// 走路/站立自然微晃（0.10–0.35 rad/s）视作静止，真点头/摇头之间的短停顿也能立刻重武装。
    var stillRateRatio: Double = 0.28
    var stillRateXRadPerSec: Double { nodRateThreshold * stillRateRatio }
    var stillRateZRadPerSec: Double { shakeRateThreshold * stillRateRatio }

    // MARK: 左右歪头并停住 tiltLeft / tiltRight
    /// 歪头进入阈值（20°）。
    var tiltEnterRad: Double = 20.0 * .pi / 180.0
    /// 歪头退出迟滞阈值（10°）。
    var tiltExitRad: Double = 10.0 * .pi / 180.0
    /// 歪头需保持的最短时长（秒）。
    var tiltHoldMinSec: Double = 0.35
    /// 歪头期间允许的 |Δpitch| 与 |Δyaw| 最大偏移（12°）。
    var tiltMaxOtherAngleRad: Double = 12.0 * .pi / 180.0

    // MARK: 抬下巴再放回 chinUp（hareeshduro 状态机）
    /// 抬下巴相对慢跟随基线的最小抬起角度（15°）。
    var chinUpEnterRad: Double = 15.0 * .pi / 180.0
    /// 抬下巴停留最短时长（秒）。
    var chinUpHoldMinSec: Double = 0.25
    /// 抬下巴停留最长时长（秒）。
    var chinUpHoldMaxSec: Double = 1.80
    /// 抬下巴回落到峰值 45% 以内的最长允许时长（秒）。
    var chinUpReturnMaxSec: Double = 0.80
    /// 抬下巴期间允许的最大 |Δyaw|（11°）。
    var chinUpMaxYawRad: Double = 11.0 * .pi / 180.0
    /// 抬下巴期间允许的最大 |Δroll|（15°）。
    var chinUpMaxRollRad: Double = 15.0 * .pi / 180.0
    /// 抬下巴离开保持区进入回落态的比例（回落到峰值 75% 以下）。
    var chinUpLeaveHoldRatio: Double = 0.75

    // MARK: 头部手势回答（第三项：仅 nod / shake 触发）
    /// 武装窗口时长（秒）：nil 表示不限时（持续武装至用户回答 / wait 清掉 / 新一轮开始）。
    var answerWindowSec: Double? = nil
    /// 收到 wait 时若暂未播语音而先武装，在该宽限内该房间开始播语音则切回等待播完再武装。
    var answerVoiceLateStartGraceSec: Double = 2.0

    // MARK: 诊断与采样率核对
    /// 后台 / 锁屏采样心跳与 timestamp 采样率核对周期（秒）。
    var heartbeatIntervalSec: Double = 10.0

    static let chatTopic = "lk.chat"
    static let gestureAttr = "cc.gesture"
    static let labelAttr = "cc.optl"

    static let round2 = HeadGestureConfig()
}

/// 一帧耳机运动采样（与 CoreMotion 解耦，方便离线单元测试）。
nonisolated struct HeadGestureSample: Sendable, Equatable {
    let timestamp: TimeInterval
    let pitch: Double
    let yaw: Double
    let roll: Double
    let rotX: Double
    let rotY: Double
    let rotZ: Double

    init(
        timestamp: TimeInterval,
        pitch: Double,
        yaw: Double,
        roll: Double = 0,
        rotX: Double,
        rotY: Double,
        rotZ: Double
    ) {
        self.timestamp = timestamp
        self.pitch = pitch
        self.yaw = yaw
        self.roll = roll
        self.rotX = rotX
        self.rotY = rotY
        self.rotZ = rotZ
    }
}

nonisolated enum HeadGestureKind: String, Sendable, Equatable {
    case nod
    case shake
    case tiltLeft
    case tiltRight
    case chinUp
}

nonisolated enum HeadGestureRejectReason: String, Sendable, Equatable {
    case timeout = "超时"
    case lowAmplitude = "幅度不够"
    case lowSpeed = "速度不够"
    case cooldown = "冷却中"
    case notStill = "未静止"
    case lowDominance = "主轴优势不够"
    case insufficientReversals = "反向次数不够"
    case outlier = "野值"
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

/// 每 10 秒统计一次 `CMDeviceMotion.timestamp` 的间隔分布（中位 / 最大 dt 与实际 Hz）。
nonisolated struct HeadGestureRateAudit: Sendable, Equatable {
    struct Report: Sendable, Equatable {
        let windowSec: Double
        let frameCount: Int
        let hz: Double
        let medianDtMs: Double
        let maxDtMs: Double
    }

    private let intervalSec: Double
    private var windowStart: TimeInterval?
    private var lastTimestamp: TimeInterval?
    private var frameCount: Int = 0
    private var dts: [Double] = []

    init(intervalSec: Double = 10.0) {
        self.intervalSec = intervalSec
    }

    mutating func reset() {
        windowStart = nil
        lastTimestamp = nil
        frameCount = 0
        dts.removeAll(keepingCapacity: true)
    }

    mutating func record(timestamp: TimeInterval) -> Report? {
        if windowStart == nil {
            windowStart = timestamp
            lastTimestamp = timestamp
            frameCount = 1
            return nil
        }
        if let prev = lastTimestamp {
            let dt = timestamp - prev
            if dt > 0, dt < 5.0 {
                dts.append(dt)
            } else if dt < 0 || dt >= 5.0 {
                // 断连或时间戳重启，重置窗口
                reset()
                windowStart = timestamp
                lastTimestamp = timestamp
                frameCount = 1
                return nil
            }
        }
        lastTimestamp = timestamp
        frameCount += 1

        guard let start = windowStart, timestamp - start >= intervalSec else { return nil }
        let elapsed = timestamp - start
        let sorted = dts.sorted()
        let medMs: Double
        if sorted.isEmpty {
            medMs = 0
        } else {
            let mid = sorted.count / 2
            let med = sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) * 0.5
            medMs = med * 1000.0
        }
        let maxMs = (sorted.last ?? 0) * 1000.0
        let hz = elapsed > 0.01 ? Double(dts.count) / elapsed : 0
        let report = Report(
            windowSec: elapsed,
            frameCount: frameCount,
            hz: hz,
            medianDtMs: medMs,
            maxDtMs: maxMs
        )
        // 开新窗，保留当前 timestamp 作下一帧差值起点
        windowStart = timestamp
        frameCount = 1
        dts.removeAll(keepingCapacity: true)
        return report
    }
}

/// 纯逻辑头部动作分类器（nod / shake / tiltLeft / tiltRight / chinUp + 被拒原因）。
///
/// 设计要点：
/// 1. 使用慢跟随基线（每帧 α = 0.01），首帧初始化，活动手势进行中冻结基线；
/// 2. 先做野值丢弃（相对基线 |Δpitch|>60° 或 |Δyaw|>90° 或非有限值）；
/// 3. 冷却 0.5s + 静止 0.3s（|rotX|<0.10, |rotZ|<0.15）后重新武装；
/// 4. shake 要求至少 2 次反向且 0.9s 内连续摇头合并成一次；
/// 5. nod 要求回到峰值 45% 以内、常规 1.2s / 慢点头兜底 1.5s；
/// 6. tiltLeft / tiltRight 要求 |Δroll|≥20° 保持 ≥350ms、退出阈值 10°、期间 |Δpitch|,|Δyaw|<12°；
/// 7. chinUp 要求相对基线抬起 Δpitch≥+15° 停留 0.25–1.8s、0.8s 内回落至 45% 以内、期间 |Δyaw|≤11° 且 |Δroll|≤15°。
nonisolated struct HeadGestureClassifier: Sendable {
    let config: HeadGestureConfig

    private struct Baseline: Sendable {
        var pitch: Double
        var yaw: Double
        var roll: Double
    }

    private struct NodTrack: Sendable {
        var startTime: TimeInterval
        var startPitch: Double
        var startYaw: Double
        var startRoll: Double
        var peakRate: Double
        var peakPitchAmp: Double
        var peakPitchSign: Double // +1 or -1
        var maxYawAmp: Double
        var maxRollAmp: Double
        var sawPeak: Bool
        var lastRateSign: Double
    }

    private struct ShakeTrack: Sendable {
        var startTime: TimeInterval
        var startPitch: Double
        var startYaw: Double
        var lastDir: Double
        var lastReversalTime: TimeInterval
        var reversals: Int
        var peakRate: Double
        var maxYawPos: Double
        var maxYawNeg: Double
        var maxPitchAmp: Double
        var settleSince: TimeInterval?
    }

    private enum TiltState: Sendable {
        case idle
        case holding(dir: Double, startTime: TimeInterval, peakRollAmp: Double, peakRate: Double, maxOtherAmp: Double)
        case latched(dir: Double) // 已触发，等待 |Δroll| <= tiltExitRad 才退出
    }

    private enum ChinUpState: Sendable {
        case idle
        case holding(startTime: TimeInterval, peakPitch: Double, peakRate: Double, maxYawAmp: Double, maxRollAmp: Double)
        case returning(
            startTime: TimeInterval,
            holdEndTime: TimeInterval,
            holdDuration: Double,
            peakPitch: Double,
            peakRate: Double,
            maxYawAmp: Double,
            maxRollAmp: Double
        )
    }

    private var baseline: Baseline?
    private var lastSample: HeadGestureSample?
    private var nodTrack: NodTrack?
    private var shakeTrack: ShakeTrack?
    private var tiltState: TiltState = .idle
    private var chinUpState: ChinUpState = .idle

    // 冷却与静止重武装（nod/shake 与纯日志的 tilt/chinUp 各自独立，避免 chinUp 误触锁死点头/摇头）
    private var lastTriggerTime: TimeInterval = -.infinity
    private var lastTriggerKind: HeadGestureKind?
    private var lastAuxTriggerTime: TimeInterval = -.infinity
    private var lastShakeMergeUntil: TimeInterval = -.infinity
    private var armed: Bool = true
    private var stillSince: TimeInterval?

    // 野值 / 被拒日志节流（防止姿势偏移时 50Hz 刷屏）
    private var lastOutlierLogTime: TimeInterval = -.infinity
    private var lastRejectLogTimes: [String: TimeInterval] = [:]

    init(config: HeadGestureConfig = .round2) {
        self.config = config
    }

    mutating func reset() {
        baseline = nil
        lastSample = nil
        nodTrack = nil
        shakeTrack = nil
        tiltState = .idle
        chinUpState = .idle
        lastTriggerTime = -.infinity
        lastTriggerKind = nil
        lastAuxTriggerTime = -.infinity
        lastShakeMergeUntil = -.infinity
        armed = true
        stillSince = nil
        lastOutlierLogTime = -.infinity
        lastRejectLogTimes.removeAll()
    }

    private mutating func emitRejection(_ rej: HeadGestureRejection, out: inout HeadGestureStepOutput) {
        let key = "\(rej.candidate.rawValue)|\(rej.reason.rawValue)"
        if let prev = lastRejectLogTimes[key], rej.timestamp - prev < 0.8 {
            return
        }
        lastRejectLogTimes[key] = rej.timestamp
        out.rejections.append(rej)
    }

    mutating func process(_ s: HeadGestureSample) -> HeadGestureStepOutput {
        var out = HeadGestureStepOutput()
        let t = s.timestamp

        // 0. 非有限数直接丢弃
        guard s.pitch.isFinite, s.yaw.isFinite, s.roll.isFinite,
              s.rotX.isFinite, s.rotY.isFinite, s.rotZ.isFinite else {
            return out
        }

        // 1. 首帧初始化慢跟随基线
        guard let base = baseline else {
            baseline = Baseline(pitch: s.pitch, yaw: s.yaw, roll: s.roll)
            lastSample = s
            return out
        }

        // 2. 野值过滤：单帧角度跳变（pitch 超 60° / yaw 超 90°）或极端角速度（>15 rad/s）丢弃。
        //    不拿相对慢基线的绝对偏角判野值，避免正常转身 >90° 被误杀并锁死基线。
        let stepDp = lastSample.map { Self.wrapAngle(s.pitch - $0.pitch) } ?? 0
        let stepDy = lastSample.map { Self.wrapAngle(s.yaw - $0.yaw) } ?? 0
        let extremeRate = max(abs(s.rotX), max(abs(s.rotY), abs(s.rotZ))) > 15.0
        if abs(stepDp) > config.outlierMaxPitchRad || abs(stepDy) > config.outlierMaxYawRad || extremeRate {
            if t - lastOutlierLogTime >= 0.5 {
                lastOutlierLogTime = t
                let cand: HeadGestureKind = abs(stepDy) > config.outlierMaxYawRad ? .shake : .nod
                let amp = cand == .shake ? abs(stepDy) : abs(stepDp)
                let rate = cand == .shake ? abs(s.rotZ) : abs(s.rotX)
                let other = cand == .shake ? max(abs(stepDp), 1e-4) : max(abs(stepDy), 1e-4)
                out.rejections.append(HeadGestureRejection(
                    candidate: cand,
                    reason: .outlier,
                    timestamp: t,
                    peakRateRadPerSec: rate,
                    amplitudeRad: amp,
                    durationMs: 0,
                    dominanceRatio: amp / other,
                    reversals: 0
                ))
            }
            return out
        }
        lastSample = s

        let dp = Self.wrapAngle(s.pitch - base.pitch)
        let dy = Self.wrapAngle(s.yaw - base.yaw)
        let dr = Self.wrapAngle(s.roll - base.roll)

        // 3. 更新静止重武装状态（冷却过期后，连续静止满 0.3s 才重新武装）
        updateArming(t: t, rotX: s.rotX, rotZ: s.rotZ)

        // 4. 0.9s 内的连续摇头合并窗口：若仍在摇晃则延长合并窗、直接吞掉避免拆成两次
        if lastTriggerKind == .shake, t <= lastShakeMergeUntil {
            if abs(s.rotZ) >= config.shakeRateThreshold * config.candidateLogRatio {
                // 持续摇头中，把静止起点清空并继续吸收（不突破最晚合并窗）
                stillSince = nil
                return out
            }
        }

        // 5. 推进四个手势状态机（按互斥优先级：tilt / chinUp / shake / nod）
        stepTilt(t: t, dp: dp, dy: dy, dr: dr, rotY: s.rotY, out: &out)
        if !out.events.isEmpty {
            return out
        }

        stepChinUp(t: t, dp: dp, dy: dy, dr: dr, rotX: s.rotX, out: &out)
        if !out.events.isEmpty {
            return out
        }

        stepShake(t: t, pitch: s.pitch, yaw: s.yaw, rotZ: s.rotZ, out: &out)
        if !out.events.isEmpty {
            return out
        }

        // 纯日志 chinUp 不再抢占或清空 nodTrack，避免吞掉点头前半程导致 nod 幅度不足漏检
        let chinUpBusy: Bool = switch chinUpState {
        case .idle: false
        case .holding, .returning: true
        }
        stepNod(t: t, pitch: s.pitch, yaw: s.yaw, roll: s.roll, rotX: s.rotX, out: &out)

        // 6. 所有活动手势空闲时更新基线；静止满 1s 后加快收敛避免换姿势后长期偏移
        let anyActive = nodTrack != nil || shakeTrack != nil || {
            if case .idle = tiltState { return false }
            return true
        }() || chinUpBusy
        if !anyActive {
            let calmLong = stillSince.map { t - $0 >= 1.0 } ?? false
            let a = calmLong ? max(config.baselineAlpha, 0.05) : config.baselineAlpha
            baseline = Baseline(
                pitch: Self.wrapAngle(base.pitch + a * dp),
                yaw: Self.wrapAngle(base.yaw + a * dy),
                roll: Self.wrapAngle(base.roll + a * dr)
            )
        }

        return out
    }

    // MARK: - 冷却与静止重武装

    private mutating func updateArming(t: TimeInterval, rotX: Double, rotZ: Double) {
        let isStill = abs(rotX) < config.stillRateXRadPerSec && abs(rotZ) < config.stillRateZRadPerSec
        if isStill {
            if stillSince == nil { stillSince = t }
        } else {
            stillSince = nil
        }
        if !armed, t - lastTriggerTime >= config.cooldownSec {
            if let ss = stillSince, t - ss >= config.rearmStillSec {
                armed = true
            } else if t - lastTriggerTime >= config.maxRearmWaitSec {
                armed = true
            }
        }
    }

    /// 检查当前是否允许触发；不允许则返回具体被拒原因（冷却中 / 未静止）。
    private func gateRejectReason(at t: TimeInterval, isPrimary: Bool = true) -> HeadGestureRejectReason? {
        if isPrimary {
            if t - lastTriggerTime < config.cooldownSec {
                return .cooldown
            }
            if !armed {
                return .notStill
            }
            return nil
        } else {
            if t - lastAuxTriggerTime < config.cooldownSec {
                return .cooldown
            }
            return nil
        }
    }

    private mutating func commitTrigger(_ event: HeadGestureEvent, out: inout HeadGestureStepOutput) {
        out.events.append(event)
        let isPrimary = (event.kind == .nod || event.kind == .shake)
        if isPrimary {
            lastTriggerTime = event.timestamp
            lastTriggerKind = event.kind
            armed = false
            stillSince = nil
            nodTrack = nil
            shakeTrack = nil
            chinUpState = .idle
            if event.kind == .shake {
                lastShakeMergeUntil = event.timestamp + config.shakeMergeWindowSec
            } else {
                lastShakeMergeUntil = -.infinity
            }
            if case .holding = tiltState { tiltState = .idle }
        } else {
            // 纯日志的 tilt / chinUp 不锁死 nod / shake 的冷却与静止重武装；
            // 但 chinUp 确认完成时清掉其回落段带起的 nodTrack，避免残留 startPitch 污染紧随其后的真 nod
            lastAuxTriggerTime = event.timestamp
            if event.kind == .chinUp {
                chinUpState = .idle
                nodTrack = nil
            }
        }
    }

    // MARK: - 点头 nod

    private mutating func stepNod(
        t: TimeInterval,
        pitch: Double,
        yaw: Double,
        roll: Double,
        rotX: Double,
        out: inout HeadGestureStepOutput
    ) {
        let absRx = abs(rotX)

        let startAmp = config.nodMinAmplitudeRad * config.candidateLogRatio
        let startRate = config.nodRateThreshold * config.candidateLogRatio

        if nodTrack == nil {
            // 必须由角速度触发入栈，严禁凭静态偏角入栈锁死基线
            guard absRx >= startRate else { return }
            let sign: Double = rotX >= 0 ? 1 : -1
            nodTrack = NodTrack(
                startTime: t,
                startPitch: pitch,
                startYaw: yaw,
                startRoll: roll,
                peakRate: absRx,
                peakPitchAmp: 0,
                peakPitchSign: sign,
                maxYawAmp: 0,
                maxRollAmp: 0,
                sawPeak: false,
                lastRateSign: sign
            )
            return
        }

        var tr = nodTrack!
        let dp = Self.wrapAngle(pitch - tr.startPitch)
        let dy = Self.wrapAngle(yaw - tr.startYaw)
        let dr = Self.wrapAngle(roll - tr.startRoll)
        let absDp = abs(dp)
        let absDy = abs(dy)
        let absDr = abs(dr)
        let elapsed = t - tr.startTime
        if elapsed < 0 {
            nodTrack = nil
            return
        }

        tr.peakRate = max(tr.peakRate, absRx)
        if absDp > tr.peakPitchAmp {
            tr.peakPitchAmp = absDp
            tr.peakPitchSign = dp >= 0 ? 1 : -1
        }
        tr.maxYawAmp = max(tr.maxYawAmp, absDy)
        tr.maxRollAmp = max(tr.maxRollAmp, absDr)

        // 达到单程拐点（开始回摆或已从峰值回落）
        if tr.peakPitchAmp >= startAmp, absDp < tr.peakPitchAmp * 0.85 {
            tr.sawPeak = true
        }

        let ratio = tr.peakPitchAmp / max(tr.maxYawAmp, 1e-4)

        // 情况 A：回到峰值的 45% 以内 → 结算本次点头候选
        if tr.sawPeak, absDp <= tr.peakPitchAmp * config.returnToPeakRatio {
            nodTrack = nil
            let durMs = Int((elapsed * 1000).rounded())
            // 若幅度与速度都没达到候选线，静默丢弃
            guard tr.peakPitchAmp >= startAmp || tr.peakRate >= startRate else { return }

            if let gate = gateRejectReason(at: t) {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: gate, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            if elapsed < config.nodMinDurationSec || elapsed > config.nodSlowMaxDurationSec {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            if tr.peakPitchAmp < config.nodMinAmplitudeRad {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .lowAmplitude, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            if tr.peakRate < config.nodRateThreshold {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .lowSpeed, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            if ratio < config.axisDominanceRatio {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            let slowTag = elapsed > config.nodMaxDurationSec ? "慢点头兜底" : "常规"
            commitTrigger(HeadGestureEvent(
                kind: .nod, timestamp: t,
                peakRateRadPerSec: tr.peakRate, durationMs: durMs,
                amplitudeRad: tr.peakPitchAmp, dominanceRatio: ratio,
                reversals: 1, detail: slowTag
            ), out: &out)
            return
        }

        // 情况 B：超时未回位（超过慢点头兜底 1.5s）
        if elapsed > config.nodSlowMaxDurationSec {
            nodTrack = nil
            if tr.peakPitchAmp >= startAmp || tr.peakRate >= startRate {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: Int((elapsed * 1000).rounded()),
                    dominanceRatio: ratio, reversals: tr.sawPeak ? 1 : 0
                ))
            }
            return
        }

        nodTrack = tr
    }

    // MARK: - 摇头 shake（至少 2 次反向；0.9s 合并）

    private mutating func stepShake(
        t: TimeInterval,
        pitch: Double,
        yaw: Double,
        rotZ: Double,
        out: inout HeadGestureStepOutput
    ) {
        let absRz = abs(rotZ)

        let candAmp = config.shakeMinAmplitudeRad * config.candidateLogRatio
        let candRate = config.shakeRateThreshold * config.candidateLogRatio

        if shakeTrack == nil {
            // 必须由角速度触发入栈，严禁凭静态 yaw 偏角入栈锁死基线
            guard absRz >= candRate else { return }
            let dir: Double = rotZ >= 0 ? 1 : -1
            shakeTrack = ShakeTrack(
                startTime: t,
                startPitch: pitch,
                startYaw: yaw,
                lastDir: dir,
                lastReversalTime: t,
                reversals: 0,
                peakRate: absRz,
                maxYawPos: 0,
                maxYawNeg: 0,
                maxPitchAmp: 0,
                settleSince: nil
            )
            return
        }

        var tr = shakeTrack!
        let dp = Self.wrapAngle(pitch - tr.startPitch)
        let dy = Self.wrapAngle(yaw - tr.startYaw)
        let absDp = abs(dp)
        let elapsed = t - tr.startTime
        if elapsed < 0 {
            shakeTrack = nil
            return
        }

        tr.peakRate = max(tr.peakRate, absRz)
        tr.maxYawPos = max(tr.maxYawPos, dy)
        tr.maxYawNeg = max(tr.maxYawNeg, -dy)
        tr.maxPitchAmp = max(tr.maxPitchAmp, absDp)

        // 统计有效反向次数（反方向角速度达到反向门槛且距上次反向 >= minReversalGapSec）
        let reversalRate = config.shakeRateThreshold * config.shakeReversalRateRatio
        if -tr.lastDir * rotZ >= reversalRate, t - tr.lastReversalTime >= config.minReversalGapSec {
            tr.reversals += 1
            tr.lastDir = -tr.lastDir
            tr.lastReversalTime = t
            tr.settleSince = nil
        }

        // 单程或双边最大幅度（取 max(单侧最大偏移, 峰峰一半) 以兼容不对称摇头）
        let shakeAmp = max(max(tr.maxYawPos, tr.maxYawNeg), (tr.maxYawPos + tr.maxYawNeg) * 0.5)
        let ratio = shakeAmp / max(tr.maxPitchAmp, 1e-4)

        // 达到 >= 2 次反向且角速度回落并静默 settleHoldSec → 判定完成
        let isSlow = absRz <= config.shakeRateThreshold * config.shakeEndRateRatio
        if isSlow {
            if tr.settleSince == nil { tr.settleSince = t }
        } else {
            tr.settleSince = nil
        }

        let settled = (tr.settleSince.map { t - $0 >= config.shakeSettleHoldSec } ?? false)
        let timedOut = elapsed > config.shakeMaxDurationSec
        let earlyValid = tr.reversals >= config.shakeMinReversals + 1
            && elapsed >= config.shakeMinDurationSec
            && shakeAmp >= config.shakeMinAmplitudeRad
            && tr.peakRate >= config.shakeRateThreshold
            && ratio >= config.axisDominanceRatio

        // 若已经达到 >= 3 次反向且各项达标（不必等完全停稳，防连续摇头拖到超时），
        // 或 >= 2 次反向并回稳，或超时收尾，结算本次候选
        if earlyValid || (tr.reversals >= config.shakeMinReversals && settled) || (settled && elapsed >= 0.25) || timedOut {
            shakeTrack = nil
            let durMs = Int((elapsed * 1000).rounded())
            guard shakeAmp >= candAmp || tr.peakRate >= candRate else { return }

            if let gate = gateRejectReason(at: t) {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: gate, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if timedOut && tr.reversals < config.shakeMinReversals {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if tr.reversals < config.shakeMinReversals {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .insufficientReversals, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if elapsed < config.shakeMinDurationSec {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if shakeAmp < config.shakeMinAmplitudeRad {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .lowAmplitude, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if tr.peakRate < config.shakeRateThreshold {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .lowSpeed, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if ratio < config.axisDominanceRatio {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }

            commitTrigger(HeadGestureEvent(
                kind: .shake, timestamp: t,
                peakRateRadPerSec: tr.peakRate, durationMs: durMs,
                amplitudeRad: shakeAmp, dominanceRatio: ratio,
                reversals: tr.reversals, detail: "rev=\(tr.reversals)"
            ), out: &out)
            return
        }

        shakeTrack = tr
    }

    // MARK: - 左右歪头并停住 tiltLeft / tiltRight

    private mutating func stepTilt(
        t: TimeInterval,
        dp: Double,
        dy: Double,
        dr: Double,
        rotY: Double,
        out: inout HeadGestureStepOutput
    ) {
        let absDr = abs(dr)
        let otherAmp = max(abs(dp), abs(dy))
        let absRy = abs(rotY)

        switch tiltState {
        case .idle:
            guard absDr >= config.tiltEnterRad else { return }
            // 进入前若副轴已超限：记一次节流被拒但不进 holding，避免冻结基线并 50Hz 震荡刷屏
            if otherAmp >= config.tiltMaxOtherAngleRad {
                let kind: HeadGestureKind = dr < 0 ? .tiltLeft : .tiltRight
                emitRejection(HeadGestureRejection(
                    candidate: kind, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: absRy, amplitudeRad: absDr,
                    durationMs: 0, dominanceRatio: absDr / max(otherAmp, 1e-4), reversals: 0
                ), out: &out)
                return
            }
            let dir: Double = dr < 0 ? -1 : 1
            tiltState = .holding(
                dir: dir,
                startTime: t,
                peakRollAmp: absDr,
                peakRate: absRy,
                maxOtherAmp: otherAmp
            )

        case let .holding(dir, startTime, peakRollAmp, peakRate, maxOtherAmp):
            let kind: HeadGestureKind = dir < 0 ? .tiltLeft : .tiltRight
            let elapsed = t - startTime
            let newPeakRoll = max(peakRollAmp, absDr)
            let newPeakRate = max(peakRate, absRy)
            let newOther = max(maxOtherAmp, otherAmp)
            let ratio = newPeakRoll / max(newOther, 1e-4)

            // 期间 |pitch| 或 |yaw| 偏移超 12° → 作废
            if newOther >= config.tiltMaxOtherAngleRad {
                tiltState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: kind, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: newPeakRate, amplitudeRad: newPeakRoll,
                    durationMs: Int((max(0, elapsed) * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            // 未满 350ms 就回正（退到退出阈值或反方向）→ 记被拒（超时/保持不足）
            if dr * dir < config.tiltExitRad {
                tiltState = .idle
                if newPeakRoll >= config.tiltEnterRad {
                    out.rejections.append(HeadGestureRejection(
                        candidate: kind, reason: .timeout, timestamp: t,
                        peakRateRadPerSec: newPeakRate, amplitudeRad: newPeakRoll,
                        durationMs: Int((max(0, elapsed) * 1000).rounded()),
                        dominanceRatio: ratio, reversals: 0
                    ))
                }
                return
            }

            // 保持满 350ms 且仍 >= 20° → 触发并进入 latched（迟滞退出）
            if elapsed >= config.tiltHoldMinSec, dr * dir >= config.tiltEnterRad {
                if let gate = gateRejectReason(at: t, isPrimary: false) {
                    tiltState = .latched(dir: dir)
                    out.rejections.append(HeadGestureRejection(
                        candidate: kind, reason: gate, timestamp: t,
                        peakRateRadPerSec: newPeakRate, amplitudeRad: newPeakRoll,
                        durationMs: Int((elapsed * 1000).rounded()),
                        dominanceRatio: ratio, reversals: 0
                    ))
                    return
                }
                tiltState = .latched(dir: dir)
                let deg = Int((dr * 180.0 / .pi).rounded())
                commitTrigger(HeadGestureEvent(
                    kind: kind, timestamp: t,
                    peakRateRadPerSec: newPeakRate,
                    durationMs: Int((elapsed * 1000).rounded()),
                    amplitudeRad: newPeakRoll, dominanceRatio: ratio,
                    reversals: 0, detail: "roll=\(deg)deg"
                ), out: &out)
                return
            }

            tiltState = .holding(
                dir: dir,
                startTime: startTime,
                peakRollAmp: newPeakRoll,
                peakRate: newPeakRate,
                maxOtherAmp: newOther
            )

        case let .latched(dir):
            // 迟滞退出：必须回正到 10° 以内（或反向）才解除锁存
            if dr * dir <= config.tiltExitRad {
                tiltState = .idle
            }
        }
    }

    // MARK: - 抬下巴再放回 chinUp（hareeshduro 状态机）

    private mutating func stepChinUp(
        t: TimeInterval,
        dp: Double,
        dy: Double,
        dr: Double,
        rotX: Double,
        out: inout HeadGestureStepOutput
    ) {
        let absDy = abs(dy)
        let absDr = abs(dr)
        let absRx = abs(rotX)

        switch chinUpState {
        case .idle:
            // 相对慢跟随基线向上抬起 >= 15°（+Δpitch）
            guard dp >= config.chinUpEnterRad else { return }
            if absDy > config.chinUpMaxYawRad || absDr > config.chinUpMaxRollRad {
                let other = max(absDy, absDr)
                emitRejection(HeadGestureRejection(
                    candidate: .chinUp, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: absRx, amplitudeRad: dp,
                    durationMs: 0, dominanceRatio: dp / max(other, 1e-4), reversals: 0
                ), out: &out)
                return
            }
            chinUpState = .holding(
                startTime: t,
                peakPitch: dp,
                peakRate: absRx,
                maxYawAmp: absDy,
                maxRollAmp: absDr
            )

        case let .holding(startTime, peakPitch, peakRate, maxYawAmp, maxRollAmp):
            let elapsed = t - startTime
            let newPeak = max(peakPitch, dp)
            let newRate = max(peakRate, absRx)
            let newYaw = max(maxYawAmp, absDy)
            let newRoll = max(maxRollAmp, absDr)
            let other = max(newYaw, newRoll)
            let ratio = newPeak / max(other, 1e-4)

            if newYaw > config.chinUpMaxYawRad || newRoll > config.chinUpMaxRollRad {
                chinUpState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: .chinUp, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: newRate, amplitudeRad: newPeak,
                    durationMs: Int((max(0, elapsed) * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            if elapsed > config.chinUpHoldMaxSec {
                chinUpState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: .chinUp, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: newRate, amplitudeRad: newPeak,
                    durationMs: Int((elapsed * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            // 离开保持区（回落到峰值 75% 以下）
            if dp < newPeak * config.chinUpLeaveHoldRatio {
                if elapsed < config.chinUpHoldMinSec {
                    // 停留不到 0.25s：不属于抬下巴，静默退回（快速动作交由 nod 处理）
                    chinUpState = .idle
                    return
                }
                // 已经一步回落到 45% 以内时直接结算，否则进 returning 等待 0.8s 内回落
                if dp <= newPeak * config.returnToPeakRatio {
                    chinUpState = .idle
                    finalizeChinUp(
                        t: t, totalDuration: elapsed, holdDuration: elapsed,
                        peakPitch: newPeak, peakRate: newRate, ratio: ratio, out: &out
                    )
                    return
                }
                chinUpState = .returning(
                    startTime: startTime,
                    holdEndTime: t,
                    holdDuration: elapsed,
                    peakPitch: newPeak,
                    peakRate: newRate,
                    maxYawAmp: newYaw,
                    maxRollAmp: newRoll
                )
                return
            }

            chinUpState = .holding(
                startTime: startTime,
                peakPitch: newPeak,
                peakRate: newRate,
                maxYawAmp: newYaw,
                maxRollAmp: newRoll
            )

        case let .returning(startTime, holdEndTime, holdDuration, peakPitch, peakRate, maxYawAmp, maxRollAmp):
            let retElapsed = t - holdEndTime
            let totalElapsed = t - startTime
            let newPeak = max(peakPitch, dp)
            let newRate = max(peakRate, absRx)
            let newYaw = max(maxYawAmp, absDy)
            let newRoll = max(maxRollAmp, absDr)
            let other = max(newYaw, newRoll)
            let ratio = newPeak / max(other, 1e-4)

            if newYaw > config.chinUpMaxYawRad || newRoll > config.chinUpMaxRollRad {
                chinUpState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: .chinUp, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: newRate, amplitudeRad: newPeak,
                    durationMs: Int((max(0, totalElapsed) * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            if retElapsed > config.chinUpReturnMaxSec {
                chinUpState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: .chinUp, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: newRate, amplitudeRad: newPeak,
                    durationMs: Int((max(0, totalElapsed) * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            if dp <= newPeak * config.returnToPeakRatio {
                chinUpState = .idle
                finalizeChinUp(
                    t: t, totalDuration: totalElapsed, holdDuration: holdDuration,
                    peakPitch: newPeak, peakRate: newRate, ratio: ratio, out: &out
                )
                return
            }

            chinUpState = .returning(
                startTime: startTime,
                holdEndTime: holdEndTime,
                holdDuration: holdDuration,
                peakPitch: newPeak,
                peakRate: newRate,
                maxYawAmp: newYaw,
                maxRollAmp: newRoll
            )
        }
    }

    private mutating func finalizeChinUp(
        t: TimeInterval,
        totalDuration: Double,
        holdDuration: Double,
        peakPitch: Double,
        peakRate: Double,
        ratio: Double,
        out: inout HeadGestureStepOutput
    ) {
        let durMs = Int((max(0, totalDuration) * 1000).rounded())
        if let gate = gateRejectReason(at: t, isPrimary: false) {
            out.rejections.append(HeadGestureRejection(
                candidate: .chinUp, reason: gate, timestamp: t,
                peakRateRadPerSec: peakRate, amplitudeRad: peakPitch,
                durationMs: durMs, dominanceRatio: ratio, reversals: 1
            ))
            return
        }
        commitTrigger(HeadGestureEvent(
            kind: .chinUp, timestamp: t,
            peakRateRadPerSec: peakRate, durationMs: durMs,
            amplitudeRad: peakPitch, dominanceRatio: ratio,
            reversals: 1, detail: "hold=\(Int((holdDuration * 1000).rounded()))ms"
        ), out: &out)
    }

    private static func wrapAngle(_ a: Double) -> Double {
        var x = a
        while x > .pi { x -= 2 * .pi }
        while x < -.pi { x += 2 * .pi }
        return x
    }
}

/// 头部手势回答武装所需的单个房间快照（纯 Foundation，离线可测）。
nonisolated struct HeadGestureAnswerRoomState: Sendable, Equatable {
    let room: String
    let isActiveRoom: Bool
    let connected: Bool
    let botOn: Bool
    let wait: String
    let opts: [String]
    let optl: [String]
    let logID: String?
    let voicePlaying: Bool
    let holdingToTalk: Bool
}

/// 头部手势回答武装状态机（纯逻辑，零 CoreMotion / LiveKit 依赖）。
///
/// 规则：
/// - 武装只看选项卡在不在：`cc.bot.state` 里 `wait` 非空且有效 `opts` >= 2 个即武装；
/// - 若该房间正在播语音，等语音播完后武装；没在播语音（静音/纯文字）则收到 wait 立即武装；
/// - 不限时长，持续武装直到 `wait` 清掉 / `opts < 2` / 换新问题 / 新一轮开始；
/// - 用户发语音、打字、点别的操作均不消费武装（按住说话期间仅暂停防误触，松手卡还在就继续武装）；
/// - 唯一消费条件：同一个 `waitKey` 已通过手势发出过一次，防止重复发送；
/// - 耳机断开时暂停武装（不消费），重戴继续；
/// - 武装内只认 `nod`（发 `opts[0]` + `optl[0]`）与 `shake`（发 `opts[1]` + `optl[1]`），歪头/抬下巴绝不触发。
nonisolated struct HeadGestureAnswerArmer: Sendable {
    struct Target: Sendable, Equatable {
        let room: String
        let waitKey: String
        let wait: String
        let opts: [String]
        let optl: [String]
        let logID: String?
    }

    enum Phase: Sendable, Equatable {
        case idle
        case waitingVoiceEnd(Target)
        case armed(Target, armedAt: TimeInterval, expiresAt: TimeInterval?, startedWithoutVoice: Bool)
    }

    enum Action: Sendable, Equatable {
        case log(String)
        case send(room: String, gesture: HeadGestureKind, text: String, label: String)
    }

    let config: HeadGestureConfig
    private(set) var phase: Phase = .idle
    private var consumedKeys: [String] = []
    private let maxConsumedKeys = 64

    init(config: HeadGestureConfig = .round2) {
        self.config = config
    }

    var isArmed: Bool {
        if case .armed = phase { return true }
        return false
    }

    var nextExpiry: TimeInterval? {
        if case let .armed(_, _, exp, _) = phase { return exp }
        return nil
    }

    mutating func reconcile(
        rooms: [HeadGestureAnswerRoomState],
        headphoneConnected: Bool = true,
        now: TimeInterval
    ) -> [Action] {
        var actions: [Action] = []

        // 1. 先检查当前已待武装 / 已武装的目标是否仍有效
        switch phase {
        case .idle:
            break

        case let .waitingVoiceEnd(target):
            if let reason = invalidationReason(target: target, rooms: rooms) {
                // 武装只跟选项卡走，任何外部状态变化都不消费 waitKey（唯一消费点在手势成功发出时）
                disarm(target: target, reason: reason, consume: false, actions: &actions)
            } else if let st = rooms.first(where: { $0.room == target.room }), !st.voicePlaying {
                if headphoneConnected {
                    let exp = config.answerWindowSec.map { now + $0 }
                    let winText = config.answerWindowSec.map { "\(Self.fmt($0))s" } ?? "持续武装"
                    phase = .armed(target, armedAt: now, expiresAt: exp, startedWithoutVoice: false)
                    actions.append(.log(
                        "武装开始：房间=\(target.room) 来源=语音播完 窗口=\(winText) "
                        + "nod=「\(target.optl[0])」 shake=「\(target.optl[1])」"
                    ))
                } else {
                    // 耳机此时没连，不消费；待重戴耳机时继续武装
                    disarm(target: target, reason: "语音播完但耳机未连（暂停，重戴继续）", consume: false, actions: &actions)
                }
            }

        case let .armed(target, armedAt, expiresAt, startedWithoutVoice):
            if let reason = invalidationReason(target: target, rooms: rooms) {
                disarm(target: target, reason: reason, consume: false, actions: &actions)
            } else if !headphoneConnected {
                // 耳机断开：暂停武装但不消费，重戴时若同一问题仍在等待则自动继续武装
                disarm(target: target, reason: "耳机已断开（暂停，重戴继续）", consume: false, actions: &actions)
            } else if let st = rooms.first(where: { $0.room == target.room }),
                      startedWithoutVoice,
                      st.voicePlaying,
                      now - armedAt <= config.answerVoiceLateStartGraceSec {
                // wait 比语音早到一点点：切回等语音播完再武装
                phase = .waitingVoiceEnd(target)
                actions.append(.log("待武装（语音开播，改为播完后武装）：房间=\(target.room)"))
            } else if let exp = expiresAt, now >= exp {
                disarm(target: target, reason: "窗口超时", consume: true, actions: &actions)
            }
        }

        // 2. 若当前空闲，寻找可武装的房间（耳机未连时不武装、不消费）
        if case .idle = phase, headphoneConnected {
            let candidates: [(HeadGestureAnswerRoomState, Target)] = rooms.compactMap { st in
                guard st.connected, !st.holdingToTalk, let target = Self.makeTarget(from: st) else { return nil }
                guard !consumedKeys.contains(target.waitKey) else { return nil }
                return (st, target)
            }
            let picked = candidates.first(where: { $0.0.voicePlaying })
                ?? candidates.first(where: { $0.0.isActiveRoom })
                ?? candidates.first
            if let (st, target) = picked {
                if st.voicePlaying {
                    phase = .waitingVoiceEnd(target)
                    actions.append(.log(
                        "待武装（等待语音播完）：房间=\(target.room) "
                        + "nod=「\(target.optl[0])」 shake=「\(target.optl[1])」"
                    ))
                } else {
                    let exp = config.answerWindowSec.map { now + $0 }
                    let winText = config.answerWindowSec.map { "\(Self.fmt($0))s" } ?? "持续武装"
                    phase = .armed(target, armedAt: now, expiresAt: exp, startedWithoutVoice: true)
                    actions.append(.log(
                        "武装开始：房间=\(target.room) 来源=无语音立即开始 窗口=\(winText) "
                        + "nod=「\(target.optl[0])」 shake=「\(target.optl[1])」"
                    ))
                }
            }
        }

        return actions
    }

    mutating func handleGesture(_ kind: HeadGestureKind, now: TimeInterval) -> [Action] {
        // 只允许 nod / shake 触发回答；歪头、抬下巴仍只打日志
        guard kind == .nod || kind == .shake else { return [] }
        guard case let .armed(target, _, expiresAt, _) = phase else { return [] }

        var actions: [Action] = []
        if let exp = expiresAt, now > exp {
            disarm(target: target, reason: "窗口超时", consume: true, actions: &actions)
            return actions
        }

        let idx = (kind == .nod) ? 0 : 1
        let text = target.opts[idx]
        let label = target.optl[idx]
        actions.append(.log(
            "头部手势回答触发：房间=\(target.room) gesture=\(kind.rawValue) "
            + "label=「\(label)」 text=「\(text)」"
        ))
        disarm(target: target, reason: "已通过手势回答(\(kind.rawValue))", consume: true, actions: &actions)
        actions.append(.send(room: target.room, gesture: kind, text: text, label: label))
        return actions
    }

    mutating func disarmForUserAction(
        room: String?,
        reason: String,
        fallbackWaitKey: String? = nil
    ) -> [Action] {
        let target: Target? = switch phase {
        case .idle: nil
        case let .waitingVoiceEnd(t): t
        case let .armed(t, _, _, _): t
        }
        if let target {
            if let room, room != target.room { return [] }
            var actions: [Action] = []
            disarm(target: target, reason: "用户操作(\(reason))", consume: true, actions: &actions)
            return actions
        }
        // 按住说话期间已先暂停到 idle：若真正发出语音，仍消费该房当前 waitKey 防重武装
        if let key = fallbackWaitKey, !key.isEmpty {
            rememberConsumed(key)
            return [.log("武装消费：房间=\(room ?? "-") 原因=用户操作(\(reason))")]
        }
        return []
    }

    private func invalidationReason(target: Target, rooms: [HeadGestureAnswerRoomState]) -> String? {
        guard let st = rooms.first(where: { $0.room == target.room }), st.connected else {
            return "房间断开"
        }
        if st.holdingToTalk {
            return "用户按住说话"
        }
        if let newLog = st.logID, let oldLog = target.logID, !newLog.isEmpty, !oldLog.isEmpty, newLog != oldLog {
            return "新一轮开始"
        }
        let w = st.wait.trimmingCharacters(in: .whitespacesAndNewlines)
        if w.isEmpty {
            return st.botOn ? "新一轮开始" : "wait已清除"
        }
        guard let nextTarget = Self.makeTarget(from: st) else {
            return "选项不足2个"
        }
        if nextTarget.waitKey != target.waitKey {
            return "新问题到来"
        }
        return nil
    }

    private mutating func disarm(target: Target, reason: String, consume: Bool, actions: inout [Action]) {
        phase = .idle
        if consume {
            rememberConsumed(target.waitKey)
        }
        actions.append(.log("武装结束：房间=\(target.room) 原因=\(reason)"))
    }

    private mutating func rememberConsumed(_ key: String) {
        if !consumedKeys.contains(key) {
            consumedKeys.append(key)
            if consumedKeys.count > maxConsumedKeys {
                consumedKeys.removeFirst(consumedKeys.count - maxConsumedKeys)
            }
        }
    }

    static func makeTarget(from st: HeadGestureAnswerRoomState) -> Target? {
        let w = st.wait.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return nil }
        var cleanOpts: [String] = []
        var cleanOptl: [String] = []
        for (i, rawOpt) in st.opts.enumerated() {
            let opt = rawOpt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !opt.isEmpty, !cleanOpts.contains(opt) else { continue }
            let rawLabel = st.optl.indices.contains(i)
                ? st.optl[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            cleanOpts.append(opt)
            cleanOptl.append(rawLabel.isEmpty ? opt : rawLabel)
        }
        guard cleanOpts.count >= 2 else { return nil }
        let key = "\(st.room)|\(w)|\(cleanOpts[0])|\(cleanOpts[1])|\(st.logID ?? "")"
        return Target(room: st.room, waitKey: key, wait: w, opts: cleanOpts, optl: cleanOptl, logID: st.logID)
    }

    private static func fmt(_ v: Double) -> String {
        String(format: "%.1f", v)
    }
}

/// 后台 / 锁屏采样连续性统计窗口（纯逻辑）。
nonisolated struct HeadGestureTelemetryWindow: Sendable, Equatable {
    struct Summary: Sendable, Equatable {
        let stateLabel: String
        let locked: Bool
        let elapsedSec: Double
        let sampleCount: Int
        let hz: Double
        let maxGapMs: Int
    }

    private(set) var stateLabel: String
    private(set) var locked: Bool
    private(set) var startWall: TimeInterval
    private(set) var sampleCount: Int = 0
    private(set) var lastSampleWall: TimeInterval?
    private(set) var maxGapSec: Double = 0

    init(stateLabel: String, locked: Bool, startWall: TimeInterval) {
        self.stateLabel = stateLabel
        self.locked = locked
        self.startWall = startWall
    }

    mutating func recordSample(wallNow: TimeInterval) {
        if let prev = lastSampleWall {
            let gap = max(0, wallNow - prev)
            if gap > maxGapSec { maxGapSec = gap }
        }
        lastSampleWall = wallNow
        sampleCount += 1
    }

    func snapshot(wallNow: TimeInterval) -> Summary {
        let elapsed = max(0, wallNow - startWall)
        let hz = elapsed > 0.01 ? Double(sampleCount) / elapsed : 0
        return Summary(
            stateLabel: stateLabel,
            locked: locked,
            elapsedSec: elapsed,
            sampleCount: sampleCount,
            hz: hz,
            maxGapMs: Int((maxGapSec * 1000).rounded())
        )
    }

    mutating func reset(stateLabel: String, locked: Bool, startWall: TimeInterval) {
        self.stateLabel = stateLabel
        self.locked = locked
        self.startWall = startWall
        self.sampleCount = 0
        self.lastSampleWall = nil
        self.maxGapSec = 0
    }
}

#if os(iOS) && canImport(CoreMotion)

import AVFoundation
import CoreMotion
import UIKit

/// AirPods 头部动作识别原型（第二轮：只打 `[CCHeadGesture]` 诊断日志，不触发任何动作）。
nonisolated final class HeadGestureDetector: @unchecked Sendable {
    static let shared = HeadGestureDetector()
    static let logTag = "CCHeadGesture"

    private struct RuntimeContext: Sendable, Equatable {
        var inBackground: Bool = false
        var screenLocked: Bool = false
        var audioState: String = "普通前台"
    }

    private let config = HeadGestureConfig.round2
    private let motionManager = CMHeadphoneMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "cc.headgesture.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()
    private let contextLock = NSLock()
    private var context = RuntimeContext()
    private var restartingMotion = false

    // ⬇︎ 以下只在 `motionQueue` 上读写。
    private var classifier: HeadGestureClassifier
    private var rateAudit: HeadGestureRateAudit
    private var bgWindow: HeadGestureTelemetryWindow?
    private var heartbeatWindow: HeadGestureTelemetryWindow?
    private var loggedFirstFrame = false
    private var loggedErrorOnce = false
    private var lastRateRecoveryWall: TimeInterval = -.infinity

    // ⬇︎ 以下只在 MainActor 上读写。
    @MainActor private var started = false
    @MainActor private var headphoneConnected = false
    @MainActor private weak var rooms: CCRooms?
    @MainActor private var observers: [NSObjectProtocol] = []
    @MainActor private var contextTimer: Timer?
    @MainActor private var armer = HeadGestureAnswerArmer(config: .round2)
    @MainActor private var armExpiryTask: Task<Void, Never>?
    private var delegateProxy: DelegateProxy?

    private init() {
        self.classifier = HeadGestureClassifier(config: config)
        self.rateAudit = HeadGestureRateAudit(intervalSec: config.heartbeatIntervalSec)
    }

    @MainActor
    func start(rooms: CCRooms) {
        self.rooms = rooms
        guard !started else { return }
        started = true

        let avail = motionManager.isDeviceMotionAvailable
        let auth = Self.authDescription(CMHeadphoneMotionManager.authorizationStatus())
        log(
            "启动(R2)：isDeviceMotionAvailable=\(avail) auth=\(auth) 基线=慢跟随α=\(fmt(config.baselineAlpha)) "
            + "nod(>=\(fmt(config.nodRateThreshold))rad/s/\(fmt(config.nodMinAmplitudeRad))rad/<=\(fmt(config.nodMaxDurationSec))s兜底\(fmt(config.nodSlowMaxDurationSec))s/回位\(Int(config.returnToPeakRatio * 100))%) "
            + "shake(>=\(fmt(config.shakeRateThreshold))rad/s/\(fmt(config.shakeMinAmplitudeRad))rad/rev>=\(config.shakeMinReversals)/<=\(fmt(config.shakeMaxDurationSec))s/合并\(fmt(config.shakeMergeWindowSec))s) "
            + "优势比>=\(fmt(config.axisDominanceRatio)) 冷却=\(fmt(config.cooldownSec))s+相对静止\(fmt(config.rearmStillSec))s(<\(fmt(config.stillRateXRadPerSec))/\(fmt(config.stillRateZRadPerSec))) "
            + "tilt(20°/10°/350ms) chinUp(15°/0.25-1.8s/回落0.8s)"
        )

        let proxy = DelegateProxy(owner: self)
        self.delegateProxy = proxy
        motionManager.delegate = proxy

        installLifecycleObservers()
        refreshContext(reason: "启动")

        if avail {
            beginMotionUpdates(reason: "启动")
        }
    }

    // MARK: - 生命周期与音频状态感知

    @MainActor
    private func installLifecycleObservers() {
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor () -> Void) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { body() }
            })
        }

        on(UIApplication.didEnterBackgroundNotification) { [weak self] in
            self?.handleBackgroundChange(inBackground: true, reason: "进入后台")
        }
        on(UIApplication.willEnterForegroundNotification) { [weak self] in
            self?.handleBackgroundChange(inBackground: false, reason: "回到前台")
            if self?.motionManager.isDeviceMotionAvailable == true,
               self?.motionManager.isDeviceMotionActive == false {
                self?.beginMotionUpdates(reason: "回前台补起")
            }
        }
        on(UIApplication.protectedDataWillBecomeUnavailableNotification) { [weak self] in
            self?.handleLockChange(locked: true, reason: "锁屏")
        }
        on(UIApplication.protectedDataDidBecomeAvailableNotification) { [weak self] in
            self?.handleLockChange(locked: false, reason: "解锁")
        }

        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshContext(reason: nil)
                if self.motionManager.isDeviceMotionAvailable,
                   !self.motionManager.isDeviceMotionActive,
                   !self.readRestartingMotion() {
                    self.beginMotionUpdates(reason: "定时自检补起")
                }
                self.reconcileAnswerArmer()
            }
        }
        t.tolerance = 0.25
        contextTimer = t
    }

    // MARK: - 头部手势回答（武装 / 解除 / 发送）

    /// bot 状态（wait/opts/on）或房间语音播报状态变化时调用（前后台/锁屏事件驱动）。
    @MainActor
    func botOrAudioStateChanged() {
        guard started else { return }
        reconcileAnswerArmer()
    }

    /// 用户点了快捷回复、打字发送、或真正发出语音时立即解除并消费武装。
    @MainActor
    func userActed(room: String?, reason: String) {
        guard started else { return }
        var fallbackKey: String?
        if let room, let slot = rooms?.slots.first(where: { $0.name == room }) {
            let snap = slot.botStatus.snap
            let st = HeadGestureAnswerRoomState(
                room: slot.name,
                isActiveRoom: rooms?.active?.name == slot.name,
                connected: slot.session.isConnected,
                botOn: snap?.on ?? false,
                wait: snap?.wait ?? "",
                opts: snap?.opts ?? [],
                optl: snap?.optl ?? [],
                logID: snap?.log,
                voicePlaying: false,
                holdingToTalk: slot.isHoldingToTalk
            )
            fallbackKey = HeadGestureAnswerArmer.makeTarget(from: st)?.waitKey
        }
        let actions = armer.disarmForUserAction(room: room, reason: reason, fallbackWaitKey: fallbackKey)
        executeAnswerActions(actions)
        scheduleArmExpiry()
    }

    @MainActor
    private func reconcileAnswerArmer() {
        guard let rooms else { return }
        let activeName = rooms.active?.name
        let states: [HeadGestureAnswerRoomState] = rooms.slots.map { slot in
            let snap = slot.botStatus.snap
            let local = CCLocalReplyPlayer.shared
            let syncedPlaying = CCPlaySyncDriver.shared.effective(slot.name)?.st == .playing
            let localPlaying = (local.room == slot.name && local.isPlaying)
            let remotePlaying = slot.playback.isActive && !slot.playback.isPaused
            let voicePlaying = !slot.isMuted && (
                slot.isSpeaking || localPlaying || syncedPlaying || remotePlaying
            )
            return HeadGestureAnswerRoomState(
                room: slot.name,
                isActiveRoom: slot.name == activeName,
                connected: slot.session.isConnected,
                botOn: snap?.on ?? false,
                wait: snap?.wait ?? "",
                opts: snap?.opts ?? [],
                optl: snap?.optl ?? [],
                logID: snap?.log,
                voicePlaying: voicePlaying,
                holdingToTalk: slot.isHoldingToTalk
            )
        }
        let actions = armer.reconcile(
            rooms: states,
            headphoneConnected: headphoneConnected,
            now: Date().timeIntervalSinceReferenceDate
        )
        executeAnswerActions(actions)
        scheduleArmExpiry()
    }

    @MainActor
    private func updateHeadphoneConnectedOnMain(_ connected: Bool) {
        guard started else { return }
        if headphoneConnected != connected {
            headphoneConnected = connected
            reconcileAnswerArmer()
        }
    }

    @MainActor
    private func handleDetectedGestureOnMain(_ kind: HeadGestureKind) {
        guard started else { return }
        // 触发前先刷新一次武装状态，防止锁屏后台 Timer 未跑而误用过期窗口或未感知到播完
        reconcileAnswerArmer()
        let actions = armer.handleGesture(kind, now: Date().timeIntervalSinceReferenceDate)
        executeAnswerActions(actions)
        scheduleArmExpiry()
    }

    @MainActor
    private func executeAnswerActions(_ actions: [HeadGestureAnswerArmer.Action]) {
        for action in actions {
            switch action {
            case let .log(msg):
                log(msg)
            case let .send(roomName, gesture, text, label):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部手势回答发送失败：找不到房间 \(roomName)")
                    continue
                }
                Task { @MainActor [weak self] in
                    let ok = await slot.quickReply.sendGesture(text, gesture: gesture.rawValue, label: label)
                    self?.log(
                        "头部手势回答发送\(ok ? "成功" : "失败")：房间=\(roomName) "
                        + "gesture=\(gesture.rawValue) label=「\(label)」"
                        + (ok ? "" : " err=\(slot.quickReply.lastError ?? "未知")")
                    )
                }
            }
        }
    }

    @MainActor
    private func scheduleArmExpiry() {
        armExpiryTask?.cancel()
        armExpiryTask = nil
        guard let exp = armer.nextExpiry else { return }
        let waitSec = max(0.05, exp - Date().timeIntervalSinceReferenceDate + 0.05)
        armExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(waitSec))
            guard !Task.isCancelled else { return }
            self?.reconcileAnswerArmer()
        }
    }

    @MainActor
    private func computeAudioState(inBackground: Bool) -> String {
        if let rooms {
            if rooms.slots.contains(where: { $0.isHoldingToTalk }) {
                return "按住说话"
            }
            if rooms.slots.contains(where: { $0.localMedia.isMicrophoneEnabled }) {
                return "语音常开(房间麦)"
            }
        }
        if CCBackgroundMic.shared.isRunning {
            let mode = CCExternalMic.shared.active ? "外接麦"
                : (CCHeadsetMute.shared.active ? "耳机静音模式" : "后台挂麦")
            return "语音常开(\(mode))"
        }
        return inBackground ? "普通后台" : "普通前台"
    }

    @MainActor
    private func handleBackgroundChange(inBackground: Bool, reason: String) {
        let locked = !UIApplication.shared.isProtectedDataAvailable
        let audio = computeAudioState(inBackground: inBackground)
        let next = RuntimeContext(inBackground: inBackground, screenLocked: locked, audioState: audio)
        updateContext(next, reason: reason)
    }

    @MainActor
    private func handleLockChange(locked: Bool, reason: String) {
        let inBg = UIApplication.shared.applicationState == .background
        let audio = computeAudioState(inBackground: inBg)
        let next = RuntimeContext(inBackground: inBg, screenLocked: locked, audioState: audio)
        updateContext(next, reason: reason)
    }

    @MainActor
    private func refreshContext(reason: String?) {
        let inBg = UIApplication.shared.applicationState == .background
        let locked = !UIApplication.shared.isProtectedDataAvailable
        let audio = computeAudioState(inBackground: inBg)
        let next = RuntimeContext(inBackground: inBg, screenLocked: locked, audioState: audio)
        let prev = readContext()
        if reason != nil || next != prev {
            updateContext(next, reason: reason ?? "音频状态变化")
        }
    }

    @MainActor
    private func updateContext(_ next: RuntimeContext, reason: String) {
        let prev = writeContext(next)
        let now = Date().timeIntervalSinceReferenceDate
        let active = motionManager.isDeviceMotionActive
        let avail = motionManager.isDeviceMotionAvailable
        log(
            "状态[\(reason)]：前后台=\(next.inBackground ? "后台" : "前台") "
            + "锁屏=\(next.screenLocked ? "是" : "否") 音频=\(next.audioState) "
            + "motionAvail=\(avail) motionActive=\(active)"
        )
        syncTelemetryWindow(prev: prev, next: next, now: now)
    }

    // ⚠️ 必须保持 nonisolated：在 @MainActor 方法里写给非主线程 OperationQueue / ObjC 回调的闭包，
    //    Swift 6 (-default-isolation=MainActor) 会隐式插 _swift_task_checkIsolatedSwift，
    //    回调落到 cc.headgesture.motion 队列时直接 dispatch_assert_queue_fail (SIGTRAP) 闪退。
    nonisolated private func syncTelemetryWindow(prev: RuntimeContext, next: RuntimeContext, now: TimeInterval) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            let wasBgOrLocked = prev.inBackground || prev.screenLocked
            let isBgOrLocked = next.inBackground || next.screenLocked

            if wasBgOrLocked, !isBgOrLocked {
                if let w = self.bgWindow {
                    let s = w.snapshot(wallNow: now)
                    self.log(
                        "回前台汇总：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                        + "时长=\(self.fmt(s.elapsedSec))s 期间样本=\(s.sampleCount) "
                        + "(\(self.fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                    )
                }
                self.bgWindow = nil
                self.heartbeatWindow = nil
            } else if !wasBgOrLocked, isBgOrLocked {
                self.bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
                self.heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
            } else if isBgOrLocked,
                      prev.audioState != next.audioState || prev.screenLocked != next.screenLocked {
                if let w = self.bgWindow {
                    let s = w.snapshot(wallNow: now)
                    self.log(
                        "后台段汇总：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                        + "时长=\(self.fmt(s.elapsedSec))s 期间样本=\(s.sampleCount) "
                        + "(\(self.fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                    )
                }
                self.bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
                self.heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
            }
        }
    }

    // MARK: - CoreMotion 订阅与处理

    nonisolated private func beginMotionUpdates(reason: String) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            let avail = self.motionManager.isDeviceMotionAvailable
            guard avail else {
                self.log("不启动监听（\(reason)）：isDeviceMotionAvailable=false")
                return
            }
            guard !self.motionManager.isDeviceMotionActive else { return }
            self.startMotionUpdatesLocked(reason: reason)
        }
    }

    /// 仅在 `motionQueue` 上调用：实际注册 CoreMotion 回调。
    nonisolated private func startMotionUpdatesLocked(reason: String) {
        let avail = motionManager.isDeviceMotionAvailable
        guard avail else { return }
        log("开始监听耳机姿态（\(reason)）：isDeviceMotionAvailable=\(avail)")
        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, error in
            guard let self else { return }
            if let error {
                if !self.loggedErrorOnce {
                    self.loggedErrorOnce = true
                    self.log("⚠️ 运动数据回调报错：\(error.localizedDescription)")
                }
                return
            }
            guard let motion else { return }
            self.loggedErrorOnce = false
            self.handleMotion(motion)
        }
    }

    /// 低采样率（<20Hz）自愈重启：先 stop，等 CoreMotion 异步拆完（0.35s）再 start，
    /// 且重启期间忽略 stop 引发的假性 DidDisconnect，绝不在 handleConnected 里调用。
    nonisolated private func restartMotionUpdatesAfterLowRate(reason: String) {
        guard !readRestartingMotion() else { return }
        writeRestartingMotion(true)
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            if self.motionManager.isDeviceMotionActive {
                self.motionManager.stopDeviceMotionUpdates()
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                self.motionQueue.addOperation { [weak self] in
                    guard let self else { return }
                    self.writeRestartingMotion(false)
                    self.rateAudit.reset()
                    self.loggedFirstFrame = false
                    if !self.motionManager.isDeviceMotionActive {
                        self.startMotionUpdatesLocked(reason: reason)
                    }
                }
            }
        }
    }

    nonisolated private func handleConnected() {
        let avail = motionManager.isDeviceMotionAvailable
        let active = motionManager.isDeviceMotionActive
        let route = AVAudioSession.sharedInstance().currentRoute
        let outNames = route.outputs.map(\.portName).joined(separator: ",")
        log("耳机运动传感器已连接：isDeviceMotionAvailable=\(avail) active=\(active) 输出=[\(outNames)]")
        Task { @MainActor [weak self] in
            self?.updateHeadphoneConnectedOnMain(true)
        }
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.reset()
            self.rateAudit.reset()
            self.loggedFirstFrame = false
            if !self.motionManager.isDeviceMotionActive {
                self.startMotionUpdatesLocked(reason: "耳机连接")
            }
        }
    }

    nonisolated private func handleDisconnected() {
        let avail = motionManager.isDeviceMotionAvailable
        if readRestartingMotion() {
            log("耳机运动传感器断开（低采样率重启中，保留武装状态）：isDeviceMotionAvailable=\(avail)")
            return
        }
        log("耳机运动传感器已断开：isDeviceMotionAvailable=\(avail)")
        Task { @MainActor [weak self] in
            self?.updateHeadphoneConnectedOnMain(false)
        }
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.reset()
            self.rateAudit.reset()
            self.loggedFirstFrame = false
        }
    }

    nonisolated private func handleMotion(_ m: CMDeviceMotion) {
        let wallNow = Date().timeIntervalSinceReferenceDate
        let ctx = readContext()
        let sample = HeadGestureSample(
            timestamp: m.timestamp,
            pitch: m.attitude.pitch,
            yaw: m.attitude.yaw,
            roll: m.attitude.roll,
            rotX: m.rotationRate.x,
            rotY: m.rotationRate.y,
            rotZ: m.rotationRate.z
        )

        if !loggedFirstFrame {
            loggedFirstFrame = true
            Task { @MainActor [weak self] in
                self?.updateHeadphoneConnectedOnMain(true)
            }
            log(
                "首帧到达：pitch=\(fmt(sample.pitch)) yaw=\(fmt(sample.yaw)) roll=\(fmt(sample.roll)) "
                + "rot=(\(fmt(sample.rotX)),\(fmt(sample.rotY)),\(fmt(sample.rotZ))) "
                + "状态=\(ctx.audioState) 后台=\(ctx.inBackground ? "是" : "否") 锁屏=\(ctx.screenLocked ? "是" : "否")"
            )
        }

        // 每 10 秒按 CMDeviceMotion.timestamp 核对真实采样率与 dt 分布；若掉到 <20Hz 自动重启恢复 50Hz
        if let report = rateAudit.record(timestamp: sample.timestamp) {
            log(
                "采样率核对：窗口=\(fmt(report.windowSec))s 帧数=\(report.frameCount) "
                + "推算=\(String(format: "%.1f", report.hz))Hz "
                + "dt中位=\(String(format: "%.1f", report.medianDtMs))ms "
                + "dt最大=\(String(format: "%.1f", report.maxDtMs))ms"
            )
            if report.hz < 20.0, report.frameCount >= 10, wallNow - lastRateRecoveryWall >= 30.0 {
                lastRateRecoveryWall = wallNow
                log("⚠️ 采样率掉到 \(String(format: "%.1f", report.hz))Hz (<20Hz)，延迟重启耳机运动订阅以恢复 50Hz")
                rateAudit.reset()
                restartMotionUpdatesAfterLowRate(reason: "低采样率自愈")
            }
        }

        if ctx.inBackground || ctx.screenLocked {
            if bgWindow == nil {
                bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
            if heartbeatWindow == nil {
                heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
            bgWindow?.recordSample(wallNow: wallNow)
            heartbeatWindow?.recordSample(wallNow: wallNow)
            if let hb = heartbeatWindow, wallNow - hb.startWall >= config.heartbeatIntervalSec {
                let s = hb.snapshot(wallNow: wallNow)
                log(
                    "后台采样心跳：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                    + "窗口=\(fmt(s.elapsedSec))s 样本=\(s.sampleCount) "
                    + "(\(fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                )
                heartbeatWindow?.reset(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
        }

        let step = classifier.process(sample)
        for event in step.events {
            log(
                "识别到动作：type=\(event.kind.rawValue) "
                + "peak=\(fmt(event.peakRateRadPerSec))rad/s "
                + "amp=\(fmt(event.amplitudeRad))rad "
                + "duration=\(event.durationMs)ms "
                + "ratio=\(fmt(event.dominanceRatio)) "
                + "rev=\(event.reversals) "
                + "(\(event.detail)) "
                + "状态=\(ctx.audioState) 后台=\(ctx.inBackground ? "是" : "否") 锁屏=\(ctx.screenLocked ? "是" : "否")"
            )
            if event.kind == .nod || event.kind == .shake {
                let kind = event.kind
                Task { @MainActor [weak self] in
                    self?.handleDetectedGestureOnMain(kind)
                }
            }
        }
        for rej in step.rejections {
            log(
                "被拒：候选=\(rej.candidate.rawValue) 原因=\(rej.reason.rawValue) "
                + "peak=\(fmt(rej.peakRateRadPerSec))rad/s "
                + "amp=\(fmt(rej.amplitudeRad))rad "
                + "duration=\(rej.durationMs)ms "
                + "ratio=\(fmt(rej.dominanceRatio)) "
                + "rev=\(rej.reversals)"
            )
        }
    }

    // MARK: - 工具

    nonisolated private func readContext() -> RuntimeContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        return context
    }

    @discardableResult
    nonisolated private func writeContext(_ next: RuntimeContext) -> RuntimeContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        let prev = context
        context = next
        return prev
    }

    nonisolated private func readRestartingMotion() -> Bool {
        contextLock.lock()
        defer { contextLock.unlock() }
        return restartingMotion
    }

    nonisolated private func writeRestartingMotion(_ value: Bool) {
        contextLock.lock()
        defer { contextLock.unlock() }
        restartingMotion = value
    }

    nonisolated private func log(_ s: String) {
        CCDiagLog.log(Self.logTag, s)
    }

    nonisolated private func fmt(_ v: Double) -> String {
        String(format: "%.2f", v)
    }

    nonisolated private static func authDescription(_ status: CMAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "notDetermined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorized: "authorized"
        @unknown default: "unknown(\(status.rawValue))"
        }
    }

    nonisolated private final class DelegateProxy: NSObject, CMHeadphoneMotionManagerDelegate, @unchecked Sendable {
        private weak var owner: HeadGestureDetector?

        init(owner: HeadGestureDetector) {
            self.owner = owner
        }

        nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
            owner?.handleConnected()
        }

        nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
            owner?.handleDisconnected()
        }
    }
}

#endif
