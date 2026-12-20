import AVFoundation
import Foundation
import LiveKit
import Observation
#if os(iOS)
    import AudioToolbox
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

/// 按住说话的两声提示音（Chris 2026-12-08 15:27 / 15:30）：**真正能开口了**一声最短的「叮」，
/// **发出去了**一声 iMessage 的「咻」。闭着眼用手表 / 耳机时全靠它知道录上没有、发出去没有。
///
/// ⚠️ **不用 `AudioServicesPlaySystemSound`**：那条路跟着静音键走，Chris 手机常年静音
/// （15:32 装好后一声都没听到）。改成用我们自己的音频会话（PlayAndRecord，不受静音键管）
/// 去放系统自带的那两段音效文件；找不到文件才退回系统音。
@MainActor
enum CCPTTSound {
    static func live() { play(["Tink.caf", "key_press_click.caf"], fallbackID: 1057) }
    static func sent() { play(["SentMessage.caf", "sms_sent.caf"], fallbackID: 1004, mac: "Pop") }

    #if os(iOS)
        private static var players: [String: AVAudioPlayer] = [:]
    #elseif os(macOS)
        private static var macSounds: [String: NSSound] = [:]
    #endif

    /// - Parameter mac: Mac 上放的系统提示音名（`/System/Library/Sounds/` 下那套，`NSSound(named:)` 找得到）。
    ///   Mac 没有 iOS 那两段 UISounds；nil ＝ Mac 上不响。2026-12-14 起「咻」在 Mac 上用 Pop
    ///   （原来 Mac 上按住说话、打字发送一声都没有）。
    private static func play(_ names: [String], fallbackID: UInt32, mac: String? = nil) {
        #if os(macOS)
            guard let mac else { return }
            if let s = macSounds[mac] ?? NSSound(named: NSSound.Name(mac)) {
                macSounds[mac] = s
                s.stop()            // 连点两下：从头再放，不叠音也不吞掉第二下
                s.play()
            }
        #elseif os(iOS)
            let dir = "/System/Library/Audio/UISounds/"
            for n in names {
                if let p = players[n] {
                    p.currentTime = 0
                    p.play()
                    return
                }
                let url = URL(fileURLWithPath: dir + n)
                guard FileManager.default.fileExists(atPath: url.path),
                      let p = try? AVAudioPlayer(contentsOf: url) else { continue }
                p.prepareToPlay()
                players[n] = p
                p.play()
                return
            }
            AudioServicesPlaySystemSound(fallbackID)
        #endif
    }
}

/// 「按住说话」干活的那一半：按住录一段，松手经 LiveKit 字节流发给 bot 本体。
///
/// 规则（多短算误触、能不能开始、界面每一档写什么）在纯 Foundation 的
/// `CCVoiceNoteRules`；这里只做四件事：配会话、录、发、把状态摆出来。
///
/// ## 走哪条路
///
/// `localParticipant.sendFile(_, options:)`，topic `cc.voice`，
/// **只发给 `<房间名>-speaker`**（`destinationIdentities`）—— 语音助手收不到，
/// 也就不会两边各答一次。服务端（CloseCrab `livekit_out._deliver_voice`）收下后
/// 用飞书语音消息同一个 STT 转写、以 `[channel: voice]` 注入 bot 的对话。
///
/// ⚠️ 字节流是单向的：这里的「已发出」只说明**出门了**，不说明 bot 识别成功。
/// 识别失败由服务端主动说出来（飞书一行字 ＋ 从 bot 那张嘴念一句，App 里听得见）。
///
/// ## 一个房间一份
///
/// 跟 `CCQuickReplySender` 一样挂在 `CCRoomSlot` 上：发给谁由房间名决定，
/// 共用一个就会发错人。
@MainActor
@Observable
final class CCVoiceNote {
    private(set) var phase: CCVoiceNotePhase = .idle
    /// 手指上滑进了取消区（「松开取消」）。只在按着的时候有意义。
    private(set) var cancelArmed = false
    /// 正在补发的那几段（气泡旁边转圈）。
    private(set) var resending: Set<String> = []

    @ObservationIgnored private let session: Session
    @ObservationIgnored let roomName: String
    /// 松手发送时取「这段带不带引用」（App 引用第一期，`CCRoomSlot` 接上：输入框挂着引用条、服务端支持才给）。
    @ObservationIgnored var quoteSource: (() -> CCQuoteRef?)?
    /// 带引用的那段发出去了（引用条收起）。
    @ObservationIgnored var onQuoteSent: ((CCQuoteRef) -> Void)?
    /// 发出去的原声，聊天框里回放（Chris 12-07 17:30）。
    let clips: CCVoiceClips
    @ObservationIgnored private var recorder: AVAudioRecorder?
    /// 界面回归专用（`-ccUITestVoiceDropOnce YES`）：第一段假装发出、其实不发 ——
    /// 复现「本机字节流发完了、服务端没收到」（Chris 12-17 13:54）。只认启动参数，正式使用永远是 false。
    @ObservationIgnored private var uitestDropOnce = UserDefaults.standard.bool(forKey: "ccUITestVoiceDropOnce")
    @ObservationIgnored private var fileURL: URL?
    /// 还在 `.starting` 时手指就抬起来了 —— 起完录音机马上收尾。
    @ObservationIgnored private var releasedEarly = false
    @ObservationIgnored private var maxTimer: Task<Void, Never>?
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    /// 第几次按下。`start()` 里等权限是异步的，等的时候可能已经 cancel 又按了一次 ——
    /// 旧的那次醒来时靠它认出自己过期了，不然会起两台录音机。
    @ObservationIgnored private var generation = 0
    /// 这一次按下的时刻，量「按下 → 真正录到声音」用（`CCPTTAudioRules.latencyLine`）。
    @ObservationIgnored private var pressedAt = Date()
    /// 这一次按下等会话花了多久、有没有切会话（`beginVoiceNote` 报的），跟首批采样一起打一行。
    @ObservationIgnored private var sessionWait: (ms: Int, switched: Bool) = (0, false)
    @ObservationIgnored private var firstAudioProbe: Task<Void, Never>?
    #if os(iOS) || os(visionOS)
    /// 这一段有没有动过音频会话。动过才还，没动过别乱还。
    @ObservationIgnored private var holdsSession = false
    /// 这一段走的是后台挂着的麦（`CCBackgroundMic`），不是 `AVAudioRecorder`。
    @ObservationIgnored private var viaBackgroundMic = false
    #endif

    init(session: Session, roomName: String) {
        self.session = session
        self.roomName = roomName
        clips = CCVoiceClips(room: roomName)
        // 服务端发回来的转写（`cc.voice.transcript`）挂到聊天框对应的气泡下面。
        let fwd = TranscriptDelegate { [weak self] data in
            guard let t = CCVoiceNoteRules.parseTranscript(data) else { return }
            Task { @MainActor in
                CCPTTTrace.mark("转写回来：\(t.status.rawValue) \(t.text.prefix(20))")
                self?.clips.attach(t)
            }
        }
        transcriptDelegate = fwd
        session.room.add(delegate: fwd)
    }

    @ObservationIgnored private var transcriptDelegate: TranscriptDelegate?

    private final class TranscriptDelegate: NSObject, RoomDelegate, @unchecked Sendable {
        private let onData: @Sendable (Data) -> Void
        init(onData: @escaping @Sendable (Data) -> Void) {
            self.onData = onData
            super.init()
        }
        nonisolated func room(_ room: Room, participant: RemoteParticipant?,
                              didReceiveData data: Data, forTopic topic: String,
                              encryptionType: EncryptionType) {
            guard topic == CCVoiceNoteRules.transcriptTopic else { return }
            onData(data)
        }
    }

    // MARK: - 手指

    /// 手指落下。`DragGesture.onChanged` 会连着来很多次，只有第一次算数（`acceptsPress`）。
    /// - Parameter touchLagMs: 触摸发生到回调的毫秒数（UIKit 触摸层才有），记进日志。
    func press(micAlwaysOn: Bool, touchLagMs: Int? = nil) {
        guard CCVoiceNoteRules.canBegin(phase: phase, micAlwaysOn: micAlwaysOn) else {
            CCPTTTrace.mark("按下被挡：阶段 \(phase)\(micAlwaysOn ? "，麦克风常开中" : "")")
            return
        }
        // 上一段还在松手后的 200 ms 尾巴里：立刻收尾发出去，再开始这一段。
        if recorder != nil, phase == .sending { finish() }
        CCPTTTrace.begin("按下（\(roomName)）" + (touchLagMs.map { "，触摸发生到回调 \($0) ms" } ?? ""))
        pressedAt = Date()
        sessionWait = (0, false)
        // bot 正在外放的话先压低（平时会话是纯播放、录音没有回声消除，见 `CCPTTDuck`）。松手录完恢复。
        CCPTTDuck.shared.set(true)
        // 手指一接触：同一帧变绿 ＋ 震（Chris 17:17 / 17:45），不等录音机起来。
        CCHaptics.pttLive()
        flashTask?.cancel()
        releasedEarly = false
        cancelArmed = false
        phase = .starting
        generation += 1
        let gen = generation
        Task { await start(gen) }
    }

    /// 手指在拖（`translation.height`，往上为负）。超过 `cancelDistancePhone` 进「松开取消」，
    /// 拖回来恢复（带回差，见 `CCVoiceNoteRules.cancelArmed`）。
    func drag(dy: Double, threshold: Double = CCVoiceNoteRules.cancelDistancePhone) {
        guard phase.isHeld else { return }
        let armed = CCVoiceNoteRules.cancelArmed(current: cancelArmed, dy: dy, threshold: threshold)
        if armed != cancelArmed {
            cancelArmed = armed
            CCHaptics.pttCancelZone()       // 最轻的一记：「进 / 出取消区了」
        }
    }

    /// 手指抬起。在取消区里松手 ⇒ 丢掉这段、不发。
    func release() {
        if phase.isHeld { CCPTTTrace.mark("松手\(cancelArmed ? "（取消区）" : "")") }
        if cancelArmed, phase.isHeld {
            cancelArmed = false
            stopRecorder()
            discardFile()
            generation += 1                 // 还在 .starting 的话，让那次 start 醒来认出自己过期
            CCHaptics.pttCancelled()
            flash(.cancelled, for: CCVoiceNoteRules.flashOK)
            return
        }
        cancelArmed = false
        switch phase {
        case .starting: releasedEarly = true      // 会话还在切 / 录音机还没起来：切完就作废这一次
        case .recording:
            // 松手后再多录 400 ms 再停（尾音），界面先显示「发送中」。
            phase = .sending
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(CCVoiceNoteRules.releaseTail))
                self?.finish()
            }
        default: break
        }
    }

    /// 遥控（手表在取消区松手）：当成在取消区松手 —— 丢掉、不发。
    func releaseCancelled() {
        guard phase.isHeld else { return }
        cancelArmed = true
        release()
    }

    /// 放弃这一段（不发）。切房间、断线这类场合用。
    func cancel() {
        guard phase == .starting || phase == .recording else { return }
        stopRecorder()
        discardFile()
        cancelArmed = false
        phase = .idle
    }

    // MARK: - 录

    private func start(_ gen: Int) async {
        // 已经授权过就同步判，不走异步请求 —— 少一次跨线程往返。只有没问过时才弹窗。
        let granted: Bool
        switch AVAudioApplication.shared.recordPermission {
        case .granted: granted = true
        case .denied: granted = false
        default: granted = await AVAudioApplication.requestRecordPermission()
        }
        CCPTTTrace.mark("麦克风权限：\(granted ? "有" : "没有")")
        // 等权限期间被 cancel 了（或者 cancel 之后又按了一次 —— 那次有自己的 start）
        guard gen == generation, phase == .starting else { return }
        guard granted else {
            fail("没有麦克风权限（设置里打开）")
            return
        }

        #if os(iOS)
            // 后台而且没挂麦（独占音频关着）：系统不会让我们开录。先判，免得白切一趟会话
            // （共享模式平时是纯播放，切到可录再切回来是两次 setCategory）。
            if UIApplication.shared.applicationState != .active, !CCBackgroundMic.shared.isArmed {
                fail("手机在后台：打开独占音频才能用")
                return
            }
        #endif

        #if os(iOS) || os(visionOS)
            holdsSession = true
            // 独占音频常驻、或松手后 2 秒内又按：会话已就绪，这里只是确认。共享模式平时纯播放：要切到可录，
            // 切换跑在后台串行队列上、这里 await 等它切好（见 `CCAudioSessionPolicy.switchQueue`）。
            let begun = await CCAudioSessionPolicy.shared.beginVoiceNote()
            let sessionOK = begun.ok
            sessionWait = (begun.ms, begun.switched)
            guard gen == generation, phase == .starting else { return }   // 期间被取消 / 又按了一次
            if releasedEarly {
                // 会话还没切好手指就松了：作废这一次，不录 0 秒（tommy 12-07 16:57:26 那次）。
                CCPTTTrace.mark("会话没切好就松手了，作废")
                releaseSession()
                CCHaptics.pttTooShort()
                flash(.tooShort, for: CCVoiceNoteRules.flashFail)
                return
            }
            guard sessionOK else {
                releaseSession()
                fail("音频会话切不到录音")
                return
            }
        #endif

        #if os(iOS)
            // App 在后台：系统不让新开录音（`record()` 直接返回 false），改用退后台前就挂好的麦。
            // 挂着的麦没在跑（独占音频关着）就照旧走下面那条，失败了会说「录音机起不来」。
            // 后台而且没挂麦（独占音频关着）：系统不会让我们开录，直接说清楚原因，
            // 别让手表 / 耳机那头以为在录（12-08 14:31：手表卡在「发送中」）。
            if UIApplication.shared.applicationState != .active, !CCBackgroundMic.shared.isArmed {
                releaseSession()
                fail("手机在后台：打开独占音频才能用")
                return
            }
            if UIApplication.shared.applicationState != .active, CCBackgroundMic.shared.isArmed {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("cc-ptt-\(UUID().uuidString).m4a")
                do {
                    try CCBackgroundMic.shared.beginCapture(url: url)
                    viaBackgroundMic = true
                    fileURL = url
                    CCPTTTrace.mark("后台：用挂着的麦开始写")
                    phase = .recording
                    CCPTTSound.live()
                    CCPTTTrace.mark("变绿（松开发送）")
                    maxTimer = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(CCVoiceNoteRules.maxDurationBackground))
                        guard !Task.isCancelled else { return }
                        self?.finish()
                    }
                    if releasedEarly { finish() }
                    return
                } catch {
                    CCPTTTrace.mark("后台挂麦写不了：\(error.localizedDescription)，退回录音机")
                }
            }
        #endif

        do {
            // 录音机提前建好（`prepareNext`），按下这里只剩 record()。
            // 不提前 prepareToRecord：那一步会把输入链路备好，可能让麦克风橙点常亮。
            let (rec, url) = try takeRecorder()
            CCPTTTrace.mark("录音机：record() 开始")
            let started = rec.record()
            CCPTTTrace.mark("录音机：record() 返回 \(started)")
            guard started else {
                try? FileManager.default.removeItem(at: url)
                releaseSession()
                fail("录音机起不来")
                return
            }
            recorder = rec
            fileURL = url
            probeFirstAudio(rec, gen: gen)
        } catch {
            releaseSession()
            fail("录音机起不来：\(error.localizedDescription)")
            return
        }

        phase = .recording
        CCPTTSound.live()
        CCPTTTrace.mark("变绿（松开发送）")
        logRoute()
        maxTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(CCVoiceNoteRules.maxDuration))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
        if releasedEarly { finish() }
    }

    /// 量「按下 → 真正录到声音」：`record()` 返回 true 只说明录音机起来了，不说明采样已经在进来。
    /// 每 5 ms 看一眼 `currentTime`，第一次大于 0 就是第一批采样写进来了，打一行 `PTT_LATENCY`
    /// （带上这次按下等会话花了多久、有没有切会话），装机后按它对比改之前。只在按下后的头几百毫秒跑。
    private func probeFirstAudio(_ rec: AVAudioRecorder, gen: Int) {
        firstAudioProbe?.cancel()
        let t0 = pressedAt
        let wait = sessionWait
        firstAudioProbe = Task { [weak self] in
            let deadline = Date().addingTimeInterval(CCPTTAudioRules.firstAudioTimeout)
            while !Task.isCancelled, Date() < deadline {
                guard let self, self.generation == gen, self.recorder === rec else { return }
                if rec.currentTime > 0 {
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    CCPTTTrace.mark(CCPTTAudioRules.latencyLine(firstAudioMs: ms, sessionMs: wait.ms, switched: wait.switched))
                    return
                }
                try? await Task.sleep(for: .seconds(CCPTTAudioRules.firstAudioPoll))
            }
            guard !Task.isCancelled else { return }
            CCPTTTrace.mark(CCPTTAudioRules.latencyLine(firstAudioMs: nil, sessionMs: wait.ms, switched: wait.switched))
        }
    }

    /// 录音开始后把实际路由打进日志：输入端口、采样率、声道、蓝牙高质量录音支持 / 生效没有。
    /// 用来实测戴 AirPods 时到底走了 HFP 窄带还是高质量链路（Chris 12-07 17:32）。
    private func logRoute() {
        #if os(iOS)
            let s = AVAudioSession.sharedInstance()
            guard let input = s.currentRoute.inputs.first else {
                CCPTTTrace.mark("路由：没有输入端口")
                return
            }
            var hq = "非蓝牙"
            if let ext = input.bluetoothMicrophoneExtension {
                hq = "高质量录音 支持=\(ext.highQualityRecording.isSupported) 生效=\(ext.highQualityRecording.isEnabled)"
            }
            let out = s.currentRoute.outputs.first.map { "\($0.portType.rawValue)" } ?? "?"
            CCPTTTrace.mark("路由：入=\(input.portType.rawValue)「\(input.portName)」 出=\(out) 采样率=\(Int(s.sampleRate)) Hz 输入声道=\(s.inputNumberOfChannels) \(hq)")
        #endif
    }

    /// 提前建好的下一台录音机（只建对象，不 prepare）。用掉一台就再建一台。
    @ObservationIgnored private var spare: (AVAudioRecorder, URL)?

    /// `nonisolated`：预建录音机挪到后台线程做（见 `prepareNext`），这里不能碰 MainActor 的东西。
    nonisolated private static func makeRecorder() throws -> (AVAudioRecorder, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cc-ptt-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: CCVoiceNoteRules.sampleRate,
            AVNumberOfChannelsKey: CCVoiceNoteRules.channels,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            AVEncoderBitRateKey: CCVoiceNoteRules.bitRate,
        ]
        return (try AVAudioRecorder(url: url, settings: settings), url)
    }

    /// 后台线程建好的录音机交回主线程用的壳（AVAudioRecorder 不是 Sendable）。
    private struct RecorderBox: @unchecked Sendable { let value: (AVAudioRecorder, URL)? }
    @ObservationIgnored private var preparing = false

    /// 预热时调：把下一台录音机先建好。已经有了就不动。
    ///
    /// **在后台线程建**（Chris 2026-12-08 13:53：「凡是会挡 UI 刷新的，都不该在主线程里」）。
    /// 建录音机要碰音频子系统，放主线程会拖住那一帧 —— 点进聊天页时输入行晚出来就是它。
    /// 还没建好就按下了也没关系：`takeRecorder` 会当场现建（那是「没它不能用」的情况）。
    func prepareNext() {
        guard spare == nil, !preparing else { return }
        preparing = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let box = RecorderBox(value: try? Self.makeRecorder())
            await MainActor.run {
                guard let self else { return }
                self.preparing = false
                if self.spare == nil { self.spare = box.value }
            }
        }
    }

    private func takeRecorder() throws -> (AVAudioRecorder, URL) {
        if let s = spare {
            spare = nil
            CCPTTTrace.mark("录音机：用预建的")
            return s
        }
        CCPTTTrace.mark("录音机：现建")
        return try Self.makeRecorder()
    }

    /// 停录、判、发。
    private func finish() {
        guard phase == .recording || phase == .sending, let url = fileURL else { return }
        let duration: TimeInterval
        #if os(iOS)
            if viaBackgroundMic {
                viaBackgroundMic = false
                duration = CCBackgroundMic.shared.endCapture()
                stopRecorder()
            } else {
                guard let rec = recorder else { return }
                duration = rec.currentTime
                stopRecorder()
            }
        #else
            guard let rec = recorder else { return }
            duration = rec.currentTime
            stopRecorder()
        #endif
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        CCPTTTrace.mark("文件写完 \(bytes) 字节 \(String(format: "%.1f", duration)) 秒")

        // 不到 0.5 秒的丢掉、不留气泡（Chris 12-17 16:10，改掉 12-07「多短都发」）。文件立刻发（松手切回只放音在 `endVoiceNote` 里延迟做，不挡发送）。
        switch CCVoiceNoteRules.verdict(bytes: bytes, duration: duration) {
        case let .bad(why):
            discardFile()
            fail(why)
        case .tooShort:
            CCPTTTrace.mark("太短（\(String(format: "%.2f", duration)) 秒），丢掉不发")
            discardFile()
            CCHaptics.pttTooShort()
            flash(.tooShort, for: CCVoiceNoteRules.flashFail)
        case .send:
            phase = .sending
            Task { await send(url, duration: duration) }
        }
    }

    private func stopRecorder() {
        defer { prepareNext() }          // 下一次按下也只剩 record()
        maxTimer?.cancel()
        maxTimer = nil
        firstAudioProbe?.cancel()
        firstAudioProbe = nil
        CCPTTDuck.shared.set(false)      // 录完（或作废）：播放音量恢复
        #if os(iOS)
            // 取消 / 作废走到这里时，后台挂麦那一段也要收尾（不然下一段会接着往旧文件里写）。
            if viaBackgroundMic {
                viaBackgroundMic = false
                _ = CCBackgroundMic.shared.endCapture()
            }
        #endif
        recorder?.stop()
        recorder = nil
        releaseSession()
    }

    private func releaseSession() {
        CCPTTDuck.shared.set(false)      // 没录成（会话没切好就松手 / 录音机起不来）也要恢复
        #if os(iOS) || os(visionOS)
            if holdsSession {
                holdsSession = false
                CCAudioSessionPolicy.shared.endVoiceNote()
            }
        #endif
    }

    private func discardFile() {
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
    }

    // MARK: - 发

    private func send(_ url: URL, duration: TimeInterval) async {
        CCPTTTrace.mark("字节流：开始发")
        // 这段的 id 同时是字节流 id：服务端转写完按它回传（cc.voice.transcript），气泡按它对上。
        let clipID = UUID().uuidString
        // 带引用（R6）：attribute `cc.quote` 跟着字节流头走；本机语音气泡下的引用块、重发都从 `CCQuoteBook` 取。
        let quote = quoteSource?()
        if let quote { CCQuoteBook.shared.note(room: roomName, lineID: "ccv-\(clipID)", quote: quote) }
        let why = await upload(url, id: clipID, quote: quote)
        if why == nil, let quote { onQuoteSent?(quote) }
        CCPTTTrace.mark("字节流：\(why == nil ? "发完" : "失败 \(why!)")")
        // 这期间用户可能已经又按下开始了下一段：结果只震一下 / 记日志，不去改按钮。
        let stillShowing = phase == .sending
        // 原声留一份给聊天框回放（发没发出去都留）；挪走之后就不用删了。
        if clips.add(from: url, duration: duration, sent: why == nil, id: clipID) != nil {
            fileURL = nil
        } else {
            discardFile()
        }
        if let why {
            if stillShowing { fail(why) } else { CCHaptics.pttFailed() }
        } else {
            CCSendFeedback.fire(.voiceNote, .sent)       // 成功那一记 ＋「咻」
            if stillShowing { flash(.sent, for: CCVoiceNoteRules.flashOK) }
        }
    }

    /// 点气泡旁边的小三角：把没发出去的那段原声**按原来的 id** 再发一次 ——
    /// 转写回来照样挂回这个气泡（Chris 12-07 23:01：网不好时发失败，要能点一下重发）。
    ///
    /// ⚠️ 「失败」里有一种是**发送超时**：那时字节流可能其实到了，只是没等到确认。
    /// 这种再补发，bot 会收到两遍同一段。可接受 —— 点重发的人本来就认为它没到。
    func resend(_ clip: CCVoiceClips.Clip) {
        guard !clip.sent, !resending.contains(clip.id) else { return }
        resending.insert(clip.id)
        Task {
            let quote = CCQuoteBook.shared.quote(room: roomName, lineID: "ccv-\(clip.id)")
            let why = await upload(clip.url, id: clip.id, quote: quote)
            resending.remove(clip.id)
            if let why {
                print("[CCVoiceNote] \(roomName) 补发失败：\(why)")
                CCSendFeedback.fire(.resend, .failed)
            } else {
                clips.markSent(clip.id)
                clips.onResent?(clip.id)
                CCSendFeedback.fire(.resend, .sent)      // 原来补发成功只震不响（2026-12-14 补上「咻」）
            }
        }
    }

    /// 把一段录好的 m4a 发给这个房间的 bot。成功返回 nil，失败返回原因。**不碰 `phase`、不删文件。**
    ///
    /// 手机说话条（`send`）和手表录的那段（`CCWatchLink` 收到 `transferFile` 后）共用这一个出口。
    func upload(_ url: URL, id: String? = nil, quote: CCQuoteRef? = nil) async -> String? {
        if uitestDropOnce {
            uitestDropOnce = false
            print("[CCVoiceNote] 界面回归：这一段假装发出、其实不发")
            return nil
        }
        let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
        // 房间可能还在重连（刚回前台）、bot 可能还没进来：先等一会儿，等不到再明说失败 ——
        // 不在的话字节流发给一个不存在的人，SDK 不一定报错，界面会显示「已发出」而其实没人收。
        let deadline = Date().addingTimeInterval(CCVoiceNoteRules.connectWait)
        while !(session.room.connectionState == .connected && session.room.remoteParticipants[target] != nil) {
            if Date() > deadline {
                return session.room.connectionState == .connected ? "\(roomName) 不在房间里" : "\(roomName) 没连上"
            }
            CCPTTTrace.mark("等房间连上再发（\(session.room.connectionState)）")
            try? await Task.sleep(for: .milliseconds(300))
        }
        do {
            try await withSendTimeout(CCVoiceNoteRules.sendTimeout) { [session] in
                _ = try await session.room.localParticipant.sendFile(
                url,
                options: StreamByteOptions(
                    topic: CCVoiceNoteRules.topic,
                    attributes: quote.map { [CCQuoteRules.voiceAttr: CCQuoteRules.voiceAttribute($0)] } ?? [:],
                    destinationIdentities: [target],
                    id: id,
                    mimeType: CCVoiceNoteRules.mimeType,
                    name: CCVoiceNoteRules.fileName
                )
            )
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private struct SendTimeout: LocalizedError {
        var errorDescription: String? { "发送超时" }
    }

    @MainActor private final class Once {
        private var done = false
        func take() -> Bool { if done { return false }; done = true; return true }
    }

    /// 给发送套一个上限：SDK 的 sendFile 在网络断着时可能一直挂着，按钮就一直「发送中」。
    /// 谁先到算谁（发完 / 超时），另一个的结果丢掉。
    private func withSendTimeout(_ seconds: TimeInterval,
                                 _ op: @escaping @MainActor () async throws -> Void) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            Task { @MainActor in
                do {
                    try await op()
                    if once.take() { cont.resume() }
                } catch {
                    if once.take() { cont.resume(throwing: error) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if once.take() { cont.resume(throwing: SendTimeout()) }
            }
        }
    }

    // MARK: - 结果提示

    private func fail(_ why: String) {
        CCPTTDuck.shared.set(false)
        print("[CCVoiceNote] \(roomName) 失败：\(why)")
        CCHaptics.pttFailed()
        flash(.failed(why), for: CCVoiceNoteRules.flashFail)
    }

    private func flash(_ p: CCVoiceNotePhase, for seconds: TimeInterval) {
        phase = p
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.phase == p else { return }
            self.phase = .idle
        }
    }
}
