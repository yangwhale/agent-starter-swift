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

    /// 一轮的全部 tab。没有子 agent ⇒ 空数组（不画 tab 栏）。
    ///
    /// - `record`：这一轮的步骤（卡片顺序、`par`、派活位置都从它来）
    /// - `whatOf`：描述为空时从快照的 `Job.what` 补（按钥匙查）
    static func tabs(_ record: CCTurnSteps.Record?, whatOf: (String) -> String? = { _ in nil }) -> [Tab] {
        guard let record else { return [] }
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
        case running, done, failed, paused, unknown
    }

    /// 子 agent 的状态点：跟卡片上那个符号（`CCTurnSteps.taskBadge`）同一套规则。
    static func dot(st: String?, bg: Bool, turnOver: Bool) -> Dot {
        switch CCTurnSteps.taskBadge(st: st, bg: bg, turnOver: turnOver).symbol {
        case "●": .running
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
        var running = 0, done = 0, failed = 0, paused = 0, unknown = 0
        var total: Int { running + done + failed + paused + unknown }
    }

    static func tally(_ dots: [Dot]) -> Tally {
        var t = Tally()
        for d in dots {
            switch d {
            case .running: t.running += 1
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
        var parts = ["\(t.total) 个\(noun)", "\(t.running) 在跑", "\(t.done) 完成"]
        if t.failed > 0 { parts.append("\(t.failed) 出错") }
        if t.paused > 0 { parts.append("\(t.paused) 中断") }
        if t.unknown > 0 { parts.append("\(t.unknown) 状态不明") }
        return parts.joined(separator: " · ")
    }
}
