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
        let url: URL
        /// 发出去了没有（失败的也留着，方便回放查原因）
        var sent: Bool
    }

    private(set) var clips: [Clip] = []
    /// 正在放的那条
    private(set) var playingID: String?

    @ObservationIgnored private let dir: URL
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var stopTask: Task<Void, Never>?

    init(room: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        dir = base.appendingPathComponent("voice-clips/\(room)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
    }

    /// 收下一段刚录好的（把文件挪进来），返回 clip id。`duration` 传 nil 就从文件里读（手表那段）。
    @discardableResult
    func add(from file: URL, duration: TimeInterval?, sent: Bool) -> String? {
        let duration = duration ?? ((try? AVAudioPlayer(contentsOf: file))?.duration ?? 0)
        let id = UUID().uuidString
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
        clips.append(Clip(id: id, date: date, duration: duration, url: dest, sent: sent))
        prune()
        return id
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

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        player?.stop()
        player = nil
        playingID = nil
    }

    private func prune() {
        let keep = CCVoiceNoteRules.keepClips
        guard clips.count > keep else { return }
        for c in clips.prefix(clips.count - keep) {
            try? FileManager.default.removeItem(at: c.url)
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
                            duration: dms / 1000, url: f, sent: parts[2] == "1"))
        }
        clips = out.sorted { $0.date < $1.date }
        prune()
    }
}
