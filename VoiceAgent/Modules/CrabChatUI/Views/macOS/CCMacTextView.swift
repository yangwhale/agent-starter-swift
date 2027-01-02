#if os(macOS)
    import AppKit
#endif
import SwiftUI

#if os(macOS)

/// 把一块剪贴板 / 拖放板交给附件托盘。判断规则是纯函数 `CCAttachRules.pasteAction(types:fileURLCount:text:)`
/// （有测试）；这里只管从 AppKit 读出类型、文件地址、文字和图片字节。
enum CCMacPasteboardIntake {
    static func fileURLs(_ pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static func action(_ pb: NSPasteboard) -> CCAttachRules.PasteAction {
        let types = (pb.types ?? []).map(\.rawValue)
        return CCAttachRules.pasteAction(types: types, fileURLCount: fileURLs(pb).count,
                                         text: pb.string(forType: .string))
    }

    /// 进了托盘返回 true；剪贴板里是文字（或读不出图）返回 false，调用方照常粘字。
    /// 数量、大小上限和超限提示都在 `CCAttachSender` 里（跟回形针、相册同一条路）。
    static func take(_ pb: NSPasteboard, into sender: CCAttachSender, prefix: String) -> Bool {
        switch action(pb) {
        case .files:
            let urls = fileURLs(pb)
            guard !urls.isEmpty else { return false }
            sender.addFiles(urls)
            return true
        case .image:
            let types = (pb.types ?? []).map(\.rawValue)
            guard let t = CCAttachRules.preferredImageType(types),
                  let data = pb.data(forType: NSPasteboard.PasteboardType(t)) else { return false }
            sender.addImages([data], prefix: prefix)
            return true
        case .text:
            return false
        }
    }
}

/// 多行文本框（AppKit `NSTextView`）。回车 → `onSubmit`；Shift+回车 → 换行；输入法拼字时的回车归输入法。
/// 拼字状态要单独报出来：输入法的 marked text 不触发 `textDidChange`，外面的 `text` 拼字期间一直是空的。
final class CCComposingTextView: NSTextView {
    var onComposingChange: ((Bool) -> Void)?
    /// ⌘V 先问这里：返回 true ＝ 剪贴板里是图片 / 文件、已经进了附件托盘，不再按文字粘。
    var onPaste: ((NSPasteboard) -> Bool)?
    /// 文件 / 图片拖到输入框上松手：进托盘（返回 true ＝ 收下了）。
    var onDrop: ((NSPasteboard) -> Bool)?
    /// 拖着文件 / 图片进出输入框：让聊天区那层「松开添加」亮 / 灭。
    var onDropTargeted: ((Bool) -> Void)?
    /// 这一趟拖放是附件（文件 / 图片），由我们收；false ＝ 拖来一段字，交给 NSTextView 照常插。
    private var attachDrag = false
    /// 刚收下的附件拖放：`concludeDragOperation` 别再让 NSTextView 收尾（它会去插字）。
    private var attachConcluded = false

    // MARK: ⌘V
    //
    // 第一版只重写了 `paste(_:)`，截图后 ⌘V 照样没反应：**Edit ▸ Paste 菜单项先过 NSTextView 的验证**，
    // 纯文本框（`isRichText = false`、`importsGraphics = false`）只认文字类剪贴板，
    // 剪贴板里只有 PNG / TIFF 时菜单项是灰的，⌘V 直接「嘟」一声、`paste(_:)` 根本不被调用。
    // 所以剪贴板里有图片 / 文件地址时要先把菜单点亮（规则 `CCAttachRules.pasteEnabled`）。

    private static func attachablePasteboard() -> Bool {
        let types = (NSPasteboard.general.types ?? []).map(\.rawValue)
        return CCAttachRules.pasteEnabled(types: types, hasFileURL: types.contains(NSPasteboard.PasteboardType.fileURL.rawValue))
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)), isEditable, onPaste != nil, Self.attachablePasteboard() { return true }
        return super.validateMenuItem(menuItem)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable, onPaste != nil, Self.attachablePasteboard() { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        if let onPaste, onPaste(NSPasteboard.general) { return }
        super.paste(sender)
    }

    // ⌥⇧⌘V「粘贴并匹配样式」走的是另一个动作，剪贴板里是图 / 文件时同样进托盘。
    override func pasteAsPlainText(_ sender: Any?) {
        if let onPaste, onPaste(NSPasteboard.general) { return }
        super.pasteAsPlainText(sender)
    }

    // MARK: 拖放
    //
    // NSTextView 自己就是拖放目标：Finder 拖来的文件它会把**路径当文字插进来**，
    // 而且它在最里层，外面 SwiftUI 的 `.onDrop`（聊天区）在输入框上方收不到。
    // 所以输入框自己接：文件 / 图片 → 托盘（高亮交给聊天区那层），一段字 → 照常插字。

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        var types = super.acceptableDragTypes
        let extra = [NSPasteboard.PasteboardType.fileURL] + CCAttachRules.pasteImageTypes.map { NSPasteboard.PasteboardType($0) }
        for t in extra where !types.contains(t) {
            types.append(t)
        }
        return types
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attachDrag = onDrop != nil && CCMacPasteboardIntake.action(sender.draggingPasteboard) != .text
        if attachDrag {
            onDropTargeted?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attachDrag ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if attachDrag {
            attachDrag = false
            onDropTargeted?(false)
            return
        }
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attachDrag ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard attachDrag else { return super.performDragOperation(sender) }
        attachDrag = false
        attachConcluded = true
        onDropTargeted?(false)
        return onDrop?(sender.draggingPasteboard) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if attachConcluded {
            attachConcluded = false
            return
        }
        super.concludeDragOperation(sender)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncTextContainerWidth()
    }

    override func layout() {
        super.layout()
        syncTextContainerWidth()
    }

    func syncTextContainerWidth() {
        guard let tc = textContainer, bounds.width >= 1 else { return }
        let targetW = max(1, bounds.width - textContainerInset.width * 2)
        if abs(tc.containerSize.width - targetW) > 0.5 {
            tc.containerSize = NSSize(width: targetW, height: CGFloat.greatestFiniteMagnitude)
            layoutManager?.ensureLayout(for: tc)
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onComposingChange?(hasMarkedText())
    }

    override func unmarkText() {
        super.unmarkText()
        onComposingChange?(hasMarkedText())
    }
}

enum CCMacComposerKey {
    case moveUp, moveDown, confirm, cancel
}

struct CCMacTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var composing: Bool
    let emojiTarget: CCEmojiTarget
    var fontSize: CGFloat
    var pendingCursor: Binding<Int?> = .constant(nil)
    var onSelectionChange: ((Int) -> Void)? = nil
    var onKeyCommand: ((CCMacComposerKey) -> Bool)? = nil
    /// ⌘V 先给它（附件托盘），返回 false 才照常粘文字。
    var onPaste: ((NSPasteboard) -> Bool)? = nil
    /// 文件 / 图片拖到输入框上松手（附件托盘）。
    var onDrop: ((NSPasteboard) -> Bool)? = nil
    /// 附件拖进 / 拖出输入框（聊天区「松开添加」那层）。
    var onDropTargeted: ((Bool) -> Void)? = nil
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // 自己搭 scrollView + 子类文本框（`scrollableTextView()` 只给原生 NSTextView，拿不到拼字回调）。
        let tv = CCComposingTextView(frame: .zero)
        emojiTarget.editor = tv
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        do {
            let coordinator = context.coordinator
            tv.onComposingChange = { [weak coordinator] on in
                guard let coordinator, coordinator.parent.composing != on else { return }
                coordinator.parent.composing = on
            }
            tv.onPaste = { [weak coordinator] pb in coordinator?.parent.onPaste?(pb) ?? false }
            tv.onDrop = { [weak coordinator] pb in coordinator?.parent.onDrop?(pb) ?? false }
            tv.onDropTargeted = { [weak coordinator] on in coordinator?.parent.onDropTargeted?(on) }
            tv.delegate = context.coordinator
            tv.drawsBackground = false
            tv.isRichText = false
            tv.importsGraphics = false
            tv.allowsUndo = true
            tv.isAutomaticQuoteSubstitutionEnabled = false
            tv.isAutomaticDashSubstitutionEnabled = false
            tv.font = NSFont.systemFont(ofSize: fontSize)
            tv.textColor = NSColor.labelColor
            tv.textContainerInset = NSSize(width: 0, height: 2)
            tv.string = text
            // 子类加了文件 / 图片拖放类型（`acceptableDragTypes`），按新列表重新登记一次。
            tv.updateDragTypeRegistration()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? CCComposingTextView else { return }
        // 窗口/切房后同步 NSTextView 宽度与 textContainer 宽，防止初始 frame=.zero 导致窄列折行。
        let contentW = scroll.contentSize.width
        if contentW >= 1, abs(tv.frame.width - contentW) > 0.5 {
            tv.frame.size.width = contentW
            tv.syncTextContainerWidth()
        }
        // 外面清空了（发出去了）或切房恢复草稿时写回；输入法拼字中不碰，免得把拼音打断。
        if tv.string != text, !tv.hasMarkedText() {
            tv.string = text
            tv.syncTextContainerWidth()
        }
        if let pos = pendingCursor.wrappedValue, !tv.hasMarkedText() {
            let clamped = max(0, min(pos, tv.string.utf16.count))
            tv.setSelectedRange(NSRange(location: clamped, length: 0))
            let binding = pendingCursor
            DispatchQueue.main.async { binding.wrappedValue = nil }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CCMacTextView

        init(_ parent: CCMacTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            if !tv.hasMarkedText() {
                parent.onSelectionChange?(tv.selectedRange().location)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView,
                  !tv.hasMarkedText(),
                  let cb = parent.onSelectionChange else { return }
            let loc = tv.selectedRange().location
            DispatchQueue.main.async { cb(loc) }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                return parent.onKeyCommand?(.moveUp) ?? false
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                return parent.onKeyCommand?(.moveDown) ?? false
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                return parent.onKeyCommand?(.cancel) ?? false
            }
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            if parent.onKeyCommand?(.confirm) == true { return true }
            parent.onSubmit()
            return true
        }
    }
}

#endif
