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
            if let slot = environment.ccA2UISlot,
               let sid = environment.ccA2UISurfaceID,
               let model = CCLectureStageView.makeModel(slot: slot, surfaceID: sid, fallbackNode: content) {
                openStage(model, fallbackNode: content, environment: environment)
                return
            }
            let zoom = CCImageZoom()
            let root = CCProjectorView(content: content, zoom: zoom).environment(\.self, environment)
            presentWindow(root: AnyView(root), title: Self.title(content), zoom: zoom, stageModel: nil)
        }

        func openStage(
            slot: CCRoomSlot,
            lineID: String? = nil,
            surfaceID: String?,
            fallbackFileID: String? = nil,
            fallbackKind: String = "image",
            fallbackTitle: String? = nil,
            environment: EnvironmentValues
        ) {
            guard let model = CCLectureStageView.makeModel(
                slot: slot, surfaceID: surfaceID, lineID: lineID,
                fallbackFileID: fallbackFileID, fallbackKind: fallbackKind, fallbackTitle: fallbackTitle
            ) else { return }
            openStage(model, fallbackNode: nil, environment: environment)
        }

        func openImage(url: URL, title: String, caption: String, environment: EnvironmentValues) {
            let zoom = CCImageZoom()
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let root = CCProjectorImageView(url: url, caption: caption, zoom: zoom)
                .environment(\.self, environment)
            presentWindow(root: AnyView(root), title: trimmedTitle.isEmpty ? "放大看" : trimmedTitle, zoom: zoom, stageModel: nil)
        }

        func openRoomStage(slot: CCRoomSlot, environment: EnvironmentValues) {
            let model = CCLectureStageView.makeRoomModel(slot: slot)
            openStage(model, fallbackNode: nil, environment: environment)
        }

        private func openStage(_ model: CCLectureStageModel, fallbackNode: Node?, environment: EnvironmentValues) {
            let zoom = CCImageZoom()
            let title = model.visibleSlide?.title.isEmpty == false ? model.visibleSlide!.title : "讲课画板"
            let root = CCLectureStageView(model: model, fallbackNode: fallbackNode, zoom: zoom, onTitleChange: { [weak self] t in
                self?.window?.title = t
            }) { [weak self] in
                self?.window?.performClose(nil)
            }
            .environment(\.self, environment)
            presentWindow(root: AnyView(root), title: title, zoom: zoom, stageModel: model)
        }

        private func presentWindow(root: AnyView, title: String, zoom: CCImageZoom, stageModel: CCLectureStageModel?) {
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
            w.title = title
            w.zoom = zoom
            w.onPrevSlide = stageModel.map { m in { [weak m] in if let m, let i = m.visibleIndex, i > 0 { m.userPaged(to: i - 1) } } }
            w.onNextSlide = stageModel.map { m in { [weak m] in if let m, let i = m.visibleIndex, i + 1 < m.slides.count { m.userPaged(to: i + 1) } } }
            w.onTogglePlay = stageModel.map { m in { [weak m] in m?.primaryPlayPause() } }
            w.onToggleLayout = stageModel.map { m in { [weak m] in m?.toggleLayout() } }
            w.onHoverMove = stageModel.map { m in { [weak m] x, y in m?.onPointerMove?(x, y) } }
            w.onHoverExit = stageModel.map { m in { [weak m] in m?.onPointerExit?() } }
            let frame = w.frame
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            w.contentView = host
            w.installHoverTracking(enabled: stageModel != nil)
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
        var zoom: CCImageZoom?
        var onPrevSlide: (() -> Void)?
        var onNextSlide: (() -> Void)?
        var onTogglePlay: (() -> Void)?
        var onToggleLayout: (() -> Void)?
        var onHoverMove: ((Double, Double) -> Void)?
        var onHoverExit: (() -> Void)?
        private var hoverTrackingArea: NSTrackingArea?

        func installHoverTracking(enabled: Bool) {
            if let old = hoverTrackingArea {
                contentView?.removeTrackingArea(old)
                hoverTrackingArea = nil
            }
            acceptsMouseMovedEvents = enabled
            guard enabled, let view = contentView else { return }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            view.addTrackingArea(area)
            hoverTrackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            let p = event.locationInWindow
            onHoverMove?(Double(p.x), Double(p.y))
        }

        override func mouseMoved(with event: NSEvent) {
            super.mouseMoved(with: event)
            let p = event.locationInWindow
            onHoverMove?(Double(p.x), Double(p.y))
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            onHoverExit?()
        }

        override func cancelOperation(_: Any?) { performClose(nil) }

        override func keyDown(with event: NSEvent) {
            if firstResponder is NSTextView {
                super.keyDown(with: event)
                return
            }
            let noMods = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            if noMods, event.charactersIgnoringModifiers?.lowercased() == "t", let onToggleLayout {
                onToggleLayout()
                return
            }
            switch event.keyCode {
            case 53: performClose(nil)
            case 123: onPrevSlide?()
            case 124: onNextSlide?()
            case 49: onTogglePlay?()
            default: super.keyDown(with: event)
            }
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
            if let old = hoverTrackingArea {
                contentView?.removeTrackingArea(old)
                hoverTrackingArea = nil
            }
            acceptsMouseMovedEvents = false
            contentView = NSView()   // 视频停掉、图片内存放掉
            zoom = nil
            onPrevSlide = nil
            onNextSlide = nil
            onTogglePlay = nil
            onToggleLayout = nil
            onHoverMove = nil
            onHoverExit = nil
        }
    }

    private struct CCProjectorView: View {
        let content: Node
        let zoom: CCImageZoom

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
                        CCProjectorFooter(caption: caption, zoom: zoom, showsZoom: !media.isVideo)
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
    }

    private struct CCProjectorImageView: View {
        let url: URL
        let caption: String
        let zoom: CCImageZoom

        var body: some View {
            VStack(spacing: 0) {
                CCZoomImage(url: url, zoom: zoom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                CCProjectorFooter(caption: caption, zoom: zoom, showsZoom: true)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private struct CCProjectorFooter: View {
        let caption: String
        let zoom: CCImageZoom
        let showsZoom: Bool

        var body: some View {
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
#endif
