#if os(iOS)
import LiveKit
import Observation

/// 「从 app 界面以外开麦」的**唯一入口**：手表按住说话、锁屏卡片点一下开 / 闭麦，都走这里。
///
/// 底下就是现成的 `micPolicy.beginHold / endHold`（松手照留 900ms 尾巴，见
/// `CCMicPolicy.releaseTailMs`），跟 Mac 全局热键（`CCMacHotkey.apply`）同一个用法 ——
/// 这里只多做三件事：
///
/// 1. **按住时记下是哪个房间**，松手松同一个。中途切了房间也不会去松别人的。
/// 2. **多个来源叠加**：手表按着、又在锁屏卡片上点了开麦，两边都放手才闭麦。
///    不叠加的话，一边松手会把另一边正在说的话掐断。
/// 3. **「通了没」算好放在 `phase` 上**（`@Observable`），卡片和手表都订阅它，不各算一份。
///    判据跟 `CCTalkBar.isLive` 同一条：接管了音频会话时要等引擎真的在采集，
///    没接管时看轨道开没开。
///
/// ⚠️ `localMedia.isMicrophoneEnabled` 是 `ObservableObject` 的 `@Published`，
/// `withObservationTracking` 追不到它 —— 所以按住期间每 100ms 自己看一次，变了就写进 `phase`。
@MainActor
@Observable
final class CCRemoteMic {
    static let shared = CCRemoteMic()
    private init() {}

    enum Phase: String, Sendable {
        /// 没人按着。
        case off
        /// 按下去了，麦还没真的在采集 —— 「先别说话」。
        case warming
        /// 真的通了。
        case live
    }

    private(set) var phase: Phase = .off
    /// 按着的是哪个房间（`phase != .off` 时才有）。
    private(set) var room: String?

    @ObservationIgnored private weak var rooms: CCRooms?
    @ObservationIgnored private weak var heldSlot: CCRoomSlot?
    @ObservationIgnored private var sources: Set<String> = []
    @ObservationIgnored private var watcher: Task<Void, Never>?

    func attach(rooms: CCRooms) {
        self.rooms = rooms
    }

    /// 当前房间连着没有（没有就别让按钮假装能用）。
    var activeRoomConnected: Bool { rooms?.active?.isConnected == true }

    func isHeld(by source: String) -> Bool { sources.contains(source) }

    /// 按下。返回 false ＝ 没有连着的房间，什么都没做。
    @discardableResult
    func begin(source: String) -> Bool {
        if sources.isEmpty {
            guard let slot = rooms?.active, slot.isConnected else {
                print("[CCRemoteMic] \(source) 按下：没有连着的房间")
                return false
            }
            heldSlot = slot
            room = slot.name
            slot.micPolicy.beginHold(isMicrophoneEnabled: slot.localMedia.isMicrophoneEnabled)
            print("[CCRemoteMic] \(source) 按下 → \(slot.name) beginHold")
            refresh()
            startWatcher()
        }
        sources.insert(source)
        return true
    }

    /// 松手。最后一个来源放手时才真的 endHold。
    func end(source: String, reason: String = "松手") {
        guard sources.remove(source) != nil else { return }
        guard sources.isEmpty else {
            print("[CCRemoteMic] \(source) \(reason)，还有 \(sources.sorted()) 按着，不闭麦")
            return
        }
        heldSlot?.micPolicy.endHold()
        print("[CCRemoteMic] \(source) \(reason) → \(heldSlot?.name ?? "?") endHold")
        heldSlot = nil
        room = nil
        watcher?.cancel()
        watcher = nil
        phase = .off
    }

    private func refresh() {
        guard let slot = heldSlot else { return }
        let next: Phase = Self.isLive(slot) ? .live : .warming
        if next != phase {
            if next == .live { print("[CCRemoteMic] 通了（\(slot.name)）") }
            phase = next
        }
    }

    private func startWatcher() {
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !self.sources.isEmpty else { return }
                self.refresh()
            }
        }
    }

    /// 跟 `CCTalkBar.isLive` 同一条判据 —— 改那边记得改这边。
    static func isLive(_ slot: CCRoomSlot) -> Bool {
        if CCAudioSessionPolicy.isEnabled {
            return slot.localMedia.isMicrophoneEnabled && CCAudioSessionPolicy.shared.isCapturing
        }
        return slot.localMedia.isMicrophoneEnabled
    }
}
#endif
