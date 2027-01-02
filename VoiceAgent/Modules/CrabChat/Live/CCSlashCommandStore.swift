import Foundation
import LiveKit
import Observation

/// 单房间的斜杠命令缓存与 RPC 拉取器（`cc.commands`，契约 1.1）。
/// 连上后拉一次缓存，重连或 `cc.boot` 变化时再拉；`cc.caps` 不含 `"commands"` 时安静降级为空。
@MainActor
@Observable
final class CCSlashCommandStore {
    let roomName: String
    @ObservationIgnored private let room: Room
    @ObservationIgnored private let target: Participant.Identity

    private(set) var commands: [CCSlashCommand] = []
    private(set) var isSupported: Bool = false
    private(set) var hasLoaded: Bool = false

    @ObservationIgnored private var speakerWasPresent = false
    @ObservationIgnored private var fetchTriggered = false
    @ObservationIgnored private var fetching = false
    @ObservationIgnored private var fetchAgain = false

    init(room: Room, roomName: String) {
        self.room = room
        self.roomName = roomName
        target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
    }

    /// 在房间状态刷新或参与者属性变化时调用：仅在首次支持、重连回到房间或尚未触发拉取时发起 RPC。
    func observe(capsOverride: String? = nil) {
        let speaker = room.remoteParticipants[target]
        let present = speaker != nil
        let capsRaw = capsOverride ?? speaker?.attributes[CCContract.capsAttr]
        let supported = present && CCSlashCommandRules.supportsCommands(capsRaw: capsRaw)

        if !present {
            speakerWasPresent = false
            fetchTriggered = false
            if isSupported { isSupported = false }
            if hasLoaded { hasLoaded = false }
            return
        }

        if !supported {
            speakerWasPresent = true
            fetchTriggered = false
            if isSupported { isSupported = false }
            if hasLoaded { hasLoaded = false }
            if !commands.isEmpty { commands = [] }
            return
        }

        let reconnected = !speakerWasPresent
        speakerWasPresent = true
        if !isSupported { isSupported = true }
        if reconnected || !fetchTriggered {
            fetchTriggered = true
            fetch(reason: reconnected ? "bot 进房间" : "支持 commands")
        }
    }

    /// 服务端重启（`cc.boot` 变化）时强制刷新缓存。
    func forceRefresh(reason: String) {
        guard let speaker = room.remoteParticipants[target] else {
            fetchTriggered = false
            return
        }
        let supported = CCSlashCommandRules.supportsCommands(capsRaw: speaker.attributes[CCContract.capsAttr])
        guard supported else {
            if isSupported { isSupported = false }
            if hasLoaded { hasLoaded = false }
            if !commands.isEmpty { commands = [] }
            return
        }
        if !isSupported { isSupported = true }
        fetchTriggered = true
        fetch(reason: reason)
    }

    /// 用户输入 `/` 时若缓存为空（例如首次拉取失败）则触发一次补拉；已有缓存或正在拉取时不重复调。
    func ensureLoaded() {
        observe()
        guard isSupported, !hasLoaded, !fetching else { return }
        fetch(reason: "输入 / 补拉")
    }

    private func fetch(reason: String) {
        if fetching {
            fetchAgain = true
            return
        }
        fetching = true
        fetchAgain = false
        let started = Date()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.fetching = false
                if self.fetchAgain {
                    self.fetchAgain = false
                    self.fetch(reason: "排队补拉")
                }
            }
            guard self.room.remoteParticipants[self.target] != nil else { return }
            do {
                let raw = try await self.room.localParticipant.performRpc(
                    destinationIdentity: self.target,
                    method: CCContract.RPC.commands,
                    payload: "{}",
                    responseTimeout: 8
                )
                guard let parsed = CCSlashCommandRules.parse(Data(raw.utf8)) else {
                    CCDiagLog.shared.write("CCSlashCmd", "\(self.roomName) cc.commands 回包无效（\(reason)）")
                    return
                }
                if self.commands != parsed { self.commands = parsed }
                if !self.hasLoaded { self.hasLoaded = true }
                CCDiagLog.shared.write("CCSlashCmd", "\(self.roomName) 拉取 \(parsed.count) 条命令（\(reason)，\(Int(Date().timeIntervalSince(started) * 1000))ms）")
            } catch {
                CCDiagLog.shared.write("CCSlashCmd", "\(self.roomName) cc.commands 失败（\(reason)，\(Int(Date().timeIntervalSince(started) * 1000))ms）：\(CCDiagLog.describe(error))")
            }
        }
    }
}
