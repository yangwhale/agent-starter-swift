import SwiftUI

// MARK: - 气泡上的修饰：长按 / 右键全选，读屏动作

extension View {
    /// 挂在整个气泡上（`ccBubble` 之后）：iOS 长按 0.35 s、Mac 边距上的右键，都转给里面的 `CCBubbleText` 去全选。
    /// `copy` / `quote` 只给 VoiceOver 的「操作」用（看得见的菜单由文本控件自己弹）。
    func ccSelectableBubble(copy: String?, quote: (() -> Void)?) -> some View {
        modifier(CCSelectableBubbleModifier(copy: copy, quote: quote))
    }
}

private struct CCSelectableBubbleModifier: ViewModifier {
    let copy: String?
    let quote: (() -> Void)?
    #if os(iOS) || os(macOS)
        @State private var box = CCBubbleSelectBox()
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
            content
                .environment(\.ccBubbleSelectBox, box)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CCMessageMenuHost.space)) } action: { box.anchor.rect = $0 }
                // 高优先级同 01f440e：按在播放键这类按钮上也能长按；短按照旧交给按钮，0.35 s 没满就失败。
                // 部署目标 26，iOS 17 上「highPriorityGesture 抢走 ScrollView 拖动」的问题不存在（Stream 同样 iOS 18 起才这样挂）。
                .highPriorityGesture(
                    LongPressGesture(minimumDuration: CCMessageMenuRules.pressDuration,
                                     maximumDistance: CCMessageMenuRules.pressSlop)
                        .onEnded { _ in box.target?.selectAll() }
                )
                .accessibilityActions { actions }
        #elseif os(macOS)
            content
                .environment(\.ccBubbleSelectBox, box)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CCMessageMenuHost.space)) } action: { box.anchor.rect = $0 }
                // 边距上的右键也转给正文（正文自己身上的右键 NSTextView 本来就接）。左键、拖选穿透。
                .overlay {
                    CCRightClickMenu(actions: [], forward: { e in
                        guard let tv = box.textView, let m = tv.menu(for: e) else { return }
                        NSMenu.popUpContextMenu(m, with: e, for: tv)
                    })
                }
                .accessibilityActions { actions }
        #else
            content
        #endif
    }

    @ViewBuilder
    private var actions: some View {
        if let quote { Button("引用", action: quote) }
        if let copy { Button(CCCopyRules.menuTitle) { CCStepsLook.copy(copy) } }
    }
}

// MARK: - 正文：按代码块切段

/// 气泡里的正文。`text` 是原文（markdown 时是 markdown 源）；`copyAll` 是「整条拷贝」拷的那份（`CCCopyRules`）；
/// `quote` 为 nil ⇒ 这条不能引用（没发出去的），整条选中时菜单里也没有「引用」。
///
/// 代码块（2026-12-19，Chris 20:28「App 里 ``` 包起来的段落显示不出来，飞书里是灰框」）：
/// markdown 正文先按围栏切段（`CCMarkdownBlocks`，规则和测试在那边），竖排：文字段照旧是 `CCBubbleTextCore`
/// （行内 markdown、长按全选），代码段画成 `CCCodeBlockView`（等宽、浅灰底圆角框、右上角复制）。
/// **没有代码块的消息只有一段、走的就是原来那个控件，显示一字不差。**
///
/// 高度不用另算：每段自己回答尺寸提议（文本控件走 `CCTextMeasurer`，代码框的头一行是 SwiftUI），竖排相加就是整条的高；
/// 新聊天页列表是拿同一个行视图离屏量行高（`CCChatList.measure`），自然跟着变。
///
/// 长按 / 边距右键只转给一段（`claimsBox`）：第一段文字，没有文字就第一个代码块。整条拷贝 / 引用照旧是整条消息；
/// 代码块里那段文字被整段选中时拷的是代码原文（`copyAll` 传代码）。
struct CCBubbleText: View {
    let text: String
    let style: CCBubbleTextStyle
    let copyAll: String?
    let quote: (() -> Void)?
    /// 表情回应（§13）：nil ＝ 这条不能点（不是 bot 回复 / 服务端不支持）。`reacted` ＝ 已经点了的，浮条上画选中态。
    var react: ((String) -> Void)? = nil
    var reacted: [String] = []

    /// 段与段（文字 ↔ 代码框）之间的竖向间距。
    static let blockGap: CGFloat = 8

    var body: some View {
        let blocks: [CCMarkdownBlocks.Block] = style.markdown && !style.code ? CCMarkdownBlocks.split(text) : [.text(text)]
        if blocks.count == 1, !blocks[0].isSpecial {
            core(text, claims: true)
        } else {
            let claimant = blocks.firstIndex { !$0.isSpecial }
                ?? blocks.firstIndex { $0.isCode }
                ?? 0
            VStack(alignment: .leading, spacing: Self.blockGap) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                    switch b {
                    case let .text(t):
                        core(t, claims: i == claimant)
                    case let .code(c):
                        CCCodeBlockView(code: c, style: style, quote: quote, react: react, reacted: reacted,
                                        claimsBox: i == claimant)
                    case let .table(t):
                        CCMarkdownTableView(table: t, style: style)
                    }
                }
            }
        }
    }

    private func core(_ t: String, claims: Bool) -> CCBubbleTextCore {
        CCBubbleTextCore(text: t, style: style, copyAll: copyAll, quote: quote, react: react, reacted: reacted,
                         claimsBox: claims)
    }
}
