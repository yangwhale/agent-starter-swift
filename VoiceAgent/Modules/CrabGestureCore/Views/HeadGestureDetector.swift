import Foundation

#if os(iOS) && canImport(CoreMotion)

import AVFoundation
import CoreMotion
import UIKit

/// 手势选择本地短提示音播放器：
/// 复用 App 现有 `AVAudioSession`（不改 category/active、不打断正在播的语音回复、混音直走耳机、不受静音键影响）。
@MainActor
private final class HeadGestureEarcon {
    static let shared = HeadGestureEarcon()

    private var players: [HeadGestureKind: AVAudioPlayer] = [:]

    private init() {}

    func prepare() {
        for kind in [HeadGestureKind.nod, HeadGestureKind.wobble, HeadGestureKind.shake, HeadGestureKind.circleULDR] {
            _ = player(for: kind)
        }
    }

    @discardableResult
    func play(_ kind: HeadGestureKind) -> Bool {
        guard let p = player(for: kind) else { return false }
        p.stop()
        p.currentTime = 0
        return p.play()
    }

    private func player(for kind: HeadGestureKind) -> AVAudioPlayer? {
        if let existing = players[kind] { return existing }
        guard let wav = HeadGestureEarconRules.makeWAV(for: kind),
              let p = try? AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue)
        else { return nil }
        p.volume = 1.0
        p.prepareToPlay()
        players[kind] = p
        return p
    }
}

/// AirPods 头部动作识别原型（第二轮：只打 `[CCHeadGesture]` 诊断日志，不触发任何动作）。
nonisolated final class HeadGestureDetector: @unchecked Sendable {
    static let shared = HeadGestureDetector()
    static let logTag = "CCHeadGesture"

    private struct RuntimeContext: Sendable, Equatable {
        var inBackground: Bool = false
        var screenLocked: Bool = false
        var audioState: String = "普通前台"
        var isRecording: Bool = false
    }

    private let config = HeadGestureConfig.round2
    private let motionManager = CMHeadphoneMotionManager()
    private let headphoneActivityManager = CMHeadphoneActivityManager()
    private let motionActivityManager = CMMotionActivityManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "cc.headgesture.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()
    private let contextLock = NSLock()
    private var context = RuntimeContext()
    private var restartingMotion = false

    // ⬇︎ 以下只在 `motionQueue` 上读写。
    private var classifier: HeadGestureClassifier
    private var rateAudit: HeadGestureRateAudit
    private var bgWindow: HeadGestureTelemetryWindow?
    private var heartbeatWindow: HeadGestureTelemetryWindow?
    private var loggedFirstFrame = false
    private var loggedErrorOnce = false
    private var lastRateRecoveryWall: TimeInterval = -.infinity
    private var lastLoggedOSWalking: (headphone: Bool, phone: Bool) = (false, false)
    private var activityUpdatesStarted = false

    // ⬇︎ 以下只在 MainActor 上读写。
    @MainActor private var started = false
    @MainActor private var headphoneConnected = false
    @MainActor private weak var rooms: CCRooms?
    @MainActor private var observers: [NSObjectProtocol] = []
    @MainActor private var contextTimer: Timer?
    @MainActor private var armer = HeadGestureAnswerArmer(config: .round2)
    private var delegateProxy: DelegateProxy?

    private init() {
        var initial = HeadGestureConfig.round2
        initial.requireDoubleGesture = CCStore.headGestureRequireDouble
        self.classifier = HeadGestureClassifier(config: initial)
        self.rateAudit = HeadGestureRateAudit(intervalSec: initial.heartbeatIntervalSec)
    }

    /// 设置开关切换「低灵敏度」时实时生效（绝不在 MainActor 闭包里直接入队 motionQueue）。
    @MainActor
    func setRequireDoubleGesture(_ enabled: Bool) {
        applyRequireDoubleOnMotionQueue(enabled)
    }

    nonisolated private func applyRequireDoubleOnMotionQueue(_ enabled: Bool) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.config.requireDoubleGesture = enabled
            self.classifier.reset()
            self.log("设置切换：低灵敏度=\(enabled ? "开（完整来回 minRev=2）" : "关（高灵敏度 minRev=1）")")
        }
    }

    /// 三档语音模式或四个独立手势勾选变化时实时生效。
    @MainActor
    func setVoiceMode(_ mode: HeadGestureMode, toggles: HeadGestureToggles) {
        let actions = armer.setConfig(mode: mode, toggles: toggles)
        executeAnswerActions(actions)
        if started {
            reconcileAnswerArmer()
        }
    }

    @MainActor
    func start(rooms: CCRooms) {
        self.rooms = rooms
        guard !started else { return }
        started = true

        let avail = motionManager.isDeviceMotionAvailable
        let auth = Self.authDescription(CMHeadphoneMotionManager.authorizationStatus())
        let dbl = CCStore.headGestureRequireDouble
        let voiceMode = CCStore.voiceMode
        let mode = HeadGestureMode(voiceMode)
        let toggles = HeadGestureToggles(
            nod: CCStore.headGestureNod,
            shake: CCStore.headGestureShake,
            wobble: CCStore.headGestureWobble,
            circle: CCStore.headGestureCircle
        )
        _ = armer.setConfig(mode: mode, toggles: toggles)
        applyRequireDoubleOnMotionQueue(dbl)
        log(
            "启动(极简四步)：isDeviceMotionAvailable=\(avail) auth=\(auth) 模式=\(mode.displayName) "
            + "手势(\(toggles.logSummary)) 零交叉要求=\(dbl ? "2次" : "1次") "
            + "1-Euro(fc=\(fmt(config.filterMinCutoffHz))Hz β=\(fmt(config.filterBeta))) "
            + "点头(>=\(fmt(config.nodPeakRate))rad/s/\(fmt(config.nodMinAmplitudeRad))–\(fmt(config.nodMaxAmplitudeRad))rad/r>=\(fmt(config.nodDominanceRatio))/<=\(fmt(config.nodMaxDurationSec))s) "
            + "摆头(>=\(fmt(config.wobblePeakRate))rad/s/\(fmt(config.wobbleMinAmplitudeRad))rad/r>=\(fmt(config.wobbleDominanceRatio))/<=\(fmt(config.wobbleMaxDurationSec))s) "
            + "摇头(>=\(fmt(config.shakePeakRate))rad/s/\(fmt(config.shakeMinAmplitudeRad))–\(fmt(config.shakeMaxAmplitudeRad))rad/r>=\(fmt(config.shakeDominanceRatio))/<=\(fmt(config.shakeMaxDurationSec))s) "
            + "窗<=\(fmt(config.maxDurationSec))s 停顿<=\(Int((config.maxPauseSec * 1000).rounded()))ms 冷却=\(fmt(config.cooldownSec))s 走路=单一总开关"
        )

        let proxy = DelegateProxy(owner: self)
        self.delegateProxy = proxy
        motionManager.delegate = proxy
        HeadGestureEarcon.shared.prepare()

        installLifecycleObservers()
        refreshContext(reason: "启动")

        if avail {
            beginMotionUpdates(reason: "启动")
        }
        beginActivityUpdates()
    }

    // MARK: - 生命周期与音频状态感知

    @MainActor
    private func installLifecycleObservers() {
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor () -> Void) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { body() }
            })
        }

        on(UIApplication.didEnterBackgroundNotification) { [weak self] in
            self?.handleBackgroundChange(inBackground: true, reason: "进入后台")
        }
        on(UIApplication.willEnterForegroundNotification) { [weak self] in
            self?.handleBackgroundChange(inBackground: false, reason: "回到前台")
            if self?.motionManager.isDeviceMotionAvailable == true,
               self?.motionManager.isDeviceMotionActive == false {
                self?.beginMotionUpdates(reason: "回前台补起")
            }
        }
        on(UIApplication.protectedDataWillBecomeUnavailableNotification) { [weak self] in
            self?.handleLockChange(locked: true, reason: "锁屏")
        }
        on(UIApplication.protectedDataDidBecomeAvailableNotification) { [weak self] in
            self?.handleLockChange(locked: false, reason: "解锁")
        }

        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshContext(reason: nil)
                if self.motionManager.isDeviceMotionAvailable,
                   !self.motionManager.isDeviceMotionActive,
                   !self.readRestartingMotion() {
                    self.beginMotionUpdates(reason: "定时自检补起")
                }
                self.reconcileAnswerArmer()
            }
        }
        t.tolerance = 0.25
        contextTimer = t
    }

    // MARK: - 头部手势回答（武装 / 解除 / 发送）

    /// bot 状态（wait/opts/on）或房间状态变化时调用（前后台/锁屏/按住说话事件驱动）。
    @MainActor
    func botOrAudioStateChanged() {
        guard started else { return }
        refreshContext(reason: nil)
        reconcileAnswerArmer()
    }

    @MainActor
    private func snapshotRoomStates() -> [HeadGestureAnswerRoomState] {
        guard let rooms else { return [] }
        let activeName = rooms.active?.name
        return rooms.slots.map { slot in
            let snap = slot.botStatus.snap
            let local = CCLocalReplyPlayer.shared
            let syncedPlaying = CCPlaySyncDriver.shared.effective(slot.name)?.st == .playing
            let localPlaying = (local.room == slot.name && local.isPlaying)
            let remotePlaying = slot.playback.isActive && !slot.playback.isPaused
            let voicePlaying = !slot.isMuted && (
                slot.isSpeaking || localPlaying || syncedPlaying || remotePlaying
            )
            return HeadGestureAnswerRoomState(
                room: slot.name,
                isActiveRoom: slot.name == activeName,
                connected: slot.session.isConnected,
                botOn: snap?.on ?? false,
                wait: snap?.wait ?? "",
                opts: snap?.opts ?? [],
                optl: snap?.optl ?? [],
                logID: snap?.log,
                voicePlaying: voicePlaying,
                holdingToTalk: slot.isHoldingToTalk
            )
        }
    }

    @MainActor
    private func reconcileAnswerArmer() {
        let states = snapshotRoomStates()
        guard !states.isEmpty else { return }
        let actions = armer.reconcile(
            rooms: states,
            headphoneConnected: headphoneConnected,
            now: Date().timeIntervalSinceReferenceDate
        )
        executeAnswerActions(actions)
    }

    @MainActor
    private func updateHeadphoneConnectedOnMain(_ connected: Bool) {
        guard started else { return }
        if headphoneConnected != connected {
            headphoneConnected = connected
            reconcileAnswerArmer()
        }
    }

    @MainActor
    private func handleDetectedGestureOnMain(_ event: HeadGestureEvent) {
        guard started else { return }
        let states = snapshotRoomStates()
        let now = Date().timeIntervalSinceReferenceDate
        let reconcileActions = armer.reconcile(
            rooms: states,
            headphoneConnected: headphoneConnected,
            now: now
        )
        executeAnswerActions(reconcileActions)
        let actions = armer.handleGesture(event.kind, rooms: states, now: now)
        executeAnswerActions(actions)
        appendGestureDebugNotice(event: event, actions: actions)
    }

    @MainActor
    private func appendGestureDebugNotice(event: HeadGestureEvent, actions: [HeadGestureAnswerArmer.Action]) {
        guard HeadGestureDebugLine.shouldAppendBubble(
            debugBubbleEnabled: CCStore.headGestureDebugBubble,
            chatPipelineEnabled: true
        ), let rooms else { return }
        let outcome = HeadGestureDebugLine.summarizeOutcome(kind: event.kind, actions: actions, mode: armer.mode)
        let targetSlot = outcome.room.flatMap { name in rooms.slots.first(where: { $0.name == name }) }
            ?? rooms.active
            ?? rooms.slots.first(where: { $0.session.isConnected })
            ?? rooms.slots.first
        guard let slot = targetSlot else { return }
        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute, .second], from: Date())
        let timeText = String(format: "%02d:%02d:%02d", comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0)
        let line = HeadGestureDebugLine.format(event: event, outcome: outcome.summary, timeText: timeText)
        slot.feed.appendLocalNotice(line)
    }

    @MainActor
    private func executeAnswerActions(_ actions: [HeadGestureAnswerArmer.Action]) {
        for action in actions {
            switch action {
            case let .log(msg):
                log(msg)
            case let .send(roomName, gesture, text, label):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部手势回答发送失败：找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                let played = HeadGestureEarcon.shared.play(gesture)
                let toneDesc: String = switch gesture {
                case .nod: "左·上扬两声"
                case .wobble: "中·平稳一声"
                case .shake: "右·下行一声"
                default: gesture.rawValue
                }
                log("播放选择提示音：gesture=\(gesture.rawValue) (\(toneDesc)) ok=\(played)")
                Task { @MainActor [weak self] in
                    let ok = await slot.quickReply.sendGesture(text, gesture: gesture.rawValue, label: label)
                    self?.log(
                        "头部手势回答发送\(ok ? "成功" : "失败")：房间=\(roomName) "
                        + "gesture=\(gesture.rawValue) label=「\(label)」"
                        + (ok ? "" : " err=\(slot.quickReply.lastError ?? "未知")")
                    )
                }
            case let .startTalking(roomName):
                guard !CCAudioSessionPolicy.shared.isSessionSuspended else {
                    log("头部控制：已挂断或休眠，忽略点头开始说话")
                    continue
                }
                guard let slot = rooms?.slots.first(where: { $0.name == roomName && $0.session.isConnected }) else {
                    log("⚠️ 头部控制：开始说话失败，房间未连接 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                CCAudioSessionPolicy.shared.reclaimIfYielded(source: "点头说话")
                slot.voiceNote.press(micAlwaysOn: slot.localMedia.isMicrophoneEnabled)
            case let .stopTalking(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部控制：结束说话失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                if slot.voiceNote.phase.isHeld {
                    slot.voiceNote.release()
                }
            case let .replay(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部手势：重播失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                let played = HeadGestureEarcon.shared.play(.circleULDR)
                log("播放选择提示音：gesture=circleULDR (画圈·回环音·重播) ok=\(played)")
                Task { @MainActor [weak self] in
                    await CCLocalReplyPlayer.shared.perform(.replay, slot: slot, fid: nil, refreshFirst: true)
                    self?.log("头部手势重播完成：房间=\(roomName) result=\(slot.playback.lastError ?? "ok")")
                }
            case let .skipAudio(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部手势：跳过音频失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                let played = HeadGestureEarcon.shared.play(.shake)
                log("播放选择提示音：gesture=shake (右·下行一声·跳过) ok=\(played)")
                Task { @MainActor [weak self] in
                    await CCLocalReplyPlayer.shared.perform(.skip, slot: slot, fid: nil, refreshFirst: true)
                    self?.log("头部手势跳过完成：房间=\(roomName) result=\(slot.playback.lastError ?? "ok")")
                }
            }
        }
    }

    @MainActor
    private func computeAudioState(inBackground: Bool) -> String {
        if let rooms {
            if rooms.slots.contains(where: { $0.isHoldingToTalk }) {
                return "按住说话"
            }
            if rooms.slots.contains(where: { $0.localMedia.isMicrophoneEnabled }) {
                return "语音常开(房间麦)"
            }
        }
        if CCBackgroundMic.shared.isRunning {
            let mode = CCExternalMic.shared.active ? "外接麦"
                : (CCHeadsetMute.shared.active ? "耳机静音模式" : "后台挂麦")
            return "语音常开(\(mode))"
        }
        return inBackground ? "普通后台" : "普通前台"
    }

    @MainActor
    private func isCurrentlyRecording() -> Bool {
        rooms?.slots.contains(where: { $0.isHoldingToTalk }) ?? false
    }

    @MainActor
    private func handleBackgroundChange(inBackground: Bool, reason: String) {
        let locked = !UIApplication.shared.isProtectedDataAvailable
        let audio = computeAudioState(inBackground: inBackground)
        let next = RuntimeContext(
            inBackground: inBackground,
            screenLocked: locked,
            audioState: audio,
            isRecording: isCurrentlyRecording()
        )
        updateContext(next, reason: reason)
    }

    @MainActor
    private func handleLockChange(locked: Bool, reason: String) {
        let inBg = UIApplication.shared.applicationState == .background
        let audio = computeAudioState(inBackground: inBg)
        let next = RuntimeContext(
            inBackground: inBg,
            screenLocked: locked,
            audioState: audio,
            isRecording: isCurrentlyRecording()
        )
        updateContext(next, reason: reason)
    }

    @MainActor
    private func refreshContext(reason: String?) {
        let inBg = UIApplication.shared.applicationState == .background
        let locked = !UIApplication.shared.isProtectedDataAvailable
        let audio = computeAudioState(inBackground: inBg)
        let next = RuntimeContext(
            inBackground: inBg,
            screenLocked: locked,
            audioState: audio,
            isRecording: isCurrentlyRecording()
        )
        let prev = readContext()
        if reason != nil || next != prev {
            updateContext(next, reason: reason ?? "音频状态变化")
        }
    }

    @MainActor
    private func updateContext(_ next: RuntimeContext, reason: String) {
        let prev = writeContext(next)
        let now = Date().timeIntervalSinceReferenceDate
        let active = motionManager.isDeviceMotionActive
        let avail = motionManager.isDeviceMotionAvailable
        log(
            "状态[\(reason)]：前后台=\(next.inBackground ? "后台" : "前台") "
            + "锁屏=\(next.screenLocked ? "是" : "否") 音频=\(next.audioState) "
            + "motionAvail=\(avail) motionActive=\(active)"
        )
        syncTelemetryWindow(prev: prev, next: next, now: now)
    }

    // ⚠️ 必须保持 nonisolated：在 @MainActor 方法里写给非主线程 OperationQueue / ObjC 回调的闭包，
    //    Swift 6 (-default-isolation=MainActor) 会隐式插 _swift_task_checkIsolatedSwift，
    //    回调落到 cc.headgesture.motion 队列时直接 dispatch_assert_queue_fail (SIGTRAP) 闪退。
    nonisolated private func syncTelemetryWindow(prev: RuntimeContext, next: RuntimeContext, now: TimeInterval) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            let wasBgOrLocked = prev.inBackground || prev.screenLocked
            let isBgOrLocked = next.inBackground || next.screenLocked

            if wasBgOrLocked, !isBgOrLocked {
                if let w = self.bgWindow {
                    let s = w.snapshot(wallNow: now)
                    self.log(
                        "回前台汇总：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                        + "时长=\(self.fmt(s.elapsedSec))s 期间样本=\(s.sampleCount) "
                        + "(\(self.fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                    )
                }
                self.bgWindow = nil
                self.heartbeatWindow = nil
            } else if !wasBgOrLocked, isBgOrLocked {
                self.bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
                self.heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
            } else if isBgOrLocked,
                      prev.audioState != next.audioState || prev.screenLocked != next.screenLocked {
                if let w = self.bgWindow {
                    let s = w.snapshot(wallNow: now)
                    self.log(
                        "后台段汇总：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                        + "时长=\(self.fmt(s.elapsedSec))s 期间样本=\(s.sampleCount) "
                        + "(\(self.fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                    )
                }
                self.bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
                self.heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
            }
        }
    }

    // MARK: - CoreMotion 订阅与处理

    /// 仅在 `motionQueue` 上调用：启动耳机 + 手机运动活动检测（走路/跑步识别）。
    /// ⚠️ 必须保持 nonisolated，避免 Swift 6 给 motionQueue 回调插 MainActor 隔离断言。
    nonisolated private func beginActivityUpdates() {
        motionQueue.addOperation { [weak self] in
            guard let self, !self.activityUpdatesStarted else { return }
            self.activityUpdatesStarted = true
            let hpAvail = self.headphoneActivityManager.isActivityAvailable
            let phoneAvail = CMMotionActivityManager.isActivityAvailable()
            self.log("启动走路检测：CMHeadphoneActivity=\(hpAvail) CMMotionActivity=\(phoneAvail)")
            if hpAvail {
                self.headphoneActivityManager.startActivityUpdates(to: self.motionQueue) { [weak self] activity, error in
                    guard let self else { return }
                    if let error {
                        self.log("⚠️ 耳机活动识别报错：\(error.localizedDescription)")
                        return
                    }
                    guard let activity else { return }
                    self.handleActivityUpdate(activity, source: .headphone)
                }
            }
            if phoneAvail {
                self.motionActivityManager.startActivityUpdates(to: self.motionQueue) { [weak self] activity in
                    guard let self, let activity else { return }
                    self.handleActivityUpdate(activity, source: .phone)
                }
            }
        }
    }

    nonisolated private func handleActivityUpdate(_ activity: CMMotionActivity, source: HeadGestureActivitySource) {
        CCMotionCaptureCore.shared.recordActivity(activity, source: source)
        // 忽略低置信度的瞬时抖动（但 stationary 且非 walking/running 时允许解除走路态）
        let isMovingOnFoot = activity.walking || activity.running
        if isMovingOnFoot && activity.confidence == .low { return }
        if !isMovingOnFoot && !activity.stationary && activity.confidence == .low { return }

        // 原地猛烈甩头（4–6 rad/s）会骗过耳机 CMHeadphoneActivityManager 上升沿误报 walking=true（12-25 10:23 实测）；
        // 统一由 classifier.setOSWalking 在手机未报走路且近期为高速水平甩头伪影时拦截。
        let accepted = classifier.setOSWalking(isMovingOnFoot, source: source)
        if !accepted {
            log("活动状态变化[耳机]：walking=\(activity.walking) running=\(activity.running) 忽略（疑似原地高速甩头伪影）")
            return
        }
        let prev = lastLoggedOSWalking
        let next: (headphone: Bool, phone: Bool) = switch source {
        case .headphone: (isMovingOnFoot, prev.phone)
        case .phone: (prev.headphone, isMovingOnFoot)
        }
        if next.headphone != prev.headphone || next.phone != prev.phone {
            lastLoggedOSWalking = next
            let confStr = activity.confidence == .high ? "高" : (activity.confidence == .medium ? "中" : "低")
            log(
                "活动状态变化[\(source.rawValue)]：walking=\(activity.walking) running=\(activity.running) "
                + "stationary=\(activity.stationary) conf=\(confStr) → 走路状态=\(classifier.currentWalkingTag())"
            )
        }
    }

    nonisolated private func beginMotionUpdates(reason: String) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            let avail = self.motionManager.isDeviceMotionAvailable
            guard avail else {
                self.log("不启动监听（\(reason)）：isDeviceMotionAvailable=false")
                return
            }
            guard !self.motionManager.isDeviceMotionActive else { return }
            self.startMotionUpdatesLocked(reason: reason)
        }
    }

    /// 仅在 `motionQueue` 上调用：实际注册 CoreMotion 回调。
    nonisolated private func startMotionUpdatesLocked(reason: String) {
        let avail = motionManager.isDeviceMotionAvailable
        guard avail else { return }
        log("开始监听耳机姿态（\(reason)）：isDeviceMotionAvailable=\(avail)")
        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, error in
            guard let self else { return }
            if let error {
                if !self.loggedErrorOnce {
                    self.loggedErrorOnce = true
                    self.log("⚠️ 运动数据回调报错：\(error.localizedDescription)")
                }
                return
            }
            guard let motion else { return }
            self.loggedErrorOnce = false
            self.handleMotion(motion)
        }
    }

    /// 低采样率（<20Hz）自愈重启：先 stop，等 CoreMotion 异步拆完（0.35s）再 start，
    /// 且重启期间忽略 stop 引发的假性 DidDisconnect，绝不在 handleConnected 里调用。
    nonisolated private func restartMotionUpdatesAfterLowRate(reason: String) {
        guard !readRestartingMotion() else { return }
        writeRestartingMotion(true)
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            if self.motionManager.isDeviceMotionActive {
                self.motionManager.stopDeviceMotionUpdates()
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                self.motionQueue.addOperation { [weak self] in
                    guard let self else { return }
                    self.writeRestartingMotion(false)
                    self.rateAudit.reset()
                    self.loggedFirstFrame = false
                    if !self.motionManager.isDeviceMotionActive {
                        self.startMotionUpdatesLocked(reason: reason)
                    }
                }
            }
        }
    }

    nonisolated private func handleConnected() {
        let avail = motionManager.isDeviceMotionAvailable
        let active = motionManager.isDeviceMotionActive
        let route = AVAudioSession.sharedInstance().currentRoute
        let outNames = route.outputs.map(\.portName).joined(separator: ",")
        log("耳机运动传感器已连接：isDeviceMotionAvailable=\(avail) active=\(active) 输出=[\(outNames)]")
        Task { @MainActor [weak self] in
            self?.updateHeadphoneConnectedOnMain(true)
        }
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.reset()
            self.rateAudit.reset()
            self.loggedFirstFrame = false
            if !self.motionManager.isDeviceMotionActive {
                self.startMotionUpdatesLocked(reason: "耳机连接")
            }
        }
    }

    nonisolated private func handleDisconnected() {
        let avail = motionManager.isDeviceMotionAvailable
        if readRestartingMotion() {
            log("耳机运动传感器断开（低采样率重启中，保留武装状态）：isDeviceMotionAvailable=\(avail)")
            return
        }
        log("耳机运动传感器已断开：isDeviceMotionAvailable=\(avail)")
        Task { @MainActor [weak self] in
            self?.updateHeadphoneConnectedOnMain(false)
        }
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.reset()
            self.rateAudit.reset()
            self.loggedFirstFrame = false
        }
    }

    nonisolated private func handleMotion(_ m: CMDeviceMotion) {
        CCMotionCaptureCore.shared.recordHeadphoneMotion(m)
        let wallNow = Date().timeIntervalSinceReferenceDate
        let ctx = readContext()
        let g = m.gravity
        let gNorm = sqrt(g.x * g.x + g.y * g.y + g.z * g.z)
        let ua = m.userAcceleration
        let verticalAccelG: Double = gNorm > 0.2
            ? -(ua.x * g.x + ua.y * g.y + ua.z * g.z) / gNorm
            : 0.0
        let sample = HeadGestureSample(
            timestamp: m.timestamp,
            pitch: m.attitude.pitch,
            yaw: m.attitude.yaw,
            roll: m.attitude.roll,
            rotX: m.rotationRate.x,
            rotY: m.rotationRate.y,
            rotZ: m.rotationRate.z,
            verticalAccelG: verticalAccelG,
            gravityX: g.x,
            gravityY: g.y,
            gravityZ: g.z
        )

        if !loggedFirstFrame {
            loggedFirstFrame = true
            Task { @MainActor [weak self] in
                self?.updateHeadphoneConnectedOnMain(true)
            }
            log(
                "首帧到达：pitch=\(fmt(sample.pitch)) yaw=\(fmt(sample.yaw)) roll=\(fmt(sample.roll)) "
                + "rot=(\(fmt(sample.rotX)),\(fmt(sample.rotY)),\(fmt(sample.rotZ))) "
                + "状态=\(ctx.audioState) 后台=\(ctx.inBackground ? "是" : "否") 锁屏=\(ctx.screenLocked ? "是" : "否")"
            )
        }

        // 每 10 秒按 CMDeviceMotion.timestamp 核对真实采样率与 dt 分布；若掉到 <20Hz 自动重启恢复 50Hz
        if let report = rateAudit.record(timestamp: sample.timestamp) {
            log(
                "采样率核对：窗口=\(fmt(report.windowSec))s 帧数=\(report.frameCount) "
                + "推算=\(String(format: "%.1f", report.hz))Hz "
                + "dt中位=\(String(format: "%.1f", report.medianDtMs))ms "
                + "dt最大=\(String(format: "%.1f", report.maxDtMs))ms"
            )
            if report.hz < 20.0, report.frameCount >= 10, wallNow - lastRateRecoveryWall >= 30.0 {
                lastRateRecoveryWall = wallNow
                log("⚠️ 采样率掉到 \(String(format: "%.1f", report.hz))Hz (<20Hz)，延迟重启耳机运动订阅以恢复 50Hz")
                rateAudit.reset()
                restartMotionUpdatesAfterLowRate(reason: "低采样率自愈")
            }
        }

        if ctx.inBackground || ctx.screenLocked {
            if bgWindow == nil {
                bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
            if heartbeatWindow == nil {
                heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
            bgWindow?.recordSample(wallNow: wallNow)
            heartbeatWindow?.recordSample(wallNow: wallNow)
            if let hb = heartbeatWindow, wallNow - hb.startWall >= config.heartbeatIntervalSec {
                let s = hb.snapshot(wallNow: wallNow)
                log(
                    "后台采样心跳：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                    + "窗口=\(fmt(s.elapsedSec))s 样本=\(s.sampleCount) "
                    + "(\(fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                )
                heartbeatWindow?.reset(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
        }

        classifier.setRecording(ctx.isRecording)
        let step = classifier.process(sample)
        for event in step.events {
            log(
                "识别到动作：type=\(event.kind.rawValue) "
                + "peak=\(fmt(event.peakRateRadPerSec))rad/s "
                + "amp=\(fmt(event.amplitudeRad))rad "
                + "duration=\(event.durationMs)ms "
                + "ratio=\(fmt(event.dominanceRatio)) "
                + "rev=\(event.reversals) "
                + "(\(event.detail)) "
                + "状态=\(ctx.audioState) 后台=\(ctx.inBackground ? "是" : "否") 锁屏=\(ctx.screenLocked ? "是" : "否")"
            )
            if event.kind == .nod || event.kind == .shake || event.kind == .wobble
                || event.kind == .circleULDR || event.kind == .circleURDL
            {
                let detectedEvent = event
                Task { @MainActor [weak self] in
                    self?.handleDetectedGestureOnMain(detectedEvent)
                }
            }
        }
        for rej in step.rejections {
            let walkSuffix = rej.reason == .walkingGait ? " 走路=\(classifier.currentWalkingTag(at: sample.timestamp))" : ""
            log(
                "被拒：候选=\(rej.candidate.rawValue) 原因=\(rej.reason.rawValue) "
                + "peak=\(fmt(rej.peakRateRadPerSec))rad/s "
                + "amp=\(fmt(rej.amplitudeRad))rad "
                + "duration=\(rej.durationMs)ms "
                + "ratio=\(fmt(rej.dominanceRatio)) "
                + "rev=\(rej.reversals)\(walkSuffix)"
            )
        }
    }

    // MARK: - 工具

    nonisolated private func readContext() -> RuntimeContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        return context
    }

    @discardableResult
    nonisolated private func writeContext(_ next: RuntimeContext) -> RuntimeContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        let prev = context
        context = next
        return prev
    }

    nonisolated private func readRestartingMotion() -> Bool {
        contextLock.lock()
        defer { contextLock.unlock() }
        return restartingMotion
    }

    nonisolated private func writeRestartingMotion(_ value: Bool) {
        contextLock.lock()
        defer { contextLock.unlock() }
        restartingMotion = value
    }

    nonisolated private func log(_ s: String) {
        CCDiagLog.log(Self.logTag, s)
    }

    nonisolated private func fmt(_ v: Double) -> String {
        String(format: "%.2f", v)
    }

    nonisolated private static func authDescription(_ status: CMAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "notDetermined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorized: "authorized"
        @unknown default: "unknown(\(status.rawValue))"
        }
    }

    nonisolated private final class DelegateProxy: NSObject, CMHeadphoneMotionManagerDelegate, @unchecked Sendable {
        private weak var owner: HeadGestureDetector?

        init(owner: HeadGestureDetector) {
            self.owner = owner
        }

        nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
            owner?.handleConnected()
        }

        nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
            owner?.handleDisconnected()
        }
    }
}

nonisolated extension HeadGestureMode {
    init(_ mode: CCVoiceMode) {
        switch mode {
        case .defaultMode: self = .defaultMode
        case .voiceAlwaysOn: self = .voiceAlwaysOn
        case .headControl: self = .headControl
        }
    }
}

#endif
