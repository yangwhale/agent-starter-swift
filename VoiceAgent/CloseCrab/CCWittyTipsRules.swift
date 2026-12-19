import Foundation

/// 「处理中」卡片标题（`CCWorkingCard`）挑螃蟹帧和俏皮话的规则：照搬飞书进度卡片。
/// 纯逻辑、离线可测（`Tests/CCWittyTipsTests.swift`）。
///
/// Chris 12-19 21:40：「你把这个『处理中』的位置换成跟飞书一样的，就是有小螃蟹冒汗跑来跑去，
/// 然后后面是我们那个骚话列表。……飞书那个地方其实已经精心调过了。」
///
/// 飞书那边（CloseCrab `closecrab/channels/feishu.py` 卡片更新循环）：卡片出现时随机挑一句；
/// 之后每 `_get_progress_throttle()` 秒换一帧（帧号 +1 循环），每 `_TIP_CHANGE_EVERY` 帧
/// 用 `random.randint` 重挑一句（可以跟上一句重复）；标题 `f"{frame} {tip}"`。
///
/// App 这里不能每次重挑时真去掷骰子 —— 标题跟着 `TimelineView` 重算，同一时刻算几遍得是同一句。
/// 所以写成「卡片出现时掷一次种子，之后第 k 段（每段 = 换句间隔）用 hash(种子, k) 挑句」：
/// 同一段里重算永远同一句，段与段之间等价于独立随机、可以重复，跟飞书一致。
nonisolated enum CCWittyTipsRules {
    /// 每几秒换一帧。照抄飞书：`FEISHU_PROGRESS_INTERVAL` 的默认值 5 秒
    /// （CloseCrab `closecrab/constants.py`，Firestore `config/global.feishu_progress_interval` 可改，
    /// 但 App 不读那个配置 —— Chris 说按飞书调好的来，就钉默认值）。
    static let frameInterval: TimeInterval = 5

    /// 卡片出现后第几帧（从 0 起）。负数（时钟往回拨）当 0。
    static func tick(elapsed: TimeInterval) -> Int {
        guard elapsed.isFinite, elapsed > 0 else { return 0 }
        return Int(elapsed / frameInterval)
    }

    /// 这一刻画第几张螃蟹。
    static func frameIndex(elapsed: TimeInterval, count: Int = CCWittyTips.crabFrames.count) -> Int {
        guard count > 0 else { return 0 }
        return tick(elapsed: elapsed) % count
    }

    /// 这一刻显示第几句。第 `tick / tipChangeEvery` 段一句，段内不变。
    static func tipIndex(seed: UInt64, elapsed: TimeInterval,
                         count: Int = CCWittyTips.tips.count,
                         every: Int = CCWittyTips.tipChangeEvery) -> Int {
        guard count > 0 else { return 0 }
        let segment = UInt64(tick(elapsed: elapsed) / max(every, 1))
        return Int(mix(seed &+ segment &* 0x9E37_79B9_7F4A_7C15) % UInt64(count))
    }

    /// 螃蟹那一格（标题左边）。
    static func crab(elapsed: TimeInterval) -> String {
        let frames = CCWittyTips.crabFrames
        return frames.isEmpty ? "" : frames[frameIndex(elapsed: elapsed, count: frames.count)]
    }

    /// 俏皮话那一格。
    static func tip(seed: UInt64, elapsed: TimeInterval) -> String {
        let tips = CCWittyTips.tips
        return tips.isEmpty ? "" : tips[tipIndex(seed: seed, elapsed: elapsed, count: tips.count)]
    }

    /// 整行标题，跟飞书 `_make_header` 同一个样子：`"{帧} {俏皮话}"`。读屏和测试用。
    static func header(seed: UInt64, elapsed: TimeInterval) -> String {
        "\(crab(elapsed: elapsed)) \(tip(seed: seed, elapsed: elapsed))"
    }

    /// SplitMix64 的收尾混合：相邻段号也能散开。
    private static func mix(_ x: UInt64) -> UInt64 {
        var z = x
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
