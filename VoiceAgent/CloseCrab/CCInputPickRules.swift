import Foundation

/// 按住说话从哪个麦克风录 —— 纯规则，只依赖 Foundation（`Tests/CCInputPickRulesTests.swift`）。
///
/// iOS 适配层（`CCAudioSessionPolicy.followOutputForInput`）把 `AVAudioSession.Port`
/// 映射成下面的 `Kind`，问这里「要不要换、换成哪一类」，再去 `setPreferredInput`。
///
/// ## 外接麦优先（Chris 2026-12-21 14:49）
///
/// 「你不用外置麦克风我为什么要插它呢？插上以后优先选外置麦克风为输入源，都不用去选。」
///
/// 插着 USB / Lightning 麦克风、线路输入时，**不管独占还是共享、输出在哪**，一律用它；
/// 拔掉以后回到原来的规则。原来的规则会把输入强行拉回机身麦（共享模式一律机身麦、
/// 外放时也是机身麦），iOS 自己选中的外接麦被我们每次路由变化都盖掉 —— 就是这次的问题。
///
/// 外接麦不影响播放：它不是蓝牙，不会把耳机从 A2DP 拽到通话模式，
/// 所以共享模式「别抢耳机播放」的初衷不受影响。
nonisolated enum CCInputPickRules {
    nonisolated enum Kind: Equatable, Sendable {
        /// 机身麦
        case builtIn
        /// 有线耳机上的麦（3.5 mm / 转接头耳机）
        case wiredHeadset
        /// 外接麦：USB / Lightning 麦克风、线路输入
        case external
        /// 蓝牙耳机的麦（HFP）
        case bluetooth
        case other
    }

    nonisolated enum Output: Equatable, Sendable {
        case bluetooth, speaker, receiver, headphones, other
    }

    /// 要换成哪一类输入；`nil` = 不用动（已经对了，或想要的那类不在可选列表里）。
    ///
    /// - shared：共享模式（会话带 mixWithOthers，独占音频关）。
    static func want(output: Output?, current: Kind?, available: [Kind], shared: Bool) -> Kind? {
        func pick(_ k: Kind) -> Kind? { current != k && available.contains(k) ? k : nil }
        // ⭐ 插着外接麦就用它，别的都不看。
        if available.contains(.external) { return pick(.external) }
        if shared { return pick(.builtIn) }
        switch output {
        case .bluetooth: return pick(.bluetooth)
        case .speaker, .receiver: return pick(.builtIn)
        case .headphones: return pick(.wiredHeadset)
        case .other, nil: return nil
        }
    }
}
