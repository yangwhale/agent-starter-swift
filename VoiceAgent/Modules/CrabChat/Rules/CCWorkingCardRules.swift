import Foundation

/// 「处理中」卡片（`CCWorkingCard`）里不依赖 SwiftUI 的那部分规则：显示哪几行流水、卡片固定占几行、标题条配色。
/// 卡片宽度不在这里 —— 跟 bot 气泡同一个函数 `CCBubbleWidth.rowBubble`（12-19 21:47）。
/// 纯逻辑、离线可测（`Tests/CCWorkingCardRulesTests.swift`）。
///
/// **卡片高度从出现那一刻起就固定**（Chris 12-19 21:35，Mac bd223b8）：
/// 「从一行变两行变三行，还是会盖住我说的话……这一下一下往上顶看着挺乱。你最多能显示几行，
/// 上来就给它放那么宽得了，别来回变。」
///
/// 原来流水区按实际条数长高（1 → 2 → 3 → 4 行），每长一次输入栏那块就高一截、聊天列表的可视区
/// 就矮一截，Mac 上还会叠一次 `NSScrollView` 的回弹 —— 一轮里列表被往上顶好几下。
/// 现在流水区永远占 `reservedLines` 行的高度：没满的行留空，满了以后新的一条从底下推上来、
/// 最旧的往上淡出，**整张卡片的高度一轮里只在出现和消失时各变一次**。
nonisolated enum CCWorkingCardRules {
    /// 流水最多显示几行，也是卡片固定占的行数。跟 `CCBotStatus` 留的步骤条数是同一个数 ——
    /// 本地只攒最近这么多条（`cc.bot.step`），多留一行也没内容可填。
    static let maxStepLines = 4

    /// 流水区固定占的行数：**跟此刻有几条无关**，永远是最大值。
    static let reservedLines = maxStepLines

    /// 一条流水。id 用全局序号（`stepSeq` 倒推），**不能用文字** —— 同一句「在跑 git status」会重复出现。
    struct StepRow: Equatable, Sendable, Identifiable {
        let id: Int
        let text: String
    }

    /// 要画的流水：最近 `maxStepLines` 条，id 按全局序号倒推（`stepSeq` 是「一共来过几条」）。
    static func recentRows(steps: [String], stepSeq: Int) -> [StepRow] {
        let tail = steps.suffix(maxStepLines)
        let base = stepSeq - tail.count
        return tail.enumerated().map { StepRow(id: base + $0.offset, text: $0.element) }
    }

    // MARK: - 顶上那条标题条（Chris 12-19 21:47「上边螃蟹跑的那个条条，应该跟飞书一样的背景色，比较好看」）

    /// 标题条上下各留多少（pt）。标题行本身固定 `indicatorSide`（18）高，所以整条固定 18 ＋ 2 × 7 ＝ 32，
    /// 不随内容变；卡片总高 ＝ 标题条 ＋ 流水区（4 行占位）＋ 流水区上下内边距，仍是固定值。
    static let headerPadV: Double = 7

    /// 标题条的配色：从左到右 `start` → `end` 的渐变底，标题字 `title`，秒数和「›」用 `secondary` 灰。
    /// 全是 0xRRGGBB，View 里用 `Color(hex:)` 转（这里不碰 SwiftUI，好离线测对比度）。
    struct HeaderTint: Equatable, Sendable {
        let start: UInt32
        let end: UInt32
        let title: UInt32
        let secondary: UInt32
    }

    /// 在忙：飞书进度卡片 header 用的模板色是 `turquoise`（CloseCrab `feishu.py` `_build_progress_card`，
    /// `"template": "turquoise"`）。飞书没公开模板色的具体色值，这里按 Chris 之前那张飞书截图的观感取：
    /// 很浅的青绿、从左到右略微变淡，标题深青绿。对比度（WCAG 相对亮度公式，测试里算）：标题 ≥ 5.6、灰字 ≥ 4.0。
    static let busyLight = HeaderTint(start: 0xDFF6F2, end: 0xE8FAF7, title: 0x0E6B61, secondary: 0x767676)
    /// 深色模式对应的暗青绿：底压暗、字提亮。标题 ≥ 7.2、灰字 ≥ 4.4。
    static let busyDark = HeaderTint(start: 0x153F3A, end: 0x10302C, title: 0x7FDCCB, secondary: 0xA0A0A0)
    /// 在等人（橘色举手）：飞书「等用户」那几张卡片（Claude 想确认一下 / AskUserQuestion）header 用 `orange` 模板，
    /// 跟它同一个思路用浅橘底。系统 `.orange` 字在浅橘底上只有约 2:1，标题换成深橘。标题 ≥ 4.6、灰字 ≥ 4.0。
    static let waitingLight = HeaderTint(start: 0xFFEEDB, end: 0xFFF5EA, title: 0xB04F00, secondary: 0x767676)
    /// 深色模式的暗橘底。标题 ≥ 7.6、灰字 ≥ 5.1。
    static let waitingDark = HeaderTint(start: 0x42290F, end: 0x34210C, title: 0xFFB36B, secondary: 0xA0A0A0)

    static func headerTint(waiting: Bool, dark: Bool) -> HeaderTint {
        switch (waiting, dark) {
        case (false, false): busyLight
        case (false, true): busyDark
        case (true, false): waitingLight
        case (true, true): waitingDark
        }
    }

    /// WCAG 2 对比度（1…21）：两个 0xRRGGBB 的相对亮度 (L亮 + 0.05) ÷ (L暗 + 0.05)。
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func lum(_ c: UInt32) -> Double {
            func ch(_ v: UInt32) -> Double {
                let x = Double(v & 0xFF) / 255
                return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * ch(c >> 16) + 0.7152 * ch(c >> 8) + 0.0722 * ch(c)
        }
        let la = lum(a), lb = lum(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// 还没有流水时的兜底：跑着看任务（用户原话），没有就看此刻在调什么工具；都没有画「…」。
    /// `hasSnapshot == false`（快照还没来）也画「…」。
    static func fallbackLines(hasSnapshot: Bool, task: String, act: String) -> [String] {
        guard hasSnapshot else { return ["…"] }
        let out = [task, act].filter { !$0.isEmpty }
        return out.isEmpty ? ["…"] : Array(out.prefix(maxStepLines))
    }
}
