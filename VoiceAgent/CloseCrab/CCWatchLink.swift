#if os(iOS) && canImport(WatchConnectivity)
import LiveKit
import WatchConnectivity

/// 手表上的「按住说话」—— 手机这一半。
///
/// 手表只是又一个外部触发源，跟 Mac 的全局热键（`CCMacHotkey.apply`）同一个用法：
/// 按下 → 当前房间 `micPolicy.beginHold`，松手 → `endHold`（**900ms 尾巴照留**，
/// 那是给模型判断「说完了」的静音，见 `CCMicPolicy.releaseTailMs`）。不另起一套开麦逻辑。
///
/// 「真的通了」的判据原来跟手机说话条（`CCTalkBar.isLive`）共用一份；2026-12-07 说话条改成
/// 录一段发 bot（`CCVoiceNote`）后那份删了，这里是唯一一份：接管了音频会话时要等引擎真的在采集，
/// 没接管时看轨道开没开。状态一变就推给手表，手表据此变绿 + 震一下。
///
/// ## 不改「不说话时让出麦克风」
/// `CCStore.releaseMicWhenIdle` 照旧默认开 —— Chris 2026-11-30：一直占麦费电，
/// 宁可按下去多等一会儿。所以按下之后有一段「连接中」（`.warming`），这是**故意的**。
///
/// ## 防卡死
/// 手表按住期间每秒发一次 `ping`。手机超过 `heartbeatTimeout` 收不到，或者手表变得不可达，
/// 就自己松手 —— 不然 `end` 丢了的话麦克风会一直开着。
@MainActor
final class CCWatchLink {
    static let shared = CCWatchLink()

    private weak var rooms: CCRooms?
    /// 系统只弱引用 delegate，这里持有它。
    private var forwarder: CCWatchForwarder?

    /// 手表那边按着没有（以手机收到的为准）。
    private var holding = false
    /// 按下时是哪个房间 —— 松手要松**同一个**，中途切了房间也不能去松别人的。
    private weak var heldSlot: CCRoomSlot?
    private var lastPing = Date.distantPast
    private var watchdog: Task<Void, Never>?
    private var lastPushed: CCWatchProtocol.Phase?
    private var seq = 0

    func attach(rooms: CCRooms) {
        guard WCSession.isSupported() else { return }
        self.rooms = rooms
        let f = CCWatchForwarder { [weak self] event in
            await self?.handle(event)
        }
        forwarder = f
        WCSession.default.delegate = f
        WCSession.default.activate()
    }

    // MARK: - 收

    private func handle(_ event: CCWatchForwarder.Event) {
        switch event {
        case .command(CCWatchProtocol.begin): begin()
        case .command(CCWatchProtocol.end): end(reason: "松手")
        case .command(CCWatchProtocol.ping): lastPing = .now
        case .command(CCWatchProtocol.hello): push(force: true)
        case .command: break
        case .reachable(let ok):
            if !ok, holding { end(reason: "手表不可达") }
            if ok { push(force: true) }
        }
    }

    private func begin() {
        guard let slot = rooms?.active, slot.isConnected else {
            print("[CCWatchLink] 按下：没有连着的房间")
            push(force: true)
            return
        }
        lastPing = .now
        if holding { return }
        holding = true
        heldSlot = slot
        slot.micPolicy.beginHold(isMicrophoneEnabled: slot.localMedia.isMicrophoneEnabled)
        print("[CCWatchLink] 按下 → \(slot.name) beginHold")
        push(force: true)
        startWatchdog()
    }

    private func end(reason: String) {
        guard holding else { return }
        holding = false
        heldSlot?.micPolicy.endHold()
        print("[CCWatchLink] \(reason) → \(heldSlot?.name ?? "?") endHold")
        heldSlot = nil
        watchdog?.cancel()
        watchdog = nil
        push(force: true)
    }

    /// 按住期间：盯「通没通」推给手表，顺便查心跳。
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.holding else { return }
                if Date.now.timeIntervalSince(self.lastPing) > CCWatchProtocol.heartbeatTimeout {
                    self.end(reason: "心跳超时")
                    return
                }
                self.push(force: false)
            }
        }
    }

    // MARK: - 判

    private func currentPhase() -> (CCWatchProtocol.Phase, String) {
        if holding, let slot = heldSlot {
            return (Self.isLive(slot) ? .live : .warming, slot.name)
        }
        guard let slot = rooms?.active, slot.isConnected else { return (.noRoom, "") }
        return (.idle, slot.name)
    }

    /// 开麦「真的通了」。原来跟 `CCTalkBar.isLive` 是同一条，那边 2026-12-07 改成录一段后已删。
    private static func isLive(_ slot: CCRoomSlot) -> Bool {
        if CCAudioSessionPolicy.isEnabled {
            return slot.localMedia.isMicrophoneEnabled && CCAudioSessionPolicy.shared.isCapturing
        }
        return slot.localMedia.isMicrophoneEnabled
    }

    // MARK: - 发

    private func push(force: Bool) {
        let (phase, room) = currentPhase()
        guard force || phase != lastPushed else { return }
        if phase == .live, lastPushed != .live {
            print("[CCWatchLink] 通了 → 推 live")
        }
        lastPushed = phase
        seq += 1
        let msg: [String: Any] = [
            CCWatchProtocol.kind: CCWatchProtocol.state,
            CCWatchProtocol.phase: phase.rawValue,
            CCWatchProtocol.room: room,
            CCWatchProtocol.seq: seq,
        ]
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        if session.isReachable {
            session.sendMessage(msg, replyHandler: nil, errorHandler: Self.logSendError)
        } else {
            // 手表 app 没在前台：留一份最新状态，它下次打开就能读到。
            try? session.updateApplicationContext(msg)
        }
    }

    /// **必须 nonisolated**：系统在自己的队列上回调。写成闭包字面量的话，
    /// 在默认 MainActor 隔离下它会被推断成主线程隔离，一被后台调用就撞断言
    /// （跟 2026-10-06 通知按钮那次崩溃同一类）。
    nonisolated private static func logSendError(_ error: any Error) {
        print("[CCWatchLink] 发给手表失败：\(error.localizedDescription)")
    }
}

/// WCSession 的 delegate。**整个类型 nonisolated**：系统在自己的后台队列上回调，
/// 要是让 MainActor 的 `CCWatchLink` 自己当 delegate，遵循会被推断成主线程隔离，
/// 回调被当成主线程的来跑就会撞断言。这里只把消息抠成纯字符串，再交给一个
/// `@Sendable` 闭包自己 `await` 进 MainActor（`CCAskNotifyDelegate` 同一个套路）。
nonisolated final class CCWatchForwarder: NSObject, WCSessionDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case command(String)
        case reachable(Bool)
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

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        if let error { print("[CCWatchLink] 激活失败：\(error.localizedDescription)") }
        forward(.reachable(session.isReachable))
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    /// 换了一块手表：重新激活才能跟新表说话。
    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        forward(.reachable(session.isReachable))
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let k = message[CCWatchProtocol.kind] as? String else { return }
        forward(.command(k))
    }
}
#endif
