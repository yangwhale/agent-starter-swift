import Observation
import Combine
import Foundation
import LiveKit

/// 两个键的名字。
///
/// ## ⚠️ 为什么不能放在 `CCBotStatus` 里
///
/// 这个工程开了 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`，
/// **所有类型默认都是 MainActor-isolated，包括裸 enum** ——
/// 所以每个 `static let` 还要**单独**标 `nonisolated`，光搬出 @MainActor 类不够。
///
/// ⚠️ **但不是所有 `static let` 都得标。** 规则的准确说法是：
/// 隔离会传染给 `static let` 这件事一直成立，**会不会报错取决于「读它的
/// 那个地方在不在同一个隔离域」**。只有被 `nonisolated` 上下文读到时才要标。
///
/// 对照：只被 view body 读的 `static let`（body 本身就在 MainActor 上）**不用标**。
/// 下面这两个要标，是因为读它们的是 delegate 回调 —— 那是 `nonisolated` 的。
/// （2026-09-20 tommy 编译时给出的更准确表述，比原来那句「一律要标」好使。）
///
/// 收消息那两个 delegate 回调是 `nonisolated` 的（`RoomDelegate` 是
/// `@objc` + `Sendable`），读不到被隔离的常量：
///
///     main actor-isolated static property 'stateAttr'
///     can not be referenced from a nonisolated context
///
/// 隔离按**声明位置**算，跟内容有没有可变状态无关。一个 `let String`
/// 读一下怎么会不安全？编译器不看这个。
///
/// 跟当年的 `CCAvatarAttr`（数字人属性键，2026-12-16 已删）同一个形状，那边记过同样的坑，
/// 我这次还是又踩了一遍（2026-09-20，tommy 编译时抓到）。
enum CCBotAttr {
    nonisolated static let state = "cc.bot.state"
    nonisolated static let stepTopic = "cc.bot.step"
    /// 启动批次号（2026-12-30）：bot 进程启动的毫秒时刻，重启就变。老服务端没有。
    nonisolated static let boot = "cc.boot"
    /// 每条回复的附加信息（属于哪一轮、声音还在不在排队），见 `CCReplyMeta`。
    nonisolated static let replyMetaTopic = CCReplyMeta.topic
}

/// bot 此刻在忙什么 —— 中间那块屏的数据源。**一个房间一份。**
///
/// ## 这块屏为什么归它
///
/// Chris 2026-09-20：「原本那块屏是给 live avatar 用的，但短时间内我们不会
/// 把 live avatar 打开，所以后端不 ready、那块小屏是橘色的。橘色的时候就
/// 显示整个 bot 的运行状态。」
///
/// 所以：**数字人能放就放数字人，放不了就别空着** —— 那块地方本来就是
/// 「这一刻 bot 在干什么」的位置，只是换了一种表达。
///
/// ## ⛔ 它曾经是个单例，那是错的（2026-09-20 改）
///
/// 第一版写成 `CCBotStatus.shared` ＋ `attach(room:)`，两个后果：
///
/// 1. **数据不分房间。** bunny 发过状态之后切到 jarvis，屏上挂的还是
///    bunny 的 —— 而那一栏写着「在读某某文件」，看的人没有任何理由怀疑
///    它说的是另一个房间的事。
/// 2. **`delegate` 只有一个存储位。** 这个 app 是分页的，横滑时**两页同时
///    在场**，两个 `AgentView` 各调一次 `attach`。第二次赋值就把第一个
///    delegate 放掉了，而第一个房间那边还挂着对它的引用。
///
/// 现在改成：**槽位建的时候连一次，此后再也不换。** 一个房间一个实例、
/// 一个 delegate，生命周期跟着槽位走 —— 上面那两条都不可能再发生。
///
/// ## 两条数据，性质不同
///
/// | | 走哪 | 为什么 |
/// |---|---|---|
/// | 当下状态 | 参与者属性 `cc.bot.state` | **有持久性**：中途进房也立刻看到现况 |
/// | 滚动流水 | 数据包 `cc.bot.step`（不可靠档） | 过期就没用，丢了无所谓，频率高 |
///
/// 判据是「晚一秒还需要它吗」：需要 → 属性，不需要 → 数据包。
/// 服务端那半边在 `closecrab/voice/livekit_out.py`，字段表在
/// `CloseCrab/docs/bot-state-protocol.md`（**那份是协议的单一来源**）。
@MainActor
@Observable
final class CCBotStatus {
    private(set) var snap: Snapshot?
    /// 最近几条流水。**只留几条** —— 它是氛围不是信息，多了就成了刷屏。
    private(set) var steps: [String] = []
    /// 最近一次「刚干完」的时刻（`on` 真→假且带了一句总结）。活脸靠它挂 3 秒笑脸。
    private(set) var finishedAt: Date?

    // MARK: 本轮（一次「忙」）的计时和计数 —— 聊天窗口里那张「处理中」卡片用
    //
    // Chris 12-09 08:2x：「一发消息就能看到服务器正在干活 …… 像飞书那样一传话就弹出一个卡片，
    // 一直在那刷刷刷刷着」。干完收起，原位留一行「用时 45 秒 · 12 步」。
    //
    // 放在这里而不是界面里：卡片退出聊天页再进来**不能归零**，而界面的 @State 一退出就没了；
    // 「干完」那一下也得在这里判（唯一同时看得到新旧两份状态的地方，同 `onFaceEvent`）——
    // 聊天页没开着的时候 bot 干完，那行总结照样要落进 `CCChatHistory`。

    /// 这一轮从什么时候开始忙的。**按协议里的 `sec` 倒推**（收到快照那一刻 − `sec`），
    /// 每来一份快照重新对一次 —— 不用卡片出现的时刻起算，所以中途进页面、退出再进都不归零。
    /// 不忙时为 nil。
    private(set) var busySince: Date?
    /// 这一轮收到了几条过程记录（`cc.bot.step` 的行数）。**忙开始那一下清零。**
    private(set) var roundSteps = 0
    /// 收到过的过程记录总条数，只增不减 —— 卡片里给每条记录一个稳定 id（文字可能重复，不能拿文字当 id），
    /// 也是卡片滚动动画盯着的值。
    private(set) var stepSeq = 0
    /// 总结行写进哪个房间的聊天记录（`CCChatHistory` 按房间名分文件）。
    private let roomName: String

    /// 聊天页底部那行小灰字（`cc.status`：ctx · 轮次 · worker · 模型，忙时带开始时刻）。
    /// nil ＝ 还没收到 / 老服务端没有这个键 ⇒ 界面整行不画。字怎么拼见 `CCStatusLine`。
    ///
    /// 放这里而不是另起一个 delegate：跟 `cc.bot.state` 同一个参与者、同一个回调、同一次 `rescan`，
    /// 生命周期也一样跟着槽位走（理由见类注释那条 ⛔）。
    private(set) var line: CCStatusLine?
    /// 上一次解析过的 `cc.status` 原文，`rescan()` 靠它跳过重复解码（同 `lastRaw`）。
    private var lastLineRaw: String?

    /// 「等你回话」「刚干完」那一下叫一声 —— `CCRooms` 接到叮声上。
    ///
    /// 放在这里检测，是因为这是**唯一一处同时看得到新旧两份状态**的地方；
    /// 界面那层只看得到当前值，在那里判边沿要另存一份旧值，而且分页时两页各判一次。
    @ObservationIgnored var onFaceEvent: ((CCFaceEvent) -> Void)?

    /// bot 进程重启过（`cc.boot` 变了）—— `CCRooms` 接到补拉上。
    @ObservationIgnored var onBoot: (() -> Void)?
    /// 数据包到了、属性没到（规则见 `CCReconnectPolicy.stateChannelStale`）—— `CCRooms` 接到重进房上。
    @ObservationIgnored var onStateStale: ((String) -> Void)?
    /// 断线也不清：重连回来发现值变了，照样算重启过。
    @ObservationIgnored private var boot: String?
    /// 状态到过的最近几轮（日志 id），和最近一次收到状态的时刻。
    @ObservationIgnored private var stateLogs: [String] = []
    @ObservationIgnored private var lastStateAt: Date?
    @ObservationIgnored private var staleCheck: Task<Void, Never>?

    // MARK: 步骤详情页（2026-12-14，设计稿 MVP）
    //
    // 一轮的全部步骤（不只是卡片上那 4 条）、最近几轮的缓存、回复 ↔ 哪一轮的本地账。
    // 规则全在纯 Foundation 的 `CCTurnSteps`（离线测过），这里只管存、收、拉。
    // 放这里的理由同上面那几样：跟 `cc.bot.state` / `cc.bot.step` 同一个 delegate、同一个房间，
    // 退出聊天页再进来不能丢。

    /// 正在跑（或刚跑完）的那一轮的日志 id（`cc.bot.state.log`）。老服务端没有 ⇒ nil ⇒ 卡片不可点。
    private(set) var currentLog: String?
    /// 最近几轮的步骤，按日志 id。正在跑那一轮实时攒，结束后拿 `cc.turn.steps` 换成完整版。
    private(set) var records: [String: CCTurnSteps.Record] = [:]
    /// 子 agent 最近一次的明细，按 `tu`（派它的 Agent 调用 id 的短钥匙，全局唯一，跟 `Spawn.sub` 同一把）。
    ///
    /// 详情页按它认状态，**不按快照的 `log` 认**（2026-12-15）：后台子 agent 在派它那一轮结束后接着跑，
    /// 它跑完时的快照可能已经是下一轮的（服务端把还在跑的接进新一轮，`tu` 不变），也可能被后台回复那份
    /// 「等你回话」快照冲掉过 tasks。原来只认「快照说的是这一轮」，换轮那一刻起卡片就只剩「状态不明」。
    private(set) var jobsByTu: [String: Job] = [:]
    @ObservationIgnored private var jobOrder: [String] = []
    /// `jobsByTu` 按第一次见到的先后（旧 → 新）。sidebar 后台任务 tab 的「已完成」按它排（新的在前）。
    var jobsInOrder: [Job] { jobOrder.compactMap { jobsByTu[$0] } }
    /// `records` 的先后（最旧在前），超过上限丢最旧的。
    @ObservationIgnored private var recordOrder: [String] = []
    /// 最近 20 轮的「哪一轮、几步、多久」，存 UserDefaults —— 回复下面挂「N 步 · 耗时 ›」靠它按先后推断。
    private(set) var turnRefs: [CCTurnSteps.TurnRef] = []
    /// 正在拉完整版的日志 id（详情页顶上转个小圈）。
    private(set) var fetching: Set<String> = []
    /// 拉过但拉不到（服务端没有 / 回包看不懂）。详情页如实写「服务端没有这一轮的记录」。
    private(set) var fetchFailed: Set<String> = []
    /// 最近一次收到 `cc.bot.state` 的时刻 —— 子 agent 卡片上的耗时拿 `sec` 加上这之后过去的秒数本地走。
    private(set) var snapAt: Date?

    /// 回复 fid → 它属于哪一轮（服务端 `cc.reply.meta` / 补拉行的 `log` 明说的），存 UserDefaults。
    /// 有它就不按先后猜（`CCTurnSteps.assign(explicit:)`）—— 12-14「后面的任务把前面那条的图标弄没」。
    private(set) var replyBook = CCReplyMeta.Book()
    /// 服务端说「声音还在排队」的回复 fid → 收到那一刻（只在内存里；气泡上画「待播」，规则 `CCReplyMeta.isPending`）。
    private(set) var queuedAt: [String: Date] = [:]

    /// 步骤页里点开过的工具行（展开状态 ＋ 拿到的完整命令和结果，`cc.turn.step.detail`）。每行单独记，离开页面再回来还在。
    /// 规则在纯 Foundation 的 `CCStepDetail.Book`（离线测过）。
    private(set) var stepDetails = CCStepDetail.Book()

    private static let maxRecords = 30
    private var refsKey: String { "cc.turnRefs.\(roomName)" }
    private var replyBookKey: String { "cc.replyMeta.\(roomName)" }

    /// 卡片流水只画这么多条，本地也只攒这么多（同一个数，见 `CCWorkingCardRules`）。
    private static let maxSteps = CCWorkingCardRules.maxStepLines

    /// 每次收到 `cc.caps` / `cc.lecture_media` 参与者属性变化时通知槽位刷新镜像。
    @ObservationIgnored var onProfileAttributesChanged: (() -> Void)?

    /// **强持有，而且一辈子只有这一个。** 换掉它就是上面 ⛔ 那条里的 bug。
    private var delegate: Delegate?
    private weak var room: Room?
    /// 上一次解析过的原文。`rescan()` 靠它跳过重复解码 —— 见那个方法的注释。
    private var lastRaw: String?
    /// 上一次转给 `CCAttention` 的 `cc.attention` 原文（同 `lastRaw`，没变就不再转）。
    private var lastAttentionRaw: String?

    /// 绑定到一个房间。**由 `CCRoomSlot.init` 调，一次，此后不再调。**
    /// `roomName` 只用来把「用时 · 步数」那行总结落进对应房间的聊天记录。
    init(room: Room, roomName: String) {
        self.room = room
        self.roomName = roomName
        let fwd = Delegate(
            speakerIdentity: "\(roomName)-speaker",
            onState: { [weak self] raw in
                Task { @MainActor in self?.ingest(raw) }
            },
            onStep: { [weak self] data in
                Task { @MainActor in self?.ingestStep(data) }
            },
            onLine: { [weak self] raw in
                Task { @MainActor in self?.ingestLine(raw) }
            },
            onReplyMeta: { [weak self] data in
                Task { @MainActor in self?.ingestReplyMeta(data) }
            },
            onAttention: { [weak self] raw in
                Task { @MainActor in
                    guard let self, raw != self.lastAttentionRaw else { return }
                    self.lastAttentionRaw = raw
                    CCAttention.shared.remote(raw)
                }
            },
            onBoot: { [weak self] raw in
                Task { @MainActor in self?.noteBoot(raw) }
            },
            onProfileAttr: { [weak self] in
                Task { @MainActor in self?.onProfileAttributesChanged?() }
            })
        delegate = fwd
        room.add(delegate: fwd)
        if let d = UserDefaults.standard.data(forKey: refsKey),
           let refs = try? JSONDecoder().decode([CCTurnSteps.TurnRef].self, from: d) {
            turnRefs = refs
        }
        if let d = UserDefaults.standard.data(forKey: replyBookKey),
           let book = try? JSONDecoder().decode(CCReplyMeta.Book.self, from: d) {
            replyBook = book
        }
    }

    /// 把房间里现有的属性值扫一遍读进来。
    ///
    /// ⚠️ **必须有这一步。** `didUpdateAttributes` 只在**变化时**才来，所以
    /// bot 在我们连上之前就发过的那一份，光靠回调是永远等不到的 ——
    /// 表现是进房之后到 bot 下一次动作之间那块屏是空的，而那可能有几分钟。
    ///
    /// 由 `CCRoomSlot` 那条 `session.objectWillChange` 订阅驱动（连上、重连、
    /// 参与者进出都从那儿过）。那条订阅触发得很频繁，所以这里**先比原文字符串
    /// 再决定要不要解码** —— 没变就是一次字符串比较，够便宜。
    func rescan(force: Bool = false) {
        guard let room else { return }
        let speakerID = "\(roomName)-speaker"
        let candidates = room.remoteParticipants.values.filter {
            $0.identity?.stringValue == speakerID || $0.kind == .agent
        }
        guard !candidates.isEmpty else { return }
        // 优先 `<roomName>-speaker`，避免同房其它参与者的属性串进来。
        let ordered = candidates.sorted { a, _ in a.identity?.stringValue == speakerID }
        var sawStateAttr = false
        for p in ordered {
            // 排在状态前面：刚连上时这一轮的起点要靠它的 `started_at`（见 `trackRound`）
            if let raw = p.attributes[CCStatusLine.attr], force || raw != lastLineRaw {
                ingestLine(raw)
            }
            if let raw = p.attributes[CCBotAttr.state] {
                sawStateAttr = true
                if force || raw != lastRaw {
                    ingest(raw, live: false)
                }
            }
            if let raw = p.attributes[CCBotAttr.boot] { noteBoot(raw) }
            // 全局联动（`CCAttentionRules`）：用户在别的设备上最后一次操作的时刻。同一个参与者、同一次扫描。
            if let raw = p.attributes[CCAttentionRules.attr], force || raw != lastAttentionRaw {
                lastAttentionRaw = raw
                CCAttention.shared.remote(raw)
            }
        }
        // 强制校准（回前台 / 切房间）时若 bot 在场但属性已不存在，清掉残留状态防止旧 wait 选项卡挂死。
        if force, !sawStateAttr, snap != nil {
            CCDiagLog.log("CCBotStatus", "\(roomName) 强制扫描未见 cc.bot.state 属性，清空残留状态（prevWait='\(snap?.wait ?? "")'）")
            clear()
        }
    }

    /// 房间断了/走了，把屏上的东西清掉。
    ///
    /// **不解绑 delegate** —— 槽位还在，重连之后还要继续收。
    ///
    /// ⚠️ 已经是空的就**什么都不做**。调用它的那条订阅每秒会过很多次，
    /// 无脑写 `@Published` 等于每次都发一轮变更通知，白让界面重算。
    func clear() {
        guard snap != nil || !steps.isEmpty || lastRaw != nil || busySince != nil
            || line != nil || lastLineRaw != nil else { return }
        if let prevWait = snap?.wait, !prevWait.isEmpty {
            CCDiagLog.log("CCBotStatus", "\(roomName) 清空状态（原 wait='\(prevWait)' opts=\(snap?.opts?.count ?? 0)）")
        }
        snap = nil
        steps.removeAll()
        lastRaw = nil
        // 断线了底部那行也收起来：停在「⏱ 还在计时」上是一条确定的假信息。
        line = nil
        lastLineRaw = nil
        // 断线时这一轮的「干完」边沿收不到了，总结行就不写 —— 编一个时长出来比没有更糟。
        busySince = nil
        #if os(iOS)
            HeadGestureDetector.shared.botOrAudioStateChanged()
        #endif
    }

    // MARK: - 解析

    private func noteBoot(_ raw: String?) {
        guard let raw, !raw.isEmpty, raw != boot else { return }
        let changed = CCReconnectPolicy.bootChanged(from: boot, to: raw)
        CCDiagLog.log("CCBotStatus", "\(roomName) cc.boot \(boot ?? "-") → \(raw)\(changed ? "（服务端重启过）" : "")")
        boot = raw
        if changed { onBoot?() }
    }

    /// 数据包说有这一轮：过几秒看它的状态到没到。同时只等一个，等完再收下一个。
    private func expectState(log: String) {
        guard !log.isEmpty, !stateLogs.contains(log), staleCheck == nil else { return }
        let at = Date()
        staleCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(CCReconnectPolicy.stateGraceSeconds))
            guard let self, !Task.isCancelled else { return }
            staleCheck = nil
            rescan()
            guard CCReconnectPolicy.stateChannelStale(stateSeen: stateLogs.contains(log), packetAt: at,
                                                      lastStateAt: lastStateAt) else { return }
            onStateStale?(log)
        }
    }

    /// `live`：属性推送来的。`rescan` 重读手上那份不算「刚收到」，不然断了也会被自己续上。
    private func ingest(_ raw: String?, live: Bool = true) {
        guard let raw else { return }
        if live || raw != lastRaw { lastStateAt = Date() }
        // LiveKit 删除参与者属性时 didUpdateAttributes diff 会送来空串 ""；
        // 以前直接丢进 JSONDecoder 报错并保留上一份 snap，会导致旧 wait 选项卡永不消失。
        if raw.isEmpty {
            if snap != nil || lastRaw != nil {
                CCDiagLog.log("CCBotStatus", "\(roomName) cc.bot.state 收到空串（属性已清空），清除残留状态（原 wait='\(snap?.wait ?? "")'）")
                clear()
            }
            return
        }
        guard let data = raw.data(using: .utf8) else { return }
        // 解不出来就**保持上一份**，不要清空。服务端哪天多加一个字段、
        // 或者半路截断，清空会让屏幕闪一下变空 —— 那比停在旧值上更糟，
        // 因为旧值至少是真的发生过的。
        //
        // ⚠️ **但必须留一声。** 原来这里是 `try?` 直接吞掉 ——
        // 于是「解析失败」和「服务端没发新状态」在屏幕上**长得一模一样**
        // （都是停在旧值），而且**连日志都没有**，故障完全隐形。
        // 这是 tommy 2026-09-20 指出的，跟今天撞了六次的是同一个形状。
        let s: Snapshot
        do {
            s = try JSONDecoder().decode(Snapshot.self, from: data)
        } catch {
            let msg = "\(roomName) 状态解析失败，保持上一份: \(error.localizedDescription) raw=\(raw.prefix(120))"
            print("⚠️ [CCBotStatus] \(msg)")
            CCDiagLog.log("CCBotStatus", "⚠️ \(msg)")
            return
        }
        lastRaw = raw
        if let log = s.log, !log.isEmpty, !stateLogs.contains(log) {
            stateLogs.append(log)
            if stateLogs.count > 50 { stateLogs.removeFirst() }
        }
        let prev = snap
        let waitChanged = (prev?.wait ?? "") != s.wait
        let optsChanged = (prev?.opts ?? []) != (s.opts ?? [])
        if waitChanged || optsChanged {
            CCDiagLog.log(
                "CCBotStatus",
                "\(roomName) wait 变更：'\(prev?.wait ?? "")' → '\(s.wait)' opts=\(s.opts?.count ?? 0) on=\(s.on) log=\(s.log ?? "")"
            )
        }
        trackRound(prev: prev, next: s)
        trackTurnSteps(prev: prev, next: s)
        snapAt = Date()
        snap = s
        rememberJobs(s.tasks)
        // 边沿判定在 `CCFaceEvent.detect`（纯函数，离线测过）。
        // `prev == nil`（刚连上 / 断线清空后的第一份）不算事件 —— 规则写在那边。
        if let ev = CCFaceEvent.detect(prevOn: prev?.on, prevWait: prev?.wait,
                                       nextOn: s.on, nextWait: s.wait, nextSum: s.sum) {
            if ev == .finished { finishedAt = Date() }
            onFaceEvent?(ev)
        }
        #if os(iOS)
            HeadGestureDetector.shared.botOrAudioStateChanged()
        #endif
    }

    /// `cc.status` 原文 → `line`。解不出来**保持上一份**并留一声（理由同 `ingest`）。
    ///
    /// 跟 `ingest` 有一处不同：解不出来也记下原文。`rescan()` 一秒过很多次，
    /// 不记的话同一份坏原文每次都重解、每次都打一行日志。
    private func ingestLine(_ raw: String?) {
        guard let raw else { return }
        lastLineRaw = raw
        guard let l = CCStatusLine.parse(raw) else {
            print("⚠️ [CCBotStatus] cc.status 解析失败，保持上一份: \(raw.prefix(120))")
            return
        }
        if l != line { line = l }
    }

    private func ingestStep(_ data: Data) {
        guard let s = CCTurnSteps.Packet.parse(data) else { return }
        for line in s.lines where !line.isEmpty {
            steps.append(line)
            roundSteps += 1
            stepSeq += 1
        }
        if steps.count > Self.maxSteps {
            steps.removeFirst(steps.count - Self.maxSteps)
        }
        // 详情页那份：带日志 id 的包才收（老服务端没有 ⇒ 什么都不做，卡片照旧只画最后 4 条）。
        guard let log = s.log else { return }
        // 子 agent 的包可能属于以前某一轮，只拿主 agent 的来判
        if s.sub.isEmpty { expectState(log: log) }
        if records[log] == nil {
            // 子 agent 的包可能是**以前某一轮**派出的后台子 agent 发的（服务端 12-14 晚起记回派它的那一轮），
            // 本地没有那一轮就不收，更不能拿它当「这一轮开始了」。一轮的头一包总是主 agent 的。
            guard s.sub.isEmpty else { return }
            // 快照还没到、步骤先到了：认它是这一轮（当前没有别的轮次，或者上一轮已经结束了）。
            if let cur = currentLog, cur != log, records[cur]?.endedAt == nil { return }
            currentLog = log
            beginRecord(log, startedAt: busySince ?? Date())
        }
        records[log]?.ingest(s)
    }

    // MARK: - 步骤详情页：一轮的开始 / 结束、拉完整版

    /// 一轮开始建 `Record`、结束记一笔 `TurnRef` 并拉一次完整版。**在 `snap = s` 之前调**（要看新旧两份）。
    private func trackTurnSteps(prev: Snapshot?, next s: Snapshot) {
        let log = (s.log ?? "").isEmpty ? nil : s.log
        if s.on, let log {
            if currentLog != log {
                // 新的一轮（含两轮紧挨着、中间那份「不忙」被合并掉的情况）：上一轮先收尾。
                if let old = currentLog, old != log, records[old]?.endedAt == nil { finishRecord(old, seconds: nil) }
                currentLog = log
            }
            if records[log] == nil {
                beginRecord(log, startedAt: busySince ?? Date().addingTimeInterval(-max(0, s.sec)))
            }
            // 任务以「说的是这一轮」的快照为准（规则和 12-14 那次串轮的来龙去脉见 `Record.begin`）。
            records[log]?.noteState(log: log, task: s.task, title: s.title)
            return
        }
        if let log { records[log]?.noteState(log: log, task: s.task, title: s.title) }
        // 忙 → 不忙：这一轮结束
        if prev?.on == true, let log = log ?? currentLog, records[log]?.endedAt == nil {
            finishRecord(log, seconds: s.sec)
        }
    }

    /// 快照里的子 agent 明细记进 `jobsByTu`（只在变了时写，免得白发变更通知）。最多留 300 个。
    private func rememberJobs(_ tasks: [Job]) {
        for t in tasks {
            guard let tu = t.tu, !tu.isEmpty, jobsByTu[tu] != t else { continue }
            if jobsByTu[tu] == nil { jobOrder.append(tu) }
            jobsByTu[tu] = t
        }
        if jobOrder.count > 300 {
            let drop = jobOrder.prefix(jobOrder.count - 300)
            for tu in drop { jobsByTu[tu] = nil }
            jobOrder.removeFirst(drop.count)
        }
    }

    private func beginRecord(_ log: String, startedAt: Date) {
        // `snap` 此刻还是**旧的**那份（调用点都在 `snap = s` 之前，或者是步骤包先到）——
        // 多半是上一轮的，任务只在它说的就是这一轮时才抄（`Record.begin`）。
        let r = CCTurnSteps.Record.begin(log: log, startedAt: startedAt, stateLog: snap?.log, stateTask: snap?.task ?? "",
                                                 stateTitle: snap?.title)
        records[log] = r
        recordOrder.removeAll { $0 == log }
        recordOrder.append(log)
        while recordOrder.count > Self.maxRecords {
            let old = recordOrder.removeFirst()
            if old != currentLog { records[old] = nil }
        }
    }

    private func finishRecord(_ log: String, seconds: Double?) {
        guard var r = records[log] else { return }
        let now = Date()
        r.endedAt = now
        if r.status == "running" { r.status = "" }     // 「已结束」，等完整版来了再写准确的
        let dur = seconds ?? r.startedAt.map { now.timeIntervalSince($0) } ?? 0
        if r.duration == nil { r.duration = dur }
        records[log] = r
        rememberRef(r, duration: dur)
        Task { @MainActor in await self.fetch(log: log) }
    }

    private func rememberRef(_ r: CCTurnSteps.Record, duration: Double) {
        let ref = CCTurnSteps.TurnRef(log: r.log, start: r.startedAt ?? Date(), end: r.endedAt ?? Date(),
                                      tools: r.totalTools, duration: r.duration ?? duration)
        turnRefs = CCTurnSteps.remember(turnRefs, adding: ref)
        if let d = try? JSONEncoder().encode(turnRefs) { UserDefaults.standard.set(d, forKey: refsKey) }
    }

    // MARK: 回复气泡上「步骤」图标的角标（2026-12-15）

    /// 点开步骤页看过时，这一轮有几个子助手出错 / 中断 —— 之后新出的才亮小红点。只在内存里（`records` 也只在内存里）。
    @ObservationIgnored private var seenFailed: [String: Int] = [:]
    /// `seenFailed` 变了界面要重画（它本身不进观察，免得 `markStepsSeen` 在 body 里写触发循环）。
    private(set) var seenTick = 0

    /// 此刻快照里的任务（角标和步骤页 tab 都拿它补孙助手、认在跑）。没有快照 ⇒ nil。
    var snapTasks: [CCStepsTabs.SnapTask]? {
        snap.map { s in
            s.tasks.map { CCStepsTabs.SnapTask(tu: $0.tu ?? "", st: $0.st, sub: $0.sub, par: $0.par ?? "") }
        }
    }

    /// 这一轮（按日志 id，不是当前最新那一轮）的角标。规则全在 `CCStepsTabs.entryBadge`（离线测过）。
    func entryBadge(log: String) -> CCStepsTabs.EntryBadge {
        _ = seenTick
        let live = currentLog == log && snap?.on == true
        return CCStepsTabs.entryBadge(record: records[log], live: live, snapTasks: snapTasks,
                                      lastSt: { [jobsByTu] in jobsByTu[$0]?.st }, seenFailed: seenFailed[log] ?? 0)
    }

    /// 输入栏「在跑的任务」那两组（在跑 / 最近完成）。规则全在 `CCActiveTurns.activeTurns`（离线测过），
    /// 「在跑」跟上面的 `entryBadge`、sidebar 后台任务 tab 同一条（`CCStepsTabs.runningNow`）。
    func activeTurns(columns: Int = CCTurnTitle.pageColumns) -> CCActiveTurns.Result {
        let liveLog = snap?.on == true ? currentLog : nil
        let snapSays = liveLog != nil && snap?.log == liveLog
        return CCActiveTurns.activeTurns(records: Array(records.values), refs: turnRefs, liveLog: liveLog,
                                         liveTitle: snapSays ? snap?.title : nil,
                                         liveTask: snapSays ? (snap?.task ?? "") : "",
                                         snapTasks: snapTasks, columns: columns)
    }

    /// 步骤页看过这一轮了：此刻的出错 / 中断个数记下，小红点灭。
    func markStepsSeen(log: String) {
        let n = entryBadge(log: log).failed
        guard (seenFailed[log] ?? 0) < n else { return }
        seenFailed[log] = n
        seenTick &+= 1
    }

    /// 点一行工具调用：展开 ⇄ 收起；刚展开、本地没有详情就去拉（`r`：App 配到它底下的那行结果的下标）。
    func toggleStepDetail(log: String, n: Int, r: Int?) {
        if stepDetails.toggle(log: log, n: n) {
            Task { await fetchStepDetail(log: log, n: n, r: r) }
        }
    }

    /// 拉一行的完整版（按字分页拼好，规则见 `CCStepDetail.Assembler`）。同一行正在拉就不重复拉。
    func fetchStepDetail(log: String, n: Int, r: Int?) async {
        guard stepDetails.begin(log: log, n: n) else { return }
        let target = Participant.Identity(from: "\(roomName)-speaker")
        guard let room, room.remoteParticipants[target] != nil else {
            stepDetails.fail(log: log, n: n, "offline")
            return
        }
        var asm = CCStepDetail.Assembler()
        var off = 0
        while true {
            let reply: String
            do {
                CCPowerCount.rpc(roomName, CCStepDetail.rpcMethod)
                reply = try await room.localParticipant.performRpc(
                    destinationIdentity: target,
                    method: CCStepDetail.rpcMethod,
                    payload: CCStepDetail.request(log: log, n: n, r: r, off: off),
                    responseTimeout: 8
                )
            } catch {
                CCDiagLog.log("CCBotStatus", "\(roomName) 拉步骤详情失败 \(log)#\(n)：\(error.localizedDescription)")
                stepDetails.fail(log: log, n: n, "rpc")
                return
            }
            switch asm.add(CCStepDetail.Page.parse(reply)) {
            case let .fetch(next):
                off = next
            case let .done(d):
                stepDetails.finish(log: log, n: n, d)
                return
            case let .failed(why):
                CCDiagLog.log("CCBotStatus", "\(roomName) 步骤详情拉不到 \(log)#\(n)：\(why)")
                stepDetails.fail(log: log, n: n, why)
                return
            }
        }
    }

    /// 按日志 id 拉完整版（`cc.turn.steps`，翻页拼好）换掉本地那份。拉不到只记一笔、本地那份不动。
    /// 进历史轮次的详情页、一轮结束时各调一次；同一轮正在拉就不重复拉。
    func fetch(log: String) async {
        guard let room, !fetching.contains(log) else { return }
        fetching.insert(log)
        defer { fetching.remove(log) }
        let target = Participant.Identity(from: "\(roomName)-speaker")
        guard room.remoteParticipants[target] != nil else { return }
        var steps: [String] = []
        var subs: [String] = []
        var anySubs = false
        var first: CCTurnSteps.Page?
        var since = 0
        for _ in 0 ..< CCTurnSteps.maxPages {
            let reply: String
            do {
                CCPowerCount.rpc(roomName, CCTurnSteps.rpcMethod)
                reply = try await room.localParticipant.performRpc(
                    destinationIdentity: target,
                    method: CCTurnSteps.rpcMethod,
                    payload: CCTurnSteps.request(log: log, since: since),
                    responseTimeout: 8
                )
            } catch {
                CCDiagLog.log("CCBotStatus", "\(roomName) 拉步骤失败 \(log)：\(error.localizedDescription)")
                return
            }
            guard let page = CCTurnSteps.Page.parse(reply), page.ok else {
                print("[CCBotStatus] \(roomName) 服务端没有这一轮的步骤 \(log)：\(reply.prefix(120))")
                fetchFailed.insert(log)
                return
            }
            if first == nil { first = page }
            steps += page.steps
            if let s = page.subs { subs += s; anySubs = true } else { subs += Array(repeating: "", count: page.steps.count) }
            if !page.more || page.next <= since { break }
            since = page.next
        }
        guard let first else { return }
        fetchFailed.remove(log)
        let fresh = records[log] == nil
        if fresh {
            var r = CCTurnSteps.Record(log: log)
            r.endedAt = first.status == "running" ? nil : Date()
            records[log] = r
            recordOrder.removeAll { $0 == log }
            recordOrder.append(log)
        }
        // 这一轮还在跑（拉的是中途的一份）：只在实时那份丢过行时才换，否则留着实时那份接着收。
        if first.status == "running", let r = records[log], r.missing == 0, !r.rows.isEmpty { return }
        records[log]?.replace(steps: steps, subs: anySubs ? subs : nil, spawns: first.spawns, meta: first)
        // 本机没看它跑、整轮从服务端拉回来的：上面先拿「拉到的时刻」占位 endedAt，
        // 这里换成服务端给的开始 + 时长。否则 App 重开后「最近完成」里每一轮都显示成
        // 同一个结束时间（Chris 12-19 21:37 截图：一排全是「完成于 21:37」）。
        if fresh, first.status != "running", let r = records[log], let s = r.startedAt, let d = r.duration {
            records[log]?.endedAt = s.addingTimeInterval(d)
        }
        if let r = records[log] {
            if let ref = turnRefs.first(where: { $0.log == log }) {
                rememberRef(r, duration: r.duration ?? ref.duration)
            } else if first.status != "running", replyBook.logs.values.contains(log) {
                // 服务端明说某条回复属于这一轮，但本机没赶上看它跑（App 当时没连着 / 刚启动）：
                // 拿拉来的完整版补记一笔，回复气泡上的「N 步 ›」才挂得上（Chris 12-15 21:07 Mac 上按钮不见）。
                var done = r
                if let s = done.startedAt, let d = done.duration { done.endedAt = s.addingTimeInterval(d) }
                records[log] = done
                rememberRef(done, duration: done.duration ?? 0)
            }
        }
    }

    /// 本机不知道这个子助手是哪一轮派的、服务端说在 `log`：拉那一轮；拉来的也没列它
    /// （Firestore 那份不带 `spawns`、或者这一轮还在跑只留着实时那份）就按快照补上，步骤页才有它的 tab。
    func adopt(_ job: Job, log: String) async {
        await fetch(log: log)
        // 步骤页自己也会拉同一轮，撞上时上面那句直接返回：等它拉完
        while fetching.contains(log) { try? await Task.sleep(for: .milliseconds(100)) }
        guard let tu = job.tu, !tu.isEmpty, let r = records[log], r.spawn(tu) == nil else { return }
        records[log]?.mergeSpawns([CCTurnSteps.Spawn(sub: tu, desc: job.what, bg: job.bg == true, kind: job.kind,
                                                     par: job.par ?? "")])
    }

    /// 回复气泡 id → 它属于哪一轮：服务端明说了的（`replyBook`）按它，剩下的按先后推断（见 `CCTurnSteps.assign`）。
    func turnsForReplies(_ replies: [(id: String, date: Date)]) -> [String: CCTurnSteps.TurnRef] {
        CCTurnSteps.assign(turns: turnRefs, replies: replies,
                           explicit: replyBook.explicit(lineIDs: replies.map(\.id)))
    }

    // MARK: 回复的附加信息（`cc.reply.meta`，2026-12-14）

    private func ingestReplyMeta(_ data: Data) {
        guard let p = CCReplyMeta.parse(data) else { return }
        if p.queued { queuedAt[p.fid] = Date() }
        if let log = p.log {
            expectState(log: log)
            noteReplyLogs([(p.fid, log)])
        }
    }

    /// 记下「这条回复属于哪一轮」（实时那包，或补拉来的影子行带的 `log`）。没变就不写。
    func noteReplyLogs(_ pairs: [(fid: String, log: String)]) {
        var book = replyBook
        for (f, l) in pairs where book.logs[f] != l { book.note(fid: f, log: l) }
        guard book != replyBook else { return }
        replyBook = book
        if let d = try? JSONEncoder().encode(book) { UserDefaults.standard.set(d, forKey: replyBookKey) }
        // 明说了属于某一轮、本机却没记着那一轮 ⇒ 去服务端拉（`fetch` 里补记）。只拉最近几条，补拉一大段老历史时不刷屏。
        let known = Set(turnRefs.map(\.log))
        var want: [String] = []
        for (_, l) in pairs.reversed() where !l.isEmpty && !known.contains(l) && !fetchFailed.contains(l) && !want.contains(l) {
            want.append(l)
            if want.count >= Self.backfillTurns { break }
        }
        for l in want { Task { @MainActor in await self.fetch(log: l) } }
        // 收到新回复轮次时顺手校准一次参与者属性，防状态属性回调漏接后旧 wait 挂死。
        rescan()
    }

    /// 回复明说属于某一轮、本机没记着时，一次最多去服务端补拉几轮。
    private static let backfillTurns = 5

    /// 服务端说这段没有语音（合成失败，`cc.reply.turn mode=none`）：「待播」撤掉。
    func clearQueued(fid: String) {
        queuedAt[fid] = nil
    }

    /// 这条回复的声音还在服务端排队吗（气泡上画「待播」）。规则全在 `CCReplyMeta.isPending`。
    func isReplyPending(fid: String?, currentFid: String, hasLocal: (String) -> Bool) -> Bool {
        guard let fid else { return false }
        return CCReplyMeta.isPending(fid: fid, queuedAt: queuedAt, now: Date(), currentFid: currentFid,
                                     hasLocal: hasLocal)
    }

    /// 一轮的开始 / 结束。**在 `snap = s` 之前调** —— 结束那一下要把总结行先写进聊天记录，
    /// 这样界面因 `snap` 变化重算时同一帧里就读得到它（`CCChatHistory` 本身不是 Observable）。
    ///
    /// - 忙开始（之前不忙，或刚连上第一份就是忙）：步数清零、旧流水清掉（上一轮的不该出现在新卡片里）
    /// - 忙中：按最新的 `sec` 重新对一次起点
    /// - 忙 → 不忙：清掉本地起点。（12-13 前这里会写一行「用时 X 秒 · N 步」，12-13 起耗时改由底部状态行显示，不再写。）
    private func trackRound(prev: Snapshot?, next s: Snapshot) {
        let now = Date()
        if s.on {
            if prev?.on != true {
                roundSteps = 0
                steps.removeAll()
            }
            // 同一轮已经记着起点就不往后挪；刚连上（没有上一份）时借 `cc.status` 的开始时刻。
            let recorded = s.log.flatMap { records[$0] }.flatMap { $0.endedAt == nil ? $0.startedAt : nil }
            let status = prev == nil && line?.busy == true ? line?.startedAt.map { Date(timeIntervalSince1970: $0) } : nil
            busySince = CCTurnSteps.roundStart(now: now, sec: s.sec, known: [recorded, status])
            return
        }
        // 2026-12-13 起不再写「用时 · 步数」总结行：本轮耗时改由底部状态行（`cc.status`）实时显示，
        // 聊天页也不再画这类行（见 `ChatView.rows`）。`tallyText` 留着给老记录 / 测试用。
        busySince = nil
    }

    /// 「用时 45 秒 · 12 步」。没收到过程记录就只写用时（写「0 步」像是出了错）。
    static func tallyText(seconds: Double, steps: Int) -> String {
        let t = "用时 " + durationText(seconds)
        return steps > 0 ? "\(t) · \(steps) 步" : t
    }

    /// 「12 秒」「1 分 05 秒」—— 卡片顶上那行和总结行共用，口径一致。
    static func durationText(_ seconds: Double) -> String {
        let n = max(0, Int(seconds.rounded()))
        return n < 60 ? "\(n) 秒" : String(format: "%d 分 %02d 秒", n / 60, n % 60)
    }

    // MARK: - 数据形状（跟 closecrab/core/agent_state.py 的 snapshot() 对齐）

    struct Counts: Codable, Equatable {
        var run: Int = 0
        var done: Int = 0
    }

    /// 一条子 agent 或后台命令。
    ///
    /// ⚠️ **不能叫 `Task`。** 叫 Task 会把 `_Concurrency.Task` 遮蔽掉，
    /// 于是同一个文件里 `Task { @MainActor in … }` 被解析成
    /// 「构造一个 Codable 的 CCBotStatus.Task」，报错是
    /// 「trailing closure passed to parameter of type 'any Decoder'」——
    /// **完全不提重名**，很容易被 Decoder 带偏去查 JSON 解析。
    /// 2026-09-20 就是这么栽的。
    struct Job: Codable, Equatable, Identifiable {
        var id: String = ""
        /// 真子 agent（true）还是后台命令（false）。
        ///
        /// ⚠️ **这两种必须分开显示。** 服务端上线第一分钟就被真实数据抓到：
        /// 一条后台 Bash 被当成子 agent 显示，摘要写的是那条命令的描述。
        var sub: Bool = false
        var kind: String = ""       // general-purpose 之类
        var what: String = ""       // 派它去干什么
        var act: String = ""        // 此刻在干啥
        var st: String = "running"  // running / completed / failed / unknown
        var sec: Double = 0
        var sum: String = ""        // 干完之后那一句
        // ⑧ 2026-12-14：跟步骤对上的钥匙和卡片上那几格。**必须是可选的**（理由同 `Snapshot.opts`）：
        // 没重启的旧服务端不发这几个键，合成的 Decodable 对非可选字段缺键直接抛错。
        /// 派它的 Agent 调用 id 的短钥匙，跟 `cc.bot.step.sub` 同一把
        var tu: String?
        /// 后台跑的
        var bg: Bool?
        /// 已调几次工具
        var n: Int?
        /// 最新一步，原样那行
        var last: String?
        /// 父 agent 的短钥匙（孙 agent 才有）
        var par: String?
        /// 它的步骤记在哪一轮（2026-12-30）。老服务端没有；空串＝服务端也不知道
        var log: String?

        enum CodingKeys: String, CodingKey { case id, sub, kind, what, act, st, sec, sum, tu, bg, n, last, par, log }
    }

    struct Snapshot: Codable, Equatable {
        var v: Int = 1
        /// 主 turn 在跑吗
        var on: Bool = false
        /// 在等人（等批准 / 等回答）。空串＝没在等。
        var wait: String = ""
        /// bot 举手时推荐的答案（0~2 个，2026-10-06 加）。**必须是可选的**：
        /// 合成的 Decodable 对非可选字段缺键直接抛错 —— 没重启的旧 bot 不发这个键，
        /// 写成非可选的话整份快照解不出来，状态条会停在上一份。
        var opts: [String]?
        /// 跟 `opts` 一一对应的按钮短标签。同样可选（理由同上）。
        var optl: [String]?
        /// 主 agent 此刻在调哪个工具。**这是过程，不是任务** ——
        /// 主行显示的是下面那两个，它只在没有任务可显示时兜底。
        var act: String = ""
        /// 这一轮**被派去干什么** —— 就是用户那句话。
        var task: String = ""
        /// 这一轮**做成了什么** —— 回复的第一句。干完才有。
        var sum: String = ""
        var sec: Double = 0
        var subs = Counts()
        var bg = Counts()
        var tasks: [Job] = []
        /// 挂不到任何任务上的子 agent 动作。**不为 0 就说明下面那份列表不完整。**
        var unlinked: Int = 0
        /// 这一轮的日志 id（2026-12-14）。可选：老服务端不发。步骤详情页靠它认「这一轮」。
        var log: String?
        /// 这一轮的概括式短标题（2026-12-14 晚，服务端 Haiku 生成，比 `task` 晚到 1 秒左右）。可选：老服务端不发；
        /// 空串＝还没生成好 / 失败，标题用截断兜底（`CCTurnTitle.pick`）。
        var title: String?

        /// 这一刻该怎么概括。界面顶部那行就是它。
        var headline: String {
            if !wait.isEmpty { return wait }
            if on { return act.isEmpty ? "在忙" : act }
            return "空闲"
        }
    }

    // MARK: - RoomDelegate 转发

    private final class Delegate: NSObject, RoomDelegate, @unchecked Sendable {
        private let speakerIdentity: String
        private let onState: @Sendable (String?) -> Void
        private let onStep: @Sendable (Data) -> Void
        private let onLine: @Sendable (String?) -> Void
        private let onReplyMeta: @Sendable (Data) -> Void
        private let onAttention: @Sendable (String?) -> Void
        private let onBoot: @Sendable (String?) -> Void
        private let onProfileAttr: @Sendable () -> Void

        init(speakerIdentity: String,
             onState: @escaping @Sendable (String?) -> Void,
             onStep: @escaping @Sendable (Data) -> Void,
             onLine: @escaping @Sendable (String?) -> Void,
             onReplyMeta: @escaping @Sendable (Data) -> Void,
             onAttention: @escaping @Sendable (String?) -> Void,
             onBoot: @escaping @Sendable (String?) -> Void,
             onProfileAttr: @escaping @Sendable () -> Void) {
            self.speakerIdentity = speakerIdentity
            self.onState = onState
            self.onStep = onStep
            self.onLine = onLine
            self.onReplyMeta = onReplyMeta
            self.onAttention = onAttention
            self.onBoot = onBoot
            self.onProfileAttr = onProfileAttr
            super.init()
        }

        // 参数是**变化的那几个键**，不是全量。取不到就是别的键变了，跟我们无关。
        // 两个键各看各的：一次回调里可能只有其中一个变了，也可能两个都变了。
        // 只接收远端 bot 参与者（`<roomName>-speaker` 或 `.agent`），防其它参与者属性误覆盖。
        nonisolated func room(_ room: Room, participant: Participant,
                              didUpdateAttributes attributes: [String: String]) {
            guard participant is RemoteParticipant,
                  participant.identity?.stringValue == speakerIdentity || participant.kind == .agent
            else { return }
            if let raw = attributes[CCBotAttr.state] { onState(raw) }
            if let raw = attributes[CCStatusLine.attr] { onLine(raw) }
            if let raw = attributes[CCAttentionRules.attr] { onAttention(raw) }
            if let raw = attributes[CCBotAttr.boot] { onBoot(raw) }
            if attributes[CCQuoteRules.capsAttr] != nil || attributes[CCBotProfileRules.lectureMediaAttr] != nil {
                onProfileAttr()
            }
        }

        nonisolated func room(_ room: Room, participant: RemoteParticipant?,
                              didReceiveData data: Data, forTopic topic: String,
                              encryptionType: EncryptionType) {
            if topic == CCBotAttr.stepTopic {
                onStep(data)
            } else if topic == CCBotAttr.replyMetaTopic {
                onReplyMeta(data)
            }
        }
    }
}
