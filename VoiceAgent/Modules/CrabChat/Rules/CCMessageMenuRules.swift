import Foundation
#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// 长按 / 右键消息浮层的纯逻辑（12-16 二次返工，照飞书；设计见 docs/quote-design.md §11）。
///
/// 浮层是我们自己画的卡片，锚在被按的那条气泡上（Mac 锚在鼠标点上）。这里只管三件事，都离线测过：
///   ① 卡片摆哪：先放气泡**下面**，放不下翻到**上面**，两边都放不下就压在气泡上、夹进可见区；
///      横向贴气泡的前沿（左边气泡）或后沿（右边气泡），出界先换另一条边对齐，再夹进边距。
///   ② 卡片多宽：随聊天区宽度，封顶（iPad / Mac 上不跟着屏幕拉宽）。
///   ③ 表情那一排显不显示：看 bot 那张嘴的 `cc.caps` 里有没有 `react`（服务端还没做 ⇒ 现在不显示）。
///
/// 结构借的是 Signal `ContextMenuController` 的「附件锚定」思路和 exyte/Chat `MessageMenu` 的上下避让；
/// 「放不下就翻到另一边」是飞书的做法，这几家都没有（它们只整体平移），我们自己加的。
nonisolated enum CCMessageMenuRules {
    /// 长按多久弹（Stream 0.3 s、系统 contextMenu 约 0.5 s；Chris 要的是 0.35 s 左右）。
    static let pressDuration: Double = 0.35
    /// 长按时手指能挪多远还算长按（超过就当在滚动）。
    static let pressSlop: Double = 10

    /// 表情那一排的 7 个，同 `CCReactionRules.common`（§13 定的那组，第二期加了 ✅）。最右边另有一个「…」。
    static let reactions = ["👍", "✅", "❤️", "😂", "🎉", "❓", "❌"]
    /// `cc.caps` 里表示服务端支持表情回应的那一项（CloseCrab `app_react`，2026-12-16 起服务端有）。
    static let capReact = "react"

    /// `cc.caps` 属性原文里有没有 `react`。没有这个属性 / 解不出来 ⇒ false ⇒ 不显示表情排。
    static func supportsReact(capsRaw: String?) -> Bool {
        guard let raw = capsRaw, let d = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] else { return false }
        return arr.contains { ($0 as? String) == capReact }
    }

    // MARK: - 卡片宽度

    /// 卡片最宽多少（飞书 iPad 那张卡大约这个宽度；三个大按钮 ＋ 列表项放得下）。
    static let cardMax: Double = 300
    /// 卡片最窄多少（再窄三个大按钮的字就挤了）。
    static let cardMin: Double = 220

    /// 容器宽度 → 卡片宽度：`min(cardMax, 容器 − 2 × 边距)`，但不小于 `cardMin`（太窄的容器宁可贴边也不压扁）。
    static func cardWidth(container: Double, margin: Double = 8) -> Double {
        max(cardMin, min(cardMax, container - 2 * margin))
    }

    // MARK: - 摆放

    enum Edge: Equatable { case below, above, overlap }

    struct Placement: Equatable {
        /// 卡片左上角，跟 `anchor` 同一个坐标系（聊天区左上角为原点）。
        var origin: CGPoint
        var edge: Edge
    }

    /// 卡片摆哪。
    /// - `anchor`：被按的气泡（Mac 右键时是鼠标点，宽高为 0）。可以有一部分在可见区外（长回复）。
    /// - `card`：卡片量出来的尺寸。
    /// - `container`：浮层所在的聊天区尺寸。
    /// - `trailing`：横向贴哪条边。nil ＝ 自己判断：气泡中心在右半边 ⇒ 贴后沿（自己的消息），否则贴前沿。
    ///   宽为 0 的锚点（鼠标）一律从点往右展开，放不下再往左（跟系统右键菜单一样）。
    /// - `preferAbove`：先试上面、放不下再翻到下面（表情浮条，照 iMessage Tapback 浮在气泡上方，§13.6）。
    ///   默认 false ＝ 原来的卡片：先下后上。两边都放不下的处理一样。
    static func place(anchor: CGRect, card: CGSize, container: CGSize, trailing: Bool? = nil,
                      gap: Double = 8, margin: Double = 8, preferAbove: Bool = false) -> Placement {
        let W = Double(container.width), H = Double(container.height)
        let w = Double(card.width), h = Double(card.height)
        // 只看可见的那一截：长回复上半截滚出屏幕时，卡片贴着还看得见的部分。
        let a = CGRect(x: 0, y: 0, width: W, height: H).intersection(anchor)
        let vis = a.isNull ? clampedRect(anchor, W: W, H: H) : a

        // 竖直：下 → 上 → 压在上面（`preferAbove` 时上 → 下 → 压在上面）
        let y: Double
        let edge: Edge
        let fitsBelow = Double(vis.maxY) + gap + h <= H - margin
        let fitsAbove = Double(vis.minY) - gap - h >= margin
        if fitsBelow, !(preferAbove && fitsAbove) {
            y = Double(vis.maxY) + gap
            edge = .below
        } else if fitsAbove {
            y = Double(vis.minY) - gap - h
            edge = .above
        } else {
            y = clamp(Double(vis.midY) - h / 2, lo: margin, hi: H - margin - h)
            edge = .overlap
        }

        // 横向：先按首选边对齐，出界换另一条边，还出界就夹进边距
        let lead = Double(anchor.minX), trail = Double(anchor.maxX) - w
        let point = anchor.width == 0
        let useTrailing = point ? false : (trailing ?? (Double(anchor.midX) > W / 2))
        var x = useTrailing ? trail : lead
        if x + w > W - margin || x < margin {
            let other = point ? Double(anchor.minX) - w : (useTrailing ? lead : trail)
            if other >= margin, other + w <= W - margin { x = other }
        }
        x = clamp(x, lo: margin, hi: W - margin - w)
        return Placement(origin: CGPoint(x: x, y: y), edge: edge)
    }

    /// `lo > hi`（卡片比容器还大）时取 `lo`：贴左 / 贴顶，至少开头看得见。
    static func clamp(_ v: Double, lo: Double, hi: Double) -> Double {
        hi < lo ? lo : min(max(v, lo), hi)
    }

    /// 锚点整个在可见区外（理论上不该发生：按得到就看得见）时，把它压回边上当一条线。
    private static func clampedRect(_ r: CGRect, W: Double, H: Double) -> CGRect {
        let y = clamp(Double(r.midY), lo: 0, hi: H)
        let x = clamp(Double(r.minX), lo: 0, hi: W)
        return CGRect(x: x, y: y, width: min(Double(r.width), W), height: 0)
    }
}
