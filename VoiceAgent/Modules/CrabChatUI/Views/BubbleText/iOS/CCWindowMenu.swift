#if os(iOS)
    import SwiftUI
    import UIKit

    /// 窗口级的消息浮层（只用于新聊天页的 UIKit 格子）：一个全窗口、透明、只有浮条接点击的托管视图，
    /// 浮层关掉（点外面 / 点了表情 / 拖了一下）就整个拿掉。坐标系就是窗口坐标，锚点用 UIKit 换算，不依赖 SwiftUI 的命名坐标系。
    @MainActor
    enum CCWindowMenu {
        private static var shown: (view: UIView, host: CCMessageMenuHost)?

        static func presentReactions(from v: UIView, react: @escaping (String) -> Void, reacted: [String]) {
            guard let window = v.window else { return }
            dismissNow()
            let host = CCMessageMenuHost()
            let anchor = CCMenuAnchorBox()
            // 正文在气泡里四周各有一圈内边距，浮条锚在气泡上
            anchor.rect = v.convert(v.bounds, to: window)
                .insetBy(dx: -CGFloat(CCChatType.bubblePadH), dy: -CGFloat(CCChatType.bubblePadV))
            let hc = UIHostingController(rootView: AnyView(CCMessageMenuOverlay(host: host)
                .frame(width: window.bounds.width, height: window.bounds.height, alignment: .topLeading)
                .ignoresSafeArea()))
            hc.safeAreaRegions = []
            hc.view.backgroundColor = .clear
            hc.view.frame = window.bounds
            hc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.addSubview(hc.view)
            shown = (hc.view, host)
            host.presentReactions(anchor: anchor, react: react, reacted: reacted)
            watch(host)
        }

        /// 浮层关了（`current` 变成 nil）就把盖在窗口上的那层拿掉。
        private static func watch(_ host: CCMessageMenuHost) {
            withObservationTracking {
                _ = host.current
            } onChange: {
                Task { @MainActor in
                    guard let s = shown, s.host === host else { return }
                    if host.current == nil {
                        try? await Task.sleep(for: .milliseconds(200))   // 等淡出动画
                        if shown?.host === host, host.current == nil { dismissNow() }
                    } else {
                        watch(host)
                    }
                }
            }
        }

        static func dismissNow() {
            shown?.view.removeFromSuperview()
            shown = nil
        }
    }
#endif
