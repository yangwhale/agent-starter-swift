import Foundation

// 输入栏右下角「在跑的任务」—— 2026-12-14 22:28 HKT，Chris：
// 「右下角那个常用短语按钮，我从来都没用过，还占着一个好位置。把它换成步骤展开那种按钮。现在很多旧的 turn 里
//  都有残留的 subagent 还在工作，时间长了我就不知道还有几个 turn 有 subagent 在跑。所以这个按钮一点就展开一个列表，
//  列出还有几个 turn 正在工作。点其中一个，效果跟点那个 turn 里蓝色带数字的按钮一样……」
//
// **只依赖 Foundation，离线可测**（`Tests/CCActiveTurnsTests.swift`）。画法在 `VoiceAgent/Modules/CrabChatUI/Views/CCActiveTurnsButton.swift`。
//
// ## 「在跑」怎么判 —— 跟回复气泡的角标、sidebar 后台任务 tab 是同一条
//
// 一轮算「在跑」，当且仅当下面两条之一：
//   ① 主助手这一轮还在跑（`live`：当前轮次 ＝ 这一轮、快照 `on == true`）——「处理中」卡片那一轮；
//   ② 这一轮的子助手（`CCStepsTabs.members`：记录里派出的 ＋ 快照里它们的孙助手，跟步骤页 tab、角标同一份）里，
//      有在**此刻这份快照**里 `st == "running"` 的（`CCStepsTabs.runningNow`，后台任务 tab 的「在跑」也是这条）。
//
// 所以：
//   · 每行的「N 个子助手在跑」＝ 那一轮回复下面角标上的数字（主助手已结束的那些轮，逐个相等，测试钉着）；
//   · 所有行的子助手取并集 ＋「不知道是哪一轮派的」（`unattributed`）＝ 后台任务 tab 的「子助手 · N 在跑」；
//   · 拿不到状态的不算在跑：没有快照（断线 / 还没收到）⇒ 一个都不在跑；重开 App 后内存里没有那一轮的记录 ⇒
//     那一轮不出现在「在跑」里（它的子助手若还在快照里跑，落进 `unattributed`，不编一个归属）；
//     不认记录里的旧状态、不认「后台 + unknown ⇒ 后台继续中」那条推断（理由见 `CCStepsTabs.entryBadge`）。
//
// ## 「最近完成」
//
// 主助手已结束、也没有子助手在跑、而且**确实结束了**（记录有结束时刻，或者本机记着它的 `TurnRef`）的轮次，
// 按结束时刻倒序最多 5 条。没调过工具也没派过子助手的轮次不列（步骤页里没东西可看）。
// `TurnRef` 存在 UserDefaults，所以重开 App 后「最近完成」还在；那时内存里没有记录、标题要等步骤拉回来才有。
nonisolated enum CCActiveTurns {
    /// 「最近完成」最多几条。
    static let recentLimit = 5
    /// 在跑的超过这么多条时，「最近完成」默认收起（还能点开）。
    static let collapseRecentAbove = 5

    /// 一轮的输入：本机记着的记录（内存，最多 30 轮）和/或 `TurnRef`（UserDefaults，最多 20 轮）。
    struct Row: Equatable, Identifiable, Sendable {
        var log: String
        /// 短标题：服务端概括式标题优先，没有就按 `CCTurnTitle.short` 截断兜底
        var title: String
        var start: Date?
        /// 结束时刻（在跑的为 nil）
        var end: Date?
        /// 主助手这一轮还在跑
        var live: Bool
        /// 这一轮此刻在跑的子助手个数（＝ 回复下面角标的数字）
        var subsRunning: Int
        /// 状态点：在跑蓝（呼吸）、完成绿、出错红、被打断橘
        var dot: CCStepsTabs.Dot
        var id: String { log }
        var running: Bool { live || subsRunning > 0 }
    }

    struct Result: Equatable, Sendable {
        /// 在跑的轮次，全部列出、开始时刻倒序
        var running: [Row] = []
        /// 最近完成，最多 `recentLimit` 条、结束时刻倒序
        var recent: [Row] = []
        /// 快照里在跑、但本机没有任何一轮认领的子助手（重开过 App、那一轮的记录被挤掉了）
        var unattributed = 0
        /// 快照里在跑的子助手总数（＝ 后台任务 tab 的「子助手 · N 在跑」）
        var subsRunningTotal = 0
        var isEmpty: Bool { running.isEmpty && recent.isEmpty && unattributed == 0 }
        /// 按钮上的角标数字：在跑的**子助手数**，跟右上角 sidebar 那颗同一个数（Chris 2026-12-30）。
        /// 原来数的是在跑的轮次：swarm 成员在跑、本机却没有派它们的那一轮的记录时（重开过 App）是 0，角标不出来。
        var badge: Int { subsRunningTotal }
        /// 图标变蓝：有子助手在跑，或者主助手这一轮在跑
        var busy: Bool { badge > 0 || !running.isEmpty }
    }

    /// 算两组。
    ///
    /// - records：本机内存里的记录（`CCBotStatus.records`，顺序无所谓）
    /// - refs：本机记着的「哪一轮、几步、多久」（`CCBotStatus.turnRefs`）
    /// - liveLog：主助手此刻在跑的那一轮（`currentLog` 且快照 `on`）；不在跑 ⇒ nil
    /// - liveTitle / liveTask：快照里说的是 `liveLog` 那一轮时的标题 / 任务（记录里还没记上时兜底）
    /// - snapTasks：此刻的快照任务；nil ＝ 没有快照（一个都不算在跑）
    static func activeTurns(records: [CCTurnSteps.Record], refs: [CCTurnSteps.TurnRef], liveLog: String?,
                            liveTitle: String? = nil, liveTask: String = "",
                            snapTasks: [CCStepsTabs.SnapTask]?, columns: Int = CCTurnTitle.pageColumns) -> Result {
        var out = Result()
        let byLog = Dictionary(records.map { ($0.log, $0) }, uniquingKeysWith: { a, _ in a })
        let refByLog = Dictionary(refs.map { ($0.log, $0) }, uniquingKeysWith: { _, b in b })
        let runningNow = CCStepsTabs.runningNow(snapTasks)
        let subsNow = Set((snapTasks ?? []).filter { $0.sub && runningNow.contains($0.tu) }.map(\.tu))
        out.subsRunningTotal = subsNow.count

        var claimed = Set<String>()
        var running: [Row] = []
        var recent: [(row: Row, key: Date)] = []
        var logs = records.map(\.log)
        for r in refs where byLog[r.log] == nil { logs.append(r.log) }
        if let l = liveLog, !l.isEmpty, !logs.contains(l) { logs.append(l) }
        var seen = Set<String>()

        for log in logs where !log.isEmpty && seen.insert(log).inserted {
            let rec = byLog[log]
            let ref = refByLog[log]
            let live = liveLog == log
            // 跟角标同一份归属、同一条「在跑」：`runningMembers`。
            let members = CCStepsTabs.members(rec, snapTasks: snapTasks)
            claimed.formUnion(members)
            let subs = CCStepsTabs.runningMembers(rec, snapTasks: snapTasks).count
            let serverTitle = (rec?.title.isEmpty == false ? rec?.title : nil) ?? (live ? liveTitle : nil)
            let task = (rec?.task.isEmpty == false ? rec?.task : nil) ?? (live ? liveTask : "")
            let ended = rec?.endedAt != nil || ref != nil
            // 只有 `TurnRef`、内存里没有记录（重开过 App）：任务还没拉回来，标题用占位「这一轮」，别写成「后台汇报」。
            let settled = !live && rec != nil && (ended || rec?.complete == true)
            let title = CCTurnTitle.pick(title: serverTitle, task: task, settled: settled, columns: columns)
            let start = rec?.startedAt ?? ref?.start
            if live || subs > 0 {
                running.append(Row(log: log, title: title, start: start, end: nil, live: live, subsRunning: subs,
                                   dot: .running))
                continue
            }
            // 没真结束的（断线时那一轮、拉回来时还在跑的）：状态不明，两组都不进。
            guard ended else { continue }
            // 步骤页里没东西可看的（没调工具、没派子助手）不列。
            let tools = max(rec?.totalTools ?? 0, ref?.tools ?? 0)
            guard tools > 0 || !members.isEmpty else { continue }
            // 结束时刻：`TurnRef.end` 是这一轮结束那一下记的（准）；记录里拉回来的那份 `endedAt` 是拉到的时刻，只兜底。
            let end = ref?.end ?? rec?.endedAt
            let dot: CCStepsTabs.Dot = rec.map { CCStepsTabs.mainDot(status: $0.status, live: false) } ?? .done
            recent.append((Row(log: log, title: title, start: start, end: end, live: false, subsRunning: 0, dot: dot),
                           end ?? start ?? .distantPast))
        }

        out.running = running.enumerated()
            .sorted { a, b in
                let ka = a.element.start ?? .distantPast, kb = b.element.start ?? .distantPast
                return ka != kb ? ka > kb : a.offset < b.offset
            }
            .map(\.element)
        out.recent = recent.enumerated()
            .sorted { a, b in a.element.key != b.element.key ? a.element.key > b.element.key : a.offset < b.offset }
            .prefix(recentLimit)
            .map(\.element.row)
        out.unattributed = subsNow.subtracting(claimed).count
        return out
    }

    // MARK: - 字

    /// 在跑那一行的第二行：「主助手在跑 · 2 个子助手在跑」「3 个子助手在跑」。
    static func statusText(_ r: Row) -> String {
        if r.live { return r.subsRunning > 0 ? "主助手在跑 · \(r.subsRunning) 个子助手在跑" : "主助手在跑" }
        if r.subsRunning > 0 { return "\(r.subsRunning) 个子助手在跑" }
        return "已完成"
    }

    /// 时间那一段：在跑「21:51 开始 · 已跑 3分12秒」；完成「21:51 开始 · 完成于 22:05」。跨天按 `CCTurnTitle.startText`
    /// （「昨天 21:51」「12-13 21:51」）。
    static func timeText(_ r: Row, now: Date, calendar: Calendar = .current) -> String {
        var p: [String] = []
        if let s = r.start { p.append(CCTurnTitle.startText(s, now: now, calendar: calendar) + " 开始") }
        if r.running {
            if let s = r.start { p.append("已跑 " + CCTurnSteps.durationText(now.timeIntervalSince(s))) }
        } else if let e = r.end {
            p.append("完成于 " + CCTurnTitle.startText(e, now: now, calendar: calendar))
        }
        return p.joined(separator: " · ")
    }

    /// 按钮读屏：「在跑的任务，3 个」；没有在跑的「在跑的任务，没有」。
    static func buttonA11y(_ n: Int) -> String { n > 0 ? "在跑的任务，\(n) 个" : "在跑的任务，没有" }

    /// 行读屏：「装 App，主助手在跑，21:51 开始 · 已跑 3分12秒」。
    static func rowA11y(_ r: Row, now: Date, calendar: Calendar = .current) -> String {
        [r.title, statusText(r), timeText(r, now: now, calendar: calendar)].filter { !$0.isEmpty }.joined(separator: "，")
    }

    /// 按钮角标上的字：超过 9 写「9+」（跟回复下面的角标一样）。
    static func countText(_ n: Int) -> String { n > 9 ? "9+" : String(n) }

    /// 「最近完成」默认收起吗：在跑的超过 5 条时收起。
    static func recentCollapsed(running: Int) -> Bool { running > collapseRecentAbove }

    /// 列表底下那句：有子助手不知道是哪一轮派的。
    static func unattributedText(_ n: Int) -> String? {
        n > 0 ? "另有 \(n) 个子助手在跑，本机没有派它的那一轮的记录" : nil
    }

    static let emptyText = "没有在跑的任务"
}
