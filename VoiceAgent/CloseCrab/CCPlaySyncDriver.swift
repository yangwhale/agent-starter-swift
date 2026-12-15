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
/// 老服务端：拉 `cc.playback.state` **明确**报 unsupported method、也不推状态 ⇒ 不进 synced，App 照 12-14 的老路走
/// （`CCPlaybackRules` ＋ `CCReplyQueue`）。拉不到（超时、bot 正在重启）不算老服务端，15 秒后再试，
/// bot 那张嘴重新进房间就立刻再试（`CCPlaySync.Probe`，2026-12-15 13:27 的教训）。
///
/// ## 2026-12-15 13:27 Chris：「手机点了以后，MacBook 那边体现不出来」—— 两处一起造成
///
/// 1. **推送一直没收到（两台都是）。** 下面那个 RoomDelegate 方法原来写成 `func room(_ room: Room, ...)`，
///    而本类里有个同名的嵌套 `private struct Room`（房间账本）把 `LiveKit.Room` 遮住了 —— 参数类型不对，
///    这个方法就**不是** `RoomDelegate` 的那条可选要求，SDK 一次都没调过它；协议方法全是可选的，所以编译照过。
///    Mac 能跟上全靠聊天页每秒一次的拉状态（日志里收到状态的延迟 0.1–1 秒不等、tiemu 那段晚了 21 秒，都是轮询的样子）。
///    现在账本改名 `Entry`，委托方法写全 `LiveKit.Room`；`Tests/CCPlaySyncSymmetryTests.swift` 外加
///    `tools/check-room-delegates.py` 钉住「实现 RoomDelegate 的文件里不许有遮住 `Room` 的类型」。
/// 2. **手机被锁在老路上。** iPhone 13:23:34 装好拉起，13:23:44 拉状态撞上 jarvis 重启失败，被记成「老服务端」，
///    而且按这次连接的 identity 锁死 —— bot 重启 App 不重连、identity 不变，新服务端起来以后手机也永不再试；
///    推送又收不到（第 1 条），手机就一直没进「跟状态走」。之后手机上的重播 / 暂停全走老路 `localPlay` / `localPause`：
///    只动手机自己的播放器，一个 RPC 都没发，服务端状态没变、Mac 当然没反应（iPhone 日志 13:24:00–13:26:26 六下）。
@MainActor
final class CCPlaySyncDriver {
    static let shared = CCPlaySyncDriver()

    /// 一个房间的账。⚠️ **别叫 `Room`**：会遮住 `LiveKit.Room`，下面委托方法的签名就对不上了（见类注释第 1 条）。
    private struct Entry {
        weak var slot: CCRoomSlot?
        /// 收推送 / 拉状态 / 要不要再试 / 要不要报到（纯逻辑，`CCPlaySync.Link`）。
        var link = CCPlaySync.Link()
        /// 正在取文件的段（别每秒发一次 `cc.audio`）。
        var fetching: Set<String> = []
    }

    private var rooms: [String: Entry] = [:]
    private var delegates: [String: Delegate] = [:]
    /// 委托挂在哪个 `LiveKit.Room` 上。槽位重建（Mac 侧栏里把房间勾掉再勾上）会换一个新的 Room 对象，要挂到新的上。
    private var attached: [String: ObjectIdentifier] = [:]
    private var ticker: Task<Void, Never>?

    /// 一个房间挂一次（`CCRoomSlot.init` → `CCReplyQueue.register` 里调）。
    func register(slot: CCRoomSlot) {
        let name = slot.name
        rooms[name, default: Entry()].slot = slot
        let room = slot.session.room
        if attached[name] == ObjectIdentifier(room) { return }
        let d = delegates[name] ?? Delegate(
            room: name,
            onState: { data in
                let t1 = CCPlaySyncDriver.nowMs()
                Task { @MainActor in CCPlaySyncDriver.shared.ingestPush(room: name, data, receivedAt: t1) }
            },
            onSpeakerJoined: { Task { @MainActor in CCPlaySyncDriver.shared.speakerJoined(room: name) } })
        delegates[name] = d
        attached[name] = ObjectIdentifier(room)
        room.add(delegate: d)
    }

    /// 这个房间跟服务端状态走（服务端支持，而且这次连接收到过状态）。
    func synced(_ room: String) -> Bool { rooms[room]?.link.synced ?? false }

    func state(_ room: String) -> CCPlaySync.State? { rooms[room]?.link.state }

    /// 服务端此刻按老服务端对待吗（明确说过没有 `cc.playback.state`、还没到重试时间）。只有这时按键才走老路。
    func isLegacy(_ room: String) -> Bool {
        rooms[room]?.link.route(now: Self.nowMs()) == .legacy
    }

    // MARK: - 收

    private func ingestPush(room name: String, _ data: Data, receivedAt t1: Double) {
        let took = rooms[name, default: Entry()].link.pushed(data, receivedAt: t1)
        if took == .garbage { CCPTTTrace.mark("播放状态推送 \(name)：看不懂，丢掉（\(data.count) 字节）") }
        adopt(name, took, via: "推送")
        if let slot = rooms[name]?.slot { Task { await self.ensureAnnounced(slot) } }
    }

    /// bot 那张嘴（`<房间>-speaker`）重新进了房间 ＝ 服务端换过进程（重启 / 升级）：之前「不支持」的结论作废、
    /// 服务端那边「谁认状态、谁有哪些文件」的账也没了 —— 马上重拉一次、重新报到（App 没重连，identity 没变，不然没人报）。
    private func speakerJoined(room name: String) {
        rooms[name, default: Entry()].link.speakerJoined()
        CCPTTTrace.mark("播放状态 \(name)：bot 重新进了房间，重拉状态、重新报到")
        if let slot = rooms[name]?.slot { Task { await self.pull(slot) } }
    }

    /// 拉一次状态（`CCPlaybackRemote.refresh` 调）。返回 false ＝ 服务端不支持 / 拉不到，调用方走老的 `progress`。
    @discardableResult
    func pull(_ slot: CCRoomSlot) async -> Bool {
        let name = slot.name
        if rooms[name] == nil { rooms[name] = Entry(slot: slot) }
        let t0 = Self.nowMs()
        guard rooms[name]?.link.shouldPull(now: t0) == true else { return false }
        guard let json = await slot.playback.command(CCPlaySync.rpcState, payload: [:], refresh: false) else {
            // 只有服务端**明确**回「没这个方法」（LiveKit RpcError 1400）才记成老服务端，而且 15 秒后再试。
            // 超时、bot 正在重启、speaker 不在都不算 —— 原来「连着 3 次拉不到也当老服务端、这次连接不再试」
            // 把 13:23:44 撞上 jarvis 重启的 iPhone 锁死在老路上（见类注释第 2 条）。
            let err = slot.playback.lastError
            if rooms[name]?.link.pullFailed(error: err, reachable: slot.playback.reachable, now: Self.nowMs()) == true {
                CCPTTTrace.mark("播放状态 \(name)：服务端说没有 cc.playback.state（\(err ?? "")），按老服务端走，15 秒后再试")
            }
            return false
        }
        let t1 = Self.nowMs()
        guard let tk = rooms[name]?.link.pulled(json, sent: t0, received: t1), tk != .garbage else {
            CCPTTTrace.mark("播放状态 \(name)：拉回来的看不懂，下次再试")
            return false
        }
        adopt(name, tk, via: "拉取")
        if rooms[name]?.link.claimAnnounce(me: Self.myIdentity(slot)) == true { reportInventory(slot) }
        return true
    }

    /// 收到推送但这次连接还没报到：拉一次（顺带报到 ＋ 校时）。
    private func ensureAnnounced(_ slot: CCRoomSlot) async {
        guard rooms[slot.name]?.link.announcedFor != Self.myIdentity(slot) else { return }
        await pull(slot)
    }

    /// 收下一版（推送或拉取）之后：界面、「待播」、本地播放器跟着走。
    private func adopt(_ name: String, _ tk: CCPlaySync.Link.Took, via: String) {
        guard case let .accepted(s) = tk else {
            if tk == .stale { reconcile(name) }       // 同一版（拉回来的）：只校一下位置
            return
        }
        // 「推送 / 拉取」一起记：推送收不收得到，看这一栏就知道（13:27 那次查了半天才发现推送从没进来过）。
        CCPTTTrace.mark("播放状态 \(name) v\(s.ver)（\(via)）：\(s.fid.isEmpty ? "-" : s.fid) \(s.st.rawValue) \(s.mode)"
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
        guard let r = rooms[room], let s = r.link.state else { return nil }
        return CCPlaySync.remoteView(s, serverNow: r.link.clock.serverNow(local: Self.nowMs()))
    }

    // MARK: - 对齐

    /// 文件到了（`CCReplyQueue.didStore`）/ 静音切换 / 每秒一次。
    func reconcile(_ name: String) {
        guard let r = rooms[name], let s = r.link.state, let slot = r.slot else { return }
        let local = CCLocalReplyPlayer.shared
        let mine = local.room == name
        let l = CCPlaySync.Local(fid: mine ? local.fid : nil, playing: mine && local.isPlaying,
                                 pos: mine ? local.currentPosition : 0)
        let acts = CCPlaySync.reconcile(s, local: l, hasFile: CCReplyAudioStore.shared.has(room: name, fid: s.fid),
                                        muted: slot.isMuted, serverNow: r.link.clock.serverNow(local: Self.nowMs()),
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
                let busy = self.rooms.filter { $0.value.link.state?.st == .playing || CCLocalReplyPlayer.shared.room == $0.key }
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

    /// 用户按了一颗播放控制（`CCLocalReplyPlayer.perform` 转过来；只有服务端明确是老的才不来这里）：
    /// 发改状态的 RPC，本地等状态回来再动。还没拉到过状态时按最近的远程进度换算 —— 照样发 RPC，**不退回只动本机的老路**。
    func perform(_ intent: CCPlaybackRules.Intent, slot: CCRoomSlot, fid: String?, refreshFirst: Bool) async {
        let name = slot.name
        if refreshFirst || rooms[name]?.link.state == nil { await pull(slot) }
        let p = slot.playback
        let s = (rooms[name]?.link ?? CCPlaySync.Link()).commandState(fallback: CCPlaySync.RemoteView(
            active: p.isActive, paused: p.isPaused, fid: p.fid, played: p.played, total: p.total, queued: p.queued))
        guard let cmd = CCPlaySync.command(intent, fid: fid, s) else {
            CCPTTTrace.mark("播放控制 \(intent) \(fid ?? "当前段")：状态 \(s.fid) \(s.st.rawValue)，没事可做")
            return
        }
        let (method, payload) = CCPlaySync.rpc(cmd)
        CCPTTTrace.mark("播放控制 \(intent) \(fid ?? "当前段") → \(method) \(payload)")
        let json = await slot.playback.command(method, payload: payload, refresh: false)
        if json == nil {
            CCPTTTrace.mark("播放控制 \(method)：没发成（\(slot.playback.lastError ?? "?")）—— 本机不自己动，等状态")
        }
        if case let .replay(f) = cmd, let json, json["ok"] as? Bool == false {
            // 服务端**明确**说重播不了（重播缓存过了 7 天）：只有这时退回本机自己放 —— 服务端手里没这段音频，别的设备本来也放不了。
            // 没回音（超时、断线）不算：那时本机自己放就又成了「只有这台响」。
            CCPTTTrace.mark("重播 \(f)：服务端放不了（\(json["error"] as? String ?? "")），退回本机自己放")
            if CCLocalReplyPlayer.shared.play(slot: slot, fid: f) { return }
            if await CCHistoryAudio.shared.fetch(slot, kind: .reply, ref: f) != nil {
                CCLocalReplyPlayer.shared.play(slot: slot, fid: f)
            }
            return
        }
        // 推送一般比这一步先到；没到的话拉一次，界面别等。
        if rooms[name]?.link.state?.ver ?? 0 == s.ver { await pull(slot) }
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

    /// ⚠️ 参数类型一律写全 `LiveKit.Room`：RoomDelegate 的方法全是可选的，类型对不上不报错，只是 SDK 永远不调（类注释第 1 条）。
    private final class Delegate: NSObject, RoomDelegate, @unchecked Sendable {
        private let roomName: String
        private let onState: @Sendable (Data) -> Void
        private let onSpeakerJoined: @Sendable () -> Void

        init(room: String, onState: @escaping @Sendable (Data) -> Void,
             onSpeakerJoined: @escaping @Sendable () -> Void) {
            roomName = room
            self.onState = onState
            self.onSpeakerJoined = onSpeakerJoined
            super.init()
        }

        nonisolated func room(_ room: LiveKit.Room, participant: RemoteParticipant?,
                              didReceiveData data: Data, forTopic topic: String,
                              encryptionType: EncryptionType) {
            guard CCPlaySync.isStatePacket(topic: topic, sender: participant?.identity?.stringValue, room: roomName)
            else { return }
            onState(data)
        }

        nonisolated func room(_ room: LiveKit.Room, participantDidConnect participant: RemoteParticipant) {
            guard participant.identity?.stringValue == "\(roomName)-speaker" else { return }
            onSpeakerJoined()
        }
    }
}
