import SwiftUI
#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

// 气泡正文：长按（iOS / iPadOS）/ 右键（Mac）＝ 整条全选 ＋ 系统选择菜单 —— 12-16 三次返工，照飞书
// （docs/quote-design.md §12）。
//
// Chris 12-16 12:37：「长按就做成跟飞书一模一样的：Select all，把那条消息的所有内容都选中，然后弹出一个选择的框框……
// 你拖拽那个选择范围的时候，弹出的按钮里引用就消失了，变成复制。」
//
// 做法：正文换成系统文本控件（iOS 只读的 `UITextView`，Mac 只读的 `NSTextView`），字还是同一份 markdown 解析结果
// （`CCChatType.markdownParsed`），粗体 Medium / 行内代码等宽 / 斜体 / 删除线 / 链接一样画（`CCBubbleRichText`）。
//   - iOS：平时 `isSelectable = false`（不跟列表滚动、播放键抢手势；链接由我们自己的点按认）。长按整个气泡 0.35 s
//     ⇒ 打开选择、整条选中（出两个蓝色手柄）、在选区上方弹系统编辑菜单（`UIEditMenuInteraction`）。
//     菜单项看选区（`CCSelectMenuRules`）：整条 ⇒ 引用 · 拷贝 ＋ 系统的查询 / 翻译 / 共享；拖手柄改成一段 ⇒
//     松手后弹的是 `UITextView` 自己的菜单（`textView(_:editMenuForTextIn:suggestedActions:)`），引用不再出现。
//     点别处（整个窗口上挂一个不拦事件的点按）、滚动列表、换房间、另一条被长按 ⇒ 取消选择。
//   - Mac：拖选照旧是系统的。右键：点在已有选区里 ⇒ 保持那段、菜单只有拷贝；否则整条全选、菜单有引用。
//     气泡边距上的右键也转给文本控件（`CCRightClickMenu` 的 forward）。
//
// 为什么不弹 `UITextView` 自己的选区菜单：没有公开 API 能在代码里设好 `selectedRange` 后让它弹
// （`UIMenuController.showMenu` iOS 16 起废弃），Apple 的替代就是自己挂一个 `UIEditMenuInteraction` 去 present。

// MARK: - 样式 → 富文本

/// 气泡正文的样子。`markdown == false` 的（自己打的字）按原文画，不解析 `**`。
/// `code == true`：代码块框里的那段（`CCCodeBlockView`）—— 等宽字、按原文画、不解析 markdown。
struct CCBubbleTextStyle: Equatable {
    var size: CGFloat
    var lineSpacing: CGFloat
    var color: Color
    var markdown: Bool
    var code: Bool = false

    /// 同一个气泡里代码块用的样子：字号小一号（等宽字同字号看着比正文大，约 0.875 倍跟正文观感齐平），
    /// 行距比正文紧（代码按行读，正文那种 1.57 倍行高太散）。
    var codeStyle: CCBubbleTextStyle {
        let s = (size * 0.875).rounded()
        return CCBubbleTextStyle(size: s, lineSpacing: (s * 0.3).rounded(), color: color, markdown: false, code: true)
    }
}

#if os(iOS) || os(macOS)
    #if os(iOS)
        typealias CCPlatformFont = UIFont
        typealias CCPlatformColor = UIColor
    #else
        typealias CCPlatformFont = NSFont
        typealias CCPlatformColor = NSColor
    #endif

    /// 把气泡文字做成 `NSAttributedString`（给 `UITextView` / `NSTextView`）。跟 SwiftUI 版 `CCChatType.markdown`
    /// 读的是同一份解析结果，只把 SwiftUI 的字体换成平台字体：粗体 `boldWeight`（Medium）、行内代码等宽、斜体、删除线、链接。
    ///
    /// 代码块（2026-12-19）：气泡本身已经按围栏切段（`CCBubbleText` → 文字段 / `CCCodeBlockView`），
    /// 到这里的一般是切好的一段。`style.code` ⇒ 整段等宽原文。还带着围栏进来的（第 0 步原型 `Spike/` 直接拿它量高）：
    /// 文字段走行内解析、代码段等宽原文、围栏去掉，段与段之间一个换行 —— 只为量出来的高度跟真画的大致对得上。
    @MainActor
    enum CCBubbleRichText {
        static func make(_ text: String, style: CCBubbleTextStyle) -> NSAttributedString {
            let para = NSMutableParagraphStyle()
            para.lineSpacing = style.lineSpacing
            para.lineBreakMode = .byWordWrapping
            let base: [NSAttributedString.Key: Any] = [
                .font: font(size: style.size, strong: false, italic: false, code: style.code),
                .foregroundColor: CCPlatformColor(style.color),
                .paragraphStyle: para,
            ]
            guard style.markdown, !style.code else { return NSAttributedString(string: text, attributes: base) }
            let blocks = CCMarkdownBlocks.split(text)
            guard blocks.count == 1, case let .text(only) = blocks[0] else {
                let out = NSMutableAttributedString()
                let codeStyle = style.codeStyle
                for (i, b) in blocks.enumerated() {
                    if i > 0 { out.append(NSAttributedString(string: "\n", attributes: base)) }
                    switch b {
                    case let .text(t): out.append(inline(t, style: style, base: base))
                    case let .code(c): out.append(make(c.code, style: codeStyle))
                    case let .table(t):
                        let lines = ([t.headers] + t.rows).map { $0.joined(separator: " | ") }.joined(separator: "\n")
                        out.append(inline(lines, style: style, base: base))
                    }
                }
                return out
            }
            return inline(only, style: style, base: base)
        }

        /// 行内 markdown（同 `CCChatType.markdownParsed`）→ 平台字体。
        private static func inline(_ text: String, style: CCBubbleTextStyle,
                                   base: [NSAttributedString.Key: Any]) -> NSAttributedString {
            let a = CCChatType.markdownParsed(text)
            let out = NSMutableAttributedString()
            for run in a.runs {
                var attrs = base
                let intent = run.inlinePresentationIntent ?? []
                attrs[.font] = font(size: style.size, strong: intent.contains(.stronglyEmphasized),
                                    italic: intent.contains(.emphasized), code: intent.contains(.code))
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link { attrs[.link] = link }
                out.append(NSAttributedString(string: String(a[run.range].characters), attributes: attrs))
            }
            return out
        }

        static func font(size: CGFloat, strong: Bool, italic: Bool, code: Bool) -> CCPlatformFont {
            let weight: CCPlatformFont.Weight = strong ? .medium : .regular   // 同 `CCChatType.boldWeight`
            if code { return .monospacedSystemFont(ofSize: size, weight: weight) }
            let f = CCPlatformFont.systemFont(ofSize: size, weight: weight)
            guard italic else { return f }
            #if os(iOS)
                guard let d = f.fontDescriptor.withSymbolicTraits(.traitItalic) else { return f }
                return UIFont(descriptor: d, size: size)
            #else
                return NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(.italic), size: size) ?? f
            #endif
        }
    }

    /// 量字：一套离屏的 TextKit 1（跟文本控件同一套排版：无内边距、无行首留白），算给定宽度下要多宽多高。
    /// 宽度取用到的最宽一行（短消息气泡跟着字收窄，跟原来 SwiftUI `Text` 一样）；提议宽 0（探最窄）不排版，
    /// 由理想尺寸推（`CCTextFitRules.minimumSize`）；
    /// 高度到最后一行字的底，不算最后一行下面那截行距（SwiftUI `lineSpacing` 也只加在行与行之间）。
    ///
    /// 全 app 一个（`shared`）、结果按「原文 ＋ 样式 ＋ 提议」缓存 —— 12-16 晚之前每个气泡一套、缓存跟着气泡走，
    /// 进出房间 / LazyVStack 回收再建就全部重排，且探最窄真按 1pt 排（每个字一行），切回聊天页主线程卡住、
    /// 整块黑着出不来（Chris 18:29）。见 `CCTextFitRules` 里 12-16 晚那段。
    @MainActor
    final class CCTextMeasurer {
        static let shared = CCTextMeasurer()

        private let storage = NSTextStorage()
        private let layout = NSLayoutManager()
        private let container = NSTextContainer(size: .zero)
        /// storage 里现在装的是哪段字。
        private var loaded: CCTextFitRules.TextKey?
        private var cache = CCTextFitRules.SizeCache<CGSize>()
        /// 缓存未命中、真去排版的次数（铁律三 S11 的「重新量」口径；测试读，生产不用）。
        private(set) var misses = 0

        private init() {
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
        }

        /// `width` 就是 SwiftUI 的提议宽（nil 传进来之前已换成 ∞）。怎么解读提议见 `CCTextFitRules`。
        /// `attributed` 只在缓存没中、真要排版时才调（富文本要解析 markdown，也不便宜）。
        func size(text: String, style: CCBubbleTextStyle, width: CGFloat,
                  attributed: () -> NSAttributedString) -> CGSize {
            let key = CCTextFitRules.TextKey(text: text, fontSize: Double(style.size),
                                             lineSpacing: Double(style.lineSpacing), markdown: style.markdown,
                                             code: style.code)
            let probe = CCTextFitRules.probe(Double(width))
            if let hit = cache.get(key, probe) { return hit }
            // 同一段字在更宽的提议下量过、用到的宽不超过这次的提议：折法一样，直接复用（不算未命中）
            if case let .width(p) = probe {
                for (q, v) in cache.entries(key) {
                    if case let .width(w) = q, CCTextFitRules.reusable(proposed: p, measuredAt: w, used: Double(v.width)) {
                        cache.set(key, probe, v)
                        return v
                    }
                }
            }
            let out: CGSize
            if probe == .minimum {
                let nat = size(text: text, style: style, width: .infinity, attributed: attributed)
                let m = CCTextFitRules.minimumSize(naturalWidth: Double(nat.width), naturalHeight: Double(nat.height),
                                                   fontSize: Double(style.size))
                out = CGSize(width: CGFloat(m.width), height: CGFloat(m.height))
            } else {
                misses += 1
                if loaded != key {
                    storage.setAttributedString(attributed())
                    loaded = key
                }
                container.size = CGSize(width: CGFloat(CCTextFitRules.layoutWidth(probe)), height: 1_000_000)
                layout.ensureLayout(for: container)
                let used = layout.usedRect(for: container)
                var h = used.height
                let glyphs = layout.numberOfGlyphs
                if glyphs > 0 {
                    h = layout.lineFragmentUsedRect(forGlyphAt: glyphs - 1, effectiveRange: nil).maxY
                    if layout.extraLineFragmentTextContainer != nil { h = max(h, layout.extraLineFragmentUsedRect.maxY) }
                }
                out = CGSize(width: CGFloat(CCTextFitRules.reportedWidth(probe, used: Double(used.width))),
                             height: ceil(max(h, 1)))
            }
            cache.set(key, probe, out)
            return out
        }
    }

    // MARK: - 同一时间只有一条被选中

    @MainActor
    protocol CCBubbleSelectable: AnyObject {
        func selectAll()
        func clearSelection()
    }

    /// 全 app 同一时间只留一条选区：另一条被长按、列表滚动、换房间都清掉当前这条。
    @MainActor
    enum CCBubbleSelection {
        private(set) static weak var active: (any CCBubbleSelectable)?

        static func claim(_ s: any CCBubbleSelectable) {
            if let a = active, a !== s { a.clearSelection() }
            active = s
        }

        static func release(_ s: any CCBubbleSelectable) {
            if active === s { active = nil }
        }

        static func clearActive() {
            active?.clearSelection()
        }
    }

    /// 气泡（含边距、播放键那一排）和里面的正文之间的线：长按 / 右键落在边距上也全选正文。
    @MainActor
    final class CCBubbleSelectBox {
        weak var target: (any CCBubbleSelectable)?
        /// 气泡在聊天区里的位置：「表情回应」的横排浮条锚在它上面（§13.6，复用长按卡片那套摆放）。
        let anchor = CCMenuAnchorBox()
        #if os(macOS)
            weak var textView: NSTextView?
        #endif
    }

    extension EnvironmentValues {
        @Entry var ccBubbleSelectBox: CCBubbleSelectBox? = nil
    }
#endif
