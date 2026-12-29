import Foundation

/// 按住说话时**暂停播放、松手继续**（耗电案例第 8 项；Chris 12-20 09:19–09:20 取代原来的「按下压低」）。
///
/// ## 12-21 08:57 Chris 拍板：不再有自己的一套暂停 / 继续，直接复用播放控制按钮
///
/// 按下 ＝ 用户点了一下「暂停」，松手 ＝ 用户点了一下「播放 / 继续」—— 调的是气泡 / 播放条 / 锁屏那几颗键同一个函数
/// （`CCLocalReplyPlayer.perform` → 服务端播放状态，多端同步），不另写 RPC、不另写状态判断、不加重试。之后什么时候播起来，
/// 完全交给按钮原有的同步机制。之前为按住说话专门加的东西（「还停在同一段才继续」、直接发不点名继续的旁路、重试 / 欠账 /
/// 重连补发）都删了。
///
/// 只记一个布尔（`paused`）：这次按下时这个房间确实在放、所以按了暂停。没在放就不按暂停，松手也不按播放。
///
/// ## 手感
///
/// 按下同一帧本机先静（Chris 12-20 09:32：「无脑先把本地停一下，停了以后再发信号给服务器」）：本地播放器 pause、
/// 这个房间的远程音轨拧 0、不归服务端管的声音（历史语音、自己的原声回放、直播时移积压）本地停。松手同一帧还原
/// （Chris 12-20 09:36）。这部分不经服务端，按下当场就停。
///
/// ## 次序
///
/// 每个房间的「按暂停 / 按播放」排成一串依次做（`chain`）：松手的播放一定在按下的暂停之后到服务端；
/// 快速连按时，后一次按下等前一次松手的播放做完再看在不在放，不会出现「按住时旧的播放才到、又放起来」。
@MainActor
final class CCPTTPause {
    static let shared = CCPTTPause()

    private struct Weak { weak var slot: CCRoomSlot? }
    private var slots: [String: Weak] = [:]

    /// 这次按下按了暂停的房间（松手要按播放）。
    private var paused: Set<String> = []
    /// 按住期间本机用户点了暂停 / 停止 / 跳过的房间：松手不按播放（见 `noteManual`）。
    private var manualStop: Set<String> = []
    /// 每个房间按暂停 / 按播放的那一串。
    private var chain: [String: Task<Void, Never>] = [:]
    /// 正按着的房间（按下到松手）。
    private var holding: String?

    private init() {}

    /// 房间槽位建好时登记（弱引用）。
    func register(_ slot: CCRoomSlot) {
        slots[slot.name] = Weak(slot: slot)
    }

    /// 按下（`CCVoiceNote.press`）。同步返回，不挡开麦。
    func press(room: String) {
        holdUnmanaged(true)
        CCCardAudio.shared.pauseAll()
        guard let slot = slots[room]?.slot else { return }
        holding = room
        manualStop.remove(room)
        let local = CCLocalReplyPlayer.shared
        let localHere = local.isPlaying && local.room == room
        // ① 本机当场静音
        slot.pttLocalHeld = true
        if localHere { local.pauseLocal() }
        slot.setPTTSilenced(true)
        // ② 在放就等于点了一下「暂停」
        enqueue(room) { [weak self] in
            guard let self, self.holding == room, !self.paused.contains(room) else { return }
            guard CCPTTAudioRules.shouldPause(Self.view(slot), localPlayingThisRoom: localHere) else {
                CCPTTTrace.mark("按住说话：\(room) 没在放，不按暂停")
                return
            }
            self.paused.insert(room)
            CCPTTTrace.mark("按住说话：\(room) 按暂停（同播放控制按钮）")
            await local.perform(.pause, slot: slot, fid: nil, fromPTT: true)
        }
    }

    /// 松手（录完发送、作废、失败都走这里，`CCVoiceNote.stopRecorder` / `releaseSession` / `fail`）。重复调是空操作。
    func release() {
        holdUnmanaged(false)
        guard let room = holding else { return }
        holding = nil
        guard let slot = slots[room]?.slot else { return }
        // ① 本机还原
        slot.pttLocalHeld = false
        slot.setPTTSilenced(false)
        // ② 按过暂停就等于点了一下「播放 / 继续」
        enqueue(room) { [weak self] in
            guard let self, self.holding != room, self.paused.remove(room) != nil else {
                CCPlaySyncDriver.shared.reconcile(room)
                return
            }
            guard CCPTTAudioRules.shouldResume(paused: true, manualStop: self.manualStop.contains(room)) else {
                CCPTTTrace.mark("按住说话松手：\(room) 按住期间手动点了暂停 / 停止 / 跳过，不按播放")
                CCPlaySyncDriver.shared.reconcile(room)
                return
            }
            CCPTTTrace.mark("按住说话松手：\(room) 按播放（同播放控制按钮）")
            await CCLocalReplyPlayer.shared.perform(.resume, slot: slot, fid: nil, fromPTT: true)
        }
    }

    /// 本机用户按了播放控制（`CCLocalReplyPlayer.perform`，按住说话自己按的不算）。
    /// 按住期间点了暂停 / 停止 / 跳过 ⇒ 松手不按播放：停止之后再按播放会变成从头重播，暂停之后再按就把他的暂停顶掉了。
    func noteManual(room: String, _ intent: CCPlaybackRules.Intent) {
        guard holding == room else { return }
        let m: CCPTTAudioRules.Manual = switch intent {
        case .pause: .pause
        case .stop: .stop
        case .skip: .skip
        default: .other
        }
        if CCPTTAudioRules.blocksResume(m) { manualStop.insert(room) }
    }

    /// 排进这个房间的那一串（前一个做完再做这一个）。
    private func enqueue(_ room: String, _ op: @escaping @MainActor () async -> Void) {
        let prev = chain[room]
        let t = Task { @MainActor in
            await prev?.value
            await op()
        }
        chain[room] = t
        Task { @MainActor in
            await t.value
            if self.chain[room] == t { self.chain[room] = nil }
        }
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
        return CCPTTAudioRules.View(st: st, fid: s.fid)
    }
}
