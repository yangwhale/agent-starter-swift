#if os(macOS)
    import Quartz
    import SwiftUI

    /// Office / 表格 / Keynote / 音视频：AppKit 的 Quick Look 视图嵌进 tab（「可以嵌进视图层级的 Quick Look 预览」）。
    struct CCQuickLookView: NSViewRepresentable {
        let url: URL
        func makeNSView(context: Context) -> QLPreviewView {
            let v: QLPreviewView = QLPreviewView(frame: .zero, style: .normal)
            v.autostarts = false
            v.previewItem = url as NSURL
            return v
        }

        func updateNSView(_ v: QLPreviewView, context: Context) {
            if (v.previewItem as? NSURL) as URL? != url { v.previewItem = url as NSURL }
        }

        static func dismantleNSView(_ v: QLPreviewView, coordinator: ()) { v.close() }
    }
#endif
