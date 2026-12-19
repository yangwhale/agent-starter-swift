#if os(iOS)
    import SwiftUI
    import UIKit

    /// iPhone / iPad 聊天输入框（UIKit `UITextView`）。原来是 SwiftUI `TextField(axis: .vertical)`，换掉是因为
    /// **剪贴板里只有图片时，系统文本框长按菜单里根本没有「粘贴」**（它只认文字），SwiftUI 也没有给 iOS 文本框的粘贴钩子
    /// （`onPasteCommand` 只有 macOS）。12-14 18:35 Chris：「聊天输入框还不能贴剪切板里面 copy 的图片」。
    ///
    /// 子类 `CCPasteTextView` 做三件事：
    /// - 剪贴板里有图时让「粘贴」出现（`canPerformAction`），粘贴时图进附件托盘、文字照常粘（规则 `CCAttachRules.pasteAction`）；
    /// - iPad 把文件 / 图片拖到输入框上：进托盘、不插字（`UITextDropDelegate` 选 `dropPerformer = .delegate`），
    ///   拖一段字进来照常插；拖着时让聊天区那层「松开添加」亮（`CCAttachSender.dropHover`）；
    /// - 回车发送（输入法拼字时的回车归输入法）、最多长到三行然后滚动 —— 跟原来 `TextField` 的 `.lineLimit(3)` / `.submitLabel(.send)` 一样。
    ///
    /// 焦点不走 `@FocusState`：它管不到 `UIViewRepresentable` 里的 UIKit 文本框，用普通 `Binding<Bool>` 双向同步。
    struct CCPhoneTextView: UIViewRepresentable {
        @Binding var text: String
        @Binding var focused: Bool
        let emojiTarget: CCEmojiTarget
        let sender: CCAttachSender
        var onSubmit: () -> Void

        /// 最多显示几行，再多就在框里滚。
        static let maxLines: CGFloat = 3

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIView(context: Context) -> CCPasteTextView {
            let tv = CCPasteTextView()
            emojiTarget.editor = tv
            CCPasteTextView.made += 1
            tv.serial = CCPasteTextView.made
            tv.delegate = context.coordinator
            tv.textDropDelegate = context.coordinator
            tv.backgroundColor = .clear
            tv.font = UIFont.preferredFont(forTextStyle: .body)
            tv.adjustsFontForContentSizeCategory = true
            tv.textColor = UIColor(Color.fg1)
            tv.textContainerInset = .zero
            tv.textContainer.lineFragmentPadding = 0
            tv.returnKeyType = .send
            tv.accessibilityIdentifier = "cc.input"   // 界面回归找输入框用（UITests/）
            tv.isScrollEnabled = true
            tv.showsVerticalScrollIndicator = false
            tv.text = text
            let coordinator = context.coordinator
            tv.onPasteAttachment = { [weak coordinator] pb in
                guard let coordinator else { return false }
                return CCPhonePasteboardIntake.take(pb, into: coordinator.parent.sender)
            }
            tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return tv
        }

        func updateUIView(_ tv: CCPasteTextView, context: Context) {
            context.coordinator.parent = self
            // 外面清空了（发出去了）才往回写；输入法拼字中不碰，免得把拼音打断。
            if tv.text != text, tv.markedTextRange == nil {
                if text.isEmpty, CCPasteTextView.clearMode == "replace",
                   let all = tv.textRange(from: tv.beginningOfDocument, to: tv.endOfDocument) {
                    // 界面回归对照（r6）：按编辑操作清空（输入法看到的是一次删除），不整段重设 text
                    tv.replace(all, withText: "")
                } else {
                    tv.text = text
                }
            }
            // 焦点：异步改，别在 SwiftUI 更新视图的当中触发 begin / end editing 回调去改状态。
            if focused, !tv.isFirstResponder {
                tv.wantsFocus = true
                DispatchQueue.main.async { tv.focusIfPossible() }
            } else if !focused {
                tv.wantsFocus = false
                if tv.isFirstResponder {
                    DispatchQueue.main.async { _ = tv.resignFirstResponder() }
                }
            }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView tv: CCPasteTextView, context: Context) -> CGSize? {
            guard let w = proposal.width, w.isFinite, w > 0 else { return nil }
            let line = (tv.font ?? UIFont.preferredFont(forTextStyle: .body)).lineHeight
            let fit = tv.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
            let h = min(max(fit, line), line * Self.maxLines)
            return CGSize(width: w, height: ceil(h))
        }

        final class Coordinator: NSObject, UITextViewDelegate, UITextDropDelegate {
            var parent: CCPhoneTextView

            init(_ parent: CCPhoneTextView) { self.parent = parent }

            func textViewDidChange(_ textView: UITextView) {
                parent.text = textView.text
                textView.invalidateIntrinsicContentSize()
            }

            func textViewDidBeginEditing(_ textView: UITextView) {
                if !parent.focused { parent.focused = true }
            }

            func textViewDidEndEditing(_ textView: UITextView) {
                if parent.focused { parent.focused = false }
            }

            func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
                // 回车 ＝ 发送（软键盘「发送」键、外接键盘回车都是 "\n"）。输入法拼字时的回车是「上屏」，归输入法。
                guard text == "\n", textView.markedTextRange == nil else { return true }
                parent.onSubmit()
                return false
            }

            // MARK: 拖放（iPad）

            private func attachProviders(_ session: any UIDropSession) -> [NSItemProvider] {
                let providers = session.items.map(\.itemProvider)
                return CCAttachDrop.hasAttachment(providers) ? providers : []
            }

            func textDroppableView(_ view: UIView & UITextDroppable,
                                   proposalForDrop drop: any UITextDropRequest) -> UITextDropProposal {
                guard !attachProviders(drop.dropSession).isEmpty else { return drop.suggestedProposal }
                // 文件 / 图片：我们自己收（进托盘），文本框不插任何东西。
                let p = UITextDropProposal(operation: .copy)
                p.dropPerformer = .delegate
                return p
            }

            func textDroppableView(_ view: UIView & UITextDroppable, willPerformDrop drop: any UITextDropRequest) {
                let providers = attachProviders(drop.dropSession)
                parent.sender.dropHover = false
                guard !providers.isEmpty else { return }
                let s = parent.sender
                for p in providers.prefix(CCAttachRules.maxPerMessage + 1) {
                    let plan = CCAttachDrop.plan(p)
                    guard plan != .ignore else { continue }
                    CCAttachDrop.load(p, plan: plan,
                                      onFile: { url in Task { @MainActor in s.addFiles([url]) } },
                                      onImage: { data in Task { @MainActor in s.addImages([data], prefix: "Dropped") } })
                }
            }

            func textDroppableView(_ view: UIView & UITextDroppable, dropSessionDidEnter session: any UIDropSession) {
                if !attachProviders(session).isEmpty { parent.sender.dropHover = true }
            }

            func textDroppableView(_ view: UIView & UITextDroppable, dropSessionDidExit session: any UIDropSession) {
                parent.sender.dropHover = false
            }

            func textDroppableView(_ view: UIView & UITextDroppable, dropSessionDidEnd session: any UIDropSession) {
                parent.sender.dropHover = false
            }
        }
    }

    /// 输入框本体：剪贴板里有图时长按菜单也给「粘贴」，粘的是图就交给托盘。
    final class CCPasteTextView: UITextView {
        /// 「粘贴」先问这里：返回 true ＝ 剪贴板里是图、已经进了托盘，不再按文字粘。
        var onPasteAttachment: ((UIPasteboard) -> Bool)?
        /// 要焦点但还没进窗口（刚从「按住说话」切到打字，文本框这一帧才建出来）：进了窗口再弹键盘。
        var wantsFocus = false

        /// 界面回归诊断（S8「输入框是同一个视图实例」）：一共建过几个输入框、这是第几个；
        /// 谁撤了焦点 / 什么时候离开窗口，留最近 20 条（`CCUITestScreen` 读出来写进结论）。
        static var made = 0
        /// 界面回归对照（r6）："assign"（默认，`tv.text = ""`）/ "replace"（`replace(range, withText: "")`）。
        static var clearMode = "assign"
        /// 界面回归对照（r7 E 组）：发送只清空输入框，不写仓库、不动列表。
        static var sendClearOnly = false
        /// 测试页记录用：当前输入法。
        var inputModeNote: String {
            let m = textInputMode
            let id = (m?.value(forKey: "identifier") as? String) ?? "?"
            return "\(m?.primaryLanguage ?? "nil") / \(id)"
        }
        static var focusLog: [String] = []
        var serial = 0

        private static func note(_ s: String) {
            focusLog.append(String(format: "%.3f ", CACurrentMediaTime()) + s)
            if focusLog.count > 20 { focusLog.removeFirst(focusLog.count - 20) }
        }

        override func resignFirstResponder() -> Bool {
            if isFirstResponder {
                let caller = Thread.callStackSymbols.dropFirst().prefix(6)
                    .map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).prefix(1).joined() }
                    .joined(separator: "<")
                Self.note("#\(serial) resign ← \(caller)")
            }
            return super.resignFirstResponder()
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow == nil, isFirstResponder { Self.note("#\(serial) 离开窗口（带着焦点）") }
            super.willMove(toWindow: newWindow)
        }

        func focusIfPossible() {
            guard wantsFocus, window != nil, !isFirstResponder else { return }
            becomeFirstResponder()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { DispatchQueue.main.async { [weak self] in self?.focusIfPossible() } }
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            // `hasImages` 只是探测，不触发系统「允许粘贴」询问。
            if action == #selector(paste(_:)), isEditable, onPasteAttachment != nil, UIPasteboard.general.hasImages {
                return true
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if let onPasteAttachment, onPasteAttachment(UIPasteboard.general) { return }
            super.paste(sender)
        }
    }

    /// 把 iOS 剪贴板里的图交给附件托盘（规则 `CCAttachRules.pasteAction(hasImage:…)`）。
    /// 只在用户点了系统「粘贴」之后调，那时读剪贴板内容不会再弹「允许粘贴」。
    enum CCPhonePasteboardIntake {
        static func take(_ pb: UIPasteboard, into sender: CCAttachSender) -> Bool {
            guard pb.hasImages else { return false }
            let text = pb.hasStrings ? pb.string : nil
            guard CCAttachRules.pasteAction(hasImage: true, fileURLCount: 0, text: text) == .image else { return false }
            // 同「＋」面板的「粘贴图片」：转 JPEG 0.95 进托盘（之后照常按长边 2576 压、去 EXIF）。
            let datas = (pb.images ?? []).compactMap { $0.jpegData(compressionQuality: 0.95) }
            guard !datas.isEmpty else { return false }
            sender.addImages(datas, prefix: "Pasted")
            return true
        }
    }
#endif
