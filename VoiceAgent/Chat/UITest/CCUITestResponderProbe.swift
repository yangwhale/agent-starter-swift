#if os(iOS)
    import ObjectiveC
    import UIKit

    // 界面回归诊断（r7）：发送时键盘掉到 0、约 1.1 秒后弹回，而输入框的焦点记录是空的（r5 / r6）。
    // 这里把**所有** UIResponder 的 becomeFirstResponder / resignFirstResponder / reloadInputViews 都记下来（调用栈前几帧），
    // 以及键盘通知那一刻全局的第一响应者是谁。只在测试页（`-ccUITest YES`）里打开，正式使用不挂钩子。

    @MainActor
    enum CCUITestResponderProbe {
        static var log: [String] = []
        static var recording = false
        private static var installed = false
        fileprivate static var captured: UIResponder?

        static func install() {
            guard !installed else { return }
            installed = true
            swap(#selector(UIResponder.becomeFirstResponder), #selector(UIResponder.cc_probe_become))
            swap(#selector(UIResponder.resignFirstResponder), #selector(UIResponder.cc_probe_resign))
            swap(#selector(UIResponder.reloadInputViews), #selector(UIResponder.cc_probe_reload))
        }

        private static func swap(_ a: Selector, _ b: Selector) {
            guard let m1 = class_getInstanceMethod(UIResponder.self, a),
                  let m2 = class_getInstanceMethod(UIResponder.self, b) else { return }
            method_exchangeImplementations(m1, m2)
        }

        static func note(_ what: String, _ r: AnyObject) {
            guard recording else { return }
            let stack = Thread.callStackSymbols.dropFirst(2).prefix(5)
                .map { line -> String in
                    let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                    return parts.count > 3 ? String(parts[3].prefix(60)) : String(line.prefix(60))
                }
                .joined(separator: "<")
            log.append(String(format: "%.3f ", CACurrentMediaTime()) + "\(what) \(type(of: r)) ← \(stack)")
            if log.count > 60 { log.removeFirst(log.count - 60) }
        }

        /// 此刻全局的第一响应者（sendAction 到 nil 的老办法）。
        static func firstResponderName() -> String {
            captured = nil
            UIApplication.shared.sendAction(#selector(UIResponder.cc_probe_capture(_:)), to: nil, from: nil, for: nil)
            return captured.map { String(describing: type(of: $0)) } ?? "nil"
        }
    }

    extension UIResponder {
        @objc func cc_probe_become() -> Bool {
            MainActor.assumeIsolated { CCUITestResponderProbe.note("become", self) }
            return cc_probe_become()   // 交换过，这里调到的是原实现
        }

        @objc func cc_probe_resign() -> Bool {
            MainActor.assumeIsolated { if self.isFirstResponder { CCUITestResponderProbe.note("resign", self) } }
            return cc_probe_resign()
        }

        @objc func cc_probe_reload() {
            MainActor.assumeIsolated { CCUITestResponderProbe.note("reloadInputViews", self) }
            cc_probe_reload()
        }

        @objc func cc_probe_capture(_ sender: Any?) {
            MainActor.assumeIsolated { CCUITestResponderProbe.captured = self }
        }
    }
#endif
