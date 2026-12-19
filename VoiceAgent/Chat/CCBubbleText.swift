import SwiftUI
#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

// 气泡正文：长按（iOS / iPadOS）/ 右键（Mac）＝ 整条全选 ＋ 系统选择菜单 —— 12-16 三次返工，照飞书
// （docs/quote-design.md §12）。
//
// Chris 12-16 12:37：「长按就做成跟飞书一模一样的：Select all，把那条消息的所有内容都选中，然后弹出一个选择的框框……
// 你拖拽那个选择范围的时候，弹出的按钮里引用就消失了，变成复制。」
//
// 做法：正文换成系统文本控件（iOS 只读的 `UITextView`，Mac 只读的 `NSTextView`），字还是同一份 markdown 解析结果
// （`CCChatType.markdownParsed`），粗体 Medium / 行内代码等宽 / 斜体 / 删除线 / 链接一样画（`CCBubbleRichText`）。
//   - iOS：平时 `isSelectable = false`（不跟列表滚动、播放键抢手势；链接由我们自己的点按认）。长按整个气泡 0.35 s
//     ⇒ 打开选择、整条选中（出两个蓝色手柄）、在选区上方弹系统编辑菜单（`UIEditMenuInteraction`）。
//     菜单项看选区（`CCSelectMenuRules`）：整条 ⇒ 引用 · 拷贝 ＋ 系统的查询 / 翻译 / 共享；拖手柄改成一段 ⇒
//     松手后弹的是 `UITextView` 自己的菜单（`textView(_:editMenuForTextIn:suggestedActions:)`），引用不再出现。
//     点别处（整个窗口上挂一个不拦事件的点按）、滚动列表、换房间、另一条被长按 ⇒ 取消选择。
//   - Mac：拖选照旧是系统的。右键：点在已有选区里 ⇒ 保持那段、菜单只有拷贝；否则整条全选、菜单有引用。
//     气泡边距上的右键也转给文本控件（`CCRightClickMenu` 的 forward）。
//
// 为什么不弹 `UITextView` 自己的选区菜单：没有公开 API 能在代码里设好 `selectedRange` 后让它弹
// （`UIMenuController.showMenu` iOS 16 起废弃），Apple 的替代就是自己挂一个 `UIEditMenuInteraction` 去 present。

// MARK: - 样式 → 富文本

/// 气泡正文的样子。`markdown == false` 的（自己打的字）按原文画，不解析 `**`。
struct CCBubbleTextStyle: Equatable {
    var size: CGFloat
    var lineSpacing: CGFloat
    var color: Color
    var markdown: Bool
}

#if os(iOS) || os(macOS)
    #if os(iOS)
        typealias CCPlatformFont = UIFont
        typealias CCPlatformColor = UIColor
    #else
        typealias CCPlatformFont = NSFont
        typealias CCPlatformColor = NSColor
    #endif

    /// 把气泡文字做成 `NSAttributedString`（给 `UITextView` / `NSTextView`）。跟 SwiftUI 版 `CCChatType.markdown`
    /// 读的是同一份解析结果，只把 SwiftUI 的字体换成平台字体：粗体 `boldWeight`（Medium）、行内代码等宽、斜体、删除线、链接。
    @MainActor
    enum CCBubbleRichText {
        static func make(_ text: String, style: CCBubbleTextStyle) -> NSAttributedString {
            let para = NSMutableParagraphStyle()
            para.lineSpacing = style.lineSpacing
            para.lineBreakMode = .byWordWrapping
            let base: [NSAttributedString.Key: Any] = [
                .font: font(size: style.size, strong: false, italic: false, code: false),
                .foregroundColor: CCPlatformColor(style.color),
                .paragraphStyle: para,
            ]
            guard style.markdown else { return inlineEmoji(text, attributes: base, size: style.size) }
            let a = CCChatType.markdownParsed(text)
            let out = NSMutableAttributedString()
            for run in a.runs {
                var attrs = base
                let intent = run.inlinePresentationIntent ?? []
                attrs[.font] = font(size: style.size, strong: intent.contains(.stronglyEmphasized),
                                    italic: intent.contains(.emphasized), code: intent.contains(.code))
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link { attrs[.link] = link }
                let part = String(a[run.range].characters)
                if intent.contains(.code) || run.link != nil {
                    out.append(NSAttributedString(string: part, attributes: attrs))
                } else {
                    out.append(inlineEmoji(part, attributes: attrs, size: style.size))
                }
            }
            return out
        }

        // 附件只在绘制时产生。保留原字符供局部复制；聊天记录、引用、转发依然是普通 Unicode。
        private static func inlineEmoji(_ text: String, attributes: [NSAttributedString.Key: Any], size: CGFloat) -> NSAttributedString {
            guard CCReactionRules.artwork.keys.contains(where: { text.contains($0) }) else {
                return NSAttributedString(string: text, attributes: attributes)
            }
            let result = NSMutableAttributedString(string: "")
            var start = text.startIndex
            for i in text.indices {
                let emoji = String(text[i])
                guard let asset = CCReactionRules.artwork[emoji] else { continue }
                #if os(iOS)
                    guard let image = UIImage(named: asset) else { continue }
                #else
                    guard let image = NSImage(named: NSImage.Name(asset)) else { continue }
                #endif
                result.append(NSAttributedString(string: String(text[start..<i]), attributes: attributes))
                let attachment = NSTextAttachment()
                attachment.image = image
                attachment.bounds = CGRect(x: 0, y: -size * 0.16, width: size, height: size)
                var attrs = attributes
                attrs[.attachment] = attachment
                attrs[CCSelectMenuRules.originalEmoji] = emoji
                result.append(NSAttributedString(string: "\u{FFFC}", attributes: attrs))
                start = text.index(after: i)
            }
            result.append(NSAttributedString(string: String(text[start...]), attributes: attributes))
            return result
        }

        static func font(size: CGFloat, strong: Bool, italic: Bool, code: Bool) -> CCPlatformFont {
            let weight: CCPlatformFont.Weight = strong ? .medium : .regular   // 同 `CCChatType.boldWeight`
            if code { return .monospacedSystemFont(ofSize: size, weight: weight) }
            let f = CCPlatformFont.systemFont(ofSize: size, weight: weight)
            guard italic else { return f }
            #if os(iOS)
                guard let d = f.fontDescriptor.withSymbolicTraits(.traitItalic) else { return f }
                return UIFont(descriptor: d, size: size)
            #else
                return NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(.italic), size: size) ?? f
            #endif
        }
    }

    /// 量字：一套离屏的 TextKit 1（跟文本控件同一套排版：无内边距、无行首留白），算给定宽度下要多宽多高。
    /// 宽度取用到的最宽一行（短消息气泡跟着字收窄，跟原来 SwiftUI `Text` 一样）；提议宽 0（探最窄）不排版，
    /// 由理想尺寸推（`CCTextFitRules.minimumSize`）；
    /// 高度到最后一行字的底，不算最后一行下面那截行距（SwiftUI `lineSpacing` 也只加在行与行之间）。
    ///
    /// 全 app 一个（`shared`）、结果按「原文 ＋ 样式 ＋ 提议」缓存 —— 12-16 晚之前每个气泡一套、缓存跟着气泡走，
    /// 进出房间 / LazyVStack 回收再建就全部重排，且探最窄真按 1pt 排（每个字一行），切回聊天页主线程卡住、
    /// 整块黑着出不来（Chris 18:29）。见 `CCTextFitRules` 里 12-16 晚那段。
    @MainActor
    final class CCTextMeasurer {
        static let shared = CCTextMeasurer()

        private let storage = NSTextStorage()
        private let layout = NSLayoutManager()
        private let container = NSTextContainer(size: .zero)
        /// storage 里现在装的是哪段字。
        private var loaded: CCTextFitRules.TextKey?
        private var cache = CCTextFitRules.SizeCache<CGSize>()
        /// 缓存未命中、真去排版的次数（铁律三 S11 的「重新量」口径；测试读，生产不用）。
        private(set) var misses = 0

        private init() {
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
        }

        /// `width` 就是 SwiftUI 的提议宽（nil 传进来之前已换成 ∞）。怎么解读提议见 `CCTextFitRules`。
        /// `attributed` 只在缓存没中、真要排版时才调（富文本要解析 markdown，也不便宜）。
        func size(text: String, style: CCBubbleTextStyle, width: CGFloat,
                  attributed: () -> NSAttributedString) -> CGSize {
            let key = CCTextFitRules.TextKey(text: text, fontSize: Double(style.size),
                                             lineSpacing: Double(style.lineSpacing), markdown: style.markdown)
            let probe = CCTextFitRules.probe(Double(width))
            if let hit = cache.get(key, probe) { return hit }
            // 同一段字在更宽的提议下量过、用到的宽不超过这次的提议：折法一样，直接复用（不算未命中）
            if case let .width(p) = probe {
                for (q, v) in cache.entries(key) {
                    if case let .width(w) = q, CCTextFitRules.reusable(proposed: p, measuredAt: w, used: Double(v.width)) {
                        cache.set(key, probe, v)
                        return v
                    }
                }
            }
            let out: CGSize
            if probe == .minimum {
                let nat = size(text: text, style: style, width: .infinity, attributed: attributed)
                let m = CCTextFitRules.minimumSize(naturalWidth: Double(nat.width), naturalHeight: Double(nat.height),
                                                   fontSize: Double(style.size))
                out = CGSize(width: CGFloat(m.width), height: CGFloat(m.height))
            } else {
                misses += 1
                if loaded != key {
                    storage.setAttributedString(attributed())
                    loaded = key
                }
                container.size = CGSize(width: CGFloat(CCTextFitRules.layoutWidth(probe)), height: 1_000_000)
                layout.ensureLayout(for: container)
                let used = layout.usedRect(for: container)
                var h = used.height
                let glyphs = layout.numberOfGlyphs
                if glyphs > 0 {
                    h = layout.lineFragmentUsedRect(forGlyphAt: glyphs - 1, effectiveRange: nil).maxY
                    if layout.extraLineFragmentTextContainer != nil { h = max(h, layout.extraLineFragmentUsedRect.maxY) }
                }
                out = CGSize(width: CGFloat(CCTextFitRules.reportedWidth(probe, used: Double(used.width))),
                             height: ceil(max(h, 1)))
            }
            cache.set(key, probe, out)
            return out
        }
    }

    // MARK: - 同一时间只有一条被选中

    @MainActor
    protocol CCBubbleSelectable: AnyObject {
        func selectAll()
        func clearSelection()
    }

    /// 全 app 同一时间只留一条选区：另一条被长按、列表滚动、换房间都清掉当前这条。
    @MainActor
    enum CCBubbleSelection {
        private(set) static weak var active: (any CCBubbleSelectable)?

        static func claim(_ s: any CCBubbleSelectable) {
            if let a = active, a !== s { a.clearSelection() }
            active = s
        }

        static func release(_ s: any CCBubbleSelectable) {
            if active === s { active = nil }
        }

        static func clearActive() {
            active?.clearSelection()
        }
    }

    /// 气泡（含边距、播放键那一排）和里面的正文之间的线：长按 / 右键落在边距上也全选正文。
    @MainActor
    final class CCBubbleSelectBox {
        weak var target: (any CCBubbleSelectable)?
        /// 气泡在聊天区里的位置：「表情回应」的横排浮条锚在它上面（§13.6，复用长按卡片那套摆放）。
        let anchor = CCMenuAnchorBox()
        #if os(macOS)
            weak var textView: NSTextView?
        #endif
    }

    extension EnvironmentValues {
        @Entry var ccBubbleSelectBox: CCBubbleSelectBox? = nil
    }
#endif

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

// MARK: - 正文控件

/// 气泡里的正文。`text` 是原文（markdown 时是 markdown 源）；`copyAll` 是「整条拷贝」拷的那份（`CCCopyRules`）；
/// `quote` 为 nil ⇒ 这条不能引用（没发出去的），整条选中时菜单里也没有「引用」。
#if os(iOS)
    struct CCBubbleText: UIViewRepresentable {
        let text: String
        let style: CCBubbleTextStyle
        let copyAll: String?
        let quote: (() -> Void)?
        /// 表情回应（§13）：nil ＝ 这条不能点（不是 bot 回复 / 服务端不支持）。`reacted` ＝ 已经点了的，浮条上画选中态。
        var react: ((String) -> Void)? = nil
        var reacted: [String] = []

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeUIView(context: Context) -> UITextView {
            let tv = UITextView(usingTextLayoutManager: false)   // TextKit 1：跟 `CCTextMeasurer` 同一套排版
            tv.isEditable = false
            tv.isSelectable = false
            tv.isScrollEnabled = false
            tv.backgroundColor = .clear
            tv.textContainerInset = .zero
            tv.textContainer.lineFragmentPadding = 0
            tv.dataDetectorTypes = []
            tv.adjustsFontForContentSizeCategory = false   // 字号调用处已按动态字体缩放过
            tv.linkTextAttributes = [.foregroundColor: UIColor.tintColor]   // 同 SwiftUI `Text` 里的链接：强调色、无下划线
            tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            tv.delegate = context.coordinator
            context.coordinator.attach(tv)
            context.coordinator.render(text: text, style: style)
            tv.attributedText = context.coordinator.attributed   // render 可能已在 sizeThatFits 里跑过（那时还没有 tv）
            return tv
        }

        func updateUIView(_ tv: UITextView, context: Context) {
            let c = context.coordinator
            c.parent = self
            c.openURL = context.environment.openURL
            c.host = context.environment.ccMessageMenuHost
            c.box = context.environment.ccBubbleSelectBox
            c.box?.target = c
            c.render(text: text, style: style)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
            let c = context.coordinator
            return CCTextMeasurer.shared.size(text: text, style: style, width: proposal.width ?? .infinity) {
                c.render(text: text, style: style)
                return c.attributed
            }
        }

        static func dismantleUIView(_ tv: UITextView, coordinator: Coordinator) {
            coordinator.clearSelection()
        }

        final class Coordinator: NSObject, UITextViewDelegate, UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate,
            CCBubbleSelectable {
            var parent: CCBubbleText?
            var openURL: OpenURLAction?
            private(set) var attributed = NSAttributedString()
            /// 显示出来的字（`CCSelectMenuRules` 按它判断「是不是整条」）。
            private var display = ""
            private var key: (String, CCBubbleTextStyle)?
            private weak var tv: UITextView?
            private var menu: UIEditMenuInteraction?
            private var outsideTap: UITapGestureRecognizer?
            private var linkTap: UITapGestureRecognizer?
            private var clearing = false
            /// 表情浮条画在聊天区的浮层里（`CCMessageMenuHost`），锚在 `box.anchor` 上。
            weak var host: CCMessageMenuHost?
            weak var box: CCBubbleSelectBox?
            /// 编辑菜单（我们弹的、或 `UITextView` 拖手柄后自己弹的）此刻是不是开着。
            /// 「点别处」的点按也收得到点在菜单上的触摸（翻页箭头、子菜单），菜单还开着就不能当「点别处」（§13.6 根因）。
            private var menuShown = false

            func attach(_ tv: UITextView) {
                self.tv = tv
                let m = UIEditMenuInteraction(delegate: self)
                tv.addInteraction(m)
                menu = m
                let t = UITapGestureRecognizer(target: self, action: #selector(linkTapped(_:)))
                t.delegate = self
                tv.addGestureRecognizer(t)
                linkTap = t
            }

            func render(text: String, style: CCBubbleTextStyle) {
                if let key, key.0 == text, key.1 == style { return }
                key = (text, style)
                attributed = CCBubbleRichText.make(text, style: style)
                display = attributed.string
                guard let tv else { return }
                if tv.selectedRange.length > 0 { clearSelection() }   // 流式回复长了：选区作废
                tv.attributedText = attributed
            }

            // MARK: 全选 / 取消

            func selectAll() {
                guard let tv, !display.isEmpty else { return }
                // 已经选着（可能是拖过手柄的一段）再长按：不动它，让系统自己的手势接着调
                if CCBubbleSelection.active === self, tv.selectedRange.length > 0 { return }
                CCBubbleSelection.claim(self)
                tv.isSelectable = true
                _ = tv.becomeFirstResponder()
                tv.selectedRange = CCSelectMenuRules.selectAllRange(display)
                installOutsideTap()
                CCHaptics.messageMenu()
                // 等这一帧把选区和手柄画出来再弹，菜单才能贴在选区上方
                DispatchQueue.main.async { [weak self] in self?.presentMenu() }
            }

            private func presentMenu() {
                guard let tv, let menu, tv.selectedRange.length > 0 else { return }
                let r = selectionRect()
                menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil,
                                                                   sourcePoint: CGPoint(x: r.midX, y: r.minY)))
            }

            func clearSelection() {
                guard !clearing, let tv else { return }
                clearing = true
                defer { clearing = false }
                menu?.dismissMenu()
                menuShown = false
                removeOutsideTap()
                if tv.selectedRange.length > 0 { tv.selectedRange = NSRange(location: 0, length: 0) }
                if tv.isFirstResponder { _ = tv.resignFirstResponder() }
                tv.isSelectable = false
                CCBubbleSelection.release(self)
            }

            private func selectionRect() -> CGRect {
                guard let tv else { return .zero }
                guard let range = tv.selectedTextRange else { return tv.bounds }
                let u = tv.selectionRects(for: range).map(\.rect).filter { $0.width > 0 && $0.height > 0 }
                    .reduce(CGRect.null) { $0.union($1) }
                return u.isNull ? tv.bounds : u
            }

            // MARK: 菜单

            /// 没有浮层 host 时（新聊天页的 UIKit 格子：SwiftUI 的命名坐标系过不了 UIKit 那层）：
            /// 在窗口上临时盖一层同一个浮层（横排表情浮条，跟老界面 / Mac 一样），锚在这个气泡在窗口里的位置。
            /// 12-17 00:21 Chris：竖排系统选单一行一个表情，又高又挡消息，要横排。
            func presentReactionSheet(run: @escaping (String) -> Void, reacted: [String]) {
                guard let tv else { return }
                CCWindowMenu.presentReactions(from: tv, react: run, reacted: reacted)
            }

            /// 我们自己的那几项（引用 / 拷贝），按选区定（`CCSelectMenuRules.items`）。拷贝的字在弹菜单时就取好。
            private func ownItems(_ sel: NSRange) -> [UIMenuElement] {
                let p = parent
                return CCSelectMenuRules.items(sel, in: display, canQuote: p?.quote != nil,
                                               canReact: p?.react != nil).compactMap { item -> UIMenuElement? in
                    switch item {
                    case .quote:
                        return UIAction(title: "引用", image: UIImage(systemName: "quote.opening")) { [weak self] _ in
                            self?.clearSelection()
                            p?.quote?()
                        }
                    case .react:
                        // 普通动作：菜单收起，在气泡上方弹横排表情浮条（§13.6；第一期的系统子菜单在 iPhone / iPad 上闪退）
                        guard let run = p?.react else { return nil }
                        let reacted = p?.reacted ?? []
                        return UIAction(title: "表情回应", image: UIImage(systemName: "face.smiling")) { [weak self] _ in
                            guard let self else { return }
                            self.clearSelection()
                            if let host = self.host, let anchor = self.box?.anchor {
                                host.presentReactions(anchor: anchor, react: run, reacted: reacted)
                            } else {
                                // 新聊天页的 UIKit 格子里没有浮层（坐标系过不了 UIKit 那层）：退回一张系统选单
                                self.presentReactionSheet(run: run, reacted: reacted)
                            }
                        }
                    case .copy:
                        guard let t = CCSelectMenuRules.copyText(sel, rendered: attributed, whole: p?.copyAll) else { return nil }
                        return UIAction(title: CCCopyRules.menuTitle, image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                            CCStepsLook.copy(t)
                            self?.clearSelection()
                        }
                    }
                }
            }

            /// 系统建议的项里去掉它自己的「拷贝」（我们那一项替它：整条拷原文），其余（查询 / 翻译 / 共享 / 全选）照留。
            private static func droppingCopy(_ els: [UIMenuElement]) -> [UIMenuElement] {
                els.compactMap { e in
                    if let c = e as? UICommand, c.action == #selector(UIResponderStandardEditActions.copy(_:)) { return nil }
                    if let m = e as? UIMenu {
                        let kids = droppingCopy(m.children)
                        return kids.isEmpty ? nil : m.replacingChildren(kids)
                    }
                    return e
                }
            }

            private func menu(for sel: NSRange, suggested: [UIMenuElement]) -> UIMenu? {
                let own = ownItems(sel)
                guard !own.isEmpty else { return nil }
                return UIMenu(children: own + Self.droppingCopy(suggested))
            }

            /// 长按后我们弹的那个（`UIEditMenuInteraction`）。
            func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                                     suggestedActions: [UIMenuElement]) -> UIMenu? {
                guard let tv else { return nil }
                return menu(for: tv.selectedRange, suggested: suggestedActions)
            }

            func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                                     targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
                selectionRect()
            }

            func editMenuInteraction(_ interaction: UIEditMenuInteraction, willPresentMenuFor configuration: UIEditMenuConfiguration,
                                     animator: any UIEditMenuInteractionAnimating) {
                menuShown = true
            }

            func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                                     animator: any UIEditMenuInteractionAnimating) {
                menuShown = false
            }

            func textView(_ textView: UITextView, willPresentEditMenuWith animator: any UIEditMenuInteractionAnimating) {
                menuShown = true
            }

            func textView(_ textView: UITextView, willDismissEditMenuWith animator: any UIEditMenuInteractionAnimating) {
                menuShown = false
            }

            /// 拖完手柄松手后 `UITextView` 自己弹的那个：选区不再是整条 ⇒ 没有「引用」。
            func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                          suggestedActions: [UIMenuElement]) -> UIMenu? {
                menu(for: range, suggested: suggestedActions)
            }

            func textViewDidChangeSelection(_ textView: UITextView) {
                guard !clearing, textView.isSelectable else { return }
                if textView.selectedRange.length == 0 {
                    clearSelection()   // 点了选区里面：系统把选区收成光标 ⇒ 当取消
                } else if menu != nil, textView.selectedRange != CCSelectMenuRules.selectAllRange(display) {
                    menu?.dismissMenu()   // 在拖手柄：我们弹的那个收起，松手后系统弹它自己的
                }
            }

            func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                          defaultAction: UIAction) -> UIAction? {
                // 选着字时点到链接：照样用环境里的 openURL（ccwarn 确认、sidebar 打开都在那里）
                guard case let .link(url) = textItem.content, let openURL else { return defaultAction }
                return UIAction { _ in openURL(url) }
            }

            // MARK: 点别处取消

            private func installOutsideTap() {
                guard outsideTap == nil, let w = tv?.window else { return }
                let g = UITapGestureRecognizer(target: self, action: #selector(outsideTapped(_:)))
                g.cancelsTouchesInView = false
                g.delaysTouchesBegan = false
                g.delaysTouchesEnded = false
                g.delegate = self
                w.addGestureRecognizer(g)
                outsideTap = g
            }

            private func removeOutsideTap() {
                if let g = outsideTap { g.view?.removeGestureRecognizer(g) }
                outsideTap = nil
            }

            @objc private func outsideTapped(_ g: UITapGestureRecognizer) {
                // 晚一拍再清：点的若是菜单项，先让它拿着选区干完活。
                // 这个点按挂在整个窗口上，编辑菜单本身也在这个窗口里，所以点菜单的翻页箭头 / 子菜单也会进来；
                // 0.25 s 后菜单还开着 ⇒ 点的是菜单本身（真点在外面时系统已经把菜单收了），不取消。
                // 第一期就是少了这一句：iPhone / iPad 上「表情回应 ›」和翻页箭头闪一下就没（§13.6）。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self, CCSelectMenuRules.clearsOnOutsideTap(menuShown: self.menuShown) else { return }
                    self.clearSelection()
                }
            }

            // MARK: 平时（不在选择）点链接

            private func link(at p: CGPoint) -> URL? {
                guard let tv else { return nil }
                let lm = tv.layoutManager
                let tc = tv.textContainer
                let q = CGPoint(x: p.x - tv.textContainerInset.left, y: p.y - tv.textContainerInset.top)
                let g = lm.glyphIndex(for: q, in: tc)
                guard g < lm.numberOfGlyphs,
                      lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).insetBy(dx: -4, dy: -4).contains(q)
                else { return nil }
                let i = lm.characterIndexForGlyph(at: g)
                guard i < tv.textStorage.length else { return nil }
                switch tv.textStorage.attribute(.link, at: i, effectiveRange: nil) {
                case let u as URL: return u
                case let s as String: return URL(string: s)
                default: return nil
                }
            }

            @objc private func linkTapped(_ g: UITapGestureRecognizer) {
                guard let url = link(at: g.location(in: g.view)), let openURL else { return }
                openURL(url)
            }

            func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
                if g === linkTap {
                    // 只有平时、点在链接上才认；其余点按照旧交给外面（不挡列表、不挡气泡）
                    guard let tv, !tv.isSelectable else { return false }
                    return link(at: g.location(in: tv)) != nil
                }
                return true
            }

            func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                guard g === outsideTap, let tv else { return true }
                if let v = touch.view, v.isDescendant(of: tv) { return false }
                // 手柄上的圆点可能画在正文框外一点：框外 24pt 以内不算「别处」
                return !tv.bounds.insetBy(dx: -24, dy: -24).contains(touch.location(in: tv))
            }

            func gestureRecognizer(_ g: UIGestureRecognizer,
                                   shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
                g === outsideTap
            }
        }
    }

#elseif os(macOS)
    struct CCBubbleText: NSViewRepresentable {
        let text: String
        let style: CCBubbleTextStyle
        let copyAll: String?
        let quote: (() -> Void)?
        /// 表情回应（§13）：nil ＝ 这条不能点（不是 bot 回复 / 服务端不支持）。`reacted` ＝ 已经点了的，浮条上画选中态。
        var react: ((String) -> Void)? = nil
        var reacted: [String] = []

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeNSView(context: Context) -> CCBubbleNSTextView {
            let tv = CCBubbleNSTextView(usingTextLayoutManager: false)   // TextKit 1：跟 `CCTextMeasurer` 同一套排版
            tv.isEditable = false
            tv.isSelectable = true   // Mac 拖选一直是开着的（同原来 `.textSelection(.enabled)`）
            tv.isRichText = true
            tv.drawsBackground = false
            tv.textContainerInset = .zero
            tv.textContainer?.lineFragmentPadding = 0
            tv.textContainer?.widthTracksTextView = true
            tv.isVerticallyResizable = false
            tv.isHorizontallyResizable = false
            tv.isAutomaticLinkDetectionEnabled = false
            tv.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
            tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            tv.delegate = context.coordinator
            tv.bubbleCoordinator = context.coordinator
            context.coordinator.tv = tv
            context.coordinator.render(text: text, style: style)
            tv.textStorage?.setAttributedString(context.coordinator.attributed)   // 同 iOS：render 可能早跑过
            return tv
        }

        func updateNSView(_ tv: CCBubbleNSTextView, context: Context) {
            let c = context.coordinator
            c.parent = self
            c.openURL = context.environment.openURL
            c.host = context.environment.ccMessageMenuHost
            c.box = context.environment.ccBubbleSelectBox
            if let box = context.environment.ccBubbleSelectBox {
                box.target = c
                box.textView = tv
            }
            c.render(text: text, style: style)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: CCBubbleNSTextView, context: Context) -> CGSize? {
            let c = context.coordinator
            return CCTextMeasurer.shared.size(text: text, style: style, width: proposal.width ?? .infinity) {
                c.render(text: text, style: style)
                return c.attributed
            }
        }

        static func dismantleNSView(_ tv: CCBubbleNSTextView, coordinator: Coordinator) {
            coordinator.clearSelection()
        }

        final class Coordinator: NSObject, NSTextViewDelegate, CCBubbleSelectable {
            var parent: CCBubbleText?
            var openURL: OpenURLAction?
            weak var tv: CCBubbleNSTextView?
            weak var host: CCMessageMenuHost?
            weak var box: CCBubbleSelectBox?
            private(set) var attributed = NSAttributedString()
            private(set) var display = ""
            private var key: (String, CCBubbleTextStyle)?
            private var monitor: Any?
            /// NSMenuItem 只弱引用 target，留到下一次弹菜单。
            private var targets: [CCRightClickMenu.CatcherView.Target] = []

            func render(text: String, style: CCBubbleTextStyle) {
                if let key, key.0 == text, key.1 == style { return }
                key = (text, style)
                attributed = CCBubbleRichText.make(text, style: style)
                display = attributed.string
                guard let tv else { return }
                tv.textStorage?.setAttributedString(attributed)
                tv.setSelectedRange(NSRange(location: 0, length: 0))
            }

            func selectAll() {
                guard let tv, !display.isEmpty else { return }
                CCBubbleSelection.claim(self)
                tv.window?.makeFirstResponder(tv)
                tv.setSelectedRange(CCSelectMenuRules.selectAllRange(display))
            }

            func clearSelection() {
                removeMonitor()
                guard let tv else { return }
                if tv.selectedRange().length > 0 { tv.setSelectedRange(NSRange(location: tv.selectedRange().location, length: 0)) }
                CCBubbleSelection.release(self)
            }

            /// 右键：按 `CCSelectMenuRules.rightClick` 定选区，再拼菜单：只有我们自己的「引用 · 表情回应 · 拷贝」。
            /// 不再接系统那组「查询 "…" / 翻译 "…"」：它们把选中的字塞进标题，长回复整条全选时菜单宽到半个屏幕
            /// （Chris 12-16 15:47 截图）；「服务」由 `CCBubbleNSTextView.validRequestor` 拦掉。照飞书，菜单只留三项。
            func contextMenu(for event: NSEvent) -> NSMenu? {
                guard let tv, !display.isEmpty else { return nil }
                let sel = CCSelectMenuRules.rightClick(tv.selectedRange(), click: tv.charIndex(at: event), in: display)
                CCBubbleSelection.claim(self)
                tv.window?.makeFirstResponder(tv)
                tv.setSelectedRange(sel)
                let p = parent
                let menu = NSMenu()
                targets = []
                for item in CCSelectMenuRules.items(sel, in: display, canQuote: p?.quote != nil,
                                                    canReact: p?.react != nil) {
                    switch item {
                    case .quote:
                        add(menu, "引用", "quote.opening") { [weak self] in
                            self?.clearSelection()
                            p?.quote?()
                        }
                    case .react:
                        // 普通动作：点了在气泡上方弹横排表情浮条，跟 iPhone / iPad 同一套（§13.6，替换第一期的竖排子菜单）
                        guard let run = p?.react else { continue }
                        let reacted = p?.reacted ?? []
                        add(menu, "表情回应", "face.smiling") { [weak self] in
                            guard let self else { return }
                            self.clearSelection()
                            if let host = self.host, let anchor = self.box?.anchor {
                                host.presentReactions(anchor: anchor, react: run, reacted: reacted)
                            }
                        }
                    case .copy:
                        guard let t = CCSelectMenuRules.copyText(sel, rendered: attributed, whole: p?.copyAll) else { continue }
                        add(menu, CCCopyRules.menuTitle, "doc.on.doc") { CCStepsLook.copy(t) }
                    }
                }
                return menu.numberOfItems > 0 ? menu : nil
            }

            @discardableResult
            private func add(_ menu: NSMenu, _ title: String, _ symbol: String?, _ run: @escaping () -> Void) -> NSMenuItem {
                let t = CCRightClickMenu.CatcherView.Target(run)
                targets.append(t)
                let item = NSMenuItem(title: title, action: #selector(CCRightClickMenu.CatcherView.Target.fire), keyEquivalent: "")
                item.target = t
                if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
                menu.addItem(item)
                return item
            }

            func textViewDidChangeSelection(_ notification: Notification) {
                guard let tv, tv.selectedRange().length > 0 else {
                    removeMonitor()
                    if let tv, CCBubbleSelection.active === self, tv.selectedRange().length == 0 { CCBubbleSelection.release(self) }
                    return
                }
                CCBubbleSelection.claim(self)
                installMonitor()
            }

            func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
                let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
                guard let url, let openURL else { return false }
                openURL(url)
                return true
            }

            /// 点别处（同一窗口里正文以外的地方）取消选择。
            private func installMonitor() {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                    // 本地监视器在主线程上回调
                    MainActor.assumeIsolated {
                        if let self, let tv = self.tv, e.window === tv.window {
                            let p = tv.convert(e.locationInWindow, from: nil)
                            if !tv.bounds.contains(p) { self.clearSelection() }
                        }
                    }
                    return e
                }
            }

            private func removeMonitor() {
                if let m = monitor { NSEvent.removeMonitor(m) }
                monitor = nil
            }
        }
    }

    final class CCBubbleNSTextView: NSTextView {
        weak var bubbleCoordinator: CCBubbleText.Coordinator?

        override func copy(_ sender: Any?) {
            guard let rendered = bubbleCoordinator?.attributed, rendered.string.contains("\u{FFFC}"),
                  let text = CCSelectMenuRules.copyText(selectedRange(), rendered: rendered, whole: nil)
            else { return super.copy(sender) }
            CCStepsLook.copy(text)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            bubbleCoordinator?.contextMenu(for: event) ?? super.menu(for: event)
        }

        /// 不给「服务」提供文字：AppKit 弹右键菜单时会自动在末尾补一项「服务 ›」，没有可用的服务就不补。
        /// 只读的聊天正文本来也不需要服务（拷贝走我们自己的那一项）。
        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                     returnType: NSPasteboard.PasteboardType?) -> Any? {
            nil
        }

        /// 鼠标下面那个字的下标；落在字外面（行尾空白、边距）⇒ `NSNotFound`。
        func charIndex(at event: NSEvent) -> Int {
            guard let lm = layoutManager, let tc = textContainer else { return NSNotFound }
            let p = convert(event.locationInWindow, from: nil)
            let q = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
            let g = lm.glyphIndex(for: q, in: tc)
            guard g < lm.numberOfGlyphs,
                  lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(q) else { return NSNotFound }
            return lm.characterIndexForGlyph(at: g)
        }
    }
#else
    /// 其它平台（visionOS）：照旧 SwiftUI `Text`，没有长按全选。
    struct CCBubbleText: View {
        let text: String
        let style: CCBubbleTextStyle
        let copyAll: String?
        let quote: (() -> Void)?
        /// 表情回应（§13）：nil ＝ 这条不能点（不是 bot 回复 / 服务端不支持）。`reacted` ＝ 已经点了的，浮条上画选中态。
        var react: ((String) -> Void)? = nil
        var reacted: [String] = []

        var body: some View {
            Group {
                if style.markdown { Text(CCChatType.markdown(text, size: style.size)) } else { Text(verbatim: text) }
            }
            .font(.system(size: style.size))
            .lineSpacing(style.lineSpacing)
            .foregroundStyle(style.color)
        }
    }
#endif

#if os(iOS)
    /// 窗口级的消息浮层（只用于新聊天页的 UIKit 格子）：一个全窗口、透明、只有浮条接点击的托管视图，
    /// 浮层关掉（点外面 / 点了表情 / 拖了一下）就整个拿掉。坐标系就是窗口坐标，锚点用 UIKit 换算，不依赖 SwiftUI 的命名坐标系。
    @MainActor
    enum CCWindowMenu {
        private static var shown: (view: UIView, host: CCMessageMenuHost)?

        static func presentReactions(from v: UIView, react: @escaping (String) -> Void, reacted: [String]) {
            guard let window = v.window else { return }
            dismissNow()
            let host = CCMessageMenuHost()
            let anchor = CCMenuAnchorBox()
            // 正文在气泡里四周各有一圈内边距，浮条锚在气泡上
            anchor.rect = v.convert(v.bounds, to: window)
                .insetBy(dx: -CGFloat(CCChatType.bubblePadH), dy: -CGFloat(CCChatType.bubblePadV))
            let hc = UIHostingController(rootView: AnyView(CCMessageMenuOverlay(host: host)
                .frame(width: window.bounds.width, height: window.bounds.height, alignment: .topLeading)
                .ignoresSafeArea()))
            hc.safeAreaRegions = []
            hc.view.backgroundColor = .clear
            hc.view.frame = window.bounds
            hc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.addSubview(hc.view)
            shown = (hc.view, host)
            host.presentReactions(anchor: anchor, react: react, reacted: reacted)
            watch(host)
        }

        /// 浮层关了（`current` 变成 nil）就把盖在窗口上的那层拿掉。
        private static func watch(_ host: CCMessageMenuHost) {
            withObservationTracking {
                _ = host.current
            } onChange: {
                Task { @MainActor in
                    guard let s = shown, s.host === host else { return }
                    if host.current == nil {
                        try? await Task.sleep(for: .milliseconds(200))   // 等淡出动画
                        if shown?.host === host, host.current == nil { dismissNow() }
                    } else {
                        watch(host)
                    }
                }
            }
        }

        static func dismissNow() {
            shown?.view.removeFromSuperview()
            shown = nil
        }
    }
#endif
