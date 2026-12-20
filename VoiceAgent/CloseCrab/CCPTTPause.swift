import Foundation

/// 按住说话时**暂停播放、松手继续**（耗电案例第 8 项；Chris 12-20 09:19–09:20，取代原来的「按下压低」）。
///
/// Chris：「按住按钮的时候，你能先把声音扣住吗？不管是本地还是远程的，先暂停一下，我松手以后你再继续播。」
///
/// ## 两类声音
///
/// - **归服务端播放状态管的**（本地回复文件、live 段的直播流、本机接管的 live 段）：发服务端暂停 / 继续
///   （跟气泡上的暂停 / 继续同一条 `CCLocalReplyPlayer.perform` → `CCPlaySyncDriver.perform`），所有设备一起停、一起继续。
///   本机有这段文件时 `perform` 先停本地播放器再发 RPC，所以本机当场就停；服务端暂停后直播段播放器也停、不再推流。
///   只停**按住说话发往的那个房间**，别的房间照放。规则（停不停、继不继续）在 `CCPTTAudioRules`。
/// - **不归服务端管的**（历史语音、自己的原声回放、直播时移在放的积压）：本地直接暂停，松手恢复。不分房间，响着的都停。
///
/// ## 快
///
/// 按下同一帧本地先静（本地播放器 pause、这个房间远程音轨拧 0，Chris 09:32），开麦不等 RPC，服务端暂停异步发。
/// 松手当场还原音量、撤掉本地「先停着」（Chris 09:36），再等暂停那一下落定（一般早就回来了），按此刻的状态判断要不要继续
/// （`CCPTTAudioRules.shouldResume`），要继续就异步发、不等回执 —— 按下后 RPC 还没回来就松手也是这个顺序，最后状态一致。
/// 继续在尾音录完时就发出去（不等上传），赶在这条语音转写完之前到服务端：服务端在「暂停着」时收到新消息会解除暂停、
/// 丢掉旧段（`discord_voice_sidecar.user_returned`），继续先到就不会走到那一支。
@MainActor
final class CCPTTPause {
    static let shared = CCPTTPause()

    private struct Weak { weak var slot: CCRoomSlot? }
    private var slots: [String: Weak] = [:]

    /// 一个房间这次按下的账。`pausing` 发暂停那一下，返回「是我们停的」那一笔（没停 nil）。
    private struct Entry {
        var pausing: Task<CCPTTAudioRules.Hold?, Never>
        /// 期间本机用户自己按过播放控制（`noteManual`）。
        var manual = false
    }

    private var entries: [String: Entry] = [:]
    /// 正在发继续的房间：这时又按下，等继续回来再判断要不要停（不然看到的是「还停着」，就不停了）。
    private var resuming: [String: Task<Void, Never>] = [:]
    /// 每按一次加一：松手的收尾等暂停回来时又按下了，就别继续（留给下一次松手）。
    private var pressID = 0

    private init() {}

    /// 房间槽位建好时登记（弱引用）。
    func register(_ slot: CCRoomSlot) {
        slots[slot.name] = Weak(slot: slot)
    }

    /// 按下（`CCVoiceNote.press`）。同步返回，不挡开麦。
    ///
    /// 要停的话**同一帧**本地先静（Chris 12-20 09:32：「无脑先把本地停一下，停了以后再发信号给服务器」）：
    /// 本地播放器当场 pause、这个房间的远程音轨拧到 0（直播段不等服务端停推流），然后才异步发服务端暂停。
    func press(room: String) {
        pressID += 1
        holdUnmanaged(true)
        guard let slot = slots[room]?.slot else { return }
        let local = CCLocalReplyPlayer.shared
        let localHere = local.isPlaying && local.room == room
        // 上一次松手的收尾还没做完（暂停还没回来时又按下）：那一笔原样留着，不再发一遍暂停；本地照样当场静掉
        // （松手时已经还原过了）。
        if entries[room] != nil {
            silence(slot, pauseLocal: localHere)
            return
        }
        let v = Self.view(slot)
        // 刚发出去的继续（上一次松手）还没落定：状态可能还是「停着」，也算在放。
        guard CCPTTAudioRules.shouldPause(v, localPlayingThisRoom: localHere) || resuming[room] != nil else {
            CCPTTTrace.mark("按住说话：\(room) 没在放，不暂停")
            return
        }
        // ① 本地当场静掉
        silence(slot, pauseLocal: localHere)
        CCPTTTrace.mark("按住说话：本地先静 \(room)，再发服务端暂停 \(v.fid.isEmpty ? "-" : v.fid)")
        // ② 再发服务端暂停（排在上一次的继续后面，免得两条 RPC 次序反了）
        let prior = resuming[room]
        let hold = CCPTTAudioRules.hold(for: v)
        let task = Task<CCPTTAudioRules.Hold?, Never> { @MainActor in
            await prior?.value
            await local.perform(.pause, slot: slot, fid: nil, fromPTT: true)
            return hold
        }
        entries[room] = Entry(pausing: task)
    }

    /// 本地当场静掉：本地播放器 pause、这个房间的远程音轨拧 0、对齐别把本地又放起来。
    private func silence(_ slot: CCRoomSlot, pauseLocal: Bool) {
        slot.pttLocalHeld = true
        if pauseLocal { CCLocalReplyPlayer.shared.pauseLocal() }
        slot.setPTTSilenced(true)
    }

    /// 松手（录完发送、作废、失败都走这里，`CCVoiceNote.stopRecorder` / `releaseSession` / `fail`）。重复调是空操作。
    ///
    /// Chris 12-20 09:36：「松手直接把音量调回来，然后告诉服务器接着播就完了，别等流到了再调音量，来了就播。」
    /// ⇒ 松手当场还原（远程音量只剩静音 / 时移压着两项，本地「先停着」撤掉），要继续就异步发继续，不等回执。
    /// 服务端暂停期间本来就不推流，提前还原音量不漏声。
    func release() {
        holdUnmanaged(false)
        guard !entries.isEmpty else { return }
        for r in entries.keys {
            guard let slot = slots[r]?.slot else { continue }
            slot.pttLocalHeld = false
            slot.setPTTSilenced(false)
        }
        let id = pressID
        let rooms = Array(entries.keys)
        Task { @MainActor in
            // 判断要按暂停落定后的状态：等暂停那一下（一般早就回来了）。
            for r in rooms { _ = await entries[r]?.pausing.value }
            guard id == pressID else { return }          // 等的时候又按下了：留给那一次松手
            for r in rooms {
                guard let e = entries.removeValue(forKey: r) else { continue }
                let hold = await e.pausing.value
                guard let slot = slots[r]?.slot else { continue }
                let v = Self.view(slot)
                guard CCPTTAudioRules.shouldResume(hold, manual: e.manual, now: v) else {
                    CCPTTTrace.mark("按住说话松手：\(r) 不继续（\(e.manual ? "期间手动操作过" : "状态已变：\(v.st) \(v.fid)")）")
                    CCPlaySyncDriver.shared.reconcile(r)     // 本地照状态对一次
                    continue
                }
                CCPTTTrace.mark("按住说话松手：继续 \(r) 的 \(v.fid)")
                // 异步发，不等回执。记着它只为了：这时又按下，下一条暂停排在它后面发。
                let t = Task { @MainActor in
                    await CCLocalReplyPlayer.shared.perform(.resume, slot: slot, fid: nil, fromPTT: true)
                }
                resuming[r] = t
                Task { @MainActor in
                    await t.value
                    if self.resuming[r] == t { self.resuming[r] = nil }
                }
            }
        }
    }

    /// 本机用户按了播放控制（`CCLocalReplyPlayer.perform`，按住说话自己发的不算）：这个房间松手时不自作主张继续。
    func noteManual(room: String) {
        entries[room]?.manual = true
    }

    /// 不归服务端状态管的声音：本地直接停 / 还。各自记着「是按住说话停的」，没停过的还是空操作。
    private func holdUnmanaged(_ on: Bool) {
        CCHistoryAudio.shared.pttHold(on)
        CCLiveTimeshift.shared.pttHold(on)
        for w in slots.values { w.slot?.voiceNote.clips.pttHold(on) }
    }

    /// 这个房间此刻的播放状态：跟状态走的用本机此刻按的那份（含本机先动、还没落定的）；老服务端用远程进度换算。
    private static func view(_ slot: CCRoomSlot) -> CCPTTAudioRules.View {
        let p = slot.playback
        let s = CCPlaySyncDriver.shared.effective(slot.name) ?? CCPlaySync.fallbackState(CCPlaySync.RemoteView(
            active: p.isActive, paused: p.isPaused, fid: p.fid, played: p.played, total: p.total, queued: p.queued))
        let st: CCPTTAudioRules.Play = switch s.st {
        case .playing: .playing
        case .paused: .paused
        case .idle: .idle
        }
        return CCPTTAudioRules.View(st: st, fid: s.fid, hold: s.hold, queue: s.queue)
    }
}
