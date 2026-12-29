#if os(macOS)
    import AppKit
    import SwiftUI

    /// Mac 聊天列表的贴底校正（Chris 12-29 18:35：来新消息时列表「缩回去」，最新一条看不见）。
    ///
    /// 列表是 `LazyVStack`：没显示过的行只按平均高度估。A2UI 卡片比文字气泡高得多，翻看过历史以后，
    /// 来一条新消息估出来的总高能从 5 万跳到 14 万；SwiftUI 报「已经在底部」，底下真正的 `NSScrollView` 却停在半路，
    /// 直到下一次布局才追上。所以这里只认 `NSScrollView` 的实际位置：贴底跟随时，内容或可视区一变大变小就核对几次，没到底就补到底。
    ///
    /// 只由**布局变化**触发，单纯的位置变化（用户在滚）从不触发；核对期间用户一动滚轮就停手。
    final class CCMacScrollGuard {
        /// 现在该不该贴底（`CCMacChatScrollState.following`）。
        var follows: () -> Bool = { false }
        /// 用户手指还在触控板上 / 惯性还没停。
        var userScrolling = false

        private weak var scroll: NSScrollView?
        private var lastUserScroll = -Double.infinity
        private var trigger = -Double.infinity
        private var generation = 0

        /// 布局变化后分几次核对：当场那一次之后，行高还会随着新行真正画出来再变。
        private static let checks: [Double] = [0, 0.03, 0.12, 0.35]

        func attach(_ s: NSScrollView?) {
            guard s !== scroll else { return }
            let c = NotificationCenter.default
            c.removeObserver(self)
            scroll = s
            guard let s, let doc = s.documentView else { return }
            doc.postsFrameChangedNotifications = true
            s.contentView.postsFrameChangedNotifications = true
            c.addObserver(self, selector: #selector(layoutChanged), name: NSView.frameDidChangeNotification, object: doc)
            c.addObserver(self, selector: #selector(layoutChanged), name: NSView.frameDidChangeNotification, object: s.contentView)
            c.addObserver(self, selector: #selector(userScrolled), name: NSScrollView.willStartLiveScrollNotification, object: s)
            c.addObserver(self, selector: #selector(userScrolled), name: NSScrollView.didLiveScrollNotification, object: s)
            check()
        }

        @objc private func userScrolled() { lastUserScroll = ProcessInfo.processInfo.systemUptime }
        @objc private func layoutChanged() { check() }

        /// 列表尾部换了 / 布局变了 / 用户松手了：接下来零点几秒内盯着，直到真的到底。
        func check() {
            trigger = ProcessInfo.processInfo.systemUptime
            generation += 1
            let g = generation
            for d in Self.checks {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                    guard let self, g == generation || d == 0 else { return }
                    correct()
                }
            }
        }

        private func correct() {
            guard let scroll, let doc = scroll.documentView, !userScrolling, lastUserScroll < trigger, follows() else { return }
            let clip = scroll.contentView
            let bottom = max(-scroll.contentInsets.top, doc.frame.maxY + scroll.contentInsets.bottom - clip.bounds.height)
            guard abs(bottom - clip.bounds.minY) > 1 else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: bottom))
            scroll.reflectScrolledClipView(clip)
        }

        /// 放在滚动内容里，用来找到外面那层 `NSScrollView`。
        struct Probe: NSViewRepresentable {
            let owner: CCMacScrollGuard

            final class ProbeView: NSView {
                weak var owner: CCMacScrollGuard?
                override func viewDidMoveToWindow() {
                    super.viewDidMoveToWindow()
                    owner?.attach(window == nil ? nil : enclosingScrollView)
                }

                override func hitTest(_: NSPoint) -> NSView? { nil }
            }

            func makeNSView(context _: Context) -> ProbeView {
                let v = ProbeView()
                v.owner = owner
                return v
            }

            func updateNSView(_ v: ProbeView, context _: Context) {
                v.owner = owner
                if v.window != nil { owner.attach(v.enclosingScrollView) }
            }
        }
    }
#endif
