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
///   - 宽 ≤ 0（或不到 1pt）⇒ 探最窄：**不排版**，从理想尺寸推出来（见下面 12-16 晚那段）；
///   - 有限正宽 ⇒ 按这个宽折行，报 min(用到的最宽一行, 提议宽) —— 短消息照样按内容收窄。
///
/// ## 12-16 晚：探最窄不再真按 1pt 排版（Chris 18:29「切出去再回来整页黑了，半天刷不出来」）
///
/// da117af 起探最窄是真把 TextKit 容器设成 1pt 宽去排：每个字形一行，一条 N 个字的消息就是 N 个行片段，
/// 报回去的高度也是 N × 行高（一条 1400 字的回复报 3 万多 pt 高）。HStack 每建一行气泡都要探一次最窄，
/// 而那时量字缓存挂在每个气泡自己的 Coordinator 上 —— 退出房间再进来、LazyVStack 回收再建，缓存全丢，
/// 整个列表重新按 1pt 排一遍：jarvis 最近 200 条约 7 万字 ⇒ 7 万个行片段，全在主线程上（`Tests/CCTextMeasureBench.swift`）。
///
/// HStack 只拿最窄的**宽**去算伸缩性，用不着真排：报 min(理想宽, `minimumFloorEms` 个字号宽)（大约两个汉字），
/// 高度报理想尺寸的高（跟 da117af 之前探 0 时报的一样，那时没有黑屏）。伸缩性照样远大于 0，iPhone 长消息
/// 照样顶满一行（da117af 修的那个不回退）。
///
/// 量过的尺寸跨气泡重建缓存（`SizeCache`，键 ＝ 原文 ＋ 影响排版的样式，不含颜色），回收再建、进出房间都不再排。
nonisolated enum CCTextFitRules {
    /// 「不限宽」时 TextKit 容器给多宽（TextKit 要一个有限数）。
    static let unbounded: Double = 100_000
    /// 不到这个宽的提议算「探最窄」。
    static let narrowest: Double = 1
    /// 探最窄时报的宽最多几个字号宽（汉字一个约 1 字号宽，2 ≈ 两个汉字；SwiftUI `Text` 报的是最长那个词，
    /// 对 HStack 来说只要「远小于最宽」就够，这里不为它逐词去量）。
    static let minimumFloorEms: Double = 2

    /// 也是量字缓存的键（`.minimum` 和 `.width(1)` 报的宽不一样，不能只按排版宽缓存）。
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

    /// 交给 TextKit 容器的宽。`.minimum` 不单独排版（从理想尺寸推，见 `minimumSize`），这里给理想尺寸那个宽。
    static func layoutWidth(_ p: Probe) -> Double {
        switch p {
        case .natural, .minimum: unbounded
        case let .width(w): w
        }
    }

    /// 排完版后报给 SwiftUI 的宽：正常宽度时封到提议宽；不限宽报真实用到的宽。向上取整。
    /// （`.minimum` 走 `minimumSize`，这里按不限宽处理只是兜底。）
    static func reportedWidth(_ p: Probe, used: Double) -> Double {
        switch p {
        case .natural, .minimum: (max(0, used)).rounded(.up)
        case let .width(w): min(max(0, used), w).rounded(.up)
        }
    }

    /// 探最窄的回答：由理想尺寸（`.natural` 量出来的宽高）推，不排版。
    static func minimumSize(naturalWidth: Double, naturalHeight: Double, fontSize: Double) -> (width: Double, height: Double) {
        let floor = (max(1, fontSize) * minimumFloorEms).rounded(.up)
        return (min(max(0, naturalWidth).rounded(.up), floor), naturalHeight)
    }

    /// 已经在宽 `measuredAt` 下排过、用到的最宽一行是 `used`：换一个提议宽 `p`，排版结果是不是一模一样，可以直接复用。
    /// 按词贪心折行只看「放不放得下」：只要 `used ≤ p ≤ measuredAt`，每一行在两种宽度下都放得下、也都放不下下一个词，
    /// 折法完全相同（第 0 步 r5：Mac 上行视图按气泡实际宽度再问一次，多量了一遍）。
    static func reusable(proposed p: Double, measuredAt w: Double, used: Double) -> Bool {
        p.isFinite && w.isFinite && used.rounded(.up) <= p + 0.001 && p <= w + 0.001
    }

    // MARK: - 跨重建的尺寸缓存

    /// 一段字的排版身份：原文 ＋ 会影响排版的样式（字号、行距、要不要解析 markdown）。颜色不影响尺寸，不进键。
    struct TextKey: Hashable {
        var text: String
        var fontSize: Double
        var lineSpacing: Double
        var markdown: Bool
        /// 代码块框里的等宽字（`CCBubbleTextStyle.code`，2026-12-19）：同一段字按代码画和按正文画量出来不一样。
        var code: Bool = false
    }

    /// 尺寸缓存：每段字一小格「提议 → 尺寸」。按段数封顶，满了先进先出；单段的提议种类超过 `perText`
    /// （Mac 拖窗口会冒出一串宽度）就清掉那一段重来。主线程用，不加锁。
    struct SizeCache<Value> {
        let capacity: Int
        let perText: Int
        private var map: [TextKey: [Probe: Value]] = [:]
        private var order: [TextKey] = []

        init(capacity: Int = 1500, perText: Int = 12) {
            self.capacity = max(1, capacity)
            self.perText = max(1, perText)
        }

        var count: Int { map.count }

        func get(_ k: TextKey, _ p: Probe) -> Value? { map[k]?[p] }

        /// 这一段字已经量过的全部提议（找可复用的那一次用）。
        func entries(_ k: TextKey) -> [Probe: Value] { map[k] ?? [:] }

        mutating func set(_ k: TextKey, _ p: Probe, _ v: Value) {
            if var slot = map[k] {
                if slot[p] == nil, slot.count >= perText { slot = [:] }
                slot[p] = v
                map[k] = slot
                return
            }
            if map.count >= capacity, !order.isEmpty {
                let drop = max(1, capacity / 4)   // 一次腾四分之一，免得每进一段都挪数组
                for old in order.prefix(drop) { map[old] = nil }
                order.removeFirst(min(drop, order.count))
            }
            map[k] = [p: v]
            order.append(k)
        }
    }
}
