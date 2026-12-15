import Foundation
import LiveKit
import Observation

/// bot 每段语音回复的**完整音频**，落一份到手机本地，气泡上的播放控制优先用它。
///
/// Chris 2026-12-09 08:10：「本地有这段的音频文件 → 控制本地播放；没有 → 照旧发 RPC 控制远程。
/// 两条路互不影响。」「App 只保留最近 20 段音频文件。」
///
/// ## 从哪来
///
/// 服务端（CloseCrab `livekit_out.publish_reply_audio`）在一段回复的 PCM 整段落盘写完后，
/// 编码成 m4a（2026-12-09 09:37 起**无损 ALAC**，48 kHz 立体声 16 bit 照落盘 PCM 原样，约 43 KB/s，
/// moov 前置；`AVAudioPlayer` 直接认），用 LiveKit **字节流**发过来：
/// topic `cc.reply-audio`，名字 `<fid>.m4a`，attributes `fid` / `duration`。
/// `fid` 跟回复文字那条 `lk.transcription` 的 `lk.segment_id = "ccr-<fid>"` 去掉前缀是同一个
/// （`ChatView.fid(of:)`），气泡靠它对上自己的音频。
///
/// - 一个房间一个目录：Application Support/CCReplyAudio/<房间>/<fid>.m4a，**只留最新 `keep` 段**
/// - 被 barge-in 打断的那段服务端不发（只写了半截）—— 那段就一直走远程 RPC
/// - 收流、写盘都在 SDK 的后台任务里做（`makeHandler`），只把「哪些 fid 在」回主线程更新
///
/// ## 为什么要 `@Observable`
///
/// 文件是在直播途中（整段生成完）才到的：到了那一刻，播放键外面的「已缓存」方框才该出现，
/// 暂停 / 重播也从那一刻起改走本地。`ChatView` 读 `has(room:fid:)`，`index` 一变它就重画。
///
/// 气泡上播放 / 暂停那颗的方框（「已缓存到本地」，Chris 12-14 22:23）也读这一份 —— 这是「本地有没有完整音频」
/// **唯一的来源**，规则在 `CCReplyCacheRules`（离线可测）。
@MainActor
@Observable
final class CCReplyAudioStore {
    static let shared = CCReplyAudioStore()

    nonisolated static let topic = "cc.reply-audio"
    /// Chris 12-09：只留最近 20 段。
    nonisolated static let keep = 20

    /// 每个房间本地有哪些段。**只在 `register`、写盘 / 淘汰之后、发现文件没了时写** ——
    /// 不在 `has()` 里懒加载：那是界面 body 里调的，body 里改被观察的状态会循环重画。
    private var index: CCReplyCacheRules.Index = [:]
    /// 每个房间哪些段本地那份**不完整**（`<fid>.partial` 标记，2026-12-15）。跟 `index` 一起重扫。
    private var partialIndex: CCReplyCacheRules.Index = [:]

    /// 换一份索引。一样就不写：写了 `@Observable` 就让所有读 `has` 的气泡重算一遍。
    private func apply(_ next: CCReplyCacheRules.Index) {
        if next != index { index = next }
    }

    /// 这段本地那份是不是缺后半截（服务端标了 `incomplete`）。
    func isPartial(room: String, fid: String?) -> Bool {
        CCReplyCacheRules.isCached(partialIndex, room: room, fid: fid)
    }

    /// 照盘上重扫一个房间的「不完整」标记。
    private func rescanPartial(_ room: String) {
        let next = CCReplyCacheRules.reconciled(partialIndex, room: room, onDisk: Self.scanPartial(Self.dir(room)))
        if next != partialIndex { partialIndex = next }
    }

    /// 这段本地有没有完整音频。
    func has(room: String, fid: String?) -> Bool {
        CCReplyCacheRules.isCached(index, room: room, fid: fid)
    }

    /// 本地文件地址；没有（或被删了）返回 nil。
    func url(room: String, fid: String) -> URL? {
        guard has(room: room, fid: fid) else { return nil }
        let u = Self.dir(room).appendingPathComponent("\(fid).m4a")
        guard FileManager.default.fileExists(atPath: u.path) else {
            apply(CCReplyCacheRules.missing(index, room: room, fid: fid))
            return nil
        }
        return u
    }

    /// 在这个房间上挂 `cc.reply-audio` 的接收。**一个 `Room` 只挂一次**（`CCRoomSlot.init` 里调）。
    ///
    /// 挂一次就够：SDK 的 handler 表跨断线重连保留（2.17.0 `Room.cleanUp` 只 `reset()` 掉
    /// 正在收的流，不清 handler）；同一 topic 重复注册会抛 `handlerAlreadyRegistered`。
    func register(on room: Room, roomName: String) {
        apply(CCReplyCacheRules.reconciled(index, room: roomName, onDisk: Self.scan(Self.dir(roomName))))
        rescanPartial(roomName)
        let handler = Self.makeHandler(roomName)
        Task {
            do {
                try await room.registerByteStreamHandler(for: Self.topic, onNewStream: handler)
            } catch {
                print("[CCReplyAudioStore] \(roomName) 挂 \(Self.topic) 失败：\(error.localizedDescription)")
            }
        }
    }

    /// 后台写完盘（并淘汰过）：照盘上**现在**的样子重扫这个房间。
    ///
    /// 不用后台带回来的「留下了哪些」：两段几乎同时到时，两次回主线程的先后不保证，旧的那份会把新的盖掉
    /// （详见 `CCReplyCacheRules` 文档）。重扫最多 21 个文件名，主线程上可以忽略。
    private func didStore(room: String) {
        apply(CCReplyCacheRules.reconciled(index, room: room, onDisk: Self.scan(Self.dir(room))))
        rescanPartial(room)
    }

    /// 别的路（`CCHistoryAudio` 用 `cc.audio` 取回历史回复）已经把 `<fid>.m4a` 写进这个目录了：记进索引、照样只留 20 段。
    func adopt(room: String, fid: String) {
        guard Self.validFID(fid) else { return }
        apply(CCReplyCacheRules.reconciled(index, room: room, onDisk: Self.prune(Self.dir(room))))
    }

    /// 本地放了一次：把这段的修改时间改成现在 —— 20 段上限按「最后取回 / 播放时间」排（Chris 12-10）。
    func touch(room: String, fid: String) {
        guard let u = url(room: room, fid: fid) else { return }
        CCHistoryAudio.touch(u)
    }

    // MARK: - 后台那一半（nonisolated）

    /// ⚠️ **必须 nonisolated 构造**（同 `CCBackgroundMic.makeTap` / `CCNowPlaying.makeArtwork`）。
    /// SDK 在自己的后台任务里调这个闭包；写在 MainActor 方法里的话，Swift 6 可能把它推断成
    /// MainActor 隔离，后台一调就是隔离断言崩溃。
    nonisolated private static func makeHandler(_ roomName: String) -> ByteStreamHandler {
        { reader, sender in
            let info = reader.info
            // 只认 bot 那张嘴（`<房间名>-speaker`，`livekit_out` 用的 identity）。
            guard sender.stringValue == "\(roomName)-speaker" else {
                _ = try? await reader.readAll()      // 把流读完，别让它挂在 SDK 里
                return
            }
            let fid = info.attributes["fid"] ?? ""
            guard validFID(fid) else {
                _ = try? await reader.readAll()
                print("[CCReplyAudioStore] fid 不合法，丢掉：\(fid)")
                return
            }
            let data = try await reader.readAll()
            guard data.count > 512 else {
                print("[CCReplyAudioStore] \(fid) 只有 \(data.count) 字节，丢掉")
                return
            }
            let folder = dir(roomName)
            try data.write(to: folder.appendingPathComponent("\(fid).m4a"), options: .atomic)
            // 不完整标记：这份带 `incomplete=1` 就留 `<fid>.partial`，完整版到了就删（2026-12-15）。
            let marker = folder.appendingPathComponent("\(fid).\(CCReplyCacheRules.partialSuffix)")
            if CCReplyCacheRules.keepsPartialMarker(attributes: info.attributes) {
                try? Data().write(to: marker, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: marker)
            }
            _ = prune(folder)
            print("[CCReplyAudioStore] 收到 \(roomName)/\(fid).m4a \(data.count / 1024) KB（\(info.attributes["duration"] ?? "?") 秒）")
            // `pre=1`：服务端合成完就提前推来的（还没轮到播）—— 写完盘回 `cc.reply.got`，服务端轮到它时才敢让本地放
            // （`CCReplyQueue`，2026-12-14）。
            let pre = info.attributes["pre"] == "1"
            await MainActor.run {
                CCReplyAudioStore.shared.didStore(room: roomName)
                CCReplyQueue.shared.didStore(room: roomName, fid: fid, pre: pre)
            }
        }
    }

    /// fid 只许字母数字下划线连字符（跟服务端 `_FID_RE` 同一条），顺带防路径穿越。
    nonisolated static func validFID(_ fid: String) -> Bool {
        !fid.isEmpty && fid.count <= 64
            && fid.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "_" || $0 == "-" }
    }

    nonisolated static func dir(_ room: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let d = base.appendingPathComponent("CCReplyAudio/\(room)", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// 目录里本地那份不完整的 fid。
    nonisolated private static func scanPartial(_ dir: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return CCReplyCacheRules.partialFids(fileNames: names)
    }

    /// 目录里现有的 fid。
    nonisolated private static func scan(_ dir: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return CCReplyCacheRules.fids(fileNames: names)
    }

    /// 只留最新 `keep` 段（按修改时间 ＝ 最后收到 / 取回 / 本地播放的时间），返回留下来的 fid。
    /// 删哪些跟历史语音缓存同一条规则（`CCHistoryAudioRules.evict`）。
    ///
    /// 删的那段要是本地正在放也不要紧：`CCLocalReplyPlayer` 是整段读进内存再放的（`AVAudioPlayer(data:)`）。
    nonisolated private static func prune(_ dir: URL) -> Set<String> {
        let key = URLResourceKey.contentModificationDateKey
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [key])) ?? [])
            .filter { $0.pathExtension == "m4a" }
        let entries = files.map { u in
            (name: u.lastPathComponent, lastUsed: (try? u.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast)
        }
        let drop = Set(CCHistoryAudioRules.evict(entries, keep: keep))
        for name in drop {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            // 跟着删它的「不完整」标记
            let fid = (name as NSString).deletingPathExtension
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(fid).\(CCReplyCacheRules.partialSuffix)"))
        }
        return CCReplyCacheRules.fids(fileNames: entries.map(\.name).filter { !drop.contains($0) })
    }
}
