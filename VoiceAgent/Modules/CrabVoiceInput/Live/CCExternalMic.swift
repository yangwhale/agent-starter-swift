#if os(iOS)

import AVFoundation
import Foundation
import Observation

/// 外接麦的物理静音键 ＝ 按住说话按钮 —— 动手那一层（只做 iPhone / iPad，Chris 12-21 15:13：Mac 没这个需求）。
/// 规则全在 `CCExternalMicRules`（离线测过）。
///
/// ## 接线
///
/// - 插 / 拔：`CCAudioSessionPolicy` 的路由变化处理调 `routeChanged()`；启动时 `start()` 看一次（开机就插着）。
///   判「插着」＝ 当前输入 ＋ 可选输入里有 USB / Lightning 麦或线路输入（同 `CCInputPickRules` 的 `.external`）。
/// - 插着期间会话不带蓝牙 HFP（`CCAudioSessionPolicy.setExternalMic` → `voiceNoteExternalMic`）：
///   耳机只走 A2DP 出声，输入只走外接麦（Chris 12-21 17:35）。
/// - 进模式：「独占音频」没开就替他开（记下原值，持久化，拔掉恢复）；`CCBackgroundMic.setExternal(true)`
///   让那台常开引擎前台后台都挂着；闲置休眠让路（`CCIdleSleep.externalMicChanged`）。
/// - 检测：`CCBackgroundMic` 的 tap 每块喂给 `Monitor`（音频线程，加锁），出「按下 / 松开」跳回主线程。
/// - 按下 / 松开：调当前房间 `CCVoiceNote.press / release` —— 跟耳机按键、手表同一条路，
///   提示音、暂停播放（`CCPTTPause`）、`cc.voice` 发送、输入框附件全复用，这里不另写一套。
///   这期间录音从常开引擎写文件（`CCVoiceNote.start` 认 `CCBackgroundMic.capturesForExternal`）。
///
/// ## 已知限制
///
/// - **插上时 App 已经在后台 / 锁屏**：常开引擎此刻没挂着的话，后台新起多半失败（iOS 不让后台新开录音），
///   日志写「起不来（外接麦模式：回前台再起）」，回前台自动补起。之前独占音频开着、往后台走时已经挂好的，
///   插上后路由切换会触发重挂 —— 重挂在后台能不能成功**没实测过**（推断可能失败，同样回前台补起）。
/// - 闲置休眠已经睡着（引擎、会话都交还了）再插上：只有回前台才能叫醒（同 `CCIdleSleep` 的规矩）。
/// - 开麦后要连续有声 100 ms 才算按下，再加起录的几十毫秒 ——「叮」之后再开口最稳。
@MainActor
@Observable
final class CCExternalMic {
    static let shared = CCExternalMic()
    /// 音频线程上的零 / 非零检测器（`CCBackgroundMic` 的 tap 喂它）。
    nonisolated static let monitor = Monitor()

    /// 在外接麦模式里（界面读）。
    private(set) var active = false
    /// 检测器状态（界面读：没见过关麦时写「先关麦，再开即说」）。
    private(set) var gateState: CCExternalMicRules.GateState = .waitingForSignal
    /// 外接麦的名字（日志 / 诊断）。
    private(set) var deviceName = ""

    @ObservationIgnored private var mode: CCExternalMicRules.Mode
    /// 当前房间的按住说话（`CCRootView` 跟着当前房间挂，同耳机按键那条）。
    @ObservationIgnored private weak var note: CCVoiceNote?
    @ObservationIgnored private var micOn: () -> Bool = { false }
    /// 开麦触发、还没松开的那一段属于哪个房间（松开只松它，不去碰手指按着的那段）。
    @ObservationIgnored private weak var heldNote: CCVoiceNote?
    /// 同上，给界面看的那份（房间名）。
    private(set) var heldRoom: String?
    @ObservationIgnored private var started = false

    private init() {
        mode = CCExternalMicRules.Mode(managesExclusive: true, savedPrior: CCStore.externalMicPriorExclusive)
    }

    /// 待机文案（nil ＝ 不在模式里）。
    var idleLabel: String? { CCExternalMicRules.idleLabel(modeActive: active, gate: gateState) }

    /// 这个房间正在录的那段是开麦触发的（界面写「关麦发送」）。
    func holds(_ n: CCVoiceNote) -> Bool { heldRoom == n.roomName && n.phase.isHeld }

    func attach(_ note: CCVoiceNote?, micOn: @escaping () -> Bool) {
        self.note = note
        self.micOn = micOn
    }

    /// App 启动、音频会话接管之后调一次：开机就插着的情况在这里进模式。
    func start() {
        guard !started else { return }
        started = true
        evaluate(reason: "启动")
    }

    /// 路由变了（插 / 拔都会来）。
    func routeChanged() {
        guard started else { return }
        evaluate(reason: "路由变化")
    }

    /// 用户自己切了「独占音频」（控制栏 / 菜单）。模式里切过 ⇒ 拔掉时不再改回去。
    func userSetExclusive() {
        mode.userSetExclusive()
        CCStore.externalMicPriorExclusive = mode.priorExclusive
    }

    // MARK: -

    private func evaluate(reason: String) {
        // 闲置休眠或已让出给其他 App 时不因路由抖动重配或重启外接麦常开引擎。
        guard !CCAudioSessionPolicy.shared.idleSuspended, !CCAudioSessionPolicy.shared.isYielded else { return }
        let s = AVAudioSession.sharedInstance()
        let ports = s.currentRoute.inputs + (s.availableInputs ?? [])
        let kinds = ports.map { CCAudioSessionPolicy.inputKind($0.portType) }
        let present = CCExternalMicRules.externalPresent(kinds)
        if present, let p = ports.first(where: { CCAudioSessionPolicy.inputKind($0.portType) == .external }) {
            deviceName = p.portName
        }
        let actions = mode.route(externalPresent: present, exclusive: CCAudioSessionPolicy.shared.headsetControl)
        CCStore.externalMicPriorExclusive = mode.priorExclusive
        // 会话换不带 HFP 的那套（耳机只出声、输入走外接麦，见 `CCInputPickRules` 12-21 17:32）：
        // 插上时**先**换再开独占 —— 独占一开就直接落到外接麦那套，不先进一次带 HFP 的常驻把耳机拉进通话链路；
        // 拔掉时**后**换 —— 先恢复独占原值，免得关独占之前多切一次带 HFP 的会话。
        if present { CCAudioSessionPolicy.shared.setExternalMic(true) }
        defer { if !present { CCAudioSessionPolicy.shared.setExternalMic(false) } }
        guard !actions.isEmpty else { return }
        CCPTTTrace.mark("外接麦（\(reason)）：\(present ? "插着「\(deviceName)」" : "拔了") → \(actions)")
        for a in actions { perform(a) }
    }

    private func perform(_ a: CCExternalMicRules.Mode.Action) {
        switch a {
        case let .setExclusive(on):
            CCAudioSessionPolicy.shared.setHeadsetControl(on, auto: true)
        case .startCapture:
            active = true
            gateState = .waitingForSignal
            CCPTTTrace.mark("外接麦模式：进（模式=\(CCAudioSessionPolicy.shared.voiceMode.label)，常开采集，开麦即说）")
            Self.monitor.setEnabled(true)
            CCBackgroundMic.shared.setExternal(true)
            CCIdleSleep.shared.externalMicChanged(true)
            if !CCBackgroundMic.shared.isRunning {
                CCPTTTrace.mark("⚠️ 外接麦模式：常开引擎没起来，开麦暂时没反应（回前台再起）")
            }
        case .stopCapture:
            active = false
            CCPTTTrace.mark("外接麦模式：出")
            // 正在讲 ⇒ 跟松手一样发出去（先松手，再停引擎：文件由 CCVoiceNote 收尾）。
            if Self.monitor.setEnabled(false) == .release { handle(.release, state: .waitingForSignal) }
            CCBackgroundMic.shared.setExternal(false)
            CCIdleSleep.shared.externalMicChanged(false)
        }
    }

    /// 检测器出事件（主线程）。
    fileprivate func handle(_ e: CCExternalMicRules.Event?, state: CCExternalMicRules.GateState) {
        if state != gateState {
            if state == .waitingForClose, gateState == .waitingForSignal { CCPTTTrace.mark("外接麦：有信号了（发射器连上），等先关一次麦") }
            if state == .armed, gateState == .waitingForClose { CCPTTTrace.mark("外接麦：见到关麦，之后开麦即按下") }
            gateState = state
        }
        guard let e else { return }
        switch e {
        case .press:
            guard active else { return }
            guard let note else {
                CCPTTTrace.mark("外接麦开麦 → 没有连着的房间，不录")
                return
            }
            let before = note.phase.isHeld
            CCAudioSessionPolicy.shared.reclaimIfYielded(source: "外接麦开麦")
            CCPTTTrace.mark("外接麦开麦 → 按下（\(note.roomName)）")
            note.press(micAlwaysOn: micOn())
            if !before, note.phase.isHeld {
                heldNote = note
                heldRoom = note.roomName
            } else {
                CCPTTTrace.mark("外接麦开麦：按下没被接（阶段 \(note.phase)）")
            }
        case .release:
            guard let n = heldNote else {
                CCPTTTrace.mark("外接麦关麦 → 没有开麦触发的那段，不动")
                return
            }
            heldNote = nil
            heldRoom = nil
            CCPTTTrace.mark("外接麦关麦 → 松开（\(n.roomName)）")
            if n.phase.isHeld { n.release() } else { CCPTTTrace.mark("外接麦关麦：那段已经结束了（到最长时长 / 被取消）") }
        }
    }

    // MARK: - 音频线程

    /// tap 回调在音频线程上调 `feed`；开 / 关、重来在主线程。用锁隔开。
    nonisolated final class Monitor: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = false
        private var gate = CCExternalMicRules.Gate()

        /// 开 / 关检测。关的时候正在讲 ⇒ 返回 `.release`（调用方当场处理，不走异步）。
        @discardableResult
        func setEnabled(_ on: Bool) -> CCExternalMicRules.Event? {
            let now = ProcessInfo.processInfo.systemUptime
            return lock.withLock {
                enabled = on
                return gate.reset(at: on ? now : nil, reason: .engineRestart)
            }
        }

        /// 引擎停了 / 重挂：检测从头来，正在讲的那段按松手发出去。
        func restart() {
            let now = ProcessInfo.processInfo.systemUptime
            let (e, on) = lock.withLock { (gate.reset(at: now, reason: .engineRestart), enabled) }
            guard on else { return }
            Self.post(e, .waitingForSignal, ignored: [])
        }

        /// 路由变化（如摘戴 AirPods）：0ms 直接通知音频线程状态机进入稳定期，不等主线程跳转。
        func noteRouteChange(at now: TimeInterval) {
            lock.withLock {
                guard enabled else { return }
                gate.noteRouteChange(at: now)
            }
        }

        /// 常开引擎（重新）启动：进入稳定期，重挂引入的零不算关麦。
        func noteEngineStarted(at now: TimeInterval) {
            lock.withLock {
                guard enabled else { return }
                gate.noteEngineStarted(at: now)
            }
        }

        func feed(_ buffer: AVAudioPCMBuffer) {
            guard let ch = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            let f = buffer.format
            // 交错多声道：所有声道排成一串，按「采样率 × 声道数」数时长（判零不分声道）。
            let n = f.isInterleaved ? Int(buffer.frameLength) * Int(f.channelCount) : Int(buffer.frameLength)
            let rate = f.isInterleaved ? f.sampleRate * Double(f.channelCount) : f.sampleRate
            let now = ProcessInfo.processInfo.systemUptime
            let r: ([CCExternalMicRules.Event], CCExternalMicRules.GateState, Bool, [String])? = lock.withLock {
                guard enabled else { return nil }
                let before = gate.state
                let evs = gate.feed(UnsafeBufferPointer(start: ch[0], count: n), sampleRate: rate, now: now)
                let ignored = gate.drainIgnoredLogs()
                return (evs, gate.state, before != gate.state, ignored)
            }
            guard let r else { return }
            let (evs, state, changed, ignored) = r
            if evs.isEmpty {
                if changed || !ignored.isEmpty { Self.post(nil, state, ignored: ignored) }
            } else {
                for (idx, e) in evs.enumerated() {
                    Self.post(e, state, ignored: idx == 0 ? ignored : [])
                }
            }
        }

        private static func post(_ e: CCExternalMicRules.Event?, _ state: CCExternalMicRules.GateState, ignored: [String]) {
            Task { @MainActor in
                for msg in ignored { CCPTTTrace.mark(msg) }
                CCExternalMic.shared.handle(e, state: state)
            }
        }
    }
}

#endif
