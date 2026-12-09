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
/// - **不要去干预服务器推不推**：切本地时不发 pause / stop，服务器那边照常往下推，
///   只是这台手机把 `<房间>-speaker` 那条音轨的本地音量拧到 0（`CCRoomSlot.setSpeakerDucked`）。
///   飞书卡片、别的设备听到的完全不受影响。
///
/// Chris 12-09 08:13 追加：气泡上第五颗「切到本地」—— 直播信号断断续续时手动切过来（`handoffIfLive`）。
///
/// ## 什么时候把远程的声音还回来
///
/// - 用户停了本地（`stop()`），或者新的一段直播开始了（远程 fid 变了、而且在播）—— 立刻还，本地停掉。
/// - 本地**播完了**：远程要是还在推**同一段**（本地往前拖过、比远程先到结尾），先不还，
///   等远程那段播完或换段再还 —— 不然刚听完的尾巴会被远程再念一遍。
/// - 本地**暂停**不还：暂停是「先别出声」，这时候把远程放出来就是另一种出声。
///
/// 远程换没换段靠 `CCPlaybackRemote.refresh()` 每次拉完进度回调 `remoteDidRefresh`。
/// 本地在用的时候挂号要进度轮询（`pollOwner`），保证锁屏 / 聊天页关着时也能及时发现新的一段。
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
    /// 开始本地播时远程在播哪段。远程换成别的段而且在播 ＝ 新的一段直播开始了。
    @ObservationIgnored private var remoteFidAtStart = ""
    /// 本地播完了、远程还在推同一段：先不还声音，等远程播完 / 换段（见类注释）。
    @ObservationIgnored private var holdDuckFor: (room: String, fid: String)?
    @ObservationIgnored private weak var holdSlot: CCRoomSlot?
    /// 表头循环的计数：每 4 拍（400 ms）判一次在不在说话，期间超过门槛的拍数。
    @ObservationIgnored private var gateTicks = 0
    @ObservationIgnored private var gateActive = 0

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
    @discardableResult
    func play(slot: CCRoomSlot, fid: String, at offset: Double = 0, paused: Bool = false) -> Bool {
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
        remoteFidAtStart = slot.playback.fid
        slot.setSpeakerDucked(true)
        slot.playback.acquirePolling(Self.pollOwner)
        startTicker()
        return true
    }

    /// 暂停 ⇄ 继续。播到头了再按就从头放。
    func toggle() {
        guard let p = player else { return }
        if isPlaying {
            p.pause()
            isPlaying = false
        } else {
            if p.currentTime >= p.duration - 0.05 { p.currentTime = 0 }
            isPlaying = p.play()
        }
        played = p.currentTime
        startTicker()                   // 在出声就起表头循环，停了就收（含「在说话」归零）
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

    /// 上一次看到的远程状态（只用来判断「远程被别处动过」）。
    @ObservationIgnored private var lastRemote: (room: String, fid: String, sounding: Bool, played: Double)?

    func remoteDidRefresh(room: String, fid: String, active: Bool, paused: Bool = false, played: Double = 0) {
        let sounding = active && !paused
        let prev = lastRemote
        lastRemote = (room, fid, sounding, played)
        // 远程「被别处动过」：飞书那边点了重播（同一段位置往回跳）、或者点了继续（从不出声变成出声）。
        // 本地这时没在出声（暂停 / 播完在等），就把控制权还给远程：停本地、还声音。
        // 本地正在出声时不让 —— 本地是用户在手机上主动选的。
        // Chris 12-09 09:56：「本地暂停或不播的时候，飞书点了重播，远程又推同一条，你得给飞书留一点控制力。」
        let pokedElsewhere: Bool = {
            guard let prev, prev.room == room, sounding, !fid.isEmpty else { return false }
            if !prev.sounding { return true }                                  // 继续 / 重新开始
            if prev.fid == fid, played + 2 < prev.played { return true }       // 同一段往回跳（重播）
            return false
        }()
        if player != nil, self.room == room {
            // 新的一段直播开始了：停本地、还声音（Chris 12-09 规则）。
            if active, !fid.isEmpty, fid != remoteFidAtStart { stop(); return }
            if pokedElsewhere, !isPlaying {
                CCPTTTrace.mark("本地回放：远程被别处动了（fid \(fid) 位置 \(String(format: "%.1f", played)) s），本地没在放 → 交还远程")
                stop()
            }
            return
        }
        if let h = holdDuckFor, h.room == room, !active || fid != h.fid || pokedElsewhere {
            stop()
        }
    }

    // MARK: - 内部

    private func finished() {
        let endedFid = fid
        let endedRoom = room
        let s = slot
        teardownPlayer()
        // 远程还在推同一段：先不还声音（不然尾巴再念一遍），等它播完 / 换段。
        if let s, let endedFid, let endedRoom, s.playback.isActive, s.playback.fid == endedFid {
            holdDuckFor = (endedRoom, endedFid)
            holdSlot = s
            return
        }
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
    private static let activeDB: Float = -35
    private static let gateWindowTicks = 4
    private static let gateMinActiveTicks = 2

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

// MARK: - 按钮该走本地还是远程（气泡、手表共用这一份判断）

extension CCLocalReplyPlayer {
    /// 本地秒数换成服务端 seek 的比例：长度未知时退回 15%（同耳机遥控）。
    private static func remoteRatio(_ p: CCPlaybackRemote, seconds: Double) -> Double {
        if let total = p.total, total > 0 { min(seconds / total, 1) } else { 0.15 }
    }

    /// 这段此刻是不是远程正在直播的那段（暂停中也算）。判据是最近一次 `progress`：
    /// `fid` 对得上、`active` 为真。
    static func isRemoteLive(_ slot: CCRoomSlot, fid: String?) -> Bool {
        guard let fid else { return false }
        return slot.playback.isActive && slot.playback.fid == fid
    }

    /// 第五颗「切到本地」该不该出现：**文件到了 ＋ 这段正在直播 ＋ 还没切过来**。
    func canHandoff(_ slot: CCRoomSlot, fid: String?) -> Bool {
        CCReplyAudioStore.shared.has(room: slot.name, fid: fid)
            && Self.isRemoteLive(slot, fid: fid)
            && !isLoaded(room: slot.name, fid: fid)
    }

    /// 切本地之后先出不出声。
    enum HandoffMode {
        /// 接着放（第五颗按钮、远程本来就停着时按「继续」）
        case play
        /// 停在当前位置先不出声（远程在出声时按「暂停」）
        case pause
        /// 看远程：在出声 → `.pause`，停着 → `.play`
        case toggle
    }

    /// 这段正在直播的话，从远程当前位置切到本地；不在直播返回 false、什么都不做。
    ///
    /// **只在人点了按钮时调**（第五颗「切到本地」，或者直播段上的其他控制）。
    /// Chris 12-09 08:16：文件到了以后**绝对不要自动切** —— 时间轴对不准的话切的那一下会卡、
    /// 回闪或跳一段；先手动用，觉得效果可以再改自动。
    ///
    /// 位置怎么对：**先 RPC 拉一次进度**拿 `played`（不信轮询缓存，那个最多差 1 秒），
    /// 远程在出声的话再加 **RPC 往返时间的一半**做补偿 —— `played` 是服务端回包那一刻的位置，
    /// 回包路上的这半程远程还在往前播。补偿量和切换前后的位置记进 `CCPTTTrace`，
    /// 以后靠它评估能不能自动切。只读进度，不发任何控制给服务器。
    ///
    /// - Parameter delta: 在远程位置上再挪几秒（直播段上点 ±10 秒时用）。
    @discardableResult
    func handoffIfLive(_ slot: CCRoomSlot, fid: String, delta: Double = 0, mode: HandoffMode) async -> Bool {
        let p = slot.playback
        let clock = ContinuousClock()
        let t0 = clock.now
        await p.refresh()
        let rtt = clock.now - t0
        guard Self.isRemoteLive(slot, fid: fid) else { return false }
        let rttSec = Double(rtt.components.seconds) + Double(rtt.components.attoseconds) / 1e18
        let comp = p.isPaused ? 0 : rttSec / 2
        let remoteAt = p.played
        let start = max(0, remoteAt + comp + delta)
        let paused: Bool = switch mode {
        case .play: false
        case .pause: true
        case .toggle: !p.isPaused
        }
        let ok = play(slot: slot, fid: fid, at: start, paused: paused)
        CCPTTTrace.mark(String(format: "切本地 %@：远程 %.2fs%@ RTT %.0fms 补偿 %.2fs 挪 %+.0fs → 本地起点 %.2fs（%@）%@",
                               fid, remoteAt, p.isPaused ? "（远程暂停中）" : "", rttSec * 1000, comp, delta,
                               played, paused ? "先停住" : "接着放", ok ? "" : " ⚠️ 本地没起来"))
        return ok
    }

    /// 暂停 / 播放那一颗。
    func routeToggle(_ slot: CCRoomSlot, fid: String?) async {
        if isLoaded(room: slot.name, fid: fid) { toggle(); return }
        // 本地刚播完、远程还在本端静音地推同一段：界面上这段是「播放」，按了就本地从头放
        // （同 `toggle` 的「播到头了再按就从头放」），别去接远程的位置。
        if let fid, isHolding(room: slot.name, fid: fid), play(slot: slot, fid: fid) { return }
        if let fid, CCReplyAudioStore.shared.has(room: slot.name, fid: fid) {
            // 正在直播：远程在出声 → 这一下是「暂停」：切到本地、停在当前位置、远程静音；
            //          远程本来就停着 → 这一下是「继续」：从远程停住的位置本地接着放。
            // 不在直播：本地从头放（`handoffIfLive` 已经刷过一次进度，`remoteFidAtStart` 是新的）。
            // 远程在本端静音着（本地正装着别的段）：远程「在出声」用户也听不见，界面显示的是「播放」，
            // 按了就该出声 —— 切过来接着放，别按 `.toggle` 当成「暂停」停住。
            let mode: HandoffMode = slot.speakerDucked ? .play : .toggle
            if await handoffIfLive(slot, fid: fid, mode: mode) { return }
            play(slot: slot, fid: fid)
            return
        }
        // 本地没有 → 照旧远程（跟原来气泡上那颗的三档一样）。
        let wasDucked = slot.speakerDucked
        stopIfLoaded(slot)
        let p = slot.playback
        // 远程本来就在推这段、只是本端静音着：把声音还回来就是「播放」，别再发 pause。
        if wasDucked, p.isActive, !p.isPaused, fid == nil || p.fid == fid { return }
        if let fid, !(p.fid == fid && p.isActive) {
            await p.replay(fid: fid)
        } else if p.isActive {
            if p.isPaused { await p.resume() } else { await p.pause() }
        } else {
            await p.replay()
        }
    }

    /// 重播那一颗：本地有就本地从头放，没有就远程重播。
    func routeReplay(_ slot: CCRoomSlot, fid: String?) async {
        if let fid, CCReplyAudioStore.shared.has(room: slot.name, fid: fid) {
            // 先刷一次远程进度：`play` 要记「开始时远程在播哪段」，拿旧值的话
            // 下一次轮询会把远程当前段误认成「新的一段开始了」，刚起的本地马上被停。
            await slot.playback.refresh()
            if play(slot: slot, fid: fid) { return }
        }
        stopIfLoaded(slot)
        if let fid { await slot.playback.replay(fid: fid) } else { await slot.playback.replay() }
    }

    /// ±10 秒那两颗。`sign` 是 ±1。
    func routeSeek(_ slot: CCRoomSlot, fid: String?, sign: Double, seconds: Double = 10) async {
        if isLoaded(room: slot.name, fid: fid) { seek(by: sign * seconds); return }
        if let fid, CCReplyAudioStore.shared.has(room: slot.name, fid: fid),
           await handoffIfLive(slot, fid: fid, delta: sign * seconds, mode: .play) {
            return
        }
        stopIfLoaded(slot)
        let p = slot.playback
        await p.seek(sign * Self.remoteRatio(p, seconds: seconds))
    }

    /// 要走远程了：这个房间本地若装着别的段，先停掉、把远程声音还回来 —— 不然远程那边动了也听不见。
    private func stopIfLoaded(_ slot: CCRoomSlot) {
        if isLoaded(room: slot.name) || holdDuckFor?.room == slot.name { stop() }
    }

    // MARK: 手表四角遥控（作用于「当前那段」，不点名 fid）

    /// 手表上的暂停 / 播放：本地装着这个房间的段就控本地；没有就看远程当前段本地有没有文件。
    func watchToggle(_ slot: CCRoomSlot) async {
        if isLoaded(room: slot.name) { toggle(); return }
        await slot.playback.refresh()
        let fid = slot.playback.fid
        if !fid.isEmpty, CCReplyAudioStore.shared.has(room: slot.name, fid: fid) {
            await routeToggle(slot, fid: fid)
        } else {
            stopIfLoaded(slot)
            _ = await slot.playback.smartToggle()
        }
    }

    func watchReplay(_ slot: CCRoomSlot) async {
        if isLoaded(room: slot.name), let fid { play(slot: slot, fid: fid); return }
        await slot.playback.refresh()
        let fid = slot.playback.fid
        await routeReplay(slot, fid: fid.isEmpty ? nil : fid)
    }

    func watchSeek(_ slot: CCRoomSlot, sign: Double, seconds: Double) async {
        if isLoaded(room: slot.name) { seek(by: sign * seconds); return }
        await slot.playback.refresh()
        let fid = slot.playback.fid
        await routeSeek(slot, fid: fid.isEmpty ? nil : fid, sign: sign, seconds: seconds)
    }
}
