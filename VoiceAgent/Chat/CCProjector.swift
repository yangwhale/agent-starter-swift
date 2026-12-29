#if os(macOS)
    import A2UICore
    import A2UISwiftUI
    import AppKit
    import BasicCatalogSwiftUI
    import SwiftUI

    /// 投屏卡「放大看」的窗口（Chris 12-29 17:55：官方弹窗又小又拖不动，表格最右一列被裁）。
    /// 独立窗口，默认跟主窗口差不多大，能拖大小、能全屏；全 App 只开一个，再点别的卡就换内容，大小位置沿用。
    /// 图片能双指 / ⌘± 缩放，表格跟着窗口宽度换行。Esc、⌘W 关。
    final class CCProjector {
        static let shared = CCProjector()

        private var window: CCProjectorWindow?

        /// 服务端 `show` 模板里「放大看」的内容节点（`docs/a2ui-app-handoff.md` §13.1）。
        static func handles(_ content: Node) -> Bool { content.id == "z_col" }

        func open(_ content: Node, environment: EnvironmentValues) {
            let zoom = CCProjectorZoom()
            let root = CCProjectorView(content: content, zoom: zoom).environment(\.self, environment)
            let main = NSApp.mainWindow.flatMap { $0 === window ? nil : $0 } ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0 !== window }

            let w = window ?? CCProjectorWindow(
                contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
            )
            if window == nil {
                w.isReleasedWhenClosed = false
                w.contentMinSize = NSSize(width: 600, height: 400)
                let screen = (main?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
                let base = main?.frame ?? screen
                w.setFrame(base.insetBy(dx: base.width * 0.03, dy: base.height * 0.03).intersection(screen), display: false)
                window = w
            }
            w.collectionBehavior = main?.styleMask.contains(.fullScreen) == true ? [.fullScreenAuxiliary, .moveToActiveSpace] : [.fullScreenPrimary, .moveToActiveSpace]
            w.appearance = main?.effectiveAppearance
            w.title = Self.title(content)
            w.zoom = zoom
            let frame = w.frame
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            w.contentView = host
            w.setFrame(frame, display: true)
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        }

        private static func title(_ content: Node) -> String {
            let t = content.children(for: "children").first { $0.id == "z_title" }?.string(for: "text") ?? "放大看"
            return t.replacingOccurrences(of: "**", with: "")
        }
    }

    /// 快捷键在窗口这一层接：菜单里的 ⌘W 会去关主窗口的侧栏标签，要抢在它前面。
    final class CCProjectorWindow: NSWindow {
        var zoom: CCProjectorZoom?

        override func cancelOperation(_: Any?) { performClose(nil) }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { performClose(nil) } else { super.keyDown(with: event) }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection([.command, .option, .control]) == .command else {
                return super.performKeyEquivalent(with: event)
            }
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil)
            case "=", "+": zoom?.step(1.25)
            case "-": zoom?.step(1 / 1.25)
            case "0": zoom?.fit()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }

        override func close() {
            super.close()
            contentView = NSView()   // 视频停掉、图片内存放掉
            zoom = nil
        }
    }

    /// 图片缩放。真正的倍数在 `NSScrollView` 上，这里只传命令、回显百分比。
    @Observable
    final class CCProjectorZoom {
        var percent = 100
        @ObservationIgnored weak var view: CCZoomScrollView?

        func step(_ factor: CGFloat) { view?.zoom(to: (view?.magnification ?? 1) * factor) }
        func fit() { view?.fit() }
        func actual() { view?.zoom(to: 1) }
    }

    private struct CCProjectorView: View {
        let content: Node
        let zoom: CCProjectorZoom

        private var children: [Node] { content.children(for: "children") }
        private var media: (id: String, isVideo: Bool)? {
            for n in children where n.type == "Image" || n.type == "Video" {
                if let id = CCA2UICatalogs.fileID(n.string(for: "url")) { return (id, n.type == "Video") }
            }
            return nil
        }

        private var caption: String { children.first { $0.id == "z_cap" }?.string(for: "text") ?? "" }

        var body: some View {
            Group {
                if let media {
                    VStack(spacing: 0) {
                        CCFileMediaView(id: media.id, large: true) { url in
                            if media.isVideo {
                                CCLoopingVideo(url: url, large: true).padding(16)
                            } else {
                                CCZoomImage(url: url, zoom: zoom)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        footer(showsZoom: !media.isVideo)
                    }
                } else {
                    ScrollView(.vertical) {
                        ComponentNodeView(node: content)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                    }
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }

        private func footer(showsZoom: Bool) -> some View {
            HStack(spacing: 10) {
                Text(verbatim: caption)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer(minLength: 12)
                if showsZoom {
                    Button { zoom.step(1 / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                        .help(Text(verbatim: "缩小（⌘−）"))
                        .accessibilityLabel(Text(verbatim: "缩小"))
                    Text(verbatim: "\(zoom.percent)%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 44)
                    Button { zoom.step(1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                        .help(Text(verbatim: "放大（⌘+）"))
                        .accessibilityLabel(Text(verbatim: "放大"))
                    Button { zoom.fit() } label: { Text(verbatim: "适合窗口") }
                        .help(Text(verbatim: "⌘0"))
                    Button { zoom.actual() } label: { Text(verbatim: "原图大小") }
                }
            }
            .controlSize(.regular)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private struct CCZoomImage: NSViewRepresentable {
        let url: URL
        let zoom: CCProjectorZoom

        func makeNSView(context _: Context) -> CCZoomScrollView {
            let v = CCZoomScrollView(url: url)
            let zoom = zoom
            v.onZoom = { [weak zoom] m in
                let p = Int((m * 100).rounded())
                // 可能在布局过程中回来，错开一拍再改状态
                DispatchQueue.main.async { if zoom?.percent != p { zoom?.percent = p } }
            }
            zoom.view = v
            return v
        }

        func updateNSView(_: CCZoomScrollView, context _: Context) {}
    }

    /// 图片放在 `NSScrollView` 里：双指缩放、滚动用系统的。没手动缩放过就一直适合窗口；双击在「适合窗口 / 原图大小」之间切；按住拖动平移。
    final class CCZoomScrollView: NSScrollView {
        var onZoom: ((CGFloat) -> Void)?
        private var fits = true
        private let pixels: NSSize

        init(url: URL) {
            let image = NSImage(contentsOf: url)
            let rep = image?.representations.first
            pixels = NSSize(width: max(1, rep?.pixelsWide ?? 1), height: max(1, rep?.pixelsHigh ?? 1))
            image?.size = pixels
            super.init(frame: .zero)
            let clip = CenteringClipView()
            clip.drawsBackground = false
            contentView = clip
            drawsBackground = false
            hasHorizontalScroller = true
            hasVerticalScroller = true
            autohidesScrollers = true
            scrollerStyle = .overlay
            allowsMagnification = true
            minMagnification = 0.05
            maxMagnification = 8
            let v = PanImageView(frame: NSRect(origin: .zero, size: pixels))
            v.imageScaling = .scaleAxesIndependently
            v.image = image
            v.onDoubleClick = { [weak self] in
                guard let self else { return }
                if fits { zoom(to: 1) } else { fit() }
            }
            documentView = v
            NotificationCenter.default.addObserver(self, selector: #selector(pinched), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
            NotificationCenter.default.addObserver(self, selector: #selector(report), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            if fits { applyFit() }
        }

        func fit() {
            fits = true
            applyFit()
        }

        func zoom(to m: CGFloat) {
            fits = false
            let r = documentVisibleRect
            setMagnification(min(maxMagnification, max(minMagnification, m)), centeredAt: NSPoint(x: r.midX, y: r.midY))
            report()
        }

        private func applyFit() {
            guard bounds.width > 1, bounds.height > 1 else { return }
            let m = min(bounds.width / pixels.width, bounds.height / pixels.height)
            if abs(magnification - m) > 0.0005 { magnification = m }
            report()
        }

        @objc private func pinched() { fits = false }
        @objc private func report() { onZoom?(magnification) }

        /// 图比窗口小时居中（系统默认贴左下角）。
        private final class CenteringClipView: NSClipView {
            override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
                var r = super.constrainBoundsRect(proposed)
                guard let doc = documentView?.frame else { return r }
                if r.width > doc.width { r.origin.x = (doc.width - r.width) / 2 }
                if r.height > doc.height { r.origin.y = (doc.height - r.height) / 2 }
                return r
            }
        }

        private final class PanImageView: NSImageView {
            var onDoubleClick: (() -> Void)?
            private var last: NSPoint?

            override func mouseDown(with event: NSEvent) {
                if event.clickCount == 2 { onDoubleClick?(); return }
                last = event.locationInWindow
                NSCursor.closedHand.push()
            }

            override func mouseDragged(with event: NSEvent) {
                guard let last, let scroll = enclosingScrollView else { return }
                let p = event.locationInWindow, m = scroll.magnification, clip = scroll.contentView
                let o = clip.bounds.origin
                var r = clip.bounds
                r.origin = NSPoint(x: o.x - (p.x - last.x) / m, y: o.y - (p.y - last.y) / m * (clip.isFlipped ? -1 : 1))
                clip.setBoundsOrigin(clip.constrainBoundsRect(r).origin)
                scroll.reflectScrolledClipView(clip)
                self.last = p
            }

            override func mouseUp(with _: NSEvent) {
                if last != nil { NSCursor.pop() }
                last = nil
            }
        }
    }
#endif
