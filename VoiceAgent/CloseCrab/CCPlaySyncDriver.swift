import AVFoundation
import Foundation
import LiveKit

/// 服务端播放状态的接线（2026-12-15，Chris 11:10：「服务器端维护一个播放状态……其他设备都跟服务器端的播放状态保持一致」）。
/// 规则全在 `CCPlaySync`（离线可测），这里只做三件事：
///
/// - **收**：每个房间挂一个 RoomDelegate 收 `cc.playback.state`；`CCPlaybackRemote.refresh` 改成拉 RPC `cc.playback.state`
///   （也是校时样本）。收到第一包 ＝ 服务端支持，这个房间进入「跟状态走」：`synced(room)`。
/// - **报到**：每次连上（identity 会换）拉一次状态（服务端据此知道这台认状态）、报一遍本机有哪些段
///   （`cc.reply.got {fids, sync}`），服务端才敢让每台各自本地放、重播旧段也能本地放。
/// - **对齐**：状态变了 / 文件到了 / 每秒一次 → `CCPlaySync.reconcile` → 动 `CCLocalReplyPlayer`。
///
/// 操作走 `perform`：每颗键都只发「改状态」的 RPC，本地跟着状态动（`CCLocalReplyPlayer.perform` 在 synced 时转到这里）。
///
/// 老服务端：拉 `cc.playback.state` 报 unsupported method、也不推状态 ⇒ 永远不进 synced，App 照 12-14 的老路走
/// （`CCPlaybackRules` ＋ `CCReplyQueue`）。
@MainActor
final class CCPlaySyncDriver {
    static let shared = CCPlaySyncDriver()

    private struct Room {
        weak var slot: CCRoomSlot?
        var state: CCPlaySync.State?
        var clock = CCPlaySync.Clock()
        /// 拉状态 RPC 回「没这个方法」时本机的 identity：老服务端，这次连接不再试（identity 变了再试）。
        var unsupportedFor = ""
        /// 给哪个本机 identity 报过到（连接换了要重报）。
        var announcedFor = ""
        /// 正在取文件的段（别每秒发一次 `cc.audio`）。
        var fetching: Set<String> = []
        /// 连着拉不到状态的次数。
        var failures = 0
    }

    private var rooms: [String: Room] = [:]
    private var delegates: [String: Delegate] = [:]
    private var ticker: Task<Void, Never>?

    /// 一个房间挂一次（`CCRoomSlot.init` → `CCReplyQueue.register` 里调）。
    func register(slot: CCRoomSlot) {
        let name = slot.name
        rooms[name, default: Room()].slot = slot
        guard delegates[name] == nil else { return }
        let d = Delegate(speaker: "\(name)-speaker") { data in
            let t1 = CCPlaySyncDriver.nowMs()
            Task { @MainActor in CCPlaySyncDriver.shared.ingestPush(room: name, data, receivedAt: t1) }
        }
        delegates[name] = d
        slot.session.room.add(delegate: d)
    }

    /// 这个房间跟服务端状态走（服务端支持，而且这次连接收到过状态）。
    func synced(_ room: String) -> Bool { rooms[room]?.state != nil }

    func state(_ room: String) -> CCPlaySync.State? { rooms[room]?.state }

    // MARK: - 收

    private func ingestPush(room name: String, _ data: Data, receivedAt t1: Double) {
        guard let s = CCPlaySync.parse(data) else { return }
        rooms[name, default: Room()].clock.addPush(server: s.now, received: t1)
        rooms[name]?.unsupportedFor = ""
        apply(room: name, s)
        if let slot = rooms[name]?.slot { Task { await self.ensureAnnounced(slot) } }
    }

    /// 拉一次状态（`CCPlaybackRemote.refresh` 调）。返回 false ＝ 服务端不支持 / 拉不到，调用方走老的 `progress`。
    @discardableResult
    func pull(_ slot: CCRoomSlot) async -> Bool {
        let name = slot.name
        if rooms[name] == nil { rooms[name] = Room(slot: slot) }
        let me = Self.myIdentity(slot)
        if let u = rooms[name]?.unsupportedFor, !u.isEmpty {
            if u == me { return false }
            rooms[name]?.unsupportedFor = ""      // 连接换了（bot 可能升级过）：再试一次
            rooms[name]?.failures = 0
        }
        let t0 = Self.nowMs()
        guard let json = await slot.playback.command(CCPlaySync.rpcState, payload: [:], refresh: false) else {
            // LiveKit 对没注册的方法回 RpcError 1400「Method not supported at destination」（老服务端）。
            // 报错文字认不出来时（SDK 的 localizedDescription 不一定带原文）：同一次连接连着 3 次拉不到也当老服务端。
            rooms[name]?.failures += 1
            if let err = slot.playback.lastError, Self.looksUnsupported(err) || (rooms[name]?.failures ?? 0) >= 3,
               slot.playback.reachable {
                rooms[name]?.unsupportedFor = me
            }
            return false
        }
        let t1 = Self.nowMs()
        rooms[name]?.failures = 0
        guard json["ok"] as? Bool == true, let obj = json["state"] as? [String: Any],
              let s = CCPlaySync.parse(object: obj) else {
            rooms[name]?.unsupportedFor = me
            return false
        }
        let server = (json["now"] as? NSNumber)?.doubleValue ?? s.now
        rooms[name]?.clock.add(sent: t0, server: server, received: t1)
        apply(room: name, s)
        if rooms[name]?.announcedFor != me {
            rooms[name]?.announcedFor = me
            reportInventory(slot)
        }
        return true
    }

    /// 收到推送但这次连接还没报到：拉一次（顺带报到 ＋ 校时）。
    private func ensureAnnounced(_ slot: CCRoomSlot) async {
        guard rooms[slot.name]?.announcedFor != Self.myIdentity(slot) else { return }
        await pull(slot)
    }

    private func apply(room name: String, _ s: CCPlaySync.State) {
        guard CCPlaySync.accept(s, over: rooms[name]?.state) else {
            reconcile(name)               // 同一版（拉回来的）：只校一下位置
            return
        }
        rooms[name]?.state = s
        CCPTTTrace.mark("播放状态 \(name) v\(s.ver)：\(s.fid.isEmpty ? "-" : s.fid) \(s.st.rawValue) \(s.mode)"
            + String(format: " @%.2fs", s.pos) + (s.hold ? " 下一段先停住" : "") + " 排着 \(s.queued)")
        if let slot = rooms[name]?.slot {
            slot.playback.applySynced(view(name) ?? CCPlaySync.remoteView(s, serverNow: s.now))
            // 「待播」撤掉：轮到了 / 不播了的段（服务端队列里没有它了）
            if !s.fid.isEmpty { slot.botStatus.clearQueued(fid: s.fid) }
        }
        reconcile(name)
        startTicker()
    }

    /// 界面用的远程进度（按本机校过的钟往前推）。
    func view(_ room: String) -> CCPlaySync.RemoteView? {
        guard let r = rooms[room], let s = r.state else { return nil }
        return CCPlaySync.remoteView(s, serverNow: r.clock.serverNow(local: Self.nowMs()))
    }

    // MARK: - 对齐

    /// 文件到了（`CCReplyQueue.didStore`）/ 静音切换 / 每秒一次。
    func reconcile(_ name: String) {
        guard let r = rooms[name], let s = r.state, let slot = r.slot else { return }
        let local = CCLocalReplyPlayer.shared
        let mine = local.room == name
        let l = CCPlaySync.Local(fid: mine ? local.fid : nil, playing: mine && local.isPlaying,
                                 pos: mine ? local.currentPosition : 0)
        let acts = CCPlaySync.reconcile(s, local: l, hasFile: CCReplyAudioStore.shared.has(room: name, fid: s.fid),
                                        muted: slot.isMuted, serverNow: r.clock.serverNow(local: Self.nowMs()),
                                        lead: Self.outputLatency())
        guard !acts.isEmpty else { return }
        CCPTTTrace.mark("对齐 \(name)：\(acts)")
        for a in acts {
            switch a {
            case .stopLocal:
                if local.isLoaded(room: name) { local.stop() }
            case let .load(fid, at, paused):
                if !local.play(slot: slot, fid: fid, at: at, paused: paused, duck: false) {
                    CCPTTTrace.mark("对齐 \(name)：本地放不了 \(fid)")
                }
            case let .pauseLocal(at):
                local.pauseLocal()
                local.setPosition(at)
            case let .resumeLocal(at):
                local.setPosition(at)
                local.resumeLocal()
            case let .seekLocal(t):
                local.setPosition(t)
            case let .fetch(fid):
                guard rooms[name]?.fetching.contains(fid) != true else { continue }
                rooms[name]?.fetching.insert(fid)
                Task {
                    _ = await CCHistoryAudio.shared.fetch(slot, kind: .reply, ref: fid)
                    self.rooms[name]?.fetching.remove(fid)
                    self.reconcile(name)
                }
            }
        }
    }

    /// 在放（或本地还装着）时每秒对一次：起播 / 文件到了 / 来电打断后回到同一条时间线上。
    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                let busy = self.rooms.filter { $0.value.state?.st == .playing || CCLocalReplyPlayer.shared.room == $0.key }
                if busy.isEmpty {
                    self.ticker = nil
                    return
                }
                for name in busy.keys where self.synced(name) {
                    self.reconcile(name)
                    if let slot = self.rooms[name]?.slot, let v = self.view(name) { slot.playback.applySynced(v) }
                }
            }
        }
    }

    // MARK: - 操作

    /// 用户按了一颗播放控制（synced 时 `CCLocalReplyPlayer.perform` 转过来）：发改状态的 RPC，本地等状态回来再动。
    func perform(_ intent: CCPlaybackRules.Intent, slot: CCRoomSlot, fid: String?, refreshFirst: Bool) async {
        let name = slot.name
        if refreshFirst || rooms[name]?.state == nil { await pull(slot) }
        guard let s = rooms[name]?.state else { return }
        guard let cmd = CCPlaySync.command(intent, fid: fid, s) else {
            CCPTTTrace.mark("播放控制 \(intent) \(fid ?? "当前段")：状态 \(s.fid) \(s.st.rawValue)，没事可做")
            return
        }
        let (method, payload) = CCPlaySync.rpc(cmd)
        CCPTTTrace.mark("播放控制 \(intent) \(fid ?? "当前段") → \(method) \(payload)")
        let json = await slot.playback.command(method, payload: payload, refresh: false)
        if case let .replay(f) = cmd, json?["ok"] as? Bool != true {
            // 服务端重播缓存没了、也不是每台都有文件：退回老路 —— 本机有就本机放，没有就 `cc.audio` 取回来放（只这台响）。
            CCPTTTrace.mark("重播 \(f)：服务端放不了，退回本机自己放")
            if CCLocalReplyPlayer.shared.play(slot: slot, fid: f) { return }
            if await CCHistoryAudio.shared.fetch(slot, kind: .reply, ref: f) != nil {
                CCLocalReplyPlayer.shared.play(slot: slot, fid: f)
            }
            return
        }
        // 推送一般比这一步先到；没到的话拉一次，界面别等。
        if let s2 = rooms[name]?.state, s2.ver == s.ver { await pull(slot) }
    }

    // MARK: - 报到

    private func reportInventory(_ slot: CCRoomSlot) {
        let fids = CCReplyAudioStore.shared.fids(room: slot.name)
        guard !fids.isEmpty else { return }
        let room = slot.session.room
        let target = Participant.Identity(from: "\(slot.name)-speaker")
        guard room.remoteParticipants[target] != nil else { return }
        let payload = CCPlaySync.inventoryPayload(fids)
        Task {
            do {
                _ = try await room.localParticipant.performRpc(
                    destinationIdentity: target, method: CCReplyQueueRules.rpcGot, payload: payload, responseTimeout: 5)
            } catch {
                print("[CCPlaySync] \(slot.name) 报本机清单失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 小工具

    nonisolated static func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }

    private static func looksUnsupported(_ err: String) -> Bool {
        let e = err.lowercased()
        return e.contains("not supported") || e.contains("unsupported") || e.contains("1400")
    }

    private static func myIdentity(_ slot: CCRoomSlot) -> String {
        slot.session.room.localParticipant.identity?.stringValue ?? ""
    }

    /// 本机出声比播放器位置晚多少（蓝牙耳机一两百毫秒）。Mac 上拿不到，当 0。
    private static func outputLatency() -> Double {
        #if os(iOS)
            min(max(AVAudioSession.sharedInstance().outputLatency, 0), 0.5)
        #else
            0
        #endif
    }

    private final class Delegate: NSObject, RoomDelegate, @unchecked Sendable {
        private let speaker: String
        private let onState: @Sendable (Data) -> Void

        init(speaker: String, onState: @escaping @Sendable (Data) -> Void) {
            self.speaker = speaker
            self.onState = onState
            super.init()
        }

        nonisolated func room(_ room: Room, participant: RemoteParticipant?,
                              didReceiveData data: Data, forTopic topic: String,
                              encryptionType: EncryptionType) {
            guard topic == CCPlaySync.topic, participant?.identity?.stringValue == speaker else { return }
            onState(data)
        }
    }
}
