#if os(iOS)

import AVFoundation
import Foundation
import MediaPlayer
import Observation
import UIKit

/// 「音量加键当按住说话」原型执行层（仅 iOS，默认关；规则全在 `CCVolumePTTRules`）。
///
/// - 走「KVO 监听 `AVAudioSession.outputVolume` + 隐藏 `MPVolumeView` 拨回原值」路线，
///   同时接入前台 `AVCaptureEventInteraction` 的 `secondary`（Vol+ / DJI）并与 KVO 300ms 去重。
/// - 每次拨回音量后延迟 200ms 读取真实的 `AVAudioSession.outputVolume` 核验：
///   后台/锁屏若系统拦截了 `MPVolumeView` 修改，如实记 `⚠️ 音量恢复=失败`，绝不假装成功。
@MainActor
@Observable
final class CCVolumePTT {
    static let shared = CCVolumePTT()
    private init() {}

    private(set) var enabled = false
    /// 最近一次触发/恢复摘要（供诊断参考）。
    private(set) var lastStatus = "关闭"

    @ObservationIgnored private var started = false
    @ObservationIgnored private var engine = CCVolumePTTRules.Engine()
    @ObservationIgnored private weak var note: CCVoiceNote?
    @ObservationIgnored private var micOn: () -> Bool = { false }
    @ObservationIgnored private var volumeKVO: NSKeyValueObservation?
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var pendingTask: Task<Void, Never>?
    @ObservationIgnored private var volumeView: MPVolumeView?

    func attach(_ note: CCVoiceNote?, micOn: @escaping () -> Bool) {
        self.note = note
        self.micOn = micOn
    }

    func start() {
        guard !started else { return }
        started = true
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (Notification) -> Void) {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { note in
                nonisolated(unsafe) let n = note
                MainActor.assumeIsolated { body(n) }
            })
        }
        on(AVAudioSession.routeChangeNotification) { [weak self] _ in
            guard let self else { return }
            let vol = AVAudioSession.sharedInstance().outputVolume
            self.engine.noteRouteChanged(currentVolume: vol, now: ProcessInfo.processInfo.systemUptime)
            self.pendingTask?.cancel()
            self.pendingTask = nil
        }
        on(UIWindow.didBecomeKeyNotification) { [weak self] _ in
            guard let self, self.enabled else { return }
            self.mountVolumeViewIfNeeded()
        }
        on(UIScene.didActivateNotification) { [weak self] _ in
            guard let self, self.enabled else { return }
            self.mountVolumeViewIfNeeded()
        }
        volumeKVO = Self.observeVolume()
        setEnabled(CCStore.volumeUpPTT)
    }

    /// 切换「音量加键当按住说话」开关。
    func setEnabled(_ on: Bool) {
        let vol = AVAudioSession.sharedInstance().outputVolume
        let now = ProcessInfo.processInfo.systemUptime
        let changed = (on != enabled)
        enabled = on
        pendingTask?.cancel()
        pendingTask = nil
        let clampTo = engine.setEnabled(on, currentVolume: vol, now: now)
        if on {
            mountVolumeViewIfNeeded()
            lastStatus = "开启（当前音量 \(String(format: "%.3f", vol))）"
            if changed {
                log("开关 → 开 当前音量=\(String(format: "%.3f", vol)) 路由=[\(Self.routeSummary())]")
            }
            if let clampTo {
                // 给 MPVolumeView 极短挂载时间确保内部 UISlider 已生成，再压低到 0.90。
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(120))
                    guard let self, self.enabled else { return }
                    self.restoreVolume(to: clampTo, reason: "开启压低至<0.95")
                }
            }
        } else {
            unmountVolumeView()
            lastStatus = "关闭"
            if changed {
                log("开关 → 关（已移除隐藏 MPVolumeView，恢复系统音量条）")
            }
        }
    }

    /// 供 `CCInputProbe` 转发前台 `AVCaptureEventInteraction` 事件（12-28 实测 Vol+ 与 DJI 均走 `secondary`）。
    func handleCaptureEvent(isSecondary: Bool, phaseBegan: Bool) {
        guard enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let button: CCVolumePTTRules.CaptureButton = isSecondary ? .secondary : .primary
        let decision = engine.onCaptureEvent(button: button, phaseBegan: phaseBegan, now: now)
        let state = CCInputProbe.shared.currentAppState()
        let route = Self.routeSummary()
        switch decision {
        case let .trigger(source, _, step, gapMs):
            pendingTask?.cancel()
            pendingTask = nil
            let actionDesc = performToggle(source: source.rawValue)
            log(CCVolumePTTRules.logLine(
                source: source.rawValue,
                appState: state,
                step: step,
                gapMs: gapMs,
                route: route,
                outcome: "触发→\(actionDesc) 音量恢复=快门拦截无需恢复"
            ))
        case let .filtered(reason, step, gapMs):
            if isSecondary && phaseBegan {
                log(CCVolumePTTRules.logLine(
                    source: "快门secondary",
                    appState: state,
                    step: step,
                    gapMs: gapMs,
                    route: route,
                    outcome: "已过滤(\(reason))"
                ))
            }
        case .holdPending:
            break
        }
    }

    // MARK: - KVO 观察（nonisolated 造闭包，避免 Swift 6 主队列断言陷阱）

    nonisolated private static func observeVolume() -> NSKeyValueObservation {
        AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.old, .new]) { session, change in
            guard let old = change.oldValue else { return }
            let new = change.newValue ?? session.outputVolume
            let uptime = ProcessInfo.processInfo.systemUptime
            let ins = session.currentRoute.inputs.map {
                let t = $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "")
                return "\(t)「\($0.portName)」"
            }.joined(separator: "|")
            let outs = session.currentRoute.outputs.map {
                let t = $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "")
                return "\(t)「\($0.portName)」"
            }.joined(separator: "|")
            let route = "入=\(ins.isEmpty ? "无" : ins) 出=\(outs.isEmpty ? "无" : outs)"
            Task { @MainActor in
                CCVolumePTT.shared.handleVolumeKVO(old: old, new: new, uptime: uptime, route: route)
            }
        }
    }

    private func handleVolumeKVO(old: Float, new: Float, uptime: TimeInterval, route: String) {
        let decision = engine.onVolumeChange(old: old, new: new, now: uptime)
        let state = CCInputProbe.shared.currentAppState()
        switch decision {
        case let .holdPending(token, restoreTo, step, gapMs):
            pendingTask?.cancel()
            pendingTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int((CCVolumePTTRules.airpodsBurstWindow * 1000).rounded())))
                guard let self, !Task.isCancelled else { return }
                let confirmNow = ProcessInfo.processInfo.systemUptime
                let finalDecision = self.engine.confirmPending(token: token, now: confirmNow)
                let confirmState = CCInputProbe.shared.currentAppState()
                switch finalDecision {
                case let .trigger(source, target, fStep, fGapMs):
                    let actionDesc = self.performToggle(source: source.rawValue)
                    self.log(CCVolumePTTRules.logLine(
                        source: source.rawValue,
                        appState: confirmState,
                        step: fStep ?? step,
                        gapMs: fGapMs ?? gapMs,
                        route: route,
                        outcome: "触发→\(actionDesc) 目标恢复=\(String(format: "%.3f", target ?? restoreTo))"
                    ))
                    if let target {
                        self.restoreVolume(to: target, reason: actionDesc)
                    }
                case let .filtered(reason, fStep, fGapMs):
                    self.log(CCVolumePTTRules.logLine(
                        source: "KVO",
                        appState: confirmState,
                        step: fStep ?? step,
                        gapMs: fGapMs ?? gapMs,
                        route: route,
                        outcome: "已过滤(\(reason))"
                    ))
                case .holdPending:
                    break
                }
            }
        case let .trigger(source, restoreTo, step, gapMs):
            let actionDesc = performToggle(source: source.rawValue)
            log(CCVolumePTTRules.logLine(
                source: source.rawValue,
                appState: state,
                step: step,
                gapMs: gapMs,
                route: route,
                outcome: "触发→\(actionDesc)"
            ))
            if let restoreTo { restoreVolume(to: restoreTo, reason: actionDesc) }
        case let .filtered(reason, step, gapMs):
            // 关闭状态下不刷屏；开启状态下每条变化都记，方便拿日志调规则。
            guard enabled else { return }
            log(CCVolumePTTRules.logLine(
                source: "KVO",
                appState: state,
                step: step,
                gapMs: gapMs,
                route: route,
                outcome: "已过滤(\(reason))"
            ))
        }
    }

    // MARK: - 复用现有按住说话路径（开始说话 / 结束发送）

    private func performToggle(source: String) -> String {
        CCIdleSleep.shared.touch(.remoteCommand)
        guard let note else {
            lastStatus = "无已连房间（忽略）"
            return "无已连房间"
        }
        if note.phase.isHeld {
            CCPTTTrace.mark("音量加键(\(source)) → 发送（\(note.roomName)）")
            note.release()
            lastStatus = "发送（\(note.roomName)）"
            return "发送(\(note.roomName))"
        } else {
            CCAudioSessionPolicy.shared.reclaimIfYielded(source: "音量加键")
            CCPTTTrace.mark("音量加键(\(source)) → 开始说话（\(note.roomName)）")
            note.press(micAlwaysOn: micOn())
            if note.phase.isHeld {
                lastStatus = "开始说话（\(note.roomName)）"
                return "开始说话(\(note.roomName))"
            } else {
                lastStatus = "按下未受理(\(note.phase))"
                return "按下未受理(\(note.phase))"
            }
        }
    }

    // MARK: - 隐藏 MPVolumeView 与真实恢复核验

    private func mountVolumeViewIfNeeded() {
        guard enabled else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let win = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow && $0.windowLevel == .normal })
            ?? scenes.flatMap(\.windows).first(where: { $0.windowLevel == .normal })
        else { return }
        if let existing = volumeView {
            if existing.superview !== win {
                existing.removeFromSuperview()
                win.addSubview(existing)
            }
            return
        }
        // ⚠️ 不能设 isHidden = true 或 alpha = 0，否则 iOS 会忽略它（既不藏系统音量条，滑块也可能不生效）。
        let vv = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
        vv.alpha = 0.01
        vv.isUserInteractionEnabled = false
        vv.clipsToBounds = true
        win.addSubview(vv)
        vv.layoutIfNeeded()
        volumeView = vv
        log("隐藏 MPVolumeView 已挂到 \(type(of: win))（滑块就绪=\(Self.findSlider(in: vv) != nil ? "是" : "否")）")
    }

    private func unmountVolumeView() {
        volumeView?.removeFromSuperview()
        volumeView = nil
    }

    private func restoreVolume(to target: Float, reason: String) {
        mountVolumeViewIfNeeded()
        let clamped = max(0, min(CCVolumePTTRules.clampTarget, target))
        let stateBefore = CCInputProbe.shared.currentAppState()
        guard let vv = volumeView, let slider = Self.findSlider(in: vv) else {
            log("⚠️ 音量恢复=失败（MPVolumeView 滑块未就绪）目标=\(String(format: "%.3f", clamped)) 状态=\(stateBefore.rawValue)（\(reason)）")
            return
        }
        engine.noteSelfSetVolume(target: clamped, now: ProcessInfo.processInfo.systemUptime)
        slider.setValue(clamped, animated: false)
        slider.sendActions(for: .touchUpInside)

        // 200ms 后读真实 outputVolume 核验，后台/锁屏拨不回去就如实记失败，绝不假装成功。
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self else { return }
            let actual = AVAudioSession.sharedInstance().outputVolume
            let stateAfter = CCInputProbe.shared.currentAppState()
            let ok = CCVolumePTTRules.verifyRestore(target: clamped, actual: actual)
            if ok {
                self.log("音量恢复=成功 目标=\(String(format: "%.3f", clamped)) 实际=\(String(format: "%.3f", actual)) 状态=\(stateAfter.rawValue)（\(reason)）")
            } else {
                let capWarn = actual >= CCVolumePTTRules.clampThreshold ? "，已近顶格后续Vol+可能无KVO" : ""
                self.log("⚠️ 音量恢复=失败 目标=\(String(format: "%.3f", clamped)) 实际=\(String(format: "%.3f", actual)) 状态=\(stateAfter.rawValue)（\(reason)，系统未生效\(capWarn)）")
            }
        }
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        for sub in view.subviews {
            if let s = sub as? UISlider { return s }
            if let nested = findSlider(in: sub) { return nested }
        }
        return nil
    }

    private static func routeSummary() -> String {
        let r = AVAudioSession.sharedInstance().currentRoute
        let ins = r.inputs.map {
            let t = $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "")
            return "\(t)「\($0.portName)」"
        }.joined(separator: "|")
        let outs = r.outputs.map {
            let t = $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "")
            return "\(t)「\($0.portName)」"
        }.joined(separator: "|")
        return "入=\(ins.isEmpty ? "无" : ins) 出=\(outs.isEmpty ? "无" : outs)"
    }

    private func log(_ text: String) {
        CCDiagLog.shared.write(CCVolumePTTRules.tag, text)
    }
}

#endif
