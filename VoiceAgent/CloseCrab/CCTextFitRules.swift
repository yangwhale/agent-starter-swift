import Foundation

/// 气泡正文（`CCBubbleText`）怎么回答 SwiftUI 的尺寸提议 —— **纯逻辑，离线可测**（`Tests/CCTextFitRulesTests.swift`）。
///
/// Chris 12-16 17:03 iPhone 截图：自己发的一条几十行长消息，绿气泡只有屏宽四成（约 157pt），每行十来个字就折，
/// 右边空一大块。2217b0e 把正文从 SwiftUI `Text` 换成自己量尺寸的 `UITextView` 后才出现。
///
/// 根因：SwiftUI 的 `HStack` 分宽度前，先给每个孩子提议宽 0 和宽 ∞ 量出「最窄 / 最宽」，两者之差是它的伸缩性；
/// 按伸缩性从小到大排，每个孩子拿「剩下的宽 ÷ 还没分的孩子数」（objc.io「How an HStack Lays out Its Children」、
/// SwiftUI Field Guide「HStack」）。原来的量法把宽 0 当成「不限宽」（和 nil / ∞ 一样按 100000 量），
/// 最窄 ＝ 最宽 ＝ 整段不折行的宽度，伸缩性 0 —— 气泡被当成跟头像一样的定宽视图，跟头像一起平分，只拿到一半左右：
/// iPhone 393pt 一行能分的是 393 − 2×12 边距 − 2×8 间距 ＝ 353，再扣头像 36（或 Spacer 最小 48）后 ÷ 2 ≈ 153–158，
/// 截图量出的气泡约 157pt，对得上。
/// SwiftUI `Text` 提议宽 0 时折到最窄（一两个字宽），伸缩性很大，排在头像后面拿剩下的全部，所以原来没这个问题。
/// Mac / iPad 两栏同一个毛病，只是那里还有 0.64 × 聊天区的封顶，不一定看得出来。
///
/// 现在照 `Text` 的规矩回答：
///   - nil / ∞ / NaN ⇒ 不限宽，报整段最长那一行的宽度（理想尺寸）；
///   - 宽 ≤ 0（或不到 1pt）⇒ 按最窄量（1pt 宽，每行至少一个字），报真实用到的宽 —— 可以比提议宽，同 `Text`；
///   - 有限正宽 ⇒ 按这个宽折行，报 min(用到的最宽一行, 提议宽) —— 短消息照样按内容收窄。
nonisolated enum CCTextFitRules {
    /// 「不限宽」时 TextKit 容器给多宽（TextKit 要一个有限数）。
    static let unbounded: Double = 100_000
    /// 「最窄」时给多宽：1pt，排版器每行至少放一个字形。
    static let narrowest: Double = 1

    /// 也是量字缓存的键（`.minimum` 和 `.width(1)` 排版宽一样、报的宽不一样，不能只按排版宽缓存）。
    enum Probe: Hashable {
        /// nil / ∞ / NaN：理想尺寸，不折行。
        case natural
        /// 0 / 负数 / 不到 1pt：SwiftUI 在探最窄。
        case minimum
        /// 正常的有限宽。
        case width(Double)
    }

    static func probe(_ proposed: Double?) -> Probe {
        guard let w = proposed, w.isFinite else { return .natural }   // NaN.isFinite 也是 false
        return w < narrowest ? .minimum : .width(w)
    }

    /// 交给 TextKit 容器的宽。
    static func layoutWidth(_ p: Probe) -> Double {
        switch p {
        case .natural: unbounded
        case .minimum: narrowest
        case let .width(w): w
        }
    }

    /// 排完版后报给 SwiftUI 的宽：只有正常宽度时封到提议宽；探最窄 / 不限宽时报真实用到的宽。向上取整。
    static func reportedWidth(_ p: Probe, used: Double) -> Double {
        switch p {
        case .natural, .minimum: (max(0, used)).rounded(.up)
        case let .width(w): min(max(0, used), w).rounded(.up)
        }
    }
}
