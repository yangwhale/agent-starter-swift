import SwiftUI
#if os(iOS) || os(macOS)
    import QuickLook
#endif
#if os(macOS)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

// App「引用」第一期的界面件（2026-12-15，Chris 23:25 拍板，设计稿 docs/quote-design.md）：
//
//   CCQuoteBar          输入框上挂着的引用条（iPhone / iPad 在输入行下面，Mac 在输入框里、文字上方 —— 拍板第 2 条）
//   CCQuoteBlock        气泡下面那块灰色引用（点了跳回原消息；引的是文件 / 图片就直接打开，长按「定位到原消息」—— 拍板第 6 条）
//   CCQuoteMissingSheet 原消息不在本机记录里（本地只留 200 行）时弹的小页（§4.3）
//   CCMenuAction        长按 / 右键浮层里的一项（动作表 `CCMenuAction.message`：引用 · 拷贝）
//   CCRightClickMenu    Mac 上只接右键的透明层：在鼠标处弹浮层 / 转给文字气泡的文本控件（聊天页以外退回 NSMenu）
//   浮层本身（`ccMessageMenu` / `CCMessageMenuOverlay`）在 CCMessageMenu.swift（12-16 二次返工，§11）。
//   12-16 三次返工（§12）起**文字气泡不再用浮层**：长按 / 右键 ＝ 整条全选 ＋ 系统选择菜单（`CCBubbleText.swift`），
//   浮层只留给语音气泡和气泡下的引用块；「选择文字」页删掉（选字直接在气泡里）
//
// 规则（生成、截断、显示的字、跳回去找谁）全在 `CCQuoteRules`（离线测过），这里只画。

extension EnvironmentValues {
    /// 附件气泡长按 / 右键菜单里的「引用」（`CCAttachMenu` 读它）。由 `ChatView.attachLine` 按那一行的段 id 和左右注入。
    /// nil ＝ 这里不能引用（附件查看页、sidebar 等），菜单里不出这一项。
    @Entry var ccQuoteAttachment: ((CCAttachMeta) -> Void)? = nil
}

/// 「原消息不在本机」小页要的东西。
struct CCQuoteSheetItem: Identifiable {
    let id = UUID()
    let quote: CCQuoteRef
}

// MARK: - 菜单动作（12-16 二次返工：一份动作表，iOS / Mac 都画进同一张自绘浮层卡片）

/// 消息浮层里的一项。`row == false` 画成卡片中间那一行大方块按钮，`true` 画成下面的列表项（照飞书）。
/// 聊天页以外退回系统菜单时画成 `Button` / `NSMenuItem`。
struct CCMenuAction: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var row = false
    let run: () -> Void

    /// 引用 · 拷贝（照飞书那一行大按钮：「回复」打头、「复制」在后；哪一项是 nil 就不出那一项）。
    /// 「选择文字」12-16 三次返工删掉：文字气泡长按就是全选，语音 / 引用块不需要。
    static func message(copy: String?, quote: (() -> Void)?) -> [CCMenuAction] {
        var out: [CCMenuAction] = []
        if let quote { out.append(.init(id: "quote", title: "引用", symbol: "quote.opening", run: quote)) }
        if let copy { out.append(.init(id: "copy", title: CCCopyRules.menuTitle, symbol: "doc.on.doc") { CCStepsLook.copy(copy) }) }
        return out
    }
}

struct CCMenuButtons: View {
    let actions: [CCMenuAction]
    var body: some View {
        ForEach(actions) { a in
            Button(action: a.run) {
                Label { Text(verbatim: a.title) } icon: { Image(systemName: a.symbol) }
            }
        }
    }
}

#if os(macOS)
    /// 只接右键的透明层（Mac）：`hitTest` 只在右键 / Control-点按时认领，其余事件（左键、拖选、悬停）返回 nil
    /// 穿透给下面可选中的文字。拖选后的 ⌘C 照旧走系统（拷的是选中那段）。
    ///
    /// 12-16 二次返工：右键交给 `present`（传回鼠标在这个气泡里的位置，左上角为原点），由聊天页在鼠标处弹
    /// 自绘浮层，跟 iPad 长按同一张卡片。`present` 为 nil（聊天页以外）才退回 `CCMenuAction` 做成的 `NSMenu`。
    struct CCRightClickMenu: NSViewRepresentable {
        let actions: [CCMenuAction]
        var present: ((CGPoint) -> Void)? = nil
        /// 12-16 三次返工：文字气泡边距上的右键原样转给气泡里的文本控件（由它全选并弹菜单，见 `CCBubbleText`）。
        var forward: ((NSEvent) -> Void)? = nil

        func makeNSView(context: Context) -> CatcherView {
            let v = CatcherView()
            v.actions = actions
            v.present = present
            v.forward = forward
            return v
        }

        func updateNSView(_ nsView: CatcherView, context: Context) {
            nsView.actions = actions
            nsView.present = present
            nsView.forward = forward
        }

        final class CatcherView: NSView {
            var actions: [CCMenuAction] = []
            var present: ((CGPoint) -> Void)?
            var forward: ((NSEvent) -> Void)?
            /// NSMenuItem 只弱引用 target，这里把它们留住到下一次弹菜单。
            private var targets: [Target] = []

            /// 左上角为原点，跟 SwiftUI 的坐标一致（传给 `present` 的点直接加上气泡的 minX / minY）。
            override var isFlipped: Bool { true }

            override func hitTest(_ point: NSPoint) -> NSView? {
                guard let e = NSApp.currentEvent else { return nil }
                switch e.type {
                case .rightMouseDown, .rightMouseUp:
                    return super.hitTest(point)
                case .leftMouseDown where e.modifierFlags.contains(.control):
                    return super.hitTest(point)
                default:
                    return nil
                }
            }

            override func menu(for event: NSEvent) -> NSMenu? {
                guard present == nil, forward == nil else { return nil }   // 聊天页里走浮层 / 转给文本控件，不弹这份菜单
                let menu = NSMenu()
                targets = actions.map { Target($0.run) }
                for (i, a) in actions.enumerated() {
                    let item = NSMenuItem(title: a.title, action: #selector(Target.fire), keyEquivalent: "")
                    item.target = targets[i]
                    item.image = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)
                    menu.addItem(item)
                }
                return menu
            }

            override func rightMouseDown(with event: NSEvent) {
                if let forward {
                    forward(event)
                } else if let present {
                    present(convert(event.locationInWindow, from: nil))
                } else {
                    super.rightMouseDown(with: event)   // 默认实现走 menu(for:) 弹 NSMenu
                }
            }

            override func mouseDown(with event: NSEvent) {
                // 只有 Control-点按会走到这里（hitTest 过滤过）：当右键处理。
                if let forward {
                    forward(event)
                } else if let present {
                    present(convert(event.locationInWindow, from: nil))
                } else if let m = menu(for: event) {
                    NSMenu.popUpContextMenu(m, with: event, for: self)
                }
            }

            final class Target: NSObject {
                let run: () -> Void
                init(_ run: @escaping () -> Void) { self.run = run }
                @objc func fire() { run() }
            }
        }
    }
#endif

// MARK: - 引用条

/// 输入框旁挂着的那条（12-16 返工，照微信）：**一行高**的灰底圆角条，「谁：内容」单行、末尾省略号，右边 ✕。
/// 图片带一个小缩略图。点字跳到原消息。`slot.quote` 为 nil 时不占地方。
///
/// 12-16 之前左边有一根 `RoundedRectangle` 竖线，只设了宽度 —— Shape 在高度上「给多少要多少」，
/// iPad 上输入栏被提议了很高的高度，竖线把整条撑成占屏三分之一的灰块（Chris 实拍）。
/// 现在去掉竖线（微信的引用条也没有），并且整条 `fixedSize(vertical)`：高度只由那一行字决定。
struct CCQuoteBar: View {
    let slot: CCRoomSlot
    /// Mac：画在输入框里（文字区上方），四周不再加外边距；手机：输入行下面单独一条。
    var inComposer = false
    /// 引用条最宽多少（约为 iPad 横屏聊天区的一半；手机屏本来就窄，等于不限）。
    static let maxWidth: CGFloat = 400

    var body: some View {
        if let q = slot.quote {
            HStack(spacing: 6) {
                Button {
                    slot.quoteJump = q
                } label: {
                    HStack(spacing: 6) {
                        CCQuoteThumb(slot: slot, quote: q, side: inComposer ? 18 : 20)
                        Text(verbatim: CCQuoteRules.preview(q))
                            .font(.system(size: inComposer ? 12 : 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "引用 \(CCQuoteRules.preview(q))"))
                .accessibilityHint(Text(verbatim: "跳到原消息"))
                Button {
                    slot.quote = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: inComposer ? 13 : 15))
                        .foregroundStyle(.tertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "取消引用"))
                #if os(macOS)
                    .help(Text(verbatim: "取消引用（输入框空着时按 Esc）"))
                #endif
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.vertical, inComposer ? 2 : 4)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.gray.opacity(0.12)))
            .fixedSize(horizontal: false, vertical: true)
            // 12-16 13:04 Chris：「太长了，反正也看不全，现在长度的一半就够，不用顶到头」——
            // 条按内容收窄、最宽 `Self.maxWidth`，靠左；能认出引的是哪一句就行。
            .frame(maxWidth: Self.maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inComposer ? 0 : 10)
            .padding(.bottom, inComposer ? 4 : 8)
            .transition(.opacity)
        }
    }
}

/// 引用里的图片缩略图（本地有缓存才画，没有就不画 —— 不为一个 32pt 的小图去服务端取）。
private struct CCQuoteThumb: View {
    let slot: CCRoomSlot
    let quote: CCQuoteRef
    let side: CGFloat

    var body: some View {
        if quote.kind == "image", let a = quote.att, !a.id.isEmpty,
           let u = CCFileStore.shared.thumbURL(room: slot.name, id: a.id),
           let img = CCFileStore.shared.image(at: u) {
            Image(ccPlatform: img)
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
    }
}

// MARK: - 气泡下的引用块

/// 气泡下面单独一块（R12，照微信；12-16 返工收紧）：灰底小块、**最多两行**、末尾省略号，
/// 字号比正文小 3 号（不小于 11）、次要色，宽度封顶 `blockMax`（不随气泡上限铺满宽屏），跟气泡同侧对齐。
/// 点：文字 / 语音 → 跳回原消息并闪一下；文件 / 图片 → 直接打开（Mac / iPad 开在 sidebar tab，iPhone 用 Quick Look）。
/// 长按 / 右键：文件 / 图片有「定位到原消息」；文字有「拷贝」。引用块里的字不能选。
struct CCQuoteBlock: View {
    let slot: CCRoomSlot
    let quote: CCQuoteRef
    let textSize: CGFloat
    let maxWidth: CGFloat
    @Environment(\.ccOpenAttachment) private var openAttachment
    #if os(iOS) || os(macOS)
        @State private var preview: CCQuickLookItem?
    #endif

    /// 引用块最宽多少（微信的引用块明显比长气泡窄，只是个提示，不是正文）。
    static let blockMax: CGFloat = 320

    var body: some View {
        CCMaxWidth(max: min(maxWidth, Self.blockMax)) {
            Button(action: tap) { label }
                .buttonStyle(.plain)
        }
        .accessibilityLabel(Text(verbatim: "引用 \(CCQuoteRules.preview(quote))"))
        .accessibilityHint(Text(verbatim: quote.isAttachment ? "打开文件" : "跳到原消息"))
        // 长按 / 右键：同一张浮层卡片（12-16 二次返工）。文字有「拷贝」大按钮；「定位到原消息」放列表项。
        .ccMessageMenu(menuActions)
        #if os(iOS) || os(macOS)
        .ccQuickLookPreview($preview)
        #endif
    }

    private var menuActions: [CCMenuAction] {
        var out = CCMenuAction.message(copy: quote.isAttachment ? nil : quote.text, quote: nil)
        out.append(.init(id: "locate", title: "定位到原消息", symbol: "arrow.uturn.backward", row: true) { slot.quoteJump = quote })
        return out
    }

    private var label: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(verbatim: CCQuoteRules.preview(quote))
                .font(.system(size: max(11, textSize - 3)))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            CCQuoteThumb(slot: slot, quote: quote, side: 28)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.gray.opacity(0.13)))
        .contentShape(Rectangle())
    }

    private func tap() {
        guard quote.isAttachment, let a = quote.att, CCAttachMeta.validID(a.id) else {
            slot.quoteJump = quote
            return
        }
        CCQuoteOpen.open(slot: slot, att: a, openAttachment: openAttachment) { url in
            if let url {
                #if os(iOS) || os(macOS)
                    preview = CCQuickLookItem(url: url, name: a.name.isEmpty ? url.lastPathComponent : a.name)
                #endif
            } else {
                slot.quoteJump = quote   // 取不到（过期）：退回定位 / 小页
            }
        }
    }
}

/// 打开引用里的文件 / 图片：sidebar 能接就交给它（Mac / iPad），否则本地有就用、没有去服务端取（`cc.file.get`，30 天内都在）。
@MainActor
enum CCQuoteOpen {
    static func meta(_ a: CCQuoteRef.Att) -> CCAttachMeta {
        CCAttachMeta(id: a.id, kind: a.kind, name: a.name.isEmpty ? a.id : a.name, mime: "", size: 0)
    }

    static func open(slot: CCRoomSlot, att a: CCQuoteRef.Att, openAttachment: ((CCAttachMeta) -> Bool)?,
                     show: @escaping (URL?) -> Void) {
        let m = meta(a)
        if let openAttachment, openAttachment(m) { return }
        let store = CCFileStore.shared
        if let u = slot.attach.localFile(a.id) ?? store.fullURL(room: slot.name, id: a.id) {
            store.touch(u)
            show(u)
            return
        }
        Task { show(await store.fetch(slot, id: a.id, variant: .full, sizeHint: 0)) }
    }
}

// MARK: - 原消息不在本机

/// 本地每个房间只留 200 行，引用的那条常常已经不在了（§4.3 第一期）：标题「原消息 · 谁」，下面放引用带着的文字。
/// 文件 / 图片照常能打开（按 att id 去服务端取）。第二期再加「从服务端加载完整原文」（`cc.line.get`）。
struct CCQuoteMissingSheet: View {
    let slot: CCRoomSlot
    let quote: CCQuoteRef
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ccOpenAttachment) private var openAttachment
    #if os(iOS) || os(macOS)
        @State private var preview: CCQuickLookItem?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: "原消息 · \(quote.name.isEmpty ? "引用" : quote.name)")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }
            ScrollView {
                if quote.isAttachment, let a = quote.att {
                    Button {
                        if CCAttachMeta.validID(a.id) {
                            CCQuoteOpen.open(slot: slot, att: a, openAttachment: openAttachment) { url in
                                #if os(iOS) || os(macOS)
                                    preview = url.map { CCQuickLookItem(url: $0, name: a.name.isEmpty ? $0.lastPathComponent : a.name) }
                                #endif
                            }
                        }
                    } label: {
                        Label { Text(verbatim: a.name.isEmpty ? "打开" : a.name) } icon: {
                            Image(systemName: quote.kind == "image" ? "photo" : "doc")
                        }
                    }
                    .disabled(!CCAttachMeta.validID(a.id))
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(verbatim: quote.body)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(verbatim: quote.isPart ? "原消息不在本机记录里，这里是引用时选的那一段。"
                : "原消息不在本机记录里，这里是引用时带过来的文字（可能截过）。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        #if os(macOS)
            .frame(minWidth: 420, idealWidth: 480, minHeight: 260, idealHeight: 360)
        #endif
        #if os(iOS) || os(macOS)
        .ccQuickLookPreview($preview)
        #endif
    }
}
