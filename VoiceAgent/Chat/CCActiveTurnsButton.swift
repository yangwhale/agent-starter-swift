import SwiftUI

#if os(iOS) || os(macOS)

/// 输入栏的「在跑的任务」按钮（2026-12-14 22:28 HKT，Chris：「右下角那个常用短语按钮，我从来都没用过，还占着一个好位置。
/// 把它换成步骤展开那种按钮……一点就展开一个列表，列出还有几个 turn 正在工作。点其中一个，效果跟点那个 turn 里
/// 蓝色带数字的按钮一样」）。
///
/// - 有轮次或子助手在跑：图标蓝；有子助手在跑：右上角蓝底数字（**在跑的子助手数**，跟右上角 sidebar 那颗一致，
///   在等人点名的不算；2026-12-30 前数的是轮次）＋外圈呼吸 —— 角标就是回复气泡步骤图标那个
///   （`CCStepsEntryBadge`），「减少动态效果」开着不呼吸；没有在跑的：图标灰、不挂角标。
/// - 点开：iPhone 底部 sheet（中等高度，可往上拉）；iPad、Mac 是 popover。
/// - 点某一行：走环境里的 `ccOpenSteps`（跟点回复下面那颗步骤图标同一个函数）—— Mac / iPad 开或聚焦 sidebar 里
///   那一轮的步骤 tab，iPhone 推入那一轮的步骤页；弹层同时关掉。
/// - 数据和「在跑」的判据全在 `CCActiveTurns`（离线测过），跟角标、sidebar 后台任务 tab 同一条。
///
/// 单独一个 View 读 `slot.botStatus`：`ChatInputView` 故意不订阅任何状态（见它顶上的注释），状态变了只重算这一颗。
struct CCActiveTurnsButton: View {
    enum Style { case phone, mac }

    let style: Style
    /// 点之前要做的事（手机：收键盘）
    var beforeOpen: () -> Void

    /// 显式写出来：下面有 `private` 的 `@State`，自动生成的逐成员构造器出不了本文件。
    init(style: Style, beforeOpen: @escaping () -> Void = {}) {
        self.style = style
        self.beforeOpen = beforeOpen
    }

    @Environment(CCRoomSlot.self) private var slot
    @Environment(\.ccWide) private var wide
    @Environment(\.ccOpenSteps) private var openSteps
    @State private var presented = false
    /// iPhone：sheet 关干净了再推步骤页（sheet 还在时推导航会被盖住 / 撞动画）。
    @State private var pendingRoute: CCStepsRoute?

    /// iPhone 窄屏用 sheet，iPad（宽屏）和 Mac 用 popover。
    private var usesSheet: Bool {
        #if os(iOS)
            !wide
        #else
            false
        #endif
    }

    var body: some View {
        let g = slot.botStatus.activeTurns()
        let n = g.badge
        Button {
            beforeOpen()
            presented = true
        } label: {
            icon(busy: g.busy)
                .overlay(alignment: .topTrailing) {
                    CCStepsEntryBadge(badge: CCStepsTabs.EntryBadge(running: n))
                        .offset(x: style == .phone ? 6 : 7, y: -6)
                }
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: n > 0 ? "\(n) 个子助手在跑" : "在跑的任务"))
        .accessibilityLabel(Text(verbatim: CCActiveTurns.buttonA11y(n)))
        .modifier(Presenter(usesSheet: usesSheet, presented: $presented, onDismiss: flushPending) {
            CCActiveTurnsList(slot: slot, canOpen: openSteps != nil) { open($0) }
        })
    }

    @ViewBuilder
    private func icon(busy: Bool) -> some View {
        switch style {
        case .phone:
            // 跟左右两颗（键盘 / ＋）同大小的描边圆圈；忙时圈和图标一起变蓝。
            let tint: Color = busy ? CCStepsLook.blue : .fg0
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .overlay(Circle().strokeBorder(tint, lineWidth: 1.4))
                // 原来 inset -7（44×44），跟右边笑脸只隔 10 ⇒ 重叠 4pt 抢点；现在两颗中间对半分（`CCHitRules.Phone`）。
                .ccHitOutset(CCHitRules.Phone.activeTurns)
        case .mac:
            #if os(macOS)
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(busy ? CCStepsLook.blue : CCMacLook.icon)
                    .ccHitArea(CCHitRules.Composer.layout, hover: true)
            #else
                EmptyView()
            #endif
        }
    }

    private func open(_ log: String) {
        let route = CCStepsRoute(log: log, sub: "", title: "这一轮")
        if usesSheet {
            pendingRoute = route
            presented = false
        } else {
            presented = false
            openSteps?(route)
        }
    }

    private func flushPending() {
        guard let r = pendingRoute else { return }
        pendingRoute = nil
        openSteps?(r)
    }

    /// sheet（iPhone）或 popover（iPad / Mac）。
    private struct Presenter<Panel: View>: ViewModifier {
        let usesSheet: Bool
        @Binding var presented: Bool
        let onDismiss: () -> Void
        @ViewBuilder let panel: () -> Panel

        func body(content: Content) -> some View {
            if usesSheet {
                content.sheet(isPresented: $presented, onDismiss: onDismiss) {
                    panel().presentationDetents([.medium, .large])
                }
            } else {
                content.popover(isPresented: $presented, arrowEdge: .top) {
                    panel()
                        .frame(width: 360)
                        .frame(minHeight: 120, idealHeight: 420, maxHeight: 560)
                        #if os(iOS)
                        .presentationCompactAdaptation(.popover)
                        #endif
                }
            }
        }
    }
}

/// 弹出来的那个列表：上面「在跑」全列（开始时刻倒序），下面「最近完成」最多 5 条（在跑超过 5 条时默认收起）。
private struct CCActiveTurnsList: View {
    let slot: CCRoomSlot
    let canOpen: Bool
    let onOpen: (String) -> Void
    /// nil ＝ 按规则（在跑超过 5 条收起）；点过之后按用户的
    @State private var recentOpen: Bool?

    init(slot: CCRoomSlot, canOpen: Bool, onOpen: @escaping (String) -> Void) {
        self.slot = slot
        self.canOpen = canOpen
        self.onOpen = onOpen
    }

    private var status: CCBotStatus { slot.botStatus }

    var body: some View {
        // 每秒刷一次「已跑多久」；只有这一块在屏上时走。
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let g = status.activeTurns()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if g.isEmpty {
                        Text(verbatim: CCActiveTurns.emptyText)
                            .font(.system(size: 13))
                            .foregroundStyle(CCStepsLook.tertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                    if !g.running.isEmpty {
                        header("在跑 · \(g.running.count)")
                        rows(g.running, now: ctx.date)
                    }
                    if let note = CCActiveTurns.unattributedText(g.unattributed) {
                        Text(verbatim: note)
                            .font(.system(size: 11))
                            .foregroundStyle(CCStepsLook.tertiary)
                    }
                    if !g.recent.isEmpty {
                        let open = recentOpen ?? !CCActiveTurns.recentCollapsed(running: g.running.count)
                        Button {
                            recentOpen = !open
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: "最近完成 · \(g.recent.count)")
                                Image(systemName: open ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CCStepsLook.secondary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: "最近完成，\(g.recent.count) 个，\(open ? "已展开" : "已收起")"))
                        if open { rows(g.recent, now: ctx.date) }
                    }
                }
                .padding(16)
            }
        }
        .background(CCStepsLook.page)
        .task { await fetchMissingTitles() }
    }

    private func header(_ s: String) -> some View {
        Text(verbatim: s)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(CCStepsLook.secondary)
    }

    private func rows(_ rs: [CCActiveTurns.Row], now: Date) -> some View {
        VStack(spacing: 0) {
            ForEach(rs) { r in
                row(r, now: now)
                if r.id != rs.last?.id {
                    Rectangle().fill(CCStepsLook.separator).frame(height: 0.5).padding(.leading, 34)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CCStepsLook.group))
    }

    private func row(_ r: CCActiveTurns.Row, now: Date) -> some View {
        Button {
            onOpen(r.log)
        } label: {
            HStack(alignment: .center, spacing: 8) {
                CCTurnDot(dot: r.dot)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: r.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(CCStepsLook.primary)
                        .lineLimit(1)
                    Text(verbatim: CCActiveTurns.statusText(r))
                        .font(.system(size: 12))
                        .foregroundStyle(r.running ? CCStepsLook.blue : CCStepsLook.secondary)
                        .lineLimit(1)
                    Text(verbatim: CCActiveTurns.timeText(r, now: now))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(CCStepsLook.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CCStepsLook.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpen)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: CCActiveTurns.rowA11y(r, now: now)))
        .accessibilityHint(Text(verbatim: "打开这一轮的步骤"))
    }

    /// 「最近完成」里只有 `TurnRef`、内存里没有记录的（重开过 App）：拉一次完整版，标题就能换成服务端的概括式标题。
    /// 最多 5 条，拉过拉不到的不再拉。
    private func fetchMissingTitles() async {
        let logs = status.activeTurns().recent.map(\.log)
            .filter { status.records[$0] == nil && !status.fetchFailed.contains($0) }
        for log in logs { await status.fetch(log: log) }
    }
}

#endif
