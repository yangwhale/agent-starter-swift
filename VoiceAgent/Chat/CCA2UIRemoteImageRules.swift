import Foundation

/// A2UI 卡片外链图片（http/https）点击放大与磁盘缓存文件名的纯逻辑规则。
/// 只依赖 Foundation，Linux / Mac 均可离线测试（`Tests/CCA2UIRemoteImageRulesTests.swift`）。
nonisolated enum CCA2UIRemoteImageRules {
    /// 小图标与已在弹窗内展示的图不绑点击放大。
    static let nonZoomableVariants: Set<String> = ["icon", "avatar", "largeFeature"]

    /// 允许直接作为本地缓存扩展名的图片后缀（小写）。
    static let allowedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "bmp", "tiff", "tif", "svg",
    ]

    private static let mimeToExtension: [String: String] = [
        "image/png": "png",
        "image/jpeg": "jpg",
        "image/jpg": "jpg",
        "image/gif": "gif",
        "image/webp": "webp",
        "image/heic": "heic",
        "image/heif": "heif",
        "image/avif": "avif",
        "image/bmp": "bmp",
        "image/x-ms-bmp": "bmp",
        "image/tiff": "tiff",
        "image/svg+xml": "svg",
    ]

    /// `variant` 是否允许点击全屏放大；缺省或空串按 A2UI 默认 `mediumFeature` 处理（允许）。
    static func isZoomableVariant(_ variant: String?) -> Bool {
        guard let raw = variant?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return true
        }
        return !nonZoomableVariants.contains(raw)
    }

    /// 校验是否为可点击放大的外链 http/https URL，并与 `variant` 判定合并。
    /// 与 `BasicCatalog.sanitizeMediaURL` 保持一致：要求字面 `http://` 或 `https://` 前缀且带非空 host。
    static func zoomableRemoteURL(_ raw: String?, variant: String?) -> URL? {
        guard isZoomableVariant(variant),
              let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        let lowerPrefix = trimmed.prefix(8).lowercased()
        guard lowerPrefix.hasPrefix("http://") || lowerPrefix.hasPrefix("https://") else { return nil }
        if trimmed.unicodeScalars.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" || $0.value < 0x20 }) {
            return nil
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    /// 推导本地缓存扩展名：优先取 URL 路径里已识别的图片后缀（保证下载前后命中同一路径），
    /// 否则回退到响应头的 `Content-Type`，再否则为 `"img"`。
    static func fileExtension(url: URL, contentType: String? = nil) -> String {
        let pathExt = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if allowedExtensions.contains(pathExt) {
            return pathExt
        }
        if let contentType {
            let mime = contentType.split(separator: ";", maxSplits: 1).first
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
            if let mapped = mimeToExtension[mime] {
                return mapped
            }
        }
        return "img"
    }

    /// 生成 `<hex>.<ext>` 缓存文件名，仅保留十六进制字符以防路径穿越。
    static func cacheFileName(digestHex: String, url: URL, contentType: String? = nil) -> String {
        let safeHex = String(digestHex.lowercased().filter { ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        let stem = safeHex.isEmpty ? "unknown" : safeHex
        return "\(stem).\(fileExtension(url: url, contentType: contentType))"
    }

    /// 给看图器 / 分享面板用的友好文件名（含后缀）。
    static func displayName(url: URL, fallbackExtension ext: String) -> String {
        let cleanExt = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let suffix = cleanExt.isEmpty ? "img" : cleanExt
        let last = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if last.isEmpty || last == "/" || last == "." || last == ".." {
            return "image.\(suffix)"
        }
        let existingExt = (last as NSString).pathExtension.lowercased()
        if allowedExtensions.contains(existingExt) {
            return last
        }
        return "\(last).\(suffix)"
    }
}
