import Foundation
import LiveKit

/// 回复语音本地按序播放（2026-12-14）。规则全在 `CCReplyQueueRules`（离线可测），这里只接线：
///
/// - 收 `cc.reply.turn` / `cc.reply.stop` 数据包（每个房间挂一个 RoomDelegate）；
/// - 完整音频提前推到了（`CCReplyAudioStore` 收到带 `pre=1` 的 `cc.reply-audio`、写完盘）→ 回 RPC `cc.reply.got`，
///   服务端据此知道这台 App 能本地播；
/// - 轮到 `local` 的段用 `CCLocalReplyPlayer` 放本地文件（气泡上的暂停 / ±10 秒 / 重播自然都作用在本地文件上），
///   放完回 RPC `cc.reply.done`，服务端才轮下一段；
/// - 打断：停掉正在放的、丢掉排着的。
///
/// 老服务端不发 `cc.reply.turn`，这里就一直空着 —— 跟原来的直播行为一样。
/// 静音的房间（`isMuted`）不放：跟直播时听不见一样，排着的直接回 done。
@MainActor
final class CCReplyQueue {
    static let shared = CCReplyQueue()

    private var queues: [String: CCReplyQueueRules.Queue] = [:]
    private var slots: [String: WeakSlot] = [:]
    /// 强持有 delegate（`Room.add(delegate:)` 是弱引用）。
    private var delegates: [String: Delegate] = [:]
    /// 委托挂在哪个 `LiveKit.Room` 上（槽位重建会换 Room）。
    private var attached: [String: ObjectIdentifier] = [:]
    private var ticker: Task<Void, Never>?
    /// 服务端说「用户暂停着，这段装好先停住」的段（`cc.reply.turn` 带 `paused`）。轮到放时取走。
    private var heldStart: Set<String> = []

    private struct WeakSlot { weak var slot: CCRoomSlot? }

    /// 一个房间挂一次（`CCRoomSlot.init` 里调）。
    func register(slot: CCRoomSlot) {
        let name = slot.name
        slots[name] = WeakSlot(slot: slot)
        // 槽位重建（Mac 侧栏里把房间勾掉再勾上）会换一个新的 Room 对象：委托要挂到新的上，不能只看「挂过没有」（2026-12-15）。
        let room = slot.session.room
        if attached[name] == ObjectIdentifier(room) { return }
        let d = delegates[name] ?? Delegate(
            speaker: "\(name)-speaker",
            onTurn: { data in Task { @MainActor in CCReplyQueue.shared.ingestTurn(room: name, data) } },
            onStop: { data in Task { @MainActor in CCReplyQueue.shared.ingestStop(room: name, data) } })
        delegates[name] = d
        attached[name] = ObjectIdentifier(room)
        room.add(delegate: d)
    }

    /// 服务端说轮到 App 本地播、此刻在放（含暂停）的那段。播放控制据此知道「服务端也在等这段」（`CCPlaybackRules.serverTracks`）。
    func currentFid(room: String) -> String? { queues[room]?.current?.fid }

    /// 完整音频写完盘了（`CCReplyAudioStore` 调）。提前推来的（`pre`）回 got，再看能不能接着放。
    func didStore(room: String, fid: String, pre: Bool) {
        let synced = CCPlaySyncDriver.shared.synced(room)
        if pre || synced { rpc(room: room, method: CCReplyQueueRules.rpcGot, fid: fid) }
        if synced {
            CCPlaySyncDriver.shared.reconcile(room)     // 服务端状态说本地放、就等这个文件
            return
        }
        pump(room)
    }

    // MARK: - 收包

    private func ingestTurn(room: String, _ data: Data) {
        guard let t = CCReplyQueueRules.parseTurn(data) else { return }
        // 合成失败 / 不播了（跳过、暂停着发了新消息）：气泡上的「待播」撤掉（这段不会自动响了；文件在的话点播放能听）。
        if t.mode == .none || t.mode == .skip { slots[room]?.slot?.botStatus.clearQueued(fid: t.fid) }
        // 跟服务端状态走的房间（2026-12-15）：本地放不放、从哪放只看 `cc.playback.state`（`CCPlaySyncDriver`），这条只留日志。
        if CCPlaySyncDriver.shared.synced(room) {
            CCPTTTrace.mark("回复语音轮到 \(t.fid)（\(t.mode.rawValue)，跟服务端状态走）")
            return
        }
        if t.mode == .local, t.paused { heldStart.insert(t.fid) }
        var q = queues[room] ?? CCReplyQueueRules.Queue()
        // 不播了（跳过本段 —— 可能是另一台设备按的；或者暂停着用户发了新消息）：正在放 / 停着的就是它就停掉。
        let ended = t.mode == .skip ? q.skip(t.fid) : []
        q.receive(t, now: Date())
        queues[room] = q
        CCPTTTrace.mark("回复语音轮到 \(t.fid)（\(t.mode.rawValue)\(t.paused ? "，先停住" : "")）")
        run(ended, room: room)
        pump(room)
    }

    private func ingestStop(room: String, _ data: Data) {
        guard CCReplyQueueRules.parseStop(data) != nil else { return }
        if CCPlaySyncDriver.shared.synced(room) { return }     // 状态会变成空闲，本地跟着停
        var q = queues[room] ?? CCReplyQueueRules.Queue()
        let acts = q.stop()
        queues[room] = q
        heldStart.removeAll()
        CCPTTTrace.mark("回复语音打断：\(room) 停本地、丢掉排着的")
        run(acts, room: room)
        // 本地停着的那段（直播段暂停时装到本地停住的那份）也一并结束，按钮回到「播放」——
        // 服务端发 stop 要么是用户开口打断，要么是暂停着用户发了新消息（12-14 22:49）：停着的都不该再留着。
        let local = CCLocalReplyPlayer.shared
        if local.isLoaded(room: room), !local.isPlaying { local.stop() }
    }

    // MARK: - 推进

    private func pump(_ room: String) {
        guard var q = queues[room], !q.isEmpty else { return }
        guard let slot = slots[room]?.slot else {
            queues[room] = nil
            return
        }
        if slot.isMuted {
            // 静音的房间：跟直播时一样听不见，排着的全部回 done，服务端接着轮。
            var acts = q.pending.map { CCReplyQueueRules.Action.done($0.fid) }
            if let c = q.current { acts.append(.done(c.fid)) }
            queues[room] = CCReplyQueueRules.Queue()
            run(acts, room: room)
            return
        }
        let local = CCLocalReplyPlayer.shared
        let acts = q.step(now: Date(), playerBusy: local.isPlaying,
                          loaded: local.room == room ? local.fid : nil,
                          hasFile: { CCReplyAudioStore.shared.has(room: room, fid: $0) })
        queues[room] = q
        run(acts, room: room)
        startTicker()
    }

    private func run(_ acts: [CCReplyQueueRules.Action], room: String) {
        for a in acts {
            switch a {
            case let .play(fid):
                // 暂停刚按在两段之间时，这段装好先停住（`startQueued`，Chris 12-14 21:51 之后）。
                let held = heldStart.remove(fid) != nil
                guard let slot = slots[room]?.slot,
                      CCLocalReplyPlayer.shared.startQueued(slot: slot, fid: fid, serverHeld: held) else {
                    var q = queues[room] ?? CCReplyQueueRules.Queue()
                    let more = q.playFailed(fid)
                    queues[room] = q
                    run(more, room: room)
                    continue
                }
                CCPTTTrace.mark("回复语音本地放 \(fid)")
            case let .done(fid):
                rpc(room: room, method: CCReplyQueueRules.rpcDone, fid: fid)
            case let .stopPlayer(fid):
                if CCLocalReplyPlayer.shared.isLoaded(room: room, fid: fid) { CCLocalReplyPlayer.shared.stop() }
            }
        }
    }

    /// 有段在排 / 在放时每 0.25 秒推一下（放完了没回调，靠这里发现；等文件也靠这里）。都空了就停。
    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                let busy = self.queues.filter { !$0.value.isEmpty }.map(\.key)
                if busy.isEmpty {
                    self.ticker = nil
                    return
                }
                for r in busy { self.pump(r) }
            }
        }
    }

    private func rpc(room: String, method: String, fid: String) {
        guard let lkRoom = slots[room]?.slot?.session.room else { return }
        let target = Participant.Identity(from: "\(room)-speaker")
        guard lkRoom.remoteParticipants[target] != nil else { return }
        let payload = CCReplyQueueRules.rpcPayload(fid: fid)
        Task {
            do {
                CCPowerCount.rpc(room, method)
                _ = try await lkRoom.localParticipant.performRpc(
                    destinationIdentity: target, method: method, payload: payload, responseTimeout: 5)
            } catch {
                // 老服务端没注册这两个方法：报 unsupported method，不要紧（老服务端本来就只走直播）。
                print("[CCReplyQueue] \(room) \(method) \(fid) 失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - RoomDelegate 转发

    private final class Delegate: NSObject, RoomDelegate, @unchecked Sendable {
        private let speaker: String
        private let onTurn: @Sendable (Data) -> Void
        private let onStop: @Sendable (Data) -> Void

        init(speaker: String, onTurn: @escaping @Sendable (Data) -> Void, onStop: @escaping @Sendable (Data) -> Void) {
            self.speaker = speaker
            self.onTurn = onTurn
            self.onStop = onStop
            super.init()
        }

        nonisolated func room(_ room: Room, participant: RemoteParticipant?,
                              didReceiveData data: Data, forTopic topic: String,
                              encryptionType: EncryptionType) {
            // 只认 bot 那张嘴（`<房间名>-speaker`）发的。
            guard participant?.identity?.stringValue == speaker else { return }
            if topic == CCReplyQueueRules.turnTopic {
                onTurn(data)
            } else if topic == CCReplyQueueRules.stopTopic {
                onStop(data)
            }
        }
    }
}
