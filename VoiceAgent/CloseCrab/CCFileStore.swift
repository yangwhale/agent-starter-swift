import Foundation
import LiveKit
import Observation
#if os(macOS)
    import AppKit
    typealias CCPlatformImage = NSImage
#else
    import UIKit
    typealias CCPlatformImage = UIImage
#endif

/// 附件的**收和缓存**（附件第一期，2026-12-14）。全 App 一个，按房间分目录。照 `CCHistoryAudio` 的结构：
///
/// - **收**：字节流 `cc.file`（attributes `id` / `variant`）。缩略图服务端**主动推**给在线 App，
///   原件只在 `cc.file.get` 要了以后发给调用方一个人。字节流**可能比回执先到**，所以 handler 一收到就落盘、
///   记下「到了」，`fetch` 回执 ok 以后看文件在不在、不在就等（两种先后都对）。
/// - **行 → 附件**：数据包 `cc.line.atts` 紧挨在 `lk.transcription` 之前到（`CCAttachSender` 收了交过来），
///   这里记住「段 id → 附件」，`ChatView` 画实时那条时查它；落盘靠 `CCChatHistory`（Line.atts）。
/// - **缓存**：Application Support/CCFiles/<房间>/thumb/<id>.jpg 和 full/<id>/<名>，**不进 iCloud 备份**
///   （设计 §3.4），缩略图 200 MB ＋ 原件 1 GB，按最后使用时间 LRU（拍板第 7 条，规则在 `CCAttachRules.evict`）。
///   本机自己发的图在发送时就放进来，原件另存 / 存相册后缓存照常可以清 —— 清了再看就去服务端取。
@MainActor
@Observable
final class CCFileStore {
    static let shared = CCFileStore()

    typealias Variant = CCAttachRules.Variant
    typealias Status = CCAttachRules.FetchStatus

    /// 每收到 / 存进一个文件就加一 —— 气泡读它，文件到了立刻重画（文件系统本身不可观察）。
    private(set) var revision = 0
    private(set) var statuses: [String: Status] = [:]
    /// 房间 → 段 id → 附件（`cc.line.atts`，只在这次运行里；持久化在聊天记录里）。
    private(set) var lineAtts: [String: [String: [CCAttachMeta]]] = [:]

    @ObservationIgnored private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private let images = NSCache<NSURL, CCPlatformImage>()
    /// 排队取缩略图（历史补拉一次冒出几十张图时别一起发 RPC）。
    @ObservationIgnored private var thumbQueue: [(slot: CCRoomSlot, id: String)] = []
    @ObservationIgnored private var thumbsInFlight = 0

    private init() {
        images.countLimit = 120
    }

    private static func key(_ room: String, _ id: String, _ v: Variant) -> String { "\(room)|\(id)|\(v.rawValue)" }

    func status(room: String, id: String, variant: Variant) -> Status {
        statuses[Self.key(room, id, variant)] ?? .idle
    }

    // MARK: - 行 → 附件

    func noteLineAtts(room: String, lineID: String, atts: [CCAttachMeta]) {
        lineAtts[room, default: [:]][lineID] = atts
    }

    func atts(room: String, lineID: String) -> [CCAttachMeta]? {
        lineAtts[room]?[lineID]
    }

    // MARK: - 本地文件

    func thumbURL(room: String, id: String) -> URL? {
        _ = revision
        guard CCAttachMeta.validID(id) else { return nil }
        let u = Self.thumbPath(room, id)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    func fullURL(room: String, id: String) -> URL? {
        _ = revision
        guard CCAttachMeta.validID(id) else { return nil }
        return Self.firstFile(in: Self.fullDir(room, id))
    }

    /// 小图从内存缓存拿（缩略图 ≤ 50 KB，读一次就记住）。
    func image(at url: URL) -> CCPlatformImage? {
        if let i = images.object(forKey: url as NSURL) { return i }
        #if os(macOS)
            guard let i = NSImage(contentsOf: url) else { return nil }
        #else
            guard let i = UIImage(contentsOfFile: url.path) else { return nil }
        #endif
        images.setObject(i, forKey: url as NSURL)
        return i
    }

    /// 本机自己发的：缩略图 / 原件直接放进缓存（发送前托盘里就生成了）。`move` 为 true 时挪走原文件。
    func adopt(room: String, id: String, thumb: Data?, original: URL?, move: Bool) {
        guard CCAttachMeta.validID(id) else { return }
        if let thumb { try? thumb.write(to: Self.thumbPath(room, id), options: .atomic) }
        if let original {
            let dir = Self.fullDir(room, id)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(original.lastPathComponent)
            if dest.standardizedFileURL != original.standardizedFileURL {
                try? FileManager.default.removeItem(at: dest)
                if move { try? FileManager.default.moveItem(at: original, to: dest) } else { try? FileManager.default.copyItem(at: original, to: dest) }
            }
        }
        revision += 1
        Self.scheduleEvict()
    }

    /// 用了一次（看大图 / 打开文件）：最后使用时间改成现在，LRU 按它排。
    func touch(_ url: URL) {
        let target = url.deletingLastPathComponent().lastPathComponent == "thumb" ? url : url.deletingLastPathComponent()
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
    }

    // MARK: - 接收字节流

    /// 在这个房间上挂 `cc.file`。**一个 `Room` 只挂一次**（`CCRoomSlot.init`，同 `CCHistoryAudio`）。
    func register(on room: Room, roomName: String) {
        let handler = Self.makeHandler(roomName)
        Task {
            do {
                try await room.registerByteStreamHandler(for: CCAttachRules.fileTopic, onNewStream: handler)
            } catch {
                print("[CCFileStore] \(roomName) 挂 \(CCAttachRules.fileTopic) 失败：\(error.localizedDescription)")
            }
        }
    }

    /// ⚠️ **必须 nonisolated 构造**（同 `CCReplyAudioStore.makeHandler`）：SDK 在后台任务里调这个闭包。
    nonisolated private static func makeHandler(_ roomName: String) -> ByteStreamHandler {
        { reader, sender in
            let attrs = reader.info.attributes
            guard sender.stringValue == "\(roomName)-speaker",
                  let id = attrs["id"], CCAttachMeta.validID(id),
                  let variant = Variant(rawValue: attrs["variant"] ?? "")
            else {
                _ = try? await reader.readAll()      // 把流读完，别让它挂在 SDK 里
                return
            }
            switch variant {
            case .thumb:
                let data = try await reader.readAll()
                guard !data.isEmpty else { return }
                try data.write(to: thumbPath(roomName, id), options: .atomic)
            case .full:
                // 原件最大 50 MB：边收边写临时文件，不整段放内存。
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ccfile-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tmp) }
                let name = CCAttachRules.safeFileName(reader.info.name ?? id)
                let got = try await reader.writeToFile(in: tmp, name: name)
                let dir = fullDir(roomName, id)
                try? FileManager.default.removeItem(at: dir)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: got, to: dir.appendingPathComponent(name))
            }
            print("[CCFileStore] 收到 \(roomName) \(variant.rawValue)/\(id)")
            scheduleEvict()
            await MainActor.run { CCFileStore.shared.arrived(room: roomName, id: id, variant: variant) }
        }
    }

    private func arrived(room: String, id: String, variant: Variant) {
        let k = Self.key(room, id, variant)
        if statuses[k] != nil { statuses[k] = .idle }
        revision += 1
        for c in waiters.removeValue(forKey: k) ?? [] { c.resume() }
    }

    // MARK: - 取

    /// 本地有就直接给；没有就调 `cc.file.get`、等字节流落盘。取不到返回 nil（状态里记 expired / failed）。
    func fetch(_ slot: CCRoomSlot, id: String, variant: Variant, sizeHint: Int = 0) async -> URL? {
        let room = slot.name
        if let u = local(room: room, id: id, variant: variant) { return u }
        guard CCAttachMeta.validID(id) else { return nil }
        let k = Self.key(room, id, variant)
        if statuses[k] == .fetching { return nil }          // 已经在取了，别连点发好几遍
        statuses[k] = .fetching
        let target = Participant.Identity(from: "\(room)-speaker")
        guard slot.session.room.remoteParticipants[target] != nil else {
            statuses[k] = .failed
            return nil
        }
        let reply: CCAttachRules.GetReply?
        do {
            let raw = try await slot.session.room.localParticipant.performRpc(
                destinationIdentity: target,
                method: CCAttachRules.getRPC,
                payload: CCAttachRules.getRequest(id: id, variant: variant),
                responseTimeout: CCAttachRules.getTimeout
            )
            reply = CCAttachRules.parseGet(raw)
        } catch {
            print("[CCFileStore] \(room) cc.file.get 失败：\(error.localizedDescription)")
            reply = nil
        }
        let next = CCAttachRules.fetchStatus(after: reply)
        guard next == .fetching, let reply else {
            // 回执失败也可能字节流已经先到了（同 cc.audio 的时序）
            if let u = local(room: room, id: id, variant: variant) { statuses[k] = .idle; return u }
            statuses[k] = next
            return nil
        }
        if local(room: room, id: id, variant: variant) == nil {
            await wait(k, seconds: CCAttachRules.streamWait(bytes: max(reply.bytes, sizeHint)))
        }
        guard let u = local(room: room, id: id, variant: variant) else {
            print("[CCFileStore] \(room) \(variant.rawValue)/\(id) 回执 ok 但字节流没到")
            statuses[k] = .failed
            return nil
        }
        statuses[k] = .idle
        return u
    }

    /// 气泡出现时调：缩略图本地没有、没在取、也没过期就排队去取。
    func ensureThumb(_ slot: CCRoomSlot, id: String) {
        guard thumbURL(room: slot.name, id: id) == nil else { return }
        switch status(room: slot.name, id: id, variant: .thumb) {
        case .fetching, .expired: return
        case .idle, .failed: break
        }
        guard !thumbQueue.contains(where: { $0.slot.name == slot.name && $0.id == id }) else { return }
        thumbQueue.append((slot, id))
        pumpThumbs()
    }

    private func pumpThumbs() {
        while thumbsInFlight < 2, !thumbQueue.isEmpty {
            let job = thumbQueue.removeFirst()
            thumbsInFlight += 1
            Task { @MainActor in
                _ = await fetch(job.slot, id: job.id, variant: .thumb)
                thumbsInFlight -= 1
                pumpThumbs()
            }
        }
    }

    private func local(room: String, id: String, variant: Variant) -> URL? {
        switch variant {
        case .thumb: thumbURL(room: room, id: id)
        case .full: fullURL(room: room, id: id)
        }
    }

    private func wait(_ k: String, seconds: TimeInterval) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiters[k, default: []].append(c)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, self.waiters[k]?.isEmpty == false else { return }
                for w in self.waiters.removeValue(forKey: k) ?? [] { w.resume() }
            }
        }
    }

    // MARK: - 目录（nonisolated）

    nonisolated static func baseDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var d = base.appendingPathComponent("CCFiles", isDirectory: true)
        if !FileManager.default.fileExists(atPath: d.path) {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            // 不进 iCloud / 电脑备份（设计 §3.4）：服务端随时取得回来。
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? d.setResourceValues(v)
        }
        return d
    }

    nonisolated static func thumbPath(_ room: String, _ id: String) -> URL {
        let d = baseDir().appendingPathComponent("\(room)/thumb", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("\(id).jpg")
    }

    nonisolated static func fullDir(_ room: String, _ id: String) -> URL {
        baseDir().appendingPathComponent("\(room)/full/\(id)", isDirectory: true)
    }

    nonisolated static func firstFile(in dir: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.first { !$0.lastPathComponent.hasPrefix(".") }
    }

    // MARK: - LRU（后台串行队列）

    nonisolated private static let io = DispatchQueue(label: "cc.files.evict", qos: .utility)

    nonisolated static func scheduleEvict() {
        io.async { evictNow() }
    }

    /// 缩略图按文件、原件按 id 目录，各自一个预算，跨房间统一排。
    nonisolated private static func evictNow() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let rooms = (try? fm.contentsOfDirectory(at: baseDir(), includingPropertiesForKeys: nil)) ?? []
        var thumbs: [(name: String, bytes: Int, lastUsed: Date)] = []
        var fulls: [(name: String, bytes: Int, lastUsed: Date)] = []
        for r in rooms {
            let tdir = r.appendingPathComponent("thumb")
            for f in (try? fm.contentsOfDirectory(at: tdir, includingPropertiesForKeys: keys)) ?? [] {
                let v = try? f.resourceValues(forKeys: Set(keys))
                thumbs.append((f.path, v?.fileSize ?? 0, v?.contentModificationDate ?? .distantPast))
            }
            let fdir = r.appendingPathComponent("full")
            for d in (try? fm.contentsOfDirectory(at: fdir, includingPropertiesForKeys: keys)) ?? [] {
                let files = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: keys)) ?? []
                let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                let used = (try? d.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                fulls.append((d.path, bytes, used))
            }
        }
        for p in CCAttachRules.evict(thumbs, budget: CCAttachRules.thumbBudget) + CCAttachRules.evict(fulls, budget: CCAttachRules.fullBudget) {
            try? fm.removeItem(atPath: p)
        }
    }
}
