import Foundation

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

    // MARK: - 开关合并迁移（2026-12-27：「独占音频」+「无手模式一」→「语音常开」+「点头说话」子开关）

    enum VoiceAlwaysOnMigration {
        /// 新用户的「点头说话」默认关：避免未显式开启时说话/日常点头误触发开始录音，且插外接麦自动开「语音常开」时不干扰外接麦静音键。
        static let defaultNodToTalk = false
        /// 新用户的「语音常开」默认关（沿用省电默认）。
        static let defaultVoiceAlwaysOn = false

        struct Result: Sendable, Equatable {
            let voiceAlwaysOn: Bool
            let nodToTalk: Bool
            let didMigrate: Bool
        }

        /// 老用户一次性迁移规则（Chris 12-27 16:35）：
        /// - 只要原来开着「独占音频」或「无手模式一」任意一个，升级后「语音常开」= 开；
        /// - 原来开着「无手模式一」的，「点头说话」= 开；
        /// - 已迁移过（`alreadyMigrated == true`）不再重复合并，尊重用户迁移后的手动开关操作。
        static func migrate(
            alreadyMigrated: Bool,
            legacyExclusive: Bool?,
            legacyHandsFree1: Bool?
        ) -> Result {
            let oldExcl = legacyExclusive ?? defaultVoiceAlwaysOn
            let oldHF1 = legacyHandsFree1 ?? defaultNodToTalk
            guard !alreadyMigrated else {
                return Result(voiceAlwaysOn: oldExcl, nodToTalk: oldHF1, didMigrate: false)
            }
            return Result(
                voiceAlwaysOn: oldExcl || oldHF1,
                nodToTalk: oldHF1,
                didMigrate: true
            )
        }
    }

    // MARK: - Bug 2：挂断全部 / 闲置休眠音频释放闸门

    struct SessionGate: Sendable, Equatable {
        /// 用户「语音常开」开关（内部持久化键沿用 `CCStore.headsetControl`）。
        var headsetControl: Bool = false
        /// 用户「点头说话」小开关（内部持久化键沿用 `CCStore.handsFreeMode1`，仅在「语音常开」开时生效）。
        var handsFreeMode1: Bool = false
        /// 后台闲置休眠挂起。
        var idleSuspended: Bool = false
        /// 用户主动「挂断全部」挂起（保留开关配置，重连时自动恢复）。
        var disconnected: Bool = false

        /// 会话是否处于主动释放态（闲置休眠或用户挂断全部）。
        var isSessionSuspended: Bool { idleSuspended || disconnected }

        /// 实际是否处于语音常开（独占持麦）态：「语音常开」开着 且 未处于挂断/休眠释放态。
        var effectiveExclusive: Bool {
            !isSessionSuspended && headsetControl
        }

        /// 实际是否启用「点头说话」：「语音常开」开 且「点头说话」开 且 未处于挂断/休眠释放态。
        var effectiveNodToTalk: Bool {
            !isSessionSuspended && headsetControl && handsFreeMode1
        }

        /// 中断结束 / 回前台 / 设备拔掉时是否允许自愈重新 `setActive(true)`。
        /// 挂断全部或闲置休眠期间一律不允许抢回音频会话。
        var allowsRecovery: Bool { !isSessionSuspended }

        /// 耳机静音手势模式（`CCHeadsetMute`）是否允许激活。
        var allowsHeadsetMute: Bool { !isSessionSuspended && effectiveExclusive }

        /// Now Playing 锁屏卡片与远程命令是否允许启用。
        var allowsSystemControls: Bool { !isSessionSuspended && effectiveExclusive }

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
}
