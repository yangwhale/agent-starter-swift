import SwiftUI

// 看图组件，全 App 一个：聊天附件的全屏看图（`CCAttachViewer`）、Mac 投屏「放大看」窗口（`CCProjector`）都用它。
//
// 缩放、拖动、惯性、回弹全交给系统滚动视图（iPhone / iPad `UIScrollView`，Mac `NSScrollView`）。原来是 SwiftUI 的
// `MagnifyGesture` ＋ `DragGesture` 自己拼：手指每动一下都要在主线程重算一遍视图，缩放固定绕图片中心、不跟着两指中点，
// 拖动没有惯性，图片还是在主线程上现解码 —— Chris 12-29 18:48「放大再左右拖明显卡」。
// 图片在后台线程解码好再显示；手机上放大到屏幕像素不够用时，再换一张更清晰的。

struct CCZoomImage {
    let url: URL
    /// 外面的「放大 / 缩小 / 适合窗口」按钮（只有 Mac 用）。
    var zoom: CCImageZoom?
    /// 没放大时往下拖关掉（只有手机用）。
    var onClose: (() -> Void)?
    /// 单击（排除了双击）回调：动态讲课画板用来切换 HUD 显隐。
    var onSingleTap: (() -> Void)?
    /// 缩放态变化（`zoomScale > 1.01`）：用于放大时禁用外层水平翻页（只有手机用）。
    var onZoomStateChange: ((Bool) -> Void)?
}

/// 真正的倍数在滚动视图上，这里只传命令、回显百分比。
@Observable
final class CCImageZoom {
    var percent = 100
    #if os(macOS)
        @ObservationIgnored weak var view: CCZoomScrollView?

        func step(_ factor: CGFloat) { view?.zoom(to: (view?.magnification ?? 1) * factor) }
        func fit() { view?.fit() }
        func actual() { view?.zoom(to: 1) }
    #endif
}

private let ccMaxDecode = 8192

#if os(macOS)
    import AppKit

    extension CCZoomImage: NSViewRepresentable {
        func makeNSView(context _: Context) -> CCZoomScrollView {
            let v = CCZoomScrollView(url: url)
            v.onZoom = { [weak zoom] m in
                let p = Int((m * 100).rounded())
                // 可能在布局过程中回来，错开一拍再改状态
                DispatchQueue.main.async { if let zoom, zoom.percent != p { zoom.percent = p } }
            }
            zoom?.view = v
            v.onSingleTap = onSingleTap
            return v
        }

        func updateNSView(_ v: CCZoomScrollView, context _: Context) {
            v.onSingleTap = onSingleTap
        }
    }

    /// 没手动缩放过就一直适合窗口；双击在「适合窗口 / 原图大小」之间切；按住拖动平移。
    final class CCZoomScrollView: NSScrollView {
        var onZoom: ((CGFloat) -> Void)?
        var onSingleTap: (() -> Void)?
        private var fits = true
        private let pixels: NSSize

        init(url: URL) {
            pixels = CCFileImageCache.pixelSize(url)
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
            v.onDoubleClick = { [weak self] in
                guard let self else { return }
                if fits { zoom(to: 1) } else { fit() }
            }
            v.onSingleClick = { [weak self] in self?.onSingleTap?() }
            documentView = v
            let size = pixels
            Task { [weak v] in
                let img = await CCFileImageCache.decode(url, ccMaxDecode).map { NSImage(cgImage: $0, size: size) } ?? NSImage(contentsOf: url)
                img?.size = size
                v?.image = img
            }
            let c = NotificationCenter.default
            c.addObserver(self, selector: #selector(pinched), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
            c.addObserver(self, selector: #selector(report), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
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
            var onSingleClick: (() -> Void)?
            private var last: NSPoint?
            private var down: NSPoint?
            private var dragged = false
            private var singleClickTask: Task<Void, Never>?

            override func mouseDown(with event: NSEvent) {
                singleClickTask?.cancel()
                singleClickTask = nil
                if event.clickCount == 2 { onDoubleClick?(); return }
                let p = event.locationInWindow
                last = p
                down = p
                dragged = false
                NSCursor.closedHand.push()
            }

            override func mouseDragged(with event: NSEvent) {
                guard let last, let scroll = enclosingScrollView else { return }
                let p = event.locationInWindow, m = scroll.magnification, clip = scroll.contentView
                if let d = down, hypot(p.x - d.x, p.y - d.y) > 4 { dragged = true }
                let o = clip.bounds.origin
                var r = clip.bounds
                r.origin = NSPoint(x: o.x - (p.x - last.x) / m, y: o.y - (p.y - last.y) / m * (clip.isFlipped ? -1 : 1))
                clip.setBoundsOrigin(clip.constrainBoundsRect(r).origin)
                scroll.reflectScrolledClipView(clip)
                self.last = p
            }

            override func mouseUp(with event: NSEvent) {
                if last != nil { NSCursor.pop() }
                let shouldSingle = event.clickCount == 1 && !dragged && down != nil
                last = nil
                down = nil
                if shouldSingle, let cb = onSingleClick {
                    singleClickTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        guard !Task.isCancelled else { return }
                        cb()
                    }
                }
            }
        }
    }

#else
    import UIKit

    extension CCZoomImage: UIViewRepresentable {
        func makeUIView(context _: Context) -> CCZoomScrollView {
            let v = CCZoomScrollView(url: url)
            v.onClose = onClose
            v.onSingleTap = onSingleTap
            v.onZoomStateChange = onZoomStateChange
            return v
        }

        func updateUIView(_ v: CCZoomScrollView, context _: Context) {
            v.onClose = onClose
            v.onSingleTap = onSingleTap
            v.onZoomStateChange = onZoomStateChange
        }
    }

    /// 1 倍 ＝ 整张图适合屏幕。双指放大跟着两指中点，双击在原位放大 2.5 倍 / 还原，没放大时往下拖关掉。
    final class CCZoomScrollView: UIScrollView, UIScrollViewDelegate {
        var onClose: (() -> Void)?
        var onSingleTap: (() -> Void)?
        var onZoomStateChange: ((Bool) -> Void)?
        private var lastZoomed = false
        private let url: URL
        private let pixels: CGSize
        private let imageView = UIImageView()
        private var laidOut = CGSize.zero
        /// 手上这张图的长边像素；放大到不够清楚时再解一张大的。
        private var loaded = 0
        private var loading = false
        private var waiting: UIImage?
        private let closePan = UIPanGestureRecognizer()
        private let closeGate = CloseGate()
        private let frames = FrameMeter()

        init(url: URL) {
            self.url = url
            pixels = CCFileImageCache.pixelSize(url)
            super.init(frame: .zero)
            delegate = self
            contentInsetAdjustmentBehavior = .never
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            decelerationRate = .fast
            bouncesZoom = true
            minimumZoomScale = 1
            // iOS 26 会在压着按钮的那一侧自动加一层渐变模糊 ＋ 压暗。看图不要它；而且内容是我们自己转的 90°，
            // 系统按没转的方向算范围，横过来会把大半张图糊住（Chris 12-29 22:25）。
            for e in [topEdgeEffect, leftEdgeEffect, bottomEdgeEffect, rightEdgeEffect] { e.isHidden = true }
            imageView.contentMode = .scaleToFill
            imageView.isAccessibilityElement = true
            imageView.accessibilityTraits = .image
            imageView.accessibilityLabel = url.lastPathComponent
            addSubview(imageView)
            let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
            let single = UITapGestureRecognizer(target: self, action: #selector(singleTapped))
            single.numberOfTapsRequired = 1
            single.require(toFail: tap)
            addGestureRecognizer(single)
            closePan.addTarget(self, action: #selector(closePanned(_:)))
            closePan.maximumNumberOfTouches = 1
            closeGate.allows = { [weak self] v in
                guard let self else { return false }
                return onClose != nil && zoomScale <= 1.01 && v.y > abs(v.x)
            }
            closePan.delegate = closeGate
            addGestureRecognizer(closePan)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.width > 1, bounds.height > 1, bounds.size != laidOut {
                laidOut = bounds.size
                zoomScale = 1
                let s = min(bounds.width / pixels.width, bounds.height / pixels.height)
                imageView.bounds = CGRect(x: 0, y: 0, width: pixels.width * s, height: pixels.height * s)
                contentSize = imageView.bounds.size
                // 至少能放大 4 倍；大图能放到一个图像像素占两个屏幕像素
                maximumZoomScale = max(4, 2 / (s * traitCollection.displayScale))
                contentOffset = .zero
                reportZoomState()
                load(Int(max(bounds.width, bounds.height) * traitCollection.displayScale))
            }
            imageView.center = CGPoint(x: max(contentSize.width, bounds.width) / 2, y: max(contentSize.height, bounds.height) / 2)
        }

        // MARK: 图片

        private func load(_ px: Int) {
            let want = min(px, ccMaxDecode)
            guard !loading, want > loaded, loaded < Int(max(pixels.width, pixels.height)) else { return }
            loading = true
            let url = url
            Task { [weak self] in
                let img = await CCFileImageCache.decode(url, want).map { UIImage(cgImage: $0) } ?? UIImage(contentsOfFile: url.path)
                guard let self else { return }
                loading = false
                loaded = want
                // 手指还在动就先不换：换大图那一帧要上传纹理，会顿一下
                if imageView.image != nil, busy { waiting = img } else { imageView.image = img }
            }
        }

        private var busy: Bool { isZooming || isTracking || isDragging || isDecelerating || isZoomBouncing }

        private func settled() {
            frames.stop()
            if let w = waiting { imageView.image = w; waiting = nil }
            let need = max(imageView.bounds.width, imageView.bounds.height) * zoomScale * traitCollection.displayScale
            if Int(need) > loaded { load(ccMaxDecode) }
        }

        // MARK: 缩放与拖动

        func viewForZooming(in _: UIScrollView) -> UIView? { imageView }
        func scrollViewWillBeginZooming(_: UIScrollView, with _: UIView?) { frames.start() }
        func scrollViewWillBeginDragging(_: UIScrollView) { frames.start() }
        func scrollViewDidZoom(_: UIScrollView) { reportZoomState() }
        func scrollViewDidEndZooming(_: UIScrollView, with _: UIView?, atScale _: CGFloat) {
            reportZoomState()
            if !isDragging { settled() }
        }
        func scrollViewDidEndDragging(_: UIScrollView, willDecelerate d: Bool) { if !d { settled() } }
        func scrollViewDidEndDecelerating(_: UIScrollView) { settled() }

        private func reportZoomState() {
            let zoomed = zoomScale > 1.01
            guard zoomed != lastZoomed else { return }
            lastZoomed = zoomed
            onZoomStateChange?(zoomed)
        }

        @objc private func singleTapped() { onSingleTap?() }

        @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
            if zoomScale > 1.01 {
                setZoomScale(1, animated: true)
            } else {
                let k: CGFloat = 2.5, p = g.location(in: imageView)
                let size = CGSize(width: bounds.width / k, height: bounds.height / k)
                zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }

        // MARK: 往下拖关掉

        /// 单独一个 delegate：滚动视图自己的捏合 / 拖动手势也拿它自己当 delegate，不去改那边的规则。
        private final class CloseGate: NSObject, UIGestureRecognizerDelegate {
            var allows: ((CGPoint) -> Bool)?

            func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
                guard let pan = g as? UIPanGestureRecognizer else { return false }
                return allows?(pan.velocity(in: pan.view)) ?? false
            }

            func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
        }

        @objc private func closePanned(_ g: UIPanGestureRecognizer) {
            let y = max(0, g.translation(in: superview).y)
            switch g.state {
            case .changed:
                transform = CGAffineTransform(translationX: 0, y: y)
            case .ended where y > 120:
                onClose?()
            case .ended, .cancelled, .failed:
                UIView.animate(withDuration: 0.2) { self.transform = .identity }
            default: break
            }
        }

        /// 每次手势记一行帧数，卡不卡看日志里的数。
        private final class FrameMeter: NSObject {
            private var link: CADisplayLink?
            private var first = 0.0, last = 0.0, longest = 0.0
            private var count = 0, late = 0

            func start() {
                guard link == nil else { return }
                (first, last, longest, count, late) = (0, 0, 0, 0, 0)
                let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                l.add(to: .main, forMode: .common)
                link = l
            }

            @objc private func tick(_ l: CADisplayLink) {
                if count == 0 { first = l.timestamp } else {
                    let gap = l.timestamp - last
                    longest = max(longest, gap)
                    if gap > 1.5 / 60 { late += 1 }
                }
                last = l.timestamp
                count += 1
            }

            func stop() {
                guard let l = link else { return }
                l.invalidate()
                link = nil
                guard count > 5, last > first else { return }
                CCDiagLog.log("CCZoom", String(format: "看图手势 %.2fs %d 帧 平均 %.0f fps 最长间隔 %.0f ms 超 25ms %d 次",
                                               last - first, count, Double(count - 1) / (last - first), longest * 1000, late))
            }
        }
    }
#endif
