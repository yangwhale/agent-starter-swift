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
/// ~~外接麦不影响播放~~ —— **12-21 17:32 真机推翻了**，见下一节。
///
/// ## 插外接麦以后耳机不出声、切回耳机又被跳走（Chris 2026-12-21 17:32）
///
/// 猛玛无线领夹麦的 USB-C 接收器：iPhone 上只认成输入（Chris 17:35 自己查过，没有输出口）。
/// 插上后 AirPods 不出声；在系统里点回耳机，响一下又跳走，反复跳。
///
/// **文档写的**（AVAudioSession.h / allowBluetoothA2DP 文档）：
/// - 同时带 `.allowBluetoothHFP` 和 `.allowBluetoothA2DP` 时，同一个蓝牙设备两种都支持的话
///   **HFP 优先**（「the HFP ports will be given a higher priority for routing」）。
/// - playAndRecord 只带 `.allowBluetoothA2DP`：A2DP 设备「show up as an available route for output,
///   while recording through the category-appropriate input」—— 耳机只当输出，输入走别处。
/// - `setPreferredInput`：端口不在当前路由里就**发起一次路由变化**；传 nil 清掉偏好。
///
/// **推断的回路**（没有现场日志，按代码 ＋ 上面的文档拼出来的）：
/// 插上 → 外接麦模式自动开独占 → 会话 `voiceNoteResident`（HFP ＋ A2DP ＋ 高质量录音）
/// → AirPods 按 HFP 优先成对接进路由（入＝出＝AirPods HFP）→ 路由变化里 `followOutputForInput`
/// 看见输入不是外接麦 → `setPreferredInput(USB)` → HFP 那一对被拆，输出离开 AirPods
/// （落到哪我们没日志：`.defaultToSpeaker` 让它可能去扬声器）→ 用户点回 AirPods
/// → 又是 HFP 成对接入 → 又一次路由变化 → 我们又设 USB …… 就是「响一下又跳走」。
///
/// **修法（两层）**：
/// 1. 外接麦模式里会话不带 HFP / 高质量录音（`session(exclusive:externalMic:)` → `.residentExternalMic`），
///    蓝牙耳机只能走 A2DP 当输出，输入落到外接麦 —— 不再有「成对」可拆。
/// 2. `Guard`：不在 HFP 输出上推外接麦；推完若输出离开了原来的耳机就撤回偏好
///    （`setPreferredInput(nil)`）并记住这副耳机，之后不再推，直到拔插外接麦或换了一副耳机。
///    App 不跟用户抢输出 —— 系统要是真不允许「USB 麦 ＋ 蓝牙耳机」，就以用户选的输出为准。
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
        /// 蓝牙 A2DP / LE（只当输出，不占耳机麦）
        case bluetooth
        /// 蓝牙 HFP：输入输出**成对**的通话链路 —— 把输入换走会拆掉这一对。
        case bluetoothHFP
        case speaker, receiver, headphones, other

        /// 戴在耳朵上的（要护着不被拽走的）输出。
        var isHeadphones: Bool { self == .bluetooth || self == .bluetoothHFP || self == .headphones }
    }

    /// 常驻会话用哪一套（适配层映射到 `CCAudioSessionPolicy` 的三份配置）。
    nonisolated enum Session: Equatable, Sendable {
        /// 独占、没外接麦：`voiceNoteResident`（带 HFP / 高质量录音，从耳机麦录）
        case resident
        /// 独占、插着外接麦：`voiceNoteExternalMic`（**不带** HFP / 高质量录音，耳机只走 A2DP 当输出）
        case residentExternalMic
        /// 共享：`voiceNoteTransient`（本来就不带 HFP，带混音）
        case transient
    }

    /// 外接麦模式不让蓝牙耳机进 HFP：耳机待在 A2DP 只出声，输入只走外接麦（Chris 12-21 17:35）。
    /// 手机 App 界面按住按钮说话（`preferLocalMic: true`，Chris 12-27 16:15）同样走不带 HFP 的配置，
    /// 把输出留在 AirPods（A2DP）上，输入切到机身麦或外接麦（有线 / USB）。
    static func session(exclusive: Bool, externalMic: Bool, preferLocalMic: Bool = false) -> Session {
        guard exclusive else { return .transient }
        return (externalMic || preferLocalMic) ? .residentExternalMic : .resident
    }

    /// 手机 App 界面按住按钮说话时的首选输入（Chris 12-27 16:15）：
    /// 一律用 iPhone 自带麦克风；唯一例外是插了外接麦（USB / 线路输入 / 有线耳机麦），绝不选蓝牙耳机麦。
    static func screenPressPreferredInput(available: [Kind]) -> Kind? {
        if available.contains(.external) { return .external }
        if available.contains(.wiredHeadset) { return .wiredHeadset }
        if available.contains(.builtIn) { return .builtIn }
        return nil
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
        case .bluetooth, .bluetoothHFP: return pick(.bluetooth)
        case .speaker, .receiver: return pick(.builtIn)
        case .headphones: return pick(.wiredHeadset)
        case .other, nil: return nil
        }
    }

    // MARK: - 别跟用户抢输出（12-21 17:32）

    /// 推外接麦之后等多久看「输出有没有被拽走」（秒）。
    /// 设偏好输入发起的路由变化一般几百毫秒内到；超过这个窗口的输出变化当成用户自己改的，不撤回。
    static let dragWindow: TimeInterval = 3

    /// 一个输出端口：类别 ＋ 系统给的 UID（同一副耳机 UID 不变，用来认「还是那副」）。
    nonisolated struct Port: Equatable, Sendable {
        var kind: Output
        var uid: String
        init(_ kind: Output, _ uid: String) {
            self.kind = kind
            self.uid = uid
        }
    }

    nonisolated enum Decision: Equatable, Sendable {
        /// 不动。带原因的是「本来想推外接麦但没推」—— 适配层变了才记一行。
        case keep(String?)
        /// 设偏好输入成这一类。
        case set(Kind)
        /// 撤回偏好输入（`setPreferredInput(nil)`）。
        case retract(String)
    }

    /// 输入选择的状态机：每次路由变化 / 会话配好时问一次。主线程和音频线程都会调，适配层加锁。
    nonisolated struct Guard: Equatable, Sendable {
        /// 刚推过外接麦：推之前输出在哪、什么时候推的。
        private(set) var pending: Pending?
        /// 推外接麦把这副耳机拽走过（已撤回）：插着外接麦期间、输出还是它时不再推。
        private(set) var blocked: Port?

        nonisolated struct Pending: Equatable, Sendable {
            var from: Port
            var at: TimeInterval
        }

        init() {}

        /// - Parameters:
        ///   - now: 单调时钟（秒）。
        ///   - output: 当前第一个输出（nil ＝ 读不到）。
        ///   - 其余同 `want`。
        mutating func decide(now: TimeInterval, output: Port?, current: Kind?,
                             available: [Kind], shared: Bool, preferLocalMic: Bool = false) -> Decision {
            if preferLocalMic {
                guard let target = CCInputPickRules.screenPressPreferredInput(available: available) else {
                    return .keep(nil)
                }
                return current == target ? .keep(nil) : .set(target)
            }
            guard available.contains(.external) else {
                // 外接麦拔了：记的东西全作废，下次插上从头来；输入回原规则。
                pending = nil
                blocked = nil
                return want(output: output?.kind, current: current, available: available, shared: shared)
                    .map(Decision.set) ?? .keep(nil)
            }
            if let p = pending {
                if now - p.at < 0 || now - p.at > CCInputPickRules.dragWindow {
                    pending = nil      // 过了窗口（或时钟倒退）：之后的输出变化不算我们干的
                } else if p.from.kind.isHeadphones, let o = output, o.uid != p.from.uid {
                    // ⭐ 推完外接麦，耳机被拽走了：撤回，记住这副耳机别再推。
                    pending = nil
                    blocked = p.from
                    return .retract("推外接麦后输出从 \(p.from.uid) 被拽到 \(o.uid)")
                } else if current == .external {
                    pending = nil      // 推成了，输出还在原地
                }
            }
            if let b = blocked {
                // 换了一副耳机：可以再试一次（拽走了照样撤回）。扬声器 / 读不到不算换耳机 ——
                // 撤回途中输出还没回到耳机那一下，正落在扬声器上。
                if let o = output, o.kind.isHeadphones, o.uid != b.uid {
                    blocked = nil
                } else {
                    return .keep("外接麦拽走过耳机 \(b.uid)，以用户的输出为准，不推外接麦")
                }
            }
            guard current != .external else { return .keep(nil) }
            // 刚推过、路由还没落定：等它，别再推一次（再推会把窗口起点往后挪）。
            if pending != nil { return .keep(nil) }
            if output?.kind == .bluetoothHFP {
                // 耳机在 HFP 成对链路上（会话允许 HFP）：换输入会拆掉这一对、把输出拽走。
                return .keep("输出在蓝牙 HFP 上，推外接麦会拆掉耳机链路，不推")
            }
            if let o = output { pending = Pending(from: o, at: now) }
            return .set(.external)
        }
    }
}
