import Foundation

/// 「处理中」卡片（`CCWorkingCard`）里不依赖 SwiftUI 的那部分规则：显示哪几行流水、卡片固定占几行。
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

    /// 还没有流水时的兜底：跑着看任务（用户原话），没有就看此刻在调什么工具；都没有画「…」。
    /// `hasSnapshot == false`（快照还没来）也画「…」。
    static func fallbackLines(hasSnapshot: Bool, task: String, act: String) -> [String] {
        guard hasSnapshot else { return ["…"] }
        let out = [task, act].filter { !$0.isEmpty }
        return out.isEmpty ? ["…"] : Array(out.prefix(maxStepLines))
    }
}
