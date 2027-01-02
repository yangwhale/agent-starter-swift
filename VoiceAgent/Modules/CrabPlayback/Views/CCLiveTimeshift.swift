@preconcurrency import AVFoundation
import Foundation
import LiveKit
import Observation
import SwiftUI

/// 直播时移缓冲：本地回放（`CCLocalReplyPlayer`）出声期间，bot 那张嘴（`<房间>-speaker`）新说的话
/// 不再打断本地、也不丢，先存起来；本地一停就从积压处接着放，追上直播再把远程那路还回去。全 App 一个。
///
/// Chris 12-09 10:19：新回复不打断本地，进缓冲；本地停了先放积压，放空了回直播；底下一条积压控制条，
/// 「最新」＝ 丢掉积压直接回直播。
///
/// ## 三个状态
///
/// - `idle`：没绑房间，远程那路按原样出声。
/// - `buffering`：本地在出声 → 远程那路本端静音（`CCRoomSlot.applySpeakerDuck`），收到的帧进缓冲。
/// - `playing`：本地停了、缓冲里有东西 → 用自己的 `AVAudioEngine` 按顺序放缓冲，远程照旧静音，
///   新来的帧接着追加到尾部。放空了（追上直播）→ 回 `idle`，远程那路复原。
///
/// 本地停的时候缓冲是空的 → 直接回 `idle`（等于原来的规则：还远程）。
/// 「压不压远程」从此由这里一处决定：本地回放只报告自己出不出声（`CCRoomSlot.setSpeakerDucked` 转到 `localAudible`）。
///
/// ## 为什么能在远程静音时还拿到声音（读过 client-sdk-swift 2.17.0 ＋ 它用的 WebRTC M150 源码）
///
/// - `RemoteAudioTrack.volume` 写的是 `RTCAudioSource.volume` → `AudioRtpReceiver::OnSetVolume`
///   → `AudioReceiveStreamImpl::SetGain` → `ChannelReceive::SetChannelOutputVolumeScaling`（只存一个增益）。
/// - `RemoteAudioTrack.add(audioRenderer:)` 挂在 `RemoteAudioSource` 的 sink 上，数据来自
///   `ChannelReceive::GetAudioFrameWithInfo` 里的 `audio_sink_->OnData` —— 源码注释原话
///   「Pass the audio buffers to an optional sink callback, **before applying scaling/panning**」，
///   增益（`ScaleWithSat(output_gain, …)`）是在它**后面**才乘的。
///
/// 所以音量拧到 0 只影响混进扬声器那一份，renderer 拿到的是原幅度。
/// 不能用 `set(enabled: false)`：那会让服务端停发，renderer 也就没帧了（静音房间走的是那条，这里不碰）。
///
/// 帧的样子：WebRTC 每 10 ms 一帧，`RTCAudioRendererAdapter` 包成 **Int16 交错** 的 `AVAudioPCMBuffer`
/// （1 或 2 声道，采样率 ＝ 混音器的输出率），经 SDK 的 `MulticastDelegate` 串行队列送来。
///
/// ## 只存说话声
///
/// 服务端在 bot 不说话时不发包，但 WebRTC 那头照样每 10 ms 拉一帧（没包就是全 0）。
/// 所以超过 `Recorder.maxSilence` 的连续静音不进缓冲 —— 否则「积压」会被空白撑满，永远追不上。
///
/// ## 音频会话
///
/// 不碰。`AVAudioEngine` 就在 `CCAudioSessionPolicy` 管着的那个会话里出声，跟 `CCLocalReplyPlayer` 一个做法。
@MainActor
@Observable
final class CCLiveTimeshift {
    static let shared = CCLiveTimeshift()

    enum Phase { case idle, buffering, playing }

    private(set) var phase: Phase = .idle
    /// 绑着哪个房间（`idle` 时 nil）。跟本地回放器同一时间只管一个房间。
    private(set) var room: String?
    /// 积压：还没放出来的秒数。绑着时 0.25 秒刷一次。
    private(set) var backlog: Double = 0
    /// 这一轮（绑上到回直播）时移已经放了多少秒。进度条 ＝ played / (played + backlog)。
    private(set) var played: Double = 0
    /// 时移在放时「在说话」：判据同 `CCLocalReplyPlayer.meterTick`，由 `CCRoomSlot.updateSpeaking` 合并。
    private(set) var isSpeaking = false
    /// 柱子用的 0–1 电平（-50…0 dB → 0…1，同 `CCLocalReplyPlayer.barLevel`）。不在放 ＝ 0。
    private(set) var barLevel: Float = 0

    var isPlaying: Bool { phase == .playing }
    /// 进度条位置，1 ＝ 追上直播。
    var progress: Double { played + backlog > 0 ? played / (played + backlog) : 1 }

    @ObservationIgnored private weak var slot: CCRoomSlot?
    @ObservationIgnored private let recorder = Recorder()
    /// 挂了 renderer 的那几条远程音轨（回 `idle` 时摘掉）。
    @ObservationIgnored private var tracks: [RemoteAudioTrack] = []
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var player: AVAudioPlayerNode?
    @ObservationIgnored private var format: AVAudioFormat?
    /// 已经交给 `player` 还没放完的块。本地中途又出声（`pausePlayback`）时退回缓冲头，一点不丢。
    @ObservationIgnored private var inFlight: [Chunk] = []
    /// 每停一次播放器加一：`player.stop()` 也会触发已排块的完成回调，靠它认出过期的。
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var gateTicks = 0
    @ObservationIgnored private var gateActive = 0
    /// 按住说话中（`pttHold`）：积压先不放。
    @ObservationIgnored private var pttHeld = false

    /// 提前排几块（每块 ≤ `Recorder.chunkSeconds`）。3 × 0.2 秒，够主线程偶尔慢一拍不断音。
    private static let aheadChunks = 3

    // MARK: - 入口

    /// 本地回放出声了 / 不出声了（`CCRoomSlot.setSpeakerDucked` 转过来）。
    func localAudible(_ s: CCRoomSlot, _ on: Bool) {
        if on {
            if let old = slot, old !== s { finish() }   // 本地换到别的房间：旧房间的积压不要了
            if slot == nil { bind(s) }
            if phase == .playing { pausePlayback() }    // 本地又出声：时移先停，积压原样留着
            phase = .buffering
            return
        }
        guard slot === s else {
            s.applySpeakerDuck(false)                   // 不是我们绑的房间：照原规则还远程
            return
        }
        guard phase == .buffering else { return }       // 已经在放积压了
        if pttHeld { return }                           // 按住说话中：松手再放（`pttHold`）
        if recorder.isEmpty { finish() } else { startPlayback() }
    }

    /// 跳到最新：丢掉积压、退出时移、远程那路复原。本地正出声的话也停掉（回直播）。
    func jumpToLatest() {
        guard let s = slot else { return }
        finish()
        let local = CCLocalReplyPlayer.shared
        if local.isPlaying, local.room == s.name { local.stop() }
    }

    /// 本地在放的就是远程正在推的这一段（手动切到本地的直播段）：远程那份跟本地重复，缓冲里的丢掉。
    /// `CCLocalReplyPlayer.remoteDidRefresh` 每次拉完进度调。
    func dropDuplicate(room r: String) {
        guard phase == .buffering, room == r else { return }
        recorder.clear()
    }

    /// 房间里出现了新的 `<房间>-speaker` 音轨（重连换了对象）。`CCRoomSlot.enforceMute` 调。
    func trackAppeared(_ t: RemoteAudioTrack, room r: String) {
        guard phase != .idle, room == r, !tracks.contains(where: { $0 === t }) else { return }
        t.add(audioRenderer: recorder)
        tracks.append(t)
    }

    /// 按住说话时积压先不放、松手接着放（`CCPTTPause`）。积压是本机攒下的直播流，不归服务端播放状态管，本地直接停。
    ///
    /// 停的做法跟「本地又出声」一样（`pausePlayback`，没放完的块退回缓冲头，一点不丢），阶段回 `buffering`：
    /// 远程那路照旧压着，服务端要是还在推（别的段 / 没停住）就接着攒。按着期间本地回放停了也不起播。
    /// 松手：本地没在出声就从积压处接着放，积压空了回直播。
    func pttHold(_ on: Bool) {
        guard on != pttHeld else { return }
        pttHeld = on
        if on {
            if phase == .playing {
                pausePlayback()
                phase = .buffering
            }
            return
        }
        guard phase == .buffering, let s = slot else { return }
        let local = CCLocalReplyPlayer.shared
        if local.isPlaying, local.room == s.name { return }      // 本地还在出声：照原规则等它停
        if recorder.isEmpty { finish() } else { startPlayback() }
    }

    // MARK: - 绑定 / 收尾

    private func bind(_ s: CCRoomSlot) {
        slot = s
        room = s.name
        played = 0
        backlog = 0
        recorder.start()
        let speakerID = "\(s.name)-speaker"
        tracks = s.session.room.remoteParticipants.values
            .filter { $0.identity?.stringValue == speakerID }
            .flatMap(\.audioTracks)
            .compactMap { $0.track as? RemoteAudioTrack }
        for t in tracks { t.add(audioRenderer: recorder) }
        s.applySpeakerDuck(true)
        startTicker()
    }

    /// 回 `idle`：停播放、清缓冲、摘 renderer、远程那路复原。
    private func finish() {
        stopEngine()
        inFlight = []
        recorder.stop()
        for t in tracks { t.remove(audioRenderer: recorder) }
        tracks = []
        ticker?.cancel()
        ticker = nil
        let s = slot
        slot = nil
        room = nil
        phase = .idle
        backlog = 0
        played = 0
        if isSpeaking {
            isSpeaking = false
            s?.localSpeechChanged()
        }
        s?.applySpeakerDuck(false)
    }

    // MARK: - 播放

    private func startPlayback() {
        guard let rate = recorder.rate,
              let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
        else { finish(); return }
        let e = AVAudioEngine()
        let p = AVAudioPlayerNode()
        e.attach(p)
        e.connect(p, to: e.mainMixerNode, format: fmt)
        e.mainMixerNode.installTap(onBus: 0, bufferSize: 4800, format: nil, block: Self.makeTap())
        do {
            try e.start()
        } catch {
            print("[CCLiveTimeshift] 引擎起不来：\(error.localizedDescription)，直接回直播")
            e.mainMixerNode.removeTap(onBus: 0)
            finish()
            return
        }
        engine = e
        player = p
        format = fmt
        generation += 1
        gateTicks = 0
        gateActive = 0
        phase = .playing
        p.play()
        refill()
    }

    /// 补到 `aheadChunks` 块。排不出一块、手上也没有在放的 ＝ 追上直播了。
    private func refill() {
        guard phase == .playing, let p = player, let fmt = format else { return }
        while inFlight.count < Self.aheadChunks, let c = recorder.take() {
            guard c.rate == fmt.sampleRate, let buf = Self.pcm(c, format: fmt) else { continue }
            inFlight.append(c)
            p.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack,
                             completionHandler: Self.makeDone(generation))
        }
        if inFlight.isEmpty { finish() }
    }

    private func chunkDone(_ g: Int) {
        guard g == generation, phase == .playing, !inFlight.isEmpty else { return }
        let c = inFlight.removeFirst()
        played += Double(c.samples.count) / c.rate
        refill()
    }

    /// 本地又出声了：停播放器，没放完的块退回缓冲头。
    private func pausePlayback() {
        stopEngine()
        recorder.prepend(inFlight)
        inFlight = []
    }

    private func stopEngine() {
        generation += 1
        player?.stop()
        engine?.mainMixerNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        player = nil
        format = nil
        barLevel = 0
        setSpeaking(false)
    }

    /// 绑着时每 0.25 秒：刷积压秒数；引擎被系统停了（路由切换、打断）就重起一次，起不来 `startPlayback` 自己回直播。
    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase != .idle else { return }
                if self.phase == .playing, self.engine?.isRunning != true {
                    self.pausePlayback()
                    self.startPlayback()
                }
                let flying = self.inFlight.reduce(0.0) { $0 + Double($1.samples.count) / $1.rate }
                let b = self.recorder.seconds + flying
                if abs(b - self.backlog) > 0.05 { self.backlog = b }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    // MARK: - 电平（绿框 / 柱子）

    /// 主混音器 tap 每 ~100 ms 一次（4800 帧 @ 48 kHz）。门槛和窗口照 `CCLocalReplyPlayer`。
    private func meter(_ db: Float) {
        guard phase == .playing else { return }
        barLevel = min(max((db + 50) / 50, 0), 1)
        if db > CCLocalReplyPlayer.activeDB { gateActive += 1 }
        gateTicks += 1
        if gateTicks >= CCLocalReplyPlayer.gateWindowTicks {
            setSpeaking(gateActive >= CCLocalReplyPlayer.gateMinActiveTicks)
            gateTicks = 0
            gateActive = 0
        }
    }

    private func setSpeaking(_ on: Bool) {
        guard on != isSpeaking else { return }
        isSpeaking = on
        slot?.localSpeechChanged()
    }

    // MARK: - 音频线程上的闭包（⚠️ 必须 nonisolated 构造，同 `CCBackgroundMic.makeTap`）

    nonisolated private static func makeDone(_ g: Int) -> AVAudioPlayerNodeCompletionHandler {
        { _ in _ = Task { @MainActor in CCLiveTimeshift.shared.chunkDone(g) } }
    }

    nonisolated private static func makeTap() -> AVAudioNodeTapBlock {
        { buffer, _ in
            let db = dB(buffer)
            _ = Task { @MainActor in CCLiveTimeshift.shared.meter(db) }
        }
    }

    nonisolated private static func dB(_ b: AVAudioPCMBuffer) -> Float {
        let n = Int(b.frameLength)
        let ch = Int(b.format.channelCount)
        guard n > 0, ch > 0, let f = b.floatChannelData else { return -160 }
        var sum: Float = 0
        for c in 0 ..< ch {
            let p = b.format.isInterleaved ? f[0] + c : f[c]
            for i in 0 ..< n { sum += p[i * b.stride] * p[i * b.stride] }
        }
        return 20 * log10(max((sum / Float(n * ch)).squareRoot(), 1e-6))
    }

    /// 一块单声道 float → 播放器要的 `AVAudioPCMBuffer`。
    private static func pcm(_ c: Chunk, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let n = c.samples.count
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
              let dst = buf.floatChannelData?[0] else { return nil }
        c.samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress { dst.update(from: base, count: n) }
        }
        buf.frameLength = AVAudioFrameCount(n)
        return buf
    }

    // MARK: - 缓冲

    /// 一块单声道 float 采样（≤ `Recorder.chunkSeconds`）。
    nonisolated struct Chunk: Sendable {
        var samples: [Float]
        let rate: Double
    }

    /// 远程音轨的 renderer ＋ 缓冲本体。`render` 在 SDK 的串行队列上调，其余在主线程，用锁隔开
    /// （照 `CCBackgroundMic.Writer`）。`nonisolated`：工程默认 MainActor 隔离。
    nonisolated final class Recorder: AudioRenderer, @unchecked Sendable {
        private let lock = NSLock()
        private var recording = false
        private var chunks: [Chunk] = []
        private var total = 0
        private var silentRun = 0

        /// 每块多长。按块出队，5 分钟也只有 1500 块，删头不搬大数组。
        static let chunkSeconds = 0.2
        /// 最多存多久，超了丢最旧的（Chris 12-09 10:19：5 分钟）。
        static let maxSeconds = 300.0
        /// 连续静音超过这么久就不再存（句间停顿留着，大段空白丢掉）。
        static let maxSilence = 0.5
        /// 峰值低于这个算静音（约 -54 dBFS）。没包时 WebRTC 给的是全 0。
        static let silence: Float = 0.002

        var isEmpty: Bool { lock.withLock { chunks.isEmpty } }
        var rate: Double? { lock.withLock { chunks.first?.rate } }
        var seconds: Double { lock.withLock { chunks.first.map { Double(total) / $0.rate } ?? 0 } }

        /// 开录时当作「已经静了很久」：bot 这会儿没说话的话，开头那段空白不进缓冲（不然本地一停就白放半秒静音）。
        func start() { lock.withLock { recording = true; chunks = []; total = 0; silentRun = 1 << 40 } }
        func stop() { lock.withLock { recording = false; chunks = []; total = 0 } }
        func clear() { lock.withLock { chunks = []; total = 0 } }

        func take() -> Chunk? {
            lock.withLock {
                guard !chunks.isEmpty else { return nil }
                let c = chunks.removeFirst()
                total -= c.samples.count
                return c
            }
        }

        func prepend(_ cs: [Chunk]) {
            guard !cs.isEmpty else { return }
            lock.withLock {
                chunks.insert(contentsOf: cs, at: 0)
                total += cs.reduce(0) { $0 + $1.samples.count }
            }
        }

        func render(pcmBuffer b: AVAudioPCMBuffer) {
            guard lock.withLock({ recording }), let mono = Self.mono(b) else { return }
            let rate = b.format.sampleRate
            let loud = mono.contains { abs($0) > Self.silence }
            lock.withLock {
                guard recording else { return }
                if let r = chunks.first?.rate, r != rate { chunks = []; total = 0 }   // 采样率变了（几乎不会）
                if loud {
                    silentRun = 0
                } else {
                    silentRun += mono.count
                    if Double(silentRun) > Self.maxSilence * rate { return }
                }
                if let last = chunks.last, Double(last.samples.count) < Self.chunkSeconds * rate {
                    chunks[chunks.count - 1].samples += mono
                } else {
                    chunks.append(Chunk(samples: mono, rate: rate))
                }
                total += mono.count
                while Double(total) > Self.maxSeconds * rate, chunks.count > 1 {
                    total -= chunks.removeFirst().samples.count
                }
            }
        }

        /// 降成单声道 float。交错 / 不交错、Int16 / Float32 都认（实际来的是 Int16 交错）。
        private static func mono(_ b: AVAudioPCMBuffer) -> [Float]? {
            let n = Int(b.frameLength)
            let ch = Int(b.format.channelCount)
            guard n > 0, ch > 0 else { return nil }
            let inter = b.format.isInterleaved
            let st = b.stride
            var out = [Float](repeating: 0, count: n)
            if let d = b.int16ChannelData {
                let g = 1 / (32768 * Float(ch))
                for c in 0 ..< ch {
                    let p = inter ? d[0] + c : d[c]
                    for i in 0 ..< n { out[i] += Float(p[i * st]) * g }
                }
            } else if let d = b.floatChannelData {
                let g = 1 / Float(ch)
                for c in 0 ..< ch {
                    let p = inter ? d[0] + c : d[c]
                    for i in 0 ..< n { out[i] += p[i * st] * g }
                }
            } else {
                return nil
            }
            return out
        }
    }
}

// MARK: - 积压控制条

/// 聊天页最底下、输入栏上方那条细控制条：只在这个房间有积压（≥ 1 秒）时出现。
/// 左边「积压 N 秒」，中间进度（最右 ＝ 最新），右边「最新」。进度条只认拖到最右 ＝ 跳到最新，
/// 别的位置松手弹回（Chris 12-09 10:19：保持简单）。
struct CCTimeshiftBar: View {
    let room: String
    /// 拖动中手指的位置（0–1）。nil ＝ 没在拖，显示真实进度。
    @State private var drag: Double?

    var body: some View {
        let ts = CCLiveTimeshift.shared
        if ts.room == room, ts.backlog >= 1 {
            HStack(spacing: 2 * .grid) {
                Image(systemName: "clock.arrow.circlepath")
                Text(verbatim: "积压 \(Int(ts.backlog.rounded())) 秒")
                    .monospacedDigit()
                GeometryReader { g in
                    let w = max(g.size.width, 1)
                    let x = CGFloat(drag ?? ts.progress) * w
                    ZStack(alignment: .leading) {
                        Capsule().fill(CCChatLook.hairline).frame(height: 3)
                        Capsule().fill(CCChatLook.brand).frame(width: max(x, 3), height: 3)
                        Circle().fill(CCChatLook.brand).frame(width: 10, height: 10)
                            .offset(x: min(max(x - 5, 0), w - 10))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in drag = Double(min(max(v.location.x / w, 0), 1)) }
                        .onEnded { v in
                            if v.location.x >= w * 0.97 { ts.jumpToLatest() }
                            withAnimation(.easeOut(duration: 0.2)) { drag = nil }
                        })
                }
                .frame(height: 20)
                .accessibilityHidden(true)
                Button { ts.jumpToLatest() } label: {
                    Text(verbatim: "最新").foregroundStyle(CCChatLook.brand)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "跳到最新，丢掉积压"))
            }
            .font(.system(size: 12))
            .foregroundStyle(CCChatLook.timestamp)
            .padding(.vertical, .grid)
            .transition(.opacity)
        }
    }
}
