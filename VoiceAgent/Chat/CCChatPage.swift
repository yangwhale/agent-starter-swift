import SwiftUI

/// 新聊天页（`CCChatPipeline` 开着时 `AppView.chatStack` 用它）：iOS 是 UIKit 列表（输入栏由列表托管、钉在键盘上），
/// Mac 本期是 SwiftUI 列表接同一个仓库（设计稿 §4.3「Mac」，S5–S7 本期豁免）。点引用跳回原消息也在这里接：
/// 只按 id 找（G3），本机没有就弹小页，列表不动。
struct CCChatPage<Composer: View>: View {
    let slot: CCRoomSlot
    /// 输入栏那块要整个换掉的时机（见 `CCChatTimelineView.composerKey`）。
    var composerKey: AnyHashable = 0
    @ViewBuilder let composer: () -> Composer
    @State private var missing: CCQuoteSheetItem?

    var body: some View {
        Group {
            #if os(iOS)
                CCChatTimelineView(slot: slot, composerKey: composerKey, composer: composer)
                    .ignoresSafeArea(.keyboard)
            #else
                VStack(spacing: 0) {
                    CCChatListMac(slot: slot)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    composer()
                }
            #endif
        }
        .onChange(of: slot.quoteJump) { _, q in
            guard let q else { return }
            slot.quoteJump = nil
            #if os(iOS)
                if !q.id.isEmpty, CCChatListRegistry.controller(slot.name)?.jump(to: q.id) == true { return }
            #else
                if !q.id.isEmpty, slot.feed.store.item(q.id) != nil {
                    slot.feed.macJump = q.id
                    return
                }
            #endif
            missing = CCQuoteSheetItem(quote: q)
        }
        .sheet(item: $missing) { item in
            CCQuoteMissingSheet(slot: slot, quote: item.quote)
        }
    }
}

#if os(macOS)
    /// Mac 本期的列表：SwiftUI 懒列表、底部锚点，数据只读仓库（每一行一个 id、按 oseq 排）。
    /// 往上翻着时新消息会把内容往上推（SwiftUI 列表挡不住，S5–S7 本期豁免，第二期换 `NSCollectionView`）。
    struct CCChatListMac: View {
        let slot: CCRoomSlot
        @State private var width: CGFloat = 0
        @State private var flash: String?
        @State private var scrollState = CCMacChatScrollState()
        @State private var userScrolling = false
        @State private var lastSeenLocal = 0
        @State private var jumpToken = 0
        /// 右键浮层（含表情浮条）：跟老界面一样挂在整个聊天区上（SwiftUI 列表，坐标系连得上）。
        @State private var menuHost = CCMessageMenuHost()

        private static let bottomAnchorID = "__cc_mac_chat_bottom__"

        var body: some View {
            let feed = slot.feed
            _ = feed.revision
            // 行的值本身进 ForEach 数据（`CCChatDisplayRow`）：只改状态的那一行也会重画（Chris 12-17 15:46）
            let rows = feed.store.displayRows()
            let lastRow = rows.last
            return ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        LazyVStack(spacing: 3 * .grid) {
                            ForEach(rows) { r in
                                CCChatRowView(item: r.item, slot: slot, chatWidth: width,
                                              showTime: r.showTime, flash: flash == r.id)
                                    .id(r.id)
                            }
                        }
                        .padding(.top, 2 * .grid)
                        Color.clear
                            .frame(height: 2 * .grid + CCHitRules.listBottomGap)
                            .id(Self.bottomAnchorID)
                    }
                }
                .defaultScrollAnchor(.bottom)
                // 内容 / 可视区变大变小（最后一行多出「已取消 · 重发 · 删除」、卡片出现消失）时也按底部对齐
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .onScrollGeometryChange(for: CCMacChatScrollState.Geometry.self) { g in
                    CCMacChatScrollState.Geometry(
                        offsetY: Double(g.contentOffset.y),
                        contentHeight: Double(g.contentSize.height),
                        containerHeight: Double(g.containerSize.height),
                        insetTop: Double(g.contentInsets.top),
                        insetBottom: Double(g.contentInsets.bottom)
                    )
                } action: { old, new in
                    if scrollState.geometryChanged(old: old, new: new, userScrolling: userScrolling) == .scrollToBottom {
                        proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    userScrolling = (phase == .interacting || phase == .decelerating)
                    if phase != .idle {
                        menuHost.dismiss()
                        CCBubbleSelection.clearActive()
                    }
                }
                .onChange(of: lastRow?.id) { _, id in
                    guard id != nil else { return }
                    let local = lastRow?.item.local ?? 0
                    let isLocalSend = local > lastSeenLocal
                    if isLocalSend { lastSeenLocal = local }
                    if scrollState.tailChanged(isLocalSend: isLocalSend) == .scrollToBottom {
                        proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                    }
                }
                // 卡片出现 / 消失跟这里同一个事务：贴底就当场滚到底，不让卡片先盖住最后一条再被顶出来
                .onChange(of: CCWorkingStrip.shows(slot.botStatus)) { _, _ in
                    if scrollState.workingCardChanged() == .scrollToBottom {
                        proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                    }
                }
                .onChange(of: slot.name) { _, _ in
                    scrollState.resetForRoomSwitch()
                    lastSeenLocal = rows.map(\.item.local).max() ?? 0
                    proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                }
                .onChange(of: jumpToken) { _, _ in
                    if scrollState.jumpToBottom() == .scrollToBottom {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                        }
                    }
                }
                .onAppear {
                    lastSeenLocal = rows.map(\.item.local).max() ?? 0
                    proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                }
                .onChange(of: feed.macJump) { _, id in
                    guard let id else { return }
                    feed.macJump = nil
                    scrollState.jumpToMessage()
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                    flash = id
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(900))
                        if flash == id { flash = nil }
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if scrollState.showsJumpButton {
                    Button {
                        jumpToken += 1
                    } label: {
                        Image(systemName: "chevron.down.2")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CCMacLook.icon)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(CCMacLook.composer))
                            .overlay(Circle().strokeBorder(CCMacLook.composerBorder, lineWidth: 1))
                            .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help(Text(verbatim: "回到最新"))
                    .accessibilityLabel(Text(verbatim: "回到最新"))
                    .accessibilityIdentifier("cc.toBottom")
                    .padding(.trailing, 14)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                }
            }
            .environment(\.ccMessageMenuHost, menuHost)
            .coordinateSpace(.named(CCMessageMenuHost.space))
            .overlay { CCMessageMenuOverlay(host: menuHost) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
#endif

/// 「处理中」卡片（新聊天页）：不进列表，固定在输入栏上方（设计稿 §0.1「不是行」那张表）。bot 不在干活时不占高度；
/// 在干活时**一出现就是固定高度**（`CCWorkingCardRules`，Chris 12-19 21:35），步骤多了只在卡片里滚，不长高。
/// 能拿到这一轮的日志 id 时整张可点，进步骤详情页（同老界面）。
struct CCWorkingStrip: View {
    let slot: CCRoomSlot
    @Environment(\.ccOpenSteps) private var openSteps
    /// 长按 / 右键选了「停止这一轮」：卡片先显示「正在停止…」，服务端确认后随 `cc.status` 变空闲消失。
    @State private var stopping = false
    /// 停止失败 / 当时没有在跑的一轮：卡片上方一行提示，几秒后消失。
    @State private var stopNote: String?
    /// 输入栏那一列的宽（＝聊天列表的宽：Mac 同一个 VStack、iOS 托管控制器左右贴边）。卡片宽按它算。
    /// 卡片不在时也量（外层一直在），卡片一出现就是对的宽，不先按上限画一帧。
    @State private var columnWidth: CGFloat = 0
    @Environment(\.ccWide) private var wide

    /// 卡片在不在（Mac 列表靠它在同一个事务里让位，见 `CCMacChatScrollState.workingCardChanged`）。
    static func shows(_ st: CCBotStatus) -> Bool { st.snap?.on == true }

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
    }

    /// 卡片宽：**跟 bot 回复气泡同一个函数**（Chris 12-19 21:47「它不应该跟大家说话的那个气泡框一个规则吗？
    /// 别超过，宽度大家都一样」）。气泡是内容短就收窄，卡片流水一直在变、跟着收会来回抖，所以固定取最大宽；
    /// 窗口变窄时跟气泡一起变窄。Mac / iPad 两栏 ＝ min(列宽 × 0.64, 730, 列宽 − 138/116)，iPhone ＝ 列宽 − 116。
    private var cardWidth: CGFloat { CCChatRowView.bubbleOuterMax(chatWidth: columnWidth, wide: wide) }

    @ViewBuilder
    private var content: some View {
        let st = slot.botStatus
        if let note = stopNote {
            Text(verbatim: note)
                .font(.system(size: 12))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4 * .grid)
                .accessibilityIdentifier("cc.working.note")
        }
        if Self.shows(st) {
            let log = st.currentLog.flatMap { $0 == st.snap?.log ? $0 : nil }
            Group {
                if let log, let openSteps {
                    Button {
                        openSteps(CCStepsRoute(log: log, sub: "", title: "本轮"))
                    } label: {
                        card(openable: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    card(openable: false)
                }
            }
            // 固定取气泡最大宽、左边跟 bot 气泡对齐（让出头像位）；宽度还没量到（iPhone 上是 ∞）就先撑满
            .frame(width: cardWidth.isFinite ? cardWidth : nil)
            .overlay {
                if stopping {
                    RoundedRectangle(cornerRadius: CCWorkingCard.cornerRadius, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(Label("正在停止这一轮…", systemImage: "stop.circle").font(.system(size: 14, weight: .medium)))
                        .accessibilityIdentifier("cc.working.stopping")
                }
            }
            // 长按（iOS）/ 右键（Mac）：系统菜单，一项红色「停止这一轮」，写清楚后台任务不受影响
            .contextMenu {
                if slot.feed.serverSupportsStop {
                    Button(role: .destructive) { stop() } label: {
                        Label("停止这一轮", systemImage: "stop.circle")
                    }
                    Text(verbatim: "只停当前正在跑的这一轮，后台任务不受影响")
                } else {
                    // 这个 bot 的服务端还没有 cc.turn.stop（caps 里没有 stop）：原来菜单是空的，Mac 右键像没反应
                    // （Chris 12-17 16:10 在 hulk 房间，hulk 还是 6c5782a）。给一行灰字说清楚。
                    Button {} label: { Label("停止这一轮（这个 bot 的服务端版本太旧，还不支持）", systemImage: "stop.circle") }
                        .disabled(true)
                }
            }
            .accessibilityIdentifier("cc.working")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, CCChatRowView.bubbleLeading)
            .padding(.trailing, CCChatRowView.sideInset)
            .padding(.vertical, .grid)
            .onChange(of: st.snap?.on) { _, on in if on != true { stopping = false } }
        }
    }

    private func stop() {
        guard !stopping else { return }
        stopping = true
        CCHaptics.messageMenu()
        let feed = slot.feed
        Task { @MainActor in
            let r = await feed.stopTurn()
            switch r {
            case .stopped:
                // 卡片随 `cc.status` 变空闲消失；10 秒还没消失就撤掉「正在停止」、提示一句
                try? await Task.sleep(for: .seconds(10))
                if stopping { stopping = false; note("停止指令已发出，bot 还没停下来") }
            case .idle:
                stopping = false
                note("当前没有正在跑的一轮")
            case let .failed(why):
                stopping = false
                note("没停下来：\(why)")
            }
        }
    }

    private func note(_ s: String) {
        stopNote = s
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if stopNote == s { stopNote = nil }
        }
    }

    private func card(openable: Bool) -> some View {
        CCWorkingCard(status: slot.botStatus, openable: openable)
            .contentShape(Rectangle())
    }
}
