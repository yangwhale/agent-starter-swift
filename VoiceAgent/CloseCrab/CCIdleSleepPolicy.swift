import Foundation

/// 后台闲置休眠的全部规则（Chris 2026-12-19 14:36 / 14:39）。**只依赖 Foundation，离线可测**
/// （`Tests/CCIdleSleepPolicyTests.swift`）。动手的那一层是 `CCIdleSleep`（iOS 专用）。
///
/// ## 要什么
///
/// 没有 APNs 推送，App 想在后台收到 bot 的东西只能一直连着、一直不被挂起 —— 代价是固定开销
/// （常驻 playAndRecord 会话、后台挂麦、每秒进度 RPC、Now Playing 刷新）加上每房间的信令心跳和保活。
/// 所以：**用户在后台一段时间（默认 30 分钟）没碰 App，就主动把这些全收掉，让 iOS 把 App 挂起**；
/// 用户把 App 拿回前台一次，重新连好，再给 30 分钟。
///
/// ## 「互动」只算用户对 App 的关注（14:39 改的规则）
///
/// 算（复位计时）：App 在前台 / 回前台、在 App 里的操作、发消息或语音、
/// 锁屏卡片 / 耳机 / 手表上的操作。
///
/// **不算**：bot 发来回复、本机自动播放 bot 回复、bot 正在忙。
/// 一轮可能跑一宿 —— 「bot 忙就不睡」等于这条规则在最需要省电的时候失效。
/// 到点就睡，不管 bot 在不在忙；回前台再连、靠 `cc.history` 补拉挂起期间的回复。
///
/// ## 只在后台计时
///
/// 前台时没有截止时刻（`deadline` 为 nil）。进后台那一刻开始数；回前台清零。
/// 计时用墙上时钟比较（不是数 tick）：iOS 真把 App 提前挂起了、醒来时也能一比就知道到没到点。
nonisolated enum CCIdleSleepPolicy {
    /// 设置页那几档。rawValue ＝ 分钟数，0 ＝ 永不。
    enum Choice: Int, CaseIterable, Identifiable, Sendable {
        case m15 = 15
        case m30 = 30
        case m60 = 60
        case never = 0
        /// 验证用：闲置 1 分钟就睡（Chris 真机验挂起 / 恢复时临时选它）。
        case m1 = 1

        static let `default`: Choice = .m30

        var id: Int { rawValue }

        /// 多少秒；永不 ＝ nil。
        var seconds: TimeInterval? { self == .never ? nil : TimeInterval(rawValue) * 60 }

        var label: String {
            switch self {
            case .m15: "15 分钟"
            case .m30: "30 分钟（默认）"
            case .m60: "1 小时"
            case .never: "永不"
            case .m1: "1 分钟（测试用）"
            }
        }

        /// 存储里读出来的值。没存过 / 认不出 ⇒ 默认 30 分钟。
        static func parse(_ raw: Int?) -> Choice {
            raw.flatMap(Choice.init(rawValue:)) ?? .default
        }
    }

    /// 用户的动作（都复位计时）。
    enum Interaction: String, Sendable, CaseIterable {
        case foreground = "回前台"
        case appAction = "App 里的操作"
        case sentMessage = "发消息"
        case sentVoice = "发语音"
        case remoteCommand = "锁屏卡片 / 耳机按键"
        case lockScreenCard = "锁屏卡片按钮"
        case watch = "手表"
    }

    /// 会碰到计时器的事件。只有 `.user` 复位；后面几种钉在这里，是为了让测试能断言「它们不算」。
    enum Event: Equatable, Sendable {
        case user(Interaction)
        /// bot 发来回复（聊天行、语音段）
        case botReply
        /// 本机自动播放 bot 回复
        case autoPlayback
        /// bot 这一轮在忙 / 忙完
        case botBusy
    }

    static func resets(_ e: Event) -> Bool {
        if case .user = e { return true }
        return false
    }

    /// 到点之后按顺序做的事。顺序是承重的：
    /// 1. 先停后台挂麦和本地播放 —— 它们自己占着音频 I/O，不停的话最后一步释放会话会被拒（I/O 还在跑）。
    /// 2. 停每秒进度 RPC 和 Now Playing —— 不然断开后它们还每秒醒一次。
    /// 3. 断开所有房间（`wantConnected = false`，不触发重连）—— WebRTC 的播放引擎随之停下。
    /// 4. 最后 `setActive(false)` 交还音频会话 —— 没有活跃的音频，iOS 才会按常规挂起 App。
    enum Step: String, CaseIterable, Sendable {
        case stopBackgroundMic = "停后台挂麦"
        case stopLocalPlayback = "停本地播放"
        case stopProgressPolling = "停进度轮询"
        case clearNowPlaying = "撤 Now Playing"
        case disconnectRooms = "断开所有房间"
        case releaseAudioSession = "交还音频会话"
    }

    static let sleepSteps: [Step] = [
        .stopBackgroundMic, .stopLocalPlayback, .stopProgressPolling,
        .clearNowPlaying, .disconnectRooms, .releaseAudioSession,
    ]

    /// 现在该干什么。
    enum Check: Equatable, Sendable {
        /// 不计时（在前台 / 已经睡了 / 设成永不）。
        case idle
        /// 还没到点，到这个时刻再来看一眼。
        case wakeAt(Date)
        /// 到点了：睡。
        case sleep
    }

    /// 浮点舍入的容差：定时器按截止时刻醒来，再算一遍可能差一丁点，差不到 5 毫秒算到点
    /// （同 `CCLiveActivityPolicy.timingSlack`，不留容差会原地再定一个极短的闹钟）。
    static let timingSlack: TimeInterval = 0.005

    /// 计时状态机。值类型，测试直接推。
    struct Clock: Equatable, Sendable {
        private(set) var background = false
        /// 最近一次互动的时刻（进后台那一刻也算一次）。
        private(set) var lastInteraction: Date?
        /// 已经睡了（到点收掉了，等回前台）。
        private(set) var asleep = false
        /// 外接麦模式开着（`CCExternalMicRules.blocksIdleSleep`）：开着期间不睡 —— 每看一眼都把起点挪到现在。
        private(set) var keepAwake = false

        init() {}

        /// 离开前台（scenePhase 不再是 active）。已经在后台的重复调用不重新起算 ——
        /// 锁屏是 active → inactive → background 两步，第二步不该把起点往后挪。
        mutating func enterBackground(now: Date) {
            guard !background else { return }
            background = true
            lastInteraction = now
        }

        /// 回前台。返回「刚才睡着了、要恢复」。回前台本身就是一次互动。
        mutating func enterForeground(now: Date) -> Bool {
            let wake = asleep
            background = false
            asleep = false
            lastInteraction = now
            return wake
        }

        /// 记一笔事件。返回复位了没有。睡着以后不复位 —— 睡着时只有回前台能叫醒
        /// （后台叫醒要重新开音频会话、重连全部房间，后台起音频不保证成功，见 `CCIdleSleep`）。
        @discardableResult
        mutating func note(_ e: Event, now: Date) -> Bool {
            guard CCIdleSleepPolicy.resets(e), !asleep else { return false }
            lastInteraction = now
            return true
        }

        /// 别的设备上的操作（Chris 12-19 14:41「全局联动」）：服务端广播的「用户最后活跃时刻」
        /// （`cc.attention` 参与者属性，见 `CCAttentionRules`）。起点取本机最后互动和它两者较大者。
        ///
        /// - 晚于 `now` 的（服务端钟比本机快）按 `now` 算 —— 不夹的话起点落在未来，计时会被白白拉长。
        /// - 只在后台计时期间有意义；前台时不记（回后台那一刻本来就从那时起算）。
        /// - **睡了就不认**：手机一旦挂起、房间已断开，本来也收不到；就算收到也不叫醒（同 `note`）。
        @discardableResult
        mutating func noteRemote(at t: Date, now: Date) -> Bool {
            guard background, !asleep else { return false }
            let at = min(t, now)
            guard at > (lastInteraction ?? .distantPast) else { return false }
            lastInteraction = at
            return true
        }

        /// 外接麦模式进 / 出（Chris 12-21：插着外接麦锁屏也要能开麦即说，闲置休眠会把引擎停掉）。
        /// 开着期间 `check` 每次都把起点挪到现在，所以永远不到点；**关掉那一刻也算起点** ——
        /// 拔掉之后从拔掉那一刻重新数满一整段，而不是接着几小时前最后一次被人碰过的那个起点（那样一拔就睡）。
        /// 睡了以后不改（同 `note`：睡着只有回前台能叫醒）。
        mutating func setKeepAwake(_ on: Bool, now: Date) {
            guard on != keepAwake else { return }
            keepAwake = on
            if background, !asleep { lastInteraction = now }
        }

        /// 截止时刻。前台、睡了、永不 ⇒ nil。
        func deadline(_ choice: Choice) -> Date? {
            guard background, !asleep, let s = choice.seconds, let t = lastInteraction else { return nil }
            return t.addingTimeInterval(s)
        }

        /// 看一眼到没到点。到点就记成「睡了」并返回 `.sleep`（只返回一次，之后是 `.idle`）。
        /// 时钟往回拨（`now` 早于上次互动）⇒ 从现在重新起算：卡在未来的起点上就永远睡不着。
        mutating func check(now: Date, choice: Choice) -> Check {
            if let t = lastInteraction, now < t, background, !asleep { lastInteraction = now }
            if keepAwake, background, !asleep { lastInteraction = now }
            guard let d = deadline(choice) else { return .idle }
            if now >= d.addingTimeInterval(-CCIdleSleepPolicy.timingSlack) {
                asleep = true
                return .sleep
            }
            return .wakeAt(d)
        }
    }
}
