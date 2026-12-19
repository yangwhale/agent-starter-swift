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
@MainActor
final class CCBackgroundMic {
    static let shared = CCBackgroundMic()

    private var engine: AVAudioEngine?
    private let writer = Writer()
    /// 回前台时正在录，录完再停。
    private var stopWhenIdle = false

    var isRunning: Bool { engine?.isRunning ?? false }
    /// 后台挂麦这条路开着没有（就算被打断暂时停了，按下时也会就地重挂）。
    var isArmed: Bool { wanted }
    /// 现在「该挂着」吗（往后台走了、独占音频开着、还没回前台）。被打断后靠它决定要不要重挂。
    private var wanted = false
    private var observers: [NSObjectProtocol] = []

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
        guard ended, wanted else { return }
        restart(reason: "打断结束")
    }

    private func reconfigure() {
        guard wanted else { return }
        restart(reason: "引擎配置变了（路由切换）")
    }

    private func restart(reason: String) {
        if writer.isCapturing { return }       // 正在写的那段别打断；写完回前台前还会再检查
        CCPTTTrace.mark("后台挂麦：重挂（\(reason)）")
        stop(keepWanted: true)
        start()
    }

    /// 场景变了。只在独占音频开着、而且是**从前台往后台走**（active → inactive）时挂麦；
    /// 从后台回来途中那一下 inactive 不挂，免得橙点闪一下。
    func scene(from old: Bool, toActive: Bool, toInactive: Bool) {
        if toActive {
            wanted = false
            if writer.isCapturing { stopWhenIdle = true } else { stop() }
        } else if old, toInactive, CCAudioSessionPolicy.shared.headsetControl, engine == nil {
            wanted = true
            start()
        }
    }

    /// 闲置休眠（`CCIdleSleep`）：停掉、也不再「想要」挂着 —— 打断结束 / 路由切换都不会再把它挂回来。
    /// 回前台时 `scene(toActive:)` 照常清状态；下次往后台走再按独占音频开关决定挂不挂。
    func suspendForIdle() {
        guard wanted || engine != nil else { return }
        if writer.isCapturing { _ = writer.end() }     // 正写着的那段收尾（闲置到点了，没人在按）
        stop()
    }

    private func start() {
        let e = AVAudioEngine()
        let input = e.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            CCPTTTrace.mark("后台挂麦：输入格式无效（\(format)），不挂")
            return
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.makeTap(writer))
        do {
            try e.start()
            engine = e
            CCPTTTrace.mark("后台挂麦：开始（\(Int(format.sampleRate)) Hz × \(format.channelCount)）")
        } catch {
            input.removeTap(onBus: 0)
            CCPTTTrace.mark("后台挂麦：起不来 \(error.localizedDescription)")
        }
    }

    private func stop(keepWanted: Bool = false) {
        if !keepWanted { wanted = false }
        stopWhenIdle = false
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        engine = nil
        CCPTTTrace.mark("后台挂麦：停")
    }

    /// ⚠️ **必须 nonisolated 构造。** tap 回调在音频线程上跑；在 MainActor 方法里写闭包，
    /// Swift 6 会把它推断成 MainActor 隔离，音频线程一调就崩（同 `CCNowPlaying.makeArtwork`）。
    nonisolated private static func makeTap(_ w: Writer) -> AVAudioNodeTapBlock {
        { buffer, _ in w.append(buffer) }
    }

    /// 开始把声音写进 `url`（m4a）。挂着的麦没在跑就抛错，调用方退回 `AVAudioRecorder`。
    func beginCapture(url: URL) throws {
        // 被打断过、引擎停了：先就地重挂一次再写（仍算「继续用」，会话还是我们的）。
        if wanted, !(engine?.isRunning ?? false) { restart(reason: "按下时发现没在跑") }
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

    /// 录音线程上写文件。tap 回调在音频线程，开始 / 收尾在主线程，用锁隔开。
    /// `nonisolated`：工程默认 MainActor 隔离，而 `append` 是音频线程调的。
    nonisolated private final class Writer: @unchecked Sendable {
        private let lock = NSLock()
        private var file: AVAudioFile?
        private var frames: AVAudioFramePosition = 0
        private var rate: Double = 48000

        var isCapturing: Bool { lock.withLock { file != nil } }

        func begin(_ f: AVAudioFile, sampleRate: Double) {
            lock.withLock {
                file = f
                frames = 0
                rate = sampleRate
            }
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.withLock {
                guard let f = file else { return }
                do {
                    try f.write(from: buffer)
                    frames += AVAudioFramePosition(buffer.frameLength)
                } catch {
                    file = nil      // 写坏了就停，收尾时按已写的长度算
                }
            }
        }

        func end() -> TimeInterval {
            lock.withLock {
                let d = Double(frames) / rate
                file = nil          // AVAudioFile 释放时把 m4a 收尾写完
                frames = 0
                return d
            }
        }
    }
}

#endif
