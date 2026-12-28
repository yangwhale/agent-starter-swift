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

    // MARK: - 音频「已让出」状态机（Chris 2026-12-27 22:06：不跟微信输入法 / 其他 App 抢焦点）

    enum AudioYield {
        /// CallKit 报告所有通话都结束后，留给系统把音频路由切回耳机/扬声器的最大缓冲（秒，0.3–0.5s）。
        static let callEndRouteBufferSec: TimeInterval = 0.4
        /// 非电话类打断的兜底被动探测周期（秒）。
        static let passiveProbeIntervalSec: TimeInterval = 2.0
        /// 非电话类兜底探测要求 `isOtherAudioPlaying == false && secondaryAudioShouldBeSilencedHint == false` 连续保持至少这么多秒才安静恢复。
        static let passiveClearHoldSec: TimeInterval = 2.0
        /// 界面低调提示（不弹失败）。
        static let yieldedHintText = "已让给其他 App，说话时自动接回"
        /// 进入「已让出」时暂停当前播放带的 RPC reason（服务端不认识时按手动暂停处理，恢复时由 App 显式 resume）。
        static let interruptPauseReason = "interrupt"

        /// 让出时被暂停的房间与进度快照（用于来电结束或收到 `.shouldResume` 后精确续播）。
        struct PausedEntry: Sendable, Equatable {
            let room: String
            let fid: String
            let pos: Double
        }

        /// 退出「已让出」态的恢复触发来源。
        enum RestoreTrigger: Sendable, Equatable {
            /// 系统发来 `interruptionEnded` 且带 `.shouldResume`（如来电挂断、微信输入法松手结束）。
            case interruptionEndedShouldResume
            /// CallKit `CXCallObserver` 报告所有通话已结束（经 0.4s 路由切回缓冲，不叠加静音探测）。
            case callKitAllCallsEnded
            /// 非电话类打断经每 2s 兜底探测连续 ≥2s 静默安静恢复。
            case passiveProbe
            /// 用户主动操作（按住说话 / 点头说话 / 外接麦开麦 / 点击模式选择器 / 显式播放操作）。
            case userAction
        }

        /// 恢复音频会话后，是否应自动续播因打断被暂停的那段回复：
        /// - `interruptionEnded(.shouldResume)` 与 `callKitAllCallsEnded`（来电前在播才续）自动续播；
        /// - 非电话类兜底探测恢复保留「已暂停，可继续」卡片由用户决定；
        /// - 用户主动操作按用户当次交互意图执行。
        static func shouldAutoResumePlayback(trigger: RestoreTrigger) -> Bool {
            trigger == .interruptionEndedShouldResume || trigger == .callKitAllCallsEnded
        }

        /// 用户的播放控制动作（纯值类型，零 UI / 播放器依赖）。
        enum UserPlaybackAction: String, Sendable, Equatable {
            case resume
            case replay
            case seek
            case skip
            case toggle
            case pause
            case stop
        }

        /// 用户显式发起的播放操作是否应直接结束让出并接回音频焦点：
        /// - 播放 / 重播 / 拖进度 / 跳过 / 让出态或未在播时的 toggle：算用户主动操作，直接接回；
        /// - 暂停 / 停止 / 按住说话自动暂停恢复（`fromPTT`）：不借播放控制抢焦。
        static func shouldReclaimForUserPlayback(
            _ action: UserPlaybackAction,
            fromPTT: Bool,
            stateIsPlaying: Bool,
            isYielded: Bool
        ) -> Bool {
            guard !fromPTT else { return false }
            switch action {
            case .resume, .replay, .seek, .skip:
                return true
            case .toggle:
                return isYielded || !stateIsPlaying
            case .pause, .stop:
                return false
            }
        }

        /// 服务端转发下来的播放状态变化是否来自用户显式播放操作（如飞书/另一端点的 resume / replay / seek）：
        /// - 活跃通话进行中绝不抢焦；
        /// - 仅显式操作（`resume` / `replay` / 播放态 `seek` / 同段重播 `start`；或老服务端由 paused→playing / 显式跳变）接回；
        /// - 自动同步对齐（`reanchor` / `dur` / `queue` / 首次拉取 / 新回复自动 `start`）在让出期间继续拦截。
        static func shouldReclaimForServerState(
            op: String,
            newStatusPlaying: Bool,
            prevStatusPaused: Bool,
            sameFid: Bool,
            explicitSeek: Bool,
            hasPrev: Bool,
            hasActiveCall: Bool
        ) -> Bool {
            guard !hasActiveCall, newStatusPlaying, hasPrev else { return false }
            if !op.isEmpty {
                switch op {
                case "resume", "replay", "seek":
                    return true
                case "start":
                    return sameFid
                default:
                    return false
                }
            }
            return sameFid && (prevStatusPaused || explicitSeek)
        }

        /// 让出期间对外呈现的暂停态修正：被拦截不能出声时，绝不把界面状态推成 `playing`。
        static func effectiveDisplayedPaused(active: Bool, paused: Bool, isYielded: Bool) -> Bool {
            guard active else { return paused }
            return isYielded ? true : paused
        }

        /// AVAudioSession.ErrorCode.insufficientPriority ('!pri')
        static let codeInsufficientPriority = 561_017_449
        /// AVAudioSession.ErrorCode.cannotInterruptOthers ('!int')
        static let codeCannotInterruptOthers = 560_557_684

        /// 判断这次激活/配置失败是否说明「别的 App 正占着音频焦点」：
        /// 是 ⇒ 一律视为让出，不要退避重试抢焦点；
        /// 否 ⇒ 确实没有别人占着、只是系统瞬态报错，才走 1s/2s/4s 退避重试。
        static func shouldYieldInsteadOfRetry(
            errorText: String?,
            errorCode: Int? = nil,
            isOtherAudioPlaying: Bool,
            secondarySilenced: Bool = false
        ) -> Bool {
            if isOtherAudioPlaying || secondarySilenced { return true }
            if let code = errorCode, code == codeInsufficientPriority || code == codeCannotInterruptOthers {
                return true
            }
            if let raw = errorText?.lowercased() {
                if raw.contains("\(codeInsufficientPriority)")
                    || raw.contains("!pri")
                    || raw.contains("insufficientpriority")
                    || raw.contains("\(codeCannotInterruptOthers)")
                    || raw.contains("cannotinterruptothers")
                    || raw.contains("cannot interrupt others")
                {
                    return true
                }
            }
            return false
        }

        enum InterruptionEndDecision: Sendable, Equatable {
            /// 中断结束且带 `.shouldResume`：立即恢复音频会话。
            case restoreNow(durationMs: Int)
            /// 中断结束未带 `.shouldResume`：保持「已让出」，启动每 2s 的温和被动探测。
            case stayYieldedStartProbe
            /// 当前并不处于已让出态。
            case notYielded
        }

        enum CallStateDecision: Sendable, Equatable {
            /// 仍有活跃通话（或新来电进入）；`cancelPendingRestore` 表示是否需取消已排的挂断缓冲任务。
            case stayYielded(cancelPendingRestore: Bool)
            /// CallKit 报告所有通话都已结束：等待 `delaySec`（0.4s）音频路由切回缓冲后立刻恢复。
            case scheduleCallEndRestore(delaySec: TimeInterval)
            /// 当前未让出或无状态迁移需要处理。
            case ignore
        }

        enum CallEndRestoreDecision: Sendable, Equatable {
            /// 挂断缓冲结束且无新通话：立刻结束让出、重新激活并按需续播。
            case restoreNow(durationMs: Int)
            /// 已退出让出或期间又有新通话进入。
            case ignore
        }

        enum PassiveProbeDecision: Sendable, Equatable {
            /// 仍有其他 App 占着、有电话通话在管、或静默持续时间不足 2s：继续保持已让出。
            case keepWaiting
            /// 非电话类打断连续 ≥2s 无其他 App 占音：安静恢复。
            case quietRestore(durationMs: Int)
        }

        struct State: Sendable, Equatable {
            private(set) var isYielded: Bool = false
            private(set) var reason: String?
            private(set) var yieldedAt: Date?
            /// 是否允许跑每 2s 非电话类兜底探测。
            private(set) var awaitingPassiveProbe: Bool = false
            /// 被动探测中首次连续看到「双 false」的时刻。
            private(set) var clearSince: Date?
            /// 本次让出时因正在出声而被自动暂停的房间列表（收到 `.shouldResume` 或 CallKit 全部挂断时按此续播）。
            private(set) var pausedEntries: [PausedEntry] = []
            /// 当前是否存在活跃 CallKit 通话（`!call.hasEnded`）。
            private(set) var callActive: Bool = false
            /// 本轮让出期间是否观察到过电话通话（若为 true，恢复由 CallKit 通话结束驱动，非电话兜底探测不得抢跑）。
            private(set) var sawCallDuringYield: Bool = false
            /// CallKit 报告所有通话结束后，是否正处于 0.4s 路由切回缓冲等待中。
            private(set) var callEndRestorePending: Bool = false

            /// 记录本次让出时被暂停的播放（若同一轮让出里再次收到打断开始，不覆盖已有记录）。
            mutating func recordPausedRooms(_ entries: [PausedEntry]) {
                guard !entries.isEmpty else { return }
                if pausedEntries.isEmpty {
                    pausedEntries = entries
                }
            }

            /// 进入「已让出」态。返回是否为新进入（之前未让出）。
            @discardableResult
            mutating func beginYield(
                reason: String,
                startPassiveProbe: Bool,
                hasActiveCall: Bool = false,
                now: Date
            ) -> Bool {
                let newlyYielded = !isYielded
                isYielded = true
                if newlyYielded || yieldedAt == nil {
                    yieldedAt = now
                }
                self.reason = reason
                awaitingPassiveProbe = startPassiveProbe
                clearSince = nil
                if hasActiveCall {
                    callActive = true
                    sawCallDuringYield = true
                    callEndRestorePending = false
                }
                return newlyYielded
            }

            /// CallKit `CXCallObserver` 通话状态变化：
            /// - 存在活跃通话：标记电话主导，取消待执行的挂断缓冲；
            /// - 所有通话都结束（`hasActiveCall == false` 且此前 `callActive == true`）：立刻排 0.4s 路由切回缓冲后恢复，
            ///   不再叠加 `secondaryAudioShouldBeSilencedHint` / `isOtherAudioPlaying` / 安静 1–2s 条件。
            mutating func updateCallState(hasActiveCall: Bool, now: Date) -> CallStateDecision {
                guard isYielded else {
                    callActive = hasActiveCall
                    return .ignore
                }
                if hasActiveCall {
                    let hadPending = callEndRestorePending
                    callActive = true
                    sawCallDuringYield = true
                    callEndRestorePending = false
                    clearSince = nil
                    return .stayYielded(cancelPendingRestore: hadPending)
                }
                if callActive {
                    callActive = false
                    callEndRestorePending = true
                    return .scheduleCallEndRestore(delaySec: AudioYield.callEndRouteBufferSec)
                }
                return .ignore
            }

            /// CallKit 全部通话结束后的 0.4s 缓冲到期：只要仍在让出态且未接进新通话，立刻恢复。
            mutating func completeCallEndRestore(now: Date) -> CallEndRestoreDecision {
                guard isYielded, callEndRestorePending, !callActive else { return .ignore }
                let ms = elapsedMs(until: now)
                reset()
                return .restoreNow(durationMs: ms)
            }

            /// 收到系统 `interruptionEnded`。
            mutating func interruptionEnded(shouldResume: Bool, now: Date) -> InterruptionEndDecision {
                guard isYielded else { return .notYielded }
                if shouldResume {
                    let ms = elapsedMs(until: now)
                    reset()
                    return .restoreNow(durationMs: ms)
                }
                awaitingPassiveProbe = true
                clearSince = nil
                return .stayYieldedStartProbe
            }

            /// 非电话类打断兜底：每 2 秒温和被动探测一次，两者都为 false 且持续 ≥2 秒才安静恢复。
            /// 电话类打断（`callActive || sawCallDuringYield`）由 CallKit 主导，这里绝不抢跑。
            mutating func pollPassive(
                isOtherAudioPlaying: Bool,
                secondarySilenced: Bool,
                now: Date
            ) -> PassiveProbeDecision {
                guard isYielded, awaitingPassiveProbe, !callActive, !sawCallDuringYield else {
                    clearSince = nil
                    return .keepWaiting
                }
                if isOtherAudioPlaying || secondarySilenced {
                    clearSince = nil
                    return .keepWaiting
                }
                guard let since = clearSince else {
                    clearSince = now
                    return .keepWaiting
                }
                if now.timeIntervalSince(since) >= AudioYield.passiveClearHoldSec {
                    let ms = elapsedMs(until: now)
                    reset()
                    return .quietRestore(durationMs: ms)
                }
                return .keepWaiting
            }

            /// 用户主动操作（按住说话 / 点头说话 / 外接麦开麦 / 点模式选择器 / 显式播放操作）主动接回。
            /// 返回让出持续的毫秒数；若本来未让出返回 nil。
            @discardableResult
            mutating func reclaimByUser(now: Date) -> Int? {
                guard isYielded else { return nil }
                let ms = elapsedMs(until: now)
                reset()
                return ms
            }

            mutating func reset() {
                isYielded = false
                reason = nil
                yieldedAt = nil
                awaitingPassiveProbe = false
                clearSince = nil
                pausedEntries = []
                callActive = false
                sawCallDuringYield = false
                callEndRestorePending = false
            }

            private func elapsedMs(until now: Date) -> Int {
                guard let start = yieldedAt else { return 0 }
                return max(0, Int((now.timeIntervalSince(start) * 1000).rounded()))
            }
        }
    }

    // MARK: - Bug 2：挂断全部 / 闲置休眠 / 已让出音频释放闸门

    struct SessionGate: Sendable, Equatable {
        /// 当前三档语音模式（默认模式 / 语音常开 / 头部控制）。
        var voiceMode: CCVoiceMode = .defaultMode
        /// 后台闲置休眠挂起。
        var idleSuspended: Bool = false
        /// 用户主动「挂断全部」挂起（保留模式与勾选配置，重连时自动恢复）。
        var disconnected: Bool = false
        /// 已让给其他 App（如微信输入法 / 来电 / 其他音频 App），等待 shouldResume、被动静默≥2s 或用户主动说话接回。
        var yielded: Bool = false

        /// 会话是否处于主动释放态（闲置休眠或用户挂断全部）。
        var isSessionSuspended: Bool { idleSuspended || disconnected }

        /// 实际是否处于语音常开（独占持麦）态：「语音常开」或「头部控制」且未处于挂断/休眠释放态。
        var effectiveExclusive: Bool {
            !isSessionSuspended && voiceMode.keepsVoiceAlwaysOn
        }

        /// 实际是否启用头部控制：仅「头部控制」档 且 未处于挂断/休眠释放态（让出期间仍允许点头说话主动接回）。
        var effectiveHeadControl: Bool {
            !isSessionSuspended && voiceMode.enablesHeadControl
        }

        /// 中断结束 / 回前台 / 设备拔掉 / 退避重试时是否允许自愈重新 `setActive(true)`。
        /// 挂断全部、闲置休眠或已让出期间一律不允许自动抢回音频会话。
        var allowsRecovery: Bool { !isSessionSuspended && !yielded }

        /// 耳机静音手势模式（`CCHeadsetMute`）是否允许激活（已让出期间绝不进模式或静音系统麦克风）。
        var allowsHeadsetMute: Bool { !isSessionSuspended && !yielded && effectiveExclusive }

        /// Now Playing 锁屏卡片与远程命令是否允许启用。
        var allowsSystemControls: Bool { !isSessionSuspended && !yielded && effectiveExclusive }

        /// 后台挂麦引擎是否允许启动/重挂（已让出期间必须保持停机）。
        var allowsBackgroundMic: Bool { !isSessionSuspended && !yielded }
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
        /// - 切回「默认」：会话已恢复混音 + `CCHeadsetMute` 已出模式 + 路由已离开 HFP。
        static func isReady(target: CCVoiceMode, snapshot s: ReadinessSnapshot) -> Bool {
            if s.sessionSuspended { return true }
            guard s.sessionApplied else { return false }
            if target.keepsVoiceAlwaysOn {
                guard !s.mixWithOthers else { return false }
                if s.externalMicActive || s.inputIsExternalMic {
                    return s.externalMicActive && s.backgroundMicRunning && s.inputIsExternalMic
                }
                if s.bluetoothHeadsetPresent {
                    return s.headsetMuteActive && s.backgroundMicRunning && (s.outputIsHFP || s.inputIsHFP)
                }
                return true
            } else {
                return s.mixWithOthers && !s.headsetMuteActive && !s.outputIsHFP && !s.inputIsHFP
            }
        }

        /// 生成超时/未就绪时的诊断原因（写进 `[audio]` 日志）。
        static func pendingReason(target: CCVoiceMode, snapshot s: ReadinessSnapshot) -> String {
            var parts: [String] = []
            if !s.sessionApplied { parts.append("会话未应用") }
            if target.keepsVoiceAlwaysOn {
                if s.mixWithOthers { parts.append("仍为混音会话") }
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
                if !s.mixWithOthers { parts.append("仍为非混音会话") }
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
}
