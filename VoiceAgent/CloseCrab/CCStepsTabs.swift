import Foundation

/// 步骤详情页顶上那排 tab（2026-12-15，Chris：「点了以后不应该进入下一级，而是保持在原窗口。这里应该是一排 tab：
/// 第一个是主 Agent，后面是子助手一、二、三……每次点击只切换 tab，不要再往里进一级」）。
///
/// 原来是分层导航：点子助手胶囊、或者终端里子助手那行末尾的 ›，推一层新页面；孙助手再推一层。
/// 现在一轮里所有 agent 展平成一排 tab，点哪个下面的终端就换成谁的步骤，不推页面、没有返回这一层。
///
/// **只依赖 Foundation，离线可测**（`Tests/CCStepsTabsTests.swift`）。画法在 `CCStepsView.swift` 的 `CCStepsPage.tabBar`。
///
/// - 第一个 tab 永远是「主助手」（`sub` 空）。
/// - 子助手按主助手页上卡片的顺序编号 1、2、3；子助手派的孙助手编「1.1」「1.2」，再往下「1.1.1」……
///   编号表示**属于谁**，tab 的**排列**按出现的先后（派活那一行在这一轮的序号）往后排 ——
///   新派出的永远加在最后，不会插到中间把正看着的 tab 挤走。
/// - 一轮里没有子 agent ⇒ 没有 tab（不画 tab 栏，跟原来一样）。
/// - 父亲对不上的（`par` 指向一个不认识的钥匙）当作主助手派的，接着往后编号，不丢。
nonisolated enum CCStepsTabs {
    struct Tab: Equatable, Identifiable, Sendable {
        /// 谁的步骤：空 ＝ 主助手，否则是子 agent 的短钥匙（`Spawn.sub` ＝ `Job.tu`）
        var sub: String
        /// 「1」「2」「1.1」；主助手为空
        var label: String
        /// 派活时那句描述；主助手是「主助手」
        var title: String
        /// 0 ＝ 主助手，1 ＝ 子助手，2 ＝ 孙助手 …
        var depth: Int
        var id: String { sub.isEmpty ? "main" : sub }

        /// tab 上的字：「主助手」「1 甲：看系统状态」「1.1 查日志」。太长由界面截断。
        var text: String { label.isEmpty ? title : label + " " + title }
    }

    static let mainTitle = "主助手"
    /// 描述为空时的兜底（上一轮派出的后台子 agent 在这一轮冒出来、谁派的不知道）
    static let unnamed = "子助手"

    /// 快照里这一轮子助手的后代（孙助手、曾孙助手……），记录里还没有的：父亲是这一轮的子助手
    /// （可能是一轮结束后后台子助手才派的，实时包还没到）。后台命令（`sub == false`）不算。
    static func descendants(of record: CCTurnSteps.Record, snapTasks: [SnapTask]?) -> [CCTurnSteps.Spawn] {
        var mine = Set(record.spawns.map(\.sub).filter { !$0.isEmpty })
        guard !mine.isEmpty, let tasks = snapTasks else { return [] }
        var out: [CCTurnSteps.Spawn] = []
        var grew = true
        while grew {
            grew = false
            for t in tasks where t.sub && !t.tu.isEmpty && !t.par.isEmpty && mine.contains(t.par) && !mine.contains(t.tu) {
                mine.insert(t.tu)
                out.append(CCTurnSteps.Spawn(sub: t.tu, par: t.par))
                grew = true
            }
        }
        return out
    }

    /// 这一轮有哪些子助手（含孙助手）。**角标和步骤页（tab、「N 个子助手」）用的是同一份**（就是 tab 去掉主助手）——
    /// 2026-12-14 16:13：角标 1、步骤页 2，两边各算各的。
    static func members(_ record: CCTurnSteps.Record?, snapTasks: [SnapTask]?) -> [String] {
        tabs(record, snapTasks: snapTasks).dropFirst().map(\.sub)
    }

    /// 一轮的全部 tab。没有子 agent ⇒ 空数组（不画 tab 栏）。
    ///
    /// - `record`：这一轮的步骤（卡片顺序、`par`、派活位置都从它来）。只认它的 `spawns`（服务端记的归属：
    ///   派它的那一轮，或者 SendMessage 恢复它的那一轮）；有步骤但没派过的不出 tab（见 `Record.items`）
    /// - `whatOf`：描述为空时从快照的 `Job.what` 补（按钥匙查）
    /// - `snapTasks`：此刻的快照。这一轮子助手的后代记录里还没有的，按快照的 `par` 补上（`descendants`）
    static func tabs(_ record: CCTurnSteps.Record?, whatOf: (String) -> String? = { _ in nil },
                     snapTasks: [SnapTask]? = nil) -> [Tab] {
        guard var record else { return [] }
        record.mergeSpawns(descendants(of: record, snapTasks: snapTasks))
        var out: [Tab] = []
        var seen = Set<String>()
        // 第一次出现的位置：派活那一行的序号；没有就看它自己的第一行；都没有排最后（按派出先后）。
        var firstRow: [String: Int] = [:]
        for r in record.rows where !r.sub.isEmpty && firstRow[r.sub] == nil { firstRow[r.sub] = r.idx }
        var order: [(tab: Tab, key: Int, seq: Int)] = []

        func title(_ s: CCTurnSteps.Spawn) -> String {
            if !s.desc.isEmpty { return s.desc }
            if let w = whatOf(s.sub), !w.isEmpty { return w }
            return unnamed
        }
        func walk(_ s: CCTurnSteps.Spawn, label: String, depth: Int) {
            guard !s.sub.isEmpty, seen.insert(s.sub).inserted else { return }
            let t = Tab(sub: s.sub, label: label, title: title(s), depth: depth)
            order.append((t, s.at ?? firstRow[s.sub] ?? Int.max, order.count))
            for (i, c) in record.children(of: s.sub).enumerated() {
                walk(c, label: label + "." + String(i + 1), depth: depth + 1)
            }
        }
        let top = record.children(of: "")
        for (i, s) in top.enumerated() { walk(s, label: String(i + 1), depth: 1) }
        // 父亲对不上的（父亲的钥匙不在这一轮里）：当主助手派的接着编号。
        var next = top.count
        for s in record.spawns where !seen.contains(s.sub) && !s.sub.isEmpty {
            if !s.par.isEmpty, record.spawn(s.par) != nil { continue }   // 父亲在，只是还没走到（成环）—— 下面兜
            next += 1
            walk(s, label: String(next), depth: 1)
        }
        // 成环的（a 的父亲是 b、b 的父亲是 a）谁也走不到：也补上，不丢步骤。
        for s in record.spawns where !seen.contains(s.sub) && !s.sub.isEmpty {
            next += 1
            walk(s, label: String(next), depth: 1)
        }
        guard !order.isEmpty else { return [] }
        out.append(Tab(sub: "", label: "", title: mainTitle, depth: 0))
        out += order.sorted { ($0.key, $0.seq) < ($1.key, $1.seq) }.map(\.tab)
        return out
    }

    /// 选中的那个还在不在：不在了（换了一轮、数据重拉后没了）回到主助手。
    static func resolve(_ selected: String, in tabs: [Tab]) -> String {
        tabs.contains { $0.sub == selected } ? selected : ""
    }

    // MARK: - 状态点

    enum Dot: Equatable, Sendable {
        case running, waiting, done, failed, paused, unknown
    }

    /// 子 agent 的状态点：跟卡片上那个符号（`CCTurnSteps.taskBadge`）同一套规则。
    static func dot(st: String?, bg: Bool, turnOver: Bool) -> Dot {
        switch CCTurnSteps.taskBadge(st: st, bg: bg, turnOver: turnOver).symbol {
        case "●": .running
        case "◌": .waiting
        case "✓": .done
        case "✕": .failed
        case "⏸": .paused
        default: .unknown
        }
    }

    /// 主助手的状态点：这一轮在跑 ⇒ 在跑；结束了看结局（出错 / 被打断 / 其余算完成）。
    static func mainDot(status: String, live: Bool) -> Dot {
        if live { return .running }
        switch status {
        case "error": return .failed
        case "interrupted": return .paused
        case "running": return .running
        default: return .done
        }
    }

    /// 子 agent 调了几次工具：快照里的 `n` 和本地数到的行取大的。
    ///
    /// 快照可能是旧的（2026-12-14 晚：服务端在派它那一轮结束后不再更新快照，卡片停在「1 步」，
    /// 而本地早就收到了它后来的步骤）；本地也可能漏收（实时包是不可靠档）。两边谁大信谁。
    static func steps(jobN: Int?, counted: Int) -> Int {
        max(jobN ?? 0, counted)
    }

    /// tab 上的字太长时截断（按显示宽度，中文两格；超了留「…」）。
    ///
    /// 不靠界面的 `lineLimit`：横向滚动区里子视图拿到的建议宽度是「不限」，`frame(maxWidth:)` 截不住。
    static func clip(_ s: String, columns: Int = 24) -> String {
        guard CCTermLines.width(s) > columns else { return s }
        var out = ""
        var w = 0
        for ch in s {
            let cw = CCTermLines.width(ch)
            if w + cw > columns - 1 { break }
            out.append(ch)
            w += cw
        }
        return out + "…"
    }

    // MARK: - 「N 个子助手 · x 在跑 · y 完成」

    /// 每个子 agent（含孙助手）恰好落进一个桶，**几个桶加起来一定等于总数**。
    ///
    /// 2026-12-15 Chris 截图「3 个子助手 · 0 在跑 · 0 完成」：原来在跑只数 `st == "running"`、完成只数
    /// `st == "completed"`，后台子 agent 在一轮结束后被老服务端标成 `unknown`（卡片上画「后台继续中」），
    /// 两个桶都不进；它跑完了快照也不再更新，所以两个数从来不变。现在桶跟状态点同一套规则（`dot`）：
    /// 「后台继续中」算在跑，跑完算完成；出错 / 中断 / 不明各自一桶，为 0 的不写。
    struct Tally: Equatable, Sendable {
        var running = 0, waiting = 0, done = 0, failed = 0, paused = 0, unknown = 0
        var total: Int { running + waiting + done + failed + paused + unknown }
    }

    static func tally(_ dots: [Dot]) -> Tally {
        var t = Tally()
        for d in dots {
            switch d {
            case .running: t.running += 1
            case .waiting: t.waiting += 1
            case .done: t.done += 1
            case .failed: t.failed += 1
            case .paused: t.paused += 1
            case .unknown: t.unknown += 1
            }
        }
        return t
    }

    /// 「3 个子助手 · 2 在跑 · 1 完成」「3 个子助手 · 1 在跑 · 1 完成 · 1 出错」。在跑和完成总写（0 也写），其余为 0 不写。
    static func tallyText(_ dots: [Dot], noun: String = "子助手") -> String {
        let t = tally(dots)
        var parts = ["\(t.total) 个\(noun)", "\(t.running) 在跑"]
        if t.waiting > 0 { parts.append("\(t.waiting) 在等") }
        parts.append("\(t.done) 完成")
        if t.failed > 0 { parts.append("\(t.failed) 出错") }
        if t.paused > 0 { parts.append("\(t.paused) 中断") }
        if t.unknown > 0 { parts.append("\(t.unknown) 状态不明") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 回复气泡上「步骤」图标的角标（2026-12-15）

    /// Chris：「主助手这一轮已经结束了，但它派出去的子助手可能还在跑。至少要能从这个图标上看出它还在工作」。
    ///
    /// 快照里一个任务的最少几格（`CCBotStatus.Job` 在不能离线编的文件里，这里只取要用的）。
    struct SnapTask: Equatable, Sendable {
        var tu: String
        var st: String
        /// 真子 agent（false ＝ 后台命令）
        var sub: Bool = true
        /// 父 agent 的短钥匙（孙 agent 才有）
        var par: String = ""
    }

    struct EntryBadge: Equatable, Sendable {
        /// 这一轮还在跑的子助手（含孙助手）个数
        var running = 0
        /// 出错 / 中断的个数（只看这一轮的子助手）
        var failed = 0
        /// 右上角的静态小红点：全部跑完、有出错 / 中断、而且是点开步骤页看过之后新出的
        var redDot = false

        /// 画蓝底白字的数字角标（＋呼吸）、图标换强调色
        var busy: Bool { running > 0 }
        /// 角标上的字：超过 9 写「9+」
        var countText: String { running > 9 ? "9+" : String(running) }
        static let none = EntryBadge()
    }

    /// 某一轮的角标。**宁可不显示，也不能误显示成「在跑」**：
    ///
    /// - 拿不到这一轮的记录（老一轮、重开过 App）⇒ 什么都不画；
    /// - 主助手这一轮还在跑（`live`）⇒ 什么都不画，聊天页已有「处理中」卡片，不重复；
    /// - 哪些子助手属于这一轮：`members`（跟步骤页的 tab、计数同一份）—— 记录里派出的（`spawns`），
    ///   再加快照里父亲是它们的孙助手（层层往下）。
    ///   **不按快照的 `log` 认**：服务端把上一轮还在跑的后台子 agent 接进新一轮的快照（`tu` 不变），
    ///   按 `log` 认会把它算到新一轮头上；
    /// - 算「在跑」**只认此刻这份快照**（`snapTasks`）里 `st == "running"` 的 ——
    ///   不认 `jobsByTu` 里记着的旧状态，也不认「后台 + unknown ⇒ 后台继续中」那条推断
    ///   （老服务端一轮结束就标 unknown、之后再不更新；bot 重启后任务从快照里消失，旧记录会永远停在 running）。
    ///   没有快照（`nil`：断线 / 还没收到）⇒ 0 个在跑；
    /// - 出错 / 中断看每个子助手最近一次的状态（`lastSt`，即 `jobsByTu[tu].st`）；
    ///   小红点只在全部跑完后、出错数多于上次看过时的个数（`seenFailed`）才出。
    static func entryBadge(record: CCTurnSteps.Record?, live: Bool, snapTasks: [SnapTask]?,
                           lastSt: (String) -> String?, seenFailed: Int = 0) -> EntryBadge {
        guard let record, !live else { return .none }
        // 跟步骤页同一份（`members`）：记录里派出的 ＋ 快照里它们的后代。
        let mine = members(record, snapTasks: snapTasks)
        guard !mine.isEmpty else { return .none }
        // 「在跑」跟输入栏「在跑的任务」列表（`CCActiveTurns`）、sidebar 后台任务 tab 同一条判据（`runningNow`）。
        let running = runningNow(snapTasks)
        var out = EntryBadge()
        for tu in mine {
            if running.contains(tu) {
                out.running += 1
            } else if failedStates.contains(lastSt(tu) ?? "") {
                out.failed += 1
            }
        }
        out.redDot = out.running == 0 && out.failed > seenFailed
        return out
    }

    /// 此刻在跑的任务钥匙：**只认这一份快照里 `st == "running"` 的**（没有快照 ⇒ 空）。
    /// 角标、输入栏「在跑的任务」（`CCActiveTurns`）、sidebar 后台任务 tab（`CCSidebarRules.taskGroups`）都是这一条。
    static func runningNow(_ snapTasks: [SnapTask]?) -> Set<String> {
        Set((snapTasks ?? []).filter { $0.st == "running" && !$0.tu.isEmpty }.map(\.tu))
    }

    /// 这一轮此刻在跑的子助手（含孙助手），按 tab 顺序。不看主助手在不在跑 —— 角标在主助手跑着时不画，
    /// 是 `entryBadge` 自己的事；输入栏的「在跑的任务」列表要的就是这个数（主助手在跑那一轮也要）。
    static func runningMembers(_ record: CCTurnSteps.Record?, snapTasks: [SnapTask]?) -> [String] {
        let running = runningNow(snapTasks)
        guard !running.isEmpty else { return [] }
        return members(record, snapTasks: snapTasks).filter { running.contains($0) }
    }

    /// 算「出错或中断」的状态（跟 `CCTurnSteps.taskBadge` 的 ✕ / ⏸ 同一组）
    static let failedStates: Set<String> = ["failed", "interrupted", "killed", "stopped"]

    /// 读屏：「步骤，2 个子助手还在运行」。不忙时照旧读步数和耗时。
    static func entryA11y(_ b: EntryBadge, idle: String) -> String {
        if b.busy { return "步骤，\(b.running) 个子助手还在运行" }
        if b.redDot { return "步骤，有子助手出错或中断" }
        return idle
    }

    // MARK: 呼吸

    /// 一次呼吸多久（秒）
    static let breathPeriod: Double = 1.5

    /// 角标外那一圈在时刻 `t` 的（缩放, 透明度）：余弦呼吸，缩放 1.0–1.35、透明度 0.35–0.1，幅度克制。
    /// 减少动态效果开着时不调它（界面只画静态角标）。
    static func breath(at t: Double) -> (scale: Double, opacity: Double) {
        let phase = t.truncatingRemainder(dividingBy: breathPeriod) / breathPeriod
        let p = (1 - cos(2 * Double.pi * (phase < 0 ? phase + 1 : phase))) / 2   // 0 → 1 → 0
        return (1.0 + 0.35 * p, 0.35 - 0.25 * p)
    }
}
