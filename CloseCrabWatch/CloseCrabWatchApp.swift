import AVFoundation
import SwiftUI
import WatchConnectivity
import WatchKit

/// 手表上的 CloseCrab：一颗「按住说话」的大圆按钮 ＋ 四个角的播放遥控。
///
/// ## 2026-12-08 16:30 起：手表自己录，不再遥控手机的说话条
///
/// Chris：「把它跟手机之间的联动解除，原来的模式都不要了 —— 不管手机上是独占还是共享，
/// 它也不去操作手机上发语音的开关，自己在手表上开麦录音，然后发到对应的 bot。」
/// 所以回到手表本地录音这条路（12-07 中午那版的写法，17:53 一度改成纯遥控，现在撤回）：
/// 手机只当「转发通道」（`transferFile` → 手机 `CCWatchLink.relayVoice` → 当前房间的 bot），
/// 不用手机的麦、不碰手机的会话模式，所以手机在后台、锁屏、独占或共享都一样。
/// 四个角仍是播放遥控（左上倒退、右上前进、左下暂停 / 继续、右下重播）。
///
/// ## 录音细节（沿用 12-07 那版）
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
                    if phase == .active {
                        model.hello(); model.prewarmSession(); model.startSync()
                        // 放下手腕后别退回表盘（Chris 19:56）：watchOS 26 没有让普通 App 自己延长前台的接口
                        // （isFrontmostTimeoutExtended 已不存在，tommy 12-08 20:0x 编译报错）。
                        // 要一直留着，靠手表设置「通用 → 返回时钟 → CloseCrab → 返回 App」。
                    }
                    if phase != .active { model.stopSync() }
                    // 抬腕放下 / 切走时静默取消未触发的长按，已开始录的当成松手照发。
                    if phase != .active { model.touchUp(silent: true) }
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
    /// 手机上的全部房间（左右滑在这里面挑），手机推过来。
    private(set) var rooms: [String] = []
    /// 房间名 → 显示名（手机推过来；旧版手机不带 ＝ 空，退回房间名）。
    private(set) var names: [String: String] = [:]
    /// 房间名 → 头像 emoji（手机推过来；未设或旧版手机不带 ＝ 缺键，退回首字）。
    private(set) var avatars: [String: String] = [:]

    /// 写在表上的名字：显示名，没有就房间名。
    func display(_ room: String) -> String {
        let n = names[room]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? room : n
    }
    /// 手表选中的那个房间现在是不是静音（手机在 state 里推；旧版手机不带 ＝ false）。
    private(set) var muted = false
    /// 表上选的房间，记在表上（重开 App 还是它）。空 ＝ 还没选过，跟手机当前房间。
    @ObservationIgnored private var picked = UserDefaults.standard.string(forKey: CCWatchModel.pickedKey) ?? ""
    private static let pickedKey = "cc.watch.room"
    /// 大圆点 0.15 秒按住确认期状态机（防误触/横滑先震先录）。
    @ObservationIgnored private var holdGate = CCWatchProtocol.HoldGate()
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var crownPending = 0

    /// 手指现在按着没有。
    var pressing: Bool { note.isHeld }

    @ObservationIgnored private var forwarder: CCWatchSideForwarder?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private var releasedEarly = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var maxTimer: Task<Void, Never>?
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    /// 正在等手机回结果的那段。结果按 id 对号，晚到的 / 重复的（双发）不认。
    @ObservationIgnored private var pendingID: String?
    @ObservationIgnored private var pendingURL: URL?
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
    var canTalk: Bool { shownReachable && phase != .noRoom }

    /// 界面上算不算「连着」。
    ///
    /// Chris 2026-12-08 16:58：手表一放下熄屏就显示「手机没连上」，抬起来用又没毛病。
    /// 这是正常的：watchOS 上 App 一退到后台 / 熄屏，WCSession 就报不可达；抬腕回前台一秒内又可达。
    /// 所以界面别跟着这一下跳：最近两分钟内连上过，就照常显示可用；真按下去发的时候
    /// （`ship`）仍按此刻真实的可达性判，那时手腕已经抬起来了。
    var shownReachable: Bool {
        reachable || (lastReachable.map { Date.now.timeIntervalSince($0) < 120 } ?? false)
    }
    @ObservationIgnored private var lastReachable: Date?

    /// 录音时的电平（0…1，最近一段），画成按钮两侧往前走的波形（Chris 12-08 17:00：学系统「语音备忘录」）。
    private(set) var levels: [Float] = []
    /// 这一段开始录的时刻，画「00:06.9」计时用。
    private(set) var recordStartedAt: Date?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    static let levelCount = 40

    func hello() {
        ask([CCWatchProtocol.kind: CCWatchProtocol.hello, CCWatchProtocol.room: picked])
    }

    private func sendPick(_ name: String) {
        ask([CCWatchProtocol.kind: CCWatchProtocol.pick, CCWatchProtocol.room: name])
    }

    // MARK: - 跟手机对状态（2026-12-30）

    @ObservationIgnored private var syncTask: Task<Void, Never>?
    /// 刚点的静音，手机还没确认
    @ObservationIgnored private var muteWant: (value: Bool, at: Date)?

    /// App 在前台时每 3 秒问手机一次：手机主动推的那份可能到不了，手机那头改了静音也要跟上。
    func startSync() {
        guard syncTask == nil else { return }
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CCWatchProtocol.syncInterval))
                guard !Task.isCancelled, let self else { return }
                self.ask([CCWatchProtocol.kind: CCWatchProtocol.sync, CCWatchProtocol.room: self.picked])
            }
        }
    }

    func stopSync() {
        syncTask?.cancel()
        syncTask = nil
    }

    /// 发一条并要回执；回执里是状态或者录音结果，跟手机主动推来的走同一个入口。
    private func ask(_ msg: [String: Any]) {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable, let f = forwarder else { return }
        s.sendMessage(msg, replyHandler: Self.onReply(f), errorHandler: Self.logSendError)
    }

    /// 回执也在系统自己的队列上来：nonisolated 构造（同 `fastFailed`）。
    nonisolated private static func onReply(_ f: CCWatchSideForwarder) -> @Sendable ([String: Any]) -> Void {
        { f.take($0) }
    }

    /// 点静音：先在表上翻过来，把**想要的值**发给手机；没发到就翻回去，不留一个假状态。
    func toggleMute() {
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable, let f = forwarder else {
            WKInterfaceDevice.current().play(.failure)
            return
        }
        let want = !muted
        WKInterfaceDevice.current().play(.click)
        muted = want
        muteWant = (want, .now)
        s.sendMessage([CCWatchProtocol.kind: CCWatchProtocol.muteSet, CCWatchProtocol.mutedKey: want,
                       CCWatchProtocol.room: picked],
                      replyHandler: Self.onReply(f),
                      errorHandler: Self.fastFailed { [weak self] why in
                          print("[CCWatch] 静音没发到：\(why)")
                          guard let self, self.muteWant?.value == want else { return }
                          self.muteWant = nil
                          self.muted = !want
                          WKInterfaceDevice.current().play(.failure)
                      })
    }

    /// 边缘翻页动画结束后切到指定房间；录音中、发送中或目标不在列表时忽略。
    func switchRoom(to target: String) {
        guard CCWatchProtocol.crownCanSwitch(note: note),
              target != room, rooms.contains(target) else { return }
        selectRoom(target)
    }

    /// 转表冠切到上/下一个房间（攒够 2 格才切）；录音中或发送中不响应并清零累计，避免误切。
    func stepRoom(by delta: Int) {
        guard CCWatchProtocol.crownCanSwitch(note: note) else {
            crownPending = 0
            return
        }
        let step = CCWatchProtocol.accumulateCrown(pending: &crownPending, delta: delta)
        guard step != 0,
              let next = CCWatchProtocol.neighbor(of: room, in: rooms, step: step),
              next != room else { return }
        selectRoom(next)
    }

    private func selectRoom(_ next: String) {
        cancelPendingHold(abortCurrentTouch: holdGate.armed)
        crownPending = 0
        if next != room {
            // 避免旧房间的 askBar 在新房间划入后闪回，等手机推新房间状态再显示。
            askTexts = []
            askShorts = []
        }
        room = next
        picked = next
        UserDefaults.standard.set(next, forKey: Self.pickedKey)
        sendPick(next)
        WKInterfaceDevice.current().play(.click)
    }

    /// bot 在等你回话时的选项（完整答案 / 竖条上的短字）。手机每秒对一次，变了就推过来。
    private(set) var askTexts: [String] = []
    private(set) var askShorts: [String] = []

    /// 点了大按钮旁边竖条上的选项：发给手机，手机照快捷回复那条路发给 bot。
    func answer(_ index: Int) {
        guard askTexts.indices.contains(index), shownReachable else {
            WKInterfaceDevice.current().play(.failure)
            return
        }
        let s = WCSession.default
        guard s.activationState == .activated else { return }
        WKInterfaceDevice.current().play(.click)
        s.sendMessage([CCWatchProtocol.kind: CCWatchProtocol.quickReply,
                       CCWatchProtocol.textKey: askTexts[index]],
                      replyHandler: nil, errorHandler: Self.logSendError)
        // 点完先收起来，等手机推回新状态（bot 收到后就不在「等你」了）。
        askTexts = []
        askShorts = []
    }

    /// 四个角的播放遥控：发给手机，手机照当前房间的播放器执行。
    func remote(_ kind: String) {
        guard shownReachable else {
            WKInterfaceDevice.current().play(.failure)
            return
        }
        WKInterfaceDevice.current().play(.click)
        ask([CCWatchProtocol.kind: kind])
    }

    // MARK: - 手指

    /// 大圆点按下：先进入 0.15 秒确认期，期间不缩、不震、不录；确认期内大幅移动或抬手静默放弃。
    func touchDown() {
        guard case let .schedule(delay) = holdGate.begin(
            canStart: canTalk && note.acceptsPress, isHeld: note.isHeld
        ) else { return }
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.holdTask = nil
            if self.holdGate.timerFired(canStart: self.canTalk && self.note.acceptsPress) == .startRecording {
                self.press()
            }
        }
    }

    func touchMove(dx: Double, dy: Double) {
        switch holdGate.move(dx: dx, dy: dy) {
        case .cancelTimer:
            holdTask?.cancel()
            holdTask = nil
        case .none:
            if !holdGate.armed, note.isHeld {
                drag(dy: dy)
            }
        case .schedule, .cancelTooShort, .startRecording, .releaseRecording:
            break
        }
    }

    func touchUp(silent: Bool = false) {
        switch holdGate.end(silent: silent) {
        case .cancelTimer:
            holdTask?.cancel()
            holdTask = nil
        case .cancelTooShort:
            holdTask?.cancel()
            holdTask = nil
            WKInterfaceDevice.current().play(.directionDown)
            flash(.tooShort, for: CCVoiceNoteRules.flashFail)
        case .releaseRecording:
            if note.isHeld { release() }
        case .none, .schedule, .startRecording:
            break
        }
    }

    /// 供翻页起滑/锁定时立刻清掉未触发的长按确认，避免残留计时器到期误录。
    func cancelPendingHold(abortCurrentTouch: Bool = false) {
        if holdGate.cancel(abortUntilEnd: abortCurrentTouch) == .cancelTimer {
            holdTask?.cancel()
            holdTask = nil
        }
    }

    func press() {
        guard canTalk, note.acceptsPress else { return }
        flashTask?.cancel()
        releasedEarly = false
        cancelArmed = false
        note = .starting
        // 确认按住后同一帧变绿 ＋ 震，不等录音机起来。
        WKInterfaceDevice.current().play(.start)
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

    /// 正在录的这段丢掉、不发。
    private func discardRecording() {
        cancelArmed = false
        maxTimer?.cancel()
        maxTimer = nil
        stopMeter()
        recorder?.stop()
        recorder = nil
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
        deactivate()
        generation += 1
    }

    func release() {
        if cancelArmed, note.isHeld {
            // 在取消区里松手：丢掉、不发。
            discardRecording()
            WKInterfaceDevice.current().play(.retry)
            flash(.cancelled, for: CCVoiceNoteRules.flashOK)
            return
        }
        cancelArmed = false
        switch note {
        case .starting: releasedEarly = true
        case .recording:
            // 松手后再多录 400 ms 再停（尾音，CCVoiceNoteRules.releaseTail），先显示「发送中」。
            note = .sending
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(CCVoiceNoteRules.releaseTail))
                self?.finish()
            }
        default: break
        }
    }

    // MARK: - 录

    private func start(_ gen: Int) async {
        let granted: Bool
        switch AVAudioApplication.shared.recordPermission {
        case .granted: granted = true
        case .denied: granted = false
        default: granted = await AVAudioApplication.requestRecordPermission()
        }
        guard gen == generation, note == .starting else { return }
        guard granted else { fail("手表没有麦克风权限"); return }

        // 激活会话放到后台线程：可能要几百毫秒，主线程这期间照常收手势。类别在 App 进前台时
        // 已经设好（prewarmSession），这里只剩 setActive。
        let activated: Bool = await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            do {
                if session.category != .record { try session.setCategory(.record, mode: .default) }
                try session.setActive(true)
                return true
            } catch {
                return false
            }
        }.value
        guard gen == generation, note == .starting else { return }
        if releasedEarly {
            // 会话还没起来手指就松了：作废，不录 0 秒。
            deactivate()
            WKInterfaceDevice.current().play(.directionDown)
            flash(.tooShort, for: CCVoiceNoteRules.flashFail)
            return
        }
        guard activated else { fail("音频会话起不来"); return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cc-watch-\(UUID().uuidString).m4a")
        // 16 kHz / 24 kbps：识别够用（服务端 chirp_3），每秒约 3 KB —— 20 秒内的一段装得进一条实时消息。
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            AVEncoderBitRateKey: 24_000,
        ]
        do {
            let rec = try AVAudioRecorder(url: url, settings: settings)
            guard rec.record() else {
                deactivate()
                fail("录音机起不来")
                return
            }
            recorder = rec
            fileURL = url
            startMeter(rec)
        } catch {
            deactivate()
            fail("录音机起不来")
            return
        }
        note = .recording
        print("[CCWatch] 录音开始：采样率 \(Int(AVAudioSession.sharedInstance().sampleRate)) Hz，输入声道 \(AVAudioSession.sharedInstance().inputNumberOfChannels)")
        maxTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(CCVoiceNoteRules.maxDuration))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
        if releasedEarly { finish() }
    }

    /// 电平只用来画波形，不拿来判静音（静音交给服务端，12-07 定的）。每 50 ms 取一次。
    private func startMeter(_ rec: AVAudioRecorder) {
        rec.isMeteringEnabled = true
        levels = []
        recordStartedAt = .now
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, let r = self.recorder else { return }
                r.updateMeters()
                let db = r.averagePower(forChannel: 0)          // −160…0 dB
                let v = max(0, min(1, (db + 50) / 50))          // 低于 −50 dB 当静音
                var l = self.levels
                l.append(v)
                if l.count > Self.levelCount { l.removeFirst(l.count - Self.levelCount) }
                self.levels = l
            }
        }
    }

    private func stopMeter() {
        meterTask?.cancel()
        meterTask = nil
        recordStartedAt = nil
        levels = []
    }

    private func finish() {
        guard note == .recording || note == .sending, let rec = recorder, let url = fileURL else { return }
        stopMeter()
        let duration = rec.currentTime
        maxTimer?.cancel()
        maxTimer = nil
        rec.stop()
        recorder = nil
        fileURL = nil
        deactivate()
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0

        switch CCVoiceNoteRules.verdict(bytes: bytes, duration: duration) {   // 不到 0.5 秒丢掉（跟手机同一条规矩）
        case .tooShort:
            try? FileManager.default.removeItem(at: url)
            flash(.tooShort, for: CCVoiceNoteRules.flashFail)
        case let .bad(why):
            try? FileManager.default.removeItem(at: url)
            fail(why)
        case .send:
            ship(url)
        }
    }

    private func deactivate() {
        // 后台线程做，不卡松手后的发送（录好的文件先走）。
        Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// App 进前台时调一次：先把类别设好（不激活，不影响别的 App），按下时只剩 setActive。
    func prewarmSession() {
        Task.detached(priority: .utility) {
            let session = AVAudioSession.sharedInstance()
            if session.category != .record { try? session.setCategory(.record, mode: .default) }
        }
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
        // 快通道：装得下就整段塞进实时消息（秒到）；装不下、或者实时消息发失败，才退回 transferFile。
        var transfer: WCSessionFileTransfer?
        if let data = try? Data(contentsOf: url), data.count <= CCWatchProtocol.voiceDataMaxBytes {
            fastSend(id: id, data: data, url: url, attempt: 1)
        } else {
            transfer = s.transferFile(url, metadata: CCWatchProtocol.voiceMetadata(id: id, room: room))
            print("[CCWatch] 太大，走 transferFile")
        }
        resultTimer?.cancel()
        pendingURL = url
        resultTimer = Task { [weak self] in
            // 结果没跟着回执 / 推送回来就自己去问（走 transferFile 的没有回执，只能靠问）。
            let deadline = Date.now.addingTimeInterval(CCWatchProtocol.voiceResultTimeout)
            while Date.now < deadline {
                try? await Task.sleep(for: .seconds(CCWatchProtocol.voiceCheckInterval))
                guard !Task.isCancelled, let self, self.pendingID == id else { return }
                self.ask([CCWatchProtocol.kind: CCWatchProtocol.voiceCheck, CCWatchProtocol.clipID: id])
            }
            try? await Task.sleep(for: .seconds(1))     // 最后一问的回执还在路上
            guard !Task.isCancelled, let self, self.pendingID == id else { return }
            transfer?.cancel()
            try? FileManager.default.removeItem(at: url)
            self.pendingID = nil
            self.fail("手机没回应")
        }
    }

    // MARK: - 快通道（实时消息带数据）＋ 短重试
    //
    // tommy 12-08 18:0x 查到：WCSession 实时通道时通时断（17:54–17:58 每几秒到几十秒翻一次），
    // 碰上断的那一下要等约 6 秒才报错，之前一报错就退 transferFile 排队，于是变慢。
    // 现在：失败先别退排队，1 秒后再试，最多 3 次；这期间通道一恢复（reachable 变回 YES）立刻重发。
    // 都不行才退 transferFile。

    @ObservationIgnored private var retryPending: (id: String, data: Data, url: URL, attempt: Int)?

    private func fastSend(id: String, data: Data, url: URL, attempt: Int) {
        guard pendingID == id else { return }               // 已经有结果 / 超时了
        let msg: [String: Any] = [CCWatchProtocol.kind: CCWatchProtocol.voiceData,
                                  CCWatchProtocol.clipID: id, CCWatchProtocol.dataKey: data,
                                  CCWatchProtocol.room: room]
        print("[CCWatch] 快通道第 \(attempt) 次发 \(data.count) 字节")
        guard let f = forwarder else { return }
        WCSession.default.sendMessage(msg, replyHandler: Self.onReply(f), errorHandler: Self.fastFailed { [weak self] err in
            self?.fastFailed(id: id, data: data, url: url, attempt: attempt, why: err)
        })
    }

    private func fastFailed(id: String, data: Data, url: URL, attempt: Int, why: String) {
        guard pendingID == id else { return }
        print("[CCWatch] 快通道第 \(attempt) 次失败：\(why)")
        guard attempt < 3 else {
            retryPending = nil
            print("[CCWatch] 快通道 3 次都没成，退回 transferFile")
            _ = WCSession.default.transferFile(url, metadata: CCWatchProtocol.voiceMetadata(id: id, room: room))
            return
        }
        retryPending = (id, data, url, attempt + 1)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let p = self.retryPending, p.id == id else { return }
            self.retryPending = nil
            self.fastSend(id: p.id, data: p.data, url: p.url, attempt: p.attempt)
        }
    }

    /// 通道一恢复就把等着重试的那段立刻发掉，不等那 1 秒。
    private func retryNowIfPending() {
        guard let p = retryPending else { return }
        retryPending = nil
        fastSend(id: p.id, data: p.data, url: p.url, attempt: p.attempt)
    }

    /// WatchConnectivity 的错误回调在系统自己的队列上：nonisolated 构造，回主线程再处理。
    nonisolated private static func fastFailed(
        _ onMain: @escaping @MainActor @Sendable (String) -> Void) -> @Sendable (any Error) -> Void
    {
        { error in
            let why = error.localizedDescription
            Task { @MainActor in onMain(why) }
        }
    }

    private func settle(id: String, error: String?, room: String) {
        guard id == pendingID else { return }       // 双发的第二份 / 超时之后才到的
        pendingID = nil
        resultTimer?.cancel()
        resultTimer = nil
        retryPending = nil
        if let url = pendingURL { try? FileManager.default.removeItem(at: url) }
        pendingURL = nil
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
            if ok || reachable { lastReachable = .now }   // 从可达变不可达那一刻也记，宽限从这时算
            reachable = ok
            if ok { hello(); retryNowIfPending() }
        case .state(let raw, let room, let texts, let shorts, let rooms, let names, let avatars, let muted):
            guard let p = CCWatchProtocol.Phase(rawValue: raw) else { return }
            self.rooms = rooms
            self.names = names
            self.avatars = avatars
            // 刚左右滑换过人，手机那份还是上一个人的：等下一份
            guard CCWatchProtocol.stateIsForPicked(room, picked: picked, rooms: rooms) else { return }
            phase = p
            self.room = room
            let m = CCWatchProtocol.shownMuted(phone: muted, want: muteWant?.value,
                                               since: muteWant.map { Date.now.timeIntervalSince($0.at) } ?? 0)
            self.muted = m.shown
            if !m.waiting { muteWant = nil }
            askTexts = texts
            askShorts = shorts
        case let .voiceResult(r):
            settle(id: r.id, error: r.error, room: r.room)
        case let .transferFailed(id, why):
            settle(id: id, error: "没传到手机：\(why)", room: "")
        case let .transferDone(url):
            try? FileManager.default.removeItem(at: url)
        }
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
        case state(phase: String, room: String, askTexts: [String], askShorts: [String], rooms: [String],
                   names: [String: String], avatars: [String: String], muted: Bool)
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

    func take(_ msg: [String: Any]) {
        if let r = CCWatchProtocol.parseVoiceResult(msg) {
            forward(.voiceResult(r))
            return
        }
        guard msg[CCWatchProtocol.kind] as? String == CCWatchProtocol.state,
              let p = msg[CCWatchProtocol.phase] as? String else { return }
        forward(.state(phase: p, room: msg[CCWatchProtocol.room] as? String ?? "",
                       askTexts: msg[CCWatchProtocol.askTexts] as? [String] ?? [],
                       askShorts: msg[CCWatchProtocol.askShorts] as? [String] ?? [],
                       rooms: msg[CCWatchProtocol.rooms] as? [String] ?? [],
                       names: msg[CCWatchProtocol.names] as? [String: String] ?? [:],
                       avatars: msg[CCWatchProtocol.avatars] as? [String: String] ?? [:],
                       muted: msg[CCWatchProtocol.mutedKey] as? Bool ?? false))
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
