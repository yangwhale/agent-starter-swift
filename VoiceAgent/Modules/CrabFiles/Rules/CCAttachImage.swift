import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 把选来的图 / 文件变成「可以发」的文件：图片转 JPEG、长边压到 2576、质量 0.85、只留白名单元数据；
/// 文件原样拷进发件箱。还管托盘 / 气泡用的 512px 缩略图。拍板第 3 条，规则（尺寸、白名单）在 `CCAttachRules`。
///
/// 全部 `nonisolated`、同步：调用方放后台线程（`Task.detached`）跑，压一张 12 MP 照片要几百毫秒，不能卡主线程。
///
/// ## 为什么自己转 JPEG，不靠 `PhotosPicker` 的 `.compatible`
///
/// Apple 文档只说 `.compatible`「选最兼容的编码，必要时转码」，**没逐字写保证是 JPEG**（设计 §4.3）。
/// 所以不管来的是 HEIC、PNG 还是 JPEG，一律用 ImageIO 解码再编码一遍 —— 顺带完成缩放、转正、剥元数据。
///
/// ## 元数据为什么一定剥得干净
///
/// 用的是 `CGImageDestinationAddImage(dest, 像素, 属性)`：写出去的元数据**只有我们传的那份属性字典**
/// （`CCAttachRules.sanitizedImageProperties` 的白名单），原图的 GPS / IPTC / XMP 根本不经过这条路。
/// 不用 `AddImageFromSource` / `CopyImageSource` —— 那两条会把原图元数据整块带过去。
nonisolated enum CCAttachImage {
    struct Prepared: Sendable {
        let url: URL
        let name: String
        let mime: String
        let size: Int
        let image: Bool
        var w: Int?
        var h: Int?
    }

    enum Failure: LocalizedError {
        case unreadable
        case encodeFailed
        case tooLarge(CCAttachRules.Rejection)

        var errorDescription: String? {
            switch self {
            case .unreadable: "读不出这张图"
            case .encodeFailed: "转 JPEG 失败"
            case let .tooLarge(r): CCAttachRules.message(r)
            }
        }
    }

    // MARK: - 图片

    /// 图片字节（相册 / 拍照 / 粘贴 / 拖进来的图）→ 发件箱里的 JPEG（GIF 原样）。
    /// - Parameters:
    ///   - name: 原始文件名（决定扩展名 / 最终名字）。
    ///   - dir: 写到哪个目录（`CCAttachSender` 给每个 att id 一个目录）。
    static func prepareImage(data: Data, name: String, into dir: URL) throws -> Prepared {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else {
            throw Failure.unreadable
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] ?? [:]
        let pw = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
        let ph = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
        let orientation = (props[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        let oriented = CCAttachRules.orientedSize(width: pw, height: ph, orientation: orientation)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // GIF 原样发（Claude 只取第一帧，官方写了）：不转码，元数据也就没有重写的机会 ——
        // GIF 格式本身不带 EXIF / GPS，这里不需要剥。
        if let type = CGImageSourceGetType(src) as String?, type == UTType.gif.identifier {
            let safe = CCAttachRules.safeFileName(name)
            let out = dir.appendingPathComponent(safe.lowercased().hasSuffix(".gif") ? safe : safe + ".gif")
            if let r = CCAttachRules.sizeCheck(name: safe, bytes: data.count, image: true) { throw Failure.tooLarge(r) }
            try data.write(to: out, options: .atomic)
            return Prepared(url: out, name: out.lastPathComponent, mime: "image/gif", size: data.count, image: true,
                            w: oriented.w > 0 ? oriented.w : nil, h: oriented.h > 0 ? oriented.h : nil)
        }

        guard let target = CCAttachRules.targetSize(width: oriented.w, height: oriented.h) else { throw Failure.unreadable }
        guard let cg = downsample(src, maxPixel: max(target.w, target.h)) else { throw Failure.unreadable }
        var p = CCAttachRules.sanitizedImageProperties(props)
        p[kCGImageDestinationLossyCompressionQuality as String] = CCAttachRules.jpegQuality
        guard let jpeg = encodeJPEG(flattened(cg), properties: p) else { throw Failure.encodeFailed }
        let outName = CCAttachRules.jpegName(name)
        if let r = CCAttachRules.sizeCheck(name: outName, bytes: jpeg.count, image: true) { throw Failure.tooLarge(r) }
        let out = dir.appendingPathComponent(outName)
        try jpeg.write(to: out, options: .atomic)
        return Prepared(url: out, name: outName, mime: "image/jpeg", size: jpeg.count, image: true,
                        w: cg.width, h: cg.height)
    }

    /// 一个本地文件（选文件 / 拖进来 / Finder 里拷的）：按扩展名走图片那条或原样拷。
    /// `url` 必须在调用前已经能读（安全作用域由调用方开）。
    static func prepareFile(at url: URL, into dir: URL) throws -> Prepared {
        let name = url.lastPathComponent
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        switch CCAttachRules.route(fileName: name) {
        case .reencode, .rawImage:
            // 原图本身大到离谱（> 200 MB）就别往内存里读了，当文件判大小。
            if bytes <= 200_000_000, let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               let p = try? prepareImage(data: data, name: name, into: dir) {
                return p
            }
            fallthrough             // 解不出来（扩展名骗人 / 坏图）：当普通文件发，让 bot 自己看
        case .file:
            let safe = CCAttachRules.safeFileName(name)
            if let r = CCAttachRules.sizeCheck(name: safe, bytes: bytes, image: false) { throw Failure.tooLarge(r) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let out = dir.appendingPathComponent(safe)
            try? FileManager.default.removeItem(at: out)
            try FileManager.default.copyItem(at: url, to: out)
            let size = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? bytes
            return Prepared(url: out, name: safe, mime: mime(forName: safe), size: size, image: false)
        }
    }

    static func mime(forName name: String) -> String {
        let ext = (name as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    // MARK: - 缩略图

    /// 512px 长边的 JPEG 缩略图（托盘、气泡用）。读不出来 nil。
    static func thumbnail(of url: URL, maxPixel: Int = CCAttachRules.thumbEdge) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0,
              let cg = downsample(src, maxPixel: maxPixel)
        else { return nil }
        return encodeJPEG(flattened(cg), properties: [kCGImageDestinationLossyCompressionQuality as String: CCAttachRules.thumbQuality])
    }

    /// 文件的像素宽高（已按方向转正）。不是图 nil。
    static func pixelSize(of url: URL) -> (w: Int, h: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
              let w = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue
        else { return nil }
        let o = (props[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        let s = CCAttachRules.orientedSize(width: w, height: h, orientation: o)
        return (s.w, s.h)
    }

    // MARK: - 内部

    /// 解码 ＋ 缩到长边 `maxPixel` ＋ 按 EXIF 方向转正，一步完成（不先解出全尺寸位图，省内存）。
    private static func downsample(_ src: CGImageSource, maxPixel: Int) -> CGImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// 带透明的图（PNG 截图、Mac 窗口截图那圈阴影）铺白底再出 JPEG —— JPEG 没有透明，
    /// 不铺的话透明处会变黑。不透明的原样返回（保留原色彩空间，P3 照片不变色）。
    private static func flattened(_ cg: CGImage) -> CGImage {
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return cg
        default: break
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return cg }
        let rect = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(cg, in: rect)
        return ctx.makeImage() ?? cg
    }

    private static func encodeJPEG(_ cg: CGImage, properties: [String: Any]) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, cg, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
