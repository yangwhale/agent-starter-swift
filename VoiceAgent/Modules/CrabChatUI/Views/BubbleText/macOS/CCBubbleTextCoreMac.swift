#if os(macOS)
    import AppKit
    import SwiftUI

    struct CCBubbleTextCore: NSViewRepresentable {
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
            if claimsBox, let box = context.environment.ccBubbleSelectBox {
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
            var parent: CCBubbleTextCore?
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
                        guard let t = CCSelectMenuRules.copyText(sel, in: display, whole: p?.copyAll) else { continue }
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
        weak var bubbleCoordinator: CCBubbleTextCore.Coordinator?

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
#endif
