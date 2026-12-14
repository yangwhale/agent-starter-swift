import SwiftUI
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

// 步骤详情页（Chris 2026-12-14 批的设计稿「CloseCrab App · 步骤详情页设计」MVP）。
//
// 12-14 下午第二版（Chris：深色代码风抽屉「土」、跟左边微信式浅色聊天页不搭、点开时左边有黑影飘过）：
// 整页改成浅色分组列表的样子，Mac / iPad 改用系统 inspector。
//
// ```
//  ‹  本轮 · 9 步                 ⧉  ✕      ← Mac / iPad：inspector 顶上一行（返回 / 标题 / 复制 / 关闭）
//                                            iPhone：同一个 NavigationStack 再推一层，导航栏同底色
//  聊天 › 本轮 › 子助手 3                   ← 面包屑（只在子 agent 页）
//  ╭─────────────────────────────────────╮
//  │ ◷ 31秒 · ctx 83% · T4 · CC · Opus 5.5 · 2 步 │  ← 信息条：一行次要字（跑着时前面是系统转圈）
//  │ 任务  启动两个 sub agent 试试          │
//  ╰─────────────────────────────────────╯
//  2 个子助手 · 0 在跑 · 2 完成
//  (✓ 1 数代码行数) (✓ 2 看提交历史)         ← 系统胶囊按钮
//  ╭─────────────────────────────────────╮
//  │ ⌨ Bash  [ls ~/CloseCrab]             │  ← SF Symbol ＋ 工具名 ＋ 浅灰底等宽小字的行内块
//  │         ↳ __init__.py                │
//  │ ┌ ✓ 1 · 数代码行数                 › ┐│  ← 子 agent：一行列表行（状态图标 / 标题 / 「5 步 · 12秒 · 最新一步」/ ›）
//  │ └ 5 步 · 12秒 · livekit.py 680 行    ┘│
//  │ 💬 两个子助手都跑完了…               │
//  ╰─────────────────────────────────────╯
//               ( ↓ 3 条新步骤 )              ← 往上翻就停止跟随，点胶囊回到底部
// ```
//
// - 配色跟聊天页一家：页底浅灰、分组白底、正文中性近黑 #1A1A1A、次要灰；深色模式跟系统走（`CCStepsLook`）。
// - 数据和规则：`CCBotStatus`（存 / 收 / 拉）＋ `CCTurnSteps`（纯逻辑，离线测过）。
// - 入口两个：「处理中」卡片整张（`ChatView.workingCard`）、回复气泡播放控制那排最右的列表图标（`CCStepsEntry`）。
//   谁来打开由环境里的 `ccOpenSteps` 决定：手机是 `CCStepsPhoneHost`（push）、Mac / iPad 宽屏是 `CCStepsInspectorHost`
//   （聊天页够宽时系统 inspector 并排，窄时盖在聊天页上面）。
//   环境里没有（visionOS 那套老布局）⇒ 入口不出现、卡片不可点，跟原来一样。
// - MVP 不做（第二步）：后台子 agent 在派它那一轮结束后的步骤（卡片标「后台继续中 · 详情待第二步」）、
//   停止按钮、每步时间、出错标红、历史回复跨设备（现在按先后顺序在本机推断最近 20 轮）。

/// 详情页的一层：哪一轮（日志 id）、谁的步骤（`sub` 空＝主 agent）、导航栏 / 面包屑上叫什么。
nonisolated struct CCStepsRoute: Hashable, Identifiable, Sendable {
    let log: String
    let sub: String
    let title: String
    var id: String { log + "|" + sub }
}

extension EnvironmentValues {
    /// 打开步骤详情页。nil ＝ 这套布局不支持（入口不出现）。
    @Entry var ccOpenSteps: ((CCStepsRoute) -> Void)? = nil
}

/// 配色。跟聊天页一家（Mac 那套取色见 `CCMacLook`，手机见 `CCChatLook`）：页底浅灰、分组白底、
/// 正文 #1A1A1A、次要灰。**不再有深色面板** —— 原来 #1E1E2E 的代码底在近白的聊天页旁边像另一个 App。
/// 这里自己写一份不直接引 `CCMacLook`：那个文件不编进 visionOS。
enum CCStepsLook {
    private static func gray(_ v: Double) -> Color { Color(red: v / 255, green: v / 255, blue: v / 255) }

    #if os(macOS)
        /// 页底：Mac 会话列表那个浅灰 #EEEEF0（聊天页 #FAFAFA 旁边一眼分得开，又是同一家）
        static let page = Color.ccAdaptive(light: Color(red: 238 / 255, green: 238 / 255, blue: 240 / 255),
                                           dark: Color(white: 0.14))
        static let group = Color.ccAdaptive(light: .white, dark: Color(white: 0.19))
    #else
        /// 页底：微信设置页那种 #EDEDED（`CCChatLook.page`），分组白底
        static let page = CCChatLook.page
        static let group = Color.ccAdaptive(light: .white, dark: Color(white: 0.12))
    #endif
    /// 正文 / 标题：微信量出来的中性近黑 #1A1A1A
    static let primary = Color.ccAdaptive(light: gray(26), dark: Color(white: 0.9))
    /// 信息条、副标题
    static let secondary = Color.ccAdaptive(light: gray(118), dark: Color(white: 0.6))
    /// ↳ 结果、chevron、省略行：微信次要字 #9B9B9D
    static let tertiary = Color.ccAdaptive(light: Color(red: 155 / 255, green: 155 / 255, blue: 157 / 255),
                                           dark: Color(white: 0.45))
    /// 命令 / 文件名那个行内块的浅灰底
    static let code = Color.ccAdaptive(light: gray(242), dark: Color(white: 0.24))
    /// 子 agent 那一行的底（白底分组里再浅一档灰）
    static let row = Color.ccAdaptive(light: gray(246), dark: Color(white: 0.23))
    static let separator = Color.ccAdaptive(light: gray(229), dark: Color(white: 0.24))
    /// 「展开全部」、面包屑能点的那几级：微信的链接蓝 #576B95
    static let link = Color.ccAdaptive(light: Color(red: 87 / 255, green: 107 / 255, blue: 149 / 255),
                                       dark: Color(red: 0.49, green: 0.6, blue: 0.79))
    /// 完成：微信绿 #07C160；失败：WeUI 红 #FA5151；在跑：WeUI 蓝 #10AEFF
    static let green = CCChatLook.brand
    static let red = Color(red: 250 / 255, green: 81 / 255, blue: 81 / 255)
    static let blue = Color(red: 16 / 255, green: 174 / 255, blue: 255 / 255)
    /// 等你回话：跟会话列表「等你回话：」同一个橘（#FA9D3B）
    static let notice = Color(red: 250 / 255, green: 157 / 255, blue: 59 / 255)
    static let noticeBg = Color.ccAdaptive(light: Color(red: 1, green: 0.96, blue: 0.9),
                                           dark: Color(red: 0.25, green: 0.17, blue: 0.08))

    static func copy(_ s: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
        #else
            UIPasteboard.general.string = s
        #endif
    }

    /// 工具名 → SF Symbol（原来是 emoji，在浅色页上花花绿绿）。认不出的给一把扳手。
    static func symbol(tool name: String) -> String {
        switch name {
        case "Bash", "BashOutput", "KillShell": "terminal"
        case "Read", "NotebookRead": "doc.text"
        case "Write": "square.and.pencil"
        case "Edit", "MultiEdit", "NotebookEdit": "pencil"
        case "Grep", "Glob", "ToolSearch": "magnifyingglass"
        case "WebSearch", "WebFetch": "globe"
        case "Agent", "Task", "SendMessage": "person.2"
        case "TodoWrite", "TodoRead": "checklist"
        case "Skill": "sparkles"
        default: name.hasPrefix("mcp__") ? "puzzlepiece.extension" : "wrench.and.screwdriver"
        }
    }

    /// 子 agent 状态（`CCTurnSteps.taskBadge` 那个符号）→ SF Symbol ＋ 颜色。
    static func status(_ symbol: String) -> (name: String, color: Color) {
        switch symbol {
        case "✓": ("checkmark.circle.fill", green)
        case "✕": ("xmark.circle.fill", red)
        case "●": ("ellipsis.circle.fill", blue)
        case "⏸": ("pause.circle.fill", notice)
        default: ("questionmark.circle", tertiary)
        }
    }
}

/// 白底圆角分组（inset grouped 列表那一块）。
private struct CCStepsGroup: ViewModifier {
    var fill: Color = CCStepsLook.group
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
    }
}

private extension View {
    func ccStepsGroup(_ fill: Color = CCStepsLook.group) -> some View { modifier(CCStepsGroup(fill: fill)) }
}

// MARK: - 一层页面

/// 一层步骤页：信息条 ＋ 子 agent 标签（固定在顶上）＋ 步骤列表（滚动）。手机 push 和 Mac / iPad inspector 共用，外壳各自画。
///
/// 信息条不跟着滚：「等你回话」的推荐答案按钮在里面，自动跟到底的时候不能被滚出去。
struct CCStepsPage: View {
    let slot: CCRoomSlot
    let route: CCStepsRoute
    /// 从「本轮」到这一层的每一级（面包屑用；只有一级时不画面包屑）。
    let trail: [CCStepsRoute]
    let onPush: (CCStepsRoute) -> Void
    /// 跳到第几级：-1 ＝ 回聊天，0 ＝ 本轮，…
    let onJump: (Int) -> Void

    @Environment(\.ccRendering) private var rendering
    @State private var epoch = Date.now
    @State private var expanded: Set<Int> = []
    @State private var taskExpanded = false
    @State private var following = true
    @State private var userScrolling = false
    @State private var unread = 0

    private var status: CCBotStatus { slot.botStatus }
    private var record: CCTurnSteps.Record? { status.records[route.log] }
    /// 这一轮还在跑（快照说的就是它、而且 on）。
    private var isLive: Bool { status.currentLog == route.log && status.snap?.on == true }
    /// 快照里的子 agent 明细只在快照说的是这一轮时才能用（下一轮开始整份重建）。
    private var jobs: [String: CCBotStatus.Job] {
        guard status.snap?.log == route.log, let tasks = status.snap?.tasks else { return [:] }
        var out: [String: CCBotStatus.Job] = [:]
        for t in tasks { if let tu = t.tu, !tu.isEmpty { out[tu] = t } }
        return out
    }
    private var isMain: Bool { route.sub.isEmpty }

    var body: some View {
        let kids = record?.children(of: route.sub) ?? []
        VStack(alignment: .leading, spacing: 0) {
            if trail.count > 1 { breadcrumb }
            VStack(alignment: .leading, spacing: 10) {
                infoCard
                if !kids.isEmpty { chips(kids) }
            }
            .padding(.horizontal, Self.inset)
            .padding(.top, trail.count > 1 ? 4 : 12)
            .padding(.bottom, 10)
            stepsArea(kids: kids)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(CCStepsLook.page)
        .task(id: route.log) {
            // 进来时不是正在跑的这一轮、手上又不是完整版 ⇒ 拉一次（历史回复点进来的走这里）。
            if !isLive, record?.complete != true { await status.fetch(log: route.log) }
        }
    }

    /// 分组离页边多远（inset grouped 列表的那道边）。
    private static let inset: CGFloat = 12

    // MARK: 面包屑

    private var breadcrumb: some View {
        let items = CCTurnSteps.breadcrumb(trail.map(\.title))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                    if i > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(CCStepsLook.tertiary)
                    }
                    let isLast = i == items.count - 1
                    if let d = it.depth, !isLast {
                        Button { onJump(d) } label: {
                            Text(verbatim: it.text).foregroundStyle(CCStepsLook.link)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(verbatim: it.text)
                            .foregroundStyle(isLast ? CCStepsLook.primary : CCStepsLook.secondary)
                    }
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, Self.inset + 4)
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
    }

    // MARK: 信息条

    /// 在等你回话（批准 / 回答）。一轮结束时举手的也算 —— 那时 `on` 已经是假，但快照说的还是这一轮。
    private var waiting: String { status.snap?.log == route.log ? (status.snap?.wait ?? "") : "" }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isMain { mainInfo } else { subInfo }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .ccStepsGroup(waiting.isEmpty ? CCStepsLook.group : CCStepsLook.noticeBg)
    }

    @ViewBuilder
    private var mainInfo: some View {
        let snap = status.snap
        let st = CCTurnSteps.statusText(status: record?.status ?? "", on: isLive || !waiting.isEmpty,
                                        wait: waiting, act: isLive ? (snap?.act ?? "") : "")
        // 只有「等你批准 / 等你回答」这种要人动手的状态才单独占一行，用醒目的颜色（12-14 上午 Chris 定的）。
        if !waiting.isEmpty {
            Label {
                Text(verbatim: st)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(2)
            } icon: {
                Image(systemName: "hand.raised.fill")
            }
            .foregroundStyle(CCStepsLook.notice)
            if let opts = snap?.opts, !opts.isEmpty {
                waitButtons(opts, labels: snap?.optl ?? [])
            }
        }
        // 一行排完，跟飞书进度卡片底部同一个顺序：「◷ 45秒 · ctx 82% · T2 · CC · Opus 5.5 · 5 步」。
        // 跑没跑完看前面是转圈还是时钟、时间走不走；出错 / 被打断这两种异常结局前面标出来。
        HStack(spacing: 5) {
            if isLive && waiting.isEmpty {
                ProgressView().controlSize(.small)
            } else if !isLive, record?.status == "error" {
                Label { Text(verbatim: "出错") } icon: { Image(systemName: "exclamationmark.octagon.fill") }
                    .foregroundStyle(CCStepsLook.red)
            } else if !isLive, record?.status == "interrupted" {
                Label { Text(verbatim: "被打断") } icon: { Image(systemName: "stop.circle.fill") }
                    .foregroundStyle(CCStepsLook.notice)
            } else {
                Image(systemName: "clock")
            }
            elapsedView
            if !metaLine.isEmpty {
                Text(verbatim: "· " + metaLine).lineLimit(1)
            }
            Spacer(minLength: 0)
            if status.fetching.contains(route.log) { ProgressView().controlSize(.mini) }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(CCStepsLook.secondary)
        .help(Text(verbatim: "耗时 · 上下文占用 · 第几轮 · worker · 模型 · 主助手调了几次工具"))
        // 任务：这一轮的那句话。以按日志 id 认的那份为准（`Record.task`）；还没有时才看快照，而且快照得说的是这一轮。
        let liveTask = snap?.log == route.log ? (snap?.task ?? "") : ""
        let task = (record?.task.isEmpty == false ? record?.task : nil) ?? liveTask
        if !task.isEmpty {
            taskRow(task)
        }
        if let r = record, r.missing > 0, !r.complete {
            Text(verbatim: "实时漏收了 \(r.missing) 行，这一轮结束后自动补齐")
                .font(.system(size: 11))
                .foregroundStyle(CCStepsLook.tertiary)
        }
    }

    private func taskRow(_ task: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "任务")
                .font(.system(size: 12))
                .foregroundStyle(CCStepsLook.secondary)
            Text(verbatim: task)
                .font(.system(size: 13))
                .foregroundStyle(CCStepsLook.primary)
                .lineLimit(taskExpanded ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture { taskExpanded.toggle() }
        .contextMenu {
            Button { CCStepsLook.copy(task) } label: { Label { Text(verbatim: "复制任务") } icon: { Image(systemName: "doc.on.doc") } }
        }
    }

    /// 耗时：跑着本地每秒走，结束了冻住。
    @ViewBuilder
    private var elapsedView: some View {
        if isLive, let since = status.busySince {
            TimelineView(.periodic(from: epoch, by: rendering ? 1 : 3600)) { ctx in
                Text(verbatim: CCTurnSteps.durationText(max(ctx.date, Date.now).timeIntervalSince(since)))
                    .foregroundStyle(CCStepsLook.primary)
            }
        } else if let d = record?.duration {
            Text(verbatim: CCTurnSteps.durationText(d))
        }
    }

    /// 「ctx 74% · T40 · CC · Opus 5.5 · 18 步 · 子 agent 2」。缺的那格不写。
    private var metaLine: String {
        var parts: [String] = []
        if isLive, let l = status.line {
            parts.append("ctx \(l.ctxPct)%")
            parts.append("T\(l.turns)")
            if !l.worker.isEmpty { parts.append(l.worker) }
            if !l.model.isEmpty { parts.append(l.model) }
        } else if let r = record {
            if let c = r.ctxPct { parts.append("ctx \(c)%") }
            if let t = r.turnNo { parts.append("T\(t)") }
            if !r.worker.isEmpty { parts.append(r.worker) }
            if !r.model.isEmpty { parts.append(r.model) }
        }
        if let r = record {
            parts.append("\(r.toolCount(sub: "")) 步")
        }
        return parts.joined(separator: " · ")
    }

    private func waitButtons(_ opts: [String], labels: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(opts.enumerated()), id: \.offset) { i, opt in
                    Button {
                        Task { await slot.quickReply.send(opt) }
                    } label: {
                        Text(verbatim: i < labels.count && !labels[i].isEmpty ? labels[i] : opt)
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(CCStepsLook.notice)
                }
            }
        }
    }

    @ViewBuilder
    private var subInfo: some View {
        let sp = record?.spawn(route.sub)
        let job = jobs[route.sub]
        let bg = sp?.bg == true || job?.bg == true
        let badge = CCTurnSteps.taskBadge(st: job?.st, bg: bg, turnOver: !isLive)
        let look = CCStepsLook.status(badge.symbol)
        HStack(spacing: 6) {
            if badge.symbol == "●" && isLive {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: look.name).foregroundStyle(look.color)
            }
            Text(verbatim: badge.text + (bg ? " · 后台" : ""))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(CCStepsLook.primary)
            Spacer(minLength: 8)
            if let job {
                jobElapsed(job, live: isLive, font: .system(size: 12).monospacedDigit(), color: CCStepsLook.secondary)
            }
        }
        let desc = (sp?.desc.isEmpty == false ? sp?.desc : job?.what) ?? ""
        taskRow(desc.isEmpty ? "（不知道谁派的 —— 可能是上一轮派出的后台子 agent）" : desc)
        Text(verbatim: subMeta(sp, job))
            .font(.system(size: 12))
            .foregroundStyle(CCStepsLook.secondary)
        if bg, !isLive, job?.st != "completed", job?.st != "failed" {
            Text(verbatim: "后台继续中 · 派活那一轮结束后的步骤要等第二步才看得到")
                .font(.system(size: 11))
                .foregroundStyle(CCStepsLook.tertiary)
        }
    }

    /// 「派自：10:23 那一轮 · 9 步 · general-purpose」
    private func subMeta(_ sp: CCTurnSteps.Spawn?, _ job: CCBotStatus.Job?) -> String {
        var parts: [String] = []
        if let t0 = record?.startedAt { parts.append("派自：" + Self.clock(t0) + " 那一轮") }
        let n = job?.n ?? record?.toolCount(sub: route.sub) ?? 0
        parts.append("\(n) 步")
        let kind = (job?.kind.isEmpty == false ? job?.kind : sp?.kind) ?? ""
        if !kind.isEmpty { parts.append(kind) }
        return parts.joined(separator: " · ")
    }

    static func clock(_ d: Date) -> String {
        let c = Calendar.current
        return String(format: "%02d:%02d", c.component(.hour, from: d), c.component(.minute, from: d))
    }

    /// 子 agent 跑了多久：快照里的 `sec` ＋ 快照之后过去的秒数（还在跑才往上走）。
    @ViewBuilder
    private func jobElapsed(_ job: CCBotStatus.Job, live: Bool, font: Font, color: Color) -> some View {
        if live, job.st == "running", let at = status.snapAt {
            TimelineView(.periodic(from: epoch, by: rendering ? 1 : 3600)) { ctx in
                Text(verbatim: CCTurnSteps.durationText(job.sec + max(0, max(ctx.date, Date.now).timeIntervalSince(at))))
                    .font(font).foregroundStyle(color)
            }
        } else {
            Text(verbatim: CCTurnSteps.durationText(job.sec)).font(font).foregroundStyle(color)
        }
    }

    // MARK: 子 agent 标签（一排系统胶囊按钮）

    private func chips(_ kids: [CCTurnSteps.Spawn]) -> some View {
        let js = jobs
        let running = kids.filter { (js[$0.sub]?.st ?? (isLive ? "running" : "")) == "running" }.count
        let done = kids.filter { js[$0.sub]?.st == "completed" }.count
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "\(kids.count) 个\(childNoun) · \(running) 在跑 · \(done) 完成")
                .font(.system(size: 12))
                .foregroundStyle(CCStepsLook.secondary)
                .padding(.leading, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(kids.enumerated()), id: \.element.sub) { i, k in
                        let badge = CCTurnSteps.taskBadge(st: js[k.sub]?.st, bg: k.bg, turnOver: !isLive)
                        let look = CCStepsLook.status(badge.symbol)
                        Button { onPush(childRoute(k, ordinal: i + 1)) } label: {
                            Label {
                                Text(verbatim: "\(i + 1) " + String(cardTitle(k).prefix(8)))
                                    .foregroundStyle(CCStepsLook.primary)
                            } icon: {
                                Image(systemName: look.name).foregroundStyle(look.color)
                            }
                            .font(.system(size: 12))
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .help(Text(verbatim: cardTitle(k) + " · " + badge.text))
                    }
                }
            }
        }
    }

    /// 下一级叫什么：本轮派的「子助手」，子助手派的「孙助手」，再往下统一「助手」。
    private var childNoun: String {
        switch trail.count {
        case 1: "子助手"
        case 2: "孙助手"
        default: "助手"
        }
    }

    private func childRoute(_ k: CCTurnSteps.Spawn, ordinal: Int) -> CCStepsRoute {
        CCStepsRoute(log: route.log, sub: k.sub, title: "\(childNoun) \(ordinal)")
    }

    private func cardTitle(_ k: CCTurnSteps.Spawn) -> String {
        if !k.desc.isEmpty { return k.desc }
        if let w = jobs[k.sub]?.what, !w.isEmpty { return w }
        return "子助手"
    }

    // MARK: 步骤列表

    private var items: [CCTurnSteps.Item] { record?.items(for: route.sub) ?? [] }

    @ViewBuilder
    private func stepsArea(kids: [CCTurnSteps.Spawn]) -> some View {
        let items = items
        if items.isEmpty {
            emptyState
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            stepsList(items, kids: kids)
        }
    }

    /// 没有步骤时：系统的空状态（拉取中是系统转圈）。
    @ViewBuilder
    private var emptyState: some View {
        if status.fetching.contains(route.log) {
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
        if status.fetchFailed.contains(route.log) {
            return ("没有步骤记录", "tray", "服务端没有这一轮的记录（可能已重启或日志已清理）")
        }
        if isLive { return ("还没有步骤", "hourglass", "等它动起来…") }
        return ("这一层没有步骤", "list.bullet", "")
    }

    private func stepsList(_ items: [CCTurnSteps.Item], kids: [CCTurnSteps.Spawn]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        VStack(alignment: .leading, spacing: 0) {
                            // 分隔线只画在每一组（工具 ＋ 它的 ↳ 结果）之间，结果跟它的工具贴着。
                            if i > 0, Self.startsGroup(item) {
                                Rectangle()
                                    .fill(CCStepsLook.separator)
                                    .frame(height: 0.5)
                                    .padding(.leading, 36)
                            }
                            switch item {
                            case let .line(r): lineView(r)
                            case let .card(s):
                                let ordinal = (kids.firstIndex { $0.sub == s.sub } ?? 0) + 1
                                card(s, ordinal: ordinal)
                            }
                        }
                        .id(item.id)
                    }
                }
                .padding(.vertical, 4)
                .ccStepsGroup()
                .padding(.horizontal, Self.inset)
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
            .onChange(of: items.count) { old, new in
                if following {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                } else if new > old {
                    unread += new - old
                }
            }
            .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .overlay(alignment: .bottom) {
                if unread > 0 {
                    Button {
                        following = true
                        unread = 0
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                    } label: {
                        Label { Text(verbatim: "\(unread) 条新步骤") } icon: { Image(systemName: "arrow.down") }
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(CCStepsLook.green)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                }
            }
        }
    }

    private static let bottomID = "cc-steps-bottom"

    /// 这一项是不是新的一组的开头（↳ 结果不是，它跟着上面那个工具）。
    private static func startsGroup(_ item: CCTurnSteps.Item) -> Bool {
        guard case let .line(r) = item else { return true }
        if case .result = CCTurnSteps.kind(r.text) { return false }
        return true
    }

    @ViewBuilder
    private func lineView(_ r: CCTurnSteps.Row) -> some View {
        let folded = CCTurnSteps.foldable(r.text) && !expanded.contains(r.idx)
        Group {
            switch CCTurnSteps.kind(r.text) {
            case let .tool(_, name, body):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: CCStepsLook.symbol(tool: name))
                        .font(.system(size: 12))
                        .foregroundStyle(CCStepsLook.secondary)
                        .frame(width: 16)
                    Text(verbatim: name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(CCStepsLook.primary)
                        .lineLimit(1)
                        .fixedSize()
                    if !body.isEmpty {
                        let parts = CCTurnSteps.codeSplit(body)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: parts.code)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(CCStepsLook.primary)
                                .lineLimit(folded ? 2 : nil)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(CCStepsLook.code))
                            if !parts.rest.isEmpty {
                                Text(verbatim: parts.rest)
                                    .font(.system(size: 11))
                                    .foregroundStyle(CCStepsLook.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
            case let .result(t):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Color.clear.frame(width: 16, height: 1)
                    Text(verbatim: "↳ " + t)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(CCStepsLook.tertiary)
                        .lineLimit(folded ? 2 : nil)
                }
                .padding(.top, -4)
                .padding(.bottom, 8)
            case let .say(t):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 12))
                        .foregroundStyle(CCStepsLook.secondary)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: CCTurnSteps.sayText(t))
                            .font(.system(size: 13))
                            .lineSpacing(2)
                            .foregroundStyle(CCStepsLook.primary)
                            .lineLimit(folded ? 3 : nil)
                        if folded {
                            Text(verbatim: "展开全部").font(.system(size: 12)).foregroundStyle(CCStepsLook.link)
                        }
                    }
                }
                .padding(.vertical, 8)
            case let .omitted(n):
                Label { Text(verbatim: "中间 \(n) 行没存下来") } icon: { Image(systemName: "ellipsis") }
                    .font(.system(size: 11))
                    .foregroundStyle(CCStepsLook.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            case let .other(t):
                Text(verbatim: t)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(CCStepsLook.primary)
                    .padding(.leading, 24)
                    .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            guard CCTurnSteps.foldable(r.text) else { return }
            if expanded.contains(r.idx) { expanded.remove(r.idx) } else { expanded.insert(r.idx) }
        }
        .contextMenu { copyMenu(r.text) }
    }

    @ViewBuilder
    private func copyMenu(_ line: String) -> some View {
        Button { CCStepsLook.copy(line) } label: { Label { Text(verbatim: "复制这行") } icon: { Image(systemName: "doc.on.doc") } }
        if case let .tool(_, name, body) = CCTurnSteps.kind(line), let q = CCTurnSteps.quoted(body) {
            Button { CCStepsLook.copy(q) } label: {
                Label { Text(verbatim: name == "Bash" ? "复制命令" : "复制路径") } icon: { Image(systemName: "terminal") }
            }
        }
    }

    // MARK: 子 agent 一行（列表行：状态图标 / 标题 / 「5 步 · 12秒 · 最新一步」/ ›）

    private func card(_ s: CCTurnSteps.Spawn, ordinal: Int) -> some View {
        let job = jobs[s.sub]
        let bg = s.bg || job?.bg == true
        let badge = CCTurnSteps.taskBadge(st: job?.st, bg: bg, turnOver: !isLive)
        let look = CCStepsLook.status(badge.symbol)
        let n = job?.n ?? record?.toolCount(sub: s.sub) ?? 0
        let done = job?.st == "completed" || job?.st == "failed"
        let tail: String = {
            if done, let sum = job?.sum, !sum.isEmpty { return sum }
            if bg, !isLive, !done { return "后台继续中 · 详情待第二步" }
            return job?.last ?? record?.lastLine(sub: s.sub) ?? (job?.act ?? "")
        }()
        return Button {
            onPush(childRoute(s, ordinal: ordinal))
        } label: {
            HStack(spacing: 10) {
                Group {
                    if badge.symbol == "●" && isLive {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: look.name)
                            .font(.system(size: 17))
                            .foregroundStyle(look.color)
                    }
                }
                .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: "\(ordinal) · " + cardTitle(s))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(CCStepsLook.primary)
                            .lineLimit(1)
                        if bg {
                            Text(verbatim: "后台")
                                .font(.system(size: 10))
                                .foregroundStyle(CCStepsLook.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(CCStepsLook.code))
                        }
                    }
                    HStack(spacing: 4) {
                        Text(verbatim: "\(n) 步")
                        if let job {
                            Text(verbatim: "·")
                            jobElapsed(job, live: isLive, font: .system(size: 11).monospacedDigit(), color: CCStepsLook.secondary)
                        }
                        if !tail.isEmpty {
                            Text(verbatim: "· " + CCTurnSteps.sayText(tail)).lineLimit(1).truncationMode(.tail)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(CCStepsLook.secondary)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CCStepsLook.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CCStepsLook.row))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: "查看\(childNoun) \(ordinal) 的步骤 · " + badge.text))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// 导航栏 / 抽屉头上那个标题：「本轮 · 23 步」「子助手 3 · 9 步」。
@MainActor
func ccStepsTitle(_ slot: CCRoomSlot, _ route: CCStepsRoute) -> String {
    guard let r = slot.botStatus.records[route.log] else { return route.title }
    return "\(route.title) · \(r.toolCount(sub: route.sub)) 步"
}

// MARK: - 手机：同一个导航栈再推一层（原生右滑返回）

/// 挂在手机聊天页上：注入「打开步骤页」，推进第一层；每一层自己再管下一层（`CCStepsPhoneLevel`）。
///
/// 为什么不用整条 `NavigationPath`：会话列表 → 聊天那一级是 `navigationDestination(item: $openRoom)` 推的，
/// 改成一条 path 要动整个手机外壳。每一层各持一个 `child`、用 `navigationDestination(item:)` 往下推，
/// 系统边缘右滑一级一级退；面包屑跳级 ＝ 把那一级的 `child` 置空（它上面的全部一起出栈）。
struct CCStepsPhoneHost: ViewModifier {
    let slot: CCRoomSlot
    @State private var root: CCStepsRoute?

    func body(content: Content) -> some View {
        content
            .environment(\.ccOpenSteps, { root = $0 })
            .navigationDestination(item: $root) { r in
                CCStepsPhoneLevel(slot: slot, trail: [r], jumpUp: { _ in root = nil })
            }
    }
}

private struct CCStepsPhoneLevel: View {
    let slot: CCRoomSlot
    let trail: [CCStepsRoute]
    /// 跳到比这一级更浅的地方（-1 ＝ 回聊天）
    let jumpUp: (Int) -> Void
    @State private var child: CCStepsRoute?

    private var route: CCStepsRoute { trail[trail.count - 1] }
    private var depth: Int { trail.count - 1 }

    var body: some View {
        CCStepsPage(slot: slot, route: route, trail: trail,
                    onPush: { child = $0 },
                    onJump: jump)
            .navigationTitle(Text(verbatim: ccStepsTitle(slot, route)))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // 导航栏跟页底同一个浅灰（微信二级页那样），不透出、不模糊；原来是聊天页输入行那个底色。
            .toolbarBackground(CCStepsLook.page, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { copyAll() } label: {
                        Label { Text(verbatim: "复制全部") } icon: { Image(systemName: "doc.on.doc") }
                    }
                }
            }
            .navigationDestination(item: $child) { c in
                CCStepsPhoneLevel(slot: slot, trail: trail + [c], jumpUp: jump)
            }
    }

    private func jump(_ d: Int) {
        if d == depth { child = nil } else if d < depth { jumpUp(d) }
    }

    private func copyAll() {
        CCStepsLook.copy(slot.botStatus.records[route.log]?.copyText(sub: route.sub) ?? "")
    }
}

// MARK: - Mac / iPad 宽屏：系统 inspector（窄时盖在聊天页上）

/// 把聊天页（标题栏 ＋ 聊天）包起来：步骤详情页放在系统 inspector 里（12-14 下午起，原来是自己画的右侧抽屉）。
///
/// - 聊天页够宽（`CCMacColumns.inspectorInline`：聊天区 360 ＋ inspector 320，带回差）⇒ inspector 并排，
///   宽度 320–560 系统自己给拖把；
/// - 不够宽 ⇒ 整块盖在聊天页上面（含标题栏），不挤没聊天区；顶上 ✕ / Esc 回聊天。
/// - 分层（子助手 / 孙助手）在同一块里换内容，宽度不变。
///
/// **为什么换掉原来的抽屉**：Chris 12-14 截图「点的时候左侧聊天框有黑影飘过」—— 原来窄窗口时抽屉浮在聊天区上，
/// 带一圈 12pt 的黑色投影，跟着 `.move(edge:)` 从右往左扫过去；进出子助手还有一层 `.push` 转场（自带暗影）。
/// 现在：inspector 由系统排版（并排、无投影）；浮层只淡入淡出、没有投影；进出子助手、换一轮直接换内容，不做转场。
///
/// `pageWidth` 由外面按三栏布局算好传进来（`CCMacColumns.layout`），**不在这里量自己**：
/// inspector 一开，聊天区就变窄，拿变窄后的宽度判「够不够并排」会来回跳。
struct CCStepsInspectorHost<Content: View>: View {
    let slot: CCRoomSlot
    /// 聊天页（含 inspector 那一栏）的宽度。≤ 0 ＝ 还没量到。
    let pageWidth: CGFloat
    @ViewBuilder let content: () -> Content

    @State private var path: [CCStepsRoute] = []
    /// 关的那一下 inspector 还在往外滑，里面照旧画最后那一层，不闪成空白。
    @State private var lastTrail: [CCStepsRoute] = []
    @State private var inline = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.ccOpenSteps, { open($0) })
            .overlay {
                if !path.isEmpty && !inline {
                    panel.transition(.opacity)
                }
            }
            .inspector(isPresented: inspectorShown) {
                panel
                    .inspectorColumnWidth(min: CGFloat(CCMacColumns.inspectorMin), ideal: 380, max: 560)
            }
            .onAppear { inline = CCMacColumns.inspectorInline(page: Double(pageWidth), wasInline: inline) }
            .onChange(of: pageWidth) { _, w in
                inline = CCMacColumns.inspectorInline(page: Double(w), wasInline: inline)
            }
    }

    private var inspectorShown: Binding<Bool> {
        Binding(
            get: { inline && !path.isEmpty },
            // 系统收起 inspector（iPad 上往外拖、Mac 上拖到最窄）才会走这里
            set: { shown in if !shown, inline { setPath([]) } }
        )
    }

    private func open(_ r: CCStepsRoute) {
        // 开着时点同一个入口 ＝ 收起；点另一轮的入口 ＝ 直接换成那一轮的第一层。
        setPath(path.count == 1 && path.first == r ? [] : [r])
    }

    /// 只在开 / 关的那一下做动画（inspector 滑进滑出、浮层淡入淡出）；层与层之间直接换。
    private func setPath(_ next: [CCStepsRoute]) {
        if !next.isEmpty { lastTrail = next }
        if path.isEmpty != next.isEmpty, !reduceMotion {
            withAnimation(.easeInOut(duration: 0.2)) { path = next }
        } else {
            path = next
        }
    }

    private var trail: [CCStepsRoute] { path.isEmpty ? lastTrail : path }

    @ViewBuilder
    private var panel: some View {
        let shown = trail
        VStack(spacing: 0) {
            if let route = shown.last {
                header(route, trail: shown)
                CCStepsPage(slot: slot, route: route, trail: shown,
                            onPush: { setPath(path + [$0]) },
                            onJump: { d in setPath(d < 0 ? [] : Array(path.prefix(d + 1))) })
                    .id(route.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(CCStepsLook.page)
        #if os(macOS)
        // 窗口藏了标题栏、三栏都顶到最上沿（`CCRootView.macChatLayout`），这一栏也一样，顶上那行跟聊天标题栏齐平。
        .ignoresSafeArea(.container, edges: .top)
        #endif
    }

    /// 顶上一行（高 52，跟聊天标题栏 `CCMacLook.headerHeight` 齐平）：‹ 返回上一级 ｜ 标题 ｜ 复制 ｜ 关闭。
    private func header(_ route: CCStepsRoute, trail: [CCStepsRoute]) -> some View {
        HStack(spacing: 2) {
            if trail.count > 1 {
                iconButton("chevron.left", help: "返回" + trail[trail.count - 2].title) {
                    setPath(Array(path.dropLast()))
                }
            }
            Text(verbatim: ccStepsTitle(slot, route))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(CCStepsLook.primary)
                .lineLimit(1)
                .padding(.leading, trail.count > 1 ? 2 : 6)
            Spacer(minLength: 8)
            iconButton("doc.on.doc", help: "复制这一层的全部步骤") {
                CCStepsLook.copy(slot.botStatus.records[route.log]?.copyText(sub: route.sub) ?? "")
            }
            iconButton("xmark", help: "关闭（Esc）") { setPath([]) }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
        .overlay(alignment: .bottom) {
            Rectangle().fill(CCStepsLook.separator).frame(height: 0.5)
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(CCStepsLook.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(Text(verbatim: help))
        .accessibilityLabel(Text(verbatim: help))
    }
}

// MARK: - 回复气泡上的入口

/// 回复气泡播放控制那排最右：一颗「列表」图标（12-14 起，原来是「18 步 · 1分12秒 ›」文字）。只有调过工具的轮次才有（没有过程可看就不挂）。
/// Mac 上跟播放控制一样平时压淡、鼠标移上去才亮。
struct CCStepsEntry: View {
    let slot: CCRoomSlot
    let turn: CCTurnSteps.TurnRef
    var hovering = false
    @Environment(\.ccOpenSteps) private var openSteps

    var body: some View {
        if let openSteps {
            let r = slot.botStatus.records[turn.log]
            let tools = r?.complete == true ? (r?.totalTools ?? turn.tools) : turn.tools
            let dur = r?.duration ?? turn.duration
            Button {
                openSteps(CCStepsRoute(log: turn.log, sub: "", title: "这一轮"))
            } label: {
                // 只放一颗图标，跟左边播放控制同大小同点击区。原来写「18 步 · 1分12秒 ›」，
                // 手机上气泡窄，排在五颗播放键后面被截成「1 步 · 1…」（Chris 2026-12-14 截图）。
                // 步数和耗时进详情页顶上的信息条看；Mac 悬停提示、读屏标签里也带着。
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(Self.tint)
                    .frame(width: 40, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(Self.dimsWhenIdle && !hovering ? 0.3 : 1)
            .help(Text(verbatim: CCTurnSteps.entryLabel(tools: tools, duration: dur)))
            .accessibilityLabel(Text(verbatim: "查看这一轮的过程，\(tools) 步，\(CCTurnSteps.durationText(dur))"))
        }
    }

    #if os(macOS)
        private static let dimsWhenIdle = true
        private static let tint: Color = CCMacLook.icon
    #else
        private static let dimsWhenIdle = false
        private static let tint: Color = .fg2
    #endif
}
