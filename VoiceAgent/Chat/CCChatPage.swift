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
        /// 右键浮层（含表情浮条）：跟老界面一样挂在整个聊天区上（SwiftUI 列表，坐标系连得上）。
        @State private var menuHost = CCMessageMenuHost()

        var body: some View {
            let feed = slot.feed
            _ = feed.revision
            let store = feed.store
            let ids = store.ids
            return ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3 * .grid) {
                        ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                            if let it = store.item(id) {
                                let prev = i > 0 ? store.item(ids[i - 1]) : nil
                                CCChatRowView(item: it, slot: slot, chatWidth: width,
                                              showTime: prev == nil || it.ts - (prev?.ts ?? 0) > 300,
                                              flash: flash == id)
                                    .id(id)
                            }
                        }
                    }
                    .padding(.vertical, 2 * .grid)
                }
                .defaultScrollAnchor(.bottom)
                .onScrollPhaseChange { _, phase in
                    if phase != .idle {
                        menuHost.dismiss()
                        CCBubbleSelection.clearActive()
                    }
                }
                .onChange(of: ids.last) { _, last in
                    if let last { proxy.scrollTo(last, anchor: .bottom) }
                }
                .onAppear { if let last = ids.last { proxy.scrollTo(last, anchor: .bottom) } }
                .onChange(of: feed.macJump) { _, id in
                    guard let id else { return }
                    feed.macJump = nil
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                    flash = id
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(900))
                        if flash == id { flash = nil }
                    }
                }
            }
            .environment(\.ccMessageMenuHost, menuHost)
            .coordinateSpace(.named(CCMessageMenuHost.space))
            .overlay { CCMessageMenuOverlay(host: menuHost) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
#endif

/// 「处理中」卡片（新聊天页）：不进列表，固定在输入栏上方（设计稿 §0.1「不是行」那张表）。bot 不在干活时不占高度。
/// 能拿到这一轮的日志 id 时整张可点，进步骤详情页（同老界面）。
struct CCWorkingStrip: View {
    let slot: CCRoomSlot
    @Environment(\.ccOpenSteps) private var openSteps

    var body: some View {
        let st = slot.botStatus
        if st.snap?.on == true {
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
            .padding(.horizontal, 3 * .grid)
            .padding(.vertical, .grid)
        }
    }

    private func card(openable: Bool) -> some View {
        CCWorkingCard(status: slot.botStatus, openable: openable)
            .padding(.horizontal, 3 * .grid)
            .padding(.vertical, 2 * .grid)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
    }
}
