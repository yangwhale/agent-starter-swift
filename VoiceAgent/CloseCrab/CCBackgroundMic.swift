#if os(iOS)

import AVFoundation
import Foundation

/// 后台按住说话用的「一直挂着的麦克风」。
///
/// ## 为什么要有它
///
/// iOS 不让后台的 App **新开**录音：App 退到后台以后再调 `AVAudioRecorder.record()`，
/// 系统直接返回 false（连错误都不给）。2026-12-08 12:10 实测：手机 App 在后台，手表按下，
/// 手机收到了 pttDown、会话也就绪，`record()` 返回 false，手表上显示「录音机起不来」；
/// 前台同一行代码一次成功。锁屏捏 AirPods 也是同一个根子。
///
/// 能做的只有「继续用」：**在退到后台之前**就把麦克风输入开起来，一直挂着；
/// 按下时只是开始把进来的声音写进文件，松手收尾。
///
/// Chris 12-08 12:1x 拍板：独占音频开着时，后台一直挂着麦（代价是顶上橙点常亮、多费点电）。
/// 独占音频关着时不挂，后台照旧不能按住说话。
///
/// ## 生命周期
///
/// - 场景进 `.inactive`（切后台 / 锁屏的第一步，App 这时还算前台）→ `start()`
/// - 回 `.active` → `stop()`；正在录的那段录完再停
/// - 前台按住说话照旧走 `AVAudioRecorder`，这里不掺和
///
/// ## 外接麦模式（Chris 2026-12-21，`CCExternalMic`）
///
/// 插着外接麦时前台、后台、锁屏**一直挂着**（`setExternal(true)`），跟场景无关；tap 上顺带做零 / 非零检测
/// （`CCExternalMic.Monitor`），开麦 ⇒ 按下、关麦 ⇒ 松手。这期间按住说话（不管是开麦触发、屏幕按钮还是耳机）
/// 一律从这台引擎写文件，不另起 `AVAudioRecorder` —— 一个输入两路同时采没必要，也少一个变数。
///
/// ⚠️ 插上时 App 若已在后台 / 锁屏、而引擎此刻没挂着，`start()` 多半会失败（后台不让新开录音，见上）。
/// 失败照实记日志（`isRunning` 为假，界面照样写外接麦模式但开麦没反应），回前台 `scene(toActive:)` 再起一次。
@MainActor
final class CCBackgroundMic {
    static let shared = CCBackgroundMic()

    private var engine: AVAudioEngine?
    private let writer = Writer()
    /// 回前台时正在录，录完再停。
    private var stopWhenIdle = false

    var isRunning: Bool { engine?.isRunning ?? false }
    /// 后台挂麦这条路开着没有（就算被打断暂时停了，按下时也会就地重挂）。
    var isArmed: Bool { shouldRun }
    /// 现在「该挂着」吗（往后台走了、独占音频开着、还没回前台）。被打断后靠它决定要不要重挂。
    private var wanted = false
    /// 外接麦模式：不分前后台一直挂着（`CCExternalMic`）。
    private(set) var external = false
    /// 耳机静音手势模式（`CCHeadsetMute`）：只戴 AirPods、独占开着，同样不分前后台一直挂着。
    private(set) var headset = false
    /// 不分前后台一直挂着的两种模式之一开着。
    private var always: Bool { external || headset }
    /// 场景要它挂着，或外接麦 / 耳机模式要它挂着（挂断全部、闲置休眠或已让出期间一律不挂）。
    private var shouldRun: Bool {
        !CCAudioSessionPolicy.shared.isSessionSuspended
            && !CCAudioSessionPolicy.shared.isYielded
            && (wanted || always)
    }
    /// 外接麦 / 耳机模式且引擎真在跑：按住说话（任何来源）从这台引擎写。
    var capturesForExternal: Bool { always && isRunning }
    private var observers: [NSObjectProtocol] = []
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0

    private init() {
        // ⚠️ 12-08 14:31 实测：后台两次 AVAudioSession 打断（来电 / Siri / 别的 App 抢音频）以后，
        // 挂着的 AVAudioEngine 就停了、也没再挂上，之后手表按下全部失败。所以：
        // 打断结束、引擎配置变了（路由切换，比如 AirPods 来回切）都要重挂。
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                        queue: .main) { note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .ended
            MainActor.assumeIsolated { CCBackgroundMic.shared.interrupted(ended: ended) }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil,
                                        queue: .main) { _ in
            MainActor.assumeIsolated { CCBackgroundMic.shared.reconfigure() }
        })
    }

    private func interrupted(ended: Bool) {
        CCPTTTrace.mark("后台挂麦：音频被打断\(ended ? "结束" : "开始")")
        if !ended {
            suspendForYield()
            return
        }
        // 中断结束由 CCAudioSessionPolicy 按 shouldResume / 被动探测统一决策是否恢复；
        // 若仍处于已让出态（shouldRun == false）绝不擅自重启引擎抢麦。
        guard shouldRun else { return }
        restart(reason: "打断结束")
    }

    private func reconfigure() {
        if CCAudioSessionPolicy.shared.isYielded {
            CCAudioSessionPolicy.shared.log("让出期间拦截激活尝试：来源=CCBackgroundMic(路由/引擎配置变化) → 已拦下")
            return
        }
        guard shouldRun else { return }
        restart(reason: "引擎配置变了（路由切换）")
    }

    private func restart(reason: String, resetRetry: Bool = true) {
        if writer.isCapturing { return }       // 正在写的那段别打断；写完回前台前还会再检查
        guard shouldRun else {
            stop(keepWanted: false)
            return
        }
        if resetRetry {
            retryTask?.cancel()
            retryTask = nil
            retryAttempt = 0
        }
        CCPTTTrace.mark("后台挂麦：重挂（\(reason)）")
        stop(keepWanted: true)
        start()
    }

    /// 音频会话自愈成功或重新连接后补起：只要应该挂着且引擎没在跑，就立刻重挂一次。
    func retryIfNeeded(reason: String) {
        guard shouldRun, !isRunning else { return }
        restart(reason: reason)
    }

    /// 场景变了。只在独占音频开着、而且是**从前台往后台走**（active → inactive）时挂麦；
    /// 从后台回来途中那一下 inactive 不挂，免得橙点闪一下。
    func scene(from old: Bool, toActive: Bool, toInactive: Bool) {
        if toActive {
            wanted = false
            if always {
                // 外接麦模式不跟场景走；后台没起来的（插上时在锁屏）趁回前台补起。
                if !isRunning { restart(reason: "回前台，外接麦模式补起") }
            } else if writer.isCapturing { stopWhenIdle = true } else { stop() }
        } else if old, toInactive, CCAudioSessionPolicy.shared.isExclusiveActive {
            // 外接麦模式下引擎已经在跑：照样记下「场景也要它」，拔掉后（独占开着）后台继续挂着。
            wanted = true
            if engine == nil { start() }
        }
    }

    /// 闲置休眠（`CCIdleSleep`）：停掉、也不再「想要」挂着 —— 打断结束 / 路由切换都不会再把它挂回来。
    /// 回前台时 `scene(toActive:)` 照常清状态；下次往后台走再按独占音频开关决定挂不挂。
    func suspendForIdle() {
        cancelRetry()
        guard shouldRun || engine != nil || wanted else { return }
        if writer.isCapturing { _ = writer.end() }     // 正写着的那段收尾（闲置到点了，没人在按）
        stop()
    }

    /// 「挂断全部」（`CCAudioSessionPolicy.prepareDisconnect`）：停掉引擎、清场景意图和重试，
    /// 保留 `external` / `headset` 由外层重新连接时恢复。
    func suspendForDisconnect() {
        cancelRetry()
        if writer.isCapturing { _ = writer.end() }
        stop()
    }

    /// 「已让出」给其他 App（如微信输入法 / 来电）：立刻停引擎、取消补起重试，但保留 `wanted` / `external` / `headset`
    /// 意图，等 `CCAudioSessionPolicy` 结束让出后再按原模式接回。
    func suspendForYield() {
        cancelRetry()
        if writer.isCapturing { _ = writer.end() }
        stop(keepWanted: true)
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
    }

    /// 外接麦模式进 / 出（`CCExternalMic`）。进：没挂着就现在挂（在后台可能失败，见类注释）。
    /// 出：场景也不要它（前台，或独占音频关着时进的后台）就停；正在写的那段写完再停。
    func setExternal(_ on: Bool) {
        guard on != external else { return }
        external = on
        CCPTTTrace.mark("后台挂麦：外接麦模式\(on ? "开" : "关")")
        if on {
            if !isRunning { restart(reason: "外接麦模式") }
        } else if !wanted, !headset {
            if writer.isCapturing { stopWhenIdle = true } else { stop() }
        }
    }

    /// 耳机静音手势模式进 / 出（`CCHeadsetMute`）。同 `setExternal`，两种模式互不踩。
    func setHeadset(_ on: Bool) {
        guard on != headset else { return }
        headset = on
        CCPTTTrace.mark("后台挂麦：耳机模式\(on ? "开" : "关")")
        if on {
            if !isRunning { restart(reason: "耳机模式") }
        } else if !wanted, !external {
            if writer.isCapturing { stopWhenIdle = true } else { stop() }
        }
    }

    /// 「独占音频」开关变了（`CCAudioSessionPolicy.setHeadsetControl`）。关了 ⇒ 场景那份不再要它
    /// （独占关着时后台不挂，见类注释）；外接麦模式不受影响。开了不在这里起（后台起不来，等下次往后台走）。
    func exclusiveChanged(_ on: Bool) {
        guard !on, wanted else { return }
        wanted = false
        guard !always else { return }
        if writer.isCapturing { stopWhenIdle = true } else { stop() }
    }

    private func start() {
        let e = AVAudioEngine()
        let input = e.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            CCPTTTrace.mark("后台挂麦：输入格式无效（\(format)），不挂")
            return
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format,
                         block: Self.makeTap(writer, CCExternalMic.monitor))
        do {
            try e.start()
            engine = e
            cancelRetry()
            CCExternalMic.monitor.noteEngineStarted(at: ProcessInfo.processInfo.systemUptime)
            CCPTTTrace.mark("后台挂麦：开始（\(Int(format.sampleRate)) Hz × \(format.channelCount)）")
            CCAudioSessionPolicy.shared.transitionSignalChanged()
        } catch {
            input.removeTap(onBus: 0)
            CCPTTTrace.mark("后台挂麦：起不来 \(error.localizedDescription)\(external ? "（外接麦模式：回前台再起）" : "")")
            // 蓝牙 HFP 刚切回来时 CoreAudio 可能尚未就绪（如 avfaudio 2003329396），做短退避补起。
            if shouldRun, let delay = CCAudioRecoveryRules.BackgroundMicRetry.delay(attempt: retryAttempt) {
                let nextAttempt = retryAttempt + 1
                retryAttempt = nextAttempt
                retryTask?.cancel()
                CCPTTTrace.mark("后台挂麦：\(String(format: "%.1f", delay))s 后补起（第 \(nextAttempt) 次）")
                retryTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    guard let self, !Task.isCancelled else { return }
                    self.retryTask = nil
                    guard self.shouldRun, !self.isRunning else { return }
                    self.restart(reason: "启动失败补起#\(nextAttempt)", resetRetry: false)
                }
            }
        }
    }

    private func stop(keepWanted: Bool = false) {
        if !keepWanted {
            wanted = false
            cancelRetry()
        }
        stopWhenIdle = false
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        engine = nil
        CCPTTTrace.mark("后台挂麦：停")
        CCAudioSessionPolicy.shared.transitionSignalChanged()
        // 引擎停了：开关检测从头来（正在讲的那段按松手发出去；再起来时麦若开着，要先关一次才算按下）。
        CCExternalMic.monitor.restart()
    }

    /// ⚠️ **必须 nonisolated 构造。** tap 回调在音频线程上跑；在 MainActor 方法里写闭包，
    /// Swift 6 会把它推断成 MainActor 隔离，音频线程一调就崩（同 `CCNowPlaying.makeArtwork`）。
    nonisolated private static func makeTap(_ w: Writer, _ m: CCExternalMic.Monitor) -> AVAudioNodeTapBlock {
        { buffer, _ in
            w.append(buffer)
            m.feed(buffer)
        }
    }

    /// 开始把声音写进 `url`（m4a）。挂着的麦没在跑就抛错，调用方退回 `AVAudioRecorder`。
    func beginCapture(url: URL) throws {
        // 被打断过、引擎停了：先就地重挂一次再写（仍算「继续用」，会话还是我们的）。
        if shouldRun, !(engine?.isRunning ?? false) { restart(reason: "按下时发现没在跑") }
        guard let e = engine, e.isRunning else { throw MicError.notRunning }
        let format = e.inputNode.outputFormat(forBus: 0)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            // 采样率、声道跟着输入走：AVAudioFile 要求写进去的缓冲和它的处理格式一致。
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitRateKey: CCVoiceNoteRules.bitRate,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        writer.begin(file, sampleRate: format.sampleRate)
    }

    /// 收尾，返回录了多少秒。
    func endCapture() -> TimeInterval {
        let d = writer.end()
        if stopWhenIdle { stop() }
        return d
    }

    enum MicError: LocalizedError {
        case notRunning
        var errorDescription: String? { "后台麦克风没挂上" }
    }

    /// 读取最近一帧采集的线性 RMS 与峰值（音频线程只做算术，主线程按 25 Hz 消费）。
    func consumeMeter() -> (rms: Float, peak: Float) {
        writer.consumeMeter()
    }

    /// 录音线程上写文件。tap 回调在音频线程，开始 / 收尾在主线程，用锁隔开。
    /// `nonisolated`：工程默认 MainActor 隔离，而 `append` 是音频线程调的。
    nonisolated private final class Writer: @unchecked Sendable {
        private let lock = NSLock()
        private var file: AVAudioFile?
        private var frames: AVAudioFramePosition = 0
        private var rate: Double = 48000
        private var lastRMS: Float = 0
        private var lastPeak: Float = 0
        private var pendingRMS: Float = 0
        private var pendingPeak: Float = 0
        private var hasPending = false

        var isCapturing: Bool { lock.withLock { file != nil } }

        func begin(_ f: AVAudioFile, sampleRate: Double) {
            lock.withLock {
                file = f
                frames = 0
                rate = sampleRate
                lastRMS = 0
                lastPeak = 0
                pendingRMS = 0
                pendingPeak = 0
                hasPending = false
            }
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            var shouldMeasure = false
            lock.withLock {
                guard let f = file else { return }
                shouldMeasure = true
                do {
                    try f.write(from: buffer)
                    frames += AVAudioFramePosition(buffer.frameLength)
                } catch {
                    file = nil      // 写坏了就停，收尾时按已写的长度算
                    shouldMeasure = false
                }
            }
            guard shouldMeasure else { return }
            let (rms, peak) = Self.measure(buffer)
            lock.withLock {
                guard file != nil else { return }
                lastRMS = rms
                lastPeak = peak
                if hasPending {
                    if rms > pendingRMS { pendingRMS = rms }
                    if peak > pendingPeak { pendingPeak = peak }
                } else {
                    pendingRMS = rms
                    pendingPeak = peak
                    hasPending = true
                }
            }
        }

        func consumeMeter() -> (rms: Float, peak: Float) {
            lock.withLock {
                if hasPending {
                    hasPending = false
                    return (pendingRMS, pendingPeak)
                }
                return (lastRMS, lastPeak)
            }
        }

        func end() -> TimeInterval {
            lock.withLock {
                let d = Double(frames) / rate
                file = nil          // AVAudioFile 释放时把 m4a 收尾写完
                frames = 0
                lastRMS = 0
                lastPeak = 0
                pendingRMS = 0
                pendingPeak = 0
                hasPending = false
                return d
            }
        }

        /// 音频线程纯算术：计算本块全声道 RMS 与峰值幅值（0...1），不碰任何 UI。
        private static func measure(_ buffer: AVAudioPCMBuffer) -> (rms: Float, peak: Float) {
            let frames = Int(buffer.frameLength)
            let channels = max(Int(buffer.format.channelCount), 1)
            guard frames > 0 else { return (0, 0) }
            let totalCount = frames * channels
            var sumSq: Double = 0
            var maxAbs: Float = 0
            if let floats = buffer.floatChannelData {
                if buffer.format.isInterleaved {
                    let ptr = floats[0]
                    for i in 0 ..< totalCount {
                        let v = ptr[i]
                        let a = abs(v)
                        if a > maxAbs { maxAbs = a }
                        sumSq += Double(v) * Double(v)
                    }
                } else {
                    for c in 0 ..< channels {
                        let ptr = floats[c]
                        for i in 0 ..< frames {
                            let v = ptr[i]
                            let a = abs(v)
                            if a > maxAbs { maxAbs = a }
                            sumSq += Double(v) * Double(v)
                        }
                    }
                }
            } else if let ints = buffer.int16ChannelData {
                let scale: Float = 1.0 / 32768.0
                if buffer.format.isInterleaved {
                    let ptr = ints[0]
                    for i in 0 ..< totalCount {
                        let v = Float(ptr[i]) * scale
                        let a = abs(v)
                        if a > maxAbs { maxAbs = a }
                        sumSq += Double(v) * Double(v)
                    }
                } else {
                    for c in 0 ..< channels {
                        let ptr = ints[c]
                        for i in 0 ..< frames {
                            let v = Float(ptr[i]) * scale
                            let a = abs(v)
                            if a > maxAbs { maxAbs = a }
                            sumSq += Double(v) * Double(v)
                        }
                    }
                }
            } else {
                return (0, 0)
            }
            let rms = Float((sumSq / Double(totalCount)).squareRoot())
            return (rms, maxAbs)
        }
    }
}

#endif
