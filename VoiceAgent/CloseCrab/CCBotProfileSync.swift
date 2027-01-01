import Foundation
import LiveKit

/// bot 头像 emoji 跟服务端对齐 —— 动手那一层。规则（对齐、迁移、回包）全在 `CCBotProfileRules`（离线测过）。
///
/// - **拉**：App 启动、回前台、刷新房间列表时拉 `/api/rooms`（`CCRoomDirectory.refresh`），
///   拉到后 `didLoad` 逐个房间对齐本机缓存（`CCRoomIcons.map`）。**不做实时广播**（Chris 12-20 20:30）。
/// - **推**：用户改了头像 → 本机立刻显示 ＋ 记一条待推 → RPC `cc.profile.set` 发给那个房间 bot 的嘴。
///   房间没连着、老 bot（1400）、网络抖 —— 待推留着（存 UserDefaults），下次拉名单后 / 稍后重试再推。
/// - **迁移**：升级后第一次启动，本机设过的 emoji 记成 `ifUnset` 待推（先到先得）。
///
/// 只同步 emoji。传的图片、活脸仍然只在本机（图片盖在 emoji 上面画，见 `CCRoomIcons`）。
@MainActor
final class CCBotProfileSync {
    static let shared = CCBotProfileSync()

    private weak var rooms: CCRooms?
    private var pending: [String: CCBotProfileRules.Pending]
    private var inFlight: Set<String> = []
    private var retryTask: Task<Void, Never>?
    private var retriesLeft = 0
    private var lastForegroundPull: Date?

    private static let pendingKey = "cc.profile.pending"
    private static let migratedKey = "cc.profile.migrated.v1"
    /// 没推出去时每隔多久再试、最多试几次（之后等下一次拉名单）。
    private static let retryGap: Duration = .seconds(15)
    private static let maxRetries = 8
    /// 回前台拉名单的最短间隔：来回切 App 不用每次都拉。
    private static let foregroundPullGap: TimeInterval = 30

    /// 不是 bot 房间、不同步的键（「我的头像」）。成员牌子的键带 `|`，规则里另外排除。
    private var excluded: Set<String> { [CCMyAvatar.key] }

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.pendingKey),
           let p = try? JSONDecoder().decode([String: CCBotProfileRules.Pending].self, from: d) {
            pending = p
        } else {
            pending = [:]
        }
    }

    func attach(rooms: CCRooms) {
        self.rooms = rooms
        if !UserDefaults.standard.bool(forKey: Self.migratedKey) {
            // 迁移只排一次：已经有待推（用户刚改过）的房间不覆盖。
            for (room, p) in CCBotProfileRules.migration(localIcons: CCRoomIcons.shared.map, excluding: excluded)
                where pending[room] == nil {
                pending[room] = p
            }
            save()
            UserDefaults.standard.set(true, forKey: Self.migratedKey)
        }
        Task { await CCRoomDirectory.shared.refresh() }
    }

    /// App 回前台：拉一次名单（节流）。
    func foreground() {
        guard !CCRoomDirectory.shared.lastErrorRequiresRepairing else { return }
        let now = Date()
        if let last = lastForegroundPull, now.timeIntervalSince(last) < Self.foregroundPullGap { return }
        lastForegroundPull = now
        Task { await CCRoomDirectory.shared.refresh() }
    }

    /// 用户在 App 里改了某个房间的 emoji（空串＝恢复首字母）。本机已经写好了，这里只管推。
    func userSet(_ emoji: String, for room: String) {
        guard CCBotProfileRules.isRoomKey(room, excluding: excluded) else { return }
        pending[room] = .init(emoji: emoji.trimmingCharacters(in: .whitespacesAndNewlines), ifUnset: false)
        save()
        flush()
    }

    /// 立刻给房间 bot 发 `cc.profile.set {v:1, voice}`；返回 `nil` 表示成功，否则返回给人看的中文提示。
    func setVoice(_ voice: String, for room: String) async -> String? {
        let trimmed = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let rooms else { return "房间没连上，连上后再试" }
        guard let slot = rooms.slots.first(where: { $0.name == room }) else { return "找不到这个房间" }
        let lk = slot.session.room
        let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: room))
        guard lk.connectionState == .connected, lk.remoteParticipants[target] != nil else {
            return "房间没连上，连上后再试"
        }
        guard slot.serverSupportsVoice else {
            return CCBotProfileRules.voiceUnsupportedMessage
        }
        let raw: String
        do {
            CCPowerCount.rpc(room, CCBotProfileRules.rpc)
            raw = try await lk.localParticipant.performRpc(
                destinationIdentity: target,
                method: CCBotProfileRules.rpc,
                payload: CCBotProfileRules.voicePayload(trimmed),
                responseTimeout: 10
            )
        } catch {
            let ns = error as NSError
            if ns.code == 1400 || "\(error)".contains("1400") {
                return CCBotProfileRules.voiceUnsupportedMessage
            }
            return "换声音失败：\(error.localizedDescription)"
        }
        switch CCBotProfileRules.parseVoiceSetReply(raw, requested: trimmed) {
        case let .applied(saved):
            CCRoomDirectory.shared.applyVoice(saved, for: room)
            return nil
        case .unsupported:
            return CCBotProfileRules.voiceUnsupportedMessage
        }
    }

    /// 立刻给房间 bot 发 `cc.profile.set {v:1, lecture_media}`（严格 bool）；返回 `nil` 表示成功，否则返回提示文案。
    func setLectureMedia(_ enabled: Bool, for room: String) async -> String? {
        guard let rooms else { return "房间没连上，连上后再试" }
        guard let slot = rooms.slots.first(where: { $0.name == room }) else { return "找不到这个房间" }
        let lk = slot.session.room
        let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: room))
        guard lk.connectionState == .connected, lk.remoteParticipants[target] != nil else {
            return "房间没连上，连上后再试"
        }
        guard slot.serverSupportsLectureMode else {
            return CCBotProfileRules.lectureModeUnsupportedMessage
        }
        let raw: String
        do {
            CCPowerCount.rpc(room, CCBotProfileRules.rpc)
            raw = try await lk.localParticipant.performRpc(
                destinationIdentity: target,
                method: CCBotProfileRules.rpc,
                payload: CCBotProfileRules.lectureMediaPayload(enabled),
                responseTimeout: 10
            )
        } catch {
            let ns = error as NSError
            if ns.code == 1400 || "\(error)".contains("1400") {
                return CCBotProfileRules.lectureModeUnsupportedMessage
            }
            return "切换讲课模式失败：\(error.localizedDescription)"
        }
        switch CCBotProfileRules.parseLectureMediaSetReply(raw, requested: enabled) {
        case let .applied(saved):
            CCRoomDirectory.shared.applyLectureMedia(saved, for: room)
            slot.applyLectureMediaLocal(saved)
            return nil
        case .unsupported:
            return CCBotProfileRules.lectureModeUnsupportedMessage
        }
    }

    func toggleLectureMedia(for slot: CCRoomSlot) {
        let next = !slot.lectureMediaEnabled
        Task { @MainActor in
            if let err = await self.setLectureMedia(next, for: slot.name) {
                slot.showLectureToast(err)
            } else {
                slot.showLectureToast(next ? "已切换多媒体讲课模式，下一轮生效" : "已切换普通讲课模式，下一轮生效")
            }
        }
    }

    /// 拉到名单了（`CCRoomDirectory.refresh` 成功后调）：逐个房间对齐，再把待推的推一遍。
    func didLoad(_ profiles: [CCBotProfileRules.ServerRoom]) {
        var changed = false
        for p in profiles {
            let (action, drop) = CCBotProfileRules.reconcile(local: CCRoomIcons.shared.map[p.name],
                                                            server: p.avatar, pending: pending[p.name])
            apply(action, room: p.name)
            if drop, pending.removeValue(forKey: p.name) != nil { changed = true }
        }
        if changed { save() }
        retriesLeft = Self.maxRetries
        flush()
    }

    // MARK: - 推

    private func flush() {
        guard let rooms else { return }
        var waiting = false
        for (room, p) in pending where !inFlight.contains(room) {
            guard let slot = rooms.slots.first(where: { $0.name == room }) else { waiting = true; continue }
            let lk = slot.session.room
            let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: room))
            guard lk.connectionState == .connected, lk.remoteParticipants[target] != nil else { waiting = true; continue }
            inFlight.insert(room)
            Task { @MainActor in
                let raw: String
                do {
                    CCPowerCount.rpc(room, CCBotProfileRules.rpc)
                    raw = try await lk.localParticipant.performRpc(destinationIdentity: target,
                                                                   method: CCBotProfileRules.rpc,
                                                                   payload: CCBotProfileRules.payload(p),
                                                                   responseTimeout: 10)
                } catch {
                    // 老 bot（1400 方法不存在）/ 网络抖：留着，下次拉名单后再推。
                    self.inFlight.remove(room)
                    return
                }
                self.inFlight.remove(room)
                guard let reply = CCBotProfileRules.parseReply(raw) else { return }
                // 推的过程中用户又改了：这次的回包不作数，下一轮推新的。
                guard self.pending[room] == p else { self.flush(); return }
                let (action, drop) = CCBotProfileRules.afterReply(reply, local: CCRoomIcons.shared.map[room])
                self.apply(action, room: room)
                if drop {
                    self.pending.removeValue(forKey: room)
                    self.save()
                }
            }
        }
        if waiting { scheduleRetry() }
    }

    /// 房间还没连上：隔一会儿再试几次（连房间通常几秒内完成）。用完次数就等下一次拉名单。
    private func scheduleRetry() {
        guard retryTask == nil, retriesLeft > 0 else { return }
        retriesLeft -= 1
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: CCBotProfileSync.retryGap)
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            self.flush()
        }
    }

    private func apply(_ action: CCBotProfileRules.LocalAction, room: String) {
        switch action {
        case .keep: break
        case let .set(e): CCRoomIcons.shared.applyServer(e, for: room)
        case .clear: CCRoomIcons.shared.applyServer("", for: room)
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(pending) {
            UserDefaults.standard.set(d, forKey: Self.pendingKey)
        }
    }
}

extension CCRoomSlot {
    /// bot 那张嘴的 `cc.caps` 里有没有 `voice`。没有 ⇒ 不显示「换声音」菜单。
    var serverSupportsVoice: Bool {
        let id = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        let raw = session.room.remoteParticipants[id]?.attributes[CCQuoteRules.capsAttr] ?? serverCapsRaw
        return CCBotProfileRules.supportsVoice(capsRaw: raw.isEmpty ? nil : raw)
    }

    var serverSupportsLectureMode: Bool {
        let id = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        let raw = serverCapsRaw.isEmpty ? session.room.remoteParticipants[id]?.attributes[CCQuoteRules.capsAttr] : serverCapsRaw
        return CCBotProfileRules.supportsLectureMode(capsRaw: raw)
    }

    var serverSupportsLiveStage: Bool {
        let id = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        let raw = serverCapsRaw.isEmpty ? session.room.remoteParticipants[id]?.attributes[CCQuoteRules.capsAttr] : serverCapsRaw
        return CCBotProfileRules.supportsLiveStage(capsRaw: raw)
    }

    /// 优先读 LiveKit 参与者属性 `cc.lecture_media`（实时跨端对齐），缺失时退回 `/api/rooms` 缓存（缺省 true）。
    var lectureMediaEnabled: Bool {
        if let attr = CCBotProfileRules.parseLectureMediaAttr(serverLectureMediaAttr) { return attr }
        let id = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        if let live = CCBotProfileRules.parseLectureMediaAttr(
            session.room.remoteParticipants[id]?.attributes[CCBotProfileRules.lectureMediaAttr]
        ) {
            return live
        }
        return CCRoomDirectory.shared.lectureMedia(for: name)
    }
}
