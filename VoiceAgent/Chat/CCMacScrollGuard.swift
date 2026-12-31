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
        /// 列表里此刻是否有行（消息或「处理中」卡片）。
        var hasRows = false
        /// 贴底且有行但 `LazyVStack` 一个可见行都没物化时，通知外层 `ScrollViewProxy` 滚到最后一行。
        var onBlankRecover: (() -> Void)?
        /// 用户手指还在触控板上 / 惯性还没停。
        var userScrolling = false

        private weak var scroll: NSScrollView?
        private var visibleIDs: Set<String> = []
        private var lastUserScroll = -Double.infinity
        private var trigger = -Double.infinity
        private var scheduled = false
        private var recoverBudget = 0

        /// 最后一次布局变化之后再盯这么久：新行真正画出来时行高还会变。
        private static let watch = 0.35
        private static let interval = 0.05
        private static let maxRecover = 5

        func rowAppeared(_ id: String) { visibleIDs.insert(id) }
        func rowDisappeared(_ id: String) { visibleIDs.remove(id) }
        func resetVisible() { visibleIDs.removeAll(keepingCapacity: true) }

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
        /// 滚过长消息时一帧里总高会变很多次，这里必须几乎不花时间：不该贴底就走，已经排了一次就不再排。
        /// （12-29 晚的教训：原来每变一次排 4 个定时器，占掉滚动时四成主线程。）
        @objc private func layoutChanged() {
            guard !userScrolling, follows() else { return }
            check()
        }

        /// 列表尾部换了 / 布局变了 / 用户松手了：接下来零点几秒内盯着，直到真的到底。同一时间最多排着一次核对。
        func check() {
            trigger = ProcessInfo.processInfo.systemUptime
            recoverBudget = Self.maxRecover
            guard !scheduled else { return }
            schedule(after: 0)
        }

        private func schedule(after delay: Double) {
            scheduled = true
            let run: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                scheduled = false
                correct()
                let watching = ProcessInfo.processInfo.systemUptime - trigger < Self.watch
                let recovering = follows() && hasRows && visibleIDs.isEmpty && recoverBudget > 0
                if !userScrolling, !scheduled, watching || recovering {
                    schedule(after: Self.interval)
                }
            }
            if delay == 0 { DispatchQueue.main.async { run() } } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { run() } }
        }

        private func correct() {
            guard let scroll, let doc = scroll.documentView, !userScrolling, lastUserScroll < trigger, follows() else { return }
            let clip = scroll.contentView
            let bottom = max(-scroll.contentInsets.top, doc.frame.maxY + scroll.contentInsets.bottom - clip.bounds.height)
            if abs(bottom - clip.bounds.minY) > 1 {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: bottom))
                scroll.reflectScrolledClipView(clip)
            }
            // macOS 27.3.1 LazyVStack 在底锚点 + 总高骤变时可能把已物化行留在视口上方导致白屏；
            // 轻挪 1pt 唤醒可见性裁剪并通知 SwiftUI 滚到最后一行。
            if hasRows, visibleIDs.isEmpty, recoverBudget > 0 {
                recoverBudget -= 1
                if clip.bounds.minY >= 1 {
                    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - 1))
                    scroll.reflectScrolledClipView(clip)
                }
                onBlankRecover?()
            }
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
