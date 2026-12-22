import Foundation

/// AirPods 点头 / 摇头识别原型配置（参数集中在一处，方便真机实测后微调）。
///
/// 初始值偏保守，优先压低正常说话轻晃和日常转头导致的误报：
/// - 参考 `github.com/samderlust/airpods_motion_flutter` 的角速度 + 往返判定思路，
///   在其默认阈值（nod 1.6 / shake 1.8 rad/s）基础上略收紧，并叠加上下限时长、最小摆幅与主轴优势比。
nonisolated struct HeadGestureConfig: Sendable, Equatable {
    /// 点头（pitch / rotationRate.x）触发角速度阈值（rad/s，约 103°/s）。
    var nodRateThreshold: Double = 1.8
    /// 摇头（yaw / rotationRate.z）触发角速度阈值（rad/s，约 126°/s）。
    var shakeRateThreshold: Double = 2.2
    /// 点头单程最小角度摆幅（rad，约 12.6°），过滤高频微抖。
    var nodMinAmplitudeRad: Double = 0.22
    /// 摇头单程最小角度摆幅（rad，约 16.0°）。
    var shakeMinAmplitudeRad: Double = 0.28
    /// 回摆阶段至少需要达到第一程最小摆幅的这个比例，确认真的「往返」而非急刹。
    var returnAmplitudeRatio: Double = 0.6
    /// 回摆收尾判据：角速度回落到阈值乘以该比例以内即认为本次往返结束。
    var settleRateRatio: Double = 0.5
    /// 主轴峰值角速度必须至少是另一轴峰值的多少倍，过滤斜向乱晃。
    var axisDominanceRatio: Double = 1.6
    /// 第一程起摆到反向确认的最短时间间隔（秒），过滤传感器毛刺。
    var minPhaseGapSec: Double = 0.08
    /// 完整一次往返动作的最短总时长（秒），过滤触碰耳机带来的瞬态冲击。
    var minGestureDurationSec: Double = 0.14
    /// 完整一次往返动作的最长总时长（秒），过滤慢低头看手机或慢转头看路况。
    var maxGestureDurationSec: Double = 0.85
    /// 识别成功后的冷却时间（秒），防止一次连点 / 连摇重复报多条。
    var cooldownSec: Double = 0.90
    /// 后台 / 锁屏采样心跳日志周期（秒）。
    var backgroundHeartbeatSec: Double = 10.0

    static let conservative = HeadGestureConfig()
}

/// 一帧耳机运动采样（与 CoreMotion 解耦，方便离线单元测试）。
nonisolated struct HeadGestureSample: Sendable, Equatable {
    let timestamp: TimeInterval
    let pitch: Double
    let yaw: Double
    let rotX: Double
    let rotY: Double
    let rotZ: Double
}

nonisolated enum HeadGestureKind: String, Sendable, Equatable {
    case nod
    case shake
}

nonisolated struct HeadGestureEvent: Sendable, Equatable {
    let kind: HeadGestureKind
    let timestamp: TimeInterval
    let peakRateRadPerSec: Double
    let durationMs: Int
    let amplitudeRad: Double
    let otherAxisPeakRate: Double
}

/// 纯逻辑点头 / 摇头往返分类器（零 CoreMotion 依赖）。
///
/// 判定流程（点头看 pitch / rotX，摇头看 yaw / rotZ）：
/// 1. `idle`：某轴角速度绝对值达到阈值且显著大于另一轴 → 进入 `firstSwing`。
/// 2. `firstSwing`：跟踪第一程峰值角速度与极限角度；在窗内出现反方向超阈值角速度且第一程摆幅达标 → 进入 `returnSwing`。
/// 3. `returnSwing`：回摆幅度达到 `minAmplitude * returnAmplitudeRatio` 且角速度回落或再次过零 →
///    校验总时长、主轴优势比与冷却期，通过则输出 `HeadGestureEvent` 并重置两轴状态机。
nonisolated struct HeadGestureClassifier: Sendable {
    let config: HeadGestureConfig

    private enum Phase: Sendable {
        case idle
        case firstSwing(
            dir: Double,
            startTime: TimeInterval,
            startAngle: Double,
            extremeAngle: Double,
            peakRate: Double,
            otherPeakRate: Double
        )
        case returnSwing(
            dir: Double,
            startTime: TimeInterval,
            extremeAngle: Double,
            returnExtremeAngle: Double,
            peakRate: Double,
            otherPeakRate: Double
        )
    }

    private var nodPhase: Phase = .idle
    private var shakePhase: Phase = .idle
    private var lastTriggerTime: TimeInterval = -.infinity

    init(config: HeadGestureConfig = .conservative) {
        self.config = config
    }

    mutating func reset() {
        nodPhase = .idle
        shakePhase = .idle
    }

    mutating func process(_ s: HeadGestureSample) -> HeadGestureEvent? {
        if let e = Self.stepAxis(
            kind: .nod,
            config: config,
            lastTriggerTime: lastTriggerTime,
            phase: &nodPhase,
            t: s.timestamp,
            angle: s.pitch,
            rate: s.rotX,
            otherRate: abs(s.rotZ),
            rateThreshold: config.nodRateThreshold,
            minAmplitude: config.nodMinAmplitudeRad
        ) {
            shakePhase = .idle
            lastTriggerTime = s.timestamp
            return e
        }
        if let e = Self.stepAxis(
            kind: .shake,
            config: config,
            lastTriggerTime: lastTriggerTime,
            phase: &shakePhase,
            t: s.timestamp,
            angle: s.yaw,
            rate: s.rotZ,
            otherRate: abs(s.rotX),
            rateThreshold: config.shakeRateThreshold,
            minAmplitude: config.shakeMinAmplitudeRad
        ) {
            nodPhase = .idle
            lastTriggerTime = s.timestamp
            return e
        }
        return nil
    }

    private static func stepAxis(
        kind: HeadGestureKind,
        config: HeadGestureConfig,
        lastTriggerTime: TimeInterval,
        phase: inout Phase,
        t: TimeInterval,
        angle: Double,
        rate: Double,
        otherRate: Double,
        rateThreshold: Double,
        minAmplitude: Double
    ) -> HeadGestureEvent? {
        let absRate = abs(rate)
        switch phase {
        case .idle:
            guard t - lastTriggerTime >= config.cooldownSec else { return nil }
            guard absRate >= rateThreshold, absRate >= otherRate * config.axisDominanceRatio else {
                return nil
            }
            let dir: Double = rate >= 0 ? 1 : -1
            phase = .firstSwing(
                dir: dir,
                startTime: t,
                startAngle: angle,
                extremeAngle: angle,
                peakRate: absRate,
                otherPeakRate: otherRate
            )
            return nil

        case let .firstSwing(dir, startTime, startAngle, extremeAngle, peakRate, otherPeakRate):
            let elapsed = t - startTime
            if elapsed < 0 || elapsed > config.maxGestureDurationSec {
                phase = .idle
                return nil
            }
            let newOther = max(otherPeakRate, otherRate)
            let newExtreme = Self.updateExtreme(dir: dir, current: extremeAngle, candidate: angle)
            let newPeak = max(peakRate, absRate)

            // 反向角速度超过阈值：进入回摆阶段
            if -dir * rate >= rateThreshold {
                let firstAmp = abs(newExtreme - startAngle)
                if elapsed >= config.minPhaseGapSec, firstAmp >= minAmplitude {
                    phase = .returnSwing(
                        dir: dir,
                        startTime: startTime,
                        extremeAngle: newExtreme,
                        returnExtremeAngle: angle,
                        peakRate: newPeak,
                        otherPeakRate: newOther
                    )
                } else {
                    // 第一程摆幅不够或太短，当成新的反向起摆重新计
                    phase = .firstSwing(
                        dir: -dir,
                        startTime: t,
                        startAngle: angle,
                        extremeAngle: angle,
                        peakRate: absRate,
                        otherPeakRate: otherRate
                    )
                }
                return nil
            }

            phase = .firstSwing(
                dir: dir,
                startTime: startTime,
                startAngle: startAngle,
                extremeAngle: newExtreme,
                peakRate: newPeak,
                otherPeakRate: newOther
            )
            return nil

        case let .returnSwing(dir, startTime, extremeAngle, returnExtremeAngle, peakRate, otherPeakRate):
            let elapsed = t - startTime
            if elapsed < 0 || elapsed > config.maxGestureDurationSec {
                phase = .idle
                return nil
            }
            let newOther = max(otherPeakRate, otherRate)
            let newReturnExtreme = Self.updateExtreme(dir: -dir, current: returnExtremeAngle, candidate: angle)
            let newPeak = max(peakRate, absRate)
            let returnAmp = abs(newReturnExtreme - extremeAngle)
            let settled = absRate <= rateThreshold * config.settleRateRatio || (dir * rate > 0)

            if returnAmp >= minAmplitude * config.returnAmplitudeRatio, settled {
                phase = .idle
                guard elapsed >= config.minGestureDurationSec else { return nil }
                guard t - lastTriggerTime >= config.cooldownSec else { return nil }
                guard newPeak >= newOther * config.axisDominanceRatio else { return nil }
                return HeadGestureEvent(
                    kind: kind,
                    timestamp: t,
                    peakRateRadPerSec: newPeak,
                    durationMs: Int((elapsed * 1000).rounded()),
                    amplitudeRad: returnAmp,
                    otherAxisPeakRate: newOther
                )
            }

            phase = .returnSwing(
                dir: dir,
                startTime: startTime,
                extremeAngle: extremeAngle,
                returnExtremeAngle: newReturnExtreme,
                peakRate: newPeak,
                otherPeakRate: newOther
            )
            return nil
        }
    }

    private static func updateExtreme(dir: Double, current: Double, candidate: Double) -> Double {
        dir > 0 ? max(current, candidate) : min(current, candidate)
    }
}

/// 后台 / 锁屏采样连续性统计窗口（纯逻辑，用于核实三种后台状态下是否持续收到 motion 数据）。
nonisolated struct HeadGestureTelemetryWindow: Sendable, Equatable {
    struct Summary: Sendable, Equatable {
        let stateLabel: String
        let locked: Bool
        let elapsedSec: Double
        let sampleCount: Int
        let hz: Double
        let maxGapMs: Int
    }

    private(set) var stateLabel: String
    private(set) var locked: Bool
    private(set) var startWall: TimeInterval
    private(set) var sampleCount: Int = 0
    private(set) var lastSampleWall: TimeInterval?
    private(set) var maxGapSec: Double = 0

    init(stateLabel: String, locked: Bool, startWall: TimeInterval) {
        self.stateLabel = stateLabel
        self.locked = locked
        self.startWall = startWall
    }

    mutating func recordSample(wallNow: TimeInterval) {
        if let prev = lastSampleWall {
            let gap = max(0, wallNow - prev)
            if gap > maxGapSec { maxGapSec = gap }
        }
        lastSampleWall = wallNow
        sampleCount += 1
    }

    func snapshot(wallNow: TimeInterval) -> Summary {
        let elapsed = max(0, wallNow - startWall)
        let hz = elapsed > 0.01 ? Double(sampleCount) / elapsed : 0
        return Summary(
            stateLabel: stateLabel,
            locked: locked,
            elapsedSec: elapsed,
            sampleCount: sampleCount,
            hz: hz,
            maxGapMs: Int((maxGapSec * 1000).rounded())
        )
    }

    mutating func reset(stateLabel: String, locked: Bool, startWall: TimeInterval) {
        self.stateLabel = stateLabel
        self.locked = locked
        self.startWall = startWall
        self.sampleCount = 0
        self.lastSampleWall = nil
        self.maxGapSec = 0
    }
}

#if os(iOS) && canImport(CoreMotion)

import AVFoundation
import CoreMotion
import UIKit

/// AirPods 点头 / 摇头识别原型（只打诊断日志 `[CCHeadGesture]`，不触发任何动作）。
///
/// 观察与落盘：
/// - 启动即记录 `isDeviceMotionAvailable`、授权状态与保守阈值参数；
/// - 只要可用就挂 `CMHeadphoneMotionManager`（连接 / 断开事件、首帧、点头/摇头事件全部写进 `CCDiagLog`）；
/// - 跟踪前台 / 后台 / 锁屏与三种音频状态（`按住说话` / `语音常开` / `普通后台`），
///   后台每 10s 打采样心跳，切换状态或回前台时打段汇总，直接以日志核实锁屏和后台能否持续收到数据。
nonisolated final class HeadGestureDetector: @unchecked Sendable {
    static let shared = HeadGestureDetector()
    static let logTag = "CCHeadGesture"

    private struct RuntimeContext: Sendable, Equatable {
        var inBackground: Bool = false
        var screenLocked: Bool = false
        var audioState: String = "普通前台"
    }

    private let config = HeadGestureConfig.conservative
    private let motionManager = CMHeadphoneMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "cc.headgesture.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()
    private let contextLock = NSLock()
    private var context = RuntimeContext()

    // ⬇︎ 以下只在 `motionQueue` 上读写。
    private var classifier: HeadGestureClassifier
    private var bgWindow: HeadGestureTelemetryWindow?
    private var heartbeatWindow: HeadGestureTelemetryWindow?
    private var loggedFirstFrame = false
    private var loggedErrorOnce = false

    // ⬇︎ 以下只在 MainActor 上读写。
    @MainActor private var started = false
    @MainActor private weak var rooms: CCRooms?
    @MainActor private var observers: [NSObjectProtocol] = []
    @MainActor private var contextTimer: Timer?
    private var delegateProxy: DelegateProxy?

    private init() {
        self.classifier = HeadGestureClassifier(config: config)
    }

    /// App 启动时调用一次（只做 iOS，幂等）。
    @MainActor
    func start(rooms: CCRooms) {
        self.rooms = rooms
        guard !started else { return }
        started = true

        let avail = motionManager.isDeviceMotionAvailable
        let auth = Self.authDescription(CMHeadphoneMotionManager.authorizationStatus())
        log(
            "启动：isDeviceMotionAvailable=\(avail) auth=\(auth) "
            + "阈值(nod>=\(fmt(config.nodRateThreshold))rad/s/\(fmt(config.nodMinAmplitudeRad))rad, "
            + "shake>=\(fmt(config.shakeRateThreshold))rad/s/\(fmt(config.shakeMinAmplitudeRad))rad, "
            + "时长=\(Int(config.minGestureDurationSec * 1000))..\(Int(config.maxGestureDurationSec * 1000))ms, "
            + "冷却=\(Int(config.cooldownSec * 1000))ms, 优势比>=\(fmt(config.axisDominanceRatio)))"
        )

        let proxy = DelegateProxy(owner: self)
        self.delegateProxy = proxy
        motionManager.delegate = proxy

        installLifecycleObservers()
        refreshContext(reason: "启动")

        if avail {
            beginMotionUpdates(reason: "启动")
        }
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

        // 每 1 秒轻扫一次音频上下文（按住说话 / 语音常开 / 普通后台），仅在变化时落日志并切段汇总。
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshContext(reason: nil)
            }
        }
        t.tolerance = 0.25
        contextTimer = t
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
    private func handleBackgroundChange(inBackground: Bool, reason: String) {
        let locked = !UIApplication.shared.isProtectedDataAvailable
        let audio = computeAudioState(inBackground: inBackground)
        let next = RuntimeContext(inBackground: inBackground, screenLocked: locked, audioState: audio)
        updateContext(next, reason: reason)
    }

    @MainActor
    private func handleLockChange(locked: Bool, reason: String) {
        let inBg = UIApplication.shared.applicationState == .background
        let audio = computeAudioState(inBackground: inBg)
        let next = RuntimeContext(inBackground: inBg, screenLocked: locked, audioState: audio)
        updateContext(next, reason: reason)
    }

    @MainActor
    private func refreshContext(reason: String?) {
        let inBg = UIApplication.shared.applicationState == .background
        let locked = !UIApplication.shared.isProtectedDataAvailable
        let audio = computeAudioState(inBackground: inBg)
        let next = RuntimeContext(inBackground: inBg, screenLocked: locked, audioState: audio)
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
                // 回到前台且解锁：总结整个后台 / 锁屏窗口内一共收到多少帧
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
                // 刚进后台或刚锁屏：开启新的采样统计窗口
                self.bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
                self.heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
            } else if isBgOrLocked,
                      prev.audioState != next.audioState || prev.screenLocked != next.screenLocked {
                // 后台 / 锁屏期间音频或锁屏状态切换：先结算上一段，再开新段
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

    nonisolated private func beginMotionUpdates(reason: String) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            let avail = self.motionManager.isDeviceMotionAvailable
            guard avail else {
                self.log("不启动监听（\(reason)）：isDeviceMotionAvailable=false")
                return
            }
            guard !self.motionManager.isDeviceMotionActive else { return }
            self.log("开始监听耳机姿态（\(reason)）：isDeviceMotionAvailable=\(avail)")
            self.motionManager.startDeviceMotionUpdates(to: self.motionQueue) { [weak self] motion, error in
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
    }

    nonisolated private func handleConnected() {
        let avail = motionManager.isDeviceMotionAvailable
        let active = motionManager.isDeviceMotionActive
        let route = AVAudioSession.sharedInstance().currentRoute
        let outNames = route.outputs.map(\.portName).joined(separator: ",")
        log("耳机运动传感器已连接：isDeviceMotionAvailable=\(avail) active=\(active) 输出=[\(outNames)]")
        motionQueue.addOperation { [weak self] in
            self?.classifier.reset()
            self?.loggedFirstFrame = false
        }
        beginMotionUpdates(reason: "耳机连接")
    }

    private func handleDisconnected() {
        let avail = motionManager.isDeviceMotionAvailable
        log("耳机运动传感器已断开：isDeviceMotionAvailable=\(avail)")
        motionQueue.addOperation { [weak self] in
            self?.classifier.reset()
            self?.loggedFirstFrame = false
        }
    }

    private func handleMotion(_ m: CMDeviceMotion) {
        let wallNow = Date().timeIntervalSinceReferenceDate
        let ctx = readContext()
        let sample = HeadGestureSample(
            timestamp: m.timestamp,
            pitch: m.attitude.pitch,
            yaw: m.attitude.yaw,
            rotX: m.rotationRate.x,
            rotY: m.rotationRate.y,
            rotZ: m.rotationRate.z
        )

        if !loggedFirstFrame {
            loggedFirstFrame = true
            log(
                "首帧到达：pitch=\(fmt(sample.pitch)) yaw=\(fmt(sample.yaw)) "
                + "rot=(\(fmt(sample.rotX)),\(fmt(sample.rotY)),\(fmt(sample.rotZ))) "
                + "状态=\(ctx.audioState) 后台=\(ctx.inBackground ? "是" : "否") 锁屏=\(ctx.screenLocked ? "是" : "否")"
            )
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
            if let hb = heartbeatWindow, wallNow - hb.startWall >= config.backgroundHeartbeatSec {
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

        if let event = classifier.process(sample) {
            log(
                "识别到动作：type=\(event.kind.rawValue) "
                + "peak=\(fmt(event.peakRateRadPerSec))rad/s "
                + "duration=\(event.durationMs)ms "
                + "amp=\(fmt(event.amplitudeRad))rad "
                + "otherPeak=\(fmt(event.otherAxisPeakRate))rad/s "
                + "状态=\(ctx.audioState) 后台=\(ctx.inBackground ? "是" : "否") 锁屏=\(ctx.screenLocked ? "是" : "否")"
            )
        }
    }

    // MARK: - 工具

    private func readContext() -> RuntimeContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        return context
    }

    @discardableResult
    private func writeContext(_ next: RuntimeContext) -> RuntimeContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        let prev = context
        context = next
        return prev
    }

    private func log(_ s: String) {
        CCDiagLog.log(Self.logTag, s)
    }

    private func fmt(_ v: Double) -> String {
        String(format: "%.2f", v)
    }

    private static func authDescription(_ status: CMAuthorizationStatus) -> String {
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

#endif
