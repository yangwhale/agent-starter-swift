import Foundation

/// 「音量加键当按住说话」纯规则状态机（只依赖 Foundation，离线测过：`Tests/CCVolumePTTRulesTests.swift`）。
///
/// ## 路线（Chris 12-28 12:18 定）
/// - 大疆连接键与机身音量加键统一处理：按一下开始说话，再按一下结束并发送；默认开关关闭。
/// - KVO 监听 `AVAudioSession.outputVolume`：升高 = 候选按键，触发后通过隐藏 `MPVolumeView` 拨回原值；
///   开关打开时若系统音量 ≥ `clampThreshold`（0.95），先压到 `clampTarget`（0.90），避免顶格 1.0 时再按加键无变化。
/// - AirPods 滑动过滤：AirPods 一次滑动常在 0–50ms 内密集打出多条变化（含大量重复值 `Δ=0`）。
///   收到音量升高先暂挂 `airpodsBurstWindow`（65ms）：若窗内紧接着又来任何非自恢复 KVO 事件（无论升、降还是重复值），
///   整串判为 AirPods 密集滑动并取消触发，直到安静够 `burstQuietGap`（150ms）。
/// - 保留前台 `AVCaptureEventInteraction` 路线：相机会话开着时 `secondary`（Vol+ / DJI）began 立即触发，
///   并与 KVO 路线共享 `dedupWindow`（300ms）去重，绝不一下触发两次。
nonisolated enum CCVolumePTTRules {
    /// 落盘标签。`grep '\[CCVolPTT\]'` 捞。
    static let tag = "CCVolPTT"

    /// 音量达到或超过该值时，再按 Vol+ 可能顶格无 KVO 变化，需压低。
    static let clampThreshold: Float = 0.95
    /// 压低目标音量（压到 0.95 以下，留出至少 1–2 格余量）。
    static let clampTarget: Float = 0.90
    /// 判定「音量确实变了」的最小步长（过滤 AirPods 重复值 `Δ=0`）。
    static let minStep: Float = 0.005
    /// 单次按键允许的最大单步增幅（iPhone 为 0.05 / 0.0625，偶尔连按 0.10；蓝牙路由切换常见 +0.30/+0.55）。
    static let maxButtonStep: Float = 0.15
    /// AirPods 密集滑动确认窗（秒）：KVO 升高后等 65ms，若窗内再无其它 KVO 才确认是单次按键。
    static let airpodsBurstWindow: TimeInterval = 0.065
    /// 识别到 AirPods 密集滑动后的静默恢复期（秒）。
    static let burstQuietGap: TimeInterval = 0.15
    /// 音频路由切换后的保护窗（秒）：防止路由变化自带的音量跳变误触发。
    static let routeGuardWindow: TimeInterval = 0.60
    /// 自恢复音量回声窗（秒）：我们通过 MPVolumeView 拨回音量本身会触发 KVO，不能再当成用户操作或 AirPods 滑动。
    static let selfRestoreWindow: TimeInterval = 0.45
    /// 同路去抖与双路去重窗（秒）：连按两下或快门+KVO 同一下至少隔 300ms。
    static let debounceWindow: TimeInterval = 0.30
    /// 校验 MPVolumeView 是否真把音量拨回去的允许误差。
    static let restoreTolerance: Float = 0.025

    enum Source: String, Equatable, Sendable {
        case volumeKVO = "KVO"
        case captureSecondary = "快门secondary"
    }

    enum CaptureButton: String, Equatable, Sendable {
        case primary
        case secondary
    }

    enum Decision: Equatable, Sendable {
        /// 有效 KVO 音量加候选：挂起 65ms 确认窗，若无密集后续事件则调 `confirmPending`。
        case holdPending(token: UInt64, restoreTo: Float, step: Float, gapMs: Int?)
        /// 立即触发 PTT（快门事件或 65ms 确认完成）。`restoreTo` 非 nil 表示需要把音量拨回该值。
        case trigger(source: Source, restoreTo: Float?, step: Float?, gapMs: Int?)
        /// 过滤掉，不触发 PTT（仍记录完整日志方便调参）。
        case filtered(reason: String, step: Float?, gapMs: Int?)
    }

    struct Engine: Equatable, Sendable {
        private struct Pending: Equatable, Sendable {
            var token: UInt64
            var at: TimeInterval
            var restoreTo: Float
            var step: Float
            var gapMs: Int?
        }

        private struct SelfSet: Equatable, Sendable {
            var target: Float
            var at: TimeInterval
        }

        private(set) var enabled = false
        private(set) var baseline: Float = 0.5
        private var pending: Pending?
        private var nextToken: UInt64 = 0
        private var lastNonSelfKVOAt: TimeInterval?
        private var burstUntil: TimeInterval = -.infinity
        private var lastRouteChangeAt: TimeInterval = -.infinity
        private var lastSelfSet: SelfSet?
        private var lastTriggerAt: TimeInterval = -.infinity
        private var lastTriggerSource: Source?

        init() {}

        /// 开 / 关原型开关。开启时若当前音量 ≥ 0.95，返回需压低的目标值（0.90）；否则返回 nil。
        @discardableResult
        mutating func setEnabled(_ on: Bool, currentVolume: Float, now: TimeInterval) -> Float? {
            enabled = on
            pending = nil
            burstUntil = -.infinity
            lastNonSelfKVOAt = nil
            if on {
                if currentVolume >= CCVolumePTTRules.clampThreshold {
                    baseline = CCVolumePTTRules.clampTarget
                    lastSelfSet = SelfSet(target: CCVolumePTTRules.clampTarget, at: now)
                    return CCVolumePTTRules.clampTarget
                }
                baseline = currentVolume
            }
            return nil
        }

        /// 记录一次路由变化：取消待定候选并开启保护窗。
        mutating func noteRouteChanged(currentVolume: Float, now: TimeInterval) {
            lastRouteChangeAt = now
            pending = nil
            baseline = currentVolume
        }

        /// 记录一次我们主动通过 `MPVolumeView` 拨回/压低音量，避免回声 KVO 误判。
        mutating func noteSelfSetVolume(target: Float, now: TimeInterval) {
            lastSelfSet = SelfSet(target: target, at: now)
            baseline = target
        }

        /// 收到一次 `AVAudioSession.outputVolume` KVO 变化。
        mutating func onVolumeChange(old: Float, new: Float, now: TimeInterval) -> Decision {
            let step = new - old
            let gapMs = lastNonSelfKVOAt.map { max(0, Int(((now - $0) * 1000).rounded())) }

            guard enabled else {
                baseline = new
                return .filtered(reason: "开关关闭", step: step, gapMs: gapMs)
            }

            // 1. 识别我们自己拨回/压低音量产生的 KVO 回声（绝不计入 AirPods 密集滑动）。
            if let s = lastSelfSet, now - s.at <= CCVolumePTTRules.selfRestoreWindow {
                let nearTarget = abs(new - s.target) <= CCVolumePTTRules.restoreTolerance
                let movingToTarget = (s.target < old && step < 0 && new >= s.target - CCVolumePTTRules.restoreTolerance)
                    || (s.target > old && step > 0 && new <= s.target + CCVolumePTTRules.restoreTolerance)
                let duplicateAtTarget = abs(step) < CCVolumePTTRules.minStep && nearTarget
                if nearTarget || movingToTarget || duplicateAtTarget {
                    if nearTarget { baseline = new }
                    return .filtered(reason: "自恢复回声", step: step, gapMs: gapMs)
                }
            }

            let prevNonSelf = lastNonSelfKVOAt
            lastNonSelfKVOAt = now

            // 2. AirPods 密集滑动检测：待定 65ms 窗内又来了任何事件（升/降/重复值）⇒ 整串取消。
            if let p = pending, now - p.at <= CCVolumePTTRules.airpodsBurstWindow {
                pending = nil
                burstUntil = now + CCVolumePTTRules.burstQuietGap
                baseline = new
                return .filtered(reason: "AirPods密集滑动(取消待定)", step: step, gapMs: gapMs)
            }

            // 仍在密集滑动延续期内，或者与上一条非自恢复 KVO 间隔 ≤ 65ms。
            if now <= burstUntil {
                burstUntil = now + CCVolumePTTRules.burstQuietGap
                baseline = new
                return .filtered(reason: "AirPods密集滑动(延续)", step: step, gapMs: gapMs)
            }
            if let prev = prevNonSelf, now - prev <= CCVolumePTTRules.airpodsBurstWindow {
                burstUntil = now + CCVolumePTTRules.burstQuietGap
                baseline = new
                return .filtered(reason: "AirPods密集滑动(间隔≤65ms)", step: step, gapMs: gapMs)
            }

            // 3. 路由切换保护窗。
            if now - lastRouteChangeAt <= CCVolumePTTRules.routeGuardWindow {
                baseline = new
                return .filtered(reason: "路由切换保护窗", step: step, gapMs: gapMs)
            }

            // 4. 重复值（Δ=0）。
            if abs(step) < CCVolumePTTRules.minStep {
                return .filtered(reason: "音量无变化(重复值)", step: step, gapMs: gapMs)
            }

            // 5. 音量减小：保持正常调音量，更新基线。
            if step < 0 {
                baseline = new
                return .filtered(reason: "音量减(正常调低)", step: step, gapMs: gapMs)
            }

            // 6. 单步跳变过大（非单次按键，多见于路由/系统重置）。
            if step > CCVolumePTTRules.maxButtonStep {
                baseline = new
                return .filtered(reason: "单步跳变过大", step: step, gapMs: gapMs)
            }

            // 7. 与快门事件去重 / 300ms 去抖。
            if now - lastTriggerAt < CCVolumePTTRules.debounceWindow {
                let why = lastTriggerSource == .captureSecondary ? "去重忽略(快门已触发)" : "300ms去抖忽略"
                return .filtered(reason: why, step: step, gapMs: gapMs)
            }

            // 8. 合格候选：挂起 65ms 确认窗；若触发则拨回按前值（若原值 ≥ 0.95 则压回 0.90）。
            nextToken &+= 1
            let restoreTo = old >= CCVolumePTTRules.clampThreshold ? CCVolumePTTRules.clampTarget : old
            pending = Pending(token: nextToken, at: now, restoreTo: restoreTo, step: step, gapMs: gapMs)
            return .holdPending(token: nextToken, restoreTo: restoreTo, step: step, gapMs: gapMs)
        }

        /// 65ms 确认窗到期：若待定未被密集事件取消，则正式触发 PTT。
        mutating func confirmPending(token: UInt64, now: TimeInterval) -> Decision {
            guard let p = pending, p.token == token else {
                return .filtered(reason: "待定已取消", step: nil, gapMs: nil)
            }
            pending = nil
            if now - lastTriggerAt < CCVolumePTTRules.debounceWindow {
                let why = lastTriggerSource == .captureSecondary ? "去重忽略(等待期快门已触发)" : "300ms去抖忽略"
                return .filtered(reason: why, step: p.step, gapMs: p.gapMs)
            }
            lastTriggerAt = now
            lastTriggerSource = .volumeKVO
            return .trigger(source: .volumeKVO, restoreTo: p.restoreTo, step: p.step, gapMs: p.gapMs)
        }

        /// 收到前台 `AVCaptureEventInteraction` 事件（12-28 实测大疆与机身音量+ 均落在 `secondary`）。
        mutating func onCaptureEvent(button: CaptureButton, phaseBegan: Bool, now: TimeInterval) -> Decision {
            guard enabled else {
                return .filtered(reason: "开关关闭", step: nil, gapMs: nil)
            }
            guard button == .secondary else {
                return .filtered(reason: "非secondary按键(\(button.rawValue))", step: nil, gapMs: nil)
            }
            guard phaseBegan else {
                return .filtered(reason: "非began相位", step: nil, gapMs: nil)
            }
            let gapMs = lastTriggerAt.isFinite ? max(0, Int(((now - lastTriggerAt) * 1000).rounded())) : nil
            // 硬件快门事件优先：若此时已有同一下的 KVO 待定，先清掉防止双触发。
            pending = nil
            if now - lastTriggerAt < CCVolumePTTRules.debounceWindow {
                let why = lastTriggerSource == .volumeKVO ? "去重忽略(KVO已触发)" : "300ms去抖忽略"
                return .filtered(reason: why, step: nil, gapMs: gapMs)
            }
            lastTriggerAt = now
            lastTriggerSource = .captureSecondary
            return .trigger(source: .captureSecondary, restoreTo: nil, step: nil, gapMs: gapMs)
        }
    }

    /// 校验 MPVolumeView 拨回后实际音量是否真回到目标值附近（禁止假装成功）。
    static func verifyRestore(target: Float, actual: Float) -> Bool {
        abs(actual - target) <= restoreTolerance
    }

    /// 格式化一条结构化触发/过滤日志，方便后续按间隔、步长、路由调规则。
    static func logLine(
        source: String,
        appState: CCInputLogRules.AppState,
        step: Float?,
        gapMs: Int?,
        route: String,
        outcome: String
    ) -> String {
        let stepStr = step.map { String(format: "%+.5f", $0) } ?? "无"
        let gapStr = gapMs.map { "\($0)ms" } ?? "首次"
        return "来源=\(source) 状态=\(appState.rawValue) 步长=\(stepStr) 间隔=\(gapStr) 路由=[\(route)] 结果=\(outcome)"
    }
}
