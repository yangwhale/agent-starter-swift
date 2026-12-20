import AVFoundation
import Foundation
import LiveKit
import Observation

/// 历史聊天行的音频：点了播放、本地没有才去服务端取（`cc.audio`），取回存本地，之后离线也能播。全 App 一个。
///
/// Chris 2026-12-10：后上线的 App 用 `cc.history` 补出来的语音行只有文字 —— 音频也要能在新设备上播。
/// 规则（入参、回执、文件名、只留 20 段）全在 `CCHistoryAudioRules`，这里管 RPC、字节流、文件和播放。
///
/// ## 两种
///
/// - **语音**（另一台设备上按住说话的那段，`ccv-<clip id>`）：取回存
///   Application Support/CCHistoryAudio/<房间>/<clip id>.m4a，**只留最近 20 段**（按最后取回 / 播放时间，
///   Chris 12-10 补充），在这里用 `AVAudioPlayer` 放（同一时刻一条，再点同一条就停）。
/// - **回复**（`ccr-<fid>`）：先走原来那条路（`CCReplyControls` → 本地有就本地放，没有就 `cc.playback.replay`
///   让服务端重播）；服务端重播不了才用 `cc.audio` 取，取回的文件放进 `CCReplyAudioStore` 的目录
///   （它也只留 20 段），之后就是本地播放那条路（`CCLocalReplyPlayer`），±10 秒、进度条都有。
///
/// ## 时序
///
/// 服务端**先回执、再发字节流**，字节流甚至可能比回执先到。所以字节流 handler 一收到就落盘、记下「到了」，
/// `fetch` 回执 ok 之后看文件在不在、不在就等（`CCHistoryAudioRules.streamWait`），两种先后都对。
@MainActor
@Observable
final class CCHistoryAudio {
    static let shared = CCHistoryAudio()

    typealias Kind = CCHistoryAudioRules.Kind
    typealias Status = CCHistoryAudioRules.Status

    /// 每段的取回状态（键见 `key`）。界面读它画「正在取 / 已过期 / 没取到」。
    private(set) var statuses: [String: Status] = [:]
    /// 正在放的那条语音（键见 `key`）。
    private(set) var playingKey: String?

    @ObservationIgnored private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    /// 按住说话把它停着（`pttHold`），松手接着放。
    @ObservationIgnored private var pttHeld = false

    private static func key(_ room: String, _ kind: Kind, _ ref: String) -> String { "\(room)|\(kind.rawValue)|\(ref)" }

    func status(room: String, kind: Kind, ref: String) -> Status {
        statuses[Self.key(room, kind, ref)] ?? .idle
    }

    func isPlaying(room: String, ref: String) -> Bool { playingKey == Self.key(room, .voice, ref) }

    // MARK: - 接收字节流

    /// 在这个房间上挂 `cc.audio` 的接收。**一个 `Room` 只挂一次**（`CCRoomSlot.init` 里调，同 `CCReplyAudioStore`）。
    func register(on room: Room, roomName: String) {
        let handler = Self.makeHandler(roomName)
        Task {
            do {
                try await room.registerByteStreamHandler(for: CCHistoryAudioRules.topic, onNewStream: handler)
            } catch {
                print("[CCHistoryAudio] \(roomName) 挂 \(CCHistoryAudioRules.topic) 失败：\(error.localizedDescription)")
            }
        }
    }

    /// ⚠️ **必须 nonisolated 构造**（同 `CCReplyAudioStore.makeHandler`）：SDK 在后台任务里调这个闭包。
    nonisolated private static func makeHandler(_ roomName: String) -> ByteStreamHandler {
        { reader, sender in
            let attrs = reader.info.attributes
            guard sender.stringValue == "\(roomName)-speaker",
                  let kind = Kind(rawValue: attrs["kind"] ?? ""),
                  let ref = attrs["ref"], CCHistoryAudioRules.validRef(ref)
            else {
                _ = try? await reader.readAll()      // 把流读完，别让它挂在 SDK 里
                return
            }
            let data = try await reader.readAll()
            guard data.count > 512 else {
                print("[CCHistoryAudio] \(kind.rawValue)/\(ref) 只有 \(data.count) 字节，丢掉")
                return
            }
            switch kind {
            case .voice:
                let folder = voiceDir(roomName)
                let name = CCHistoryAudioRules.fileName(ref: ref, mime: attrs["mime"] ?? "")
                try data.write(to: folder.appendingPathComponent(name), options: .atomic)
                evict(folder)
            case .reply:
                // 回复放进 `CCReplyAudioStore` 的目录：之后就是本地播放那条路。
                try data.write(to: CCReplyAudioStore.dir(roomName).appendingPathComponent("\(ref).m4a"), options: .atomic)
            }
            print("[CCHistoryAudio] 收到 \(roomName) \(kind.rawValue)/\(ref) \(data.count / 1024) KB")
            await MainActor.run { CCHistoryAudio.shared.arrived(room: roomName, kind: kind, ref: ref) }
        }
    }

    private func arrived(room: String, kind: Kind, ref: String) {
        if kind == .reply { CCReplyAudioStore.shared.adopt(room: room, fid: ref) }
        let k = Self.key(room, kind, ref)
        if statuses[k] != nil { statuses[k] = .idle }
        for c in waiters.removeValue(forKey: k) ?? [] { c.resume() }
    }

    // MARK: - 取

    /// 本地已有的语音文件（取回过的）。
    func voiceURL(room: String, ref: String) -> URL? {
        guard CCHistoryAudioRules.validRef(ref) else { return nil }
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.voiceDir(room), includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.deletingPathExtension().lastPathComponent == ref }
    }

    private func localURL(room: String, kind: Kind, ref: String) -> URL? {
        switch kind {
        case .voice: voiceURL(room: room, ref: ref)
        case .reply: CCReplyAudioStore.shared.url(room: room, fid: ref)
        }
    }

    /// 本地有就直接给；没有就调 `cc.audio` 取、等字节流落盘。取不到返回 nil（状态里记 expired / failed）。
    func fetch(_ slot: CCRoomSlot, kind: Kind, ref: String) async -> URL? {
        let room = slot.name
        if let u = localURL(room: room, kind: kind, ref: ref) { return u }
        guard CCHistoryAudioRules.validRef(ref) else { return nil }
        let k = Self.key(room, kind, ref)
        if statuses[k] == .fetching || statuses[k] == .regenerating { return nil }   // 已经在取了，别连点发好几遍
        statuses[k] = .fetching
        let target = Participant.Identity(from: "\(room)-speaker")
        guard slot.session.room.remoteParticipants[target] != nil else {
            print("[CCHistoryAudio] \(room) bot 不在房间里，取不了 \(kind.rawValue)/\(ref)")
            statuses[k] = .failed
            return nil
        }
        let reply: CCHistoryAudioRules.Reply?
        do {
            let raw = try await slot.session.room.localParticipant.performRpc(
                destinationIdentity: target,
                method: CCHistoryAudioRules.rpcMethod,
                payload: CCHistoryAudioRules.request(kind: kind, ref: ref),
                responseTimeout: CCHistoryAudioRules.rpcTimeout
            )
            reply = CCHistoryAudioRules.parse(raw)
        } catch {
            print("[CCHistoryAudio] \(room) cc.audio 失败：\(error.localizedDescription)")
            reply = nil
        }
        let next = CCHistoryAudioRules.status(after: reply)
        guard next == .fetching, let reply else {
            statuses[k] = next
            return nil
        }
        if localURL(room: room, kind: kind, ref: ref) == nil {
            await wait(k, seconds: CCHistoryAudioRules.streamWait(bytes: reply.bytes))
        }
        guard let u = localURL(room: room, kind: kind, ref: ref) else {
            print("[CCHistoryAudio] \(room) \(kind.rawValue)/\(ref) 回执 ok 但字节流没到")
            statuses[k] = .failed
            return nil
        }
        statuses[k] = .idle
        return u
    }

    /// 「语音没生成」旁边的「重新生成」（2026-12-16）：让服务端现合成一遍（`cc.audio.regen`），等字节流落盘。
    /// 合成好了返回本地文件（之后就是本地播放那条路）；没合成全 / 超时回到「语音没生成」，返回 nil。
    func regenerate(_ slot: CCRoomSlot, ref: String) async -> URL? {
        let room = slot.name
        if let u = localURL(room: room, kind: .reply, ref: ref) { return u }
        guard CCHistoryAudioRules.validRef(ref) else { return nil }
        let k = Self.key(room, .reply, ref)
        if statuses[k] == .fetching || statuses[k] == .regenerating { return nil }
        statuses[k] = .regenerating
        let target = Participant.Identity(from: "\(room)-speaker")
        guard slot.session.room.remoteParticipants[target] != nil else {
            print("[CCHistoryAudio] \(room) bot 不在房间里，重新生成不了 \(ref)")
            statuses[k] = .notSynthesized
            return nil
        }
        let reply: CCHistoryAudioRules.Reply?
        do {
            let raw = try await slot.session.room.localParticipant.performRpc(
                destinationIdentity: target,
                method: CCHistoryAudioRules.regenRpcMethod,
                payload: CCHistoryAudioRules.request(kind: .reply, ref: ref),
                responseTimeout: CCHistoryAudioRules.rpcTimeout
            )
            reply = CCHistoryAudioRules.parse(raw)
        } catch {
            // 老服务端没有这个 RPC（unsupported method）也走这里：还是「语音没生成」，不崩。
            print("[CCHistoryAudio] \(room) cc.audio.regen 失败：\(error.localizedDescription)")
            statuses[k] = .notSynthesized
            return nil
        }
        let next = CCHistoryAudioRules.regenStatus(after: reply)
        guard next == .regenerating || next == .fetching, let reply else {
            statuses[k] = next == .failed ? .notSynthesized : next
            return nil
        }
        statuses[k] = next
        if localURL(room: room, kind: .reply, ref: ref) == nil {
            await wait(k, seconds: next == .regenerating ? CCHistoryAudioRules.regenWait
                                                          : CCHistoryAudioRules.streamWait(bytes: reply.bytes))
        }
        guard let u = localURL(room: room, kind: .reply, ref: ref) else {
            print("[CCHistoryAudio] \(room) 重新生成 \(ref) 没等到音频（服务端没合成全或超时）")
            statuses[k] = .notSynthesized
            return nil
        }
        statuses[k] = .idle
        return u
    }

    /// 等字节流落盘，或者超时。
    private func wait(_ k: String, seconds: TimeInterval) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiters[k, default: []].append(c)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                // 字节流先到了的话 `arrived` 已经把这一位叫醒、移走了，这里什么都不做
                guard let self, self.waiters[k]?.isEmpty == false else { return }
                self.waiters[k] = nil
                c.resume()
            }
        }
    }

    // MARK: - 放语音

    /// 语音气泡的播放键：在放这条就停；否则（本地没有先取）从头放。
    func toggleVoice(_ slot: CCRoomSlot, ref: String) async {
        let k = Self.key(slot.name, .voice, ref)
        if playingKey == k { stop(); return }
        guard let url = await fetch(slot, kind: .voice, ref: ref) else { return }
        stop()
        slot.voiceNote.clips.stop()           // 本机自己那条语音别同时响
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.prepareToPlay()
            guard p.play() else { return }
            player = p
            playingKey = k
            Self.touch(url)                   // 「最后播放时间」：20 段上限按它排
            let dur = p.duration
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(dur + 0.1))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        } catch {
            print("[CCHistoryAudio] 放不了 \(ref)：\(error.localizedDescription)")
            statuses[k] = .failed
        }
    }

    /// 按住说话时本地暂停、松手接着放（`CCPTTPause`）。这条不归服务端播放状态管，直接停本机的播放器；
    /// 期间被停掉 / 换了别的（`stop` 清掉 `pttHeld`）就不再接着放。
    func pttHold(_ on: Bool) {
        if on {
            guard let p = player, p.isPlaying else { return }
            p.pause()
            stopTask?.cancel()
            stopTask = nil
            pttHeld = true
            return
        }
        guard pttHeld else { return }
        pttHeld = false
        guard let p = player, p.play() else { stop(); return }
        let left = max(p.duration - p.currentTime, 0)
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left + 0.1))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        pttHeld = false
        stopTask?.cancel()
        stopTask = nil
        player?.stop()
        player = nil
        playingKey = nil
    }

    // MARK: - 文件（nonisolated）

    nonisolated static func voiceDir(_ room: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let d = base.appendingPathComponent("CCHistoryAudio/\(room)", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// 把修改时间改成现在 —— 本地缓存「最后取回 / 播放时间」就记在它上面。
    nonisolated static func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// 只留最近 `CCHistoryAudioRules.keep` 段（按修改时间 ＝ 最后取回 / 播放时间）。
    nonisolated static func evict(_ dir: URL) {
        let key = URLResourceKey.contentModificationDateKey
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [key])) ?? []
        let entries = files.map { u in
            (name: u.lastPathComponent, lastUsed: (try? u.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast)
        }
        for name in CCHistoryAudioRules.evict(entries) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}
