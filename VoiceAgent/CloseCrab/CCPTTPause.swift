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
/// 按下同一帧本地先静（本地播放器 pause、这个房间远程音轨拧 0，Chris 12-20 09:32），开麦不等 RPC，服务端暂停异步发。
/// 松手当场还原音量、撤掉本地「先停着」（Chris 12-20 09:36），等暂停那一下发完（保证继续排在暂停后面到服务端），
/// 然后**直接发 `cc.playback.resume`**、不等回执。
///
/// ## 松手一定继续（Chris 12-21 08:20）
///
/// 这次按住期间发过暂停，松手就继续；唯一例外是按住期间本机用户自己点了暂停 / 停止 / 跳过（`CCPTTAudioRules.shouldResume`）。
/// 不看 App 此刻以为的状态，也不走 `CCPlaySync.command` 的换算（它在本机以为「已经在放」时什么都不发、以为「空闲」时会变成重播），
/// 而是原样发不点名的继续：服务端自己决定 —— 停着就接着放、两段之间就取消「下一段先停住」、已经在放就是空操作。
/// 12-21 00:18 的事故：按住期间发了暂停，松手按「还停在同一段」那套判断判成不继续，继续一次没发，服务端永远「用户暂停中」。
@MainActor
final class CCPTTPause {
    static let shared = CCPTTPause()

    private struct Weak { weak var slot: CCRoomSlot? }
    private var slots: [String: Weak] = [:]

    /// 一个房间这次按住发过暂停的账（有这一笔 ＝ 松手要继续）。`pausing` 是发暂停那一下。
    private struct Entry {
        var pausing: Task<Void, Never>
        /// 按住期间本机用户点过暂停 / 停止 / 跳过（`noteManual`）：松手不继续。
        var manualStop = false
    }

    private var entries: [String: Entry] = [:]
    /// 正在发继续（含重试）的房间。这时又按下：取消重试、也算在放（状态还没回到「在放」），新的暂停排在它后面发。
    private var resuming: [String: Task<Void, Never>] = [:]
    /// 欠一次继续：几次都没收到回执（多半断线了）。连上服务端后补发（`connectionUp`）；手动点了暂停 / 停止 / 跳过就清掉。
    private var owed: Set<String> = []
    /// 每按一次加一：松手的收尾等暂停发完时又按下了，就别继续 —— 连按时由最后一次松手负责继续。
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
        // 上一次松手的继续还在发 / 重试，或者还欠着：状态可能还是「停着」，也算在放 —— 这次照样停，松手由这次发继续。
        let pending = resuming[room] != nil || owed.contains(room)
        // 正在重试的继续取消：别让它在按住时到服务端把播放放起来（Chris 12-21 08:45）。欠账交给这次松手。
        resuming[room]?.cancel()
        owed.remove(room)
        guard CCPTTAudioRules.shouldPause(v, localPlayingThisRoom: localHere, resumePending: pending) else {
            CCPTTTrace.mark("按住说话：\(room) 没在放，不暂停")
            return
        }
        // ① 本地当场静掉
        silence(slot, pauseLocal: localHere)
        CCPTTTrace.mark("按住说话：本地先静 \(room)，再发服务端暂停 \(v.fid.isEmpty ? "-" : v.fid)")
        // ② 再发服务端暂停（排在上一次的继续后面，免得两条 RPC 次序反了）
        let prior = resuming[room]
        let task = Task { @MainActor in
            await prior?.value
            await local.perform(.pause, slot: slot, fid: nil, fromPTT: true)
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
            // 等暂停那一下发完：继续必须排在它后面到服务端（一般早就回来了）。
            for r in rooms { await entries[r]?.pausing.value }
            guard id == pressID else { return }          // 等的时候又按下了：留给最后一次松手
            for r in rooms {
                guard let e = entries.removeValue(forKey: r), let slot = slots[r]?.slot else { continue }
                guard CCPTTAudioRules.shouldResume(paused: true, manualStop: e.manualStop) else {
                    CCPTTTrace.mark("按住说话松手：\(r) 不继续（按住期间手动点了暂停 / 停止 / 跳过）")
                    CCPlaySyncDriver.shared.reconcile(r)     // 本地照状态对一次
                    continue
                }
                CCPTTTrace.mark("按住说话松手：继续 \(r)（cc.playback.resume，不点名）")
                sendResume(slot)
            }
        }
    }

    /// 发不点名的继续，没回执就按 `CCPTTAudioRules.resumeRetryDelays` 重试；都失败记欠账（Chris 12-21 08:45）。
    /// 记在 `resuming` 里：又按下 / 手动点了暂停等会 `cancel()` 它。继续是幂等的，多发不怕。
    private func sendResume(_ slot: CCRoomSlot) {
        let r = slot.name
        resuming[r]?.cancel()
        let t = Task { @MainActor in
            var attempt = 0
            while !Task.isCancelled {
                let json = await slot.playback.command("resume", payload: [:], refresh: false)
                if Task.isCancelled { return }
                switch CCPTTAudioRules.nextResumeStep(attempt: attempt, acked: json != nil) {
                case .done:
                    if attempt > 0 { CCPTTTrace.mark("继续 \(r)：第 \(attempt + 1) 次收到回执") }
                    return
                case let .retry(after):
                    CCPTTTrace.mark("继续 \(r)：没收到回执（\(slot.playback.lastError ?? "?")），\(after) 秒后重试")
                    try? await Task.sleep(for: .seconds(after))
                    attempt += 1
                case .owe:
                    owed.insert(r)
                    CCPTTTrace.mark("继续 \(r)：\(attempt + 1) 次都没回执，记欠账，连上后补发")
                    return
                }
            }
        }
        resuming[r] = t
        Task { @MainActor in
            await t.value
            if self.resuming[r] == t { self.resuming[r] = nil }
        }
    }

    /// 跟服务端通上了（`CCPlaySyncDriver` 拉到 / 收到状态时调，重连后第一次也走这里）：欠着继续就补发一次。
    /// 正按着说话（`entries` 有这间）不补 —— 那次松手会发。
    func connectionUp(room: String) {
        guard CCPTTAudioRules.replayOwed(owed: owed.contains(room), holding: entries[room] != nil,
                                         sending: resuming[room] != nil),
              let slot = slots[room]?.slot else { return }
        owed.remove(room)
        CCPTTTrace.mark("继续 \(room)：连上了，补发欠着的那次")
        sendResume(slot)
    }

    /// 本机用户按了播放控制（`CCLocalReplyPlayer.perform`，按住说话自己发的不算）：暂停 / 停止 / 跳过 ⇒ 这个房间松手不继续。
    func noteManual(room: String, _ intent: CCPlaybackRules.Intent) {
        let m: CCPTTAudioRules.Manual = switch intent {
        case .pause: .pause
        case .stop: .stop
        case .skip: .skip
        default: .other
        }
        guard CCPTTAudioRules.blocksResume(m) else { return }
        entries[room]?.manualStop = true
        // 他明确不想接着听：欠账清掉、正在重试的继续也停掉（不然重试到了会把他的暂停顶掉）。
        owed.remove(room)
        resuming[room]?.cancel()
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
