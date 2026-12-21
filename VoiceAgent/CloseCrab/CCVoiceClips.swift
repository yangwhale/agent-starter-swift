import AVFoundation
import Foundation
import Observation

/// 按住说话发出去的原始录音，留在手机本地，聊天框里显示成「我」的语音气泡、点一下回放。
///
/// Chris 2026-12-07 17:30：觉得音质不好，想回放自己录的原声对比 —— 不推飞书，就在 App 聊天框里。
///
/// - 一个房间一份（挂在 `CCRoomSlot.voiceNote` 上），文件放 Application Support/voice-clips/<房间>/
/// - **只留最近 `CCVoiceNoteRules.keepClips` 条**（20），多了删最旧的；跨重启保留（启动时从目录读回）
/// - 回放用 `AVAudioPlayer`，同一时刻只放一条；再点同一条就停
@MainActor
@Observable
final class CCVoiceClips {
    struct Clip: Identifiable, Equatable {
        let id: String
        let date: Date
        let duration: TimeInterval
        var url: URL
        /// 发出去了没有（失败的也留着，方便回放查原因）
        var sent: Bool
        /// 服务端转写回来的结果（`cc.voice.transcript`）。还没回来是 nil。
        /// 存成录音旁边一个同 id 的 `.json`，跨重启读回来（Chris 12-07：重装后气泡里全空了）。
        var transcript: CCVoiceNoteRules.Transcript?
        /// 跟这段一起发的输入框附件和字（`CCVoiceBundleRules`，12-21）。补发时原样再带；
        /// 存成旁边一个 `<id>.bundle.json`，跨重启读回来。没带是 nil。
        var bundle: CCVoiceBundleRules.Bundle? = nil
    }

    private(set) var clips: [Clip] = []
    private static let io = DispatchQueue(label: "cc.voice-clips.io", qos: .utility)
    /// 正在放的那条
    private(set) var playingID: String?

    @ObservationIgnored private let dir: URL
    /// 新聊天页（`CCChatFeed`）：收下一段 / 转写到了，同步告诉仓库。
    @ObservationIgnored var onAdded: ((Clip) -> Void)?
    @ObservationIgnored var onTranscript: ((CCVoiceNoteRules.Transcript) -> Void)?
    /// 点重发、字节流又发完了（clip id）：聊天仓库那一行回到「发送中」、重新跟服务端核对
    @ObservationIgnored var onResent: ((String) -> Void)?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    /// 按住说话把它停着（`pttHold`），松手接着放。
    @ObservationIgnored private var pttHeld = false

    init(room: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        dir = base.appendingPathComponent("voice-clips/\(room)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
    }

    /// 收下一段刚录好的（把文件挪进来），返回 clip id。`duration` 传 nil 就从文件里读（手表那段）。
    @discardableResult
    func add(from file: URL, duration: TimeInterval?, sent: Bool, id: String = UUID().uuidString,
             bundle: CCVoiceBundleRules.Bundle? = nil) -> String? {
        let duration = duration ?? ((try? AVAudioPlayer(contentsOf: file))?.duration ?? 0)
        let date = Date()
        // 文件名带时间戳和时长，跨重启能读回来
        let name = "\(Int(date.timeIntervalSince1970 * 1000))_\(Int(duration * 1000))_\(sent ? 1 : 0)_\(id).m4a"
        let dest = dir.appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: file, to: dest)
        } catch {
            print("[CCVoiceClips] 存不下：\(error.localizedDescription)")
            return nil
        }
        let t = early.removeValue(forKey: id)
        if let t { saveTranscript(t) }
        if let bundle, let data = CCVoiceBundleRules.encode(bundle) {
            let bdest = bundleURL(id)
            Self.io.async { try? data.write(to: bdest, options: .atomic) }
        }
        clips.append(Clip(id: id, date: date, duration: duration, url: dest, sent: sent, transcript: t, bundle: bundle))
        if let c = clips.last { onAdded?(c) }
        prune()
        return id
    }

    /// 转写结果到了：按 id 挂到对应气泡上。结果可能先于气泡到（气泡在发完才落盘），先存着。
    func attach(_ t: CCVoiceNoteRules.Transcript) {
        if let i = clips.firstIndex(where: { $0.id == t.id }) {
            clips[i].transcript = t
            saveTranscript(t)
            onTranscript?(t)
        } else {
            early[t.id] = t
        }
    }

    @ObservationIgnored private var early: [String: CCVoiceNoteRules.Transcript] = [:]

    /// 补发成功：改成已发出。文件名里那个 0/1 标记一起改，跨重启读回来也对。
    func markSent(_ id: String) {
        guard let i = clips.firstIndex(where: { $0.id == id }), !clips[i].sent else { return }
        let old = clips[i].url
        let name = old.lastPathComponent.replacingOccurrences(of: "_0_\(id).m4a", with: "_1_\(id).m4a")
        let new = old.deletingLastPathComponent().appendingPathComponent(name)
        if (try? FileManager.default.moveItem(at: old, to: new)) != nil { clips[i].url = new }
        clips[i].sent = true
    }

    /// 服务端核对下来没有送达（Chris 12-17 13:54：本机发完了、服务端没收到）：改回未发出，气泡亮重发键。
    /// 文件名标记一起改回 0，重启后读回来也是未发出。
    func markUnsent(_ id: String) {
        guard let i = clips.firstIndex(where: { $0.id == id }), clips[i].sent else { return }
        let old = clips[i].url
        let name = old.lastPathComponent.replacingOccurrences(of: "_1_\(id).m4a", with: "_0_\(id).m4a")
        let new = old.deletingLastPathComponent().appendingPathComponent(name)
        if (try? FileManager.default.moveItem(at: old, to: new)) != nil { clips[i].url = new }
        clips[i].sent = false
    }

    func toggle(_ clip: Clip) {
        if playingID == clip.id { stop(); return }
        stop()
        do {
            let p = try AVAudioPlayer(contentsOf: clip.url)
            p.prepareToPlay()
            guard p.play() else { return }
            player = p
            playingID = clip.id
            let dur = p.duration
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(dur + 0.1))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        } catch {
            print("[CCVoiceClips] 放不了：\(error.localizedDescription)")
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
        playingID = nil
    }

    private func transcriptURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).json") }
    private func bundleURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).bundle.json") }

    private func loadBundle(_ id: String) -> CCVoiceBundleRules.Bundle? {
        guard let data = try? Data(contentsOf: bundleURL(id)) else { return nil }
        return CCVoiceBundleRules.decode(data)
    }

    private func saveTranscript(_ t: CCVoiceNoteRules.Transcript) {
        let obj: [String: String] = ["id": t.id, "status": t.status.rawValue, "text": t.text]
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let dest = transcriptURL(t.id)
        Self.io.async { try? data.write(to: dest, options: .atomic) }   // 写盘不挡主线程
    }

    private func loadTranscript(_ id: String) -> CCVoiceNoteRules.Transcript? {
        guard let data = try? Data(contentsOf: transcriptURL(id)) else { return nil }
        return CCVoiceNoteRules.parseTranscript(data)   // 跟服务端发来的同一个格式，同一个解析
    }

    private func prune() {
        let keep = CCVoiceNoteRules.keepClips
        guard clips.count > keep else { return }
        for c in clips.prefix(clips.count - keep) {
            try? FileManager.default.removeItem(at: c.url)
            try? FileManager.default.removeItem(at: transcriptURL(c.id))
            try? FileManager.default.removeItem(at: bundleURL(c.id))
        }
        clips.removeFirst(clips.count - keep)
    }

    private func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var out: [Clip] = []
        for f in files where f.pathExtension == "m4a" {
            let parts = f.deletingPathExtension().lastPathComponent.split(separator: "_", maxSplits: 3)
            guard parts.count == 4, let ms = Double(parts[0]), let dms = Double(parts[1]) else { continue }
            out.append(Clip(id: String(parts[3]), date: Date(timeIntervalSince1970: ms / 1000),
                            duration: dms / 1000, url: f, sent: parts[2] == "1",
                            transcript: loadTranscript(String(parts[3])), bundle: loadBundle(String(parts[3]))))
        }
        clips = out.sorted { $0.date < $1.date }
        prune()
    }
}
