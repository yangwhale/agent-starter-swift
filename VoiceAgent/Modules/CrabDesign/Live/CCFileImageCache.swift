import Foundation
import ImageIO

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
