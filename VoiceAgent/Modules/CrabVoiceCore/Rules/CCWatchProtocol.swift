import Foundation

/// 手机 ↔ 手表「按住说话」的消息格式。**两边共用这一份**（手表 target 通过
/// 文件夹例外清单编进去），改字段只改这里，免得两头各写一份对不上。
///
/// 只用 String / Int 这种 plist 安全的值：WatchConnectivity 的消息字典只收这些。
nonisolated enum CCWatchProtocol {
    /// 每条消息都带这个键，值是下面某个命令 / 回报。
    static let kind = "k"

    // MARK: 手表 → 手机

    /// 手指按下。
    static let begin = "begin"
    /// 手指抬起。
    static let end = "end"
    /// 按住期间的心跳。手机收不到就自己松手 —— 防「end 丢了麦一直开着」。
    static let ping = "ping"
    /// 手表 app 打开 / 回前台时问一句现在什么状态。
    static let hello = "hello"

    // MARK: 手机 → 手表

    /// 状态回报，字段见下面三个键。
    static let state = "state"
    static let phase = "p"
    static let room = "r"
    static let seq = "s"

    /// 手表上按钮该长什么样，全由手机判，手表只照着画。
    enum Phase: String, Sendable {
        /// 没有连着的房间 —— 按钮不能假装能用。
        case noRoom
        /// 连着，没按。
        case idle
        /// 按下去了，麦还没真的开始采集 —— 「先别说话」。
        case warming
        /// 引擎真的在采集了 —— 变绿、震一下，可以开口。
        case live
    }

    // MARK: 按住录音、松手发送（2026-12-07 起手表大按钮走这条）
    //
    // 手表自己录一段 m4a（16 kHz 单声道，跟手机说话条同一套 `CCVoiceNoteRules`），
    // 松手后 `transferFile` 交给手机，手机用 `CCVoiceNote.upload` 经 LiveKit 字节流
    // `cc.voice` 发给当前房间的 `<房间名>-speaker`，再把结果回给手表。
    // 上面 begin / end / ping 那套开麦协议手机端还认（旧版手表），新手表不再发。

    /// 手表 → 手机：`transferFile` 的 metadata 里 `kind` 的值。
    static let voice = "voice"
    /// 手表录的一段**直接装在实时消息里**发给手机（`sendMessage`，秒到）。
    /// 12-08 16:43：`transferFile` 是后台慢传，常常 30 秒都没送到，手表就超时了。
    static let voiceData = "voiceData"
    static let dataKey = "d"
    /// 实时消息装得下的上限（WatchConnectivity 单条消息约 64 KB）。超过才退回 `transferFile`。
    static let voiceDataMaxBytes = 60_000
    /// 手机 → 手表：一段录音的结果。
    static let voiceResult = "voiceResult"
    /// 这段录音的 id（手表生成），结果要带回来对号。
    static let clipID = "id"
    static let ok = "ok"
    static let why = "why"

    /// 手表松手之后，最多等手机回结果这么久；过了就当失败，按钮别一直转。
    static let voiceResultTimeout: TimeInterval = 30

    // MARK: 结果和状态跟着回执回来（2026-12-30）
    //
    // Chris 12-30 19:04：语音每条都发到了，手表却一直说没发出去；手机改了静音，手表也不跟。
    // 两件事是同一个毛病：手机 → 手表那个方向靠手机**主动推**，推之前要手机认为手表可达、装了 App，
    // 推丢了手表无从知道。现在手表发消息一律带 replyHandler，结果 / 状态装在回执里原路回来，不靠反方向那条。
    // 主动推照旧发（更快），两边谁先到算谁。

    /// 手表 → 手机：手表开着时每隔几秒问一次现在的状态。机器发的，不算用户操作。带 `room` ＝ 表上选的房间。
    static let sync = "sync"
    static let syncInterval: TimeInterval = 3
    /// 手表 → 手机：把表上选的房间静音设成 `mutedKey` 那个值。不用「翻一下」：两边不一致时翻一下会越翻越反。
    static let muteSet = "muteSet"
    /// 手表 → 手机：这段录音（`clipID`）有结果了吗。手机有就回 `voiceResult`，还没有回 `voicePending`。
    static let voiceCheck = "voiceCheck"
    static let voicePending = "voicePending"
    static let voiceCheckInterval: TimeInterval = 3
    /// 手表点了静音后，这么久之内手机推来的旧值不认。
    static let muteSettle: TimeInterval = 4

    /// 手表该显示的静音状态。`want` ＝ 刚点的、手机还没确认的那个值。返回要显示的，和还要不要继续等确认。
    static func shownMuted(phone: Bool, want: Bool?, since: TimeInterval) -> (shown: Bool, waiting: Bool) {
        guard let want, phone != want, since >= 0, since < muteSettle else { return (phone, false) }
        return (want, true)
    }

    /// 手机推来的状态说的是不是表上选的那个房间。刚换过人、旧状态晚到时不是。
    static func stateIsForPicked(_ room: String, picked: String, rooms: [String]) -> Bool {
        picked.isEmpty || room.isEmpty || room == picked || !rooms.contains(picked)
    }

    static func voiceMetadata(id: String, room: String = "") -> [String: Any] {
        [Self.kind: Self.voice, Self.clipID: id, Self.room: room]
    }

    /// 这段录音手表要发给哪个房间（`room` 键）。旧版手表不带 ⇒ ""（手机按自己的当前房间发）。
    static func voiceRoom(_ m: [String: Any]?) -> String {
        (m?[Self.room] as? String) ?? ""
    }

    // MARK: 手表左右滑选 bot（Chris 2026-12-09 21:15）
    //
    // 「大圆按钮左右滑，滑到谁就是谁，不用跟手机上的麦克风。」手机在 `state` 里推全部房间名（`rooms`），
    // 手表自己选、自己记住，选了发 `pick` 告诉手机；语音、四角遥控、等你回话的选项都跟表上选的那个。
    // 录音消息里也带上房间名（`room`），`pick` 万一丢了也不会发错人。

    static let rooms = "rs"
    /// 房间名 → 显示名（2026-12-20，服务端注册的名片，`CCBotName.display`）。手表照着写名字；
    /// 旧版手机不带 ⇒ 手表退回房间名。房间名本身（选人、发录音）不变。
    static let names = "rn"
    /// 房间名 → 头像 emoji（只放有值的房间；未设或旧版手机不带 ⇒ 手表退回显示名/房间名首字）。
    static let avatars = "ra"
    static let pick = "pick"
    /// 横着拖过这么多 pt（且明显比竖着拖得多）才算换人，免得按住说话时手指一晃就换掉。
    static let swipeDistance: Double = 30

    /// 这一下拖动算不算换人：0 不算，+1 下一个（往左滑，像翻页），−1 上一个。
    static func swipeStep(dx: Double, dy: Double, threshold: Double = swipeDistance) -> Int {
        guard abs(dx) >= threshold, abs(dx) > abs(dy) * 1.5 else { return 0 }
        return dx < 0 ? 1 : -1
    }

    /// 从 `current` 往前 / 后挪一个，首尾相接。只有一个房间（或没有）返回 nil —— 没得换。
    /// `current` 不在列表里（刚被删）就从第一个开始。
    static func neighbor(of current: String, in rooms: [String], step: Int) -> String? {
        guard rooms.count >= 2, step != 0 else { return nil }
        guard let i = rooms.firstIndex(of: current) else { return rooms.first }
        let n = rooms.count
        return rooms[((i + step) % n + n) % n]
    }

    /// 从 metadata 里取出 clip id。不是录音、或没带 id 的返回 nil。
    static func voiceClipID(fromMetadata m: [String: Any]?) -> String? {
        guard let m, m[Self.kind] as? String == Self.voice,
              let id = m[Self.clipID] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// 手机回给手表的结果。`room` 是发到了哪个房间（成功时手表显示「已发给 <room>」）。
    static func voiceResultMessage(id: String, error: String?, room: String) -> [String: Any] {
        [Self.kind: Self.voiceResult, Self.clipID: id, Self.ok: error == nil ? 1 : 0,
         Self.why: error ?? "", Self.room: room]
    }

    struct VoiceResult: Equatable, Sendable {
        let id: String
        /// nil = 成功
        let error: String?
        let room: String
    }

    static func parseVoiceResult(_ m: [String: Any]) -> VoiceResult? {
        guard m[Self.kind] as? String == Self.voiceResult,
              let id = m[Self.clipID] as? String, !id.isEmpty,
              let okv = m[Self.ok] as? Int else { return nil }
        let reason = (m[Self.why] as? String) ?? ""
        return VoiceResult(id: id, error: okv == 1 ? nil : (reason.isEmpty ? "手机没发出去" : reason),
                           room: m[Self.room] as? String ?? "")
    }

    /// 手表大按钮长什么样。手机连不上 / 没房间时压过录音状态 —— 按钮不能假装能用；
    /// 但正在发、刚发完的结果要照样显示，不然松手后手机一断就看不到结果。
    static func watchLook(reachable: Bool, phonePhase: Phase?, note: CCVoiceNotePhase,
                          cancelArmed: Bool = false,
                          room: String) -> (title: String, hint: String, icon: String, tone: CCVoiceNoteRules.Tone) {
        let busyOrResult: Bool = switch note {
        case .idle, .starting, .recording: false
        case .sending, .sent, .tooShort, .cancelled, .failed: true
        }
        if !busyOrResult {
            if !reachable { return ("手机没连上", "打开手机上的 CloseCrab", "iphone.slash", .idle) }
            if phonePhase == .noRoom { return ("没有房间", "先在手机上连一个房间", "mic.slash", .idle) }
        }
        let look = CCVoiceNoteRules.look(phase: note, micAlwaysOn: false, cancelArmed: cancelArmed, botName: room)
        if look.tone == .cancel { return (look.label, "上滑取消中", look.icon, look.tone) }
        // 手表屏幕小：失败原因放下面那行，按钮上只写「没发出去」。
        if case let .failed(why) = note {
            return ("没发出去", CCVoiceNoteRules.clip(why, 14), look.icon, look.tone)
        }
        let title = look.label
        return (title, room, look.icon, look.tone)
    }

    /// 大圆点在可用待机时显示的头像字符（有自定义 emoji 用它，否则取显示名/房间名首字大写）。
    /// 断线、没房间、录音中、发送中、取消或结果提示时返回 nil，让位给状态图标和转圈。
    static func watchAvatar(reachable: Bool, phonePhase: Phase?, note: CCVoiceNotePhase,
                            avatar: String?, displayName: String, room: String) -> (glyph: String, isCustom: Bool)? {
        guard reachable, phonePhase != .noRoom, note == .idle else { return nil }
        let trimmed = (avatar ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return (trimmed, true) }
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = name.isEmpty ? room.trimmingCharacters(in: .whitespacesAndNewlines) : name
        guard let first = source.first else { return nil }
        return (first.uppercased(), false)
    }

    /// 头像底色 7 组明暗色板（与 iPhone/Mac `CCAvatarTint` 共用，按房间名 djb2 哈希挑一档）。
    static let avatarTintPalette: [(light: UInt32, dark: UInt32)] = [
        (0xFDE7D6, 0x4A3528), // 桃
        (0xDFF0E3, 0x24402D), // 薄荷
        (0xDCEBFA, 0x233A52), // 天蓝
        (0xEDE3F7, 0x3A2D4D), // 薰衣草
        (0xFBE3EC, 0x4D2A37), // 樱粉
        (0xFBF1CF, 0x4A4126), // 奶油黄
        (0xDDF2F1, 0x1F4442), // 青
    ]

    static func avatarTint(for room: String) -> (light: UInt32, dark: UInt32) {
        var hash: UInt64 = 5381
        for byte in room.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return avatarTintPalette[Int(hash % UInt64(avatarTintPalette.count))]
    }

    /// 手表左右快捷回复竖条宽度，以及两侧（各 2pt 边距 + 30pt 条 + 6pt 间距 = 76pt）预留总宽。
    static let askBarWidth: Double = 30
    static let askBarReserve: Double = 76

    /// 大圆点固定直径：始终预留左右竖条与上下留白，切房间、弹收竖条、切录音/发送态都不变。
    static func watchCircleDiameter(width: Double, height: Double) -> Double {
        max(64, floor(min(width - askBarReserve, height - 8)))
    }

    /// 表冠离散刻度环长度（固定常量，不随 rooms 数量变动，避免加载名单时触发误切）。
    static let crownSpan = 100

    /// 表冠切一个房间需要同向累计的离散格数。
    static let crownDetentsPerStep = 2

    /// 表冠环形刻度差值（取最短有符号步数，支持 99 ↔ 0 首尾相接）。
    static func crownStep(from old: Int, to new: Int, span: Int = crownSpan) -> Int {
        guard span > 0 else { return 0 }
        let half = span / 2
        var d = (new - old) % span
        if d > half { d -= span }
        if d < -half { d += span }
        return d
    }

    /// 累加表冠刻度差值：反向时清零旧累计再计入新方向，攒满 `threshold` 格产出 ±1 并清零。
    static func accumulateCrown(pending: inout Int, delta: Int,
                                threshold: Int = crownDetentsPerStep) -> Int {
        guard delta != 0, threshold > 0 else { return 0 }
        if pending != 0, (pending > 0) != (delta > 0) {
            pending = 0
        }
        pending += delta
        if pending >= threshold {
            pending = 0
            return 1
        }
        if pending <= -threshold {
            pending = 0
            return -1
        }
        return 0
    }

    /// 表冠此刻是否允许切房间：按住准备/录音中、发送中不响应，防止误切或重试发错房间。
    static func crownCanSwitch(note: CCVoiceNotePhase) -> Bool {
        !note.isHeld && note != .sending
    }

    // MARK: 边缘跟手翻页与大圆点防误触（2026-12-31）

    enum WatchEdge: Equatable, Sendable {
        case leading, trailing
    }

    /// 单次触摸落点分类：互斥，边缘优先于圆点，避免同一次触摸同时触发翻页和按住说话。
    enum TouchZone: Equatable, Sendable {
        case edge(WatchEdge)
        case circle
        case none
    }

    /// 大圆点 0.15 秒按住确认期状态机（纯逻辑，供单测直接验证；确认期内抬手/移动静默放弃）。
    struct HoldGate: Equatable, Sendable {
        enum Action: Equatable, Sendable {
            case none
            case schedule(TimeInterval)
            case cancelTimer
            case cancelTooShort
            case startRecording
            case releaseRecording
        }

        private(set) var armed = false
        private(set) var aborted = false

        mutating func begin(canStart: Bool, isHeld: Bool) -> Action {
            guard !armed, !aborted, !isHeld, canStart else { return .none }
            armed = true
            return .schedule(holdToRecordDelay)
        }

        mutating func move(dx: Double, dy: Double) -> Action {
            guard armed, holdShouldAbort(dx: dx, dy: dy) else { return .none }
            armed = false
            aborted = true
            return .cancelTimer
        }

        mutating func timerFired(canStart: Bool) -> Action {
            guard armed, !aborted else { return .none }
            armed = false
            return canStart ? .startRecording : .none
        }

        /// 结束本次触摸。`silent == false`（正常抬手）时，确认期内未移动抬手返回 `.cancelTooShort`；
        /// 已因滑动放弃（`aborted`）返回 `.none`；系统取消（`silent == true`）返回 `.cancelTimer`。
        mutating func end(silent: Bool = false) -> Action {
            let wasArmed = armed
            let wasAborted = aborted
            armed = false
            aborted = false
            if wasArmed { return silent ? .cancelTimer : .cancelTooShort }
            if wasAborted { return .none }
            return .releaseRecording
        }

        mutating func cancel(abortUntilEnd: Bool = false) -> Action {
            let wasArmed = armed
            armed = false
            if abortUntilEnd { aborted = true }
            return wasArmed ? .cancelTimer : .none
        }
    }

    /// 翻页/回弹收尾动画的挂起状态（纯逻辑，供单测验证连续快滑打断收尾不丢页、不重复切）。
    struct PagerSettle: Equatable, Sendable {
        private(set) var token: UInt64 = 0
        private(set) var targetRoom: String?
        private(set) var isSettling = false

        mutating func begin(targetRoom: String?) -> UInt64 {
            bumpToken()
            self.targetRoom = targetRoom
            self.isSettling = true
            return token
        }

        mutating func complete(token: UInt64) -> (applied: Bool, targetRoom: String?) {
            guard isSettling, self.token == token else { return (false, nil) }
            let room = targetRoom
            targetRoom = nil
            isSettling = false
            return (true, room)
        }

        /// 新手势打断时立刻收尾：失效旧 token，返回尚未提交的目标房间（回弹返回 nil）。
        mutating func flush() -> (flushed: Bool, targetRoom: String?) {
            guard isSettling else { return (false, nil) }
            bumpToken()
            let room = targetRoom
            targetRoom = nil
            isSettling = false
            return (true, room)
        }

        /// 熄屏/切后台/禁止翻页时取消收尾，不提交目标房间。
        mutating func cancel() {
            guard isSettling else { return }
            bumpToken()
            targetRoom = nil
            isSettling = false
        }

        private mutating func bumpToken() {
            token &+= 1
            if token == 0 { token = 1 }
        }
    }

    /// 左右边缘翻页热区最小宽度（pt）；实际取与圆点两侧留白的较大值，不侵入圆点。
    static let edgeSwipeMinWidth: Double = 36
    /// 边缘拖动判定为水平翻页的最小位移（pt）与水平/竖直比值。
    static let edgeSwipeLockDistance: Double = 10
    static let edgeSwipeSlope: Double = 0.7
    /// 松手提交翻页的位移比例，或快甩预测终点比例与最小位移（pt）。
    static let edgeSwipeCommitFraction: Double = 0.35
    static let edgeSwipePredictFraction: Double = 0.50
    static let edgeSwipeFlickMinOffset: Double = 16
    /// 大圆点按住多久才开始录音（秒），以及确认期内放弃录音的位移上限（pt）。
    static let holdToRecordDelay: TimeInterval = 0.15
    static let holdAbortX: Double = 12
    static let holdAbortY: Double = 24

    /// 左右边缘翻页热区宽度：覆盖圆点两侧留白，至少 `edgeSwipeMinWidth`，不超过半屏。
    static func edgeSwipeWidth(pageWidth: Double, circleDiameter: Double) -> Double {
        guard pageWidth > 0 else { return 0 }
        let gutter = max(0, (pageWidth - circleDiameter) / 2)
        return min(pageWidth / 2, max(edgeSwipeMinWidth, gutter))
    }

    /// 落点是否位于左右边缘翻页热区。
    static func edgeSwipeStart(x: Double, pageWidth: Double, edgeWidth: Double) -> WatchEdge? {
        guard pageWidth > 0, edgeWidth > 0 else { return nil }
        if x <= edgeWidth { return .leading }
        if x >= pageWidth - edgeWidth { return .trailing }
        return nil
    }

    /// 按静止页面坐标系将落点互斥归类：先判左右边缘，再判居中大圆点内部，其余忽略。
    static func classifyTouch(x: Double, y: Double, pageWidth: Double, pageHeight: Double,
                              edgeWidth: Double, circleDiameter: Double) -> TouchZone {
        guard pageWidth > 0, pageHeight > 0 else { return .none }
        if let edge = edgeSwipeStart(x: x, pageWidth: pageWidth, edgeWidth: edgeWidth) {
            return .edge(edge)
        }
        guard circleDiameter > 0 else { return .none }
        let radius = circleDiameter / 2
        if hypot(x - pageWidth / 2, y - pageHeight / 2) <= radius {
            return .circle
        }
        return .none
    }

    /// 边缘拖动方向锁：nil 表示位移不足待定，true 表示锁为向内水平翻页，false 表示放弃。
    static func edgeSwipeShouldLock(edge: WatchEdge, dx: Double, dy: Double) -> Bool? {
        guard hypot(dx, dy) >= edgeSwipeLockDistance else { return nil }
        guard abs(dx) > abs(dy) * edgeSwipeSlope else { return false }
        switch edge {
        case .leading: return dx > 0
        case .trailing: return dx < 0
        }
    }

    /// 边缘翻页松手目标：+1 下一个（右边向左滑），-1 上一个（左边向右滑），0 回弹。
    static func pageSwipeTarget(edge: WatchEdge, offset: Double, predictedOffset: Double,
                                pageWidth: Double) -> Int {
        guard pageWidth > 0 else { return 0 }
        switch edge {
        case .leading:
            let farEnough = offset >= pageWidth * edgeSwipeCommitFraction
            let fastEnough = offset >= edgeSwipeFlickMinOffset
                && predictedOffset >= pageWidth * edgeSwipePredictFraction
            return (farEnough || fastEnough) ? -1 : 0
        case .trailing:
            let farEnough = -offset >= pageWidth * edgeSwipeCommitFraction
            let fastEnough = -offset >= edgeSwipeFlickMinOffset
                && -predictedOffset >= pageWidth * edgeSwipePredictFraction
            return (farEnough || fastEnough) ? 1 : 0
        }
    }

    /// 大圆点 0.15 秒确认期内是否因移动过大（尤其横滑）视为误触、不开始录音。
    static func holdShouldAbort(dx: Double, dy: Double) -> Bool {
        abs(dx) >= holdAbortX || abs(dy) >= holdAbortY
    }

    // MARK: 手表当联动按钮（Chris 2026-12-07 17:53：手表不录音）
    //
    // 手表大按钮按下 = 手机说话条按下（手机用当前设备的麦录），松手 = 手机松手（多录 200 ms 后发）。
    // 按住期间照旧每秒 `ping`，手机收不到就自己松手；手机把录音阶段放在 `state` 里推回来
    // （`noteKey`），手表照着画按钮、在发出去 / 失败时震。

    static let pttDown = "pttDown"
    static let pttUp = "pttUp"
    /// 在取消区松手（上滑取消）
    static let pttCancel = "pttCancel"

    // 手表四个角上的播放遥控（Chris 2026-12-08 14:32）：左上倒退、右上前进、左下暂停 / 继续、右下重播。
    // 手机收到后照「当前房间」那个服务端播放器执行，跟锁屏 / 耳机的播放控制是同一个。
    /// bot 在等你回话时推给手表的两个选项（完整答案 / 竖条上显示的短字），以及手表点了以后发回的命令。
    /// Chris 2026-12-08 19:56：两个选项放大按钮左右两侧，竖着的长条、竖着写字。
    static let askTexts = "qt"
    static let askShorts = "qs"
    static let quickReply = "quick"
    static let textKey = "t"
    static let playToggle = "playToggle"
    static let replay = "replay"
    static let seekBack = "seekBack"
    static let seekFwd = "seekFwd"
    /// 手表底边正中那颗：切换手表选中那个房间的静音（Chris 2026-12-17 20:39）。
    /// 手机在 `state` 里带上那个房间现在是不是静音（`mutedKey`），手表照它画图标。
    static let muteToggle = "muteToggle"
    static let mutedKey = "m"
    /// 前进 / 倒退一次跳多少秒（跟语音口令「向前 / 向后 10 秒」一致）。
    static let seekSeconds: Double = 10
    /// 手表松手后等手机回话最多多久。超过就当没发出去，别一直转圈（12-08 14:31 卡在「发送中」）。
    static let sendingTimeout: TimeInterval = 20
    /// `state` 消息里手机按住说话的阶段。
    static let noteKey = "n"

    /// 阶段 ↔ 字符串（WatchConnectivity 只收 plist 值）。failed 带原因：`failed:<原因>`。
    static func encodeNote(_ p: CCVoiceNotePhase) -> String {
        switch p {
        case .idle: "idle"
        case .starting: "starting"
        case .recording: "recording"
        case .sending: "sending"
        case .sent: "sent"
        case .tooShort: "tooShort"
        case .cancelled: "cancelled"
        case let .failed(why): "failed:\(why)"
        }
    }

    static func decodeNote(_ s: String?) -> CCVoiceNotePhase? {
        guard let s else { return nil }
        if s.hasPrefix("failed:") { return .failed(String(s.dropFirst(7))) }
        switch s {
        case "idle": return .idle
        case "starting": return .starting
        case "recording": return .recording
        case "sending": return .sending
        case "sent": return .sent
        case "tooShort": return .tooShort
        case "cancelled": return .cancelled
        default: return nil
        }
    }

    /// 按住期间手表多久发一次心跳。
    static let heartbeatInterval: TimeInterval = 1.0
    /// 手机超过这么久收不到心跳就当手表丢了，自动松手。
    static let heartbeatTimeout: TimeInterval = 3.5
}
