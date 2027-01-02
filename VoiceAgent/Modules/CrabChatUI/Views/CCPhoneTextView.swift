import CoreGraphics
import Foundation

/// iPhone / iPad 聊天输入框纯布局规则（纯 Foundation / CoreGraphics，离线可测）。
///
/// 2026-12-25 19:01 真机截图根因：
/// 1. 旧实现直接对活的 TextKit 2 `UITextView` 调用 `tv.sizeThatFits(CGSize(width: w, ...))`，
///    且 `HStack` 重排（键盘弹收 / 队列角标变化）探窄宽时会污染 `tv.textContainer.size.width`，
///    `isScrollEnabled = true` 下 `widthTracksTextView` 未把容器宽恢复回 `bounds.width`，文字竖排成每行一字；
/// 2. `isScrollEnabled = true` 时 `intrinsicContentSize` 为 `(-1,-1)`，中文输入法未上屏/草稿恢复时
///    `UIHostingController` 未重算高度，输入框停在单行并裁切首尾行。
nonisolated enum CCPhoneInputLayout {
    /// 最多自动长高到几行，超过后启用框内滚动。
    static let maxLines: Int = 5
    /// 尚未获得有效容器宽时的安全兜底宽度（避免按 0 或单字宽排版）。
    static let fallbackWidth: CGFloat = 240
    /// 宽度变化超过该阈值（pt）才同步 `textContainer.size.width` 并触发重排。
    static let widthSyncTolerance: CGFloat = 0.5

    struct HeightResult: Equatable, Sendable {
        let height: CGFloat
        let needsScroll: Bool
    }

    /// 按实测文本高度、单行行高和上限行数计算目标高度及是否开启框内滚动。
    static func clampHeight(
        measuredHeight: CGFloat,
        lineHeight: CGFloat,
        verticalInsets: CGFloat = 0,
        maxLines: Int = maxLines
    ) -> HeightResult {
        let safeLine = max(1, lineHeight.isFinite ? lineHeight : 20)
        let safeInset = max(0, verticalInsets.isFinite ? verticalInsets : 0)
        let safeMeasured = max(0, measuredHeight.isFinite ? measuredHeight : 0)
        let lines = max(1, maxLines)
        let minH = ceil(safeLine + safeInset)
        let maxH = ceil(safeLine * CGFloat(lines) + safeInset)
        let raw = ceil(max(safeMeasured + safeInset, minH))
        let needsScroll = raw > maxH + 0.5
        return HeightResult(height: min(raw, maxH), needsScroll: needsScroll)
    }

    /// 解析用于排版量高的有效宽度：忽略 0 / 负数 / NaN / ∞ 等探测值，回退到真实 bounds 宽。
    static func effectiveWidth(proposed: CGFloat?, fallbackBoundsWidth: CGFloat) -> CGFloat? {
        if let w = proposed, w.isFinite, w >= 1 {
            return w
        }
        if fallbackBoundsWidth.isFinite, fallbackBoundsWidth >= 1 {
            return fallbackBoundsWidth
        }
        return nil
    }

    /// 目标容器宽（扣除左右内边距）与当前 `textContainer.size.width` 偏差超过容差时返回新宽度。
    static func syncedContainerWidth(
        boundsWidth: CGFloat,
        horizontalInsets: CGFloat,
        currentContainerWidth: CGFloat
    ) -> CGFloat? {
        guard boundsWidth.isFinite, boundsWidth >= 1 else { return nil }
        let target = max(1, boundsWidth - max(0, horizontalInsets))
        guard !currentContainerWidth.isFinite || abs(currentContainerWidth - target) > widthSyncTolerance else {
            return nil
        }
        return target
    }

    /// 判断 `shouldChangeTextIn` 收到 `replacementText` 时是否应拦截为发送：
    /// 仅当单字符 `"\n"`、输入法未在拼字、且不是外接键盘 Shift/Option+回车强制换行时才发送。
    static func shouldSubmitOnNewline(
        replacementText: String,
        hasMarkedText: Bool,
        isHardwareNewlineModifier: Bool
    ) -> Bool {
        replacementText == "\n" && !hasMarkedText && !isHardwareNewlineModifier
    }
}

#if os(iOS)
    import SwiftUI
    import UIKit

    /// 离屏 TextKit 1 量高器：绝不触碰活的 `UITextView.textContainer`，避免 SwiftUI `sizeThatFits`
    /// 探测窄宽时把实际排版宽度污染成单字宽；同时通过 `NSLayoutManager.usedRect` 正确计入尾随空行（`"\n"`）。
    @MainActor
    final class CCPhoneTextMeasurer {
        static let shared = CCPhoneTextMeasurer()

        private let storage = NSTextStorage()
        private let layoutManager = NSLayoutManager()
        private let container = NSTextContainer(size: CGSize(width: CCPhoneInputLayout.fallbackWidth, height: .greatestFiniteMagnitude))

        private init() {
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
        }

        func height(text: String, font: UIFont, width: CGFloat) -> CGFloat {
            let safeWidth = max(1, width.isFinite ? width : CCPhoneInputLayout.fallbackWidth)
            guard !text.isEmpty else { return font.lineHeight }
            container.size = CGSize(width: safeWidth, height: .greatestFiniteMagnitude)
            storage.setAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container).height
            return max(used, font.lineHeight)
        }
    }

    /// iPhone / iPad 聊天输入框（UIKit TextKit 1 `UITextView`）。
    ///
    /// - 用 TextKit 1 + 离屏 `CCPhoneTextMeasurer` 量高，绝不调用活 `UITextView.sizeThatFits` 污染容器宽；
    /// - `layoutSubviews` 每次宽度变化都把 `textContainer.size.width` 严格对齐到 `bounds.width`，杜绝单字竖排；
    /// - 1–5 行关闭滚动并显式同步 `measuredHeight` 驱动 `UIHostingController` 随行数涨缩，超过 5 行自动开启框内滚动；
    /// - 保留剪贴板贴图、iPad 拖放附件、中文输入法拼字回调与外接键盘 Shift/Option+回车换行。
    struct CCPhoneTextView: UIViewRepresentable {
        @Binding var text: String
        @Binding var focused: Bool
        @Binding var composing: Bool
        @Binding var measuredHeight: CGFloat
        let emojiTarget: CCEmojiTarget
        let sender: CCAttachSender
        var pendingCursor: Binding<Int?> = .constant(nil)
        var onSelectionChange: ((Int) -> Void)? = nil
        var onSubmit: () -> Void

        /// 最多显示几行，再多就在框里滚。
        static let maxLines: CGFloat = CGFloat(CCPhoneInputLayout.maxLines)

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIView(context: Context) -> CCPasteTextView {
            let tv = CCPasteTextView(textKit1: ())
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
            tv.textContainer.widthTracksTextView = true
            tv.returnKeyType = .send
            tv.accessibilityIdentifier = "cc.input"   // 界面回归找输入框用（UITests/）
            tv.isScrollEnabled = false
            tv.showsVerticalScrollIndicator = false
            tv.alwaysBounceVertical = false
            tv.text = text
            let coordinator = context.coordinator
            tv.onPasteAttachment = { [weak coordinator] pb in
                guard let coordinator else { return false }
                return CCPhonePasteboardIntake.take(pb, into: coordinator.parent.sender)
            }
            tv.onComposingChange = { [weak coordinator] on in
                guard let coordinator else { return }
                coordinator.updateComposing(on)
            }
            tv.onLayoutNeedsUpdate = { [weak coordinator, weak tv] in
                guard let coordinator, let tv else { return }
                coordinator.syncMetrics(for: tv, asyncStateUpdate: true)
            }
            tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
            if !text.isEmpty {
                DispatchQueue.main.async { [weak coordinator, weak tv] in
                    guard let coordinator, let tv else { return }
                    coordinator.syncMetrics(for: tv, asyncStateUpdate: true)
                }
            }
            return tv
        }

        func updateUIView(_ tv: CCPasteTextView, context: Context) {
            context.coordinator.parent = self
            // 外面清空了（发出去了）或切换房间恢复草稿时写回；输入法拼字中不碰，免得打断拼音。
            if tv.text != text, tv.markedTextRange == nil {
                if text.isEmpty, CCPasteTextView.clearMode == "replace",
                   let all = tv.textRange(from: tv.beginningOfDocument, to: tv.endOfDocument) {
                    // 界面回归对照（r6）：按编辑操作清空（输入法看到的是一次删除），不整段重设 text
                    tv.replace(all, withText: "")
                } else {
                    tv.text = text
                }
                tv.syncContainerWidthIfNeeded(notify: false)
            }
            if let pos = pendingCursor.wrappedValue, tv.markedTextRange == nil {
                let clamped = max(0, min(pos, tv.text.utf16.count))
                tv.selectedRange = NSRange(location: clamped, length: 0)
                let binding = pendingCursor
                DispatchQueue.main.async { binding.wrappedValue = nil }
            }
            context.coordinator.syncMetrics(for: tv, asyncStateUpdate: true)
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
            let font = tv.font ?? UIFont.preferredFont(forTextStyle: .body)
            let line = font.lineHeight
            // SwiftUI HStack 探最窄（proposal.width == 0）时返回最小宽与单行高，绝不按 0 宽排版。
            if let pw = proposal.width, pw.isFinite, pw < 1 {
                return CGSize(width: 0, height: ceil(line))
            }
            let w = CCPhoneInputLayout.effectiveWidth(proposed: proposal.width, fallbackBoundsWidth: tv.bounds.width)
                ?? CCPhoneInputLayout.fallbackWidth
            let measured = CCPhoneTextMeasurer.shared.height(text: tv.text ?? "", font: font, width: w)
            let result = CCPhoneInputLayout.clampHeight(measuredHeight: measured, lineHeight: line, verticalInsets: 0)
            return CGSize(width: w, height: result.height)
        }

        final class Coordinator: NSObject, UITextViewDelegate, UITextDropDelegate {
            var parent: CCPhoneTextView

            init(_ parent: CCPhoneTextView) { self.parent = parent }

            @MainActor
            func updateComposing(_ on: Bool) {
                guard parent.composing != on else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.parent.composing != on else { return }
                    self.parent.composing = on
                }
            }

            /// 按当前真实宽度用离屏 TextKit 1 重算高度，同步滚动开关与 SwiftUI 显式高度。
            @MainActor
            func syncMetrics(for tv: CCPasteTextView, asyncStateUpdate: Bool) {
                let font = tv.font ?? UIFont.preferredFont(forTextStyle: .body)
                let horizontalInsets = tv.textContainerInset.left + tv.textContainerInset.right
                let rawW = tv.bounds.width > 1 ? (tv.bounds.width - horizontalInsets) : CCPhoneInputLayout.fallbackWidth
                let w = max(1, rawW)
                let measured = CCPhoneTextMeasurer.shared.height(text: tv.text ?? "", font: font, width: w)
                let result = CCPhoneInputLayout.clampHeight(measuredHeight: measured, lineHeight: font.lineHeight, verticalInsets: 0)

                if tv.isScrollEnabled != result.needsScroll {
                    tv.isScrollEnabled = result.needsScroll
                    tv.showsVerticalScrollIndicator = result.needsScroll
                }
                if !result.needsScroll {
                    if abs(tv.contentOffset.y) > 0.5 || abs(tv.contentOffset.x) > 0.5 {
                        tv.setContentOffset(.zero, animated: false)
                    }
                } else if tv.isFirstResponder {
                    let sel = tv.selectedRange
                    DispatchQueue.main.async { [weak tv] in
                        tv?.scrollRangeToVisible(sel)
                    }
                }

                let targetH = result.height
                if abs(parent.measuredHeight - targetH) > 0.5 {
                    if asyncStateUpdate {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, abs(self.parent.measuredHeight - targetH) > 0.5 else { return }
                            self.parent.measuredHeight = targetH
                        }
                    } else {
                        parent.measuredHeight = targetH
                    }
                }
            }

            func textViewDidChange(_ textView: UITextView) {
                parent.text = textView.text
                if textView.markedTextRange == nil {
                    parent.onSelectionChange?(textView.selectedRange.location)
                }
                if let tv = textView as? CCPasteTextView {
                    updateComposing(tv.markedTextRange != nil)
                    tv.syncContainerWidthIfNeeded(notify: false)
                    syncMetrics(for: tv, asyncStateUpdate: false)
                }
            }

            func textViewDidChangeSelection(_ textView: UITextView) {
                guard textView.markedTextRange == nil, let cb = parent.onSelectionChange else { return }
                let loc = textView.selectedRange.location
                DispatchQueue.main.async { cb(loc) }
            }

            func textViewDidBeginEditing(_ textView: UITextView) {
                if !parent.focused { parent.focused = true }
                if let tv = textView as? CCPasteTextView {
                    tv.syncContainerWidthIfNeeded(notify: false)
                    syncMetrics(for: tv, asyncStateUpdate: true)
                }
            }

            func textViewDidEndEditing(_ textView: UITextView) {
                if parent.focused { parent.focused = false }
                updateComposing(false)
            }

            func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
                let isHardwareNewline = (textView as? CCPasteTextView)?.consumeHardwareNewlineFlag() ?? false
                if CCPhoneInputLayout.shouldSubmitOnNewline(
                    replacementText: text,
                    hasMarkedText: textView.markedTextRange != nil,
                    isHardwareNewlineModifier: isHardwareNewline
                ) {
                    parent.onSubmit()
                    return false
                }
                return true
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

    /// 输入框本体（TextKit 1）：剪贴板里有图时长按菜单也给「粘贴」，粘的是图就交给托盘；
    /// 在 `layoutSubviews` 严格同步 `textContainer.size.width`，并监听中文输入法 `setMarkedText` / `unmarkText`。
    final class CCPasteTextView: UITextView {
        /// 「粘贴」先问这里：返回 true ＝ 剪贴板里是图、已经进了托盘，不再按文字粘。
        var onPasteAttachment: ((UIPasteboard) -> Bool)?
        /// 输入法拼字（markedTextRange != nil）变化回调，用于隐藏占位字。
        var onComposingChange: ((Bool) -> Void)?
        /// 容器宽或拼字内容变化时通知外部重算高度。
        var onLayoutNeedsUpdate: (() -> Void)?
        /// 要焦点但还没进窗口（刚从「按住说话」切到打字，文本框这一帧才建出来）：进了窗口再弹键盘。
        var wantsFocus = false
        /// 外接键盘 Shift+回车 / Option+回车 显式换行标记。
        private var hardwareNewlinePending = false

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

        /// 显式构造 TextKit 1 管线（`NSTextStorage + NSLayoutManager + NSTextContainer`），初始宽度非 0，
        /// 避免 iOS 16–26 TextKit 2 在 `UIViewRepresentable` 中出现 `textContainer` 宽度退化为单字宽。
        convenience init(textKit1: ()) {
            let storage = NSTextStorage()
            let lm = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: CCPhoneInputLayout.fallbackWidth, height: .greatestFiniteMagnitude))
            container.widthTracksTextView = true
            container.lineFragmentPadding = 0
            lm.addTextContainer(container)
            storage.addLayoutManager(lm)
            self.init(frame: CGRect(x: 0, y: 0, width: CCPhoneInputLayout.fallbackWidth, height: 24), textContainer: container)
        }

        private static func note(_ s: String) {
            focusLog.append(String(format: "%.3f ", CACurrentMediaTime()) + s)
            if focusLog.count > 20 { focusLog.removeFirst(focusLog.count - 20) }
        }

        func consumeHardwareNewlineFlag() -> Bool {
            defer { hardwareNewlinePending = false }
            return hardwareNewlinePending
        }

        /// 将 `textContainer.size.width` 严格对齐到 `bounds.width - horizontalInsets`。
        func syncContainerWidthIfNeeded(notify: Bool) {
            let horizontalInsets = textContainerInset.left + textContainerInset.right
            guard let targetW = CCPhoneInputLayout.syncedContainerWidth(
                boundsWidth: bounds.width,
                horizontalInsets: horizontalInsets,
                currentContainerWidth: textContainer.size.width
            ) else { return }
            textContainer.size = CGSize(width: targetW, height: .greatestFiniteMagnitude)
            let fullRange = NSRange(location: 0, length: textStorage.length)
            layoutManager.invalidateLayout(forCharacterRange: fullRange, actualCharacterRange: nil)
            layoutManager.ensureLayout(for: textContainer)
            if notify {
                onLayoutNeedsUpdate?()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            syncContainerWidthIfNeeded(notify: true)
        }

        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            super.setMarkedText(markedText, selectedRange: selectedRange)
            onComposingChange?(markedTextRange != nil)
            onLayoutNeedsUpdate?()
        }

        override func unmarkText() {
            super.unmarkText()
            onComposingChange?(markedTextRange != nil)
            onLayoutNeedsUpdate?()
        }

        override var keyCommands: [UIKeyCommand]? {
            let base = super.keyCommands ?? []
            let shiftEnter = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(insertHardwareNewline))
            let optEnter = UIKeyCommand(input: "\r", modifierFlags: .alternate, action: #selector(insertHardwareNewline))
            shiftEnter.wantsPriorityOverSystemBehavior = true
            optEnter.wantsPriorityOverSystemBehavior = true
            return base + [shiftEnter, optEnter]
        }

        @objc private func insertHardwareNewline() {
            hardwareNewlinePending = true
            insertText("\n")
            hardwareNewlinePending = false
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
