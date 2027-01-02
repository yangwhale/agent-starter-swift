import SwiftUI
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// 子 agent 跑了多久：快照里的 `sec` ＋ 快照之后过去的秒数（还在当前快照里、而且在跑才往上走 ——
/// 后台子 agent 在派它那一轮结束后照样走；它不在当前快照里了就停在最后知道的数，不瞎走）。
struct CCJobElapsed: View {
    let status: CCBotStatus
    let job: CCBotStatus.Job
    let color: Color
    let font: Font
    @Environment(\.ccRendering) private var rendering

    private var ticking: Bool {
        job.st == "running" && status.snap?.tasks.contains { $0.tu == job.tu && $0.st == "running" } == true
    }

    var body: some View {
        if ticking, let at = status.snapAt {
            TimelineView(.periodic(from: at, by: rendering ? 1 : 3600)) { ctx in
                Text(verbatim: CCTurnSteps.durationText(job.sec + max(0, max(ctx.date, Date.now).timeIntervalSince(at))))
                    .font(font).foregroundStyle(color)
            }
        } else {
            Text(verbatim: CCTurnSteps.durationText(job.sec)).font(font).foregroundStyle(color)
        }
    }
}

/// 一个 agent 的终端：步骤列表（滚动、跟随、「↓ N 条新步骤」、展开折叠）。每个 tab 一块，状态各管各的。
struct CCStepsTerminal: View {
    let slot: CCRoomSlot
    let log: String
    /// 谁的步骤（空 ＝ 主助手）
    let sub: String
    let isLive: Bool
    let waiting: String
    /// 子 agent 钥匙 → tab 编号（「1」「1.1」）
    let labels: [String: String]
    /// 终端里子助手那行末尾的 ›：切到它的 tab
    let onSelect: (String) -> Void

    @Environment(\.ccRendering) private var rendering
    @State private var epoch = Date.now
    @State private var expanded: Set<Int> = []
    @State private var following = true
    @State private var userScrolling = false
    @State private var unread = 0
    /// 终端那块量出来的宽度（算一行放几格、长结果折不折）
    @State private var termWidth: CGFloat = 0

    private var status: CCBotStatus { slot.botStatus }
    private var record: CCTurnSteps.Record? { status.records[log] }
    private var job: CCBotStatus.Job? { sub.isEmpty ? nil : status.jobsByTu[sub] }
    private var inset: CGFloat { CCStepsPage.inset }

    /// 这一块还在长：主助手看这一轮在不在跑；子助手看它自己（后台子 agent 在那一轮结束后也会接着长）。
    private var running: Bool {
        if sub.isEmpty { return isLive }
        let bg = record?.spawn(sub)?.bg == true || job?.bg == true
        return CCStepsTabs.dot(st: job?.st, bg: bg, turnOver: !isLive) == .running
            && (isLive || status.snap?.tasks.contains { $0.tu == sub && $0.st == "running" } == true)
    }

    private var items: [CCTurnSteps.Item] { record?.items(for: sub) ?? [] }

    var body: some View {
        let items = items
        if items.isEmpty {
            emptyState
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            stepsList(items)
        }
    }

    /// 没有步骤时：系统的空状态（拉取中是系统转圈）。
    @ViewBuilder
    private var emptyState: some View {
        if status.fetching.contains(log) {
            ProgressView { Text(verbatim: "正在从服务端拉这一轮的步骤…") }
                .controlSize(.small)
                .foregroundStyle(CCStepsLook.secondary)
        } else {
            let e = emptyInfo
            ContentUnavailableView {
                Label { Text(verbatim: e.title) } icon: { Image(systemName: e.icon) }
            } description: {
                if !e.desc.isEmpty { Text(verbatim: e.desc) }
            }
        }
    }

    private var emptyInfo: (title: String, icon: String, desc: String) {
        if status.fetchFailed.contains(log) {
            return ("没有步骤记录", "tray", "服务端没有这一轮的记录（可能已重启或日志已清理）")
        }
        if running { return ("还没有步骤", "hourglass", "等它动起来…") }
        return (sub.isEmpty ? "这一轮没有步骤" : "这个子助手没有步骤", "list.bullet", "")
    }

    /// 步骤列表：一块终端窗口（12-14 晚，Chris：「跟我平时在终端里看 Claude Code 的输出一样」）。
    /// 行的写法 / 符号 / 节拍见 `CCTermLines`（每条都注了 CLI 包里的出处），配色见 `CCTermLook`。
    private func stepsList(_ items: [CCTurnSteps.Item]) -> some View {
        let entries = CCTermLines.entries(items, spawned: Set((record?.spawns ?? []).map(\.sub)))
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: CCTermLook.gap) {
                    ForEach(entries) { e in
                        entryView(e).id(e.id)
                    }
                    if running { spinnerRow }
                }
                .font(CCTermLook.font)
                .foregroundStyle(CCTermLook.text)
                .lineSpacing(CCTermLook.lineSpacing)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CCTermLook.bg))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(CCTermLook.border, lineWidth: 0.5))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { termWidth = $0 }
                .padding(.horizontal, inset)
                .padding(.bottom, 12)
                Color.clear.frame(height: 1).id(Self.bottomID)
            }
            // 往上翻（离底部超过约 1/4 屏）就停止跟随；自己滑回底部恢复。
            // 只在**人在滚**的时候允许关跟随 —— 新步骤把内容撑长的那一下也会让「离底部」变远，
            // 那不是人往上翻，不能因此停跟随。
            .onScrollPhaseChange { _, phase in
                userScrolling = phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.containerSize.height >= g.contentSize.height - max(40, g.containerSize.height / 4)
            } action: { _, near in
                if near {
                    following = true
                    unread = 0
                } else if userScrolling {
                    following = false
                }
            }
            // 结果并进了它的工具那一项，所以「跟到底」看原始行数（结果来了也要往下跟），「N 条新步骤」看终端里多了几项。
            // 藏着的 tab 也照样跟（它还在视图树里），切回来时正停在底部。
            .onChange(of: items.count) { _, _ in
                if following { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .onChange(of: entries.count) { old, new in
                if !following, new > old { unread += new - old }
            }
            .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .overlay(alignment: .bottom) {
                if unread > 0 {
                    // 终端里的提示：深色胶囊、等宽字，跟终端窗口一家
                    Button {
                        following = true
                        unread = 0
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                    } label: {
                        Text(verbatim: "↓ \(unread) 条新步骤")
                            .font(CCTermLook.font)
                            .foregroundStyle(CCTermLook.text)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(CCTermLook.pill))
                            .overlay(Capsule().strokeBorder(CCTermLook.pillBorder, lineWidth: 0.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 20)
                    .transition(.opacity)
                }
            }
        }
    }

    private static let bottomID = "cc-steps-bottom"

    /// 终端里一行能放几格（量出来的宽度 ÷ 一格宽）。还没量到给 0（折叠只按换行符数）。
    private var termColumns: Int {
        guard termWidth > 24 else { return 0 }
        return Int(((termWidth - 24) / CCTermLook.advance).rounded(.down))
    }

    @ViewBuilder
    private func entryView(_ e: CCTermLines.Entry) -> some View {
        switch e {
        case let .tool(row, name, args, note, state, result):
            // 点一下原地展开完整命令和结果（`cc.turn.step.detail`，12-15），再点收起；没展开时照旧是 CLI 那种截断显示。
            let open = status.stepDetails.isOpen(log: log, n: row.idx)
            VStack(alignment: .leading, spacing: 0) {
                dotRow(color: CCTermLook.dotColor(state), blink: state == .pending && running) {
                    toolHead(name: name, args: args, note: note)
                }
                if open {
                    detailBlock(n: row.idx)
                } else if let result {
                    resultRow(result)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { status.toggleStepDetail(log: log, n: row.idx, r: result?.idx) }
            // 展开着、手上那份还是「没结果」，工具跑完了 ⇒ 重拉一次补上结果
            .onChange(of: result?.idx) { _, _ in
                if CCStepDetail.needsRefresh(status.stepDetails, log: log, n: row.idx, hasResult: result != nil) {
                    Task { await status.fetchStepDetail(log: log, n: row.idx, r: result?.idx) }
                }
            }
            .contextMenu { copyMenu(row.text, result: result?.text, detail: status.stepDetails.detail(log: log, n: row.idx)) }
        case let .say(row, text):
            let f: (shown: String, hidden: Int) = expanded.contains(row.idx)
                ? (text, 0) : CCTermLines.fold(text, columns: termColumns - 2, keep: 6)
            dotRow(color: CCTermLook.text, blink: false) {
                VStack(alignment: .leading, spacing: 0) {
                    inlineText(f.shown)
                    if f.hidden > 0 { Text(verbatim: CCTermLines.moreLines(f.hidden)).foregroundStyle(CCTermLook.dim) }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if f.hidden > 0 || expanded.contains(row.idx) { toggle(row.idx) } }
            // 复制拼好的整段（相邻几行说的话在 `CCTermLines.entries` 里拼成了一块，`row` 只是第一行）
            .contextMenu { copyMenu("💬 " + text, result: nil) }
        case let .card(s):
            card(s)
        case let .orphan(r):
            // 配不上工具的结果：点开也能拿完整结果（服务端按 tool_use id 还能找回它的命令）
            Group {
                if status.stepDetails.isOpen(log: log, n: r.idx) {
                    detailBlock(n: r.idx)
                } else {
                    resultRow(r)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { status.toggleStepDetail(log: log, n: r.idx, r: nil) }
            .contextMenu { copyMenu(r.text, result: nil, detail: status.stepDetails.detail(log: log, n: r.idx)) }
        case let .omitted(_, n):
            // CLI 里系统提示那种灰字（「✻ Conversation compacted」同款：`✻ ` ＋ dimColor）
            Text(verbatim: "✻ 中间 \(n) 行没存下来").foregroundStyle(CCTermLook.dim)
        case let .other(row):
            Text(verbatim: row.text)
                .contextMenu { copyMenu(row.text, result: nil) }
        }
    }

    // MARK: 展开的一行（完整命令 ＋ 完整结果，12-15）

    /// 展开后的那块：完整命令（等宽、不折行、能横向滑）、`⎿` 完整结果（头 40 ＋ 尾 20 行，中间服务端写了省略行）；
    /// 还没拿到时「加载中…」，拉不到写原因；只剩截断版时底下一行黄字说明（服务端的 `note`）。
    @ViewBuilder
    private func detailBlock(n: Int) -> some View {
        let book = status.stepDetails
        if let d = book.detail(log: log, n: n) {
            VStack(alignment: .leading, spacing: 4) {
                if !d.cmd.isEmpty { codeBox(d.cmd, color: CCTermLook.bright) }
                if d.hasOut {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(verbatim: "⎿")
                            .foregroundStyle(CCTermLook.dim)
                            .frame(width: CCTermLook.advance * 3, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            let sum = CCStepDetail.outSummary(d)
                            if !sum.isEmpty { Text(verbatim: sum).foregroundStyle(CCTermLook.dim) }
                            if d.out.isEmpty {
                                Text(verbatim: "（没有输出）").foregroundStyle(CCTermLook.dim)
                            } else {
                                codeBox(d.out, color: d.err ? CCTermLook.error : CCTermLook.text)
                            }
                        }
                    }
                } else if d.pending {
                    Text(verbatim: "⎿  还没有结果…").foregroundStyle(CCTermLook.dim)
                }
                if !d.full {
                    Text(verbatim: d.note.isEmpty ? "完整内容已不可用，下面是截断版" : d.note)
                        .foregroundStyle(CCTermLook.warning)
                }
            }
            .padding(.leading, CCTermLook.advance * 2)
            .padding(.top, 2)
        } else if let why = book.failure(log: log, n: n) {
            Text(verbatim: CCStepDetail.failureText(why))
                .foregroundStyle(CCTermLook.error)
                .padding(.leading, CCTermLook.advance * 2)
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini).tint(CCTermLook.dim)
                Text(verbatim: "加载中…").foregroundStyle(CCTermLook.dim)
            }
            .padding(.leading, CCTermLook.advance * 2)
        }
    }

    /// 一块等宽字：不折行，长了横向滑（终端里看命令和输出就是这样，折行会把缩进和对齐打乱）。
    private func codeBox(_ s: String, color: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(verbatim: s)
                .foregroundStyle(color)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
        }
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CCTermLook.pill))
    }

    private func toggle(_ idx: Int) {
        if expanded.contains(idx) { expanded.remove(idx) } else { expanded.insert(idx) }
    }

    /// `⏺ 内容`：圆点占两格（CLI `minWidth:2`），内容折行时跟内容第一个字对齐（不回到圆点底下）。
    private func dotRow<C: View>(color: Color, blink: Bool, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            CCTermDot(color: color, blink: blink)
                .frame(width: CCTermLook.advance * 2, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 说的话：`代码` 柔蓝、**粗体** 亮白，标记本身不画（CLI 的 markdown 渲染；拆法见 `CCTermLines.spans`）。
    private func inlineText(_ s: String) -> Text {
        var out = AttributedString()
        for sp in CCTermLines.spans(s) {
            var a = AttributedString(sp.text)
            switch sp.kind {
            case .plain:
                a.foregroundColor = CCTermLook.text
            case .code:
                a.foregroundColor = CCTermLook.code
            case .bold:
                a.font = CCTermLook.bold
                a.foregroundColor = CCTermLook.bright
            }
            out += a
        }
        return Text(out)
    }

    /// `Bash(ls -la)`：名字粗体（亮白）、括号和参数常规，括号后面的说明（Update 的「(3→5 行)」）灰字。没参数就不带括号（CLI 同）。
    private func toolHead(name: String, args: String, note: String) -> Text {
        var a = AttributedString(name)
        a.font = CCTermLook.bold
        a.foregroundColor = CCTermLook.bright
        if !args.isEmpty {
            var b = AttributedString("(" + args + ")")
            b.font = CCTermLook.font
            b.foregroundColor = CCTermLook.text
            a += b
        }
        if !note.isEmpty {
            var c = AttributedString(" " + note)
            c.font = CCTermLook.font
            c.foregroundColor = CCTermLook.dim
            a += c
        }
        return Text(a)
    }

    /// `  ⎿  结果`：⎿ 那截灰、占五格；结果正文常规色（CLI `UE`：只有出错红、警告黄，平常不上色），出错红；
    /// 超过 3 行折成「… +N lines」（灰），点一下展开。
    private func resultRow(_ r: CCTermLines.Result) -> some View {
        // 摘要行是结果的第一行原文，可能带 ANSI 颜色码（`ls --color`、pytest）—— 剥掉再画
        let text = CCStepDetail.stripANSI(r.text)
        let f: (shown: String, hidden: Int) = expanded.contains(r.idx)
            ? (text, 0) : CCTermLines.fold(text, columns: termColumns - 5)
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: "  ⎿")
                .foregroundStyle(CCTermLook.dim)
                .frame(width: CCTermLook.advance * 5, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: f.shown)
                    .foregroundStyle(r.error ? CCTermLook.error : CCTermLook.text)
                if f.hidden > 0 {
                    Text(verbatim: CCTermLines.moreLines(f.hidden)).foregroundStyle(CCTermLook.dim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 还在跑时最底下那行：CLI 的转圈（`✻ 思考中…`，字和符号都是 "claude" 那个橘色）＋灰字耗时。
    /// 主助手看这一轮的 `act` 和开始时刻；子助手看它自己的 `act` 和快照里的 `sec`。
    private var spinnerRow: some View {
        let act: String = {
            if sub.isEmpty { return CCTurnSteps.statusText(status: "", on: true, wait: waiting, act: status.snap?.act ?? "") }
            if let a = job?.act, !a.isEmpty { return a }
            return "在跑"
        }()
        let since: Date? = sub.isEmpty ? status.busySince
            : (job.flatMap { j in status.snapAt.map { $0.addingTimeInterval(-j.sec) } })
        return TimelineView(.periodic(from: epoch, by: rendering ? CCTermLines.spinnerInterval : 3600)) { ctx in
            let now = max(ctx.date, Date.now)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(verbatim: CCTermLines.spinnerFrame(at: now.timeIntervalSince(epoch)))
                    .foregroundStyle(CCTermLook.claude)
                    .frame(width: CCTermLook.advance * 2, alignment: .leading)
                Text(verbatim: act + "…").foregroundStyle(CCTermLook.claude).lineLimit(1)
                if let since {
                    Text(verbatim: " (" + CCTurnSteps.durationText(now.timeIntervalSince(since)) + ")")
                        .foregroundStyle(CCTermLook.dim)
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private func copyMenu(_ line: String, result: String?, detail: CCStepDetail.Detail? = nil) -> some View {
        if let detail, !detail.cmd.isEmpty {
            Button { CCStepsLook.copy(detail.cmd) } label: {
                Label { Text(verbatim: "复制完整命令") } icon: { Image(systemName: "terminal.fill") }
            }
        }
        if let detail, !detail.out.isEmpty {
            Button { CCStepsLook.copy(detail.out) } label: {
                Label { Text(verbatim: "复制完整结果") } icon: { Image(systemName: "doc.plaintext") }
            }
        }
        Button { CCStepsLook.copy(line) } label: { Label { Text(verbatim: "复制这行") } icon: { Image(systemName: "doc.on.doc") } }
        if case let .tool(_, name, body) = CCTurnSteps.kind(line), let q = CCTurnSteps.quoted(body) {
            Button { CCStepsLook.copy(q) } label: {
                Label { Text(verbatim: name == "Bash" ? "复制命令" : "复制路径") } icon: { Image(systemName: "terminal") }
            }
        }
        if let result, !result.isEmpty {
            Button { CCStepsLook.copy(result) } label: {
                Label { Text(verbatim: "复制结果") } icon: { Image(systemName: "text.alignleft") }
            }
        }
    }

    // MARK: 子 agent 一行（终端里：`⏺ Agent(描述)` ＋ `  ⎿  子助手 1 · 5 步 · 12秒 · 最新一步  ›`）

    /// 点这两行（含末尾的 ›）切到它的 tab，不推页面（12-15）。
    private func card(_ s: CCTurnSteps.Spawn) -> some View {
        let job = status.jobsByTu[s.sub]
        let bg = s.bg || job?.bg == true
        let badge = CCTurnSteps.taskBadge(st: job?.st, bg: bg, turnOver: !isLive)
        let n = CCStepsTabs.steps(jobN: job?.n, counted: record?.toolCount(sub: s.sub) ?? 0)
        let done = ["completed", "failed", "waiting"].contains(job?.st ?? "")
        let kind = (job?.kind.isEmpty == false ? job?.kind : s.kind) ?? ""
        let label = labels[s.sub] ?? ""
        let name = label.isEmpty ? "子助手" : "子助手 \(label)"
        let title: String = {
            if !s.desc.isEmpty { return s.desc }
            if let w = job?.what, !w.isEmpty { return w }
            return CCStepsTabs.unnamed
        }()
        let tail: String = {
            if done, let sum = job?.sum, !sum.isEmpty { return sum }
            return record?.lastLine(sub: s.sub) ?? job?.last ?? (job?.act ?? "")
        }()
        return Button {
            onSelect(s.sub)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                dotRow(color: CCTermLook.badgeColor(badge.symbol), blink: badge.symbol == "●" && rendering && (isLive || inSnapRunning(s.sub))) {
                    toolHead(name: CCTermLines.agentName(kind: kind), args: title, note: bg ? "· 后台" : "")
                }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(verbatim: "  ⎿")
                        .foregroundStyle(CCTermLook.dim)
                        .frame(width: CCTermLook.advance * 5, alignment: .leading)
                    Text(verbatim: "\(name) · \(badge.text) · \(n) 步")
                        .foregroundStyle(CCTermLook.dim)
                        .fixedSize()
                    if let job {
                        Text(verbatim: " · ").foregroundStyle(CCTermLook.dim).fixedSize()
                        CCJobElapsed(status: status, job: job, color: CCTermLook.dim, font: CCTermLook.font)
                            .fixedSize()
                    }
                    if !tail.isEmpty {
                        Text(verbatim: " · " + CCTurnSteps.sayText(tail))
                            .foregroundStyle(CCTermLook.dim)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 6)
                    Text(verbatim: "›").foregroundStyle(CCTermLook.dim)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: "切到\(name)的 tab · " + badge.text))
    }

    private func inSnapRunning(_ s: String) -> Bool {
        status.snap?.tasks.contains { $0.tu == s && $0.st == "running" } == true
    }
}

/// 终端窗口的配色和字。
///
/// 12-15 第二版（Chris：「terminal 的字对比度太高，刺眼。你看看人家 Claude Code 的配色就不那么刺眼。
/// 字体是不是跟别人不一样？感觉不够圆润」）。第一版把 CLI 深色主题的 `text: rgb(255,255,255)` 直接当正文色 ——
/// 但 CLI 画正文时**不传颜色**，用的是终端自己的前景色；只有加粗标题才亮到接近纯白。所以这一版：
///
/// | 用途 | 旧 | 新 | 出处 |
/// |---|---|---|---|
/// | 底 | #1E1E1E 中性黑 | #1B1E24 偏蓝深灰 | Chris 终端截图取色 #15181D，放在浅色页上略提亮 |
/// | 正文 | #FFFFFF | #DCDFE3 | 截图取色（正文中文笔画中位） |
/// | 工具名 / 粗体 | #FFFFFF bold | #F3F5F8 semibold | 截图里粗体是纯白；压一点、字重降一档，不再「又粗又硬」 |
/// | `代码` / 路径 | （无） | #B5D4F0 | 截图取色；CLI 深色主题原值 `permission: rgb(177,185,249)`，终端上画出来偏这个色 |
/// | 成功 | #4EBA65 | #83CC95 | 截图取色（✔ 行）；CLI 原值 `success: rgb(78,186,101)` |
/// | 出错 | #FF6B80 | #F08C98 | 截图里没有红，按「同一亮度的柔红」从 CLI `error: rgb(255,107,128)` 推的 |
/// | 中断 | #FFC107 | #E8C27C | 同上，从 CLI `warning: rgb(255,193,7)` 压饱和度推的 |
/// | 转圈 | #D77757 | #E38A73 | CLI `claude: rgb(215,119,87)`；截图里 logo 画出来 #E38384，取两者之间 |
/// | 次要 | 白 50% | #96989D | 截图取色（「Ran 4 shell commands」）；CLI 原值 `inactive: rgb(153,153,153)` |
///
/// 字：拉丁字母仍是 SF Mono（系统等宽，常规字重）；中文**显式回落到苹方 PingFang SC 常规体**
/// （系统字体自带的回落在不同系统 / 语言设置下不一定是苹方），粗体配苹方中粗（Semibold）不配 Bold。
/// 行距放宽 3 pt。深浅色模式都用这一套（终端窗口本来就不跟浅色界面走）。
enum CCTermLook {
    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r / 255, green: g / 255, blue: b / 255)
    }

    static let bg = rgb(27, 30, 36)
    /// 浅一点的描边：深色模式下页底也是深的，靠它分出终端那块
    static let border = Color.white.opacity(0.07)
    static let text = rgb(220, 223, 227)
    /// 工具名、**粗体**
    static let bright = rgb(243, 245, 248)
    /// `代码`、路径
    static let code = rgb(181, 212, 240)
    static let success = rgb(131, 204, 149)
    static let error = rgb(240, 140, 152)
    static let warning = rgb(232, 194, 124)
    /// 在等人点名：跟浅色页上那个紫同一家，深底上提亮
    static let waiting = Color(red: 179 / 255, green: 157 / 255, blue: 219 / 255)
    static let claude = rgb(227, 138, 115)
    static let dim = rgb(150, 152, 157)
    /// 「↓ N 条新步骤」那颗胶囊
    static let pill = rgb(42, 46, 54)
    static let pillBorder = Color.white.opacity(0.12)

    #if os(macOS)
        static let size: CGFloat = 12
    #else
        static let size: CGFloat = 12.5
    #endif
    /// 行距（在字体自带行高上再加）
    static let lineSpacing: CGFloat = 3
    /// SF Mono ＋ 苹方
    static let font = termFont(bold: false)
    static let bold = termFont(bold: true)

    /// SF Mono 打底，中文走苹方（cascade list：SF Mono 没有的字先找苹方）。
    private static func termFont(bold: Bool) -> Font {
        let cjk = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        #if os(macOS)
            let base = NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
            let d = base.fontDescriptor.addingAttributes([.cascadeList: [NSFontDescriptor(name: cjk, size: size)]])
            return Font((NSFont(descriptor: d, size: size) ?? base) as CTFont)
        #else
            let base = UIFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
            let d = base.fontDescriptor.addingAttributes([.cascadeList: [UIFontDescriptor(name: cjk, size: size)]])
            return Font(UIFont(descriptor: d, size: size) as CTFont)
        #endif
    }
    /// 一格多宽（等宽字一个半角字的宽度），算「一行放几格」用。
    static let advance: CGFloat = {
        #if os(macOS)
            let f = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        #else
            let f = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        #endif
        return max(1, ("0" as NSString).size(withAttributes: [.font: f]).width)
    }()
    /// 项与项之间的空：CLI 每条消息前空一整行（`marginTop:1`）；手机上一整行太松，取大半行。
    static let gap: CGFloat = 9

    /// 圆点：CLI 在 macOS 上用 ⏺（别的系统 ●）。带 U+FE0E 强制文字样式 —— ⏺ 也是个 emoji，不加在 iOS 上可能画成彩色按钮。
    static let dot = "\u{23FA}\u{FE0E}"

    static func dotColor(_ s: CCTermLines.State) -> Color {
        switch s {
        case .pending: dim
        case .ok: success
        case .failed: error
        }
    }

    /// 子 agent 状态（`CCTurnSteps.taskBadge` 那个符号）→ 圆点颜色。
    static func badgeColor(_ symbol: String) -> Color {
        switch symbol {
        case "✓": success
        case "✕": error
        case "⏸": warning
        case "◌": waiting
        default: dim
        }
    }
}

/// 圆点：有颜色就上色；还没结果、这一轮还在跑时每 600 ms 在 ⏺ 和空白之间切（CLI ToolUseLoader）。
struct CCTermDot: View {
    let color: Color
    let blink: Bool
    @Environment(\.ccRendering) private var rendering

    var body: some View {
        if blink {
            TimelineView(.periodic(from: .now, by: rendering ? CCTermLines.blinkInterval : 3600)) { ctx in
                Text(verbatim: CCTermLines.dotLit(at: ctx.date.timeIntervalSinceReferenceDate) ? CCTermLook.dot : " ")
                    .foregroundStyle(color)
            }
        } else {
            Text(verbatim: CCTermLook.dot).foregroundStyle(color)
        }
    }
}
