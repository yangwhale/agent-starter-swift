import Foundation

/// 头部手势回答武装所需的单个房间快照（纯 Foundation，离线可测）。
nonisolated struct HeadGestureAnswerRoomState: Sendable, Equatable {
    let room: String
    let isActiveRoom: Bool
    let connected: Bool
    let botOn: Bool
    let wait: String
    let opts: [String]
    let optl: [String]
    let logID: String?
    let voicePlaying: Bool
    let holdingToTalk: Bool
}

/// 「头部控制」档下的四个独立手势开关（Chris 2026-12-27 17:08 定，默认全部勾上，各自单独持久化）。
nonisolated struct HeadGestureToggles: Sendable, Equatable {
    var nod: Bool = true
    var shake: Bool = true
    var wobble: Bool = true
    var circle: Bool = true

    static let allOn = HeadGestureToggles(nod: true, shake: true, wobble: true, circle: true)
    static let allOff = HeadGestureToggles(nod: false, shake: false, wobble: false, circle: false)

    func isEnabled(_ kind: HeadGestureKind) -> Bool {
        switch kind {
        case .nod: nod
        case .shake: shake
        case .wobble: wobble
        case .circleULDR: circle
        case .circleURDL, .tiltLeft, .tiltRight, .chinUp: false
        }
    }

    var enabledCount: Int {
        [nod, shake, wobble, circle].filter { $0 }.count
    }

    var logSummary: String {
        "点头=\(nod ? "开" : "关"),摇头=\(shake ? "开" : "关"),摆头=\(wobble ? "开" : "关"),画圈=\(circle ? "开" : "关")"
    }
}

/// 三档语音模式（Chris 2026-12-27 17:08 最终规格，递进关系）：
/// - `defaultMode`（默认模式）：不常开麦；头部手势不触发任何动作，仅记日志。
/// - `voiceAlwaysOn`（语音常开）：麦一直待命（未插外接麦走耳机麦 HFP，插外接麦走外接麦且静音键即说话键）；头部手势同样仅记日志。
/// - `headControl`（头部控制）：包含语音常开的全部行为，再加上四个独立勾选的头部手势（点头/摇头/摆头/画圈）。
nonisolated enum HeadGestureMode: String, Sendable, Equatable {
    case defaultMode = "default"
    case voiceAlwaysOn = "voiceAlwaysOn"
    case headControl = "headControl"

    var displayName: String {
        switch self {
        case .defaultMode: "默认模式"
        case .voiceAlwaysOn: "语音常开"
        case .headControl: "头部控制"
        }
    }

    /// 只有「头部控制」档才响应头部手势；「默认模式」与「语音常开」一律仅记日志。
    var enablesHeadControl: Bool {
        self == .headControl
    }
}

/// 头部手势回答武装状态机与动作路由器（纯逻辑，零 CoreMotion / LiveKit 依赖）。
///
/// 规则（2026-12-27 17:08 三档递进规格）：
/// - 「默认模式」与「语音常开」两档：头部手势不触发任何动作、不武装选项卡，一律仅记日志；
/// - 「头部控制」档：四项手势（点头 / 摇头 / 摆头 / 画圈）各自勾选才生效，未勾选仅记日志；
///   - 点头（pitch）：未录音 → 开始说话（`.startTalking`），录音中 → 结束并发送（`.stopTalking`）；
///   - 摇头（yaw）：未录音且有音频在播 → 跳过当前音频（`.skipAudio`）；无音频在播只打日志；
///   - 摆头（roll）：未录音且有选项卡 → 选推荐项 `opts[0]`（`cc.gesture=wobble`，`cc.optl=optl[0]`）；无选项卡只打日志；
///   - 画圈（上→左→下→右 `circleULDR`）：未录音 → 重播（`.replay`）；反方向画圈 `circleURDL` 始终仅打日志；
///   - 录音中照旧禁用摇头、摆头、画圈（防说话晃头误触）；
/// - 选项卡武装：仅在「头部控制」且「摆头」勾选时看选项卡（`wait` 非空且有效 `opts` >= 1），同一 `waitKey` 只发一次，耳机断开暂停不消费。
nonisolated struct HeadGestureAnswerArmer: Sendable {
    struct Target: Sendable, Equatable {
        let room: String
        let waitKey: String
        let wait: String
        let opts: [String]
        let optl: [String]
        let logID: String?
    }

    enum Phase: Sendable, Equatable {
        case idle
        case armed(Target)
    }

    enum Action: Sendable, Equatable {
        case log(String)
        case send(room: String, gesture: HeadGestureKind, text: String, label: String)
        case startTalking(room: String)
        case stopTalking(room: String)
        case replay(room: String)
        case skipAudio(room: String)
    }

    let config: HeadGestureConfig
    private(set) var mode: HeadGestureMode
    private(set) var toggles: HeadGestureToggles
    private(set) var phase: Phase = .idle
    private var consumedKeys: [String] = []
    private let maxConsumedKeys = 64

    init(
        config: HeadGestureConfig = .round2,
        mode: HeadGestureMode = .defaultMode,
        toggles: HeadGestureToggles = .allOn
    ) {
        self.config = config
        self.mode = mode
        self.toggles = toggles
    }

    var isArmed: Bool {
        if case .armed = phase { return true }
        return false
    }

    private var isWobbleArmedAllowed: Bool {
        mode == .headControl && toggles.wobble
    }

    /// 切换模式或四个独立手势勾选（不消费未答选项卡；若离开可武装态则清回 idle）。
    @discardableResult
    mutating func setConfig(mode nextMode: HeadGestureMode, toggles nextToggles: HeadGestureToggles) -> [Action] {
        guard nextMode != mode || nextToggles != toggles else { return [] }
        let modeChanged = nextMode != mode
        mode = nextMode
        toggles = nextToggles
        var actions: [Action] = []
        if modeChanged {
            actions.append(.log("模式切换：\(nextMode.displayName) 手势(\(nextToggles.logSummary))"))
        } else {
            actions.append(.log("手势勾选更新：模式=\(nextMode.displayName) 手势(\(nextToggles.logSummary))"))
        }
        if case let .armed(target) = phase, !isWobbleArmedAllowed {
            disarm(target: target, reason: modeChanged ? "模式切换(\(nextMode.displayName))" : "摆头手势已取消勾选", consume: false, actions: &actions)
        }
        return actions
    }

    @discardableResult
    mutating func setMode(_ next: HeadGestureMode) -> [Action] {
        setConfig(mode: next, toggles: toggles)
    }

    @discardableResult
    mutating func setToggles(_ next: HeadGestureToggles) -> [Action] {
        setConfig(mode: mode, toggles: next)
    }

    private var minOptionCount: Int { 1 }

    mutating func reconcile(
        rooms: [HeadGestureAnswerRoomState],
        headphoneConnected: Bool = true,
        now: TimeInterval = 0
    ) -> [Action] {
        _ = now
        var actions: [Action] = []

        // 1. 若当前不在「头部控制 + 摆头已勾选」，撤掉武装（不消费 waitKey）
        if !isWobbleArmedAllowed {
            if case let .armed(target) = phase {
                disarm(target: target, reason: "当前档位或摆头未启用", consume: false, actions: &actions)
            }
            return actions
        }

        // 2. 检查当前已武装目标是否仍有效（所有非手势原因均不消费 waitKey）
        if case let .armed(target) = phase {
            if let reason = invalidationReason(target: target, rooms: rooms) {
                disarm(target: target, reason: reason, consume: false, actions: &actions)
            } else if !headphoneConnected {
                disarm(target: target, reason: "耳机已断开（暂停，重戴继续）", consume: false, actions: &actions)
            }
        }

        // 3. 空闲且耳机连着时，只要有房间挂着选项卡就立刻武装（不管语音是否在播）
        if case .idle = phase, headphoneConnected {
            let minOpts = minOptionCount
            let candidates: [(HeadGestureAnswerRoomState, Target)] = rooms.compactMap { st in
                guard st.connected, !st.holdingToTalk,
                      let target = Self.makeTarget(from: st, minOptions: minOpts)
                else { return nil }
                guard !consumedKeys.contains(target.waitKey) else { return nil }
                return (st, target)
            }
            let picked = candidates.first(where: { $0.0.isActiveRoom })
                ?? candidates.first(where: { $0.0.voicePlaying })
                ?? candidates.first
            if let (_, target) = picked {
                phase = .armed(target)
                actions.append(.log(
                    "武装开始(\(mode.displayName))：房间=\(target.room) opts=\(target.opts.count) wobble(认可)=「\(target.optl[0])」"
                ))
            }
        }

        return actions
    }

    mutating func handleGesture(
        _ kind: HeadGestureKind,
        rooms: [HeadGestureAnswerRoomState] = [],
        now: TimeInterval = 0
    ) -> [Action] {
        _ = now
        guard kind == .nod || kind == .shake || kind == .wobble || kind == .circleULDR || kind == .circleURDL else { return [] }
        let tag = mode.displayName

        // 默认模式 & 语音常开：所有头部手势一律不触发动作，只记日志
        guard mode == .headControl else {
            return [.log("\(tag)：\(Self.shortChineseName(kind))（仅打日志，不触发动作）")]
        }

        if kind == .circleURDL {
            return [.log("\(tag)：反方向画圈（仅打日志，不触发动作）")]
        }

        // 未勾选该手势：仅打日志，不触发动作
        guard toggles.isEnabled(kind) else {
            return [.log("\(tag)：\(Self.shortChineseName(kind))未勾选（仅打日志，不触发动作）")]
        }

        // 录音中：摇头、摆头、画圈禁用（防说话晃头误触）；点头用于结束并发送
        if let recordingRoom = rooms.first(where: { $0.holdingToTalk })?.room {
            switch kind {
            case .nod:
                return [
                    .log("\(tag)：录音中点头 → 结束并发送（房间=\(recordingRoom)）"),
                    .stopTalking(room: recordingRoom),
                ]
            case .shake:
                return [.log("\(tag)：录音中禁用摇头（忽略，防说话晃头误触）")]
            case .wobble:
                return [.log("\(tag)：录音中禁用摆头（忽略，防说话晃头误触）")]
            case .circleULDR, .circleURDL:
                return [.log("\(tag)：录音中禁用画圈（忽略，防说话晃头误触）")]
            default:
                return []
            }
        }

        switch kind {
        case .nod:
            guard let room = rooms.first(where: { $0.isActiveRoom })?.room
                ?? rooms.first(where: { $0.connected })?.room
                ?? rooms.first?.room
            else {
                return [.log("\(tag)：点头忽略（没有可用房间）")]
            }
            return [
                .log("\(tag)：点头 → 开始说话（房间=\(room)）"),
                .startTalking(room: room),
            ]

        case .wobble:
            guard case let .armed(target) = phase,
                  let text = target.opts.first,
                  let label = target.optl.first
            else {
                return [.log("\(tag)：摆头（无选项卡，忽略）")]
            }
            var actions: [Action] = []
            actions.append(.log(
                "\(tag)：摆头（认可）→ 房间=\(target.room) gesture=wobble "
                + "idx=0/\(target.opts.count) label=「\(label)」 text=「\(text)」"
            ))
            disarm(target: target, reason: "已通过\(tag)摆头选择推荐项", consume: true, actions: &actions)
            actions.append(.send(room: target.room, gesture: .wobble, text: text, label: label))
            return actions

        case .shake:
            guard let room = rooms.first(where: { $0.isActiveRoom && $0.voicePlaying })?.room
                ?? rooms.first(where: { $0.voicePlaying })?.room
            else {
                return [.log("\(tag)：摇头（当前没有音频在播，忽略）")]
            }
            return [
                .log("\(tag)：摇头 → 跳过当前音频（房间=\(room)）"),
                .skipAudio(room: room),
            ]

        case .circleULDR:
            guard let room = rooms.first(where: { $0.isActiveRoom })?.room
                ?? rooms.first(where: { $0.voicePlaying })?.room
                ?? rooms.first(where: { $0.connected })?.room
                ?? rooms.first?.room
            else {
                return [.log("\(tag)：画圈(上左下右)忽略（没有可用房间）")]
            }
            return [
                .log("\(tag)：画圈(上左下右) → 重播当前/最近回复（房间=\(room)）"),
                .replay(room: room),
            ]

        default:
            return []
        }
    }

    private static func shortChineseName(_ kind: HeadGestureKind) -> String {
        switch kind {
        case .nod: "点头"
        case .shake: "摇头"
        case .wobble: "摆头"
        case .circleULDR: "画圈"
        case .circleURDL: "反方向画圈"
        case .tiltLeft: "左歪头"
        case .tiltRight: "右歪头"
        case .chinUp: "抬下巴"
        }
    }

    private func invalidationReason(target: Target, rooms: [HeadGestureAnswerRoomState]) -> String? {
        guard let st = rooms.first(where: { $0.room == target.room }), st.connected else {
            return "房间断开"
        }
        if st.holdingToTalk {
            return "用户按住说话"
        }
        if let newLog = st.logID, let oldLog = target.logID, !newLog.isEmpty, !oldLog.isEmpty, newLog != oldLog {
            return "新一轮开始"
        }
        let w = st.wait.trimmingCharacters(in: .whitespacesAndNewlines)
        if w.isEmpty {
            return st.botOn ? "新一轮开始" : "wait已清除"
        }
        let minOpts = minOptionCount
        guard let nextTarget = Self.makeTarget(from: st, minOptions: minOpts) else {
            return "选项不足\(minOpts)个"
        }
        if nextTarget.waitKey != target.waitKey {
            return "新问题到来"
        }
        return nil
    }

    private mutating func disarm(target: Target, reason: String, consume: Bool, actions: inout [Action]) {
        phase = .idle
        if consume {
            rememberConsumed(target.waitKey)
        }
        actions.append(.log("武装结束：房间=\(target.room) 原因=\(reason)"))
    }

    private mutating func rememberConsumed(_ key: String) {
        if !consumedKeys.contains(key) {
            consumedKeys.append(key)
            if consumedKeys.count > maxConsumedKeys {
                consumedKeys.removeFirst(consumedKeys.count - maxConsumedKeys)
            }
        }
    }

    static func makeTarget(from st: HeadGestureAnswerRoomState, minOptions: Int = 2) -> Target? {
        let w = st.wait.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return nil }
        var cleanOpts: [String] = []
        var cleanOptl: [String] = []
        for (i, rawOpt) in st.opts.enumerated() {
            let opt = rawOpt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !opt.isEmpty, !cleanOpts.contains(opt) else { continue }
            let rawLabel = st.optl.indices.contains(i)
                ? st.optl[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            cleanOpts.append(opt)
            cleanOptl.append(rawLabel.isEmpty ? opt : rawLabel)
        }
        guard cleanOpts.count >= minOptions else { return nil }
        let key = "\(st.room)|\(w)|\(cleanOpts.joined(separator: ","))|\(st.logID ?? "")"
        return Target(room: st.room, waitKey: key, wait: w, opts: cleanOpts, optl: cleanOptl, logID: st.logID)
    }

    private static func fmt(_ v: Double) -> String {
        String(format: "%.1f", v)
    }
}
