#if os(iOS)

import AVFoundation
import AVKit
import ExternalAccessory
import Foundation
import GameController
import LiveKit
import MediaPlayer
import Observation
import SwiftUI
import UIKit

/// 外设输入事件日志 —— 观察那一半（只做 iPhone / iPad；Mac 不做，Chris 12-22 10:44「Mac 有自己的方式」）。
/// 行格式、键码名、隐私规则都在 `CCInputLogRules`（离线测过）。**只看不动**：不消费任何按键、不改任何现有行为。
///
/// ## 为什么（Chris 12-22）
///
/// 腾讯 WorkBuddy 桌面小键盘（旋钮 ＋ 麦克风 / 对勾 / 叉三个键 ＋ 内置麦）经 USB-C 无线接收器插 iPhone。
/// 推断接收器同时是 USB 音频输入和 HID（键盘码和 / 或 Consumer Control 媒体键，旋钮可能是音量加减或滚轮），
/// **全没确认**。这里把每一路可能的输入都记一行进 `CCDiagLog`（标签 `CCInput`），诊断页「外设输入」实时看最近 30 条。
///
/// ## 观察点
///
/// | 路 | 怎么接 | 前台 / 后台 |
/// |---|---|---|
/// | HID 键盘（GameController） | `GCKeyboardDidConnect` → `keyboardInput.keyChangedHandler`，记 GCKeyCode 原始值＋名、↓↑ | 前台（推断：GameController 默认不投后台事件，`shouldMonitorBackgroundEvents` 文档是这么写手柄的） |
/// | HID 键盘（UIKit，对照） | 每个窗口挂一个**永不参与**的手势识别器，在 delegate 的 `shouldReceive(event)` 里看 `UIPressesEvent`、返回 false | 前台；能不能看到所有按键是推断，没真机验过 |
/// | 鼠标滚轮 / 按钮 | `GCMouseDidConnect` → scroll / 按钮 handler（滚轮 0.3 秒攒一行） | 前台（推断） |
/// | 手柄类 | `GCControllerDidConnect` → `physicalInputProfile` 的按钮变化 | 前台（推断） |
/// | 媒体键 / 耳机遥控 | `CCNowPlaying` 每个 `MPRemoteCommand` 处理器进门先调 `remote(...)` | 只有我们是 Now Playing app 时才收得到（文档）；锁屏 / 后台能收 |
/// | 系统音量 | KVO `AVAudioSession.outputVolume` | 会话激活时（文档）；后台常驻会话在就能收（推断） |
/// | 音频路由 | `routeChangeNotification`：入 / 出 / 全部可选输入的 portType、名字、uid、声道数 | 前后台都收 |
/// | 配件 | `EAAccessoryManager.connectedAccessories` | 只列 MFi 配件（文档）；普通 USB HID 多半是空的（推断） |
@MainActor
@Observable
final class CCInputProbe {
    static let shared = CCInputProbe()
    private init() {}

    /// 诊断页读：最近 30 条，新的在前，带本地时间。
    private(set) var recent = CCInputLogRules.Recent()
    /// 诊断页读：此刻接着的键盘 / 鼠标 / 手柄 / 配件一句话。
    private(set) var devices = "（还没列过）"
    /// 诊断页读：当前输入路由一句话（方便核对 DJI USB-C / 转接头路由）。
    private(set) var currentInputSummary = "（未读取）"
    /// 诊断页读 / 设：`AVCaptureEventInteraction` 探针模式（默认只在接了外接 USB/线路麦时启用，平时不碰机身音量键）。
    var captureEventMode: CCInputLogRules.CaptureEventMode = .autoExternal {
        didSet {
            guard captureEventMode != oldValue else { return }
            syncCaptureEventInteractions(reason: "诊断页切换→\(captureEventMode.rawValue)")
        }
    }
    /// 诊断页读：`AVCaptureEventInteraction` 此刻是否启用。
    private(set) var captureEventActive = false
    /// 诊断页读 / 设：配套 `AVCaptureSession` 实验模式（默认无 Session，绝不自动申请相机权限）。
    var captureSessionMode: CCInputLogRules.CaptureSessionMode = .none {
        didSet {
            guard captureSessionMode != oldValue else { return }
            applyCaptureSessionMode(captureSessionMode)
        }
    }
    /// 诊断页读：当前 `AVCaptureSession` 探针状态文案。
    private(set) var captureSessionStatus = "未启动"
    /// 诊断页读：当前已挂载 `AVCaptureEventInteraction` 的视图链摘要。
    private(set) var captureTargetsSummary = "未挂载"
    /// 诊断页读：当前系统音量（便于一眼看出是否顶格到 1.000）。
    private(set) var currentVolume: Float = AVAudioSession.sharedInstance().outputVolume
    /// 诊断页读 / 设：当前测试标签（非「无」时每条 `[CCInput]` 事件行都会带上 `[标签=…]`）。
    var probeTag: CCInputLogRules.ProbeTag = .none {
        didSet {
            guard probeTag != oldValue else { return }
            Self.setSharedTag(probeTag)
            recordRaw("测试标签 → \(probeTag.rawValue)")
        }
    }

    @ObservationIgnored private var started = false
    @ObservationIgnored private weak var rooms: CCRooms?
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var volumeKVO: NSKeyValueObservation?
    @ObservationIgnored private var scroll = CCInputLogRules.ScrollBatch()
    @ObservationIgnored private var tappedWindows: [ObjectIdentifier: WeakWindow] = [:]
    @ObservationIgnored private var captureTargets: [ObjectIdentifier: WeakCaptureTarget] = [:]
    @ObservationIgnored private var isLocked = false
    @ObservationIgnored private var lastVolumeUptime: TimeInterval?
    private let pressTap = PressTap()
    @ObservationIgnored private let captureSessionProbe = CaptureSessionProbe()

    private struct WeakWindow {
        weak var window: UIWindow?
    }

    private struct WeakCaptureTarget {
        weak var view: UIView?
        let label: String
        var interaction: AnyObject
    }

    /// 跨线程可读的当前测试标签镜像（供 nonisolated 的 GCKeyboard / GCMouse / GCController 回调使用）。
    nonisolated(unsafe) private static let tagLock = NSLock()
    nonisolated(unsafe) private static var sharedTag: CCInputLogRules.ProbeTag = .none

    nonisolated private static func setSharedTag(_ t: CCInputLogRules.ProbeTag) {
        tagLock.withLock { sharedTag = t }
    }

    nonisolated private static func currentSharedTag() -> CCInputLogRules.ProbeTag {
        tagLock.withLock { sharedTag }
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    // MARK: - 记一行

    /// 落盘（任何线程都能调），自动带上当前测试标签。界面那份要回主线程，调用方自己 `push`。
    nonisolated static func persist(_ line: String) {
        let tagged = CCInputLogRules.withProbeTag(line, tag: currentSharedTag())
        CCDiagLog.shared.write(CCInputLogRules.tag, tagged)
    }

    /// 落盘 ＋ 进诊断页（自动带上当前测试标签）。主线程。
    func record(_ line: String) {
        let tagged = CCInputLogRules.withProbeTag(line, tag: probeTag)
        CCDiagLog.shared.write(CCInputLogRules.tag, tagged)
        push(tagged)
    }

    /// 落盘 ＋ 进诊断页（不额外加标签，用于标签切换本身）。
    private func recordRaw(_ line: String) {
        CCDiagLog.shared.write(CCInputLogRules.tag, line)
        push(line)
    }

    /// 只进诊断页（已经在别的线程落过盘了）。
    func push(_ line: String) {
        recent.push("\(Self.clock.string(from: Date())) \(line)")
    }

    // MARK: - 启动

    /// `VoiceAgentApp.init` 里调（音频会话接管之后）。幂等。
    func start(rooms: CCRooms? = nil) {
        if let rooms { self.rooms = rooms }
        guard !started else { return }
        started = true
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (Notification) -> Void) {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { note in
                // `queue: .main` 投递 ⇒ 就在主线程上；Notification 不是 Sendable，不标这一句 Swift 6 报
                // 「sending 'note' risks causing data races」（docker 里复现过）。
                nonisolated(unsafe) let n = note
                MainActor.assumeIsolated { body(n) }
            })
        }

        // GameController：键盘 / 鼠标 / 手柄插拔。已经连着的先挂一遍。
        on(.GCKeyboardDidConnect) { [weak self] n in
            guard let kb = n.object as? GCKeyboard else { return }
            self?.record("GC键盘 连上 \(Self.describe(kb))")
            self?.wire(kb)
            self?.listDevices("GC键盘连上")
        }
        on(.GCKeyboardDidDisconnect) { [weak self] n in
            let kb = n.object as? GCKeyboard
            self?.record("GC键盘 断开 \(kb.map { Self.describe($0) } ?? "?")")
            self?.listDevices("GC键盘断开")
        }
        on(.GCMouseDidConnect) { [weak self] n in
            guard let m = n.object as? GCMouse else { return }
            self?.record("GC鼠标 连上 \(Self.describe(m))")
            self?.wire(m)
            self?.listDevices("GC鼠标连上")
        }
        on(.GCMouseDidDisconnect) { [weak self] n in
            let m = n.object as? GCMouse
            self?.record("GC鼠标 断开 \(m.map { Self.describe($0) } ?? "?")")
            self?.listDevices("GC鼠标断开")
        }
        on(.GCControllerDidConnect) { [weak self] n in
            guard let c = n.object as? GCController else { return }
            self?.record("GC手柄 连上 \(Self.describe(c))")
            self?.wire(c)
            self?.listDevices("GC手柄连上")
        }
        on(.GCControllerDidDisconnect) { [weak self] n in
            let c = n.object as? GCController
            self?.record("GC手柄 断开 \(c.map { Self.describe($0) } ?? "?")")
            self?.listDevices("GC手柄断开")
        }
        if let kb = GCKeyboard.coalesced { wire(kb) }
        for m in GCMouse.mice() { wire(m) }
        for c in GCController.controllers() { wire(c) }

        // 配件（只列得到 MFi 的）。
        EAAccessoryManager.shared().registerForLocalNotifications()
        on(.EAAccessoryDidConnect) { [weak self] _ in self?.listDevices("配件连上") }
        on(.EAAccessoryDidDisconnect) { [weak self] _ in self?.listDevices("配件断开") }

        // 音频路由：入 / 出 / 全部可选输入，全量。`CCAudioSessionPolicy` 那条路由日志只记 portType，这里补全。
        on(AVAudioSession.routeChangeNotification) { [weak self] n in
            let raw = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).map { Int($0) } ?? -1
            let why = CCInputLogRules.routeReason(raw)
            self?.logRoute(why)
            self?.syncCaptureEventInteractions(reason: "路由 \(why)")
            if raw == 1 || raw == 2 { self?.listDevices("路由 \(why)") }
        }

        // 前后台 / 锁屏状态跟踪，方便对照三种状态下的事件。
        on(UIApplication.didBecomeActiveNotification) { [weak self] _ in
            self?.record("应用状态 → 前台（didBecomeActive，锁屏=\(self?.isLocked == true ? "是" : "否")）")
            self?.refreshCaptureTargets(reason: "回前台")
        }
        on(UIApplication.didEnterBackgroundNotification) { [weak self] _ in
            self?.record("应用状态 → 后台（didEnterBackground，锁屏=\(self?.isLocked == true ? "是" : "否")）")
        }
        on(UIApplication.protectedDataWillBecomeUnavailableNotification) { [weak self] _ in
            self?.isLocked = true
            self?.record("应用状态 → 锁屏（protectedDataWillBecomeUnavailable）")
        }
        on(UIApplication.protectedDataDidBecomeAvailableNotification) { [weak self] _ in
            self?.isLocked = false
            self?.record("应用状态 → 解锁（protectedDataDidBecomeAvailable）")
        }

        // 系统音量。
        volumeKVO = Self.observeVolume()

        // UIKit 按键对照 ＋ AVCaptureEventInteraction（iOS 17.2+）：每个变成 key 的窗口挂一次。
        on(UIWindow.didBecomeKeyNotification) { [weak self] n in
            if let w = n.object as? UIWindow { self?.tap(w) }
        }
        on(UIScene.didActivateNotification) { [weak self] n in
            (n.object as? UIWindowScene)?.windows.forEach { self?.tap($0) }
        }
        // 起点快照挪到下一轮主循环：`start` 在 `App.init` 里调，那时 `UIApplication.shared` 未必已经建好。
        Task { [weak self] in
            guard let self else { return }
            isLocked = !UIApplication.shared.isProtectedDataAvailable
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.windows.forEach(tap)
            }
            syncCaptureEventInteractions(reason: "启动")
            record("观察开始 会话=\(sessionSummary())")
            logRoute("启动")
            listDevices("启动")
        }
    }

    // MARK: - GameController

    private static func describe(_ d: any GCDevice) -> String {
        "名=\(d.vendorName ?? "?") 类别=\(d.productCategory)"
    }

    private func wire(_ kb: GCKeyboard) {
        kb.keyboardInput?.keyChangedHandler = Self.keyHandler(device: kb.vendorName ?? kb.productCategory)
    }

    /// ⚠️ 在 nonisolated 函数里造闭包：handler 由 GameController 在 `handlerQueue` 上调，
    /// 写在 MainActor 方法里 Swift 6 会把闭包推断成 MainActor 隔离 —— 万一不在主线程调就是运行时崩（同 `CCNowPlaying.makeArtwork`）。
    /// 落盘在调用那一刻（时间准、顺序准），界面那份再跳回主线程。**只记录、不消费**（GC handler 本来也不吞 UIKit 事件）。
    nonisolated private static func keyHandler(device: String) -> GCKeyboardValueChangedHandler {
        { _, _, keyCode, pressed in
            let line = CCInputLogRules.gcKey(usage: Int(keyCode.rawValue), pressed: pressed, device: device)
            let tagged = CCInputLogRules.withProbeTag(line, tag: currentSharedTag())
            CCDiagLog.shared.write(CCInputLogRules.tag, tagged)
            Task { @MainActor in CCInputProbe.shared.push(tagged) }
        }
    }

    private func wire(_ m: GCMouse) {
        guard let input = m.mouseInput else { return }
        input.scroll.valueChangedHandler = Self.scrollHandler()
        var buttons: [(String, GCControllerButtonInput)] = [("左键", input.leftButton)]
        if let b = input.rightButton { buttons.append(("右键", b)) }
        if let b = input.middleButton { buttons.append(("中键", b)) }
        for (i, b) in (input.auxiliaryButtons ?? []).enumerated() { buttons.append(("辅助键\(i + 1)", b)) }
        for (name, b) in buttons {
            b.pressedChangedHandler = Self.buttonHandler(prefix: "GC鼠标 \(name)")
        }
    }

    nonisolated private static func scrollHandler() -> GCControllerDirectionPadValueChangedHandler {
        { _, x, y in
            let dx = Double(x), dy = Double(y)
            Task { @MainActor in CCInputProbe.shared.addScroll(x: dx, y: dy) }
        }
    }

    nonisolated private static func buttonHandler(prefix: String) -> GCControllerButtonValueChangedHandler {
        { _, _, pressed in
            let line = "\(prefix) \(pressed ? "↓" : "↑")"
            let tagged = CCInputLogRules.withProbeTag(line, tag: currentSharedTag())
            CCDiagLog.shared.write(CCInputLogRules.tag, tagged)
            Task { @MainActor in CCInputProbe.shared.push(tagged) }
        }
    }

    private func addScroll(x: Double, y: Double) {
        guard scroll.add(x: x, y: y) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, let line = scroll.flush() else { return }
            record(line)
        }
    }

    private func wire(_ c: GCController) {
        c.physicalInputProfile.valueDidChangeHandler = Self.profileHandler(device: c.vendorName ?? c.productCategory)
    }

    /// 手柄类设备：只记按钮的按下 / 抬起（摇杆、扳机这种连续量不记，会刷屏）。
    nonisolated private static func profileHandler(device: String) -> (GCPhysicalInputProfile, GCControllerElement) -> Void {
        { _, element in
            guard let b = element as? GCControllerButtonInput else { return }
            let name = b.localizedName ?? b.aliases.sorted().first ?? "?"
            let line = "GC手柄 \(name) \(b.isPressed ? "↓" : "↑") 设备=\(device)"
            let tagged = CCInputLogRules.withProbeTag(line, tag: currentSharedTag())
            CCDiagLog.shared.write(CCInputLogRules.tag, tagged)
            Task { @MainActor in CCInputProbe.shared.push(tagged) }
        }
    }

    /// 此刻接着什么：GC 键盘 / 鼠标 / 手柄 ＋ MFi 配件，一行。
    private func listDevices(_ why: String) {
        let kb = GCKeyboard.coalesced.map { Self.describe($0) } ?? "无"
        let mice = GCMouse.mice().map { Self.describe($0) }
        let pads = GCController.controllers().map { Self.describe($0) }
        let acc = EAAccessoryManager.shared().connectedAccessories.map {
            "\($0.manufacturer) \($0.name) 型号=\($0.modelNumber) 协议=\($0.protocolStrings.joined(separator: ","))"
        }
        func list(_ a: [String]) -> String { a.isEmpty ? "无" : a.joined(separator: " | ") }
        let s = "键盘=[\(kb)] 鼠标=[\(list(mice))] 手柄=[\(list(pads))] 配件=[\(list(acc))]"
        devices = s
        record("设备列表（\(why)）\(s)")
    }

    // MARK: - 应用状态

    func currentAppState() -> CCInputLogRules.AppState {
        CCInputLogRules.appState(
            isLocked: isLocked || !UIApplication.shared.isProtectedDataAvailable,
            rawState: UIApplication.shared.applicationState.rawValue
        )
    }

    // MARK: - UIKit 按键（对照）＋ AVCaptureEventInteraction（iOS 17.2+）

    private func tap(_ w: UIWindow) {
        let id = ObjectIdentifier(w)
        tappedWindows = tappedWindows.filter { $0.value.window != nil }
        if tappedWindows[id] == nil {
            tappedWindows[id] = WeakWindow(window: w)
            let g = UIGestureRecognizer(target: nil, action: nil)
            g.cancelsTouchesInView = false
            g.delaysTouchesBegan = false
            g.delaysTouchesEnded = false
            g.delegate = pressTap
            w.addGestureRecognizer(g)
            record("UIKit按键 观察挂到窗口 \(type(of: w))")
        }
        refreshCaptureTargets(reason: "窗口 \(type(of: w))")
    }

    /// 供诊断页 sheet 内的锚点视图调用：把 `AVCaptureEventInteraction` 挂到当前可见的 sheet 视图及全部 presentedViewController 链。
    func attachSheetAnchor(_ view: UIView, reason: String) {
        attachCaptureInteraction(to: view, label: "DiagSheetAnchor", reason: reason)
        refreshCaptureTargets(reason: reason)
    }

    /// 遍历全部普通窗口的 `rootViewController` → `presentedViewController` 链，确保最前面可见的视图（含 sheet）都挂有 `AVCaptureEventInteraction`。
    func refreshCaptureTargets(reason: String) {
        captureTargets = captureTargets.filter { $0.value.view != nil }
        var added: [String] = []
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in scene.windows where w.windowLevel == .normal {
                var vc = w.rootViewController
                var depth = 0
                while let cur = vc {
                    if let v = cur.view {
                        let lbl = "\(Self.shortTypeName(cur))#\(depth)"
                        if attachCaptureInteraction(to: v, label: lbl, reason: nil) {
                            added.append("\(lbl)(\(Self.viewGeom(v)))")
                        }
                    }
                    vc = cur.presentedViewController
                    depth += 1
                }
            }
        }
        if #available(iOS 17.2, *) {
            for entry in captureTargets.values {
                if let interaction = entry.interaction as? AVCaptureEventInteraction {
                    interaction.isEnabled = captureEventActive
                }
            }
        }
        let allSummary = captureTargets.values
            .compactMap { entry -> String? in
                guard let v = entry.view else { return nil }
                return "\(entry.label)(\(Self.viewGeom(v)))"
            }
            .sorted()
        let newSummary = allSummary.isEmpty ? "无" : allSummary.joined(separator: " | ")
        if newSummary != captureTargetsSummary {
            captureTargetsSummary = newSummary
        }
        if !added.isEmpty {
            record("快门探针挂载（\(reason)）新增=[\(added.joined(separator: ", "))] 全部=[\(captureTargetsSummary)] 启用=\(captureEventActive ? "是" : "否")")
        }
    }

    @discardableResult
    private func attachCaptureInteraction(to view: UIView, label: String, reason: String?) -> Bool {
        let id = ObjectIdentifier(view)
        guard captureTargets[id] == nil else { return false }
        guard #available(iOS 17.2, *) else { return false }
        let interaction = Self.makeCaptureInteraction(sourceLabel: label)
        interaction.isEnabled = captureEventActive
        view.addInteraction(interaction)
        captureTargets[id] = WeakCaptureTarget(view: view, label: label, interaction: interaction)
        if let reason {
            record("快门探针挂载（\(reason)）视图=\(label)(\(Self.shortTypeName(view)) \(Self.viewGeom(view))) 启用=\(captureEventActive ? "是" : "否")")
        }
        return true
    }

    private static func shortTypeName(_ obj: AnyObject) -> String {
        let full = String(describing: type(of: obj))
        if let lt = full.firstIndex(of: "<") {
            return String(full[..<lt])
        }
        return full
    }

    private static func viewGeom(_ v: UIView) -> String {
        let w = Int(v.bounds.width.rounded())
        let h = Int(v.bounds.height.rounded())
        return "\(w)x\(h),inWin=\(v.window != nil ? "是" : "否")"
    }

    /// ⚠️ 闭包在 nonisolated 函数里构造，避免 Swift 6 默认 MainActor 隔离插入 `dispatch_assert_queue` 陷阱。
    /// 只提取原始 phase（及 iOS 26+ shouldPlaySound）后切回 MainActor 落盘，不修改任何行为。
    @available(iOS 17.2, *)
    nonisolated private static func makeCaptureHandler(button: String) -> (AVCaptureEvent) -> Void {
        { event in
            let phaseRaw = Int(event.phase.rawValue)
            let shouldPlay: Bool?
            if #available(iOS 26.0, *) {
                shouldPlay = event.shouldPlaySound
            } else {
                shouldPlay = nil
            }
            Task { @MainActor in
                CCInputProbe.shared.recordCaptureEvent(button: button, phaseRaw: phaseRaw, shouldPlaySound: shouldPlay)
            }
        }
    }

    @available(iOS 17.2, *)
    private static func makeCaptureInteraction(sourceLabel: String) -> AVCaptureEventInteraction {
        AVCaptureEventInteraction(
            primary: makeCaptureHandler(button: "primary(Vol+)[\(sourceLabel)]"),
            secondary: makeCaptureHandler(button: "secondary(Vol-)[\(sourceLabel)]")
        )
    }

    private func syncCaptureEventInteractions(reason: String) {
        let s = AVAudioSession.sharedInstance()
        let inPorts = Self.ports(s.currentRoute.inputs)
        let availPorts = Self.ports(s.availableInputs)
        let allInputs = inPorts + availPorts
        let extPresent = CCInputLogRules.hasExternalInput(allInputs)
        let djiPresent = CCInputLogRules.hasDJIInput(allInputs)
        currentInputSummary = CCInputLogRules.portList(inPorts)
        currentVolume = s.outputVolume
        let want = CCInputLogRules.shouldEnableCaptureEvent(mode: captureEventMode, externalInputPresent: extPresent)
        let changed = want != captureEventActive
        captureEventActive = want
        tappedWindows = tappedWindows.filter { $0.value.window != nil }
        refreshCaptureTargets(reason: reason)
        if changed || reason.hasPrefix("启动") || reason.hasPrefix("诊断页") {
            record("快门探针（\(reason)）模式=\(captureEventMode.rawValue) 启用=\(want ? "是" : "否") 外接输入=\(extPresent ? "是" : "否") DJI=\(djiPresent ? "是" : "否") 窗口数=\(tappedWindows.count) 挂载=[\(captureTargetsSummary)]")
        }
    }

    private func recordCaptureEvent(button: String, phaseRaw: Int, shouldPlaySound: Bool?) {
        let s = AVAudioSession.sharedInstance()
        let inDesc = CCInputLogRules.portList(Self.ports(s.currentRoute.inputs))
        let line = CCInputLogRules.captureEvent(
            button: button,
            phase: phaseRaw,
            appState: currentAppState(),
            inputRoute: inDesc,
            outputVolume: s.outputVolume,
            shouldPlaySound: shouldPlaySound
        )
        record(line)
    }

    private func applyCaptureSessionMode(_ mode: CCInputLogRules.CaptureSessionMode) {
        captureSessionStatus = "切换中…"
        captureSessionProbe.setMode(mode)
    }

    fileprivate func captureSessionUpdated(mode: CCInputLogRules.CaptureSessionMode, result: String) {
        captureSessionStatus = result
        record(CCInputLogRules.captureSessionStatus(mode: mode, result: result))
        refreshCaptureTargets(reason: "Session→\(mode.rawValue)")
    }

    /// 独立的 `AVCaptureSession` 探针执行器（全 nonisolated，跑在专用串行队列，绝不阻塞主线程、不触碰 `AVAudioSession`）。
    nonisolated final class CaptureSessionProbe: @unchecked Sendable {
        private let queue = DispatchQueue(label: "cc.captureprobe", qos: .userInitiated)
        private var session: AVCaptureSession?
        private var generation: UInt64 = 0

        func setMode(_ mode: CCInputLogRules.CaptureSessionMode) {
            queue.async { [weak self] in
                guard let self else { return }
                self.generation &+= 1
                let gen = self.generation
                self.stopCurrent()
                switch mode {
                case .none:
                    self.report(mode: mode, result: "已停止")
                case .empty:
                    self.startSession(mode: mode, configure: { _ in "空Session" })
                case .audioOnly:
                    self.startSession(mode: mode, configure: { s in
                        guard let dev = AVCaptureDevice.default(for: .audio) else {
                            return "失败:无音频采集设备"
                        }
                        let input = try AVCaptureDeviceInput(device: dev)
                        guard s.canAddInput(input) else { return "失败:canAddInput(audio)=false" }
                        s.addInput(input)
                        let out = AVCaptureAudioDataOutput()
                        if s.canAddOutput(out) { s.addOutput(out) }
                        return "仅音频Session(不动相机权限)"
                    })
                case .camera:
                    let status = AVCaptureDevice.authorizationStatus(for: .video)
                    switch status {
                    case .authorized:
                        self.startCameraSession(mode: mode)
                    case .notDetermined:
                        self.report(mode: mode, result: "正在申请相机权限…")
                        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                            guard let self else { return }
                            self.queue.async {
                                guard self.generation == gen else { return }
                                if granted {
                                    self.startCameraSession(mode: mode)
                                } else {
                                    self.report(mode: mode, result: "相机权限被拒绝")
                                }
                            }
                        }
                    default:
                        self.report(mode: mode, result: "相机权限未授予(status=\(status.rawValue))")
                    }
                }
            }
        }

        private func stopCurrent() {
            if let s = session {
                if s.isRunning { s.stopRunning() }
                session = nil
            }
        }

        private func startCameraSession(mode: CCInputLogRules.CaptureSessionMode) {
            startSession(mode: mode, configure: { s in
                if s.canSetSessionPreset(.low) { s.sessionPreset = .low }
                guard let dev = AVCaptureDevice.default(for: .video) else {
                    return "失败:无相机设备"
                }
                let input = try AVCaptureDeviceInput(device: dev)
                guard s.canAddInput(input) else { return "失败:canAddInput(video)=false" }
                s.addInput(input)
                let out = AVCaptureVideoDataOutput()
                if s.canAddOutput(out) { s.addOutput(out) }
                return "相机Session(\(dev.localizedName))"
            })
        }

        private func startSession(
            mode: CCInputLogRules.CaptureSessionMode,
            configure: (AVCaptureSession) throws -> String
        ) {
            let s = AVCaptureSession()
            s.automaticallyConfiguresApplicationAudioSession = false
            do {
                s.beginConfiguration()
                let desc = try configure(s)
                s.commitConfiguration()
                if desc.hasPrefix("失败:") {
                    report(mode: mode, result: desc)
                    return
                }
                s.startRunning()
                session = s
                report(mode: mode, result: "\(desc) running=\(s.isRunning) autoAudio=\(s.automaticallyConfiguresApplicationAudioSession)")
            } catch {
                s.commitConfiguration()
                report(mode: mode, result: "异常:\(error.localizedDescription)")
            }
        }

        private func report(mode: CCInputLogRules.CaptureSessionMode, result: String) {
            Task { @MainActor in
                CCInputProbe.shared.captureSessionUpdated(mode: mode, result: result)
            }
        }
    }

    /// 手势识别器的 delegate：每个事件到识别器之前问一次 —— 在这里看一眼 `UIPressesEvent` 就返回 false，
    /// 识别器**永远收不到任何事件**，也就永远不会识别、不会取消 / 推迟别人的触摸或按键。
    private final class PressTap: NSObject, UIGestureRecognizerDelegate {
        /// 同一个 press 的同一个相位可能被问不止一次（多个窗口 / 多次问），去重。
        private var seen: [String] = []

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
            guard let pe = event as? UIPressesEvent else { return false }
            let state = CCInputProbe.shared.currentAppState()
            for p in pe.allPresses where p.phase != .stationary {
                let k = "\(p.timestamp)-\(ObjectIdentifier(p).hashValue)-\(p.phase.rawValue)"
                guard !seen.contains(k) else { continue }
                seen.append(k)
                if seen.count > 32 { seen.removeFirst(seen.count - 32) }
                let line = CCInputLogRules.uiPress(phase: p.phase.rawValue, type: p.type.rawValue,
                                                   usage: p.key.map { $0.keyCode.rawValue },
                                                   modifiers: p.key.map { $0.modifierFlags.rawValue } ?? 0,
                                                   chars: p.key?.characters,
                                                   appState: state)
                CCInputProbe.shared.record(line)
            }
            return false
        }
    }

    // MARK: - 媒体键 / 耳机遥控

    /// `CCNowPlaying` 每个 `MPRemoteCommand` 处理器进门先调。`handled` ＝ 原来就有处理（行为照旧）。
    func remote(_ name: String, handled: Bool, detail: String = "") {
        record(CCInputLogRules.remote(name: name, handled: handled, detail: detail, session: sessionSummary()))
    }

    /// 此刻的音频会话一句话：类别 / 模式 / 混音 / 独占 / 交还 / 闲置休眠 / 卡片 / 推断能不能当 Now Playing。
    /// 系统没有公开 API 问「我是不是当前 Now Playing app」，最后那一格是推断（`CCInputLogRules.nowPlayingLikely`）。
    func sessionSummary() -> String {
        let s = AVAudioSession.sharedInstance()
        let p = CCAudioSessionPolicy.shared
        let mix = s.categoryOptions.contains(.mixWithOthers)
        let cat = s.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
        let mode = s.mode.rawValue.replacingOccurrences(of: "AVAudioSessionMode", with: "")
        let likely = CCInputLogRules.nowPlayingLikely(released: p.isReleased, idleSuspended: p.idleSuspended, mixWithOthers: mix)
        let card = MPNowPlayingInfoCenter.default().nowPlayingInfo != nil
        return "\(cat)/\(mode) 混音=\(mix ? "是" : "否") 模式=\(p.voiceMode.label) 生效常开=\(p.isExclusiveActive ? "开" : "关") 生效头控=\(p.isHeadControlActive ? "开" : "关") 手势(\(p.gestureTogglesSummary)) 已交还=\(p.isReleased ? "是" : "否")"
            + " 闲置休眠=\(p.idleSuspended ? "是" : "否") 别人在放=\(s.isOtherAudioPlaying ? "是" : "否")"
            + " 卡片=\(card ? "挂着" : "没挂") 推断NowPlaying=\(likely ? "是" : "否")"
            + " 状态=\(currentAppState().rawValue) 入=[\(CCInputLogRules.portList(Self.ports(s.currentRoute.inputs)))]"
    }

    // MARK: - 音量

    /// KVO 的回调不保证在主线程 —— 在 nonisolated 函数里造（理由同 `keyHandler`）。
    /// 顺带抓取此刻输入/出声路由与会话类别，再回主线程补齐前后台/锁屏状态、外接麦状态、远端 `RemoteAudioTrack.volume` 与 voice processing 状态后落盘。
    nonisolated private static func observeVolume() -> NSKeyValueObservation {
        AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .old, .new]) { session, change in
            let old = change.oldValue
            let new = change.newValue ?? session.outputVolume
            let ins = session.currentRoute.inputs.map {
                let t = $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "")
                return "\(t)「\($0.portName)」uid=\($0.uid)"
            }.joined(separator: "|")
            let inDesc = ins.isEmpty ? "无" : ins
            let outs = session.currentRoute.outputs.map {
                let t = $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "")
                return "\(t)「\($0.portName)」uid=\($0.uid)"
            }.joined(separator: "|")
            let outDesc = outs.isEmpty ? "无" : outs
            let cat = session.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
            let mode = session.mode.rawValue.replacingOccurrences(of: "AVAudioSessionMode", with: "")
            let catDesc = "\(cat)/\(mode)"
            let uptime = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in
                CCInputProbe.shared.recordVolume(old: old, new: new, uptime: uptime, inputRoute: inDesc, outputRoute: outDesc, category: catDesc)
            }
        }
    }

    private func recordVolume(old: Float?, new: Float, uptime: TimeInterval, inputRoute: String, outputRoute: String, category: String) {
        currentVolume = new
        let deltaMs: Int?
        if old != nil, let prev = lastVolumeUptime {
            deltaMs = max(0, Int(((uptime - prev) * 1000).rounded()))
        } else {
            deltaMs = nil
        }
        lastVolumeUptime = uptime
        let trackVols = currentRemoteTrackVolumes()
        let am = AudioManager.shared
        let vp = "en=\(am.isVoiceProcessingEnabled)/bypass=\(am.isVoiceProcessingBypassed)"
        let ext = CCExternalMic.shared.active ? "开(\(CCExternalMic.shared.deviceName))" : "关"
        let line = CCInputLogRules.volume(
            old: old,
            new: new,
            outputRoute: outputRoute,
            category: category,
            trackVolumes: trackVols,
            voiceProcessing: vp,
            inputRoute: inputRoute,
            appState: currentAppState(),
            externalMic: ext,
            deltaMs: deltaMs
        )
        record(line)
    }

    /// 采集当前房间（优先当前选中房间，否则所有连着的房间）远端音频轨实际 `track.volume`。
    private func currentRemoteTrackVolumes() -> String {
        guard let rooms else { return "未挂载rooms" }
        var entries: [String] = []
        let activeName = rooms.active?.name
        let ordered = (rooms.active.map { [$0] } ?? []) + rooms.slots.filter { $0.name != activeName }
        for slot in ordered where slot.session.isConnected {
            for part in slot.session.room.remoteParticipants.values {
                let id = part.identity?.stringValue ?? slot.name
                for pub in part.audioTracks {
                    if let t = pub.track as? RemoteAudioTrack {
                        entries.append("\(id):\(String(format: "%.2f", t.volume))")
                    }
                }
            }
        }
        return entries.isEmpty ? "无远端音轨" : entries.joined(separator: ",")
    }

    // MARK: - 路由

    private static func ports(_ ps: [AVAudioSessionPortDescription]?) -> [CCInputLogRules.Port] {
        (ps ?? []).map {
            CCInputLogRules.Port(type: $0.portType.rawValue, name: $0.portName, uid: $0.uid, channels: $0.channels?.count)
        }
    }

    private func logRoute(_ reason: String) {
        let s = AVAudioSession.sharedInstance()
        record(CCInputLogRules.route(reason: reason,
                                     inputs: Self.ports(s.currentRoute.inputs),
                                     outputs: Self.ports(s.currentRoute.outputs),
                                     available: Self.ports(s.availableInputs)))
    }
    /// 导出只包含 `[CCInput]` 行（加导出头）的独立日志文件，直接返回可分享的临时文件 URL。
    /// 标为 `nonisolated`，避免 Swift 6 默认 MainActor 隔离给 `Task.detached` 闭包插队列断言陷阱。
    nonisolated static func exportInputLogFile(device: String, header: String) async -> (url: URL, lineCount: Int)? {
        await Task.detached(priority: .userInitiated) {
            CCDiagLog.shared.flush()
            guard let mergedURL = CCDiagLog.shared.exportMerged(device: device, header: header),
                  let mergedText = try? String(contentsOf: mergedURL, encoding: .utf8)
            else { return nil }
            let filtered = CCInputLogRules.filterInputLines(mergedText)
            let count = filtered.split(separator: "\n").filter { $0.contains("[\(CCInputLogRules.tag)]") }.count
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd-HHmmss"
            let name = "CloseCrab-CCInput-\(device)-\(f.string(from: Date())).log"
            let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            do {
                try (filtered + "\n").write(to: outURL, atomically: true, encoding: .utf8)
                return (outURL, count)
            } catch {
                return nil
            }
        }.value
    }

    /// 找当前最前面的 `UIViewController`，直接在上面弹系统分享面板（不收起诊断页）。
    static func topPresentedViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWin = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first(where: { $0.windowLevel == .normal })
        var cur = keyWin?.rootViewController
        while let next = cur?.presentedViewController {
            cur = next
        }
        return cur
    }
}

// MARK: - 诊断页那一节

/// 挂在诊断页 sheet 里的可见锚点视图：sheet 一出现就把 `AVCaptureEventInteraction` 挂到自己以及整个 presentedViewController 链上。
private struct CCCaptureSheetAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> AnchorView { AnchorView() }
    func updateUIView(_ uiView: AnchorView, context: Context) {}

    final class AnchorView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, self.window != nil else { return }
                CCInputProbe.shared.attachSheetAnchor(self, reason: "诊断页出现")
            }
        }
    }
}

/// 诊断页「外设输入」：最近 30 条，边按边看（实时刷新，`CCInputProbe` 是 @Observable）。
struct CCInputSection: View {
    @State private var exporting = false
    @State private var exportNote: String?

    var body: some View {
        @Bindable var probe = CCInputProbe.shared
        Section {
            Picker("测试标签", selection: $probe.probeTag) {
                ForEach(CCInputLogRules.ProbeTag.allCases, id: \.self) { t in
                    Text(verbatim: t.rawValue).tag(t)
                }
            }
            LabeledContent {
                Text(verbatim: probe.currentInputSummary)
                    .font(.caption2.monospaced()).multilineTextAlignment(.trailing)
            } label: {
                Text(verbatim: "当前输入路由")
            }
            LabeledContent {
                Text(verbatim: String(format: "%.3f%@", probe.currentVolume, probe.currentVolume >= 0.99 ? "（已顶格，请先调低再测Vol+）" : ""))
                    .font(.caption2.monospaced())
            } label: {
                Text(verbatim: "当前系统音量")
            }
            Picker("快门事件探针", selection: $probe.captureEventMode) {
                ForEach(CCInputLogRules.CaptureEventMode.allCases, id: \.self) { m in
                    Text(verbatim: m.rawValue).tag(m)
                }
            }
            LabeledContent {
                Text(verbatim: probe.captureEventActive ? "已启用" : "未启用")
                    .font(.caption2.monospaced())
            } label: {
                Text(verbatim: "AVCaptureEventInteraction")
            }
            LabeledContent {
                Text(verbatim: probe.captureTargetsSummary)
                    .font(.caption2.monospaced()).multilineTextAlignment(.trailing)
            } label: {
                Text(verbatim: "快门挂载视图")
            }
            Picker("快门探针 Session", selection: $probe.captureSessionMode) {
                ForEach(CCInputLogRules.CaptureSessionMode.allCases, id: \.self) { m in
                    Text(verbatim: m.rawValue).tag(m)
                }
            }
            LabeledContent {
                Text(verbatim: probe.captureSessionStatus)
                    .font(.caption2.monospaced()).multilineTextAlignment(.trailing)
            } label: {
                Text(verbatim: "Session 状态")
            }
            Button {
                exportInputLog()
            } label: {
                Label {
                    Text(verbatim: exporting ? "正在导出外设日志…" : "导出外设日志")
                } icon: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
            .disabled(exporting)
            Button {
                copyInputLog()
            } label: {
                Label {
                    Text(verbatim: "拷贝外设日志")
                } icon: {
                    Image(systemName: "doc.on.doc")
                }
            }
            .disabled(exporting)
            if let exportNote {
                Text(verbatim: exportNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            LabeledContent {
                Text(verbatim: probe.devices)
                    .font(.caption2.monospaced()).multilineTextAlignment(.trailing)
            } label: {
                Text(verbatim: "接着的设备")
            }
            Text(verbatim: probe.recent.items.isEmpty ? "（还没有）" : probe.recent.items.joined(separator: "\n"))
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .background(CCCaptureSheetAnchor())
        } header: {
            Text(verbatim: "外设输入")
        } footer: {
            Text(verbatim: "键盘码（GameController ＋ UIKit 两路）、AVCaptureEventInteraction 快门事件（iOS 17.2+，挂载至主窗口与当前 sheet）、鼠标滚轮 / 按钮、耳机 / 媒体键遥控命令、系统音量、音频路由。全部落盘（标签 CCInput），可在本段直接导出。打出来的字不记，只记长度。")
        }
    }

    private func exportInputLog() {
        exporting = true
        exportNote = nil
        let device = CCDiagBoot.deviceLabel
        let header = CCDiagBoot.exportHeader
        Task {
            let res = await CCInputProbe.exportInputLogFile(device: device, header: header)
            exporting = false
            guard let res else {
                exportNote = "导出失败：读取诊断日志目录失败"
                return
            }
            exportNote = "已整理 \(res.lineCount) 条 [CCInput] 日志"
            guard let host = CCInputProbe.topPresentedViewController() else {
                exportNote = "已生成文件，但找不到可弹出分享面板的窗口"
                return
            }
            let avc = UIActivityViewController(activityItems: [res.url], applicationActivities: nil)
            if let pop = avc.popoverPresentationController {
                pop.sourceView = host.view
                pop.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
                pop.permittedArrowDirections = []
            }
            host.present(avc, animated: true)
        }
    }

    private func copyInputLog() {
        exporting = true
        exportNote = nil
        let device = CCDiagBoot.deviceLabel
        let header = CCDiagBoot.exportHeader
        Task {
            let res = await CCInputProbe.exportInputLogFile(device: device, header: header)
            exporting = false
            guard let res, let text = try? String(contentsOf: res.url, encoding: .utf8) else {
                exportNote = "拷贝失败：读取外设日志失败"
                return
            }
            UIPasteboard.general.string = text
            exportNote = "已拷贝 \(res.lineCount) 条 [CCInput] 日志"
        }
    }
}

#endif
