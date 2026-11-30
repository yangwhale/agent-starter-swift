import Foundation

/// 锁屏 / 灵动岛实时活动卡片上**会变的那一份**（ActivityKit 的 `ContentState`）。
/// **只依赖 Foundation，离线可测。**
///
/// 方案页 `ios-live-activity-plan-20261005`，Chris 2026-10-05 拍板的三条：
/// 卡片**跟着当前房间走**（`CCRooms.activeName`）；状态行**写 bot 在干的具体内容**
/// （`CCBotStatus.Snapshot.headline`，有子任务时带上个数）；**两种音频模式都显示卡片，
/// 暂停 / 重播按钮也一直在**（后来又简化过一次：不再按「系统播放控件」开关藏按钮）。
///
/// ## 两个 target 都编这个文件
///
/// app 往里填、扩展（`CloseCrabActivity`）照着画。共享方式见 pbxproj 里
/// "Exceptions for "VoiceAgent" folder in "CloseCrabActivity" target" 那条：
/// 文件留在 app 目录，原地多加一个 target 成员资格。所以**这里不能碰 LiveKit、
/// `CCRooms`、`CCStore`**（扩展不链 LiveKit；企业描述文件没有 App Groups，扩展也读不到
/// app 的 UserDefaults）—— 扩展能知道的**只有这份结构体里的东西**。
///
/// ## 为什么心情、皮肤、小圆点存原始字符串
///
/// 存枚举也能 Codable，但 rawValue 一旦落进系统保管的卡片里就是**跨版本的协议**：
/// 新版 app 加了一张脸、旧版扩展还在锁屏上解码时，枚举解码会整个失败（卡片变空白），
/// 字符串解码不会 —— 认不出的值在下面那几个访问器里退回一个安全默认。
///
/// ## 体积
///
/// ActivityKit 对整份内容有大小上限（官方说 4 KB）。这里最长的是 `headline`，
/// 由 `CCLiveActivityPolicy.headline` 截到 80 个字符；房间列表封顶 5 个。
nonisolated struct CCLiveActivityState: Codable, Hashable, Sendable {
    /// 其他房间的小圆点（卡片右下那一排）。
    nonisolated struct Peer: Codable, Hashable, Sendable {
        var name: String
        /// `CCPresenceDot.rawValue`
        var dot: String
    }

    /// 当前房间名（＝ bot 名）。按钮的 intent 也带着它 —— 按下去时控制的是卡片上写的
    /// 那个房间，哪怕这一秒你在 app 里已经切走了。
    var room: String
    /// `CCFaceMood.rawValue`
    var mood: String
    /// `CCFaceSkin.rawValue`。房间没选活脸时给 classic（卡片上总得有张脸，见 Policy）。
    var skin: String
    /// 卡片上的头像字符：房间设的 emoji / 活脸对应的 emoji / 名字首字母（`CCLiveActivityPolicy.avatar`）。
    /// **nil ＝ 画脸**，只在旧 app 推的卡上出现。
    ///
    /// Chris 2026-10-06：「灵动岛和锁屏上的头像别用动脸，用我给房间选的那个 emoji。」
    /// emoji 是几个字节的字符串，直接放进 ContentState；房间传的**照片**放不进来
    /// （ContentState 有 4 KB 上限、扩展又读不到 app 的文件 —— 没有 App Groups），
    /// 照片房间退回首字母。可选：旧 app 推的卡没这个键 ⇒ nil ⇒ 照旧画脸。
    var avatar: String?
    /// `CCPresenceDot.rawValue`
    var presence: String
    /// 状态行：bot 此刻在干嘛（等你的那句话 / 在调的工具 / 空闲）。
    var headline: String
    /// 正在跑的子 agent 个数（`Snapshot.subs.run`）。0 ＝ 不显示。
    var subtasks: Int
    /// 计时起点。卡片用系统的计时文本自己往前走，**不靠每秒推更新**。
    var timerStart: Date
    /// 服务端播放器在出声（`isActive && !isPaused`）。决定那颗按钮画暂停还是播放。
    var isPlaying: Bool
    /// 停住了、能继续。
    var isPaused: Bool
    /// 播完了但还能重播（`CCPlaybackRemote.canReplay`）。
    var canReplay: Bool
    var peers: [Peer]

    // MARK: 语音播放进度（2026-10-05 加，样子照 app 里的 `CCPlaybackBar`）
    //
    // ⚠️ **三个都是可选的，这条是承重的**：系统可能还保管着旧版 app 推的卡片内容，
    // 新扩展去解码时这几个键不存在 —— 非可选字段会让整份解码失败（卡片变空白），
    // 可选字段合成的是 `decodeIfPresent`，缺了就是 nil ⇒ 不画进度条。
    // 反方向（旧扩展读新 app 的）本来就没事：合成的 Codable 忽略多出来的键。
    //
    // 由 `CCLiveActivityPolicy.playMark` 算出来、在 `makeState` 里落进来；怎么画见 `playDisplay`。

    /// 在播时：这一段「从头开始播」的时刻（＝ 拿到进度那一刻 − 已播秒数）。
    /// 扩展拿它当系统计时 / 进度条的起点，**自己往前走，不靠每秒推更新**。不在播时为 nil。
    var playStart: Date?
    /// 这一段的总秒数。**nil ＝ 还在生成、长度未知**（服务端如实传 null，不编分母）。
    var playTotal: Double?
    /// 不在播（暂停 / 播完还能重播）时停在第几秒。在播时为 nil。
    var playedAtPause: Double?

    // MARK: 等你回话 → 快捷回复（2026-10-05 加）
    //
    // ⚠️ 同上，**两个都必须是可选的**：旧 app 推的卡没有这两个键，新扩展解码时缺了就是 nil。

    /// bot 在等你回的那句话（去空白、截到 80 字符）。只在「等你回话」时有。
    var waitText: String?
    /// 卡片上把「暂停 / 重播」那一行换成两颗快捷回复按钮。nil ＝ 不换（旧卡也是 nil）。
    var showsQuickReply: Bool?
    /// bot 推荐的答案（2026-10-06 加）。nil / 空 ⇒ 按钮用固定那两句。同样必须可选。
    var replyOptions: [String]?
    /// 跟 `replyOptions` 一一对应的按钮短标签。同样必须可选。
    var replyLabels: [String]?

    // 按钮上的字、什么时候出现、「已回复」多久 —— 全在 `CCQuickReply`（app 主界面和这里共用一份）。

    // MARK: 点卡片开 / 闭麦（2026-11-30 加）

    /// 卡片 / 手表从界面以外开的麦，此刻什么状态：`CCActivityMic.rawValue`。
    /// nil ＝ 没开（旧 app 推的卡也是 nil）。**必须可选**，理由同上。
    var mic: String?

    var micPhase: CCActivityMic { mic.flatMap(CCActivityMic.init(rawValue:)) ?? .off }

    var quickReplyShown: Bool { showsQuickReply == true }

    // MARK: - 扩展那边用的访问器（认不出的值退回安全默认，理由见类型注释）

    var faceMood: CCFaceMood { CCFaceMood(rawValue: mood) ?? .idle }
    var faceSkin: CCFaceSkin { CCFaceSkin.parse(skin) ?? .classic }
    var dot: CCPresenceDot { CCPresenceDot(rawValue: presence) ?? .off }

    /// 卡片过期了（系统按 staleDate 标的）时画的样子：「后台中 · 打开 app 看最新」，
    /// 不画进度条、不出快捷回复，**暂停 / 重播两颗大按钮照常在**。
    ///
    /// ## 过期 ≠ app 不在了（2026-10-06 改）
    ///
    /// 原来这里画的是「已断开」＋睡着的脸 ＋ 灰点、按钮全藏 —— 当时以为过期只会是 app 被杀了。
    /// 真机诊断推翻了这个前提：**最常见的过期是 app 好好活着（后台音频），只是退到后台后
    /// 系统不再收我们的更新**（约 20 秒后；苹果只认 APNs 推送，我们没有推送权限）。
    /// 所以 app 在后台时推的每一份只给 25 秒过期（`CCLiveActivityPolicy.backgroundStaleAfter`），
    /// 由系统自己把卡标旧。这时：
    ///
    /// - **按钮是好使的**：点下去系统在 app 进程里跑 intent（见 CCLiveActivityAttributes.swift 文件头），
    ///   app 活着就接得住；而且那颗键先问服务端再决定停还是继续还是重播（`smartToggle`），
    ///   图标是旧的也不会做反。⇒ 留着。
    /// - **心情、小圆点留最后一份**：没有理由说它断了，画睡脸 / 灰点就是在说一件没发生的事。
    /// - **进度条、快捷回复、子任务数、wait 清掉**：进度条按最后那份接着走是在编；
    ///   快捷回复那个问题可能早就过去了（问题本身走本地通知，`CCAskNotifyPolicy`）。
    ///
    /// 状态行为什么不照旧写最后一份：它可能写着「在查东西」，而 bot 早干完了 ——
    /// 一张停在半路却看着很忙的卡比一张老实说「我不是最新的」的卡更骗人。
    var staleVersion: CCLiveActivityState {
        var s = self
        s.headline = Self.staleHeadline
        s.subtasks = 0
        // 进度条按最后那份接着走就是在编（跟计时不走同一个理由）。isPlaying / isPaused 留着，
        // 只决定那颗键画「暂停」还是「继续」—— 动作本身先问服务端，不会做反。
        s.playStart = nil
        s.playedAtPause = nil
        // 那个问题可能早就过去了；问题本身走本地通知。
        s.showsQuickReply = nil
        s.waitText = nil
        s.replyOptions = nil
        s.replyLabels = nil
        return s
    }

    /// 过期时的状态行。
    static let staleHeadline = "后台中 · 打开 app 看最新"

    // MARK: - 播放进度怎么画

    /// 进度那一行的四种样子。
    nonisolated enum PlayDisplay: Equatable, Sendable {
        /// 不画（没有能播 / 能重播的语音，或旧版 app 推的卡没这几个字段）。
        case hidden
        /// 在播、总长已知：左边从 `range.lowerBound` 往上数、中间进度条、右边总长 ——
        /// 三样全用系统的计时视图，**自己走到 `range.upperBound` 停住**。
        case running(ClosedRange<Date>)
        /// 在播、总长未知（还在生成）：只有已播时长在走，不画进度条，写「生成中」。
        /// **不许拿猜的分母画进度条** —— 会显示成「快播完了」，而它其实还在生成（`CCPlaybackBar` 同一条）。
        case growing(since: Date)
        /// 暂停 / 播完：静态的进度条和固定数字。`total` 为 nil 时同样不画条、写「生成中」。
        case still(played: Double, total: Double?)
    }

    var playDisplay: PlayDisplay {
        let total = playTotal.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if isPlaying, let s = playStart {
            if let t = total { return .running(s...s.addingTimeInterval(t)) }
            return .growing(since: s)
        }
        if isPaused || canReplay, let p = playedAtPause {
            return .still(played: max(0, p.isFinite ? p : 0), total: total)
        }
        return .hidden
    }

    /// 静态进度条的填充比例，夹在 0…1（服务端的 played 可能因为取整略超 total）。
    static func fraction(played: Double, total: Double) -> Double {
        guard total > 0, played.isFinite else { return 0 }
        return min(max(played / total, 0), 1)
    }

    /// 「0:12」「12:48」—— 跟 `CCPlaybackBar.clock` 同一种写法（四舍五入到秒，分钟不补零）。
    /// 超过一小时也照写分钟（「75:00」），跟 app 那边一致；单段语音用不到。
    static func clock(_ t: Double) -> String {
        let n = t.isFinite ? max(0, Int(t.rounded())) : 0
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    /// 状态行完整的那句：有子任务就在后面带上个数。
    ///
    /// ⚠️ `staleVersion` **故意不清 `mic`**：过期 ≠ 麦关了。麦开着时卡片过期了（后台 25 秒后系统
    /// 标的），要是把绿框一起抹掉，人会以为麦已经关了 —— 麦开着却看不出来，比反过来糟。
    var statusLine: String {
        subtasks > 0 ? "\(headline)（\(subtasks) 个子任务）" : headline
    }
}

/// 点卡片开的麦此刻什么状态。扩展照着画边框。
nonisolated enum CCActivityMic: String, Codable, Hashable, Sendable {
    /// 没开。
    case off
    /// 点下去了，还没通 —— 灰框「连接中」。
    case warming
    /// 引擎真的在采集了 —— 整张卡描一圈绿框。
    case live
}
