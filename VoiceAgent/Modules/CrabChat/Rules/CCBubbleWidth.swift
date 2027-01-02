import Foundation

/// 聊天气泡最宽多少 —— **纯逻辑，离线可测**（`Tests/CCBubbleWidthTests.swift`）。比例和上限两个数在 `CCChatType`。
///
/// Chris 2026-12-15 11:19 拿 Mac 截图说：「两边宽度不一致，右边宽了，左边窄了。你看微信的比例，两边一样长，
/// 差不多就是微信那么宽，限宽到那个程度就够了。」
///
/// 原来为什么不一样：bot 那边（回复 / 提示 / 附件配字）套了 `CCMaxWidth(560)`，我自己那边的文字气泡和语音气泡
/// **根本没封顶**，只被行尾的 `Spacer(minLength: 48)` 挡着 —— 宽窗口里绿气泡就横贯整个聊天区
/// （截图量出 1115pt 对 584pt）。
///
/// 现在宽屏（Mac、iPad 两栏）左右所有气泡用**同一个**数：`min(聊天区宽 × ratio, cap)`，这是整个气泡（含左右内边距）
/// 的宽度；内容的上限再减两边内边距。短内容照旧按内容收缩（`CCMaxWidth` 只给提议封顶，不撑满）。
///
/// 手机（窄屏）不封顶：气泡被「屏宽 − 边距 − 头像 − 间距 − 48」挡住，iPhone 393 宽时约 277pt；
/// 套比例的话 393 × 0.64 ＝ 251，反而变窄了，所以维持原样（Chris 要求 iPhone 不变窄）。
nonisolated enum CCBubbleWidth {
    /// 整个气泡（含左右内边距）最宽多少。窄屏返回 `.infinity`（不封顶，交给行里的 Spacer）。
    /// 宽度还没量到（≤ 0 / NaN）时直接用 `cap`，不让第一帧气泡缩成一条。
    static func bubble(chatWidth: Double, wide: Bool, ratio: Double, cap: Double) -> Double {
        guard wide else { return .infinity }
        guard chatWidth > 0 else { return cap }   // NaN > 0 也是 false；无穷大经 min 自然落到 cap
        return min(chatWidth * ratio, cap)
    }

    /// 气泡里内容最宽多少：气泡宽减左右内边距，不小于 0。窄屏 `.infinity` 原样透传。
    static func content(chatWidth: Double, wide: Bool, ratio: Double, cap: Double, padH: Double) -> Double {
        max(0, bubble(chatWidth: chatWidth, wide: wide, ratio: ratio, cap: cap) - 2 * padH)   // ∞ − 24 仍是 ∞
    }

    /// 一条 bot 气泡**在行里**实际最宽能占多少（含内边距）：上面的封顶值，和「聊天区宽 − 行里别的东西」取小。
    /// `rowReserve` ＝ 左右边距 ＋ 头像 ＋ 头像到气泡的间距 ＋ 行尾 Spacer 的最小宽（`CCChatRowView.bubbleRowReserve`）。
    ///
    /// 宽屏一般是封顶值说了算（Mac 聊天区 > 383pt 时 0.64 × 宽更小）；手机封顶是 `.infinity`，就是行里剩的说了算
    /// （iPhone 393 宽 ⇒ 393 − 116 ＝ 277，跟 `CCBubbleWidth` 头上那句「约 277pt」是同一个数）。
    ///
    /// 「处理中」卡片固定取这个宽（Chris 12-19 21:47「它不应该跟大家说话的那个气泡框一个规则吗？别超过，宽度大家都一样」）：
    /// 气泡是「内容短就收窄」，卡片的流水一直在变，跟着收窄会来回抖，所以直接取满。
    /// 宽度还没量到（≤ 0 / NaN / ∞）时退回封顶值（宽屏 `cap`、手机 `.infinity`），不出现 0 宽。
    static func rowBubble(chatWidth: Double, wide: Bool, ratio: Double, cap: Double, rowReserve: Double) -> Double {
        let capped = bubble(chatWidth: chatWidth, wide: wide, ratio: ratio, cap: cap)
        guard chatWidth > 0, chatWidth.isFinite else { return capped }
        return min(capped, max(0, chatWidth - rowReserve))
    }
}
