import SwiftUI

/// 聊天界面的字：字号、字重、行高、字色、气泡内边距 —— **全在这一处，以后再调只改这里。**
///
/// ## 为什么照飞书（2026-12-15）
///
/// Chris 拿我们的 Mac App 和飞书 Mac 客户端看同一个 Jarvis 会话截图并排比：
/// 「它不管是形状还是大小，就总是有那么细微的差别，让人觉得你的字体就那么土。」
///
/// 逐项量下来（2x 截图 ÷2 换 pt；中文字宽＝1 em 最准），**字号和字体本身其实一样**：
/// 正文都是 14pt、中文都是苹方、西文都是 SF Pro（「Tommy」两边宽 92 / 91 px，字形一致）、字距都是系统默认。
/// 差在四处，按显眼程度：
///
/// 1. **粗体太粗**：我们 markdown 的 `**粗**` 走系统 bold（苹方 Semibold），飞书 Mac 只用 Medium ——
///    官方字体规范原话「飞书在 Mac 里只出现 Regular 和 Medium 两种字重，大标题才用 Semibold」。
///    截图上同字号的粗体，我们的墨量比飞书多一截，一眼就黑一块。
/// 2. **字色纯黑**：我们 #1A1A1A（取色 #181819），飞书 #1F2329（官方色板「一级正文」，取色 #202224）——
///    带一点蓝的深灰，没那么「硬」。次要字飞书 #8F959E（官方「次要信息」，时间取色 #939498）。
/// 3. **行距紧**：我们 14pt 行高 20pt（截图行距 40px），飞书 22pt（官方「正文 14 / 行高 22」，截图 45px）。
/// 4. **标题小**：聊天页标题我们 14 Medium，飞书 16 Medium（官方「四级标题 16/24 Medium，用于群名称」，
///    截图「Jarvis」宽 89px vs 我们 77px，77×16/14＝88）。列表时间我们 11，飞书 12（官方「正文辅助 12/20」）。
///
/// 还剩一处**没对齐、也对不齐**：同一个字、同字号、同字重，飞书的笔画比我们细约 18%
/// （截图里「文字」「的」两个字的墨量比 0.21 : 0.25、0.25 : 0.30）。飞书是网页内核，
/// 很可能关掉了 macOS 的字体平滑（CSS `-webkit-font-smoothing: antialiased`）；
/// 原生 SwiftUI 的 `Text` 没有对应开关。改字色（第 2 条）能让它看着轻一些，但笔画本身不会变细。
///
/// 来源：飞书开放平台「设计规范 › 字体」「设计规范 › 色彩」「消息卡片设计规范」（2025-02-17 版），
/// 量法和逐项数值见本次提交说明。
///
/// ## Mac 和 iOS 分开
///
/// 飞书自己就是两套：PC 正文 14/22，移动端会话内文 16/24、Feed 人名 17/26、Feed 辅助 14/22、小辅助 12/20。
/// iOS 这边的值本来就跟飞书移动端对得上（16 / 17 / 14 / 12），只改字色、行高和粗体。
/// **iOS 的字号要跟系统「字体大小」走**（动态字体）：这里给的是默认档（Large）下的基准值，
/// 调用处用 `@ScaledMetric(relativeTo:)` 放大缩小，行高按同一个比例跟着长（`lineSpacing(for:)`）。
/// Mac 没有动态字体，`@ScaledMetric` 在 Mac 上恒等于基准值。
nonisolated enum CCChatType {
    // MARK: - 行高

    /// 系统字体的「自然行高 ÷ 字号」。SwiftUI 的 `lineSpacing` 是在自然行高**之上**再加的量，
    /// 要拿到目标行高就得先知道自然行高。14pt 实测 17pt（2026-12-12 量：34px@2x；本次截图里
    /// 「14pt ＋ lineSpacing 3」量出行距 40px＝20pt，倒推也是 17）→ 17 ÷ 14 ≈ 1.2。
    static let naturalLineRatio: CGFloat = 1.2

    /// 字号 `size` 下要达到正文行高（`bodyLineRatio` 倍字号），`lineSpacing` 该加多少。
    static func lineSpacing(for size: CGFloat) -> CGFloat {
        max(0, size * (bodyLineRatio - naturalLineRatio))
    }

    // MARK: - 正文（气泡）

    #if os(macOS)
        /// 飞书 PC「正文：字号 14，行高 22，Regular」（官方）。截图中文字宽 28px ＝ 14pt（量出）。
        static let bodySize: CGFloat = 14
        /// 22 ÷ 14。
        static let bodyLineRatio: CGFloat = 22.0 / 14.0
    #else
        /// 飞书移动端「正文：字号 16，行高 24，Regular，用于会话内文」（官方）。原来就是 16。
        static let bodySize: CGFloat = 16
        /// 24 ÷ 16。
        static let bodyLineRatio: CGFloat = 24.0 / 16.0
    #endif

    /// markdown `**粗体**` 的字重。飞书 Mac 只用 Regular / Medium（官方字体规范）；移动端规范里
    /// 「加粗」那几档也全是 Medium（辅助标题、正文大辅助）。原来是系统 bold → 苹方 Semibold，太黑。
    static let boldWeight: Font.Weight = .medium

    /// 气泡内边距。横向 12 不变（飞书卡片 / 图片气泡都是 12：消息卡片规范「内容与卡片边框 12px」，
    /// 截图图片消息左边距 24px＝12pt）。纵向 8 → 10：行高加大后，CSS 的行高会在首行上方、末行下方各留半个
    /// 行距（(22 − 16.8) ÷ 2 ≈ 2.6），SwiftUI 的 `lineSpacing` 只加在行与行之间，补在内边距上才一样（推导）。
    static let bubblePadH: CGFloat = 12
    static let bubblePadV: CGFloat = 10

    // MARK: - 气泡最大宽度（宽屏左右同一个数，规则见 `CCBubbleWidth`）

    /// 气泡（含内边距）最宽占聊天区的比例。量自 Chris 2026-12-15 给的飞书宽窗口截图（2318×776，2x）：
    /// 聊天区 x 10–2308px ＝ 1149pt；左边对方气泡 150–1623px ＝ 737pt，右边自己气泡 700–2155px ＝ 728pt，
    /// 两条都折了行、是顶到上限的宽度 ⇒ 737 ÷ 1149 ＝ 0.641、728 ÷ 1149 ＝ 0.634，取 0.64。
    static let bubbleMaxRatio: CGFloat = 0.64
    /// 气泡（含内边距）最宽多少 pt：同一张截图两条满宽气泡 728 / 737pt，取 730 ——
    /// Chris 原话「差不多就是微信那么宽，限宽到那个程度就够了」，窗口再宽也不跟着长。
    /// 截图只有一个窗口宽度，比例和上限分不开量；在那个宽度上两者给出同一个数（1149 × 0.64 ＝ 735 ≈ 730）。
    static let bubbleMaxCap: CGFloat = 730

    /// 气泡**内容**最宽多少（已减左右内边距）。`wide` 为 false（手机）时是 `.infinity`，不封顶。
    static func bubbleContentMax(chatWidth: CGFloat, wide: Bool) -> CGFloat {
        CGFloat(CCBubbleWidth.content(chatWidth: Double(chatWidth), wide: wide, ratio: Double(bubbleMaxRatio),
                                      cap: Double(bubbleMaxCap), padH: Double(bubblePadH)))
    }

    /// 气泡封不封顶算不算「宽屏」：Mac 永远算；iOS 看 `ccWide`（iPad 两栏）；visionOS 不封。
    /// 聊天行（`CCChatRowView`）和「处理中」卡片那一行（`CCWorkingRow`）都问它，保证同一条规则。
    static func capsBubbles(wide: Bool) -> Bool {
        #if os(macOS)
            true
        #elseif os(iOS)
            wide
        #else
            false
        #endif
    }

    // MARK: - 会话列表

    #if os(macOS)
        /// 名字 14 Regular：飞书「正文 14/22，用于列表 Feed」（官方）；截图「T」大写高两边都是 20px（量出），本来就对。
        static let listName: CGFloat = 14
        /// 预览 12：飞书「正文辅助 12/20」（官方）。原来就是 12。
        static let listPreview: CGFloat = 12
        /// 时间 11 → 12：飞书「16:00」数字高 17px、宽 60px，我们 11pt 是 16 / 57px（量出），12 对得上官方「正文辅助」。
        static let listTime: CGFloat = 12
    #else
        /// 飞书移动端「四级标题 17/26 Regular，用于 Feed 人名」（官方）。原来就是 17。
        static let listName: CGFloat = 17
        /// 飞书移动端「正文辅助 14/22，用于 Feed 辅助」（官方）。原来就是 14。
        static let listPreview: CGFloat = 14
        /// 飞书移动端「小辅助 12/20」（官方）。原来就是 12。
        static let listTime: CGFloat = 12
    #endif

    /// Mac 三栏布局（`CCMacChatRow`，iPad 两栏也用它）的列表字号：两边一样，照飞书 PC（官方 14 / 12 / 12）。
    /// iPad 原来就跟 Mac 同一套（14 / 12 / 11），这里不按手机的 17 / 14 走 —— 行高是写死的 65。
    static let wideListName: CGFloat = 14
    static let wideListPreview: CGFloat = 12
    static let wideListTime: CGFloat = 12

    // MARK: - 聊天页标题（Mac / iPad 宽屏那条自己画的标题栏）

    /// 飞书「四级标题：字号 16，行高 24，Medium，用于群名称或弹窗标题」（官方）；截图宽度比也是 16（量出）。
    static let titleSize: CGFloat = 16
    static let titleWeight: Font.Weight = .medium

    // MARK: - 字色（浅色模式照飞书；深色模式维持原来的值）

    /// 一级正文 / 标题：#1F2329（飞书官方色板「一、二级主标题 / 一级正文」；截图正文取色 #202224）。
    static let inkLight = Color(red: 0x1F / 255, green: 0x23 / 255, blue: 0x29 / 255)
    /// 次要信息（时间、列表预览、时间行）：#8F959E（官方「Placeholder / 次要信息」；截图时间取色 #939498、
    /// 副标题取色 #919598）。列表预览飞书截图里是表情图没法取色，按角色归到这一档（推断）。
    static let mutedLight = Color(red: 0x8F / 255, green: 0x95 / 255, blue: 0x9E / 255)
    /// 二级正文：#646A73（官方「副标题 / 二级正文」；截图卡片里「已回复」那行取色 #66696B）。
    static let secondaryLight = Color(red: 0x64 / 255, green: 0x6A / 255, blue: 0x73 / 255)
}

extension CCChatType {
    /// 气泡里的 markdown：只解析行内语法、保留换行；行首「- 」换圆点、附件标记换占位（`CCChatText`）；
    /// `**粗体**` 改成 `boldWeight`（Medium），不用系统 bold。
    ///
    /// `size` 必须是调用处已经按动态字体缩放过的字号 —— 粗体那段是显式指定的字体，不会自己跟着缩放。
    @MainActor
    static func markdown(_ s: String, size: CGFloat) -> AttributedString {
        var a = markdownParsed(s)
        typealias FontAttr = AttributeScopes.SwiftUIAttributes.FontAttribute
        let bold = a.runs.compactMap { run -> (Range<AttributedString.Index>, InlinePresentationIntent)? in
            guard let intent = run.inlinePresentationIntent, intent.contains(.stronglyEmphasized) else { return nil }
            return (run.range, intent)
        }
        for (range, intent) in bold {
            var rest = intent
            rest.remove(.stronglyEmphasized)
            a[range].inlinePresentationIntent = rest.isEmpty ? nil : rest
            var f = Font.system(size: size, weight: boldWeight)
            if rest.contains(.emphasized) { f = f.italic() }
            if rest.contains(.code) { f = Font.system(size: size, weight: boldWeight, design: .monospaced) }
            a[range][FontAttr.self] = f
        }
        return a
    }

    /// 只做解析、不定字体：行内 markdown（保留换行）＋ 行首圆点 ＋ 附件占位 ＋ 假链接换成 ccwarn。
    /// SwiftUI `Text` 用的 `markdown(_:size:)` 和气泡里可选文字（`CCBubbleRichText`，UIKit / AppKit 文本控件）
    /// 用的是**同一份解析结果**，所以两边显示的字、粗体 / 代码 / 链接的位置一字不差（12-16 三次返工）。
    ///
    /// 只认行内语法：``` 围栏代码块（块级）不在这里解析 —— 气泡先按围栏切段（`CCMarkdownBlocks`，2026-12-19），
    /// 到这里的只有文字段，代码段由 `CCCodeBlockView` 画。
    @MainActor
    static func markdownParsed(_ s: String) -> AttributedString {
        let src = CCChatText.bullets(CCChatText.attachments(s))
        var a = (try? AttributedString(markdown: src,
                                       options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(src)
        #if os(macOS) || os(iOS)
            // 链接文字看起来是一个域名、实际指向另一个域名（`[google.com](https://evil.example)`）⇒ 换成 ccwarn 链接，
            // 点了先弹确认（sidebar 第一期，设计 §6 ③；`CCSidebarLinks.action` 认它）。
            let fakes = a.runs.compactMap { run -> (Range<AttributedString.Index>, URL)? in
                guard let link = run.link,
                      let real = CCLinkSafetyRules.deceptiveLink(text: String(a[run.range].characters), url: link),
                      let warn = CCLinkSafetyRules.warnURL(link, realHost: real) else { return nil }
                return (run.range, warn)
            }
            for (range, warn) in fakes { a[range].link = warn }
        #endif
        return a
    }
}
