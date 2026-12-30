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
// 12-14 晚第三版（Chris：「整体控件效果不错」，但步骤列表要跟他平时在终端里看 Claude Code 的输出一样）：
// 只有**步骤列表那一块**换成终端窗口（深色底、等宽字、CLI 的 ⏺ / ⎿ / 配色 / 写法），导航栏、面包屑、信息条、
// 子助手胶囊照旧是原生浅色。写法和出处见 `CCTermLines`（纯逻辑，离线测过），配色见 `CCTermLook`。
//
// 12-15 第四版（Chris：「页面有点儿素」「terminal 的字对比度太高，刺眼」「字体不够圆润」）：终端改偏蓝深灰底、浅灰正文、
// SF Mono＋苹方、行距放宽，说的话里的 `代码` 柔蓝 / **粗体** 亮白；浅色那部分加一点 Claude 珊瑚色点缀（`CCStepsLook.accent`）。
//
// 12-15 第五版（Chris：「点了以后不应该进入下一级，而是保持在原窗口。这里应该是一排 tab」）：子助手胶囊改成 tab 栏，
// 点 tab / 点终端里子助手那行的 › 只换下面终端显示谁的步骤，不推页面、没有返回和面包屑。嵌套的孙助手也展平成 tab（「1.1」）。
// 每个 tab 各留一块终端，滚动位置分开记。规则见 `CCStepsTabs`（纯逻辑，离线测过）。
//
// ```
//  ● 研究一下文件查看器的配色    21:51  ⧉   ← 标题＝这一轮在干什么（`CCTurnTitle`，12-14 晚起，原来是「这一轮 · 9 步」）；
//                                            左边状态点（在跑蓝点呼吸 / 完成绿 / 出错红 / 被打断橘），右边开始时刻。
//                                            Mac / iPad：sidebar 步骤 tab 内容区顶上一行；iPhone：导航栏（两行：标题 / 时刻）
//  ╭─────────────────────────────────────╮
//  │ ◷ 31秒 · ctx 83% · T4 · CC · Opus 5.5 · 2 步 │  ← 信息条：一行次要字（跑着时前面是系统转圈）；切 tab 不变
//  │ 任务  启动两个 sub agent 试试          │
//  ╰─────────────────────────────────────╯
//  3 个子助手 · 2 在跑 · 1 完成               ← 每个子助手恰好进一个桶（出错 / 中断 / 不明非 0 才写）
//  [• 主助手] (• 1 甲：看系统状态) (• 1.1 查日志) (• 2 乙：…)   ← tab：选中的珊瑚色；点＝状态（蓝在跑 绿完成 红出错）
//  ✓ 子助手 1 · 完成 · 后台 · 5 步        12秒  ← 选中子助手时：它的状态和完整描述
//  ╭─────────────────────────────────────╮  ← 终端窗口（偏蓝深灰 #1B1E24、SF Mono＋苹方）
//  │ ⏺ Bash(ls ~/CloseCrab)               │  ← 圆点：绿＝有结果、红＝出错、暗＝还没结果（跑着时闪）；名字粗体
//  │   ⎿  __init__.py                     │  ← 结果：⎿ 灰、正文常规色、出错红；超 3 行「… +N lines」点开
//  │ ⏺ Agent(数代码行数)                  │  ← 子 agent：点这两行切到它的 tab
//  │   ⎿  子助手 1 · 完成 · 5 步 · 12秒 · … › │
//  │ ⏺ 两个子助手都跑完了…                │  ← 说的话（去掉 [casually] 这种语气标签）
//  │ ✶ 思考中… (31秒)                     │  ← 还在跑：CLI 的转圈（橘色）
//  ╰─────────────────────────────────────╯
//               ( ↓ 3 条新步骤 )              ← 往上翻就停止跟随，点胶囊回到底部（深色胶囊）
// ```
//
// - 配色跟聊天页一家：页底浅灰、分组白底、正文中性近黑 #1A1A1A、次要灰；深色模式跟系统走（`CCStepsLook`）。
//   只有步骤列表是终端深色（`CCTermLook`，深浅色模式都一样）。
// - 数据和规则：`CCBotStatus`（存 / 收 / 拉）＋ `CCTurnSteps`（纯逻辑，离线测过）。
// - 入口两个：「处理中」卡片整张（`ChatView.workingCard`）、回复气泡播放控制那排最右的列表图标（`CCStepsEntry`）。
//   谁来打开由环境里的 `ccOpenSteps` 决定：手机是 `CCPhonePageHost`（push 一层，一次一页）、Mac / iPad 宽屏是
//   右侧 sidebar 的步骤 tab（2026-12-14 起，原来是系统 inspector，见 `CCSidebarHost.swift`）。
//   环境里没有（visionOS 那套老布局）⇒ 入口不出现、卡片不可点，跟原来一样。
// - 后台子 agent 在派它那一轮结束后的步骤：服务端 12-14 晚起接着记到派它的那一轮（`cc.bot.step` 的 `log` 指那一轮），
//   这一页照常长出来（bot 重启后内存那份没了，只剩 Firestore 里那一轮结束前的部分）。
// - MVP 不做（第二步）：
//   停止按钮、每步时间、历史回复跨设备（现在按先后顺序在本机推断最近 20 轮）。

/// 打开详情页：哪一轮（日志 id）、先选中谁的 tab（`sub` 空＝主 agent）、导航栏上叫什么。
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
/// 正文 #1A1A1A、次要灰。外框不用深色面板 —— 原来整个抽屉 #1E1E2E 的代码底在近白的聊天页旁边像另一个 App；
/// 12-14 晚起只有步骤列表那一块是终端深色（`CCTermLook`）。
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
    /// 在等人点名：柔紫，跟在跑蓝、完成绿、中断橘、不明灰都分得开；点画成空心圈
    static let waiting = Color.ccAdaptive(light: Color(red: 126 / 255, green: 87 / 255, blue: 194 / 255),
                                          dark: Color(red: 179 / 255, green: 157 / 255, blue: 219 / 255))
    static let noticeBg = Color.ccAdaptive(light: Color(red: 1, green: 0.96, blue: 0.9),
                                           dark: Color(red: 0.25, green: 0.17, blue: 0.08))
    /// 点缀色：Claude 的珊瑚橘（12-15，Chris：「这个页面有点儿素，少点儿颜色」）。只用在小地方 ——
    /// 信息条的时钟、「任务」两个字、子助手那排胶囊的底和标题图标；大面积还是微信那套浅色。
    /// 浅色 = CLI 深色 / 浅色主题共用的 `claude: rgb(215,119,87)`；深色 = CLI 深色主题 `claudeShimmer: rgb(235,159,127)`
    /// （深底上原色发闷，用它自带的亮一档）。
    static let accent = Color.ccAdaptive(light: Color(red: 215 / 255, green: 119 / 255, blue: 87 / 255),
                                         dark: Color(red: 235 / 255, green: 159 / 255, blue: 127 / 255))

    static func copy(_ s: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
        #else
            UIPasteboard.general.string = s
        #endif
    }

    /// tab 上的小状态点颜色：在跑蓝、完成绿、出错红、中断橘、不明灰。
    static func dotColor(_ d: CCStepsTabs.Dot) -> Color {
        switch d {
        case .running: blue
        case .waiting: waiting
        case .done: green
        case .failed: red
        case .paused: notice
        case .unknown: tertiary
        }
    }

    /// 读屏 / 悬停提示里的状态字。
    static func dotText(_ d: CCStepsTabs.Dot) -> String {
        switch d {
        case .running: "在跑"
        case .waiting: "在等人点名"
        case .done: "完成"
        case .failed: "出错"
        case .paused: "已中断"
        case .unknown: "状态不明"
        }
    }

    /// 子 agent 状态（`CCTurnSteps.taskBadge` 那个符号）→ SF Symbol ＋ 颜色。
    static func status(_ symbol: String) -> (name: String, color: Color) {
        switch symbol {
        case "✓": ("checkmark.circle.fill", green)
        case "✕": ("xmark.circle.fill", red)
        case "●": ("ellipsis.circle.fill", blue)
        case "⏸": ("pause.circle.fill", notice)
        case "◌": ("hourglass.circle.fill", waiting)
        default: ("questionmark.circle", tertiary)
        }
    }
}

/// 状态小圆点。在等的画空心圈：不只靠颜色区分。
struct CCStepsDot: View {
    let color: Color
    var hollow = false
    var body: some View {
        if hollow {
            Circle().strokeBorder(color, lineWidth: 1.5)
        } else {
            Circle().fill(color)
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

// MARK: - 页面

/// 步骤页：信息条 ＋ 子助手 tab 栏（固定在顶上）＋ 终端（滚动）。手机 push 和 Mac / iPad inspector 共用，外壳各自画。
///
/// 信息条不跟着滚：「等你回话」的推荐答案按钮在里面，自动跟到底的时候不能被滚出去。
///
/// 12-15 起子助手不再分层推页面（Chris：「每次点击只切换 tab，不要再往里进一级，太麻烦」）：
/// 一轮里所有 agent 展平成一排 tab（`CCStepsTabs`），点 tab、或者终端里子助手那行末尾的 ›，只换下面终端显示谁的步骤。
/// 每个打开过的 tab 各留一块终端（各自的滚动位置 / 跟随 / 展开），切走只是藏起来，切回来停在原来的位置。
struct CCStepsPage: View {
    let slot: CCRoomSlot
    let route: CCStepsRoute
    /// 选中的 tab（谁的步骤；空 ＝ 主助手）。外壳持有：顶上的「复制」要复制选中的那个。
    @Binding var tab: String

    @Environment(\.ccRendering) private var rendering
    @State private var epoch = Date.now
    @State private var taskExpanded = false
    @State private var descExpanded = false
    /// 打开过的 tab（先后顺序）。每个各留一块终端，切走不销毁。
    @State private var opened: [String] = []

    private var status: CCBotStatus { slot.botStatus }
    private var record: CCTurnSteps.Record? { status.records[route.log] }
    /// 这一轮还在跑（快照说的就是它、而且 on）。
    private var isLive: Bool { status.currentLog == route.log && status.snap?.on == true }

    var body: some View {
        let tabs = CCStepsTabs.tabs(record, whatOf: { status.jobsByTu[$0]?.what }, snapTasks: status.snapTasks)
        let sel = CCStepsTabs.resolve(tab, in: tabs)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                infoCard
                if !tabs.isEmpty { tabBar(tabs, selected: sel) }
                if let t = tabs.first(where: { $0.sub == sel }), !sel.isEmpty { subCaption(t) }
            }
            .padding(.horizontal, Self.inset)
            .padding(.top, 12)
            .padding(.bottom, 10)
            terminals(tabs: tabs, selected: sel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(CCStepsLook.page)
        .task(id: route.log) {
            // 进来时不是正在跑的这一轮、手上又不是完整版 ⇒ 拉一次（历史回复点进来的走这里）。
            if !isLive, record?.complete != true { await status.fetch(log: route.log) }
        }
        .onChange(of: sel) { _, _ in descExpanded = false }
        // 看过这一轮了：回复气泡上步骤图标的出错小红点灭（看的时候新出的错也算看过）。
        .onAppear { status.markStepsSeen(log: route.log) }
        .onChange(of: status.entryBadge(log: route.log).failed) { _, _ in status.markStepsSeen(log: route.log) }
    }

    /// 分组离页边多远（inset grouped 列表的那道边）。
    static let inset: CGFloat = 12

    // MARK: 信息条（主助手这一轮的：耗时 · ctx · T · 模型 · 步数 ＋ 任务，切 tab 不变）

    /// 在等你回话（批准 / 回答）。一轮结束时举手的也算 —— 那时 `on` 已经是假，但快照说的还是这一轮。
    private var waiting: String { status.snap?.log == route.log ? (status.snap?.wait ?? "") : "" }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            mainInfo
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
                Image(systemName: "clock").foregroundStyle(CCStepsLook.accent)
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
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CCStepsLook.accent)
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

    /// 「ctx 74% · T40 · CC · Opus 5.5 · 18 步」。缺的那格不写。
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
                        Task { await CCSendFeedback.send(.choice) { await slot.quickReply.send(opt) } }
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

    // MARK: tab 栏

    private func dot(_ t: CCStepsTabs.Tab) -> CCStepsTabs.Dot {
        if t.sub.isEmpty { return CCStepsTabs.mainDot(status: record?.status ?? "", live: isLive) }
        let job = status.jobsByTu[t.sub]
        let bg = record?.spawn(t.sub)?.bg == true || job?.bg == true
        return CCStepsTabs.dot(st: job?.st, bg: bg, turnOver: !isLive)
    }

    /// 一排胶囊 tab：第一个「主助手」，后面「1 甲：…」「1.1 …」。选中的珊瑚色底＋描边、字加粗；
    /// 每个前面一个小状态点（在跑蓝、完成绿、出错红、中断橘、不明灰）。多了横向滚，切换时把选中的滚进来。
    private func tabBar(_ tabs: [CCStepsTabs.Tab], selected: String) -> some View {
        let subDots = tabs.dropFirst().map { dot($0) }
        return VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(verbatim: CCStepsTabs.tallyText(Array(subDots)))
                    .foregroundStyle(CCStepsLook.secondary)
            } icon: {
                Image(systemName: "person.2.fill").foregroundStyle(CCStepsLook.accent)
            }
            .font(.system(size: 12))
            .padding(.leading, 4)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tabs) { t in
                            tabButton(t, on: t.sub == selected)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onChange(of: selected) { _, s in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(s.isEmpty ? "main" : s, anchor: .center) }
                }
            }
        }
    }

    private func tabButton(_ t: CCStepsTabs.Tab, on: Bool) -> some View {
        let d = dot(t)
        return Button { tab = t.sub } label: {
            HStack(spacing: 5) {
                CCStepsDot(color: CCStepsLook.dotColor(d), hollow: d == .waiting).frame(width: 7, height: 7)
                Text(verbatim: CCStepsTabs.clip(t.text))
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(.system(size: 12, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? CCStepsLook.accent : CCStepsLook.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(on ? CCStepsLook.accent.opacity(0.14) : CCStepsLook.group))
            .overlay(Capsule().strokeBorder(on ? CCStepsLook.accent.opacity(0.6) : CCStepsLook.separator,
                                            lineWidth: on ? 1 : 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .id(t.id)
        .help(Text(verbatim: t.text + " · " + CCStepsLook.dotText(d)))
        .accessibilityLabel(Text(verbatim: t.text + "，" + CCStepsLook.dotText(d)))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// 选中子助手时 tab 栏下面一小段：「● 完成 · 后台 · 5 步 · general-purpose      12秒」＋ 完整描述（点开展开）。
    @ViewBuilder
    private func subCaption(_ t: CCStepsTabs.Tab) -> some View {
        let sp = record?.spawn(t.sub)
        let job = status.jobsByTu[t.sub]
        let bg = sp?.bg == true || job?.bg == true
        let badge = CCTurnSteps.taskBadge(st: job?.st, bg: bg, turnOver: !isLive)
        let look = CCStepsLook.status(badge.symbol)
        let n = CCStepsTabs.steps(jobN: job?.n, counted: record?.toolCount(sub: t.sub) ?? 0)
        let kind = (job?.kind.isEmpty == false ? job?.kind : sp?.kind) ?? ""
        let desc = (sp?.desc.isEmpty == false ? sp?.desc : job?.what) ?? ""
        let head: String = {
            var parts: [String] = ["子助手 \(t.label)", badge.text]
            if bg { parts.append("后台") }
            parts.append("\(n) 步")
            if !kind.isEmpty { parts.append(kind) }
            return parts.joined(separator: " · ")
        }()
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: look.name).foregroundStyle(look.color)
                Text(verbatim: head)
                    .lineLimit(1)
                    .foregroundStyle(CCStepsLook.secondary)
                Spacer(minLength: 6)
                if let job { CCJobElapsed(status: status, job: job, color: CCStepsLook.secondary, font: .system(size: 12).monospacedDigit()) }
            }
            .font(.system(size: 12).monospacedDigit())
            Text(verbatim: desc.isEmpty ? "（不知道谁派的 —— 可能是上一轮派出的后台子 agent）" : desc)
                .font(.system(size: 13))
                .foregroundStyle(desc.isEmpty ? CCStepsLook.tertiary : CCStepsLook.primary)
                .lineLimit(descExpanded ? nil : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { descExpanded.toggle() }
        }
        .padding(.horizontal, 4)
    }

    // MARK: 终端（每个打开过的 tab 一块，只显示选中的）

    /// 留着哪几块终端：打开过、而且这一轮里还有的，加上选中的。
    private static func shown(opened: [String], selected: String, labels: [String: String]) -> [String] {
        var keep = opened.filter { $0.isEmpty || labels[$0] != nil }
        if !keep.contains(selected) { keep.append(selected) }
        return keep
    }

    @ViewBuilder
    private func terminals(tabs: [CCStepsTabs.Tab], selected: String) -> some View {
        let labels = Dictionary(tabs.map { ($0.sub, $0.label) }, uniquingKeysWith: { a, _ in a })
        let keep = Self.shown(opened: opened, selected: selected, labels: labels)
        ZStack(alignment: .top) {
            ForEach(keep, id: \.self) { sub in
                let on = sub == selected
                CCStepsTerminal(slot: slot, log: route.log, sub: sub, isLive: isLive, waiting: waiting,
                                labels: labels, onSelect: { tab = $0 })
                    .opacity(on ? 1 : 0)
                    .allowsHitTesting(on)
                    .accessibilityHidden(!on)
                    // 藏着的那几块不让转圈 / 圆点每帧走（`ccRendering` 假 ⇒ 计时器退到一小时一次）
                    .environment(\.ccRendering, rendering && on)
                    .zIndex(on ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { if !opened.contains(selected) { opened.append(selected) } }
        .onChange(of: selected) { _, s in if !opened.contains(s) { opened.append(s) } }
    }
}

/// 子 agent 跑了多久：快照里的 `sec` ＋ 快照之后过去的秒数（还在当前快照里、而且在跑才往上走 ——
/// 后台子 agent 在派它那一轮结束后照样走；它不在当前快照里了就停在最后知道的数，不瞎走）。
private struct CCJobElapsed: View {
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
private struct CCStepsTerminal: View {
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
private struct CCTermDot: View {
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

/// 步骤页的标题：这一轮在干什么 ＋ 状态点 ＋ 开始时刻（12-14 晚，Chris：「这一轮一步、这一轮两步……看不出任何信息」）。
/// 步数不进标题（信息卡片里有）。iPhone 导航栏、Mac / iPad 步骤 tab 顶上那行、sidebar tab 上都用它。
@MainActor
struct CCTurnHeading {
    let title: String
    let dot: CCStepsTabs.Dot
    let start: Date?

    init(slot: CCRoomSlot, log: String, columns: Int = CCTurnTitle.pageColumns) {
        let status = slot.botStatus
        let r = status.records[log]
        let snap = status.snap
        let live = status.currentLog == log && snap?.on == true
        // 任务跟信息卡片「任务」那行同一个来源：按日志 id 认的那份为准，没有时才看说的是这一轮的快照。
        let liveTask = snap?.log == log ? (snap?.task ?? "") : ""
        let task = (r?.task.isEmpty == false ? r?.task : nil) ?? liveTask
        let settled = !live && (r?.complete == true || r?.endedAt != nil)
        // 服务端的概括式短标题优先（`Record.title`，按日志 id 记的；还没记上时看说的是这一轮的快照），没有就截断兜底。
        let liveTitle = snap?.log == log ? snap?.title : nil
        let serverTitle = (r?.title.isEmpty == false ? r?.title : nil) ?? liveTitle
        title = CCTurnTitle.pick(title: serverTitle, task: task, settled: settled, columns: columns)
        dot = r == nil && !live ? .unknown : CCStepsTabs.mainDot(status: r?.status ?? "", live: live)
        start = r?.startedAt
    }

    var startText: String? { start.map { CCTurnTitle.startText($0, now: .now) } }

    /// 读屏 / 悬停提示：「研究一下这个，在跑，21:51 开始」。
    var a11y: String {
        var p = [title, CCStepsLook.dotText(dot)]
        if let t = startText { p.append("\(t) 开始") }
        return p.joined(separator: "，")
    }
}

/// 标题前的状态点：在跑蓝点＋外圈呼吸（跟回复气泡步骤图标的角标同一个蓝、同一套呼吸；「减少动态效果」开着不呼吸），
/// 完成绿、出错红、被打断橘、不明灰。
struct CCTurnDot: View {
    let dot: CCStepsTabs.Dot
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ccRendering) private var rendering

    var body: some View {
        let color = CCStepsLook.dotColor(dot)
        ZStack {
            if dot == .running && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !rendering)) { ctx in
                    let b = CCStepsTabs.breath(at: ctx.date.timeIntervalSinceReferenceDate)
                    Circle()
                        .fill(color)
                        .frame(width: size * 1.8, height: size * 1.8)
                        .scaleEffect(b.scale)
                        .opacity(b.opacity)
                }
            }
            Circle().fill(color).frame(width: size, height: size)
        }
        .frame(width: size * 2.4, height: size * 2.4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 标题一行。`stacked`：iPhone 导航栏里排两行（标题 / 时刻），宽屏排一行（时刻靠右）。
struct CCTurnTitleLine: View {
    let heading: CCTurnHeading
    var stacked = false

    var body: some View {
        Group {
            if stacked {
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        CCTurnDot(dot: heading.dot)
                        Text(verbatim: heading.title)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            // 服务端标题晚到 1 秒左右：原地换字，不淡入淡出
                            .transaction { $0.animation = nil }
                    }
                    if let t = heading.startText {
                        Text(verbatim: t)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(CCStepsLook.secondary)
                    }
                }
            } else {
                HStack(spacing: 4) {
                    CCTurnDot(dot: heading.dot)
                    Text(verbatim: heading.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CCStepsLook.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .transaction { $0.animation = nil }
                    Spacer(minLength: 8)
                    if let t = heading.startText {
                        Text(verbatim: t)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(CCStepsLook.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .help(Text(verbatim: heading.a11y))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: heading.a11y))
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - 手机：同一个导航栈再推一层（原生右滑返回）

/// iPhone 推入的步骤页。谁来推：`CCPhonePageHost`（2026-12-14 sidebar 第一期起，原来的 `CCStepsPhoneHost` 扩成
/// 步骤 / 文件 / 浏览器三种页共用一个推入位置，一次只有一个，见 `CCSidebarContent.swift`）。
struct CCStepsPhonePage: View {
    let slot: CCRoomSlot
    let route: CCStepsRoute
    @State private var tab: String

    init(slot: CCRoomSlot, route: CCStepsRoute) {
        self.slot = slot
        self.route = route
        _tab = State(initialValue: route.sub)
    }

    var body: some View {
        let heading = CCTurnHeading(slot: slot, log: route.log)
        CCStepsPage(slot: slot, route: route, tab: $tab)
            // 返回按钮 / 长按返回菜单里用这个字；导航栏中间画的是下面 principal 那块（状态点 ＋ 标题 ／ 开始时刻）。
            .navigationTitle(Text(verbatim: heading.title))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // 导航栏跟页底同一个浅灰（微信二级页那样），不透出、不模糊；原来是聊天页输入行那个底色。
            .toolbarBackground(CCStepsLook.page, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            #endif
            .toolbar {
                ToolbarItem(placement: .principal) {
                    CCTurnTitleLine(heading: heading, stacked: true)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { copyAll() } label: {
                        Label { Text(verbatim: "复制全部") } icon: { Image(systemName: "doc.on.doc") }
                    }
                }
            }
    }

    /// 复制选中那个 tab 的全部步骤。
    private func copyAll() {
        CCStepsLook.copy(slot.botStatus.records[route.log]?.copyText(sub: tab) ?? "")
    }
}

// MARK: - Mac / iPad 宽屏

// 原来这里是 `CCStepsInspectorHost`（系统 `.inspector`，窄时盖在聊天页上）。2026-12-14 sidebar 第一期换成自定义分栏
// 里的步骤 tab（`CCSidebarPanel`，`CCRootView.macChatLayout` 排版）：`.inspector` 做不到不限宽、记宽度、全屏
// （设计稿 `docs/sidebar-design.md` §3.0）。`ccOpenSteps` 环境值保留，入口代码不用动；行为改成「开 / 聚焦 tab，不收起」（Q3）。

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
            // 这一轮（按这条回复对应的日志 id，不是最新那一轮）还有几个子助手在跑（2026-12-15）。
            // 主助手还在跑、拿不到这一轮的记录 ⇒ 什么都不画（规则见 `CCStepsTabs.entryBadge`）。
            let badge = slot.botStatus.entryBadge(log: turn.log)
            Button {
                openSteps(CCStepsRoute(log: turn.log, sub: "", title: "这一轮"))
            } label: {
                // 只放一颗图标，跟左边播放控制同大小同点击区。原来写「18 步 · 1分12秒 ›」，
                // 手机上气泡窄，排在五颗播放键后面被截成「1 步 · 1…」（Chris 2026-12-14 截图）。
                // 步数和耗时进详情页顶上的信息条看；Mac 悬停提示、读屏标签里也带着。
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(badge.busy ? CCStepsLook.blue : Self.tint)
                    .overlay(alignment: .topTrailing) {
                        CCStepsEntryBadge(badge: badge)
                            .offset(x: 7, y: -6)
                    }
                    .frame(width: CCHitRules.Reply.entry.width, height: CCHitRules.Reply.entry.height)
                    // 往左吃掉跟重播键之间空隙的一半（不留死区、不抢重播的点），手机上下再补到 44（`CCHitRules.Reply`）。
                    .ccHitOutset(CCHitRules.Reply.entryOutset(CCHitRules.current))
            }
            .buttonStyle(.plain)
            // Mac 上平时压淡；有子助手在跑 / 有红点时不压，不然角标也跟着淡得看不见。
            .opacity(Self.dimsWhenIdle && !hovering && !badge.busy && !badge.redDot ? 0.3 : 1)
            .help(Text(verbatim: badge.busy
                    ? "\(badge.running) 个子助手还在跑 · " + CCTurnSteps.entryLabel(tools: tools, duration: dur)
                    : CCTurnSteps.entryLabel(tools: tools, duration: dur)))
            .accessibilityLabel(Text(verbatim: CCStepsTabs.entryA11y(
                badge, idle: "查看这一轮的过程，\(tools) 步，\(CCTurnSteps.durationText(dur))")))
            .accessibilityHint(Text(verbatim: badge.busy || badge.redDot
                    ? "\(tools) 步，\(CCTurnSteps.durationText(dur))" : ""))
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

/// 步骤图标右上角：还有子助手在跑 ⇒ 蓝底白字的个数（跟 tab 栏「在跑」点同一个蓝）＋外面一圈呼吸；
/// 全部跑完但有出错 / 中断、还没点开看过 ⇒ 静态小红点；其余什么都不画。
///
/// 呼吸只在「减少动态效果」关着、而且这块在屏上（`ccRendering`）时走；开着就只画静态角标。
/// 输入栏「在跑的任务」按钮（`CCActiveTurnsButton`）也用它，数字换成在跑的轮次数。
struct CCStepsEntryBadge: View {
    let badge: CCStepsTabs.EntryBadge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ccRendering) private var rendering

    private static let size: CGFloat = 15

    var body: some View {
        if badge.busy {
            ZStack {
                if !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !rendering)) { ctx in
                        let b = CCStepsTabs.breath(at: ctx.date.timeIntervalSinceReferenceDate)
                        Circle()
                            .fill(CCStepsLook.blue)
                            .frame(width: Self.size, height: Self.size)
                            .scaleEffect(b.scale)
                            .opacity(b.opacity)
                    }
                }
                Text(verbatim: badge.countText)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 3.5)
                    .frame(minWidth: Self.size, minHeight: Self.size)
                    .background(Capsule().fill(CCStepsLook.blue))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else if badge.redDot {
            Circle()
                .fill(CCStepsLook.red)
                .frame(width: 8, height: 8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
