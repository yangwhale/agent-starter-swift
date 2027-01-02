import A2UICore
import A2UISwiftUI
import AVFoundation
import BasicCatalog
import BasicCatalogSwiftUI
import CryptoKit
import ImageIO
import SwiftUI

/// Basic 清单，把 `Image` / `Video` / `AudioPlayer` 三个组件的画法换成「先认 `cc-file://<附件 id>`」的版本
/// （服务端 `docs/a2ui-app-handoff.md` §13）。组件名、属性、schema 都是官方的；别的地址原样交给官方组件。
/// `Modal` 还是官方的，只是投屏卡「放大看」的内容 Mac 在独立窗口里打开（`CCProjector`），手机全屏打开（`CCPhoneProjector`）。
enum CCA2UICatalogs {
    static let all: [Catalog<ComponentImplementation>] = BasicCatalogImplementation.allCatalogs.map { base in
        var c = base
        if let image = base.components["Image"] {
            c.components["Image"] = ComponentImplementation(api: image) { CCA2UIImage(node: $0) }
        }
        if let video = base.components["Video"] {
            c.components["Video"] = ComponentImplementation(api: video) { CCA2UIVideo(node: $0) }
        }
        if let audio = base.components["AudioPlayer"] {
            c.components["AudioPlayer"] = ComponentImplementation(api: audio) { CCA2UIStageSafeAudio(node: $0) }
        }
        #if os(macOS) || os(iOS)
        if let modal = base.components["Modal"] {
            c.components["Modal"] = ComponentImplementation(api: modal) { CCA2UIModal(node: $0) }
        }
        #endif
        return c
    }

    static let fileScheme = "cc-file://"

    static func fileID(_ url: String?) -> String? {
        guard let url, url.hasPrefix(fileScheme) else { return nil }
        let id = String(url.dropFirst(fileScheme.count))
        return CCAttachMeta.validID(id) ? id : nil
    }
}

extension EnvironmentValues {
    /// 这张卡属于哪个房间：`cc-file://` 取文件要用。
    @Entry var ccA2UISlot: CCRoomSlot?
    /// 当前 A2UI Surface ID：投屏卡「放大看」/ 点图打开动态画板定位用。
    @Entry var ccA2UISurfaceID: String?
    /// 动态画板内禁止渲染 A2UI `AudioPlayer`（单音频通道约束，避免与 TTS 双重出声）。
    @Entry var ccA2UIHideAudio: Bool = false
}

private struct CCA2UIStageSafeAudio: View {
    let node: Node
    @Environment(\.ccA2UIHideAudio) private var hideAudio

    var body: some View {
        if !hideAudio {
            CCA2UIAudio(node: node)
        }
    }
}

#if os(macOS) || os(iOS)
private struct CCA2UIModal: View {
    let node: Node
    @Environment(\.self) private var environment

    var body: some View {
        A2UIModal(node: node)
            .environment(\.a2uiModalPresenter) { content in
                #if os(macOS)
                guard CCProjector.handles(content) else { return false }
                CCProjector.shared.open(content, environment: environment)
                return true
                #else
                return CCPhoneProjector.open(content, environment: environment)
                #endif
            }
    }
}
#endif

private struct CCA2UIImage: View {
    let node: Node

    var body: some View {
        let rawURL = node.string(for: "url")
        let variant = node.string(for: "variant")
        let description = node.string(for: "description") ?? ""
        if let id = CCA2UICatalogs.fileID(rawURL) {
            let large = variant == "largeFeature"
            CCFileMediaView(id: id, large: large) { url in
                CCFileImage(url: url, fileID: id, isShowPrimary: !large && node.id == "v_img",
                            zoomable: CCA2UIRemoteImageRules.isZoomableVariant(variant),
                            label: description, large: large)
            }
        } else if let remoteURL = CCA2UIRemoteImageRules.zoomableRemoteURL(rawURL, variant: variant),
                  BasicCatalog.sanitizeMediaURL(rawURL) != nil {
            CCA2UIRemoteImage(node: node, url: remoteURL, description: description)
        } else {
            A2UIImage(node: node)
        }
    }
}

/// 外链图片点击放大：保持官方 `A2UIImage` 原渲染不变，点击时先查轻量磁盘缓存，未命中再下载落盘并复用现有全屏看图器。
private struct CCA2UIRemoteImage: View {
    let node: Node
    let url: URL
    let description: String

    @State private var loading = false
    @State private var loadTask: Task<Void, Never>?
    #if os(iOS)
    @State private var viewer: CCAttachViewerItem?
    #elseif os(macOS)
    @Environment(\.self) private var environment
    #endif

    private var trimmedDescription: String {
        description.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        #if os(iOS)
        content
            .fullScreenCover(item: $viewer) { item in
                CCAttachViewer(item: item, title: trimmedDescription.isEmpty ? nil : trimmedDescription)
            }
        #elseif os(macOS)
        content
            .help(Text(verbatim: "放大看"))
        #else
        A2UIImage(node: node)
        #endif
    }

    private var content: some View {
        A2UIImage(node: node)
            .overlay {
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                        .background(.ultraThinMaterial, in: Circle())
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { handleTap() }
            .accessibilityAddTraits(.isButton)
            .onDisappear {
                loadTask?.cancel()
                loadTask = nil
                loading = false
            }
    }

    private func handleTap() {
        guard !loading else { return }
        if let hit = CCA2UIRemoteImageCache.cachedFile(for: url) {
            present(hit)
            return
        }
        loading = true
        let targetURL = url
        loadTask = Task { @MainActor in
            defer {
                loading = false
                loadTask = nil
            }
            guard let local = await CCA2UIRemoteImageCache.fetch(targetURL), !Task.isCancelled else { return }
            present(local)
        }
    }

    private func present(_ localURL: URL) {
        let name = CCA2UIRemoteImageRules.displayName(url: url, fallbackExtension: localURL.pathExtension)
        #if os(iOS)
        viewer = CCAttachViewerItem(url: localURL, name: name, thumbOnly: false)
        #elseif os(macOS)
        let title = trimmedDescription.isEmpty ? name : trimmedDescription
        CCProjector.shared.openImage(url: localURL, title: title, caption: trimmedDescription, environment: environment)
        #endif
    }
}

/// A2UI 外链原图的轻量磁盘缓存（`Caches/a2ui-remote-images/<sha256>.<ext>`），按 URL 合并并发下载。
@MainActor
private enum CCA2UIRemoteImageCache {
    private static var inFlight: [URL: Task<URL?, Never>] = [:]

    private static var directory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("a2ui-remote-images", isDirectory: true)
    }

    private static func digestHex(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func cachedFile(for url: URL) -> URL? {
        let hex = digestHex(for: url)
        let dir = directory
        let primary = dir.appendingPathComponent(CCA2UIRemoteImageRules.cacheFileName(digestHex: hex, url: url))
        if FileManager.default.fileExists(atPath: primary.path) {
            return primary
        }
        let pathExt = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !CCA2UIRemoteImageRules.allowedExtensions.contains(pathExt),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        else { return nil }
        let prefix = "\(hex)."
        if let match = entries.first(where: { $0.hasPrefix(prefix) && !$0.hasSuffix(".tmp") }) {
            return dir.appendingPathComponent(match)
        }
        return nil
    }

    static func fetch(_ url: URL) async -> URL? {
        if let hit = cachedFile(for: url) { return hit }
        if let existing = inFlight[url] { return await existing.value }
        let hex = digestHex(for: url)
        let dir = directory
        let task = Task<URL?, Never> {
            do {
                var req = URLRequest(url: url)
                req.cachePolicy = .returnCacheDataElseLoad
                req.timeoutInterval = 30
                let (data, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    CCDiagLog.log("CCA2UIImage", "外链图下载 HTTP \(http.statusCode): \(url.host ?? "?")")
                    return nil
                }
                guard !data.isEmpty else { return nil }
                let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")
                let ext = CCA2UIRemoteImageRules.fileExtension(url: url, contentType: contentType)
                if ext != "svg" {
                    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                          CGImageSourceGetCount(src) > 0
                    else {
                        CCDiagLog.log("CCA2UIImage", "外链图内容无法解码: \(url.host ?? "?")")
                        return nil
                    }
                }
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let fileName = CCA2UIRemoteImageRules.cacheFileName(digestHex: hex, url: url, contentType: contentType)
                let dest = dir.appendingPathComponent(fileName)
                try data.write(to: dest, options: .atomic)
                return dest
            } catch {
                CCDiagLog.log("CCA2UIImage", "外链图下载失败（\(url.host ?? "?")）：\(error.localizedDescription)")
                return nil
            }
        }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        return result
    }
}

private struct CCA2UIVideo: View {
    let node: Node
    #if os(iOS) || os(macOS)
    @Environment(\.ccA2UISlot) private var slot
    @Environment(\.ccA2UISurfaceID) private var surfaceID
    @Environment(\.self) private var environment
    #endif

    var body: some View {
        if let id = CCA2UICatalogs.fileID(node.string(for: "url")) {
            // `Video` 没有 variant，弹窗里那份靠服务端给的 id（`z_vid`，§13.1）认
            let large = node.id.hasPrefix("z_")
            CCFileMediaView(id: id, large: large) { url in
                #if os(iOS)
                let tapAction: (() -> Void)? = (!large && ccIsShowCard(slot: slot, surfaceID: surfaceID))
                    ? {
                        if let slot, let surfaceID {
                            CCPhoneProjector.openStage(slot: slot, surfaceID: surfaceID, fallbackFileID: id, environment: environment)
                        }
                    }
                    : nil
                CCLoopingVideo(url: url, large: large, onTap: tapAction)
                #elseif os(macOS)
                let tapAction: (() -> Void)? = (!large && node.id == "v_vid" && ccIsShowCard(slot: slot, surfaceID: surfaceID))
                    ? {
                        if let slot, let surfaceID {
                            CCProjector.shared.openStage(slot: slot, surfaceID: surfaceID, fallbackFileID: id, fallbackKind: "video", environment: environment)
                        }
                    }
                    : nil
                CCLoopingVideo(url: url, large: large, onTap: tapAction)
                    .help(Text(verbatim: tapAction != nil ? "放大看" : ""))
                #else
                CCLoopingVideo(url: url, large: large)
                #endif
            }
        } else {
            A2UIVideo(node: node)
        }
    }
}

private func ccIsShowCard(slot: CCRoomSlot?, surfaceID: String?) -> Bool {
    guard let slot, let surfaceID else { return false }
    if slot.uiStore.template(for: surfaceID) == "show" { return true }
    let lineID = slot.uiStore.lineID(for: surfaceID) ?? "\(CCUISurfaceStore.linePrefix)\(surfaceID)"
    return slot.feed.store.item(lineID)?.uiTemplate == "show"
}

private extension View {
    func ccMediaFrame(aspect: CGFloat, large: Bool) -> some View {
        CCMediaLayout(aspect: aspect, maxHeight: large ? nil : 420) { self }
    }
}

/// 按宽高比摆一张图 / 一段视频，水平居中。卡片里：高度跟着卡宽算、最高 420，不留空白。
/// 「放大看」里（`maxHeight` 为空）：给多大占多大（Mac 是能拖大小的窗口），没给高度就按宽度算（手机弹窗里能滚）。
private struct CCMediaLayout: Layout {
    let aspect: CGFloat
    let maxHeight: CGFloat?

    private func fit(_ p: ProposedViewSize) -> (box: CGSize, media: CGSize) {
        let w = p.width.flatMap { $0.isFinite ? $0 : nil } ?? 480
        var h = w / aspect
        if let maxHeight {
            h = min(h, maxHeight)
            return (CGSize(width: w, height: h), CGSize(width: h * aspect, height: h))
        }
        guard let ph = p.height, ph.isFinite else { return (CGSize(width: w, height: h), CGSize(width: w, height: h)) }
        h = min(h, ph)
        return (CGSize(width: w, height: ph), CGSize(width: h * aspect, height: h))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize { fit(proposal).box }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let m = fit(ProposedViewSize(bounds.size)).media
        for v in subviews {
            v.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(m))
        }
    }
}

/// 把附件 id 变成本地文件：本地有就画，没有就取。附件可能比卡片晚到，所以取不到先当「加载中」继续等，
/// 等了一轮还没有才说没取到（点一下再试）；服务端说过期了就直说。
struct CCFileMediaView<Content: View>: View {
    let id: String
    let large: Bool
    @ViewBuilder let content: (URL) -> Content

    @Environment(\.ccA2UISlot) private var slot
    @State private var gaveUp = false
    @State private var round = 0

    var body: some View {
        if let slot, let url = CCFileStore.shared.fullURL(room: slot.name, id: id) {
            content(url)
        } else {
            placeholder
                .task(id: "\(id)#\(round)") { await load() }
        }
    }

    private var expired: Bool {
        slot.map { CCFileStore.shared.status(room: $0.name, id: id, variant: .full) == .expired } ?? false
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(0.05))
            .ccMediaFrame(aspect: 16.0 / 9, large: large)
            .overlay {
                if expired {
                    Text(verbatim: "原文件已过期")
                } else if gaveUp {
                    Button {
                        gaveUp = false
                        round += 1
                    } label: { Text(verbatim: "没取到，点一下再试") }
                        .buttonStyle(.plain)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
    }

    private func load() async {
        guard let slot else { gaveUp = true; return }
        // 落盘后 `CCFileStore.revision` 会变，body 自己换成内容；这里只管把它要过来
        if await CCFileFetch.wait(slot, id: id) == .gaveUp { gaveUp = true }
    }
}

/// 把附件要到本地。附件可能比卡片晚到，取不到先接着等，前后约一分钟。
enum CCFileFetch {
    enum Outcome { case ready, expired, gaveUp, cancelled }

    static func wait(_ slot: CCRoomSlot, id: String) async -> Outcome {
        for wait in [0.5, 1, 1, 2, 2, 3, 3, 5, 5, 5, 8, 8, 8, 8] {
            if await CCFileStore.shared.fetch(slot, id: id, variant: .full) != nil { return .ready }
            if CCFileStore.shared.status(room: slot.name, id: id, variant: .full) == .expired { return .expired }
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return .cancelled }
        }
        return .gaveUp
    }
}

/// 本地图片：后台线程解码并按需缩小（讲义图是 2× 大图，在主线程解会卡滚动），解好的留在内存里。
private struct CCFileImage: View {
    let url: URL
    var fileID: String? = nil
    var isShowPrimary: Bool = false
    var zoomable: Bool = true
    let label: String
    let large: Bool

    @State private var image: CGImage?
    #if os(iOS) || os(macOS)
    @Environment(\.ccA2UISlot) private var slot
    @Environment(\.ccA2UISurfaceID) private var surfaceID
    @Environment(\.self) private var environment
    #endif
    #if os(iOS)
    @State private var viewer: CCAttachViewerItem?
    #endif

    private var maxPixels: Int { large ? 3200 : 1600 }
    private var shown: CGImage? { image ?? CCFileImageCache.get(url, maxPixels) }

    private var imageBody: some View {
        Group {
            if let img = shown {
                Image(decorative: img, scale: 2).resizable()
            } else {
                // 宽高先从图片头读出来占好位置，图出来时这一行不跳高
                Color.primary.opacity(0.05)
            }
        }
        .ccMediaFrame(aspect: CCFileImageCache.aspect(url), large: large)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(.isImage)
    }

    var body: some View {
        Group {
            #if os(iOS)
            // 手机上卡片和弹窗差不多宽，图里的小字要能双指放大：投屏 show 卡直接进动态画板，其余走全屏看图。
            imageBody
                .contentShape(Rectangle())
                .onTapGesture {
                    if let slot, let surfaceID, ccIsShowCard(slot: slot, surfaceID: surfaceID),
                       CCPhoneProjector.openStage(slot: slot, surfaceID: surfaceID, fallbackFileID: fileID, fallbackTitle: label, environment: environment) {
                        return
                    }
                    viewer = CCAttachViewerItem(url: url, name: url.lastPathComponent, thumbOnly: false)
                }
                .fullScreenCover(item: $viewer) { CCAttachViewer(item: $0) }
            #elseif os(macOS)
            if isShowPrimary, let slot, let surfaceID, ccIsShowCard(slot: slot, surfaceID: surfaceID) {
                imageBody
                    .contentShape(Rectangle())
                    .onTapGesture {
                        CCProjector.shared.openStage(slot: slot, surfaceID: surfaceID, fallbackFileID: fileID, fallbackTitle: label, environment: environment)
                    }
                    .help(Text(verbatim: "放大看"))
                    .accessibilityAddTraits(.isButton)
            } else if zoomable {
                imageBody
                    .contentShape(Rectangle())
                    .onTapGesture {
                        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                        CCProjector.shared.openImage(
                            url: url,
                            title: trimmed.isEmpty ? url.lastPathComponent : trimmed,
                            caption: trimmed,
                            environment: environment
                        )
                    }
                    .help(Text(verbatim: "放大看"))
                    .accessibilityAddTraits(.isButton)
            } else {
                imageBody
            }
            #else
            imageBody
            #endif
        }
        .task(id: url) {
            guard shown == nil else { return }
            image = await CCFileImageCache.decode(url, maxPixels)
        }
    }
}

enum CCFileImageCache {
    private final class Box { let image: CGImage; init(_ i: CGImage) { image = i } }
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.totalCostLimit = 160 * 1024 * 1024
        return c
    }()
    private static var aspects: [URL: CGFloat] = [:]

    private static func key(_ url: URL, _ px: Int) -> NSString { "\(px)|\(url.path)" as NSString }

    static func get(_ url: URL, _ px: Int) -> CGImage? { cache.object(forKey: key(url, px))?.image }

    static func aspect(_ url: URL) -> CGFloat {
        if let a = aspects[url] { return a }
        let p = pixelSize(url)
        let a = p.width > 1 ? p.width / p.height : 16.0 / 9
        aspects[url] = a
        return a
    }

    /// 图片头里的像素尺寸，照片按拍摄方向摆正。读不出来给 1×1。
    static func pixelSize(_ url: URL) -> CGSize {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? CGFloat, let h = p[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0
        else { return CGSize(width: 1, height: 1) }
        let turned = (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func decode(_ url: URL, _ px: Int) async -> CGImage? {
        if let c = get(url, px) { return c }
        let img = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(s, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: px,
            ] as CFDictionary)
        }.value
        if let img { cache.setObject(Box(img), forKey: key(url, px), cost: img.bytesPerRow * img.height) }
        return img
    }
}

/// 讲课动画：无声循环，点一下暂停 / 继续。只用 `AVPlayerLayer`，不用 `VideoPlayer` ——
/// 后者放在会滚动的列表里会让窗口反复重排（见 `Vendor/A2UI/VENDORED.md`）。
struct CCLoopingVideo: View {
    let url: URL
    let large: Bool
    /// 外部控制是否播放（动态画板里仅当前页播放，相邻页暂停并复位第 0 帧以省电）。
    var isPlaying: Bool = true
    /// 提供时单击交由外部处理（如画板切换 HUD 显隐），不拦截为本地暂停。
    var onTap: (() -> Void)? = nil

    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var aspect: CGFloat = 16.0 / 9
    @State private var paused = false

    var body: some View {
        ZStack {
            Color.black
            if let player { A2UIPlayerLayerView(player: player) }
            if paused && onTap == nil {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .ccMediaFrame(aspect: aspect, large: large)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            if let onTap {
                onTap()
                return
            }
            paused.toggle()
            if paused { player?.pause() } else { player?.play() }
        }
        .accessibilityLabel(Text(verbatim: paused ? "播放动画" : "暂停动画"))
        .accessibilityAddTraits(.isButton)
        .onChange(of: isPlaying) { _, active in
            guard let player else { return }
            if active {
                if !paused { player.play() }
            } else {
                player.pause()
                player.seek(to: .zero)
            }
        }
        .task(id: url) {
            let asset = AVURLAsset(url: url)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (size, t) = try? await track.load(.naturalSize, .preferredTransform) {
                let r = CGRect(origin: .zero, size: size).applying(t)
                if r.width != 0, r.height != 0 { aspect = abs(r.width / r.height) }
            }
            guard !Task.isCancelled else { return }
            let q = AVQueuePlayer()
            q.isMuted = true
            q.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: q, templateItem: AVPlayerItem(asset: asset))
            player = q
            if isPlaying && !paused { q.play() }
        }
        .onDisappear {
            player?.pause()
            looper?.disableLooping()
            looper = nil
            player = nil
        }
    }
}
