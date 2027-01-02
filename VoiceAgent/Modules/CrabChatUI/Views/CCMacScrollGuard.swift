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
        /// 贴底且视口内没有任何真实行与 `clip.bounds` 相交时，通知外层 `ScrollViewProxy` 滚到最后一行。
        var onBlankRecover: (() -> Void)?
        /// 多次轻挪＋`scrollTo` 仍空白时的兜底：重建 `ScrollViewReader`（按次数封顶，防死循环）。
        var onHardRecover: (() -> Void)?
        /// 诊断日志钩子（仅在触发空白恢复时写，避免刷屏；不直接依赖 `CCDiagLog` 以方便独立复现脚本复用）。
        var diagLog: ((String) -> Void)?
        /// 用户手指还在触控板上 / 惯性还没停。
        var userScrolling = false
        /// AppKit 层检测到用户开始/持续滚轮滚动时回调（兜底离散滚轮不经过 SwiftUI `.interacting` 的情形）。
        var onUserScroll: (() -> Void)?
        var onLiveScrollEnd: (() -> Void)?

        private weak var scroll: NSScrollView?
        private var visibleIDs: Set<String> = []
        /// 挂在每条已物化行上的轻量 `MarkerView`（只存在视口附近几条），用真实 `NSView` 几何判空，不轻信过期的 `onAppear`。
        private let markers = NSHashTable<NSView>.weakObjects()
        private var lastUserScroll = -Double.infinity
        private var trigger = -Double.infinity
        private var scheduled = false
        private var blankAttempts = 0
        private var hardRecoverUsed = 0
        private var loggedBurst = false

        /// 最后一次布局变化之后再盯这么久：需盖过 0.18s 侧栏动画与随后的行高重排。
        private static let watch = 0.55
        private static let interval = 0.05
        private static let maxRecover = 8
        private static let hardRecoverAttempt = 6
        private static let maxHardRecover = 2

        func rowAppeared(_ id: String) { visibleIDs.insert(id) }
        func rowDisappeared(_ id: String) { visibleIDs.remove(id) }
        func resetVisible() { visibleIDs.removeAll(keepingCapacity: true) }
        func resetHardRecover() { hardRecoverUsed = 0 }

        func registerMarker(_ v: NSView) { markers.add(v) }
        func unregisterMarker(_ v: NSView) { markers.remove(v) }

        /// 统计已物化行标记中，实际坐标与 `clip.bounds` 相交的数量。
        func markerStats(in scroll: NSScrollView) -> (total: Int, visible: Int) {
            guard let doc = scroll.documentView else { return (0, 0) }
            let clip = scroll.contentView
            let visRect = clip.bounds
            var total = 0
            var visible = 0
            for v in markers.allObjects {
                guard v.window != nil, v.isDescendant(of: doc) else { continue }
                total += 1
                let r = v.convert(v.bounds, to: clip)
                if r.width > 0.5, r.height > 0.5, r.intersects(visRect) {
                    visible += 1
                }
            }
            return (total, visible)
        }

        private func isCurrentlyBlank() -> Bool {
            guard hasRows, let scroll,
                  scroll.contentView.bounds.width > 1,
                  scroll.contentView.bounds.height > 1 else { return false }
            return markerStats(in: scroll).visible == 0
        }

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
            c.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: s)
            check()
        }

        func detach(_ s: NSScrollView?) {
            guard let s, s === scroll else { return }
            attach(nil)
        }

        @objc private func userScrolled() {
            lastUserScroll = ProcessInfo.processInfo.systemUptime
            onUserScroll?()
        }

        @objc private func liveScrollEnded() {
            lastUserScroll = ProcessInfo.processInfo.systemUptime
            onLiveScrollEnd?()
            if !userScrolling, follows() || isCurrentlyBlank() {
                check()
            }
        }

        /// 滚过长消息时一帧里总高会变很多次，这里必须几乎不花时间：不该贴底且非空白就走，已经排了一次就不再排。
        /// （12-29 晚的教训：原来每变一次排 4 个定时器，占掉滚动时四成主线程。）
        @objc private func layoutChanged() {
            guard !userScrolling else { return }
            if follows() || isCurrentlyBlank() {
                check()
            }
        }

        /// 列表尾部换了 / 布局变了 / 用户松手了：接下来零点几秒内盯着，直到真的到底或视口恢复有内容。同一时间最多排着一次核对。
        func check() {
            trigger = ProcessInfo.processInfo.systemUptime
            // 仍处于空白时保留 blankAttempts 计数，避免 doc.frame 抖动反复归零导致永远到不了 hardRecoverAttempt。
            if !isCurrentlyBlank() {
                blankAttempts = 0
                loggedBurst = false
            }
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
                let recovering = isCurrentlyBlank() && blankAttempts < Self.maxRecover
                if !userScrolling, !scheduled, watching || recovering {
                    schedule(after: Self.interval)
                }
            }
            if delay == 0 { DispatchQueue.main.async { run() } } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { run() } }
        }

        private func correct() {
            guard let scroll, let doc = scroll.documentView, !userScrolling, lastUserScroll < trigger else { return }
            let clip = scroll.contentView
            let bottom = max(-scroll.contentInsets.top, doc.frame.maxY + scroll.contentInsets.bottom - clip.bounds.height)
            let isFollowing = follows()
            if isFollowing, abs(bottom - clip.bounds.minY) > 1 {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: bottom))
                scroll.reflectScrolledClipView(clip)
            }
            // macOS 27.3.1 LazyVStack 在宽度变化或总高骤变时可能把已物化行滞留在视口外且不回调 onDisappear，
            // 甚至将已物化行清空；这里按真实 MarkerView 几何相交判空，贴底与读历史两种状态都能唤醒裁剪。
            guard hasRows, clip.bounds.width > 1, clip.bounds.height > 1 else { return }
            let stats = markerStats(in: scroll)
            if stats.visible > 0 {
                blankAttempts = 0
                loggedBurst = false
                return
            }
            guard blankAttempts < Self.maxRecover else { return }
            blankAttempts += 1
            let attempt = blankAttempts
            if (attempt == 2 && !loggedBurst) || attempt == Self.hardRecoverAttempt {
                loggedBurst = true
                diagLog?("blank attempt=\(attempt) fol=\(isFollowing) clip=(\(Int(clip.bounds.minX)),\(Int(clip.bounds.minY)),\(Int(clip.bounds.width)),\(Int(clip.bounds.height))) docH=\(Int(doc.frame.height)) markers=\(stats.visible)/\(stats.total) visIDs=\(visibleIDs.count)")
            }
            if isFollowing {
                if attempt == Self.hardRecoverAttempt, hardRecoverUsed < Self.maxHardRecover {
                    hardRecoverUsed += 1
                    onHardRecover?()
                    return
                }
                let step: CGFloat = attempt <= 4 ? 1 : max(8, clip.bounds.height * 0.25)
                let delta: CGFloat = clip.bounds.minY >= step ? -step : (bottom - clip.bounds.minY >= step ? step : 0)
                if delta != 0 {
                    nudgeAndRestore(scroll: scroll, delta: delta, restoreToBottom: true, savedY: bottom)
                }
                onBlankRecover?()
            } else {
                // 读历史时 resize 掉进空白：轻挪唤醒裁剪后回到原位，不抢滚到底部。
                let savedY = clip.bounds.minY
                let step: CGFloat = attempt <= 4 ? 1 : max(8, clip.bounds.height * 0.25)
                let delta: CGFloat = savedY >= step ? -step : (bottom - savedY >= step ? step : 0)
                if delta != 0 {
                    nudgeAndRestore(scroll: scroll, delta: delta, restoreToBottom: false, savedY: savedY)
                } else {
                    doc.needsLayout = true
                    doc.layoutSubtreeIfNeeded()
                    scroll.reflectScrolledClipView(clip)
                }
            }
        }

        private func nudgeAndRestore(scroll: NSScrollView, delta: CGFloat, restoreToBottom: Bool, savedY: CGFloat) {
            let clip = scroll.contentView
            let token = trigger
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
            scroll.reflectScrolledClipView(clip)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self, weak scroll] in
                guard let self, let scroll, let doc = scroll.documentView,
                      !self.userScrolling, self.lastUserScroll < token else { return }
                let c = scroll.contentView
                let targetY: CGFloat
                if restoreToBottom, self.follows() {
                    targetY = max(-scroll.contentInsets.top, doc.frame.maxY + scroll.contentInsets.bottom - c.bounds.height)
                } else if !restoreToBottom {
                    let maxY = max(-scroll.contentInsets.top, doc.frame.maxY + scroll.contentInsets.bottom - c.bounds.height)
                    targetY = min(max(-scroll.contentInsets.top, savedY), maxY)
                } else {
                    return
                }
                c.scroll(to: NSPoint(x: c.bounds.minX, y: targetY))
                scroll.reflectScrolledClipView(c)
            }
        }

        /// 挂在每条已物化行上的零命中标记，供 `markerStats` 用真实 `NSView` 几何判断是否落在视口内。
        struct RowMarker: NSViewRepresentable {
            let owner: CCMacScrollGuard

            final class MarkerView: NSView {
                weak var owner: CCMacScrollGuard?
                override func viewDidMoveToWindow() {
                    super.viewDidMoveToWindow()
                    if window != nil { owner?.registerMarker(self) } else { owner?.unregisterMarker(self) }
                }
                override func hitTest(_: NSPoint) -> NSView? { nil }
            }

            func makeNSView(context _: Context) -> MarkerView {
                let v = MarkerView()
                v.owner = owner
                owner.registerMarker(v)
                return v
            }

            func updateNSView(_ v: MarkerView, context _: Context) {
                v.owner = owner
                if v.window != nil { owner.registerMarker(v) }
            }

            static func dismantleNSView(_ v: MarkerView, coordinator _: ()) {
                v.owner?.unregisterMarker(v)
            }
        }

        /// 放在滚动内容里，用来找到外面那层 `NSScrollView`。
        struct Probe: NSViewRepresentable {
            let owner: CCMacScrollGuard

            final class ProbeView: NSView {
                weak var owner: CCMacScrollGuard?
                weak var attachedScroll: NSScrollView?
                override func viewDidMoveToWindow() {
                    super.viewDidMoveToWindow()
                    if window != nil {
                        let s = enclosingScrollView
                        attachedScroll = s
                        owner?.attach(s)
                    } else {
                        // 重建 ScrollView 时旧 Probe 可能晚于新 Probe 卸载：只解绑自己曾绑过的那一个。
                        owner?.detach(attachedScroll)
                        attachedScroll = nil
                    }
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
                if v.window != nil {
                    let s = v.enclosingScrollView
                    v.attachedScroll = s
                    owner.attach(s)
                }
            }
        }
    }
#endif
