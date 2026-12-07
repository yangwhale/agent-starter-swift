import AVFoundation
import SwiftUI
import WatchConnectivity
import WatchKit

/// 手表上的 CloseCrab：只有一颗「按住说话」的大圆按钮。
///
/// ## 2026-12-07 起：按住录音、松手发送
///
/// Chris：手表这颗按钮跟手机说话条一样，按住录一段、松手发给 bot（jarvis）的 `cc.voice`，
/// 不再开手机的麦给 Gemini Live。
///
/// - 录在手表上（16 kHz 单声道 m4a，规则跟手机同一份 `CCVoiceNoteRules`：< 0.5 秒丢、最长 120 秒）
/// - 松手 `transferFile` 交给手机，手机发给当前房间的 `<房间名>-speaker`，再回结果
/// - 手机连不上 → 当场说「没发出去：手机没连上」；30 秒等不到手机回话 → 「手机没回应」
/// - 房间、手机连没连上，仍由手机说了算（`state` 消息）
@main
struct CloseCrabWatchApp: App {
    @State private var model = CCWatchModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            CCWatchTalkView(model: model)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { model.hello() }
                    // 抬腕放下 / 切走时手指可能还「按着」—— 当成松手（录了的照发）。
                    if phase != .active, model.pressing { model.release() }
                }
        }
    }
}

@MainActor
@Observable
final class CCWatchModel {
    /// 手机最近一次说的状态。`nil` = 还没收到过。
    private(set) var phase: CCWatchProtocol.Phase?
    private(set) var room = ""
    private(set) var reachable = false
    /// 这一段录音走到哪了（跟手机说话条同一套阶段）。
    private(set) var note: CCVoiceNotePhase = .idle
    /// 手指上滑进了取消区（「松开取消」）。
    private(set) var cancelArmed = false
    /// 发出去之后手机回的房间名（「已发给 jarvis」）。
    private(set) var sentRoom = ""

    /// 手指现在按着没有。
    var pressing: Bool { note.isHeld }

    @ObservationIgnored private var forwarder: CCWatchSideForwarder?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private var releasedEarly = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var maxTimer: Task<Void, Never>?
    /// 录音期间读电平，记整段峰值（dBFS）。整段没声音就不发（规则见 `CCVoiceNoteRules.silencePeakDBFS`）。
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var peakDBFS: Float?
    /// 整段 100 ms 平均电平的最小值（相对判据的「底子」）。
    @ObservationIgnored private var floorDBFS: Float?
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    /// 正在等手机回结果的那段。结果按 id 对号，晚到的 / 重复的（双发）不认。
    @ObservationIgnored private var pendingID: String?
    @ObservationIgnored private var resultTimer: Task<Void, Never>?

    init() {
        guard WCSession.isSupported() else { return }
        let f = CCWatchSideForwarder { [weak self] event in
            await self?.handle(event)
        }
        forwarder = f
        WCSession.default.delegate = f
        WCSession.default.activate()
    }

    /// 这颗按钮现在能不能用。不能用时按了也不录，免得假装在工作。
    var canTalk: Bool { reachable && phase != .noRoom }

    func hello() { send(CCWatchProtocol.hello) }

    // MARK: - 手指

    func press() {
        guard canTalk, note.acceptsPress else { return }
        flashTask?.cancel()
        releasedEarly = false
        cancelArmed = false
        note = .starting
        generation += 1
        let gen = generation
        Task { await start(gen) }
    }

    /// 取消距离按屏幕高度算，理由见 `CCVoiceNoteRules.cancelFractionWatch`。
    private var cancelThreshold: Double {
        Double(WKInterfaceDevice.current().screenBounds.height) * CCVoiceNoteRules.cancelFractionWatch
    }

    func drag(dy: Double) {
        guard note.isHeld else { return }
        let armed = CCVoiceNoteRules.cancelArmed(current: cancelArmed, dy: dy, threshold: cancelThreshold)
        if armed != cancelArmed {
            cancelArmed = armed
            WKInterfaceDevice.current().play(.click)
        }
    }

    func release() {
        if cancelArmed, note.isHeld {
            // 在取消区里松手：丢掉、不发。
            cancelArmed = false
            maxTimer?.cancel()
            maxTimer = nil
            meterTask?.cancel()
            meterTask = nil
            recorder?.stop()
            recorder = nil
            if let url = fileURL { try? FileManager.default.removeItem(at: url) }
            fileURL = nil
            deactivate()
            generation += 1
            WKInterfaceDevice.current().play(.retry)
            flash(.cancelled, for: CCVoiceNoteRules.flashOK)
            return
        }
        cancelArmed = false
        switch note {
        case .starting: releasedEarly = true
        case .recording: finish()
        default: break
        }
    }

    // MARK: - 录

    private func start(_ gen: Int) async {
        let granted = await AVAudioApplication.requestRecordPermission()
        guard gen == generation, note == .starting else { return }
        guard granted else { fail("手表没有麦克风权限"); return }

        let session = AVAudioSession.sharedInstance()
        do {
            // .measurement：关掉自动增益，静音判定才判得准（理由见 CCVoiceNoteRules.silenceMinDynamicDB）
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
        } catch {
            fail("音频会话起不来")
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cc-watch-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: CCVoiceNoteRules.sampleRate,
            AVNumberOfChannelsKey: CCVoiceNoteRules.channels,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        do {
            let rec = try AVAudioRecorder(url: url, settings: settings)
            rec.isMeteringEnabled = true
            guard rec.record() else {
                deactivate()
                fail("录音机起不来")
                return
            }
            recorder = rec
            fileURL = url
        } catch {
            deactivate()
            fail("录音机起不来")
            return
        }
        note = .recording
        // 录音机真的起来了才震 —— 「可以开口了」。
        WKInterfaceDevice.current().play(.start)
        peakDBFS = nil
        floorDBFS = nil
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CCVoiceNoteRules.meterInterval))
                guard let self, let rec = self.recorder else { return }
                self.samplePeak(rec)
            }
        }
        maxTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(CCVoiceNoteRules.maxDuration))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
        if releasedEarly { finish() }
    }

    private func samplePeak(_ rec: AVAudioRecorder) {
        rec.updateMeters()
        peakDBFS = max(peakDBFS ?? -160, rec.peakPower(forChannel: 0))
        // -120 以下是「还没有采样」（刚起录音机时报 -160），不当底子 —— 否则起伏永远够大，
        // 相对判据形同虚设。真正的数字静音峰值也低，绝对判据会拦住。
        let avg = rec.averagePower(forChannel: 0)
        if avg > -120 { floorDBFS = min(floorDBFS ?? 0, avg) }
    }

    private func finish() {
        guard note == .recording, let rec = recorder, let url = fileURL else { return }
        let duration = rec.currentTime
        samplePeak(rec)
        let peak = peakDBFS
        maxTimer?.cancel()
        maxTimer = nil
        meterTask?.cancel()
        meterTask = nil
        rec.stop()
        recorder = nil
        fileURL = nil
        deactivate()
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0

        switch CCVoiceNoteRules.verdict(duration: duration, bytes: bytes, peakDBFS: peak,
                                             floorDBFS: floorDBFS) {
        case .tooShort:
            try? FileManager.default.removeItem(at: url)
            flash(.tooShort, for: CCVoiceNoteRules.flashOK)
        case .silent:
            // 不发：服务端大模型 STT 会把静音编成一段话（2026-12-07 实测）。
            print("[CCWatch] 整段没声音（峰值 \(peak ?? -160) dBFS），不发")
            try? FileManager.default.removeItem(at: url)
            WKInterfaceDevice.current().play(.failure)
            flash(.silent, for: CCVoiceNoteRules.flashFail)
        case let .bad(why):
            try? FileManager.default.removeItem(at: url)
            fail(why)
        case .send:
            ship(url)
        }
    }

    private func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 交给手机

    private func ship(_ url: URL) {
        let s = WCSession.default
        // 手机连不上就当场说，不排队 —— 排进 transferFile 的队列可能几分钟后才送到，
        // 那时候这句话早过时了。
        guard s.activationState == .activated, s.isReachable else {
            try? FileManager.default.removeItem(at: url)
            fail("手机没连上")
            return
        }
        let id = UUID().uuidString
        pendingID = id
        note = .sending
        let transfer = s.transferFile(url, metadata: CCWatchProtocol.voiceMetadata(id: id))
        resultTimer?.cancel()
        resultTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(CCWatchProtocol.voiceResultTimeout))
            guard !Task.isCancelled, let self, self.pendingID == id else { return }
            transfer.cancel()
            try? FileManager.default.removeItem(at: url)
            self.pendingID = nil
            self.fail("手机没回应")
        }
    }

    private func settle(id: String, error: String?, room: String) {
        guard id == pendingID else { return }       // 双发的第二份 / 超时之后才到的
        pendingID = nil
        resultTimer?.cancel()
        resultTimer = nil
        if let error {
            fail(error)
        } else {
            sentRoom = room
            WKInterfaceDevice.current().play(.success)
            flash(.sent, for: CCVoiceNoteRules.flashOK)
        }
    }

    // MARK: - 结果提示

    private func fail(_ why: String) {
        print("[CCWatch] 失败：\(why)")
        WKInterfaceDevice.current().play(.failure)
        flash(.failed(why), for: CCVoiceNoteRules.flashFail)
    }

    private func flash(_ p: CCVoiceNotePhase, for seconds: TimeInterval) {
        note = p
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.note == p else { return }
            self.note = .idle
        }
    }

    // MARK: - 收

    private func handle(_ event: CCWatchSideForwarder.Event) {
        switch event {
        case .reachable(let ok):
            reachable = ok
            if ok { hello() }
        case .state(let raw, let room):
            guard let p = CCWatchProtocol.Phase(rawValue: raw) else { return }
            phase = p
            self.room = room
        case let .voiceResult(r):
            settle(id: r.id, error: r.error, room: r.room)
        case let .transferFailed(id, why):
            settle(id: id, error: "没传到手机：\(why)", room: "")
        case let .transferDone(url):
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func send(_ kind: String) {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else { return }
        s.sendMessage([CCWatchProtocol.kind: kind], replyHandler: nil, errorHandler: Self.logSendError)
    }

    /// nonisolated：系统在自己的队列上回调（见手机端 `CCWatchLink.logSendError` 的说明）。
    nonisolated private static func logSendError(_ error: any Error) {
        print("[CCWatch] 发送失败：\(error.localizedDescription)")
    }
}

/// 手表这边的 WCSession delegate。nonisolated 的理由同手机端 `CCWatchForwarder`。
nonisolated final class CCWatchSideForwarder: NSObject, WCSessionDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case reachable(Bool)
        case state(phase: String, room: String)
        case voiceResult(CCWatchProtocol.VoiceResult)
        /// 录音没传到手机（`transferFile` 自己报的错）
        case transferFailed(id: String, why: String)
        /// 传完了（不管成败），本地那份可以删了
        case transferDone(URL)
    }

    private let onEvent: @Sendable (Event) async -> Void

    init(onEvent: @escaping @Sendable (Event) async -> Void) {
        self.onEvent = onEvent
        super.init()
    }

    private func forward(_ e: Event) {
        let f = onEvent
        Task { await f(e) }
    }

    private func take(_ msg: [String: Any]) {
        if let r = CCWatchProtocol.parseVoiceResult(msg) {
            forward(.voiceResult(r))
            return
        }
        guard msg[CCWatchProtocol.kind] as? String == CCWatchProtocol.state,
              let p = msg[CCWatchProtocol.phase] as? String else { return }
        forward(.state(phase: p, room: msg[CCWatchProtocol.room] as? String ?? ""))
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        if let error { print("[CCWatch] 激活失败：\(error.localizedDescription)") }
        take(session.receivedApplicationContext)
        forward(.reachable(session.isReachable))
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        forward(.reachable(session.isReachable))
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        take(message)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        take(applicationContext)
    }

    /// 手机 `transferUserInfo` 补发的结果（手表 app 不在前台时 sendMessage 收不到）。
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        take(userInfo)
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: (any Error)?) {
        let url = fileTransfer.file.fileURL
        if let error, let id = CCWatchProtocol.voiceClipID(fromMetadata: fileTransfer.file.metadata) {
            forward(.transferFailed(id: id, why: error.localizedDescription))
        }
        forward(.transferDone(url))
    }
}
