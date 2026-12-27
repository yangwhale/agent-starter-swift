import Foundation

/// 三档语音模式（Chris 2026-12-27 17:08 定，递进关系：后一档包含前一档全部行为）：
/// 1. `defaultMode`（默认模式）：不常开麦，按住屏幕用手机麦说话；头部手势仅记日志。
/// 2. `voiceAlwaysOn`（语音常开）：麦一直待命（未插外接麦走耳机麦 HFP，插外接麦走外接麦且耳机留 A2DP 出声、静音键即说话键）；头部手势仅记日志。
/// 3. `headControl`（头部控制）：包含语音常开的全部行为，再加上四个独立勾选的头部手势（点头/摇头/摆头/画圈）。
nonisolated enum CCVoiceMode: String, CaseIterable, Identifiable, Sendable, Equatable {
    case defaultMode = "default"
    case voiceAlwaysOn = "voiceAlwaysOn"
    case headControl = "headControl"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .defaultMode: "默认模式"
        case .voiceAlwaysOn: "语音常开"
        case .headControl: "头部控制"
        }
    }

    /// 竖排三档选择器每行的标题（Chris 12-27 17:55：默认 / 语音常开 / 头部控制）。
    var rowTitle: String {
        switch self {
        case .defaultMode: "默认"
        case .voiceAlwaysOn: "语音常开"
        case .headControl: "头部控制"
        }
    }

    /// 分段选择器下方的一行短说明，随当前档位切换（不含任何 HFP 限制说法）。
    var shortNote: String {
        switch self {
        case .defaultMode: "按住屏幕用手机麦说话，头部手势仅记日志"
        case .voiceAlwaysOn: "麦一直待命，插外接麦时静音键即说话，手势仅记日志"
        case .headControl: "语音常开，并启用下方勾选的头部手势"
        }
    }

    /// 是否启用语音常开（独占持麦 + 耳机/外接麦常开待命）。
    var keepsVoiceAlwaysOn: Bool {
        self != .defaultMode
    }

    /// 是否允许响应头部手势（仅「头部控制」档生效；默认模式与语音常开仅记日志）。
    var enablesHeadControl: Bool {
        self == .headControl
    }
}

/// 音频会话自愈退避、后台挂麦重试与「挂断全部」音频释放的纯逻辑规则（零 UIKit / AVFAudio / LiveKit 依赖，可离线单测）。
///
/// 覆盖 2026-12-27 11:28/11:33 报的两个音频 bug：
/// 1. 被打断（来电 / Siri / 别的 App 抢音频）结束后 `AVAudioSession.setActive(true)` 偶发报 560557684
///    `"Session activation failed"`，原先只试一次就放弃，App 静默哑掉直到重启。
///    这里提供指数退避重试表（1s / 2s / 4s / 8s / 15s / 30s 循环）及界面提示条状态机。
/// 2. 「挂断全部」原先只断开 LiveKit 房间，没有退出独占音频 / 无手模式一 / `CCHeadsetMute` / `CCNowPlaying`，
///    也没有调 `setActive(false, options: .notifyOthersOnDeactivation)`，导致挂断后仍占着系统音频会话。
///    这里用 `SessionGate` 把「闲置休眠」与「挂断全部」收进同一道挂起闸门：保留用户开关设置，挂断时彻底撤掉音频占用，
///    重新连接时按原开关自动恢复。
nonisolated enum CCAudioRecoveryRules {
    // MARK: - Bug 1：音频会话激活失败指数退避重试

    enum Backoff {
        /// 重试间隔（秒）：1s → 2s → 4s → 8s → 15s → 30s（上限 30s，一直试到成功或会话被主动交还）。
        static let delays: [TimeInterval] = [1, 2, 4, 8, 15, 30]

        /// 连续失败达到多少次才亮顶部可见提示条：
        /// 1 次失败（刚打断结束那一下）先静默 1 秒后自动重试，避免瞬态闪条；
        /// 第 2 次仍失败（≥1 秒仍未恢复）起亮条提醒并给「立即重试」按钮。
        static let bannerThreshold = 2

        static func delay(attempt: Int) -> TimeInterval {
            guard !delays.isEmpty else { return 5 }
            let idx = min(max(0, attempt), delays.count - 1)
            return delays[idx]
        }

        struct State: Sendable, Equatable {
            private(set) var failures: Int = 0
            private(set) var lastReason: String?
            private(set) var lastError: String?
            private(set) var nextRetryAt: Date?

            var isFailing: Bool { failures > 0 }
            var shouldShowBanner: Bool { failures >= Backoff.bannerThreshold }

            var bannerTitle: String? {
                guard shouldShowBanner else { return nil }
                return "音频通道恢复失败（已重试 \(failures) 次）"
            }

            var bannerDetail: String? {
                guard shouldShowBanner else { return nil }
                if let err = lastError, !err.isEmpty {
                    return "正在自动重试 · \(err)"
                }
                return "正在自动重试，也可点右侧立即重试"
            }

            /// 记录一次激活失败，返回下一次自动重试前的等待秒数。
            @discardableResult
            mutating func recordFailure(reason: String, error: String, now: Date) -> TimeInterval {
                let wait = Backoff.delay(attempt: failures)
                failures += 1
                lastReason = reason
                lastError = Backoff.shortError(error)
                nextRetryAt = now.addingTimeInterval(wait)
                return wait
            }

            /// 激活恢复成功：清空失败计数与提示条。返回恢复前一共失败过几次。
            @discardableResult
            mutating func recordSuccess() -> Int {
                let prev = failures
                failures = 0
                lastReason = nil
                lastError = nil
                nextRetryAt = nil
                return prev
            }

            /// 被动暂停重试（如再次收到打断开始、挂断全部或进入闲置休眠）。
            mutating func cancel() {
                failures = 0
                lastReason = nil
                lastError = nil
                nextRetryAt = nil
            }
        }

        /// 把冗长的 NSError 文本压成适合顶部提示条的一小段（保留错误码与简短描述）。
        static func shortError(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "Session activation failed" }
            if trimmed.count <= 48 { return trimmed }
            return String(trimmed.prefix(48)) + "…"
        }
    }

    // MARK: - AirPods 路由重连后后台挂麦引擎短重试

    enum BackgroundMicRetry {
        /// 蓝牙 HFP 刚连上时 CoreAudio 可能还没稳定（报 avfaudio 2003329396），短退避补起 3 次。
        static let delays: [TimeInterval] = [0.8, 2.0, 4.0]

        static func delay(attempt: Int) -> TimeInterval? {
            guard attempt >= 0, attempt < delays.count else { return nil }
            return delays[attempt]
        }
    }

    // MARK: - 三档语音模式一次性迁移（2026-12-27 17:08：默认模式 / 语音常开 / 头部控制 + 四个独立手势勾选）

    enum VoiceModeMigration {
        /// 新用户默认进「默认模式」；进入「头部控制」时四个手势默认全部勾上。
        static let defaultMode: CCVoiceMode = .defaultMode
        static let defaultGestureEnabled = true

        struct Result: Sendable, Equatable {
            let mode: CCVoiceMode
            let nodEnabled: Bool
            let shakeEnabled: Bool
            let wobbleEnabled: Bool
            let circleEnabled: Bool
            let didMigrate: Bool
        }

        /// 老用户一次性迁移规则（Chris 12-27 17:08）：
        /// - 已有持久化三档 `savedModeRaw` ⇒ 不再迁移，保留当前档位与各手势单独勾选状态；
        /// - 原来开着「无手模式一」（`legacyHandsFree1 == true`）⇒ 升级后进「头部控制」，四个手势全勾；
        /// - 只开了「独占音频 / 语音常开」（`legacyExclusive == true && legacyHandsFree1 != true`）⇒ 进「语音常开」，四个手势默认全勾；
        /// - 两个都没开（或新用户）⇒ 进「默认模式」，四个手势默认全勾。
        static func migrate(
            savedModeRaw: String?,
            legacyExclusive: Bool?,
            legacyHandsFree1: Bool?,
            savedNod: Bool? = nil,
            savedShake: Bool? = nil,
            savedWobble: Bool? = nil,
            savedCircle: Bool? = nil
        ) -> Result {
            if let raw = savedModeRaw, let existing = CCVoiceMode(rawValue: raw) {
                return Result(
                    mode: existing,
                    nodEnabled: savedNod ?? defaultGestureEnabled,
                    shakeEnabled: savedShake ?? defaultGestureEnabled,
                    wobbleEnabled: savedWobble ?? defaultGestureEnabled,
                    circleEnabled: savedCircle ?? defaultGestureEnabled,
                    didMigrate: false
                )
            }
            let oldExcl = legacyExclusive ?? false
            let oldHF1 = legacyHandsFree1 ?? false
            let mode: CCVoiceMode
            if oldHF1 {
                mode = .headControl
            } else if oldExcl {
                mode = .voiceAlwaysOn
            } else {
                mode = .defaultMode
            }
            return Result(
                mode: mode,
                nodEnabled: defaultGestureEnabled,
                shakeEnabled: defaultGestureEnabled,
                wobbleEnabled: defaultGestureEnabled,
                circleEnabled: defaultGestureEnabled,
                didMigrate: true
            )
        }

        /// 外接麦插拔时的三档切档规则（配合 `CCExternalMicRules.Mode`）：
        /// - 插上外接麦：若当前是「默认模式」自动切到「语音常开」；已在「语音常开」或「头部控制」则保持不动；
        /// - 拔掉外接麦（且插着期间用户未手动改档）：若插之前是「默认模式」则恢复「默认模式」，否则保持不动。
        static func applyExternalMicAuto(current: CCVoiceMode, setExclusive: Bool) -> CCVoiceMode {
            if setExclusive {
                return current == .defaultMode ? .voiceAlwaysOn : current
            }
            return .defaultMode
        }
    }

    // MARK: - Bug 2：挂断全部 / 闲置休眠音频释放闸门

    struct SessionGate: Sendable, Equatable {
        /// 当前三档语音模式（默认模式 / 语音常开 / 头部控制）。
        var voiceMode: CCVoiceMode = .defaultMode
        /// 是否至少有一个房间处于已连接状态（默认模式下有房间连着即占住 Now Playing，全部断开则释放）。
        var hasConnectedRooms: Bool = true
        /// 后台闲置休眠挂起。
        var idleSuspended: Bool = false
        /// 用户主动「挂断全部」挂起（保留模式与勾选配置，重连时自动恢复）。
        var disconnected: Bool = false

        /// 会话是否处于主动释放态（闲置休眠或用户挂断全部）。
        var isSessionSuspended: Bool { idleSuspended || disconnected }

        /// 实际是否处于语音常开（独占持麦）态：「语音常开」或「头部控制」且未处于挂断/休眠释放态。
        var effectiveExclusive: Bool {
            !isSessionSuspended && voiceMode.keepsVoiceAlwaysOn
        }

        /// 实际是否启用头部控制：仅「头部控制」档 且 未处于挂断/休眠释放态。
        var effectiveHeadControl: Bool {
            !isSessionSuspended && voiceMode.enablesHeadControl
        }

        /// 中断结束 / 回前台 / 设备拔掉时是否允许自愈重新 `setActive(true)`。
        /// 挂断全部或闲置休眠期间一律不允许抢回音频会话。
        var allowsRecovery: Bool { !isSessionSuspended }

        /// 耳机静音手势模式（`CCHeadsetMute`）是否允许激活。
        var allowsHeadsetMute: Bool { !isSessionSuspended && effectiveExclusive }

        /// Now Playing 锁屏卡片与远程命令是否允许启用：
        /// 只要有房间连着（包括默认模式）且未挂断/未休眠即占住 Now Playing；挂断全部或全部房间断开时释放。
        var allowsSystemControls: Bool { !isSessionSuspended && hasConnectedRooms }

        /// 后台挂麦引擎是否允许启动/重挂。
        var allowsBackgroundMic: Bool { !isSessionSuspended }
    }

    /// 挂断全部的固定执行顺序（先撤独占和外围占用、再断房停引擎、最后交还音频会话）。
    enum DisconnectStep: String, CaseIterable, Sendable, Equatable {
        case stopLocalPlayback = "停本地播放"
        case exitExclusiveAndHeadset = "退出独占与耳机模式"
        case stopBackgroundMic = "停后台挂麦"
        case clearNowPlaying = "撤NowPlaying与远程命令"
        case disconnectRooms = "闭麦并断开全部房间"
        case releaseAudioSession = "交还音频会话(setActive false)"
    }

    static let disconnectSteps: [DisconnectStep] = DisconnectStep.allCases

    /// 挂断全部后交还音频会话的兜底重试时间点（秒），应对断房后 WebRTC 引擎异步停 I/O 的窗口。
    static let disconnectReleaseFallbackDelays: [TimeInterval] = [1.5, 3.0]

    // MARK: - 切档真实就绪状态机（Chris 2026-12-27 17:55：以真实路由/耳机模式/引擎为准，不用假定时器）

    enum VoiceModeTransition {
        /// 超时上限（秒）：8 秒内路由或引擎未就绪才判失败，提示「切换失败，点此重试」（单次中间错误绝不提前弹失败）。
        static let timeoutSec: TimeInterval = 8.0
        /// 就绪后「已接通 ✓ / 已断开 ✓」停留时长（秒），之后切回正常高亮态。
        static let settledBannerSec: TimeInterval = 1.0
        /// 路由抖动防撞窗口（秒）：若最近刚发生过路由变化（如 reason=8/3 连续抖动），等 400ms 无新变化再重配，避免撞 '!pri'。
        static let routeSettleQuietSec: TimeInterval = 0.40
        /// 路由等稳最大等待上限（秒）：防止极端持续抖动把切档无限饿死。
        static let routeSettleMaxWaitSec: TimeInterval = 1.50

        /// 计算切档配置前还需等待多少秒让最近抖动的路由稳定下来。
        /// - 无近期路由变化或距离上次变化已满 `routeSettleQuietSec`（400ms）→ 返回 `0`（立刻切，不拖延）；
        /// - 等待总时长达到 `routeSettleMaxWaitSec`（1.5s）→ 返回 `0`（兜底放行）；
        /// - 否则返回剩余需等时长，期间若又收到新路由变化会自然顺延至新静默窗口（不超过 1.5s 上限）。
        static func routeSettleDelay(now: Date, lastRouteChangeAt: Date?, waitStartedAt: Date) -> TimeInterval {
            guard let lastRouteChangeAt else { return 0 }
            let sinceChange = now.timeIntervalSince(lastRouteChangeAt)
            guard sinceChange >= 0, sinceChange < routeSettleQuietSec else { return 0 }
            let waited = max(0, now.timeIntervalSince(waitStartedAt))
            let remainingCap = routeSettleMaxWaitSec - waited
            guard remainingCap > 0 else { return 0 }
            return min(routeSettleQuietSec - sinceChange, remainingCap)
        }

        /// 真机音频路由、耳机静音模式与后台挂麦引擎的瞬时快照（纯值类型，离线可测）。
        struct ReadinessSnapshot: Sendable, Equatable {
            /// 目标档位对应的会话配置已完成一次 apply（未抛错）。
            let sessionApplied: Bool
            /// 当前会话是否带 `mixWithOthers`（默认=true，语音常开/头部控制=false）。
            let mixWithOthers: Bool
            /// 当前是否连着蓝牙耳机（输出或可用输入含 HFP / A2DP / BluetoothLE）。
            let bluetoothHeadsetPresent: Bool
            /// 当前输出路由是否为 BluetoothHFP。
            let outputIsHFP: Bool
            /// 当前输入路由是否为 BluetoothHFP。
            let inputIsHFP: Bool
            /// 外接麦模式是否已进入（`CCExternalMic.shared.active`）。
            let externalMicActive: Bool
            /// 当前输入路由是否为外接麦（USB / LineIn）。
            let inputIsExternalMic: Bool
            /// 耳机静音手势模式是否已进入（`CCHeadsetMute.shared.active`）。
            let headsetMuteActive: Bool
            /// 后台常开挂麦引擎是否在跑（`CCBackgroundMic.shared.isRunning`）。
            let backgroundMicRunning: Bool
            /// 音频会话是否处于挂断/休眠挂起态（挂断期间仅切配置，不强等 HFP）。
            let sessionSuspended: Bool
            /// 当前会话是否处于纯放音不混音（`.playback` + 无 `.mixWithOthers`，即默认模式占 Now Playing 态）。
            var isPlaybackOnly: Bool = false
            /// 当前默认模式是否因其他 App 正在播放而主动让出音频会话与 Now Playing。
            var yieldedToOtherAudio: Bool = false
        }

        enum Phase: Sendable, Equatable {
            case idle
            case switching(token: UInt64, from: CCVoiceMode, target: CCVoiceMode, label: String, startedAt: Date)
            case succeeded(token: UInt64, target: CCVoiceMode, label: String, durationMs: Int)
            case failed(token: UInt64, target: CCVoiceMode, reason: String, durationMs: Int)

            var activeTarget: CCVoiceMode? {
                switch self {
                case .idle: nil
                case let .switching(_, _, target, _, _): target
                case let .succeeded(_, target, _, _): target
                case let .failed(_, target, _, _): target
                }
            }

            var isSwitching: Bool {
                if case .switching = self { return true }
                return false
            }

            func isFailed(for mode: CCVoiceMode) -> Bool {
                if case let .failed(_, target, _, _) = self { return target == mode }
                return false
            }
        }

        /// 按真实硬件与音频引擎状态判断是否就绪：
        /// - 切往「语音常开 / 头部控制」：
        ///   - 插着外接麦：外接麦模式已进 + 常开引擎在跑 + 输入路由为外接麦 + 会话非混音；
        ///   - 戴着蓝牙耳机（无外接麦）：`CCHeadsetMute` 已进模式 + 常开引擎在跑 + 路由已切到 HFP + 会话非混音；
        ///   - 无蓝牙耳机也无外接麦（机身外放/有线）：会话已切非混音即就绪；
        /// - 切回「默认」：会话已切到纯放音不混音（`isPlaybackOnly`）或混音态 + `CCHeadsetMute` 已出模式 + 路由已离开 HFP。
        static func isReady(target: CCVoiceMode, snapshot s: ReadinessSnapshot) -> Bool {
            if s.sessionSuspended { return true }
            guard s.sessionApplied else { return false }
            if target.keepsVoiceAlwaysOn {
                guard !s.mixWithOthers, !s.isPlaybackOnly else { return false }
                if s.externalMicActive || s.inputIsExternalMic {
                    return s.externalMicActive && s.backgroundMicRunning && s.inputIsExternalMic
                }
                if s.bluetoothHeadsetPresent {
                    return s.headsetMuteActive && s.backgroundMicRunning && (s.outputIsHFP || s.inputIsHFP)
                }
                return true
            } else {
                return (s.isPlaybackOnly || s.mixWithOthers || s.yieldedToOtherAudio) && !s.headsetMuteActive && !s.outputIsHFP && !s.inputIsHFP
            }
        }

        /// 生成超时/未就绪时的诊断原因（写进 `[audio]` 日志）。
        static func pendingReason(target: CCVoiceMode, snapshot s: ReadinessSnapshot) -> String {
            var parts: [String] = []
            if !s.sessionApplied { parts.append("会话未应用") }
            if target.keepsVoiceAlwaysOn {
                if s.mixWithOthers { parts.append("仍为混音会话") }
                if s.isPlaybackOnly { parts.append("仍停在只放音会话") }
                if s.externalMicActive || s.inputIsExternalMic {
                    if !s.externalMicActive { parts.append("外接麦模式未进") }
                    if !s.inputIsExternalMic { parts.append("输入未切到外接麦") }
                    if !s.backgroundMicRunning { parts.append("常开引擎未跑") }
                } else if s.bluetoothHeadsetPresent {
                    if !s.outputIsHFP && !s.inputIsHFP { parts.append("路由未切到HFP") }
                    if !s.headsetMuteActive { parts.append("CCHeadset未进模式") }
                    if !s.backgroundMicRunning { parts.append("常开引擎未跑") }
                }
            } else {
                if !s.isPlaybackOnly && !s.mixWithOthers { parts.append("仍停在录音会话") }
                if s.headsetMuteActive { parts.append("CCHeadset未退出") }
                if s.outputIsHFP || s.inputIsHFP { parts.append("路由仍停在HFP") }
            }
            return parts.isEmpty ? "状态未就绪" : parts.joined(separator: "、")
        }

        static func switchingLabel(
            from: CCVoiceMode,
            to target: CCVoiceMode,
            externalMicPresent: Bool,
            bluetoothHeadsetPresent: Bool
        ) -> String {
            if !target.keepsVoiceAlwaysOn {
                return "正在断开…"
            }
            if from.keepsVoiceAlwaysOn {
                return "切换中…"
            }
            if externalMicPresent {
                return "正在切换外接麦…"
            }
            if bluetoothHeadsetPresent {
                return "正在连接耳机…"
            }
            return "切换中…"
        }

        struct State: Sendable, Equatable {
            private(set) var token: UInt64 = 0
            private(set) var phase: Phase = .idle
            /// 当前这次切档过程中已经历的配置失败次数（用于日志与退避重试间隔计算，不提前弹失败）。
            private(set) var attemptErrors: Int = 0
            /// 最近一次中间失败原因（仅用于最终 8s 超时日志汇总）。
            private(set) var lastAttemptError: String? = nil
            /// 当前切档开始时间（供超时后自愈恢复计算真实总耗时）。
            private(set) var startedAt: Date? = nil

            /// 开始一次切档；自增 token 自动打断上一次未完成的切档，以最后一次点击为准。
            @discardableResult
            mutating func begin(
                from: CCVoiceMode,
                to target: CCVoiceMode,
                externalMicPresent: Bool,
                bluetoothHeadsetPresent: Bool,
                now: Date
            ) -> (token: UInt64, label: String) {
                token &+= 1
                attemptErrors = 0
                lastAttemptError = nil
                startedAt = now
                let label = VoiceModeTransition.switchingLabel(
                    from: from,
                    to: target,
                    externalMicPresent: externalMicPresent,
                    bluetoothHeadsetPresent: bluetoothHeadsetPresent
                )
                phase = .switching(token: token, from: from, target: target, label: label, startedAt: now)
                return (token, label)
            }

            /// 记录切档过程中的一次配置失败（如 '!pri'）：
            /// **绝不把界面改成 `.failed`**，保持 `.switching`（正在断开… / 切换中…）并返回下次退避重试秒数（1s/2s/4s…）。
            mutating func recordAttemptFailure(
                token expectedToken: UInt64,
                error: String
            ) -> (attempt: Int, retryDelay: TimeInterval)? {
                guard case let .switching(t, _, _, _, _) = phase, t == expectedToken else {
                    return nil
                }
                attemptErrors += 1
                lastAttemptError = CCAudioRecoveryRules.Backoff.shortError(error)
                let delay = CCAudioRecoveryRules.Backoff.delay(attempt: attemptErrors - 1)
                return (attemptErrors, delay)
            }

            /// 核对真实就绪快照；仅当 token 匹配且满足就绪条件时推进到 `.succeeded`。
            mutating func evaluate(
                token expectedToken: UInt64,
                snapshot: ReadinessSnapshot,
                now: Date
            ) -> (from: CCVoiceMode, target: CCVoiceMode, durationMs: Int, label: String, retries: Int)? {
                guard case let .switching(t, from, target, _, startedAt) = phase, t == expectedToken else {
                    return nil
                }
                guard VoiceModeTransition.isReady(target: target, snapshot: snapshot) else {
                    return nil
                }
                let ms = max(0, Int((now.timeIntervalSince(startedAt) * 1000).rounded()))
                let doneLabel = target.keepsVoiceAlwaysOn ? "已接通 ✓" : "已断开 ✓"
                let retries = attemptErrors
                phase = .succeeded(token: t, target: target, label: doneLabel, durationMs: ms)
                return (from, target, ms, doneLabel, retries)
            }

            /// 自愈在切档超时（`.failed`）后重新激活并满足目标硬件快照：立刻清掉失败提示并转成 `.succeeded`。
            mutating func recoverAfterFailure(
                target expectedTarget: CCVoiceMode,
                snapshot: ReadinessSnapshot,
                now: Date
            ) -> (token: UInt64, target: CCVoiceMode, durationMs: Int, label: String, retries: Int)? {
                guard case let .failed(t, target, _, failedMs) = phase, target == expectedTarget else {
                    return nil
                }
                guard VoiceModeTransition.isReady(target: target, snapshot: snapshot) else {
                    return nil
                }
                let ms: Int
                if let startedAt {
                    ms = max(0, Int((now.timeIntervalSince(startedAt) * 1000).rounded()))
                } else {
                    ms = failedMs
                }
                let doneLabel = target.keepsVoiceAlwaysOn ? "已接通 ✓" : "已断开 ✓"
                let retries = attemptErrors
                lastAttemptError = nil
                phase = .succeeded(token: t, target: target, label: doneLabel, durationMs: ms)
                return (t, target, ms, doneLabel, retries)
            }

            /// 仅在完整超时窗口（8s）结束仍未就绪时判失败；旧 token 回调直接忽略。
            mutating func fail(
                token expectedToken: UInt64,
                reason: String,
                now: Date
            ) -> (from: CCVoiceMode, target: CCVoiceMode, durationMs: Int, retries: Int, fullReason: String)? {
                guard case let .switching(t, from, target, _, startedAt) = phase, t == expectedToken else {
                    return nil
                }
                let ms = max(0, Int((now.timeIntervalSince(startedAt) * 1000).rounded()))
                let retries = attemptErrors
                let fullReason: String
                if retries > 0, let lastErr = lastAttemptError, !lastErr.isEmpty {
                    fullReason = "\(reason)（重试 \(retries) 次仍未就绪，末次错误：\(lastErr)）"
                } else {
                    fullReason = reason
                }
                phase = .failed(token: t, target: target, reason: fullReason, durationMs: ms)
                return (from, target, ms, retries, fullReason)
            }

            /// 「已接通 ✓ / 已断开 ✓」停留结束回普通高亮；若期间已被新点击打断则忽略。
            @discardableResult
            mutating func finishSuccessBanner(token expectedToken: UInt64) -> Bool {
                guard case let .succeeded(t, _, _, _) = phase, t == expectedToken else { return false }
                phase = .idle
                return true
            }

            mutating func cancel() {
                token &+= 1
                attemptErrors = 0
                lastAttemptError = nil
                startedAt = nil
                phase = .idle
            }
        }
    }

    // MARK: - 默认模式与其他 App 音频共存策略（Chris 2026-12-27 20:16：不抢正在放的音乐 + 空闲保卡 + 说完续播）

    enum DefaultAudioCoexistence {
        /// bot 说完后的静默宽限（秒）：吃掉句间停顿，防止一句话中间反复切会话让 YouTube 闪播。
        static let botAudioIdleGraceSec: TimeInterval = 1.2

        enum Trigger: String, Sendable, Equatable {
            case connect = "连房"
            case foreground = "回前台"
            case interruptionBegan = "音频被打断"
            case interruptionEnded = "中断结束"
            case recovery = "自愈"
            case botSpeechStart = "bot开始出声"
            case botSpeechEnd = "bot停止出声"
            case voiceNoteStart = "按住说话开始"
            case voiceNoteEnd = "按住说话结束"
            case modeChanged = "切换模式"
        }

        enum Action: Sendable, Equatable {
            /// 交还音频会话（`notifyOthers == true` 时带 `.notifyOthersOnDeactivation` 让 YouTube 续播）并停 WebRTC playout。
            case release(notifyOthers: Bool, engineAvailable: Bool, allowNowPlaying: Bool, decision: String)
            /// 让出给正在播放的其他 App：不激活会话、停 WebRTC playout、不占 Now Playing、耳机按键归对方。
            case yieldToOther(engineAvailable: Bool, allowNowPlaying: Bool, decision: String)
            /// 无其他 App 在放时的空闲待命：停 WebRTC playout（零静音输出，卡片显示暂停/可重播而非在播），保住 Now Playing 防捏耳机误拉起 YouTube。
            case standbyNowPlaying(engineAvailable: Bool, allowNowPlaying: Bool, decision: String)
            /// bot 真正出声：激活不混音 `.playback`、启用 WebRTC playout、拿 Now Playing（若别人正在放则暂压之）。
            case activateBotPlayback(engineAvailable: Bool, allowNowPlaying: Bool, decision: String)
            /// 语音常开 / 头部控制：常驻独占会话与引擎。
            case activateExclusive(engineAvailable: Bool, allowNowPlaying: Bool, decision: String)
            /// 默认模式临时按住说话：走手机麦 + A2DP。
            case activateVoiceNote(engineAvailable: Bool, allowNowPlaying: Bool, decision: String)

            var engineAvailable: Bool {
                switch self {
                case let .release(_, e, _, _),
                     let .yieldToOther(e, _, _),
                     let .standbyNowPlaying(e, _, _),
                     let .activateBotPlayback(e, _, _),
                     let .activateExclusive(e, _, _),
                     let .activateVoiceNote(e, _, _):
                    return e
                }
            }

            var allowNowPlaying: Bool {
                switch self {
                case let .release(_, _, n, _),
                     let .yieldToOther(_, n, _),
                     let .standbyNowPlaying(_, n, _),
                     let .activateBotPlayback(_, n, _),
                     let .activateExclusive(_, n, _),
                     let .activateVoiceNote(_, n, _):
                    return n
                }
            }

            var decision: String {
                switch self {
                case let .release(_, _, _, d),
                     let .yieldToOther(_, _, d),
                     let .standbyNowPlaying(_, _, d),
                     let .activateBotPlayback(_, _, d),
                     let .activateExclusive(_, _, d),
                     let .activateVoiceNote(_, _, d):
                    return d
                }
            }
        }

        struct State: Sendable, Equatable {
            /// 本轮 bot 出声或按住说话开始前，是否打断了其他正在放音的 App（如 YouTube Music）。
            private(set) var interruptedOtherAudio: Bool = false
            /// 当前默认模式是否正处于让出状态（YouTube 正在放，或刚刚把音频归还给它续播）。
            private(set) var yieldedToOtherAudio: Bool = false

            mutating func decide(
                trigger: Trigger,
                otherAudioPlaying: Bool,
                botAudioActive: Bool,
                voiceNote: Bool,
                isRecording: Bool,
                isExclusive: Bool,
                hasConnectedRooms: Bool,
                isSuspended: Bool
            ) -> Action {
                if isSuspended {
                    interruptedOtherAudio = false
                    yieldedToOtherAudio = false
                    return .release(notifyOthers: true, engineAvailable: false, allowNowPlaying: false, decision: "挂起释放")
                }

                if isExclusive {
                    yieldedToOtherAudio = false
                    return .activateExclusive(engineAvailable: true, allowNowPlaying: true, decision: "语音常开")
                }

                if isRecording || voiceNote {
                    if otherAudioPlaying { interruptedOtherAudio = true }
                    yieldedToOtherAudio = false
                    return .activateVoiceNote(engineAvailable: isRecording, allowNowPlaying: false, decision: "按住说话")
                }

                if botAudioActive {
                    if otherAudioPlaying { interruptedOtherAudio = true }
                    yieldedToOtherAudio = false
                    return .activateBotPlayback(
                        engineAvailable: true,
                        allowNowPlaying: true,
                        decision: otherAudioPlaying ? "抢占" : "bot出声"
                    )
                }

                if !hasConnectedRooms {
                    interruptedOtherAudio = false
                    yieldedToOtherAudio = false
                    return .release(notifyOthers: true, engineAvailable: false, allowNowPlaying: false, decision: "全断释放")
                }

                if trigger == .interruptionBegan {
                    interruptedOtherAudio = false
                    yieldedToOtherAudio = true
                    return .yieldToOther(engineAvailable: false, allowNowPlaying: false, decision: "让出(被打断)")
                }

                if interruptedOtherAudio && (trigger == .botSpeechEnd || trigger == .voiceNoteEnd) {
                    interruptedOtherAudio = false
                    yieldedToOtherAudio = true
                    return .release(notifyOthers: true, engineAvailable: false, allowNowPlaying: false, decision: "归还续播")
                }

                if otherAudioPlaying {
                    yieldedToOtherAudio = true
                    return .yieldToOther(engineAvailable: false, allowNowPlaying: false, decision: "让出")
                }

                if trigger == .interruptionEnded && yieldedToOtherAudio {
                    return .yieldToOther(engineAvailable: false, allowNowPlaying: false, decision: "让出(中断结束)")
                }

                yieldedToOtherAudio = false
                return .standbyNowPlaying(engineAvailable: false, allowNowPlaying: true, decision: "待命保卡")
            }
        }
    }
}
