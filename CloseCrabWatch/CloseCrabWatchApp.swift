import SwiftUI
import WatchConnectivity
import WatchKit

/// 手表上的 CloseCrab：只有一颗「按住说话」的大圆按钮。
///
/// 手表不判断任何事 —— 开不开得了麦、通没通，全由手机说了算（`CCWatchLink`），
/// 手表只负责把手指的按下 / 抬起发过去，再照手机回报的状态画按钮。
@main
struct CloseCrabWatchApp: App {
    @State private var model = CCWatchModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            CCWatchTalkView(model: model)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { model.hello() }
                    // 抬腕放下 / 切走时手指可能还「按着」—— 当成松手，别让手机一直开着麦。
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
    /// 手指现在按着没有（本地，立刻反映，不等手机）。
    private(set) var pressing = false

    @ObservationIgnored private var forwarder: CCWatchSideForwarder?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?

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

    func press() {
        guard !pressing, canTalk else { return }
        pressing = true
        send(CCWatchProtocol.begin)
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CCWatchProtocol.heartbeatInterval))
                guard let self, self.pressing else { return }
                self.send(CCWatchProtocol.ping)
            }
        }
    }

    func release() {
        guard pressing else { return }
        // 按钮立刻弹回去，不等手机 —— 手机那边自己留 900ms 尾巴。
        pressing = false
        heartbeat?.cancel()
        heartbeat = nil
        send(CCWatchProtocol.end)
    }

    private func handle(_ event: CCWatchSideForwarder.Event) {
        switch event {
        case .reachable(let ok):
            reachable = ok
            if ok { hello() } else if pressing { release() }
        case .state(let raw, let room):
            guard let p = CCWatchProtocol.Phase(rawValue: raw) else { return }
            let wasLive = phase == .live
            phase = p
            self.room = room
            // 按着、而且刚变成「通了」：震一下，提示可以开口。
            if pressing, p == .live, !wasLive {
                WKInterfaceDevice.current().play(.start)
            }
            // 手机那边房间没了：别让手指还以为在说话。
            if pressing, p == .noRoom { release() }
        }
    }

    private func send(_ kind: String) {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else { return }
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
        case state(phase: String, room: String)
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
        forward(.state(phase: p, room: msg[CCWatchProtocol.room] as? String ?? ""))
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
