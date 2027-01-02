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

    // MARK: - 右侧 sidebar（2026-12-14 拍板，替换上面的 inspector 规则；`inspectorInline` 留给老测试，不再有界面用）

    /// sidebar 最窄。宽度**没有上限**（拍板第 2 条），只给聊天留 `chatMin`。
    static let sidebarMin: Double = 320
    /// 第一次打开的宽度（原来 inspector 的 ideal）。
    static let sidebarDefault: Double = 380
    /// 读屏「调宽度」一次挪多少。
    static let sidebarA11yStep: Double = 40

    enum SidebarMode: Equatable, Sendable {
        case closed
        /// 跟聊天并排
        case inline
        /// 窗口太窄：盖在聊天页上（会话列表已经收了还放不下）
        case overlay
        /// 用户点了全屏：盖住整个窗口，连图标栏一起（Q12）
        case fullScreen
    }

    struct Split: Equatable, Sendable {
        /// 会话列表收起（单栏）
        var single: Bool
        /// 会话列表画多宽（单栏时 0）
        var list: Double
        var mode: SidebarMode
        /// sidebar 画多宽：并排时是那一栏；浮层时 ＝ 聊天页那块；全屏时 ＝ 整个窗口
        var sidebar: Double
        /// 聊天页（标题栏 ＋ 聊天）画多宽。浮层 / 全屏时它还在底下，照原宽画（不重建、不挤）
        var chat: Double
    }

    /// 用户拖出来的 sidebar 宽度：至少 `sidebarMin`，没有上限；NaN / 无穷回默认。
    static func clampSidebarPreference(_ w: Double) -> Double {
        guard w.isFinite else { return sidebarDefault }
        return max(sidebarMin, w)
    }

    /// 拖分隔条：起点宽度 ＋ 往左拖了多少，夹到 [`sidebarMin`, 聊天页宽 − `chatMin`]。
    /// 拖到聊天比 360 还窄就停在 360，不会自动跳成全屏（误触）。`page` ＝ 聊天 ＋ sidebar 那块的宽度。
    static func clampSidebarDrag(_ w: Double, page: Double) -> Double {
        let upper = page - chatMin
        let v = w.isFinite ? w : sidebarDefault
        guard page > 0, upper >= sidebarMin else { return sidebarMin }
        return min(upper, max(sidebarMin, v))
    }

    /// 带 sidebar 的整窗怎么排（设计 §3.0 / §3.1，Q7）。让空间的顺序：**聊天 ≥ 360 ＞ sidebar ≥ 320 ＞ 会话列表**：
    /// 1. sidebar 先照用户拖的宽度；窗口变窄先压 sidebar（到 320），
    /// 2. 再压会话列表（到 180），再收起会话列表（单栏），
    /// 3. 还放不下，sidebar 盖在聊天页上面（浮层）。关掉 sidebar 会话列表按原宽回来。
    ///
    /// 并排 ↔ 浮层带回差（`inspectorHysteresis`，来回各让一半），`wasOverlay` 是现在的状态。
    /// `total` ≤ 0（没量到）：列表照原宽、sidebar 照原状态，不闪。
    static func split(total: Double, rail: Double, preferredList: Double, open: Bool, fullScreen: Bool,
                      preferredSidebar: Double, wasOverlay: Bool) -> Split {
        let base = layout(total: total, rail: rail, preferredList: preferredList)
        let baseChat = max(0, total - rail - base.list)
        guard open else {
            return Split(single: base.single, list: base.single ? 0 : base.list, mode: .closed, sidebar: 0, chat: baseChat)
        }
        if fullScreen {
            // 底下照「关着」排（退出全屏回到原来的样子），sidebar 盖整个窗口。
            return Split(single: base.single, list: base.single ? 0 : base.list, mode: .fullScreen,
                         sidebar: max(0, total), chat: baseChat)
        }
        let want = clampSidebarPreference(preferredSidebar)
        guard total > 0 else {
            return Split(single: false, list: base.list, mode: wasOverlay ? .overlay : .inline, sidebar: want, chat: 0)
        }
        let edge = chatMin + sidebarMin
        let half = inspectorHysteresis / 2
        let need = wasOverlay ? edge + half : edge - half      // 并排至少要这么宽的「聊天 ＋ sidebar」
        // ① 带会话列表：列表先照原宽，sidebar 先让；sidebar 让到底了再压列表。
        let list = min(clampList(preferredList), total - rail - need)
        if list >= listMin {
            let page = total - rail - list
            let sb = min(want, page - chatMin)
            return Split(single: false, list: list, mode: .inline, sidebar: sb, chat: page - sb)
        }
        // ② 收起会话列表。
        let page = total - rail
        if page >= need {
            let sb = min(want, page - chatMin)
            return Split(single: true, list: 0, mode: .inline, sidebar: sb, chat: page - sb)
        }
        // ③ 浮层：盖住整个聊天页（含标题栏），聊天页照原宽在底下。
        return Split(single: true, list: 0, mode: .overlay, sidebar: max(0, page), chat: max(0, page))
    }
}

