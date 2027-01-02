import SwiftUI
#if os(iOS)
    import UIKit
#endif

// 第 0 步探针校准：在旧 `ChatView` 的每一行背后挂一个看不见的 UIKit 小视图，探针每帧按表现层读它在窗口里的位置——
// 这就是那一行此刻真实画在屏幕上的位置（不经过 SwiftUI 的几何回调，也就没有「回调和渲染不同帧」的问题）。
// 只在测试页（`-ccSpikeLegacy YES` 的 `CCSpikeLegacyScreen`、`-ccUITest YES` 的 `CCUITestScreen`）打开；
// 平时 `ccSpikeMarkers` 恒为 false，什么都不挂。第 1 步起它是界面回归的探针基础设施，从 `Spike/` 挪到这里。

extension EnvironmentValues {
    @Entry var ccSpikeMarkers: Bool = false
}

@MainActor
enum CCSpikeMarkerRegistry {
    #if os(iOS)
        static var views: [String: WeakBox] = [:]

        final class WeakBox {
            weak var view: UIView?
            init(_ v: UIView) { view = v }
        }

        static func view(_ id: String) -> UIView? { views[id]?.view }
    #endif
}

#if os(iOS)
    struct CCSpikeMarker: UIViewRepresentable {
        let id: String

        func makeUIView(context: Context) -> UIView {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.backgroundColor = .clear
            CCSpikeMarkerRegistry.views[id] = .init(v)
            return v
        }

        func updateUIView(_ v: UIView, context: Context) {
            CCSpikeMarkerRegistry.views[id] = .init(v)
        }
    }
#else
    struct CCSpikeMarker: View {
        let id: String
        var body: some View { Color.clear }
    }
#endif
