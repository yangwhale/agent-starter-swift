import SwiftUI
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

// 步骤详情页（Chris 2026-12-14 批的设计稿「CloseCrab App · 步骤详情页设计」MVP）。
//
// ```
//  ‹ jarvis            9 步      复制        ← iPhone：同一个 NavigationStack 再推一层，边缘右滑回聊天
//  聊天 › 本轮 › 子助手 3                     ← 面包屑（只在子 agent 页）
//  ┌ 在跑命令                     ⏱ 0:31 ┐   ← 信息条：状态 · 耗时 · ctx · 轮次 · worker · 模型 · 步数 · 任务
//  └ 📊 ctx 74%  🔄 T40  👷 CC  🧠 Opus 5.5 ┘
//  ▓ ⚡ Bash: grep -n "steps" bot.py      ▓   ← 深色代码面板（#1E1E2E，跟 Control Board 那块同色）
//  ▓    ↳ 608:  steps: list[str] = []     ▓
//  ▓ 🤖 1 · 查导航结构        ● 在跑   ›  ▓   ← 子 agent 卡片代替「🤖 Agent: …」那一行，点进去是它自己的页
//  ▓              ( ↓ 3 条新步骤 )         ▓   ← 往上翻就停止跟随，点胶囊回到底部
// ```
//
// - 数据和规则：`CCBotStatus`（存 / 收 / 拉）＋ `CCTurnSteps`（纯逻辑，离线测过）。
// - 入口两个：「处理中」卡片整张（`ChatView.workingCard`）、回复气泡播放控制那排最右「N 步 · 耗时 ›」（`CCStepsEntry`）。
//   谁来打开由环境里的 `ccOpenSteps` 决定：手机是 `CCStepsPhoneHost`（push）、Mac / iPad 宽屏是 `CCStepsDrawer`（右侧抽屉）。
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

/// 配色（设计稿 §6）。面板两种模式都用深色代码底，把「过程」和「回复」分开。
enum CCStepsLook {
    static let panel = Color(red: 0x1E / 255, green: 0x1E / 255, blue: 0x2E / 255)
    static let tool = Color(red: 0xF9 / 255, green: 0xE2 / 255, blue: 0xAF / 255)
    /// Control Board 原本想用 #6C7086，在这个底色上对比度太低，提一档
    static let result = Color(red: 0x93 / 255, green: 0x99 / 255, blue: 0xB2 / 255)
    static let say = Color(red: 0xCD / 255, green: 0xD6 / 255, blue: 0xF4 / 255)
    static let dim = Color(red: 0x6C / 255, green: 0x70 / 255, blue: 0x86 / 255)
    static let blue = Color(red: 0x89 / 255, green: 0xB4 / 255, blue: 0xFA / 255)
    static let green = Color(red: 0xA6 / 255, green: 0xE3 / 255, blue: 0xA1 / 255)
    static let red = Color(red: 0xF3 / 255, green: 0x8B / 255, blue: 0xA8 / 255)
    static let card = Color.white.opacity(0.06)
    static let infoBar = Color.ccAdaptive(light: Color(red: 0xF8 / 255, green: 0xF9 / 255, blue: 0xFA / 255),
                                          dark: Color(white: 0.11))
    static let infoText = Color.ccAdaptive(light: Color(white: 0.35), dark: Color(white: 0.7))
    static let infoStrong = Color.ccAdaptive(light: Color(white: 0.1), dark: Color(white: 0.92))
    /// 等你回话：跟会话列表「等你回话：」同一个橘（#FA9D3B）
    static let notice = Color(red: 250 / 255, green: 157 / 255, blue: 59 / 255)
    static let noticeBg = Color.ccAdaptive(light: Color(red: 1, green: 0.95, blue: 0.88),
                                           dark: Color(red: 0.25, green: 0.17, blue: 0.08))
    /// 并行的子 agent 轮换着用（卡片左边那道竖线）
    static let lanes: [Color] = [blue, green, Color(red: 0xCB / 255, green: 0xA6 / 255, blue: 0xF7 / 255),
                                 Color(red: 0xFA / 255, green: 0xB3 / 255, blue: 0x87 / 255)]

    static func copy(_ s: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
        #else
            UIPasteboard.general.string = s
        #endif
    }
}

// MARK: - 一层页面

/// 一层步骤页：信息条 ＋ 子 agent 标签 ＋ 深色步骤面板。手机 push 和 Mac 抽屉共用，外壳各自画。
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
        VStack(spacing: 0) {
            if trail.count > 1 { breadcrumb }
            infoBar
            let kids = record?.children(of: route.sub) ?? []
            if !kids.isEmpty { chips(kids) }
            panel
        }
        .task(id: route.log) {
            // 进来时不是正在跑的这一轮、手上又不是完整版 ⇒ 拉一次（历史回复点进来的走这里）。
            if !isLive, record?.complete != true { await status.fetch(log: route.log) }
        }
    }

    // MARK: 面包屑

    private var breadcrumb: some View {
        let items = CCTurnSteps.breadcrumb(trail.map(\.title))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                    if i > 0 {
                        Text(verbatim: "›").foregroundStyle(CCStepsLook.infoText)
                    }
                    let isLast = i == items.count - 1
                    if let d = it.depth, !isLast {
                        Button { onJump(d) } label: {
                            Text(verbatim: it.text).foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(verbatim: it.text)
                            .foregroundStyle(isLast ? CCStepsLook.infoStrong : CCStepsLook.infoText)
                    }
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(CCStepsLook.infoBar)
    }

    // MARK: 信息条

    /// 在等你回话（批准 / 回答）。一轮结束时举手的也算 —— 那时 `on` 已经是假，但快照说的还是这一轮。
    private var waiting: String { status.snap?.log == route.log ? (status.snap?.wait ?? "") : "" }

    @ViewBuilder
    private var infoBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isMain { mainInfo } else { subInfo }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(waiting.isEmpty ? CCStepsLook.infoBar : CCStepsLook.noticeBg)
    }

    @ViewBuilder
    private var mainInfo: some View {
        let snap = status.snap
        let st = CCTurnSteps.statusText(status: record?.status ?? "", on: isLive || !waiting.isEmpty,
                                        wait: waiting, act: isLive ? (snap?.act ?? "") : "")
        // 一行排完，跟飞书进度卡片底部同一个顺序：「⏱ 45秒 · 📊 ctx 82% · 🔄 T2 · 👷 CC · 🧠 Opus 5.5 · 5 步」。
        // 原来上面还单独一行「已完成 / 在调工具…」＋右边耗时，Chris 12-14：多一行没必要，
        // 时间放 ctx 前面，跑没跑完看时间走不走、前面有没有转圈就知道。
        // 只有「等你批准 / 等你回答」这种要人动手的状态才单独占一行，用醒目的颜色。
        if !waiting.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(CCStepsLook.notice)
                Text(verbatim: st)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(CCStepsLook.notice)
                    .lineLimit(2)
            }
        }
        HStack(spacing: 6) {
            if isLive && waiting.isEmpty { ProgressView().controlSize(.mini) }
            // 正常跑完不写字；出错 / 被打断这两种异常结局要能一眼看出来。
            if !isLive, let tag = ["error": "❌ 出错 ·", "interrupted": "⏹ 被打断 ·"][record?.status ?? ""] {
                Text(verbatim: tag).font(.system(size: 12)).foregroundStyle(CCStepsLook.notice)
            }
            elapsedView
            if !metaLine.isEmpty {
                Text(verbatim: "· " + metaLine)
                    .font(.system(size: 12))
                    .foregroundStyle(CCStepsLook.infoText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if status.fetching.contains(route.log) { ProgressView().controlSize(.mini) }
        }
        let task = isLive ? (snap?.task ?? "") : (record?.task ?? "")
        if !task.isEmpty {
            Text(verbatim: "任务：" + task)
                .font(.system(size: 12))
                .foregroundStyle(CCStepsLook.infoText)
                .lineLimit(taskExpanded ? nil : 1)
                .onTapGesture { taskExpanded.toggle() }
        }
        if !waiting.isEmpty, let opts = snap?.opts, !opts.isEmpty {
            waitButtons(opts, labels: snap?.optl ?? [])
        }
        if let r = record, r.missing > 0, !r.complete {
            Text(verbatim: "实时漏收了 \(r.missing) 行，这一轮结束后自动补齐")
                .font(.system(size: 11))
                .foregroundStyle(CCStepsLook.infoText)
        } else if record == nil || (record?.rows.isEmpty == true && !isLive) {
            if status.fetchFailed.contains(route.log) {
                Text(verbatim: "服务端没有这一轮的记录（可能已重启或日志已清理）")
                    .font(.system(size: 11))
                    .foregroundStyle(CCStepsLook.infoText)
            }
        }
    }

    /// 「⏱ 0:31」：跑着本地每秒走，结束了冻住。
    @ViewBuilder
    private var elapsedView: some View {
        if isLive, let since = status.busySince {
            TimelineView(.periodic(from: epoch, by: rendering ? 1 : 3600)) { ctx in
                Text(verbatim: "⏱ " + CCTurnSteps.durationText(max(ctx.date, Date.now).timeIntervalSince(since)))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(CCStepsLook.infoStrong)
            }
        } else if let d = record?.duration {
            Text(verbatim: "⏱ " + CCTurnSteps.durationText(d))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(CCStepsLook.infoText)
        }
    }

    /// 「📊 ctx 74% · 🔄 T40 · 👷 CC · 🧠 Opus 5.5 · 18 步 · 子 agent 2」。缺的那格不写。
    private var metaLine: String {
        var parts: [String] = []
        if isLive, let l = status.line {
            parts.append("📊 ctx \(l.ctxPct)%")
            parts.append("🔄 T\(l.turns)")
            if !l.worker.isEmpty { parts.append("👷 " + l.worker) }
            if !l.model.isEmpty { parts.append("🧠 " + l.model) }
        } else if let r = record {
            if let c = r.ctxPct { parts.append("📊 ctx \(c)%") }
            if let t = r.turnNo { parts.append("🔄 T\(t)") }
            if !r.worker.isEmpty { parts.append("👷 " + r.worker) }
            if !r.model.isEmpty { parts.append("🧠 " + r.model) }
        }
        if let r = record {
            parts.append("\(r.toolCount(sub: "")) 步")
            let n = r.spawns.count
            if n > 0 { parts.append("子 agent \(n)") }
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
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(CCStepsLook.notice.opacity(0.18)))
                            .foregroundStyle(CCStepsLook.notice)
                    }
                    .buttonStyle(.plain)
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
        HStack(spacing: 8) {
            Text(verbatim: badge.symbol + " " + badge.text + (bg ? " · 后台" : ""))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Self.badgeColor(badge.symbol))
            Spacer(minLength: 8)
            if let job {
                jobElapsed(job, live: isLive, font: .system(size: 13).monospacedDigit(), color: CCStepsLook.infoStrong)
            }
        }
        let desc = (sp?.desc.isEmpty == false ? sp?.desc : job?.what) ?? ""
        Text(verbatim: "任务：" + (desc.isEmpty ? "（不知道谁派的 —— 可能是上一轮派出的后台子 agent）" : desc))
            .font(.system(size: 12))
            .foregroundStyle(CCStepsLook.infoText)
            .lineLimit(taskExpanded ? nil : 2)
            .onTapGesture { taskExpanded.toggle() }
        Text(verbatim: subMeta(sp, job))
            .font(.system(size: 12))
            .foregroundStyle(CCStepsLook.infoText)
        if bg, !isLive, job?.st != "completed", job?.st != "failed" {
            Text(verbatim: "后台继续中 · 派活那一轮结束后的步骤要等第二步才看得到")
                .font(.system(size: 11))
                .foregroundStyle(CCStepsLook.infoText)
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

    static func badgeColor(_ symbol: String) -> Color {
        switch symbol {
        case "✓": CCStepsLook.green
        case "✕": CCStepsLook.red
        case "●": CCStepsLook.blue
        default: CCStepsLook.dim
        }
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

    // MARK: 子 agent 标签（顶部一排胶囊）

    private func chips(_ kids: [CCTurnSteps.Spawn]) -> some View {
        let js = jobs
        let running = kids.filter { (js[$0.sub]?.st ?? (isLive ? "running" : "")) == "running" }.count
        let done = kids.filter { js[$0.sub]?.st == "completed" }.count
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(kids.count) 个\(childNoun)：\(running) 在跑 · \(done) 完成")
                .font(.system(size: 12))
                .foregroundStyle(CCStepsLook.infoText)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(kids.enumerated()), id: \.element.sub) { i, k in
                        let badge = CCTurnSteps.taskBadge(st: js[k.sub]?.st, bg: k.bg, turnOver: !isLive)
                        Button { onPush(childRoute(k, ordinal: i + 1)) } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: badge.symbol).foregroundStyle(Self.badgeColor(badge.symbol))
                                Text(verbatim: "\(i + 1) " + String(cardTitle(k).prefix(6)))
                                    .foregroundStyle(CCStepsLook.infoStrong)
                            }
                            .font(.system(size: 12))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().stroke(CCStepsLook.infoText.opacity(0.4)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(waiting.isEmpty ? CCStepsLook.infoBar : CCStepsLook.noticeBg)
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

    // MARK: 深色步骤面板

    private var items: [CCTurnSteps.Item] { record?.items(for: route.sub) ?? [] }

    private var panel: some View {
        let items = items
        let kids = record?.children(of: route.sub) ?? []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if items.isEmpty {
                        Text(verbatim: emptyText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(CCStepsLook.dim)
                    }
                    ForEach(items) { item in
                        switch item {
                        case let .line(r): lineView(r).id(item.id)
                        case let .card(s):
                            let ordinal = (kids.firstIndex { $0.sub == s.sub } ?? 0) + 1
                            card(s, ordinal: ordinal).id(item.id)
                        }
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(CCStepsLook.panel)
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
                        Text(verbatim: "↓ \(unread) 条新步骤")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(CCStepsLook.blue))
                            .foregroundStyle(Color.black.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                }
            }
        }
    }

    private static let bottomID = "cc-steps-bottom"

    private var emptyText: String {
        if status.fetching.contains(route.log) { return "正在从服务端拉这一轮的步骤…" }
        if status.fetchFailed.contains(route.log) { return "（没有步骤记录）" }
        return isLive ? "还没有步骤，等它动起来…" : "（这一层没有步骤）"
    }

    @ViewBuilder
    private func lineView(_ r: CCTurnSteps.Row) -> some View {
        let folded = CCTurnSteps.foldable(r.text) && !expanded.contains(r.idx)
        Group {
            switch CCTurnSteps.kind(r.text) {
            case let .tool(icon, name, body):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: icon).font(.system(size: 12))
                    Text(verbatim: body.isEmpty ? name : "\(name): \(body)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(CCStepsLook.tool)
                        .lineLimit(folded ? 2 : nil)
                }
            case let .result(t):
                Text(verbatim: "↳ " + t)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(CCStepsLook.result)
                    .lineLimit(folded ? 2 : nil)
                    .padding(.leading, 20)
            case let .say(t):
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "💬 " + t)
                        .font(.system(size: 13))
                        .foregroundStyle(CCStepsLook.say)
                        .lineLimit(folded ? 3 : nil)
                    if folded {
                        Text(verbatim: "展开全部 ▸").font(.system(size: 11)).foregroundStyle(CCStepsLook.dim)
                    }
                }
            case let .omitted(n):
                Text(verbatim: "⋯ 中间 \(n) 行没存下来 ⋯")
                    .font(.system(size: 11))
                    .foregroundStyle(CCStepsLook.dim)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            case let .other(t):
                Text(verbatim: t)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(CCStepsLook.say)
            }
        }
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
        Button { CCStepsLook.copy(line) } label: { Text(verbatim: "复制这行") }
        if case let .tool(_, name, body) = CCTurnSteps.kind(line), let q = CCTurnSteps.quoted(body) {
            Button { CCStepsLook.copy(q) } label: { Text(verbatim: name == "Bash" ? "复制命令" : "复制路径") }
        }
    }

    // MARK: 子 agent 卡片

    private func card(_ s: CCTurnSteps.Spawn, ordinal: Int) -> some View {
        let job = jobs[s.sub]
        let bg = s.bg || job?.bg == true
        let badge = CCTurnSteps.taskBadge(st: job?.st, bg: bg, turnOver: !isLive)
        let n = job?.n ?? record?.toolCount(sub: s.sub) ?? 0
        let done = job?.st == "completed" || job?.st == "failed"
        let tail: String = {
            if done, let sum = job?.sum, !sum.isEmpty { return sum }
            if bg, !isLive, !done { return "后台继续中 · 详情待第二步" }
            return job?.last ?? record?.lastLine(sub: s.sub) ?? (job?.act ?? "")
        }()
        let lane = CCStepsLook.lanes[(ordinal - 1) % CCStepsLook.lanes.count]
        return Button {
            onPush(childRoute(s, ordinal: ordinal))
        } label: {
            HStack(spacing: 0) {
                Rectangle().fill(lane).frame(width: 3)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: "🤖 \(ordinal) · " + cardTitle(s))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(CCStepsLook.say)
                            .lineLimit(1)
                        if bg {
                            Text(verbatim: "后台").font(.system(size: 10)).foregroundStyle(CCStepsLook.dim)
                        }
                        Spacer(minLength: 6)
                        Text(verbatim: badge.symbol + " " + badge.text)
                            .font(.system(size: 12))
                            .foregroundStyle(Self.badgeColor(badge.symbol))
                    }
                    HStack(spacing: 4) {
                        Text(verbatim: "\(n) 步")
                        if let job {
                            Text(verbatim: "·")
                            jobElapsed(job, live: isLive, font: .system(size: 11).monospacedDigit(), color: CCStepsLook.result)
                        }
                        if !tail.isEmpty {
                            Text(verbatim: "· " + tail).lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(CCStepsLook.result)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(CCStepsLook.card))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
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
            .toolbarBackground(CCChatLook.inputBar, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { copyAll() } label: { Text(verbatim: "复制") }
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

// MARK: - Mac / iPad 宽屏：聊天页右侧抽屉

/// 把聊天页包起来：右侧抽屉，宽 380（左边缘可拖 320–520）。窗口宽 ≥ 1200 时并排（挤窄聊天区），
/// 窄于 1200 时浮在聊天区上面、左边缘带阴影（设计稿 §1 / 拍板第 1 条）。分层在抽屉里 push（宽度不变）。
/// ✕ / Esc 关；抽屉开着时点另一条回复的「N 步」直接换成那一轮的第一层，再点同一个入口收起。
struct CCStepsDrawer<Content: View>: View {
    let slot: CCRoomSlot
    /// 聊天页左边还有多宽（图标栏 ＋ 会话列表），用来把聊天页宽度换算成窗口宽度。
    let leading: CGFloat
    @ViewBuilder let content: () -> Content

    @State private var path: [CCStepsRoute] = []
    @State private var width: CGFloat = 380
    @State private var dragBase: CGFloat?
    @State private var pageWidth: CGFloat = 0

    private var sideBySide: Bool { pageWidth + leading >= 1200 }

    var body: some View {
        HStack(spacing: 0) {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.ccOpenSteps, { open($0) })
            if !path.isEmpty && sideBySide {
                drawer
                    .frame(width: width)
                    .transition(.move(edge: .trailing))
            }
        }
        .overlay(alignment: .trailing) {
            if !path.isEmpty && !sideBySide {
                drawer
                    .frame(width: min(width, max(280, pageWidth - 40)))
                    .shadow(color: .black.opacity(0.25), radius: 12, x: -2, y: 0)
                    .transition(.move(edge: .trailing))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .ccAnimation(.easeOut(duration: 0.2), value: path.isEmpty)
    }

    private func open(_ r: CCStepsRoute) {
        if path.first == r && path.count == 1 { path = [] } else { path = [r] }
    }

    private var drawer: some View {
        let route = path.last ?? CCStepsRoute(log: "", sub: "", title: "")
        return VStack(spacing: 0) {
            header(route)
            CCStepsPage(slot: slot, route: route, trail: path,
                        onPush: { path.append($0) },
                        onJump: { d in path = d < 0 ? [] : Array(path.prefix(d + 1)) })
                .id(route.id)
                .transition(.push(from: .trailing))
        }
        .background(CCStepsLook.panel)
        .overlay(alignment: .leading) { resizeHandle }
        .ccAnimation(.easeOut(duration: 0.2), value: path.count)
    }

    private func header(_ route: CCStepsRoute) -> some View {
        HStack(spacing: 10) {
            if path.count > 1 {
                Button { path.removeLast() } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                        Text(verbatim: path[path.count - 2].title)
                    }
                    .font(.system(size: 13))
                }
                .buttonStyle(.plain)
            }
            Text(verbatim: ccStepsTitle(slot, route) + (isLive(route) ? " · 进行中" : ""))
                .font(.system(size: 14, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                CCStepsLook.copy(slot.botStatus.records[route.log]?.copyText(sub: route.sub) ?? "")
            } label: { Text(verbatim: "复制") }
            .buttonStyle(.plain)
            .font(.system(size: 13))
            Button { path = [] } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help(Text(verbatim: "关闭（Esc）"))
        }
        .foregroundStyle(CCStepsLook.infoStrong)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(CCStepsLook.infoBar)
    }

    private func isLive(_ r: CCStepsRoute) -> Bool {
        slot.botStatus.currentLog == r.log && slot.botStatus.snap?.on == true
    }

    /// 左边缘一条 6pt 宽的拖把，拖宽度 320–520。
    private var resizeHandle: some View {
        Color.clear
            .frame(width: 6)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { v in
                        let base = dragBase ?? width
                        if dragBase == nil { dragBase = width }
                        width = min(520, max(320, base - v.translation.width))
                    }
                    .onEnded { _ in dragBase = nil }
            )
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            #endif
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
