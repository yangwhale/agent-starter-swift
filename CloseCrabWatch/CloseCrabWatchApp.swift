import SwiftUI
import WatchConnectivity
import WatchKit

/// 手表上的 CloseCrab：只有一颗「按住说话」的大圆按钮 —— **手机说话条的遥控**。
///
/// ## 2026-12-07 17:53 起手表不录音
///
/// Chris：手表麦克风质量差。手表大按钮按下 = 手机说话条按下（手机用当前设备的麦录、变绿、震），
/// 松手 = 手机松手（多录 200 ms 后发）。手表这边只做三件事：
///
/// - 手指一接触就 `sendMessage(pttDown)`，同时本地变绿 ＋ 震（不等手机回话，跟手机按钮一致）
/// - 按住期间每秒 `ping`；手机超过 3.5 秒收不到就自己松手（`pttUp` 丢了的兜底），
///   手机那边还有最长 120 秒自动停
/// - 照手机推回来的录音阶段（`state` 里的 `n`）画按钮，发出去 / 失败各震一下
///
/// 手机连不上：按钮显示「手机没连上」，按了不发。
@main
struct CloseCrabWatchApp: App {
    @State private var model = CCWatchModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            CCWatchTalkView(model: model)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { model.hello() }
                    // 抬腕放下 / 切走时手指可能还「按着」—— 当成松手（手机照常发）。
                    if phase != .active, model.pressing { model.release() }
                }
        }
    }
}

@MainActor
@Observable
final class CCWatchModel {
    /// 手机最近一次说的状态。`nil` = 还没收到过。
    private(set) var phase: CCWatchProtocol.Phase?
    private(set) var room = ""
    private(set) var reachable = false
    /// 录音阶段。按下 / 松手时本地先改（零延迟），之后以手机推回来的为准。
    private(set) var note: CCVoiceNotePhase = .idle
    /// 手指上滑进了取消区（「松开取消」）。
    private(set) var cancelArmed = false
    /// 发出去之后显示的房间名（「已发给 jarvis」）。
    var sentRoom: String { room }

    /// 手指现在按着没有（本地）。
    private(set) var pressing = false

    @ObservationIgnored private var forwarder: CCWatchSideForwarder?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var sendingWatch: Task<Void, Never>?

    init() {
        guard WCSession.isSupported() else { return }
        let f = CCWatchSideForwarder { [weak self] event in
            await self?.handle(event)
        }
        forwarder = f
        WCSession.default.delegate = f
        WCSession.default.activate()
    }

    /// 这颗按钮现在能不能用。不能用时按了也不发，免得假装在工作。
    var canTalk: Bool { reachable && phase != .noRoom }

    func hello() { send(CCWatchProtocol.hello) }

    // MARK: - 手指

    func press() {
        guard !pressing, canTalk, note.acceptsPress else { return }
        pressing = true
        cancelArmed = false
        note = .starting            // 本地先变绿（跟手机按钮同一帧变绿的规矩一样）
        WKInterfaceDevice.current().play(.start)
        send(CCWatchProtocol.pttDown)
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CCWatchProtocol.heartbeatInterval))
                guard let self, self.pressing else { return }
                self.send(CCWatchProtocol.ping)
            }
        }
    }

    /// 取消距离按屏幕高度算，理由见 `CCVoiceNoteRules.cancelFractionWatch`。
    private var cancelThreshold: Double {
        Double(WKInterfaceDevice.current().screenBounds.height) * CCVoiceNoteRules.cancelFractionWatch
    }

    func drag(dy: Double) {
        guard pressing else { return }
        let armed = CCVoiceNoteRules.cancelArmed(current: cancelArmed, dy: dy, threshold: cancelThreshold)
        if armed != cancelArmed {
            cancelArmed = armed
            WKInterfaceDevice.current().play(.click)
        }
    }

    func release() {
        guard pressing else { return }
        pressing = false
        heartbeat?.cancel()
        heartbeat = nil
        if cancelArmed {
            cancelArmed = false
            send(CCWatchProtocol.pttCancel)
            note = .cancelled
            WKInterfaceDevice.current().play(.retry)
        } else {
            send(CCWatchProtocol.pttUp)
            note = .sending
            armSendingTimeout()
        }
    }

    /// 松手后等手机回话。手机在后台被挂起、或者结果消息丢了，手表都会一直「发送中」转圈 ——
    /// 超时就当没发出去，提示一句再回到待机。
    private func armSendingTimeout() {
        sendingWatch?.cancel()
        sendingWatch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(CCWatchProtocol.sendingTimeout))
            guard !Task.isCancelled, let self, self.note == .sending else { return }
            self.note = .failed("手机没回话，可能没发出去")
            WKInterfaceDevice.current().play(.failure)
            try? await Task.sleep(for: .seconds(CCVoiceNoteRules.flashFail))
            if case .failed = self.note { self.note = .idle }
        }
    }

    /// 四个角的播放遥控：发给手机，手机照当前房间的播放器执行。
    func remote(_ kind: String) {
        guard reachable else {
            WKInterfaceDevice.current().play(.failure)
            return
        }
        WKInterfaceDevice.current().play(.click)
        send(kind)
    }

    // MARK: - 收

    private func handle(_ event: CCWatchSideForwarder.Event) {
        switch event {
        case .reachable(let ok):
            reachable = ok
            if ok { hello() } else if pressing { release() }
        case let .state(raw, room, noteRaw):
            if let p = CCWatchProtocol.Phase(rawValue: raw) { phase = p }
            self.room = room
            guard let n = CCWatchProtocol.decodeNote(noteRaw), !pressing || n.isHeld else { return }
            // 结果出来时震一下（发出去 / 失败），跟手机的触感对应。
            if n != note {
                switch n {
                case .sent: WKInterfaceDevice.current().play(.success)
                case .failed: WKInterfaceDevice.current().play(.failure)
                case .tooShort: WKInterfaceDevice.current().play(.directionDown)
                default: break
                }
            }
            note = n
            if n != .sending { sendingWatch?.cancel() }
            if phase == .noRoom, pressing { release() }
        }
    }

    private func send(_ kind: String) {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else {
            if kind == CCWatchProtocol.pttDown {
                pressing = false
                heartbeat?.cancel()
                note = .failed("手机没连上")
                WKInterfaceDevice.current().play(.failure)
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(CCVoiceNoteRules.flashFail))
                    if let self, self.note == .failed("手机没连上") { self.note = .idle }
                }
            }
            return
        }
        s.sendMessage([CCWatchProtocol.kind: kind], replyHandler: nil, errorHandler: Self.logSendError)
    }

    /// nonisolated：系统在自己的队列上回调（见手机端 `CCWatchLink.logSendError` 的说明）。
    nonisolated private static func logSendError(_ error: any Error) {
        print("[CCWatch] 发送失败：\(error.localizedDescription)")
    }
}

/// 手表这边的 WCSession delegate。nonisolated 的理由同手机端 `CCWatchForwarder`。
nonisolated final class CCWatchSideForwarder: NSObject, WCSessionDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case reachable(Bool)
        case state(phase: String, room: String, note: String?)
    }

    private let onEvent: @Sendable (Event) async -> Void

    init(onEvent: @escaping @Sendable (Event) async -> Void) {
        self.onEvent = onEvent
        super.init()
    }

    private func forward(_ e: Event) {
        let f = onEvent
        Task { await f(e) }
    }

    private func take(_ msg: [String: Any]) {
        guard msg[CCWatchProtocol.kind] as? String == CCWatchProtocol.state,
              let p = msg[CCWatchProtocol.phase] as? String else { return }
        forward(.state(phase: p, room: msg[CCWatchProtocol.room] as? String ?? "",
                       note: msg[CCWatchProtocol.noteKey] as? String))
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        if let error { print("[CCWatch] 激活失败：\(error.localizedDescription)") }
        take(session.receivedApplicationContext)
        forward(.reachable(session.isReachable))
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        forward(.reachable(session.isReachable))
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        take(message)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        take(applicationContext)
    }
}
