#if os(iOS) || os(macOS)
import SwiftUI
#if os(iOS)
    import QuickLook
    import UIKit
#elseif os(macOS)
    import AppKit
    import Quartz
#endif

// 统一文件分享与 Quick Look 预览封装（Chris 2026-12-27 19:38）：
// 1. 任何文件预览（PDF / 图片 / Office docx / Markdown / 代码 / Quick Look）右上角都必须有清楚可见的系统分享按钮，
//    点击弹出系统分享面板（iOS: UIActivityViewController；macOS: NSSharingServicePicker），支持微信、飞书、存到文件、AirDrop；
// 2. 分享出去的 URL 经 `CCFileShareRules.materializeShareURL` 保证带原文件名和正确扩展名，绝不用临时乱码名；
// 3. 聊天文件卡片 / 图片长按菜单始终提供「分享」（本地未下载时自动拉取后立刻弹出系统分享面板）。

/// Quick Look 模态预览的数据载体（带原文件名与 MIME，确保预览标题与分享文件名一致）。
struct CCQuickLookItem: Identifiable, Equatable {
    let url: URL
    let name: String
    let mime: String

    init(url: URL, name: String, mime: String = "") {
        self.url = url
        self.name = name
        self.mime = mime
    }

    var id: String { "\(url.path)|\(name)" }
}

@MainActor
enum CCFileShare {
    private static var stagingRoot: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("CCShareStaging", isDirectory: true)
    }

    /// 拿到带「原文件名 + 正确扩展名」的本地 URL（不复制多余文件，优先 hardlink）。
    static func prepareURL(sourceURL: URL, originalName: String, mime: String = "") -> URL {
        CCFileShareRules.materializeShareURL(
            sourceURL: sourceURL,
            originalName: originalName,
            mime: mime,
            stagingRoot: stagingRoot
        )
    }

    /// 弹出系统分享面板（iOS: UIActivityViewController；macOS: NSSharingServicePicker）。
    static func present(url sourceURL: URL, name: String, mime: String = "") {
        let shareURL = prepareURL(sourceURL: sourceURL, originalName: name, mime: mime)
        #if os(iOS)
            presentIOS(shareURL: shareURL)
        #elseif os(macOS)
            presentMac(shareURL: shareURL)
        #endif
    }

    /// 若文件在本地直接分享；不在本地则先从服务端取原文件再立刻弹出系统分享面板（用于聊天文件卡片长按「分享」）。
    static func fetchAndPresent(slot: CCRoomSlot, meta: CCAttachMeta) {
        let store = CCFileStore.shared
        if let local = slot.attach.localFile(meta.id) ?? store.fullURL(room: slot.name, id: meta.id) {
            store.touch(local)
            present(url: local, name: meta.name, mime: meta.mime)
            return
        }
        Task { @MainActor in
            if let fetched = await store.fetch(slot, id: meta.id, variant: .full, sizeHint: meta.size) {
                present(url: fetched, name: meta.name, mime: meta.mime)
            }
        }
    }

    #if os(iOS)
        private static func presentIOS(shareURL: URL) {
            guard let topVC = topMostViewController() else { return }
            let activity = UIActivityViewController(activityItems: [shareURL], applicationActivities: nil)
            if let pop = activity.popoverPresentationController {
                pop.sourceView = topVC.view
                let bounds = topVC.view.bounds
                pop.sourceRect = CGRect(x: max(bounds.midX, bounds.maxX - 44), y: 44, width: 1, height: 1)
                pop.permittedArrowDirections = [.up, .any]
            }
            topVC.present(activity, animated: true)
        }

        private static func topMostViewController() -> UIViewController? {
            let scenes = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
            let window = scenes
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
                ?? scenes.flatMap(\.windows).first
            var vc = window?.rootViewController
            while let presented = vc?.presentedViewController, !presented.isBeingDismissed {
                vc = presented
            }
            return vc
        }
    #elseif os(macOS)
        private static func presentMac(shareURL: URL) {
            let picker = NSSharingServicePicker(items: [shareURL])
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible),
                  let contentView = window.contentView else { return }
            let mouseInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let local = contentView.convert(mouseInWindow, from: nil)
            let clampedX = min(max(local.x, 12), max(12, contentView.bounds.width - 12))
            let clampedY = min(max(local.y, 12), max(12, contentView.bounds.height - 12))
            let rect = NSRect(x: clampedX, y: clampedY, width: 1, height: 1)
            picker.show(relativeTo: rect, of: contentView, preferredEdge: .minY)
        }
    #endif
}

// MARK: - 通用右上角系统分享按钮（iOS 弹 UIActivityViewController；macOS 锚定按钮弹 NSSharingServicePicker）

struct CCShareButton: View {
    let url: URL
    let name: String
    var mime: String = ""
    var compact: Bool = false
    var foreground: Color? = nil

    var body: some View {
        #if os(macOS)
            CCMacSharePickerButton(url: url, name: name, mime: mime, compact: compact, foreground: foreground)
                .frame(width: compact ? 26 : 30, height: compact ? 26 : 30)
                .help(Text(verbatim: "分享"))
                .accessibilityLabel(Text(verbatim: "分享"))
        #else
            Button {
                CCFileShare.present(url: url, name: name, mime: mime)
            } label: {
                if let foreground {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: compact ? 14 : 17, weight: .semibold))
                        .foregroundStyle(foreground)
                        .frame(width: compact ? 28 : 36, height: compact ? 28 : 36)
                        .contentShape(Rectangle())
                } else {
                    Label { Text(verbatim: "分享") } icon: { Image(systemName: "square.and.arrow.up") }
                }
            }
            .accessibilityLabel(Text(verbatim: "分享"))
        #endif
    }
}

#if os(macOS)
    /// macOS 锚定在按钮正下方的 `NSSharingServicePicker` 触发按钮。
    private struct CCMacSharePickerButton: NSViewRepresentable {
        let url: URL
        let name: String
        let mime: String
        let compact: Bool
        let foreground: Color?

        func makeCoordinator() -> Coordinator { Coordinator(url: url, name: name, mime: mime) }

        func makeNSView(context: Context) -> NSButton {
            let btn = NSButton()
            btn.bezelStyle = .regularSquare
            btn.isBordered = false
            btn.imagePosition = .imageOnly
            btn.toolTip = "分享"
            btn.target = context.coordinator
            btn.action = #selector(Coordinator.openPicker(_:))
            applyAppearance(to: btn)
            return btn
        }

        func updateNSView(_ btn: NSButton, context: Context) {
            context.coordinator.url = url
            context.coordinator.name = name
            context.coordinator.mime = mime
            applyAppearance(to: btn)
        }

        private func applyAppearance(to btn: NSButton) {
            let size: CGFloat = compact ? 13 : 15
            let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
            btn.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "分享")?
                .withSymbolConfiguration(cfg)
            if let foreground {
                btn.contentTintColor = NSColor(foreground)
            } else {
                btn.contentTintColor = .secondaryLabelColor
            }
        }

        final class Coordinator: NSObject {
            var url: URL
            var name: String
            var mime: String

            init(url: URL, name: String, mime: String) {
                self.url = url
                self.name = name
                self.mime = mime
            }

            @MainActor
            @objc func openPicker(_ sender: NSButton) {
                let shareURL = CCFileShare.prepareURL(sourceURL: url, originalName: name, mime: mime)
                let picker = NSSharingServicePicker(items: [shareURL])
                picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            }
        }
    }
#endif

// MARK: - 替代 SwiftUI `.quickLookPreview` 的带右上角系统分享按钮预览页

extension View {
    /// 替代 SwiftUI `.quickLookPreview`：
    /// - iOS 用 `NavigationStack` 包一层 `QLPreviewController`（`UIViewControllerRepresentable`），右上角固定显示系统分享按钮，
    ///   避免 SwiftUI `.quickLookPreview` 在 iOS 上隐藏或丢失分享入口；
    /// - macOS 用带顶栏的 `QLPreviewView` sheet，右上角同样提供 `NSSharingServicePicker` 分享 / 存储为… / 用默认应用打开。
    func ccQuickLookPreview(_ item: Binding<CCQuickLookItem?>) -> some View {
        #if os(macOS)
            sheet(item: item) { it in
                CCQuickLookModalSheet(item: it)
            }
        #else
            fullScreenCover(item: item) { it in
                CCQuickLookModalSheet(item: it)
            }
        #endif
    }
}

private struct CCQuickLookModalSheet: View {
    let item: CCQuickLookItem
    @Environment(\.dismiss) private var dismiss

    private var shareURL: URL {
        CCFileShare.prepareURL(sourceURL: item.url, originalName: item.name, mime: item.mime)
    }

    var body: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(Text(verbatim: "关闭"))

                    Text(verbatim: item.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 0)

                    Button { CCAttachMac.saveAs(shareURL, name: item.name) } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 13))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(Text(verbatim: "存储为…"))

                    CCShareButton(url: item.url, name: item.name, mime: item.mime, compact: true)

                    Button { NSWorkspace.shared.open(shareURL) } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 13))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(Text(verbatim: "用默认应用打开"))
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                Divider()
                CCQuickLookView(url: shareURL)
            }
            .frame(minWidth: 560, idealWidth: 820, minHeight: 420, idealHeight: 720)
        #else
            NavigationStack {
                CCQLPreviewControllerHost(url: shareURL, title: item.name)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(Text(verbatim: item.name))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { dismiss() } label: { Text(verbatim: "完成") }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            CCShareButton(url: item.url, name: item.name, mime: item.mime)
                        }
                    }
            }
        #endif
    }
}

#if os(iOS)
    /// `QLPreviewItem` 实现（全部属性 `nonisolated`，避免 Swift 6 DataSource 回调隔离陷阱）。
    private nonisolated final class CCQLPreviewItem: NSObject, QLPreviewItem {
        let previewItemURL: URL?
        let previewItemTitle: String?

        init(url: URL, title: String) {
            previewItemURL = url
            previewItemTitle = title
            super.init()
        }
    }

    /// `UIViewControllerRepresentable` 包装 `QLPreviewController`，内嵌在 `NavigationStack` 下由我们掌控顶栏「完成」与右上角「分享」。
    private struct CCQLPreviewControllerHost: UIViewControllerRepresentable {
        let url: URL
        let title: String

        func makeCoordinator() -> Coordinator {
            Coordinator(item: CCQLPreviewItem(url: url, title: title))
        }

        func makeUIViewController(context: Context) -> QLPreviewController {
            let vc = QLPreviewController()
            vc.dataSource = context.coordinator
            return vc
        }

        func updateUIViewController(_ vc: QLPreviewController, context: Context) {
            if context.coordinator.item.previewItemURL != url || context.coordinator.item.previewItemTitle != title {
                context.coordinator.item = CCQLPreviewItem(url: url, title: title)
                vc.reloadData()
            }
        }

        final class Coordinator: NSObject, QLPreviewControllerDataSource {
            nonisolated(unsafe) var item: CCQLPreviewItem

            init(item: CCQLPreviewItem) {
                self.item = item
            }

            nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

            nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
                item
            }
        }
    }
#endif
#endif
