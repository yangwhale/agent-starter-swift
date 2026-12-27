import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS) || os(macOS)
    import QuickLook
#endif
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

// 附件第一期（2026-12-14）的界面：发送前的托盘、聊天里的图片气泡 / 文件卡片、全屏看图、
// 拍照、拖拽。规则全在 `CCAttachRules`，发在 `CCAttachSender`，收和缓存在 `CCFileStore`。
//
// 系统 API 的版本要求（App 部署目标 iOS / macOS 26，全部满足）：
//   PhotosPicker / `.photosPicker`         iOS 16 / macOS 13
//   `.fileImporter(allowsMultipleSelection:)` iOS 14 / macOS 11
//   `.quickLookPreview(_:)`                iOS 14 / macOS 11（QuickLook 框架的 SwiftUI 扩展）
//   ShareLink                              iOS 16 / macOS 13
//   MagnifyGesture                         iOS 17 / macOS 14
//   UIImagePickerController(.camera)       iOS 2（只有 iOS；visionOS 没有相机来源）

/// 托盘 / ＋ 面板里选的那几种来源。
enum CCAttachPick: Equatable {
    case photos, camera, files, location
}

extension Image {
    init(ccPlatform img: CCPlatformImage) {
        #if os(macOS)
            self.init(nsImage: img)
        #else
            self.init(uiImage: img)
        #endif
    }
}

// MARK: - 发送前的托盘（设计 §4.2）

/// 输入框上方一排 64pt 缩略图，每张右上角一个 ×；文件显示图标 ＋ 截短的名字 ＋ 大小。
/// 上面一行红字提示（超限 / 读不出来）。托盘空、也没有提示时什么都不画（不占高度）。
///
/// `onSend` 非 nil 就在最右边放一颗「发送」（手机语音模式下没有输入框，靠它发；
/// 打字模式下键盘的发送键同样会整组发出去，见 `ChatInputView.sendMessage`）。
struct CCAttachTray: View {
    let sender: CCAttachSender
    var onSend: (() -> Void)?

    static let tile: CGFloat = 64

    var body: some View {
        if !sender.tray.isEmpty || sender.notice != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let n = sender.notice {
                    Text(verbatim: n)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .transition(.opacity)
                }
                if !sender.tray.isEmpty {
                    HStack(alignment: .center, spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(sender.tray) { item in
                                    CCAttachTrayTile(sender: sender, item: item)
                                }
                            }
                            .padding(.top, 6)       // 给右上角的 × 留出半个身位
                            .padding(.trailing, 6)
                        }
                        if let onSend {
                            Button(action: onSend) {
                                Text(verbatim: "发送")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .frame(height: 32)
                                    .background(Capsule().fill(sender.canSend ? CCChatLook.brand : Color.gray.opacity(0.5)))
                            }
                            .buttonStyle(.plain)
                            .disabled(!sender.canSend)
                            .accessibilityLabel(Text(verbatim: "发送 \(sender.tray.count) 个附件"))
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct CCAttachTrayTile: View {
    let sender: CCAttachSender
    let item: CCAttachSender.TrayItem

    var body: some View {
        let side = CCAttachTray.tile
        ZStack {
            if item.image, let u = CCFileStore.shared.thumbURL(room: sender.roomName, id: item.id),
               let img = CCFileStore.shared.image(at: u) {
                Image(ccPlatform: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipped()
            } else if item.image {
                Color.gray.opacity(0.15)
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                Color.gray.opacity(0.12)
                VStack(spacing: 2) {
                    Image(systemName: CCAttachRules.fileSymbol(name: item.name, mime: item.mime))
                        .font(.system(size: 18))
                    Text(verbatim: item.name)
                        .font(.system(size: 9))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.size > 0 {
                        Text(verbatim: CCAttachRules.byteLabel(item.size))
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(4)
                .foregroundStyle(.primary)
            }
            stateBadge
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button {
                sender.remove(item.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.black.opacity(0.6))
                    .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel(Text(verbatim: "删掉 \(item.name)"))
        }
        .help(Text(verbatim: item.name))
    }

    @ViewBuilder
    private var stateBadge: some View {
        switch item.state {
        case .preparing, .uploading:
            ProgressView()
                .controlSize(.small)
                .padding(6)
                .background(Circle().fill(.black.opacity(0.35)))
        case .uploaded:
            EmptyView()
        case let .failed(why):
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.white, .red)
                .help(Text(verbatim: why))
                .accessibilityLabel(Text(verbatim: "上传失败：\(why)，点发送会重传"))
        }
    }
}

// MARK: - 聊天里的附件

/// 一行里的附件，一个附件一个气泡、竖着排（第一期不做九宫格，设计 §4.4）。
struct CCAttachPieces: View {
    let slot: CCRoomSlot
    let pieces: [CCAttachRules.Piece]
    let mine: Bool
    /// 宽屏（Mac / iPad 两栏）用 280×360 的上限，手机 220×300。
    let wide: Bool
    /// 聊天气泡的内容上限（`ChatView.bubbleLimit`，左右同一个数）。图片宽度再按它封一道：
    /// 平时 280 远小于它，只有很窄的 Mac 窗口才起作用，免得图比旁边的文字气泡还宽。
    var maxWidth: CGFloat = .infinity

    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 2 * .grid) {
            ForEach(pieces) { p in
                switch p {
                case let .image(m): CCAttachImageBubble(slot: slot, meta: m, wide: wide, maxWidth: maxWidth)
                case let .file(m): CCAttachFileCard(slot: slot, meta: m)
                }
            }
        }
    }
}

/// 打开大图时要的东西。
struct CCAttachViewerItem: Identifiable {
    let url: URL
    let name: String
    /// 原件过期了、只能看缩略图。
    let thumbOnly: Bool
    var mime: String = ""
    var id: String { url.path }
}

/// 图片气泡：按宽高比缩放的缩略图，点开全屏（缩放 / 保存 / 分享）。缩略图本地没有就去服务端取。
struct CCAttachImageBubble: View {
    let slot: CCRoomSlot
    let meta: CCAttachMeta
    let wide: Bool
    /// 聊天气泡的内容上限（见 `CCAttachPieces.maxWidth`）。
    var maxWidth: CGFloat = .infinity
    @State private var viewer: CCAttachViewerItem?
    /// Mac / iPad：图片进 sidebar tab（带全屏按钮，Q6）；iPhone 照旧全屏（返回 false 走下面的老路）。
    @Environment(\.ccOpenAttachment) private var openAttachment

    private var maxSize: (w: Double, h: Double) {
        #if os(macOS)
            let base = CCAttachRules.bubbleMaxMac
        #else
            let base = wide ? CCAttachRules.bubbleMaxMac : CCAttachRules.bubbleMaxPhone
        #endif
        return (w: min(base.w, Double(maxWidth)), h: base.h)
    }

    var body: some View {
        let store = CCFileStore.shared
        let size = CCAttachRules.bubbleSize(w: meta.w, h: meta.h, maxW: maxSize.w, maxH: maxSize.h)
        let thumb = store.thumbURL(room: slot.name, id: meta.id).flatMap { store.image(at: $0) }
        let thumbStatus = store.status(room: slot.name, id: meta.id, variant: .thumb)
        let fullStatus = store.status(room: slot.name, id: meta.id, variant: .full)
        VStack(alignment: .leading, spacing: 4) {
            Button(action: open) {
                ZStack {
                    if let thumb {
                        Image(ccPlatform: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: size.w, height: size.h)
                            .clipped()
                    } else {
                        Color.gray.opacity(0.15)
                        if thumbStatus == .fetching {
                            ProgressView()
                        } else {
                            Image(systemName: thumbStatus == .expired ? "photo.badge.exclamationmark" : "photo")
                                .font(.system(size: 28))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if fullStatus == .fetching {
                        ProgressView()
                            .padding(10)
                            .background(Circle().fill(.black.opacity(0.4)))
                    }
                }
                .frame(width: size.w, height: size.h)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.gray.opacity(0.2), lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "图片 \(meta.name)"))
            .accessibilityHint(Text(verbatim: "打开大图"))
            // 长按预览单独画一份（12-16 上午列表还是倒置的，系统截图会颠倒；下午列表改正向后留着它，是为了预览尺寸可控）。
            .contextMenu { CCAttachMenu(slot: slot, meta: meta) } preview: {
                CCAttachMenuPreview(meta: meta, thumb: thumb, size: size)
            }
            if let cap = meta.cap {
                Text(verbatim: cap)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: size.w, alignment: .leading)
            }
            if let note = CCAttachRules.fetchLabel(Self.noteStatus(full: fullStatus, thumb: thumbStatus, hasThumb: thumb != nil),
                                                   image: true) {
                Text(verbatim: note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { store.ensureThumb(slot, id: meta.id) }
        #if os(macOS)
        .sheet(item: $viewer) { item in
            CCAttachViewer(item: item)
                .frame(minWidth: 720, idealWidth: 960, minHeight: 540, idealHeight: 720)
        }
        #else
        .fullScreenCover(item: $viewer) { item in
            CCAttachViewer(item: item)
        }
        #endif
    }

    /// 气泡下那行小字：原件取不到 / 过期优先说；缩略图都没有时说缩略图的。转圈时不写字（图上已经在转）。
    private static func noteStatus(full: CCAttachRules.FetchStatus, thumb: CCAttachRules.FetchStatus,
                                   hasThumb: Bool) -> CCAttachRules.FetchStatus {
        if full == .expired || full == .failed { return full }
        if !hasThumb, thumb == .expired || thumb == .failed { return thumb }
        return .idle
    }

    private func open() {
        if let openAttachment, openAttachment(meta) { return }
        let store = CCFileStore.shared
        if let u = slot.attach.localFile(meta.id) ?? store.fullURL(room: slot.name, id: meta.id) {
            store.touch(u)
            viewer = CCAttachViewerItem(url: u, name: meta.name, thumbOnly: false, mime: meta.mime)
            return
        }
        Task {
            if let u = await store.fetch(slot, id: meta.id, variant: .full, sizeHint: meta.size) {
                viewer = CCAttachViewerItem(url: u, name: meta.name, thumbOnly: false, mime: meta.mime)
            } else if store.status(room: slot.name, id: meta.id, variant: .full) == .expired,
                      let t = store.thumbURL(room: slot.name, id: meta.id) {
                // 原件过期：缩略图在本地就照样能看（设计 §4.4「过期」那一行）。
                viewer = CCAttachViewerItem(url: t, name: meta.name, thumbOnly: true, mime: meta.mime)
            }
        }
    }
}

/// 文件卡片：左边按类型选的图标，文件名两行截断，下面一行大小。点开（本地没有先取）：
/// Markdown / JSON / 代码日志纯文本 / HTML / CSV 表格走 App 自己的查看页（`CCFileViewer`，系统 Quick Look 把 md 当纯文本、
/// JSON 不缩进、代码折行，iOS 上也嵌不进 sidebar）；其余（PDF、Office、音视频……）仍走 Quick Look。分法见 `CCFileViewerRules.kind`。
struct CCAttachFileCard: View {
    let slot: CCRoomSlot
    let meta: CCAttachMeta
    #if os(iOS) || os(macOS)
        @State private var preview: CCQuickLookItem?
    #endif
    @State private var viewer: CCFileViewerItem?
    /// 2026-12-14 sidebar 第一期：Mac / iPad 默认在 sidebar 开文件 tab、iPhone 推入单页，**都不再弹 sheet**；
    /// 不归它们管的（iOS 的 Office / 表格）返回 false，照旧模态 Quick Look。环境里没有（visionOS）也走老路。
    @Environment(\.ccOpenAttachment) private var openAttachment

    var body: some View {
        let status = CCFileStore.shared.status(room: slot.name, id: meta.id, variant: .full)
        Button(action: open) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: meta.name)
                        .font(.system(size: 14))
                        .foregroundStyle(CCChatType.inkLight)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if meta.size > 0 {
                            Text(verbatim: CCAttachRules.byteLabel(meta.size))
                        }
                        if let note = CCAttachRules.fetchLabel(status, image: false) {
                            Text(verbatim: note)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(CCChatType.mutedLight)
                    if let cap = meta.cap {
                        Text(verbatim: cap)
                            .font(.system(size: 12))
                            .foregroundStyle(CCChatType.secondaryLight)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack {
                    Image(systemName: CCAttachRules.fileSymbol(name: meta.name, mime: meta.mime))
                        .font(.system(size: 26))
                        .foregroundStyle(Color(red: 0.2, green: 0.44, blue: 0.95))
                    if status == .fetching { ProgressView().controlSize(.small) }
                }
                .frame(width: 40, height: 44)
            }
            .padding(12)
            .frame(width: 240)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.gray.opacity(0.25), lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "文件 \(meta.name)，\(CCAttachRules.byteLabel(meta.size))"))
        .accessibilityHint(Text(verbatim: "预览"))
        .contextMenu { CCAttachMenu(slot: slot, meta: meta) } preview: {
            CCAttachMenuPreview(meta: meta, thumb: nil, size: nil)
        }
        #if os(iOS) || os(macOS)
        .ccQuickLookPreview($preview)
        #endif
        .sheet(item: $viewer) { item in
            #if os(macOS)
                CCFileViewer(item: item)
            #else
                CCFileViewer(item: item).presentationSizing(.page)
            #endif
        }
    }

    private func open() {
        if let openAttachment, openAttachment(meta) { return }
        let store = CCFileStore.shared
        if let u = slot.attach.localFile(meta.id) ?? store.fullURL(room: slot.name, id: meta.id) {
            store.touch(u)
            show(u)
            return
        }
        Task {
            if let u = await store.fetch(slot, id: meta.id, variant: .full, sizeHint: meta.size) { show(u) }
        }
    }

    /// 按类型分流：自己的查看页 / 系统 Quick Look。按卡片上的原文件名判（缓存里的名字可能被 safeFileName 改过）。
    private func show(_ u: URL) {
        let kind = CCFileViewerRules.kind(name: meta.name, mime: meta.mime)
        if kind == .quickLook {
            #if os(iOS) || os(macOS)
                preview = CCQuickLookItem(url: u, name: meta.name, mime: meta.mime)
            #endif
        } else {
            viewer = CCFileViewerItem(url: u, name: meta.name, kind: kind, mime: meta.mime)
        }
    }
}

/// 附件长按菜单上方的预览（iOS；Mac 不显示预览）：图片画缩略图（按气泡同样的尺寸），文件画图标 ＋ 文件名。
/// 单独画一份而不让系统截图：最初是因为聊天列表倒置、系统截图颠倒（引用 12-16 返工）；列表改正向后仍留着，预览尺寸可控。
private struct CCAttachMenuPreview: View {
    let meta: CCAttachMeta
    let thumb: CCPlatformImage?
    let size: (w: Double, h: Double)?

    var body: some View {
        if let thumb, let size {
            Image(ccPlatform: thumb)
                .resizable()
                .scaledToFill()
                .frame(width: size.w, height: size.h)
                .clipped()
        } else {
            HStack(spacing: 10) {
                Image(systemName: CCAttachRules.fileSymbol(name: meta.name, mime: meta.mime))
                    .font(.system(size: 26))
                    .foregroundStyle(Color(red: 0.2, green: 0.44, blue: 0.95))
                Text(verbatim: meta.name)
                    .font(.system(size: 14))
                    .foregroundStyle(CCChatType.inkLight)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .padding(12)
            .frame(width: 240, alignment: .leading)
            .background(Color.white)
        }
    }
}

/// 长按 / 右键菜单：始终提供「分享」（本地未缓存时自动拉取后弹出系统分享面板），
/// 已下载后另提供（Mac）存储为… / 在 Finder 中显示 / 用默认应用打开、（iOS 图片）存到相册 / 拷贝图片。
private struct CCAttachMenu: View {
    let slot: CCRoomSlot
    let meta: CCAttachMeta
    /// 「引用」（App 引用第一期，2026-12-15）：聊天页按这一行的段 id 注入，别处为 nil 不出这一项。
    @Environment(\.ccQuoteAttachment) private var quoteAttachment

    var body: some View {
        if let quoteAttachment {
            Button { quoteAttachment(meta) } label: {
                Label { Text(verbatim: "引用") } icon: { Image(systemName: "quote.opening") }
            }
        }
        if let u = slot.attach.localFile(meta.id) ?? CCFileStore.shared.fullURL(room: slot.name, id: meta.id) {
            CCAttachFileActions(url: u, name: meta.name, image: meta.isImage, mime: meta.mime)
        } else {
            #if os(iOS) || os(macOS)
                Button {
                    CCFileShare.fetchAndPresent(slot: slot, meta: meta)
                } label: {
                    Label { Text(verbatim: "分享") } icon: { Image(systemName: "square.and.arrow.up") }
                }
            #endif
            Button {
                Task { _ = await CCFileStore.shared.fetch(slot, id: meta.id, variant: .full, sizeHint: meta.size) }
            } label: {
                Label { Text(verbatim: "下载原文件") } icon: { Image(systemName: "arrow.down.circle") }
            }
        }
    }
}

/// 一个本地文件能做的事（菜单和大图页共用）。
struct CCAttachFileActions: View {
    let url: URL
    let name: String
    let image: Bool
    var mime: String = ""
    var includeShare: Bool = true

    var body: some View {
        if includeShare {
            #if os(iOS) || os(macOS)
                Button {
                    CCFileShare.present(url: url, name: name, mime: mime)
                } label: {
                    Label { Text(verbatim: "分享") } icon: { Image(systemName: "square.and.arrow.up") }
                }
            #else
                ShareLink(item: url) {
                    Label { Text(verbatim: "分享") } icon: { Image(systemName: "square.and.arrow.up") }
                }
            #endif
        }
        #if os(macOS)
            let namedURL = CCFileShare.prepareURL(sourceURL: url, originalName: name, mime: mime)
            Button { CCAttachMac.saveAs(namedURL, name: name) } label: {
                Label { Text(verbatim: "存储为…") } icon: { Image(systemName: "square.and.arrow.down") }
            }
            if image {
                Button { CCAttachMac.copyImage(url) } label: {
                    Label { Text(verbatim: "拷贝图片") } icon: { Image(systemName: "doc.on.doc") }
                }
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([namedURL]) } label: {
                Label { Text(verbatim: "在 Finder 中显示") } icon: { Image(systemName: "folder") }
            }
            Button { NSWorkspace.shared.open(namedURL) } label: {
                Label { Text(verbatim: "用默认应用打开") } icon: { Image(systemName: "arrow.up.forward.app") }
            }
        #elseif os(iOS)
            if image {
                Button {
                    if let img = UIImage(contentsOfFile: url.path) { UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil) }
                } label: {
                    Label { Text(verbatim: "存到相册") } icon: { Image(systemName: "square.and.arrow.down") }
                }
                Button {
                    UIPasteboard.general.image = UIImage(contentsOfFile: url.path)
                } label: {
                    Label { Text(verbatim: "拷贝图片") } icon: { Image(systemName: "doc.on.doc") }
                }
            }
        #endif
    }
}

#if os(macOS)
    @MainActor
    enum CCAttachMac {
        /// 「存储为…」：系统存储面板选位置，拷一份过去（沙箱要 files.user-selected.read-write）。
        static func saveAs(_ url: URL, name: String) {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            do {
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: url, to: dest)
            } catch {
                print("[CCAttach] 存储失败：\(error.localizedDescription)")
            }
        }

        static func copyImage(_ url: URL) {
            guard let img = NSImage(contentsOf: url) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([img])
        }
    }
#endif

// MARK: - 全屏看图（设计 §4.4）

/// 黑底，双指缩放 / 双击放大，手机上往下拖关闭；右上角分享（含「存储图像」）、存相册 / 存储为…。
struct CCAttachViewer: View {
    let item: CCAttachViewerItem
    @Environment(\.dismiss) private var dismiss
    @State private var image: CCPlatformImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                CCZoomableImage(image: Image(ccPlatform: image)) { dismiss() }
            } else {
                ProgressView().tint(.white)
            }
        }
        .overlay(alignment: .top) {
            HStack(spacing: 18) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(Text(verbatim: "关闭"))
                Text(verbatim: item.thumbOnly ? "原文件已过期，只剩缩略图" : item.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if !item.thumbOnly {
                    #if os(iOS) || os(macOS)
                        Menu {
                            CCAttachFileActions(url: item.url, name: item.name, image: true, mime: item.mime, includeShare: false)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: "更多操作"))

                        CCShareButton(url: item.url, name: item.name, mime: item.mime, foreground: .white)
                    #else
                        Menu {
                            CCAttachFileActions(url: item.url, name: item.name, image: true, mime: item.mime)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: "分享或存储"))
                    #endif
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
        .task {
            #if os(macOS)
                image = NSImage(contentsOf: item.url)
            #else
                image = UIImage(contentsOfFile: item.url.path)
            #endif
        }
    }
}

/// 能缩放的图：双指缩放（1–6 倍）、放大后拖动、双击在 1 倍和 2.5 倍之间切换；1 倍时往下拖超过 120 就关。
private struct CCZoomableImage: View {
    let image: Image
    let onClose: () -> Void
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        image
            .resizable()
            .scaledToFit()
            .scaleEffect(scale)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture()
                    .onChanged { v in scale = min(6, max(1, lastScale * v.magnification)) }
                    .onEnded { _ in
                        lastScale = scale
                        if scale <= 1.01 { reset() }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { v in
                        if scale > 1 {
                            offset = CGSize(width: lastOffset.width + v.translation.width,
                                            height: lastOffset.height + v.translation.height)
                        } else {
                            offset = CGSize(width: 0, height: max(0, v.translation.height))
                        }
                    }
                    .onEnded { v in
                        if scale > 1 {
                            lastOffset = offset
                        } else if v.translation.height > 120 {
                            onClose()
                        } else {
                            withAnimation(.easeOut(duration: 0.2)) { offset = .zero }
                        }
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.25)) {
                    if scale > 1 { reset() } else { scale = 2.5; lastScale = 2.5 }
                }
            }
    }

    private func reset() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }
}

// MARK: - 拍照（只有 iOS）

#if os(iOS)
    /// 系统相机（`UIImagePickerController`，sourceType = .camera）。拍完把照片交出去，自己关掉。
    /// 照片走 `CCAttachImage` 同一条压缩路（转 JPEG、长边 2576、剥元数据）。
    struct CCCameraPicker: UIViewControllerRepresentable {
        let onImage: (UIImage) -> Void
        /// 拍完 / 取消都调（外面把弹出状态复位）。不在协调器里读 `@Environment(\.dismiss)`：
        /// 协调器拿的是 makeCoordinator 那一刻的结构体副本，不在视图树上读环境值不可靠。
        let onDone: () -> Void

        static var available: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

        func makeUIViewController(context: Context) -> UIImagePickerController {
            let p = UIImagePickerController()
            p.sourceType = .camera
            p.delegate = context.coordinator
            return p
        }

        func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
            let parent: CCCameraPicker
            init(_ parent: CCCameraPicker) { self.parent = parent }

            func imagePickerController(_ picker: UIImagePickerController,
                                       didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
                if let img = info[.originalImage] as? UIImage { parent.onImage(img) }
                parent.onDone()
            }

            func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
                parent.onDone()
            }
        }
    }
#endif

// MARK: - 选取的几个入口（相册 / 拍照 / 文件），挂在输入区上

/// 把三种选取挂到一个视图上：`pick` 一变成非 nil 就弹对应的系统界面，选完交给 `sender`。
/// 手机 ＋ 面板、Mac 回形针都用它，选取逻辑只写一份。
struct CCAttachPickers: ViewModifier {
    let sender: CCAttachSender
    @Binding var pick: CCAttachPick?
    var onSendLocation: (String) -> Void
    @State private var photoItems: [PhotosPickerItem] = []

    /// 显式写出来：有 `private` 的存储属性时，自动生成的逐成员构造器只在本文件可见。
    init(sender: CCAttachSender, pick: Binding<CCAttachPick?>, onSendLocation: @escaping (String) -> Void = { _ in }) {
        self.sender = sender
        _pick = pick
        self.onSendLocation = onSendLocation
    }

    private func binding(_ p: CCAttachPick) -> Binding<Bool> {
        Binding(get: { pick == p }, set: { if !$0, pick == p { pick = nil } })
    }

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: binding(.photos), selection: $photoItems,
                          maxSelectionCount: max(1, CCAttachRules.maxPerMessage - sender.tray.count),
                          selectionBehavior: .ordered,
                          matching: .any(of: [.images, .screenshots]),
                          preferredItemEncoding: .compatible)
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                photoItems = []
                Task { @MainActor in
                    var datas: [Data] = []
                    for it in items {
                        if let d = try? await it.loadTransferable(type: Data.self) { datas.append(d) }
                    }
                    if datas.count < items.count {
                        sender.showNotice("有 \(items.count - datas.count) 张图读不出来（iCloud 里的原图可能还没下载）")
                    }
                    sender.addImages(datas, prefix: "IMG")
                }
            }
            .fileImporter(isPresented: binding(.files), allowedContentTypes: [.item],
                          allowsMultipleSelection: true) { result in
                switch result {
                case let .success(urls): sender.addFiles(urls)
                case let .failure(e): sender.showNotice("选文件失败：\(e.localizedDescription)")
                }
            }
        #if os(iOS)
            .fullScreenCover(isPresented: binding(.camera)) {
                CCCameraPicker(onImage: { img in
                    if let d = img.jpegData(compressionQuality: 0.95) { sender.addImages([d], prefix: "Camera") }
                }, onDone: { pick = nil })
                    .ignoresSafeArea()
            }
        #endif
        #if os(iOS) || os(macOS)
            .sheet(isPresented: binding(.location)) {
                CCLocationShareSheet(onSend: onSendLocation)
            }
        #endif
    }
}

// MARK: - 拖进聊天区（设计 §4.1）

/// 整个聊天区是拖放目标：拖进来时盖一层半透明「松开添加，发给 xx」。放下的东西进托盘（不直接发）。
/// 拖到输入框上时是输入框自己接（Mac `CCComposingTextView`、iOS `CCPhoneTextView`，不然文本框会把路径当字插进去），
/// 它们通过 `sender.dropHover` 让这层照样亮。
///
/// 宽屏（Mac / iPad）挂在整个右侧聊天页上（含标题栏，`CCRootView.macChatPage`），
/// 里面那份（`AppView.chatStack`）看环境 `ccAttachDropOuter` 让位，免得两层各亮半块。
struct CCAttachDropTarget: ViewModifier {
    let sender: CCAttachSender
    let botName: String
    var enabled = true
    @State private var targeted = false

    init(sender: CCAttachSender, botName: String, enabled: Bool = true) {
        self.sender = sender
        self.botName = botName
        self.enabled = enabled
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            target(content)
        } else {
            content
        }
    }

    private func target(_ content: Content) -> some View {
        content
            .onDrop(of: [.item], isTargeted: $targeted) { providers in
                let s = sender
                let plans = providers.prefix(CCAttachRules.maxPerMessage + 1).map { ($0, CCAttachDrop.plan($0)) }
                    .filter { $0.1 != .ignore }
                guard !plans.isEmpty else { return false }
                for (p, plan) in plans {
                    CCAttachDrop.load(p, plan: plan,
                                      onFile: { url in Task { @MainActor in s.addFiles([url]) } },
                                      onImage: { data in Task { @MainActor in s.addImages([data], prefix: "Dropped") } })
                }
                return true
            }
            .overlay {
                if targeted || sender.dropHover {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.black.opacity(0.35))
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        VStack(spacing: 8) {
                            Image(systemName: "tray.and.arrow.down.fill")
                                .font(.system(size: 34))
                            Text(verbatim: "松开添加，发给 \(botName)")
                                .font(.system(size: 15, weight: .medium))
                        }
                        .foregroundStyle(.white)
                    }
                    .padding(12)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
    }
}

extension EnvironmentValues {
    /// 外层（宽屏整个聊天页）已经挂了 `CCAttachDropTarget`，里面那份别再挂。
    @Entry var ccAttachDropOuter = false
}

/// 读拖进来的东西。**`nonisolated`**：`NSItemProvider` 的回调在后台线程，回调闭包必须在非隔离的上下文里构造
/// （在 MainActor 方法里写的闭包会被推断成 MainActor 隔离，后台一调就是隔离断言崩溃，见 `CCReplyAudioStore.makeHandler`）。
nonisolated enum CCAttachDrop {
    /// 这一项怎么读（规则 `CCAttachRules.dropPlan`，有测试）。
    static func plan(_ p: NSItemProvider) -> CCAttachRules.DropPlan {
        #if os(macOS)
            let mac = true
        #else
            let mac = false
        #endif
        return CCAttachRules.dropPlan(types: p.registeredTypeIdentifiers, hasName: p.suggestedName != nil, isMac: mac,
                                      isImage: { UTType($0)?.conforms(to: .image) ?? false })
    }

    /// 这批拖放里有没有附件（文件 / 图片）。全是一段字 ⇒ false，交给文本框照常插字。
    static func hasAttachment(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { plan($0) != .ignore }
    }

    static func load(_ p: NSItemProvider, plan: CCAttachRules.DropPlan, onFile: @escaping @Sendable (URL) -> Void,
                     onImage: @escaping @Sendable (Data) -> Void) {
        switch plan {
        case .ignore:
            return
        case .fileURL:
            // Finder 拖来的文件：直接拿文件地址（拖放自带沙箱访问权），不拷临时文件。
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { onFile(url) }
            }
        case let .imageData(type):
            // 只有图片数据（网页 / 相册里拖来的图）
            _ = p.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                if let data { onImage(data) }
            }
        case let .fileCopy(type):
            // 其余（iPad「文件」App 拖来的文件）：系统给的临时副本只在回调里有效，当场拷一份。
            let suggested = p.suggestedName
            _ = p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url else { return }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ccdrop-\(UUID().uuidString)", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                var name = CCAttachRules.safeFileName(suggested ?? url.lastPathComponent)
                if (name as NSString).pathExtension.isEmpty, !url.pathExtension.isEmpty { name += "." + url.pathExtension }
                let dest = dir.appendingPathComponent(name)
                if (try? FileManager.default.copyItem(at: url, to: dest)) != nil { onFile(dest) }
            }
        }
    }
}
