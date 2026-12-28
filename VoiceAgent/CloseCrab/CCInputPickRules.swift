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
    static func session(exclusive: Bool, externalMic: Bool) -> Session {
        guard exclusive else { return .transient }
        return externalMic ? .residentExternalMic : .resident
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
                             available: [Kind], shared: Bool) -> Decision {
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

    // MARK: - 蓝牙 HFP 多设备优先选有喇叭的耳机（Chris 2026-12-28 13:45）

    /// 同时连着多个蓝牙 HFP 设备（例如 AirPods ＋ 大疆 DJI Mic Mini 2）时：
    /// 苹果文档写明 `setPreferredInput` 选了某个 HFP 输入，输出会跟着走到同一台设备；
    /// 而大疆蓝牙麦没有喇叭，被系统抢成 HFP 后用户会完全听不到回复。
    ///
    /// 纯规则负责：
    /// 1. 识别「只有麦、没有喇叭」的蓝牙设备（如 `DJI Mic ...`）；
    /// 2. 多个 HFP 候选时优先选正在出声的耳机 / AirPods / 其他有喇叭的蓝牙耳机；
    /// 3. 切回防抖（`switchCooldown`）＋ 失败/回弹上限（`maxAttempts`），防止与系统来回抢路由；
    /// 4. 只有无喇叭蓝牙麦时照常放行，并按同一次连接只发一次轻提示。
    nonisolated enum BluetoothHFP {
        static let soloMicOnlyNotice = "大疆麦克风没有喇叭，用它收音时听不到声音，建议连上耳机"
        /// 同一目标的最小切回间隔（秒），避免路由抖动期间反复 `setPreferredInput`。
        static let switchCooldown: TimeInterval = 1.5
        /// `attemptWindow` 内最多连续尝试切回几次（失败或被系统弹回均计），超限则停手防死循环。
        static let maxAttempts = 3
        static let attemptWindow: TimeInterval = 15.0

        nonisolated struct Candidate: Equatable, Sendable {
            var uid: String
            var name: String
            init(uid: String, name: String) {
                self.uid = uid
                self.name = name
            }
        }

        /// 按名字认「只有麦、没有喇叭」的蓝牙 HFP 设备（目前覆盖大疆无线麦系列：`DJI Mic ...`）。
        static func isMicOnlyName(_ name: String) -> Bool {
            let low = name.lowercased()
            return low.contains("dji mic") || low.contains("dji-mic") || low.contains("dji wireless mic")
        }

        /// 是否是 AirPods 系列耳机。
        static func isAirPodsName(_ name: String) -> Bool {
            name.lowercased().contains("airpods")
        }

        /// 提取同一蓝牙设备的 MAC 前缀：`08:E6:4B:A7:15:A0-tacl`（A2DP）与 `08:E6:4B:A7:15:A0-tsco`（HFP）归为同一副耳机。
        static func deviceKey(_ uid: String) -> String {
            for suffix in ["-tsco", "-tacl", "-tsco-2", "-tacl-2"] where uid.hasSuffix(suffix) {
                return String(uid.dropLast(suffix.count))
            }
            return uid
        }

        static func sameBluetoothDevice(_ a: String?, _ b: String?) -> Bool {
            guard let a, let b, !a.isEmpty, !b.isEmpty else { return false }
            return a == b || deviceKey(a) == deviceKey(b)
        }

        nonisolated struct PickResult: Equatable, Sendable {
            var chosen: Candidate?
            var reason: String
            /// 当前唯一可用的 HFP 候选都是「无喇叭蓝牙麦」，没有其他有喇叭的耳机。
            var isMicOnlySolo: Bool
        }

        /// 从 HFP 候选中纯函数选出首选输入设备。
        static func pickPreferred(
            candidates: [Candidate],
            currentInput: Candidate?,
            currentOutputUID: String?
        ) -> PickResult {
            guard !candidates.isEmpty else {
                return PickResult(chosen: nil, reason: "无蓝牙HFP候选", isMicOnlySolo: false)
            }
            let headsets = candidates.filter { !isMicOnlyName($0.name) }
            let micOnlys = candidates.filter { isMicOnlyName($0.name) }

            if headsets.isEmpty {
                let target = currentInput.flatMap { cur in candidates.first(where: { $0.uid == cur.uid }) } ?? candidates[0]
                return PickResult(
                    chosen: target,
                    reason: "仅有无喇叭蓝牙麦「\(target.name)」，照常使用并提示连耳机",
                    isMicOnlySolo: true
                )
            }

            let avoidSuffix = micOnlys.isEmpty
                ? ""
                : "（避开无喇叭蓝牙麦「\(micOnlys.map(\.name).joined(separator: "/"))」）"

            // 1. 优先匹配当前正在出声的那副耳机（含 A2DP/HFP 同设备 MAC 前缀匹配）
            if let outUID = currentOutputUID,
               let matchOut = headsets.first(where: { sameBluetoothDevice($0.uid, outUID) }) {
                return PickResult(chosen: matchOut, reason: "优先当前出声耳机「\(matchOut.name)」\(avoidSuffix)", isMicOnlySolo: false)
            }
            // 2. 优先 AirPods
            if let airpods = headsets.first(where: { isAirPodsName($0.name) }) {
                return PickResult(chosen: airpods, reason: "优先 AirPods「\(airpods.name)」\(avoidSuffix)", isMicOnlySolo: false)
            }
            // 3. 若当前输入已经是一副有喇叭的耳机，保持不动
            if let cur = currentInput,
               let matchCur = headsets.first(where: { $0.uid == cur.uid }) {
                return PickResult(chosen: matchCur, reason: "保持当前蓝牙耳机「\(matchCur.name)」\(avoidSuffix)", isMicOnlySolo: false)
            }
            // 4. 其他有喇叭的蓝牙耳机
            let first = headsets[0]
            return PickResult(chosen: first, reason: "优先有喇叭蓝牙耳机「\(first.name)」\(avoidSuffix)", isMicOnlySolo: false)
        }

        nonisolated enum Action: Equatable, Sendable {
            /// 需要调用 `setPreferredInput(target)`（可能是从大疆抢回 AirPods，或锁定 AirPods 偏好）。
            case setPreferred(target: Candidate, reason: String)
            /// 不切换输入（已是对的耳机 / 冷却中 / 达上限 / 仅有大疆）。
            case keep(reason: String)
        }

        nonisolated enum NoticeAction: Equatable, Sendable {
            case none
            case show(String)
            case dismiss
        }

        nonisolated struct Outcome: Equatable, Sendable {
            var action: Action
            var notice: NoticeAction
            /// 日志摘要：候选列表、选了谁、为什么。
            var summary: String
        }

        /// 防来回切换 + 失败上限 + 单次连接仅提示一次的状态机。
        nonisolated struct Guard: Equatable, Sendable {
            private(set) var warnedMicOnlyUID: String?
            private(set) var lastSwitchAt: TimeInterval = -.infinity
            private(set) var lastSwitchTargetUID: String?
            private(set) var attemptTimestamps: [TimeInterval] = []
            private(set) var suppressedMicOnlyUID: String?

            init() {}

            /// 不在 HFP 模式（共享模式、插了 USB 外接麦、非 playAndRecord）时调用：清空提示状态，不干预。
            mutating func resetForNonHFP() -> NoticeAction {
                attemptTimestamps.removeAll()
                suppressedMicOnlyUID = nil
                if warnedMicOnlyUID != nil {
                    warnedMicOnlyUID = nil
                    return .dismiss
                }
                return .none
            }

            /// 每次路由变化 / 会话配好时评估蓝牙 HFP 候选。
            /// - Parameters:
            ///   - now: 单调时钟（秒）。
            ///   - candidates: `availableInputs` 里全部 `.bluetoothHFP` 端口。
            ///   - currentInput: 当前输入如果是 `.bluetoothHFP` 则传，否则 nil。
            ///   - preferredInputUID: 当前 `session.preferredInput?.uid`（用于判断是否已锁定到目标耳机）。
            ///   - currentOutputUID: 当前输出如果是蓝牙（A2DP/LE/HFP）则传其 uid，否则 nil。
            ///   - wantBluetoothInput: 外层输入规则是否希望切到蓝牙输入（例如从机身麦进入独占蓝牙）。
            mutating func evaluate(
                now: TimeInterval,
                candidates: [Candidate],
                currentInput: Candidate?,
                preferredInputUID: String?,
                currentOutputUID: String?,
                wantBluetoothInput: Bool
            ) -> Outcome {
                // 同步清理已经断开的大疆记忆（大疆关机再开后重新生效、重新提示一次）。
                let presentUIDs = Set(candidates.map(\.uid))
                if let w = warnedMicOnlyUID, !presentUIDs.contains(w) {
                    warnedMicOnlyUID = nil
                }
                if let sup = suppressedMicOnlyUID, !presentUIDs.contains(sup) {
                    suppressedMicOnlyUID = nil
                    attemptTimestamps.removeAll()
                }

                let pick = BluetoothHFP.pickPreferred(
                    candidates: candidates,
                    currentInput: currentInput,
                    currentOutputUID: currentOutputUID
                )
                let candDesc = candidates.isEmpty
                    ? "无"
                    : candidates.map { "\($0.name)\(isMicOnlyName($0.name) ? "[无喇叭]" : "")" }.joined(separator: ", ")

                guard let chosen = pick.chosen else {
                    let notice: NoticeAction = warnedMicOnlyUID == nil ? .dismiss : .none
                    return Outcome(
                        action: .keep(reason: pick.reason),
                        notice: notice,
                        summary: "候选HFP=[\(candDesc)] 选=无 原因=\(pick.reason)"
                    )
                }

                // 情况 1：只有无喇叭蓝牙麦（没有 AirPods 等其他 HFP 耳机）
                if pick.isMicOnlySolo {
                    let notice: NoticeAction
                    let usingMicOnly = (currentInput?.uid == chosen.uid) || wantBluetoothInput
                    if usingMicOnly, warnedMicOnlyUID != chosen.uid {
                        warnedMicOnlyUID = chosen.uid
                        notice = .show(BluetoothHFP.soloMicOnlyNotice)
                    } else {
                        notice = .none
                    }
                    if wantBluetoothInput, currentInput?.uid != chosen.uid {
                        return Outcome(
                            action: .setPreferred(target: chosen, reason: pick.reason),
                            notice: notice,
                            summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=\(pick.reason)"
                        )
                    }
                    return Outcome(
                        action: .keep(reason: pick.reason),
                        notice: notice,
                        summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=\(pick.reason)"
                    )
                }

                // 情况 2：存在有喇叭的蓝牙耳机（例如 AirPods）⇒ 清掉「只有大疆」提示
                let dismissNotice: NoticeAction = (warnedMicOnlyUID != nil) ? .dismiss : .none
                if warnedMicOnlyUID != nil { warnedMicOnlyUID = nil }

                let hasMicOnlyCandidate = candidates.contains { isMicOnlyName($0.name) }
                let stolenByMicOnly = currentInput.map { isMicOnlyName($0.name) } ?? false

                // 已经在目标耳机上：清掉失败计数；若大疆也在候选列表里且还没锁定 preferredInput，锁定到 AirPods 防被抢。
                if currentInput?.uid == chosen.uid {
                    attemptTimestamps.removeAll()
                    suppressedMicOnlyUID = nil
                    if hasMicOnlyCandidate && preferredInputUID != chosen.uid {
                        let reason = "已用「\(chosen.name)」，锁定首选入防大疆抢占"
                        return Outcome(
                            action: .setPreferred(target: chosen, reason: reason),
                            notice: dismissNotice,
                            summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=\(reason)"
                        )
                    }
                    return Outcome(
                        action: .keep(reason: "已在首选耳机「\(chosen.name)」"),
                        notice: dismissNotice,
                        summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=已在首选耳机"
                    )
                }

                // 需要切到目标耳机：外层要求切蓝牙，或当前被大疆无喇叭蓝牙麦抢走了。
                guard wantBluetoothInput || stolenByMicOnly else {
                    return Outcome(
                        action: .keep(reason: "当前未走蓝牙且未被大疆抢占"),
                        notice: dismissNotice,
                        summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=无需切换"
                    )
                }

                // 防来回切换：去抖 + 15 秒内最多连续尝试 3 次
                attemptTimestamps.removeAll { now - $0 > BluetoothHFP.attemptWindow || now < $0 }
                if let cur = currentInput, suppressedMicOnlyUID == cur.uid {
                    let reason = "切回「\(chosen.name)」已达重试上限(\(BluetoothHFP.maxAttempts)次)，暂停切换防抖动"
                    return Outcome(
                        action: .keep(reason: reason),
                        notice: dismissNotice,
                        summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=\(reason)"
                    )
                }
                if lastSwitchTargetUID == chosen.uid, now - lastSwitchAt >= 0, now - lastSwitchAt < BluetoothHFP.switchCooldown {
                    let reason = "距上次切回「\(chosen.name)」不足 \(BluetoothHFP.switchCooldown)s，去抖等待"
                    return Outcome(
                        action: .keep(reason: reason),
                        notice: dismissNotice,
                        summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=\(reason)"
                    )
                }
                if attemptTimestamps.count >= BluetoothHFP.maxAttempts {
                    if let cur = currentInput, isMicOnlyName(cur.name) {
                        suppressedMicOnlyUID = cur.uid
                    }
                    let reason = "15s 内已连续切回 \(BluetoothHFP.maxAttempts) 次未稳定，暂停切换防来回抖动"
                    return Outcome(
                        action: .keep(reason: reason),
                        notice: dismissNotice,
                        summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=\(reason)"
                    )
                }

                lastSwitchAt = now
                lastSwitchTargetUID = chosen.uid
                attemptTimestamps.append(now)
                let reason = stolenByMicOnly
                    ? "大疆蓝牙麦「\(currentInput?.name ?? "?")」抢占，切回「\(chosen.name)」"
                    : pick.reason
                return Outcome(
                    action: .setPreferred(target: chosen, reason: reason),
                    notice: dismissNotice,
                    summary: "候选HFP=[\(candDesc)] 选=「\(chosen.name)」 原因=\(reason)"
                )
            }

            /// `setPreferredInput` 抛错时记录一次失败，计入上限防死循环。
            mutating func recordFailure(now: TimeInterval, currentMicOnlyUID: String?) {
                attemptTimestamps.removeAll { now - $0 > BluetoothHFP.attemptWindow || now < $0 }
                attemptTimestamps.append(now)
                if attemptTimestamps.count >= BluetoothHFP.maxAttempts, let uid = currentMicOnlyUID {
                    suppressedMicOnlyUID = uid
                }
            }
        }
    }
}
