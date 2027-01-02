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

extension View {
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
