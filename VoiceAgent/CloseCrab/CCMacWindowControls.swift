#if os(macOS)
    import AppKit
    import SwiftUI

    // 红黄绿三颗挤紧，收进最左那条 60pt 图标栏（`CCMacLook.railWidth`）。
    //
    // macOS 26 上用新 SDK 编的 App，系统按新样式摆这三颗：圆点大、间距宽，
    // 从窗口左沿排出去要 70pt 出头，冒出了图标栏（Chris 2026-12-11 截图）。
    // 按钮大小改不了，但位置可以 —— 飞书 Mac 版就是同样大的按钮、排得更紧，正好收在它的窄栏里。
    //
    // ⚠️ 系统会在改窗口大小、切前后台、进出全屏时把三颗摆回默认位置，
    //    所以盯着关闭按钮的 frame 变化，每次被摆回去就重新挤一次。

    /// 三颗之间的空隙。飞书截图量下来约 6pt。
    private let ccLightsGap: CGFloat = 6

    private final class CCWindowControlsProbe: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }

            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.compact()
                })
            }
            if let close = window.standardWindowButton(.closeButton) {
                close.postsFrameChangedNotifications = true
                observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: close,
                                                    queue: .main) { [weak self] _ in
                    self?.compact()
                })
            }
            compact()
            // SwiftUI 首帧之后系统还会再排一次标题栏。
            DispatchQueue.main.async { [weak self] in self?.compact() }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        private func compact() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { window.standardWindowButton($0) }
            guard buttons.count == 3 else { return }

            let width = buttons[0].frame.width
            let total = 3 * width + 2 * ccLightsGap
            // 在图标栏里水平居中；栏比三颗还窄时退到左沿 6pt。
            let left = max(6, (CCMacLook.railWidth - total) / 2)
            for (i, button) in buttons.enumerated() {
                let x = (left + CGFloat(i) * (width + ccLightsGap)).rounded()
                // 已经在位就不动 —— 改 frame 会再发一次 frameDidChange，不判断就是死循环。
                if abs(button.frame.origin.x - x) > 0.5 {
                    button.setFrameOrigin(NSPoint(x: x, y: button.frame.origin.y))
                }
            }
        }
    }

    private struct CCWindowControls: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView { CCWindowControlsProbe() }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }

    extension View {
        /// 见文件头：把红黄绿挤紧收进图标栏。
        func ccCompactWindowControls() -> some View {
            background(CCWindowControls().frame(width: 0, height: 0))
        }
    }
#endif
