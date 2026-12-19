import Foundation
import LiveKit
#if os(macOS)
    import AppKit
#endif

/// 「用户在看 App」的全局联动 —— 动手那一层。规则和来龙去脉在 `CCAttentionRules`。
///
/// 两件事：
/// - **发**：用户有操作时，给当前房间 bot 的嘴发 `cc.attention`（节流 60 秒）。
///   - Mac：本 App 窗口里的键盘 / 鼠标 / 滚轮（`NSEvent` 本地监听，只看到发给本 App 的事件）＋ 切到前台。
///   - iPhone / iPad：前台时每 60 秒一次（屏幕亮着、App 在前台 ≈ 在看；iOS 会自动锁屏，不会一直亮）＋ 回前台那一下。
///   发消息 / 语音、播放控制不用另外发：服务端收到 `lk.chat` / `cc.voice` / `cc.post` / `cc.playback.*` 时直接记。
/// - **收**：房间里 bot 那张嘴的 `cc.attention` 属性（`CCBotStatus` 转过来）→ 手机的闲置计时起点（`CCIdleSleep`）。
///
/// 老服务端不认这个 RPC：回 1400（方法不存在）—— 错误直接丢，什么都不影响。
@MainActor
final class CCAttention {
    static let shared = CCAttention()

    private weak var rooms: CCRooms?
    private var lastSent: Date?
    private var foregroundTicker: Task<Void, Never>?
    #if os(macOS)
        private var monitor: Any?
    #endif

    private init() {}

    func attach(rooms: CCRooms) {
        self.rooms = rooms
        #if os(macOS)
            // 只是本 App 收到的事件（local monitor），别的 App 里的操作看不到 —— 也不该看到。
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown,
                                                                  .scrollWheel, .otherMouseDown]) { event in
                MainActor.assumeIsolated { CCAttention.shared.userAction("Mac 上的操作") }
                return event
            }
        #endif
    }

    /// App 进 / 出前台（`CCRootView` 跟着 scenePhase 调）。
    func setForeground(_ on: Bool) {
        foregroundTicker?.cancel()
        foregroundTicker = nil
        guard on else { return }
        userAction("回前台")
        #if os(iOS) || os(visionOS)
            foregroundTicker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(CCAttentionRules.minSendGap))
                    guard let self, !Task.isCancelled else { return }
                    self.userAction("前台")
                }
            }
        #endif
    }

    /// 用户动了一下。节流后给当前房间的 bot 发 `cc.attention`。
    func userAction(_ why: String) {
        let now = Date()
        guard CCAttentionRules.shouldSend(lastSent: lastSent, now: now),
              let slot = rooms?.active else { return }
        let room = slot.session.room
        guard room.connectionState == .connected else { return }
        let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: slot.name))
        guard room.remoteParticipants[target] != nil else { return }
        lastSent = now
        Task { @MainActor in
            do {
                CCPowerCount.rpc(slot.name, CCAttentionRules.rpc)
                _ = try await room.localParticipant.performRpc(destinationIdentity: target,
                                                               method: CCAttentionRules.rpc,
                                                               payload: "{}", responseTimeout: 8)
            } catch {
                // 老服务端（1400 方法不存在）/ 网络抖：都无所谓，下一次操作再发。
            }
        }
        _ = why
    }

    /// bot 那张嘴的 `cc.attention` 属性来了（`CCBotStatus.rescan` / 属性回调）。
    func remote(_ raw: String?) {
        guard let t = CCAttentionRules.parse(raw) else { return }
        #if os(iOS)
            CCIdleSleep.shared.noteRemote(at: t)
        #else
            _ = t
        #endif
    }
}
