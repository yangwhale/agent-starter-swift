import SwiftUI

// 消息的长按（iOS / iPadOS）/ 右键（Mac）浮层 —— 12-16 二次返工，照飞书（docs/quote-design.md §11）。
//
// 不用系统 `.contextMenu`：它的样子固定是「预览卡片 ＋ 模糊背景 ＋ 远处一列菜单」，做不出飞书 / 微信那种
// 贴着消息弹出的卡片（Chris 12-16 11:32 iPad 实拍对比）。现在：
//   - 气泡**原地不动**，只在上面盖一层淡蓝高亮；背景不模糊、不缩放；
//   - 卡片画在聊天区的 `.overlay` 里，锚在气泡上（Mac 锚在鼠标点上），下面放不下翻到上面
//     （摆放规则在 `CCMessageMenuRules.place`，离线测过）；
//   - 卡片从上到下：表情一排（服务端支持表情回应才有，现在没有）→ 一行大按钮（引用 · 拷贝 · 选择文字）
//     → 列表项（比如「定位到原消息」）；
//   - 点卡片外面、滚动、聊天区变宽变窄（转屏 / 拖窗口）都关；Mac / 外接键盘按 Esc 也关。
//
// 结构上借的是 exyte/Chat 的 `MessageMenu`（不截图、在浮层里按原位置摆）和 Signal 的
// `ContextMenuController`（卡片当成锚在气泡某条边上的附件）。我们比它们更省：气泡本身不搬、不重画，
// 只读它在聊天区里的位置（`onGeometryChange` 写进一个盒子，只有浮层读它）。
// 没有截图，所以也就不存在「截到倒置层、字上下颠倒」的问题。

/// 聊天区里那一个浮层的状态。`ChatView` 持有一份，经环境传给每个气泡。
@Observable
final class CCMessageMenuHost {
    /// 气泡位置和浮层共用的坐标系（挂在 `ChatView` 最外层）。
    static let space = "cc.chat.menu"

    struct Request: Identifiable {
        let id = UUID()
        /// 被按的那个气泡（活的：气泡挪了 —— 键盘弹起、流式回复变长 —— 高亮和卡片跟着走）。
        let anchor: CCMenuAnchorBox
        /// Mac 右键时鼠标在聊天区里的位置；卡片锚在这个点上。iOS 为 nil（锚在气泡上）。
        let point: CGPoint?
        let actions: [CCMenuAction]
        /// 表情回应。nil ＝ 不画表情那一排（服务端 `cc.caps` 没有 `react` 时必须是 nil，见 `CCMessageMenuRules.supportsReact`）。
        let react: ((String) -> Void)?
        /// true ＝ 只弹横排表情浮条（编辑菜单 / 右键菜单里点了「表情回应」，§13.6），不画卡片。
        var bar = false
        /// 这条已经点过的表情：浮条上画选中态，再点一下撤回。
        var reacted: [String] = []
    }

    var current: Request?

    func present(_ r: Request) {
        withAnimation(.snappy(duration: 0.18)) { current = r }
    }

    /// 在气泡上方弹横排表情浮条（§13.6）。iOS 编辑菜单 / Mac 右键菜单里的「表情回应」都走这里，三端同一套。
    func presentReactions(anchor: CCMenuAnchorBox, react: @escaping (String) -> Void, reacted: [String]) {
        present(.init(anchor: anchor, point: nil, actions: [], react: react, bar: true, reacted: reacted))
    }

    func dismiss() {
        guard current != nil else { return }
        withAnimation(.easeOut(duration: 0.12)) { current = nil }
    }
}

/// 一个气泡在聊天区里的位置。气泡自己只写不读（不因滚动重画），浮层读它。
@Observable
final class CCMenuAnchorBox {
    var rect: CGRect = .zero
}

extension EnvironmentValues {
    /// 消息浮层。nil ＝ 不在聊天页里（退回系统菜单，见 `ccMessageMenu`）。
    @Entry var ccMessageMenuHost: CCMessageMenuHost? = nil
}

extension View {
    /// 给整个气泡挂长按（iOS）/ 右键（Mac）浮层。`actions` 为空就什么都不挂。
    ///
    /// - iOS / iPadOS：按住 0.35 秒（挪动超过 10pt 算在滚动），轻震一下，弹浮层。
    /// - Mac：一层只接右键的 AppKit 视图（`CCRightClickMenu`）：左键、拖选、悬停照旧穿透给气泡里可选的字，
    ///   右键 / Control-点按在鼠标处弹浮层。
    /// - 读屏：不用长按，动作直接挂成 VoiceOver 的「操作」转子。
    func ccMessageMenu(_ actions: [CCMenuAction], react: ((String) -> Void)? = nil) -> some View {
        modifier(CCMessageMenuModifier(actions: actions, react: react))
    }
}

private struct CCMessageMenuModifier: ViewModifier {
    let actions: [CCMenuAction]
    let react: ((String) -> Void)?
    @Environment(\.ccMessageMenuHost) private var host
    @State private var box = CCMenuAnchorBox()

    func body(content: Content) -> some View {
        if actions.isEmpty {
            content
        } else if let host {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CCMessageMenuHost.space)) } action: { box.rect = $0 }
            #if os(macOS)
                .overlay {
                    CCRightClickMenu(actions: actions) { local in
                        let r = box.rect
                        host.present(.init(anchor: box, point: CGPoint(x: r.minX + local.x, y: r.minY + local.y),
                                           actions: actions, react: react))
                    }
                }
            #else
                // 高优先级：手指按在气泡里的按钮上（语音气泡整个是按钮、回复里的播放键）也能长按出浮层；
                // 短按照旧交给按钮（长按没满 0.35 s 就失败，按钮的点按照常生效）。照 Stream 的
                // `MessageActionsGestureModifier`：iOS 18 起才这样挂，iOS 17 上它会抢走 ScrollView 的拖动（部署目标 26）。
                .highPriorityGesture(
                    LongPressGesture(minimumDuration: CCMessageMenuRules.pressDuration,
                                     maximumDistance: CCMessageMenuRules.pressSlop)
                        .onEnded { _ in
                            CCHaptics.messageMenu()
                            host.present(.init(anchor: box, point: nil, actions: actions, react: react))
                        }
                )
            #endif
                .accessibilityActions {
                    ForEach(actions) { a in Button(a.title, action: a.run) }
                }
        } else {
            // 聊天页以外（理论上没有调用点）：退回系统菜单，不画预览。
            #if os(macOS)
                content.overlay { CCRightClickMenu(actions: actions) }
            #else
                content.contextMenu { CCMenuButtons(actions: actions) }
            #endif
        }
    }
}

// MARK: - 浮层

/// 盖在聊天区上的那一层：点空白关闭的透明底、气泡上的高亮、锚定的卡片。没有请求时什么都不画、不拦事件。
struct CCMessageMenuOverlay: View {
    let host: CCMessageMenuHost

    var body: some View {
        if let r = host.current {
            let bubble = r.anchor.rect
            ZStack(alignment: .topLeading) {
                // 点外面 / 在外面拖一下（想滚动）都关
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { host.dismiss() }
                    .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in host.dismiss() })
                    .accessibilityHidden(true)
                // 被按的那条原地高亮（照飞书：气泡不搬、不放大、不截图）
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
                    .frame(width: max(0, bubble.width), height: max(0, bubble.height))
                    .offset(x: bubble.minX, y: bubble.minY)
                    .allowsHitTesting(false)
                CCMenuPlacementLayout(anchor: r.point.map { CGRect(origin: $0, size: .zero) } ?? bubble,
                                      gap: r.point == nil ? 8 : 2, bar: r.bar) {
                    Group {
                        if r.bar, let react = r.react {
                            CCReactionBar(reacted: r.reacted, close: host.dismiss, pick: react)
                        } else {
                            CCMessageMenuCard(request: r, close: host.dismiss)
                        }
                    }
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .transition(.opacity)
        }
    }
}

/// 把卡片摆到 `CCMessageMenuRules.place` 算出来的位置。自己占满整个聊天区（不拦事件，只有卡片接点击）。
private struct CCMenuPlacementLayout: Layout {
    var anchor: CGRect
    var gap: CGFloat
    /// 表情浮条：宽按 `CCReactionRules.barWidth`，先放气泡上面（放不下翻下面）。卡片照旧先下后上。
    var bar = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let cw = Double(bounds.width)
        let w = CGFloat(bar ? CCReactionRules.barWidth(container: cw) : CCMessageMenuRules.cardWidth(container: cw))
        let h = card.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
        let p = CCMessageMenuRules.place(anchor: anchor, card: CGSize(width: w, height: h),
                                         container: bounds.size, gap: Double(gap), preferAbove: bar)
        card.place(at: CGPoint(x: bounds.minX + p.origin.x, y: bounds.minY + p.origin.y), anchor: .topLeading,
                   proposal: ProposedViewSize(width: w, height: h))
    }
}

/// 卡片本身（照飞书 iPad：表情一排 → 一行大方块按钮 → 列表项）。
private struct CCMessageMenuCard: View {
    let request: CCMessageMenuHost.Request
    let close: () -> Void

    var body: some View {
        let tiles = request.actions.filter { !$0.row }
        let rows = request.actions.filter(\.row)
        VStack(spacing: 0) {
            if let react = request.react {
                reactionRow(react)
                if !tiles.isEmpty || !rows.isEmpty { Divider() }
            }
            if !tiles.isEmpty {
                HStack(spacing: 8) {
                    ForEach(tiles) { a in tile(a) }
                }
                .padding(10)
            }
            if !rows.isEmpty {
                if !tiles.isEmpty { Divider() }
                VStack(spacing: 0) {
                    ForEach(rows) { a in row(a) }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.gray.opacity(0.18), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.16), radius: 18, x: 0, y: 6)
        // Esc（Mac / iPad 外接键盘）关
        .background {
            Button("", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }

    private func fire(_ a: CCMenuAction) {
        close()
        a.run()
    }

    /// 一个大方块：上面图标、下面字（飞书的「回复 · 转发 · 创建话题 · 复制」那一行）。
    private func tile(_ a: CCMenuAction) -> some View {
        Button { fire(a) } label: {
            VStack(spacing: 6) {
                Image(systemName: a.symbol)
                    .font(.system(size: 20))
                    .frame(height: 24)
                Text(verbatim: a.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.gray.opacity(0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: a.title))
    }

    /// 列表项（飞书的「多选 · 标记 · Pin …」那几行）。
    private func row(_ a: CCMenuAction) -> some View {
        Button { fire(a) } label: {
            HStack(spacing: 12) {
                Image(systemName: a.symbol)
                    .font(.system(size: 16))
                    .frame(width: 22)
                Text(verbatim: a.title)
                    .font(.system(size: 15))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 表情一排（7 个常用 ＋「…」）。只有服务端支持表情回应才会画（`request.react != nil`）。
    private func reactionRow(_ react: @escaping (String) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(CCMessageMenuRules.reactions, id: \.self) { e in
                Button {
                    close()
                    react(e)
                } label: {
                    CCEmojiGlyph(emoji: e, size: 24, box: 32)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "回应 \(e)"))
            }
            // 「…」展开更多表情：第二期（跟表情回应一起做）。先占位置、不可点。
            Image(systemName: "ellipsis")
                .font(.system(size: 16))
                .foregroundStyle(.tertiary)
                .frame(width: 32, height: 40)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }
}

// MARK: - 横排表情浮条（12-16 第二期，§13.6）

/// 照飞书 / 微信 / iMessage Tapback：一排 7 个常用表情（第二期加 ✅）＋ 最右「+」，点「+」在下面展开 12 个的网格。
/// 点过的表情底下垫一个浅灰圆 ＋ 淡强调色描边（选中态，第二期改，§13.7），再点一下 ＝ 撤回（`toggleReaction` 本来就是开关）。点了就关；点外面由浮层关。
/// 自己画、不走系统子菜单 —— 系统子菜单在 iPhone / iPad 上被我们「点别处取消选择」的点按误关（§13.6 根因）。
private struct CCReactionBar: View {
    let reacted: [String]
    let close: () -> Void
    let pick: (String) -> Void
    @State private var expanded = false

    var body: some View {
        let cell = CGFloat(CCReactionRules.barCell)
        let gap = CGFloat(CCReactionRules.barGap)
        VStack(spacing: 4) {
            HStack(spacing: gap) {
                ForEach(CCReactionRules.common, id: \.self) { e in emoji(e) }
                Button {
                    withAnimation(.snappy(duration: 0.18)) { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "plus")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: cell)
                        .background(Circle().fill(Color.gray.opacity(0.12)).frame(width: cell - 8, height: cell - 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: expanded ? "收起更多表情" : "更多表情"))
            }
            if expanded {
                Divider()
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: CCReactionRules.gridColumns),
                              spacing: gap) {
                        ForEach(CCReactionRules.more, id: \.self) { e in emoji(e) }
                    }
                }
                .frame(height: 3 * (cell + gap))
                .transition(.opacity)
            }
        }
        .padding(CGFloat(CCReactionRules.barPad))
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: expanded ? 14 : cell / 2 + 6, style: .continuous).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: expanded ? 14 : cell / 2 + 6, style: .continuous)
            .strokeBorder(Color.gray.opacity(0.18), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 4)
        // Esc（Mac / iPad 外接键盘）关
        .background {
            Button("", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }

    private func emoji(_ e: String) -> some View {
        let on = CCReactionRules.isOn(e, reacted: reacted)
        let cell = CGFloat(CCReactionRules.barCell)
        let d = CGFloat(CCReactionRules.barSelectedDiameter(cell: CCReactionRules.barCell))
        return Button {
            close()
            pick(e)
        } label: {
            // 选中态跟气泡底下的胶囊一个风格（§13.7）：浅灰底 ＋ 淡强调色细描边，不再是蓝底。
            // 圈和表情叠在同一个 ZStack 里、表情放进见方框居中（`CCEmojiGlyph`），两者中心重合。
            ZStack {
                if on {
                    Circle().fill(Color.primary.opacity(0.07))
                        .overlay(Circle().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1))
                        .frame(width: d, height: d)
                }
                CCEmojiGlyph(emoji: e, size: 24, box: Double(d))
            }
            .frame(maxWidth: .infinity, minHeight: cell)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: CCReactionRules.barLabel(e, on: on)))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
