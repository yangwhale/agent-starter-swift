import SwiftUI

// 小图标按钮的点击区（Chris 2026-12-15 12:48「⋯」点不中）。尺寸和「相邻不重叠、不留缝」的规则在
// `CCHitRules`（离线测过），这里只是把它们套到 View 上。

/// 点击区形状：布局框四周各外扩 `insets`（可以不对称）。给 `contentShape` 用 —— 图形和布局都不动，只是更好点。
/// `nonisolated`：`Shape.path(in:)` 是非隔离的要求，工程默认 MainActor 隔离（同 `CCBubbleTail`）。
nonisolated struct CCHitShape: Shape {
    var insets: CCHitRules.Insets

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - insets.left,
                    y: rect.minY - insets.top,
                    width: rect.width + insets.left + insets.right,
                    height: rect.height + insets.top + insets.bottom))
    }
}

extension View {
    /// 图标按钮的点击区：布局框撑到至少 `layout`×`layout`（图标居中、字号不变），整块可点；
    /// 不到 `min` 的部分再用 `contentShape` 往外扩（不占布局）。
    /// `hover`：鼠标 / iPad 指针移上来时垫一块淡淡的圆角底色，告诉人这一块都能点。
    ///
    /// 用法：挂在 Button / Menu 的 **label** 上（plain 风格的点击区就是 label 的形状），不要挂在 Button 外面。
    func ccHitArea(_ layout: CGFloat, min: CGFloat = CCHitRules.minimum(CCHitRules.current),
                   hover: Bool = false) -> some View {
        modifier(CCHitAreaModifier(layout: layout,
                                   insets: CCHitRules.outset(CGSize(width: layout, height: layout), min: min),
                                   hover: hover))
    }

    /// 行底下的小字入口（「重发」「没有送达 · 删除」…，Chris 12-17 15:57）：**撑布局**到至少 `CCHitRules.minimum`
    /// 高（触屏 44、鼠标 28）、左右各垫 6，整块可点。撑布局而不是只外扩热区：外扩会伸进下面的「处理中」卡片 / 下一行，
    /// 跟它们抢点；撑布局则这一行自己就高出来，热区完整落在行里。
    func ccLinkHitArea(_ min: CGFloat = CCHitRules.minimum(CCHitRules.current)) -> some View {
        frame(minHeight: min)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
    }

    /// 不改布局、只外扩点击区。相邻按钮挨着时用，扩多少由 `CCHitRules` 算好（保证不重叠、不留缝）。
    func ccHitOutset(_ insets: CCHitRules.Insets) -> some View {
        contentShape(CCHitShape(insets: insets))
    }
}

private struct CCHitAreaModifier: ViewModifier {
    let layout: CGFloat
    let insets: CCHitRules.Insets
    let hover: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .frame(minWidth: layout, minHeight: layout)
            .background {
                if hover {
                    RoundedRectangle(cornerRadius: CCHitRules.hoverRadius, style: .continuous)
                        .fill(Color.primary.opacity(hovering ? 0.08 : 0))
                }
            }
            .contentShape(CCHitShape(insets: insets))
            .onHover { inside in
                if hover { hovering = inside }
            }
            .ccAnimation(CC.Motion.fade, value: hovering)
    }
}
