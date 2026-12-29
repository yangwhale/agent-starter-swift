import Foundation
import ImageIO
import SwiftUI

#if os(macOS)
  import AppKit
  public typealias A2UIPlatformImage = NSImage
#else
  import UIKit
  public typealias A2UIPlatformImage = UIImage
#endif

/// Decodes and downsamples raw image bytes off the main thread so large remote photos
/// (e.g. 2400×2400+ JPEGs) never trigger a main-thread decode/scale hitch while scrolling.
private func decodeDownsampledImage(data: Data, maxPixelSize: Int = 1200) -> A2UIPlatformImage? {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
    return A2UIPlatformImage(data: data)
  }
  let options: [CFString: Any] = [
    kCGImageSourceCreateThumbnailFromImageAlways: true,
    kCGImageSourceShouldCacheImmediately: true,
    kCGImageSourceCreateThumbnailWithTransform: true,
    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
  ]
  guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
    return A2UIPlatformImage(data: data)
  }
  #if os(macOS)
    return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
  #else
    return UIImage(cgImage: cgImage)
  #endif
}

/// In-memory remote image cache for ``A2UIImage`` when `a2uiLazyMediaLoading` is enabled,
/// eliminating `AsyncImage` reloads and height jumps when cards recycle inside a `LazyVStack`.
@MainActor
public final class A2UIImageCache {
  public static let shared = A2UIImageCache()

  private let cache: NSCache<NSURL, A2UIPlatformImage> = {
    let c = NSCache<NSURL, A2UIPlatformImage>()
    c.countLimit = 64
    c.totalCostLimit = 64 * 1024 * 1024
    return c
  }()

  private var inFlight: [URL: Task<A2UIPlatformImage?, Never>] = [:]

  public func cachedImage(for url: URL) -> A2UIPlatformImage? {
    cache.object(forKey: url as NSURL)
  }

  public func store(_ image: A2UIPlatformImage, for url: URL) {
    cache.setObject(image, forKey: url as NSURL)
  }

  public func storeDecoded(data: Data, for url: URL) {
    if let img = decodeDownsampledImage(data: data) {
      cache.setObject(img, forKey: url as NSURL)
    }
  }

  public func clear() {
    cache.removeAllObjects()
  }

  public func load(url: URL) async -> A2UIPlatformImage? {
    if let hit = cache.object(forKey: url as NSURL) {
      return hit
    }
    if let existing = inFlight[url] {
      return await existing.value
    }
    let task = Task<A2UIPlatformImage?, Never> {
      do {
        var req = URLRequest(url: url)
        req.cachePolicy = .returnCacheDataElseLoad
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
          return nil
        }
        return decodeDownsampledImage(data: data)
      } catch {
        return nil
      }
    }
    inFlight[url] = task
    let img = await task.value
    inFlight[url] = nil
    if let img {
      cache.setObject(img, forKey: url as NSURL)
    }
    return img
  }
}

struct A2UICachedRemoteImageView<Content: View>: View {
  let url: URL
  let placeholderHeight: CGFloat
  @ViewBuilder let render: (Image) -> Content

  @State private var loadedImage: A2UIPlatformImage?
  @State private var failed = false

  init(
    url: URL,
    placeholderHeight: CGFloat,
    @ViewBuilder render: @escaping (Image) -> Content
  ) {
    self.url = url
    self.placeholderHeight = placeholderHeight
    self.render = render
    let cached = A2UIImageCache.shared.cachedImage(for: url)
    self._loadedImage = State(initialValue: cached)
  }

  var body: some View {
    Group {
      if let img = loadedImage ?? A2UIImageCache.shared.cachedImage(for: url) {
        render(swiftUIImage(img))
      } else if failed {
        Image(systemName: "photo")
          .font(.largeTitle)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, minHeight: placeholderHeight, maxHeight: placeholderHeight)
          .background(Color.gray.opacity(0.12))
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      } else {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(Color.primary.opacity(0.05))
          .frame(maxWidth: .infinity, minHeight: placeholderHeight, maxHeight: placeholderHeight)
          .overlay { ProgressView().controlSize(.small) }
      }
    }
    .task(id: url) {
      if let hit = A2UIImageCache.shared.cachedImage(for: url) {
        if loadedImage !== hit { loadedImage = hit }
        failed = false
        return
      }
      if let fetched = await A2UIImageCache.shared.load(url: url) {
        loadedImage = fetched
        failed = false
      } else {
        failed = true
      }
    }
  }

  private func swiftUIImage(_ img: A2UIPlatformImage) -> Image {
    #if os(macOS)
      Image(nsImage: img)
    #else
      Image(uiImage: img)
    #endif
  }
}
