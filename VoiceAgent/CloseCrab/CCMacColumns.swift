import Foundation

/// Mac / iPad 宽屏「图标栏 ｜ 会话列表 ｜ 聊天」三栏随窗口宽度怎么排 —— **纯逻辑，离线可测**
/// （`Tests/CCMacColumnsTests.swift`）。
///
/// Chris 2026-12-14 下午：照微信 Mac 版，窗口能缩得很小、布局跟着换（他给了两张微信截图对比）：
///
/// ```
///  宽                         中                        窄（单栏）
///  ┌──┬────────┬──────────┐  ┌──┬─────┬──────────┐    ┌──┬──────────────┐
///  │图│ 列表   │ 聊天     │  │图│列表 │ 聊天     │    │图│ ‹ bot 名      │  ← 标题左边出「‹」，点了回列表
///  │标│ 250    │          │  │标│变窄 │ ≥ 360    │    │标│ 聊天（或列表）│     列表占满聊天区的位置，
///  │栏│(可拖)  │          │  │栏│截断 │          │    │栏│              │     选中一个会话再进聊天
///  └──┴────────┴──────────┘  └──┴─────┴──────────┘    └──┴──────────────┘
/// ```
///
/// 规则：
/// - 会话列表宽度用户可拖（`listMin`–`listMax`，默认 `listDefault`），存本机；
/// - 窗口变窄时先保聊天区：聊天区够 `chatMin` 之前列表不动，再窄就压列表，压到 `listMin` 为止；
/// - 再窄（放不下「图标栏 ＋ 最窄列表 ＋ 最窄聊天」）⇒ **单栏**：列表收起，只剩图标栏 ＋ 聊天（或列表）。
///   阈值 = 图标栏 ＋ `listMin` ＋ `chatMin`，Mac 上是 60 ＋ 180 ＋ 360 ＝ 600。
/// - 窗口最小宽 = 图标栏 ＋ `chatMin`（Mac 420）：单栏时聊天区也不比 `chatMin` 窄。
///
/// 数是按内容定的：
/// - `chatMin` 360：iPhone 竖屏聊天页的宽度量级（390 左右减去边距），气泡、五颗播放键、处理中卡片在这个宽度都排得下；
///   Mac 底部大输入框下面那排小图标 ＋「发送」也放得下。
/// - `listMin` 180：头像 36 ＋ 左右边距 ＋ 名字至少 5～6 个汉字 ＋ 右边时间（微信 Mac 版拖到最窄约这个量级）。
/// - `listMax` 380：再宽列表里只是多出空白。
///
/// 步骤详情页（inspector）也在这里定：聊天页（含 inspector 那一栏）宽度够「`chatMin` ＋ `inspectorMin`」才并排，
/// 不够就盖在聊天页上面（不挤没聊天区）。带一点回差，免得在边界上来回跳。
nonisolated enum CCMacColumns {
    static let listMin: Double = 180
    static let listMax: Double = 380
    static let listDefault: Double = 250
    static let chatMin: Double = 360
    static let inspectorMin: Double = 320
    /// inspector 并排 ↔ 浮层切换的回差（来回各让一半）。
    static let inspectorHysteresis: Double = 24

    struct Layout: Equatable, Sendable {
        /// 单栏：列表收起（只剩图标栏 ＋ 聊天或列表）
        var single: Bool
        /// 两栏时会话列表画多宽（单栏时无意义，给 0）
        var list: Double
    }

    /// 窗口最小宽：图标栏 ＋ 最窄聊天。
    static func minWindowWidth(rail: Double) -> Double { rail + chatMin }

    /// 这个窗口宽度下怎么排。`preferredList` 是用户拖出来的列表宽度（会先夹到上下限里）。
    /// `total` ≤ 0（还没量到）按两栏、列表照原宽画，不在第一帧闪一下单栏。
    static func layout(total: Double, rail: Double, preferredList: Double) -> Layout {
        let want = clampList(preferredList)
        guard total > 0 else { return Layout(single: false, list: want) }
        let room = total - rail - chatMin          // 保住最窄聊天区之后，留给列表的
        if room < listMin { return Layout(single: true, list: 0) }
        return Layout(single: false, list: min(want, room))
    }

    /// 拖列表右沿：起点宽度 ＋ 拖了多少，夹到上下限。
    static func clampList(_ w: Double) -> Double {
        guard w.isFinite else { return listDefault }
        return min(listMax, max(listMin, w))
    }

    /// 步骤详情页并排还是盖在上面。`page` 是聊天页（含 inspector 那一栏）的宽度，`wasInline` 是现在的状态。
    /// 还没量到（≤ 0）保持原状。
    static func inspectorInline(page: Double, wasInline: Bool) -> Bool {
        guard page > 0 else { return wasInline }
        let edge = chatMin + inspectorMin
        let half = inspectorHysteresis / 2
        return wasInline ? page >= edge - half : page >= edge + half
    }
}
