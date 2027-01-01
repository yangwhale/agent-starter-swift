import AVFoundation
import Foundation
import Observation

/// 用本地存下的完整音频（`CCReplyAudioStore`）放 bot 的某段回复。全 App 一个。
///
/// ## 规则（Chris 2026-12-09 08:10 原话要点）
///
/// - **本地有这段的文件 → 控制本地播放；没有 → 照旧发 RPC 控制远程。两条路互不影响。**
/// - 正在直播的那段一旦收到完整文件，用户点这段的控制按钮时**从当前播放位置切成本地播放**，
///   远程推过来的声音在 App 这边静音不播。
/// - 切本地本身不干预服务器推不推：服务器那边照常往下推，只是这台手机把 `<房间>-speaker` 那条音轨的
///   本地音量拧到 0（`CCRoomSlot.setSpeakerDucked`）。
/// - ⚠️ **但暂停 / 继续 / ±10 秒要同步给服务端**（2026-12-14 晚改，Chris 21:51：切到本地以后暂停不住）：
///   远程还推着同一段时只停本地、把远程那路还回来，等于没停。规则在 `CCPlaybackRules`，执行在下面的 `perform`；
///   气泡、播放条、手表、锁屏 / 耳机、实时活动全走 `perform`。
///
/// 直播段文件到了以后，点后退 / 暂停 / 继续 / 前进时从远程当前位置切过来（`handoffIfLive`）。
/// 原来气泡上那颗专门的「切到本地」（12-09 08:13 加）12-14 23:57 去掉了，切换能力本身不变。
///
/// ## 什么时候把远程的声音还回来
///
/// Chris 12-09 10:19 起交给直播时移（`CCLiveTimeshift`）：
///
/// - 本地出声期间远程**新说的话不再打断本地**（原来「新的一段直播开始就停本地」那条去掉了），进时移缓冲。
/// - 本地暂停 / 播完 / 停掉：缓冲里有积压就先放积压、远程继续压着，放空了才还；没积压立刻还。
/// - 这边只报告「本地出不出声」（`slot.setSpeakerDucked`），压不压远程由时移决定。
///
/// 本地在用的时候挂号要进度轮询（`pollOwner`）：`remoteDidRefresh` 靠它认出「远程推的就是本地在放的这段」。
///
/// ## 音频会话
///
/// 不碰。沿用 `CCAudioSessionPolicy` 管着的那个（没录音 `.playback`、录音 `.playAndRecord`），
/// `AVAudioPlayer` 就在里面放 —— 跟 `CCVoiceClips` 回放自己的原声是同一个做法。
///
/// ## 界面靠什么跟着变（Chris 12-09 09:37 / 09:40 真机反馈后补的）
///
/// - **判断「本地装着哪段」只读可观察的 `room` / `fid`。** 原来 `isLoaded` 先看
///   `@ObservationIgnored` 的 `player`，为 nil 时短路、根本没读 `room` / `fid` ——
///   SwiftUI 只登记了「没装」那一刻实际读到的属性，切本地之后没人通知气泡重算：
///   ±10 秒一直是灰的（`.disabled`）、进度条不出来、暂停 / 播放图标不换。
/// - **「在说话」也要跟直播一样亮绿框、动柱子。** 直播时那些由服务端活跃说话人检测
///   （`<房间>-speaker` 参与者的 `isSpeaking`）驱动；本地播放时远程那条在本端静音、
///   而且多半根本没在推（重播旧段），所以这里开 `isMeteringEnabled` 自己量电平，
///   按服务端同一套门槛算 `isSpeaking`，由 `CCRoomSlot.updateSpeaking` 合并。
///   只在出声时跑 100 ms 的表头循环，暂停 / 停掉 / 播完立刻停。
@MainActor
@Observable
final class CCLocalReplyPlayer {
    static let shared = CCLocalReplyPlayer()

    /// 本地装着的是哪个房间的哪一段。没装 ＝ nil。**暂停时也还装着。**
    private(set) var room: String?
    private(set) var fid: String?
    /// 正在出声。
    private(set) var isPlaying = false
    /// 已放秒数 / 总秒数（界面画进度用，出声时 0.2 秒刷一次；暂停 / 拖动时当场写）。
    private(set) var played: Double = 0
    private(set) var duration: Double = 0
    /// 本地这段此刻「在说话」：跟服务端活跃说话人检测同一套判据（见 `meterTick`）。
    /// 绿框 / 活脸由 `CCRoomSlot.updateSpeaking` 把它和远程的合并。
    private(set) var isSpeaking = false
    /// 柱子用的 0–1 电平，映射跟 `CCVoiceMeter.level(of:)` 一样（-50…0 dB → 0…1）。不出声 ＝ 0。
    private(set) var barLevel: Float = 0

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var finishRelay: FinishRelay?
    @ObservationIgnored private weak var slot: CCRoomSlot?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// 第几次装段。播完回调是异步回到主线程的，旧段的回调靠它认出自己过期了。
    @ObservationIgnored private var generation = 0
    /// 本地播完了、远程还在推同一段：先不还声音，等远程播完 / 换段（见类注释）。
    @ObservationIgnored private var holdDuckFor: (room: String, fid: String)?
    @ObservationIgnored private weak var holdSlot: CCRoomSlot?
    /// 表头循环的计数：每 4 拍（400 ms）判一次在不在说话，期间超过门槛的拍数。
    @ObservationIgnored private var gateTicks = 0
    @ObservationIgnored private var gateActive = 0
    /// 在途的「切到本地」（`handoffIfLive` 还在拉进度）：切完按 `wantPaused` 停 / 放。
    /// 切换途中按的暂停 / 继续当场改这里（`CCPlaybackRules.fold`），切完不会自己又放起来。
    @ObservationIgnored private var pendingHandoff: (room: String, fid: String, wantPaused: Bool)?
    /// 暂停按在两段之间（什么都没在出声）：这个时刻之前自动开播的那段先停住（`CCPlaybackRules.holdNext`）。
    @ObservationIgnored private var holdUntil: [String: Date] = [:]
    /// 每个房间的播放操作排成一串依次做（`perform`）：后按的看到的是前一下做完以后的状态。
    @ObservationIgnored private var chains: [String: Task<Void, Never>] = [:]
    /// 这次装段出声时压不压远程那路（`play(duck:)`）。
    @ObservationIgnored private var ducks = true

    private static let pollOwner = "local-reply"

    /// 这段是不是本地装着的那段（暂停中也算）。
    ///
    /// ⚠️ **只读可观察的 `room` / `fid`，别加 `player != nil &&`。** `player` 是
    /// `@ObservationIgnored`，放在前面一短路，界面就没登记 `room` / `fid` ——
    /// 切本地之后气泡不重算（12-09 09:37 那三个毛病的根因）。`room` / `fid` 跟 `player`
    /// 同进同出（`play` 一起写、`teardownPlayer` 一起清），读它们就够了。
    func isLoaded(room: String, fid: String?) -> Bool {
        fid != nil && self.fid == fid && self.room == room
    }

    /// 这个房间有没有本地装着的段。
    func isLoaded(room: String) -> Bool { self.fid != nil && self.room == room }

    /// 本地播完了、远程还在推同一段（在本端静音着）：这段在界面上算「没在放」，再按播放从头放本地。
    func isHolding(room: String, fid: String?) -> Bool {
        guard let h = holdDuckFor, let fid else { return false }
        return h.room == room && h.fid == fid
    }

    // MARK: - 动作

    /// 从 `offset` 秒开始本地放这一段。`paused` ＝ 装好、定好位置，但先不出声（直播时按「暂停」切过来）。
    /// 本地没有这段的文件返回 false —— 调用方退回远程 RPC。
    ///
    /// `duck` ＝ 出声时把远程那路压住（老路：本地和直播可能同时有声）。跟服务端状态走时给 false（2026-12-15）：
    /// 那时服务端说 local 就不推流，没有要压的；压了反而会让直播时移把下一段的流攒起来晚放。
    @discardableResult
    func play(slot: CCRoomSlot, fid: String, at offset: Double = 0, paused: Bool = false, duck: Bool = true) -> Bool {
        #if os(iOS) || os(visionOS)
            if !paused, CCAudioSessionPolicy.shared.isYielded {
                CCAudioSessionPolicy.shared.log("让出期间拦截激活尝试：来源=CCLocalReplyPlayer.play(\(slot.name) \(fid)) → 已拦下")
                return false
            }
        #endif
        guard let url = CCReplyAudioStore.shared.url(room: slot.name, fid: fid) else { return false }
        // 整段读进内存再放：ALAC 约 43 KB/s，几分钟也就十来 MB，换来「文件被 20 段上限删掉也不影响正在放的」。
        guard let data = try? Data(contentsOf: url) else { return false }
        let p: AVAudioPlayer
        do {
            p = try AVAudioPlayer(data: data, fileTypeHint: AVFileType.m4a.rawValue)
        } catch {
            print("[CCLocalReplyPlayer] 放不了 \(fid)：\(error.localizedDescription)")
            return false
        }
        let old = self.slot
        teardownPlayer()
        if let old, old !== slot { release(old) }
        if let h = holdSlot, h !== slot { release(h) }
        holdDuckFor = nil
        holdSlot = nil

        generation += 1
        let relay = FinishRelay(onFinish: Self.makeFinish(generation))
        p.delegate = relay
        p.isMeteringEnabled = true      // 绿框 / 柱子用（`meterTick`）
        p.prepareToPlay()
        p.currentTime = max(0, min(offset, max(p.duration - 0.1, 0)))
        if !paused, !p.play() {
            print("[CCLocalReplyPlayer] play() 返回 false：\(fid)")
            release(slot)          // 本地没起来：远程的声音别还压着
            return false
        }
        player = p
        finishRelay = relay
        self.slot = slot
        room = slot.name
        self.fid = fid
        duration = p.duration
        played = p.currentTime
        isPlaying = !paused
        if isPlaying { CCCardAudio.shared.pauseAll() }
        ducks = duck
        // 只有真在出声才占住远程那路；暂停着装段不占（Chris 12-09 10:00：不播就别占着）。
        if duck { slot.setSpeakerDucked(!paused) }
        slot.playback.acquirePolling(Self.pollOwner)
        startTicker()
        // 本地只留 20 段，按「最后取回 / 播放时间」排（Chris 12-10）：放了一次就算新用过。
        CCReplyAudioStore.shared.touch(room: slot.name, fid: fid)
        return true
    }

    /// 本地暂停。`keepDuck` ＝ 远程那路先别还回来（远程还推着同一段，等服务端停了再由 `releaseDuck` 还）。
    ///
    /// Chris 12-09 10:00：本地一暂停就别占着，远程那路原样放回去 —— 远程推的是**别的段**时仍然如此；
    /// 推的是**同一段**时立刻还回来就是 12-14 21:51 那个「暂停不住」，见 `CCPlaybackRules`。
    func pauseLocal(keepDuck: Bool = false) {
        guard let p = player, isPlaying else { return }
        p.pause()
        isPlaying = false
        played = p.currentTime
        if !keepDuck { slot?.setSpeakerDucked(false) }
        startTicker()                   // 收表头循环、「在说话」归零
    }

    /// 本地继续。播到头了再按就从头放。
    func resumeLocal() {
        #if os(iOS) || os(visionOS)
            if CCAudioSessionPolicy.shared.isYielded {
                CCAudioSessionPolicy.shared.log("让出期间拦截激活尝试：来源=CCLocalReplyPlayer.resume(\(room ?? "?") \(fid ?? "?")) → 已拦下")
                return
            }
        #endif
        guard let p = player, !isPlaying else { return }
        if p.currentTime >= p.duration - 0.05 { p.currentTime = 0 }
        isPlaying = p.play()
        if isPlaying { CCCardAudio.shared.pauseAll() }
        if isPlaying, ducks { slot?.setSpeakerDucked(true) }
        played = p.currentTime
        startTicker()
    }

    /// 播放器此刻的位置（秒，现读 `AVAudioPlayer`，不等 0.2 秒一次的 `played`）。没装 0。
    var currentPosition: Double { player?.currentTime ?? 0 }

    /// 定到 `t` 秒（跟服务端状态对齐用，2026-12-15）。在放的接着放，停着的停在那儿。超过结尾夹在结尾前一点。
    func setPosition(_ t: Double) {
        guard let p = player else { return }
        p.currentTime = max(0, min(t, max(p.duration - 0.05, 0)))
        played = p.currentTime
        if isPlaying, !p.isPlaying {
            isPlaying = p.play()
            if !isPlaying { startTicker() }
        }
    }

    /// 前后拖 `seconds` 秒（负数往回）。拖过结尾 ＝ 播完。
    func seek(by seconds: Double) {
        guard let p = player else { return }
        let target = p.currentTime + seconds
        if target >= p.duration {
            finished()
            return
        }
        p.currentTime = max(0, target)
        played = p.currentTime
        // 暂停中拖：AVAudioPlayer 不会自己出声，界面靠上面这次写 `played` 刷新。
        // 在放中拖：正常情况下设 `currentTime` 不会让它停；万一停了（没核实过会不会发生）就补一次 `play()`。
        if isPlaying, !p.isPlaying {
            isPlaying = p.play()
            if !isPlaying { startTicker() }   // 没起来：收循环、灭绿框
        }
    }

    /// 停掉本地、把远程的声音还回来。
    func stop() {
        let s = slot
        teardownPlayer()
        if let s { release(s) }
        if let h = holdSlot { release(h) }
        holdDuckFor = nil
        holdSlot = nil
    }

    // MARK: - 远程那边的进度（`CCPlaybackRemote.refresh` 回调）

    func remoteDidRefresh(room: String, fid: String, active: Bool, paused: Bool = false, played: Double = 0) {
        // Chris 12-09 10:19：新的一段直播不再打断本地，进时移缓冲（`CCLiveTimeshift`）。
        // 只剩一件事：远程推的就是本地正在放的这段（手动切到本地的直播段），那份跟本地重复，缓冲里的丢掉 ——
        // 不然本地放完，时移会把同一段再念一遍。
        if isPlaying, self.room == room, active, !fid.isEmpty, fid == self.fid {
            CCLiveTimeshift.shared.dropDuplicate(room: room)
        }
    }

    // MARK: - 内部

    private func finished() {
        // 播完立刻把远程那路还回去，不再「等远程同一段播完」（Chris 12-09 10:00：播完了就别占着）。
        // 远程还推着同一段（切到本地的直播段）：时移里攒着的是重复的那份，先丢掉，别播完又念一遍尾巴。
        let s = slot
        if let s, let f = fid, s.playback.isActive, s.playback.fid == f {
            CCLiveTimeshift.shared.dropDuplicate(room: s.name)
        }
        teardownPlayer()
        if let s { release(s) }
    }

    private func didFinish(generation g: Int) {
        guard g == generation, player != nil else { return }
        finished()
    }

    /// 只拆本地播放器，不动远程音量。
    private func teardownPlayer() {
        let old = slot
        ticker?.cancel()
        ticker = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        finishRelay = nil
        slot = nil
        room = nil
        fid = nil
        isPlaying = false
        played = 0
        duration = 0
        barLevel = 0
        if isSpeaking {
            isSpeaking = false
            old?.localSpeechChanged()
        }
    }

    /// 还远程声音、退掉进度轮询的号。
    private func release(_ s: CCRoomSlot) {
        s.setSpeakerDucked(false)
        s.playback.releasePolling(Self.pollOwner)
    }

    /// 出声时才跑的 100 ms 循环：表头（绿框 / 柱子）＋ 每 2 拍写一次 `played`（进度条）。
    /// 没在出声（暂停、没装）就不起、已起的收掉 —— 别空转。幂等，状态一变就调。
    private func startTicker() {
        ticker?.cancel()
        ticker = nil
        guard player != nil, isPlaying else {
            barLevel = 0
            setLocalSpeaking(false)
            return
        }
        gateTicks = 0
        gateActive = 0
        ticker = Task { [weak self] in
            var n = 0
            while !Task.isCancelled {
                guard let self, let p = self.player, self.isPlaying else { return }
                // 播放器自己停了（来电 / 别的 App 抢了音频会话打断）而我们没收到通知：
                // 把状态同步成暂停，图标换回三角、绿框灭掉。播到结尾的由 delegate 收尾（`finished`）。
                if !p.isPlaying {
                    self.isPlaying = false
                    self.played = p.currentTime
                    self.barLevel = 0
                    self.setLocalSpeaking(false)
                    self.ticker = nil
                    return
                }
                self.meterTick(p)
                if n % 2 == 0 { self.played = p.currentTime }
                n += 1
                try? await Task.sleep(for: .milliseconds(CCLocalReplyPlayer.meterIntervalMs))
            }
        }
    }

    private static let meterIntervalMs = 100

    /// 服务端（LiveKit SFU）活跃说话人检测的默认门槛，照 `pkg/sfu/audio/audiolevel.go`
    /// `DefaultAudioLevelConfig`：`ActiveLevel 35`（-35 dBov）、`MinPercentile 40`、`UpdateInterval 400` ms ——
    /// 每 400 ms 一个窗口，超过 -35 dB 的时间占到 40% 以上就算在说话。
    /// 这里 100 ms 采一拍、4 拍一窗、≥ 2 拍（200 ms ≥ 160 ms）超门槛算说话。
    /// 量法不完全一样（服务端读每个包的 RFC 6464 电平，这里读 `AVAudioPlayer` 的平均功率），
    /// 但门槛和节奏对齐了，绿框闪的样子接近直播。
    /// 直播时移（`CCLiveTimeshift.meter`）也用这三个，所以不是 private。
    static let activeDB: Float = -35
    static let gateWindowTicks = 4
    static let gateMinActiveTicks = 2

    private func meterTick(_ p: AVAudioPlayer) {
        p.updateMeters()
        var db: Float = -160
        for c in 0 ..< max(p.numberOfChannels, 1) {
            db = max(db, p.averagePower(forChannel: c))
        }
        // 柱子：跟 `CCVoiceMeter.level(of:)` 同一个 -50…0 dB 映射，喂进同一套泵。
        barLevel = min(max((db + 50) / 50, 0), 1)
        if db > Self.activeDB { gateActive += 1 }
        gateTicks += 1
        if gateTicks >= Self.gateWindowTicks {
            setLocalSpeaking(gateActive >= Self.gateMinActiveTicks)
            gateTicks = 0
            gateActive = 0
        }
    }

    /// 变了才写、才通知槽位（只在真翻转时让绿框重算）。
    private func setLocalSpeaking(_ on: Bool) {
        guard on != isSpeaking else { return }
        isSpeaking = on
        slot?.localSpeechChanged()
    }

    /// ⚠️ **必须 nonisolated 构造**（同 `CCBackgroundMic.makeTap`）：播完回调由 AVFoundation 调，
    /// 写在 MainActor 方法里的闭包会被推断成 MainActor 隔离，不在主线程调就是隔离断言崩溃。
    nonisolated private static func makeFinish(_ generation: Int) -> @Sendable () -> Void {
        { _ = Task { @MainActor in CCLocalReplyPlayer.shared.didFinish(generation: generation) } }
    }

    /// `AVAudioPlayer.delegate` 是弱引用，这里由播放器持有它。照 `CCVoiceNote.TranscriptDelegate` 的写法。
    private final class FinishRelay: NSObject, AVAudioPlayerDelegate, @unchecked Sendable {
        private let onFinish: @Sendable () -> Void
        init(onFinish: @escaping @Sendable () -> Void) {
            self.onFinish = onFinish
            super.init()
        }
        nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
            onFinish()
        }
    }
}

// MARK: - 播放控制：气泡、播放条、手表、锁屏 / 耳机、实时活动全走这一条（2026-12-14 晚）

extension CCLocalReplyPlayer {
    /// 这段此刻是不是远程正在直播的那段（暂停中也算）。判据是最近一次 `progress`：
    /// `fid` 对得上、`active` 为真。
    static func isRemoteLive(_ slot: CCRoomSlot, fid: String?) -> Bool {
        guard let fid else { return false }
        return slot.playback.isActive && slot.playback.fid == fid
    }

    /// 这个房间此刻的播放状态，**唯一的读法**（`CCPlaybackRules.Snapshot`）：本地播放器 ＋ 远程进度 ＋
    /// 远程在本端压没压 ＋ 服务端说轮到 App 本地播的那段。
    func snapshot(_ slot: CCRoomSlot) -> CCPlaybackRules.Snapshot {
        let p = slot.playback
        let mine = room == slot.name
        return CCPlaybackRules.Snapshot(
            localFid: mine ? fid : nil, localPlaying: mine && isPlaying,
            remoteActive: p.isActive, remotePaused: p.isPaused, remoteFid: p.fid, remoteTotal: p.total,
            ducked: slot.speakerDucked, turnFid: CCReplyQueue.shared.currentFid(room: slot.name),
            queued: p.queued)
    }

    /// 用户按了一颗播放控制。`fid` ＝ 气泡点名的那段；nil ＝ 一颗键不点名（耳机、锁屏、手表、实时活动），作用于当前段。
    ///
    /// - 同一个房间的操作**排成一串依次做**：后按的看到的是前一下做完以后的状态，不会两下同时去切本地、互相踩。
    /// - 正在切到本地时按的暂停 / 继续当场记进那次切换（`CCPlaybackRules.fold`），切完按最后一次的意思停 / 放。
    /// - 决定在 `CCPlaybackRules.decide`（离线可测），这里只执行。
    ///
    /// - Parameter refreshFirst: 先拉一次远程进度再判断。一颗键（锁屏时轮询可能停着、本地状态是旧的）必须给 true，
    ///   理由见 `CCNowPlaying.toggle(via:)`；气泡上点的、本地没装着这段时也会自动先拉。
    /// - Parameter fromPTT: 按住说话自己发的暂停 / 继续（`CCPTTPause`）。其余都是用户按的：暂停 / 停止 / 跳过记一笔，松手时不继续。
    func perform(_ intent: CCPlaybackRules.Intent, slot: CCRoomSlot, fid: String?, refreshFirst: Bool = false,
                 fromPTT: Bool = false, skipScope: String? = nil, replayQueue: [String]? = nil) async {
        if !fromPTT { CCPTTPause.shared.noteManual(room: slot.name, intent) }
        var reclaimedFromYield = false
        #if os(iOS) || os(visionOS)
            if CCAudioSessionPolicy.shared.isYielded {
                let stateIsPlaying: Bool = {
                    if let st = CCPlaySyncDriver.shared.effective(slot.name)?.st { return st == .playing }
                    return (room == slot.name && isPlaying) || (slot.playback.isActive && !slot.playback.isPaused)
                }()
                if CCAudioRecoveryRules.AudioYield.shouldReclaimForUserPlayback(
                    Self.yieldAction(for: intent),
                    fromPTT: fromPTT,
                    stateIsPlaying: stateIsPlaying,
                    isYielded: true
                ) {
                    reclaimedFromYield = true
                    CCAudioSessionPolicy.shared.reclaimIfYielded(source: "用户显式播放(\(Self.intentLabel(intent)))")
                }
            }
        #endif
        // 服务端支持播放状态（2026-12-15）：每颗键都只改服务端状态，本机跟着状态走（`CCPlaySyncDriver`）——
        // Mac 上点重播，戴着耳机的手机一起响（Chris 11:07）。老服务端才走下面那套本地 / 远程分开判的老路。
        //
        // ⚠️ 老路只留给**明确**的老服务端（拉 `cc.playback.state` 回「没这个方法」）。拉不到状态（超时、bot 正在重启）照样走
        // 改状态的 RPC —— 12-15 13:23 iPhone 拉状态撞上 jarvis 重启，被当成老服务端锁在老路上，之后手机上的重播 / 暂停
        // 全是 `localPlay` / `localPause`：只动手机自己、一个 RPC 都没发，Mac 当然跟不上（Chris 13:27）。
        // Chris 14:21：「手机上那几个控制键一点，就把播放抢到手机本地去了……缓存条一直在那儿跳」—— 就是这条老路：
        // `localPlay` / `.handoff` 用 duck 压住远程那路去放本地文件，服务端状态没变、直播流照推，直播时移把推来的流攒进
        // 积压（`CCTimeshiftBar`「积压 N 秒」那条就是缓存条）。统一状态模式下这条路走不到：每一下都发 RPC。
        // 2026-12-18 起本机有这段文件时**先动本地播放器再发 RPC**（Chris：「本地已经下载好了，应该是本地操作」），
        // live 段也放本地、直播流在本端拧到 0（`CCRoomSlot.liveSuppressed`，不经 duck / 直播时移，不攒积压）——
        // 规则在 `CCPlaySync`（`Takeover` / `predict` / `Pending`），执行在 `CCPlaySyncDriver.perform` / `reconcile`。
        let driver = CCPlaySyncDriver.shared
        var synced = driver.synced(slot.name)
        if !synced { synced = await driver.pull(slot) }      // 还没收到过状态：先拉一次
        if CCPlaySync.route(synced: synced, legacy: driver.isLegacy(slot.name)) == .state {
            await driver.perform(intent, slot: slot, fid: fid, refreshFirst: refreshFirst,
                                 fromPTT: fromPTT, reclaimedFromYield: reclaimedFromYield,
                                 skipScope: skipScope, replayQueue: replayQueue)
            return
        }
        var intent = intent
        let name = slot.name
        if let h = pendingHandoff, h.room == name, let want = CCPlaybackRules.fold(intent, wantPaused: h.wantPaused) {
            if intent == .toggle { intent = want ? .pause : .resume }   // 已经折进切换里了，排队的那次别再翻一遍
            pendingHandoff?.wantPaused = want
            CCPTTTrace.mark("切本地途中按了 \(intent)：切完\(want ? "先停住" : "接着放")")
        }
        let prev = chains[name]
        let op = intent
        let task = Task { @MainActor [weak slot] in
            await prev?.value
            guard let slot else { return }
            await self.run(op, slot: slot, fid: fid, refreshFirst: refreshFirst)
        }
        chains[name] = task
        await task.value
        if chains[name] == task { chains[name] = nil }
    }

    private func run(_ intent: CCPlaybackRules.Intent, slot: CCRoomSlot, fid: String?, refreshFirst: Bool) async {
        // 本地装着点名的那段：全在本机，不用等网络。其余情况要看远程，先拉一次（轮询最多差 1 秒）。
        if refreshFirst || fid == nil || snapshot(slot).localFid != fid {
            await slot.playback.refresh()
        }
        let s = snapshot(slot)
        let acts = CCPlaybackRules.decide(intent, fid: fid,
                                          hasFile: { CCReplyAudioStore.shared.has(room: slot.name, fid: $0) }, s)
        CCPTTTrace.mark("播放控制 \(intent) \(fid ?? "当前段")：本地 \(s.localFid ?? "-")\(s.localPlaying ? "在放" : "停")"
            + " 远程 \(s.remoteFid.isEmpty ? "-" : s.remoteFid)\(s.remoteActive ? (s.remotePaused ? "暂停" : "在推") : "空")"
            + "\(s.ducked ? "（本端压着）" : "") 轮到 \(s.turnFid ?? "-") → \(acts)")
        for a in acts {
            guard await execute(a, slot: slot) else { break }
        }
    }

    /// 做一个动作。返回 false ＝ 后面的别做了（切换途中用户改了主意，交给排在后面的那次操作）。
    private func execute(_ a: CCPlaybackRules.Action, slot: CCRoomSlot) async -> Bool {
        let p = slot.playback
        switch a {
        case let .localPause(keepDuck):
            pauseLocal(keepDuck: keepDuck)
        case .localResume:
            resumeLocal()
        case let .localSeek(d):
            seek(by: d)
        case .localStop:
            stop()
        case let .localPlay(f):
            if !play(slot: slot, fid: f) { await replayOrFetch(slot, fid: f) }
        case let .handoff(f, delta, paused):
            let ok = await handoffIfLive(slot, fid: f, delta: delta, paused: paused)
            if !ok {
                // 远程已经不在推这段了：要出声的从头本地放；要停住的什么都不用做。
                if !paused, delta == 0 { play(slot: slot, fid: f) }
                return true
            }
            // 切换途中用户改了主意（暂停 ⇄ 继续）：后面那些是按原来的意思排的。
            if isLoaded(room: slot.name, fid: f), isPlaying == paused { return false }
        case .releaseDuck:
            CCLiveTimeshift.shared.dropDuplicate(room: slot.name)
            if !(isLoaded(room: slot.name) && isPlaying) { slot.setSpeakerDucked(false) }
        case let .remotePause(f):
            await p.pause(fid: f)
        case let .remoteResume(f):
            await p.resume(fid: f)
        case .remoteStop:
            await p.stop()
        case let .remoteSeek(r):
            await p.seek(r)
        case let .remoteReplay(f):
            if let f { await replayOrFetch(slot, fid: f) } else { await p.replay() }
        case let .remoteSkip(f):
            await p.skip(fid: f)
        case .holdNext:
            holdUntil[slot.name] = Date().addingTimeInterval(CCPlaybackRules.holdWindow)
            CCPTTTrace.mark("暂停按在两段之间：\(Int(CCPlaybackRules.holdWindow)) 秒内自动开播的那段先停住")
            // 远程可能刚开始推新的一段（轮询还没看到）：拉一次，在出声就停掉；没在出声就不点名地暂停 ——
            // 服务端记下「下一段先停住」（12-14 22:49：暂停 ＝ 整个队列停，不只是 3 秒窗口里的那一段）。
            await p.refresh()
            let s = snapshot(slot)
            if CCPlaybackRules.remoteAudible(s) { await p.pause(fid: s.remoteFid) } else { await p.pause() }
        case .clearHold:
            holdUntil[slot.name] = nil
        }
        return true
    }

    /// `CCReplyQueue` 轮到一段本地播。用户暂停着就装好先停住：服务端说的（`serverHeld`，`cc.reply.turn paused`），
    /// 或者暂停刚按在两段之间、服务端还没收到（`holdNext` 有效期内）—— 后者要告诉服务端这段停着。
    func startQueued(slot: CCRoomSlot, fid: String, serverHeld: Bool = false) -> Bool {
        let local = CCPlaybackRules.startsPaused(now: Date(), holdUntil: holdUntil[slot.name])
        if local || serverHeld { holdUntil[slot.name] = nil }
        let hold = local || serverHeld
        guard play(slot: slot, fid: fid, paused: hold) else { return false }
        if hold {
            CCPTTTrace.mark("回复语音 \(fid) 轮到了，但用户暂停着：先停住")
            if !serverHeld { Task { await slot.playback.pause(fid: fid) } }
        }
        return true
    }

    /// 这段正在直播的话，从远程当前位置切到本地；不在直播返回 false、什么都不做。
    ///
    /// **只在人点了播放控制时调**（经 `perform` → `CCPlaybackRules` 的 `.handoff`）。Chris 12-09 08:16：文件到了以后**绝对不要自动切** ——
    /// 时间轴对不准的话切的那一下会卡、回闪或跳一段。
    ///
    /// 位置怎么对：**先 RPC 拉一次进度**拿 `played`（不信轮询缓存，那个最多差 1 秒），
    /// 远程在出声的话再加 **RPC 往返时间的一半**做补偿 —— `played` 是服务端回包那一刻的位置。
    /// 远程停着（暂停时先停服务端再切，见 `CCPlaybackRules`）就不补偿。
    ///
    /// 拉进度的这段时间里用户按的暂停 / 继续记在 `pendingHandoff.wantPaused`，装段时用最后那次的。
    ///
    /// - Parameters:
    ///   - delta: 在远程位置上再挪几秒（直播段上点 ±10 秒时用）。
    ///   - paused: 切完先不出声。
    @discardableResult
    func handoffIfLive(_ slot: CCRoomSlot, fid: String, delta: Double = 0, paused: Bool) async -> Bool {
        let name = slot.name
        pendingHandoff = (name, fid, paused)
        defer { if pendingHandoff?.room == name { pendingHandoff = nil } }
        let p = slot.playback
        let clock = ContinuousClock()
        let t0 = clock.now
        await p.refresh()
        let rtt = clock.now - t0
        guard Self.isRemoteLive(slot, fid: fid) else { return false }
        let want = pendingHandoff?.wantPaused ?? paused
        let rttSec = Double(rtt.components.seconds) + Double(rtt.components.attoseconds) / 1e18
        let comp = p.isPaused ? 0 : rttSec / 2
        let remoteAt = p.played
        let start = max(0, remoteAt + comp + delta)
        let ok = play(slot: slot, fid: fid, at: start, paused: want)
        CCPTTTrace.mark(String(format: "切本地 %@：远程 %.2fs%@ RTT %.0fms 补偿 %.2fs 挪 %+.0fs → 本地起点 %.2fs（%@）%@",
                               fid, remoteAt, p.isPaused ? "（远程暂停中）" : "", rttSec * 1000, comp, delta,
                               played, want ? "先停住" : "接着放", ok ? "" : " ⚠️ 本地没起来"))
        return ok
    }

    /// 本地没有这段：先让服务端重播（原来那条路）；服务端重播不了（重播缓存没了、播放器不在 —— 新设备上翻很早的
    /// 补拉记录就是这样）再用 `cc.audio` 把这段取回来本地放（`CCHistoryAudio`，Chris 2026-12-10）。
    /// 都不行，气泡上写「音频已过期」/「没取到」（`CCReplyControls` 读 `CCHistoryAudio.status`）。
    private func replayOrFetch(_ slot: CCRoomSlot, fid: String) async {
        if await slot.playback.replayChecked(fid: fid) { return }
        if await CCHistoryAudio.shared.fetch(slot, kind: .reply, ref: fid) != nil {
            play(slot: slot, fid: fid)
        }
    }

    private static func yieldAction(for intent: CCPlaybackRules.Intent) -> CCAudioRecoveryRules.AudioYield.UserPlaybackAction {
        switch intent {
        case .resume: .resume
        case .replay: .replay
        case .seek: .seek
        case .skip: .skip
        case .toggle: .toggle
        case .pause: .pause
        case .stop: .stop
        }
    }

    private static func intentLabel(_ intent: CCPlaybackRules.Intent) -> String {
        switch intent {
        case .resume: "播放/继续"
        case .replay: "重播"
        case let .seek(d): String(format: "拖进度%+.0fs", d)
        case .skip: "跳过本段"
        case .toggle: "播放/暂停键"
        case .pause: "暂停"
        case .stop: "停止"
        }
    }
}
