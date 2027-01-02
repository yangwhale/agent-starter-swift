#if os(iOS)
    import SwiftUI
    import UIKit

    struct CCBubbleTextCore: UIViewRepresentable {
        let text: String
        let style: CCBubbleTextStyle
        let copyAll: String?
        let quote: (() -> Void)?
        /// 表情回应（§13）：nil ＝ 这条不能点（不是 bot 回复 / 服务端不支持）。`reacted` ＝ 已经点了的，浮条上画选中态。
        var react: ((String) -> Void)? = nil
        var reacted: [String] = []
        /// 这一段是不是气泡的「全选目标」（`CCBubbleSelectBox.target`）：一个气泡切成几段时（有代码块），
        /// 长按 / 边距右键只转给其中一段（`CCBubbleText` 挑），不然谁最后刷新谁抢走。
        var claimsBox: Bool = true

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
            if claimsBox { c.box?.target = c }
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
            var parent: CCBubbleTextCore?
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
                        guard let t = CCSelectMenuRules.copyText(sel, in: display, whole: p?.copyAll) else { return nil }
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

#endif
