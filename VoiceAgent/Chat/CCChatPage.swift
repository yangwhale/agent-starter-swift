import SwiftUI

/// 新聊天页（`CCChatPipeline` 开着时 `AppView.chatStack` 用它）：iOS 是 UIKit 列表（输入栏由列表托管、钉在键盘上），
/// Mac 本期是 SwiftUI 列表接同一个仓库（设计稿 §4.3「Mac」，S5–S7 本期豁免）。点引用跳回原消息也在这里接：
/// 只按 id 找（G3），本机没有就弹小页，列表不动。
struct CCChatPage<Composer: View>: View {
    let slot: CCRoomSlot
    @ViewBuilder let composer: () -> Composer
    @State private var missing: CCQuoteSheetItem?

    var body: some View {
        Group {
            #if os(iOS)
                CCChatListView(slot: slot, composer: composer)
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
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
#endif
