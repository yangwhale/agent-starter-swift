import Foundation

/// 小图标按钮的点击区规则 —— 只依赖 Foundation，离线可测（`Tests/CCHitRulesTests.swift`）。
/// 界面那半在 `CCHitArea.swift`（`.ccHitArea` / `.ccHitOutset`）。
///
/// Chris 2026-12-15 12:48：「这三个小点点的点击范围太狭窄了，必须点到点点本体才行」。
/// 根因：Mac 标题栏的「⋯」是 `Menu` ＋ `.buttonStyle(.plain)` ＋ `.fixedSize()`，label 是一个**没给 frame 的**
/// `Image(systemName: "ellipsis")` —— plain 风格的点击区就是 label 的外框，而 ellipsis 这个符号的外框
/// 只包住三个点（横着一长条、高度只有几 pt），`.fixedSize()` 又把它收得一点不剩。
///
/// ## 下限
///
/// - 鼠标（Mac）28×28：AppKit 常规尺寸的工具栏 / 图标按钮的惯例；
/// - 触屏（iPhone / iPad）44×44：Apple HIG「Buttons」里给的最小点按区。
///
/// ## 两种放大法
///
/// 1. **撑布局框**（`.ccHitArea`）：图标居中、字号不变，布局框至少 `layout`×`layout`，整块可点。
///    标题栏、Mac 输入栏那几颗用它 —— 左右本来就隔着十几 pt，撑大两三 pt 看不出来。
/// 2. **只外扩点击区、不动布局**（`.ccHitOutset`）：`contentShape` 画得比布局框大。
///    回复气泡底下那排播放键、手机输入行的圆圈用它 —— 撑布局会把气泡 / 输入行顶高。
///    相邻两颗之间的空隙**对半分**（`splitGap`）：正好接上，不重叠（不抢点）、不留缝（没有死区）。
nonisolated enum CCHitRules {
    enum Pointer: Sendable { case mouse, touch }

    static let mouseMin: CGFloat = 28
    static let touchMin: CGFloat = 44

    static func minimum(_ p: Pointer) -> CGFloat { p == .mouse ? mouseMin : touchMin }

    /// 列表最后一行跟下面「处理中」卡片 / 输入栏之间至少留这么多（Chris 12-17 15:57：最后一条底下的
    /// 「重发 / 删除」贴着卡片点不到）。行里的小字入口本身已撑到 `minimum` 高，这里只是两块热区之间的缝。
    static let listBottomGap: CGFloat = 8

    /// 本平台用哪个下限：只有 Mac 是鼠标；iPad 接了触控板也照触屏算（手指照样会来点）。
    static var current: Pointer {
        #if os(macOS)
            .mouse
        #else
            .touch
        #endif
    }

    /// 悬停底色的圆角（Mac 标题栏 / 输入栏那几颗）。
    static let hoverRadius: CGFloat = 6

    /// 点击区比布局框四周各多出多少（不对称也行）。都是非负数。
    struct Insets: Equatable, Sendable {
        var left: CGFloat = 0
        var right: CGFloat = 0
        var top: CGFloat = 0
        var bottom: CGFloat = 0

        static let zero = Insets()

        static func uniform(_ v: CGFloat) -> Insets { Insets(left: v, right: v, top: v, bottom: v) }

        /// 布局框 `size` 套上这圈以后的点击区大小。
        func hitSize(_ size: CGSize) -> CGSize {
            CGSize(width: size.width + left + right, height: size.height + top + bottom)
        }
    }

    /// 布局框 `size` 要撑到至少 `min`×`min`：四周各补多少。够了的那一边不补，不够的对半分，永不为负。
    static func outset(_ size: CGSize, min: CGFloat) -> Insets {
        let dx = Swift.max(0, (min - size.width) / 2)
        let dy = Swift.max(0, (min - size.height) / 2)
        return Insets(left: dx, right: dx, top: dy, bottom: dy)
    }

    /// 相邻两颗之间隔着 `gap`：前一颗往右扩一半、后一颗往左扩一半。
    static func splitGap(_ gap: CGFloat) -> (trailing: CGFloat, leading: CGFloat) {
        let h = Swift.max(0, gap) / 2
        return (h, h)
    }

    /// 一排横着的按钮：每颗布局宽 `widths[i]`、间距 `spacing`、点击区左右各外扩 `insets[i]`。
    /// 返回每颗点击区的 [起, 止)（第一颗布局框左沿记作 0）。
    static func hitSpans(widths: [CGFloat], spacing: CGFloat, insets: [Insets]) -> [ClosedRange<CGFloat>] {
        precondition(widths.count == insets.count)
        var x: CGFloat = 0
        var out: [ClosedRange<CGFloat>] = []
        for (w, i) in zip(widths, insets) {
            out.append((x - i.left)...(x + w + i.right))
            x += w + spacing
        }
        return out
    }

    /// 相邻点击区之间：最大重叠量（> 0 ＝ 会抢点）和最大缝隙（> 0 ＝ 有死区）。
    static func seams(_ spans: [ClosedRange<CGFloat>]) -> (overlap: CGFloat, gap: CGFloat) {
        var overlap: CGFloat = 0
        var gap: CGFloat = 0
        for (a, b) in zip(spans, spans.dropFirst()) {
            overlap = Swift.max(overlap, a.upperBound - b.lowerBound)
            gap = Swift.max(gap, b.lowerBound - a.upperBound)
        }
        return (overlap, gap)
    }

    // MARK: - 各处的具体尺寸（界面代码只从这里取，测试钉的就是界面实际用的数）

    /// 标题栏（Mac ＋ iPad 宽屏共用 `CCMacChatHeader`）右侧那几颗：‹、语音通话、⋯、sidebar 开关。
    /// 布局框两边都是 28（标题栏这一行的视觉不随平台变）；iPad 再外扩到 44。
    enum Header {
        static let layout: CGFloat = 28
        /// `CCMacChatHeader` 的 HStack 间距。
        static let spacing: CGFloat = 18
        static func outset(_ p: Pointer) -> Insets {
            CCHitRules.outset(CGSize(width: layout, height: layout), min: minimum(p))
        }
    }

    /// Mac 输入框下面那排：在跑的任务、回形针、表情、麦克风。
    /// 原来布局框 26、间距 16；现在 28、间距 14 —— 图标中心一点没挪。
    enum Composer {
        static let layout: CGFloat = 28
        static let spacing: CGFloat = 14
    }

    /// 回复气泡底下那排播放键（⏪ ⏯ ⏩ ⏭ ↻）＋ 最右的步骤图标。
    enum Reply {
        /// 每颗播放键的布局框。键与键之间间距 0，宽度就是点击区宽度 —— 天然不重叠、不留缝。
        /// Mac：宽 28（原来 0 ＝ 只有字形，12 号图标约 13 pt 宽、间距 12）；高 16（≈ 12 号符号的行高），
        /// 上下各外扩 6 到 28，不把气泡顶高。手机：44×36（原来 40×36、间距 4），上下各外扩 4 到 44。
        static func key(_ p: Pointer) -> CGSize {
            p == .mouse ? CGSize(width: 28, height: 16) : CGSize(width: 44, height: 36)
        }

        static let keySpacing: CGFloat = 0
        /// 播放键那组和步骤图标之间（`ChatView.agentBubble` 那个 HStack 的间距，原来两边都是 `3 * .grid` ＝ 12）。
        /// 手机改 8：播放键从 40＋间距 4 变成 44＋间距 0，五颗多出 4 pt，从这里还回去 —— 整排总宽跟原来一样（268），
        /// iPhone 气泡不封顶、窄屏上不会因此多换一行或被截。
        static func tailGap(_ p: Pointer) -> CGFloat { p == .mouse ? 12 : 8 }
        /// 步骤图标的布局框（两个平台一样，原值不变）。
        static let entry = CGSize(width: 40, height: 36)

        /// 播放键的点击区外扩。`last`：这一组最后一颗（重播），往右吃掉 `tailGap` 的一半。
        static func keyOutset(_ p: Pointer, last: Bool) -> Insets {
            var i = CCHitRules.outset(key(p), min: minimum(p))
            i.left = 0
            i.right = last ? splitGap(tailGap(p)).trailing : 0
            return i
        }

        /// 步骤图标的点击区外扩：往左吃掉 `tailGap` 的另一半，高度不够的再上下补。
        static func entryOutset(_ p: Pointer) -> Insets {
            var i = CCHitRules.outset(entry, min: minimum(p))
            i.left = Swift.max(i.left, splitGap(tailGap(p)).leading)
            return i
        }
    }

    /// 输入框右侧「任务 / 笑脸 / ＋」平分两道间距；笑脸两侧只各扩 5，布局框多给 4 以补足 44。
    enum Phone {
        static let circle: CGFloat = 30
        static let spacing: CGFloat = 10
        static let verticalPadding: CGFloat = 8
        private static let v: CGFloat = 7

        static let mode = Insets(left: v, right: v, top: v, bottom: v)
        static let activeTurns = Insets(left: 9, right: splitGap(spacing).trailing, top: v, bottom: v)
        static let emojiWidth = 44 - spacing
        static let emoji = Insets(left: splitGap(spacing).leading, right: splitGap(spacing).trailing, top: v, bottom: v)
        static let plus = Insets(left: splitGap(spacing).leading, right: 9, top: v, bottom: v)
    }
}
