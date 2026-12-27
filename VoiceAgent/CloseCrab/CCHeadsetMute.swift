#if os(iOS)

import AVFoundation
import Foundation
import Observation
import UIKit

/// 只戴 AirPods、「独占音频」开着时：耳机静音手势 ＝ 按住说话（规则和来由见 `CCHeadsetMuteRules`）。只做 iPhone / iPad。
///
/// - 进模式：常开引擎前台后台都挂着（`CCBackgroundMic.setHeadset`，同外接麦那条路），App 输入先设成静音。
/// - 收信号：`AVAudioApplication.inputMuteStateChangeNotification`（iOS 17 起；iOS 上由系统自己掐麦、响提示音，再通知我们）。
/// - 解除静音 ⇒ 当前房间 `CCVoiceNote.press`；静音 ⇒ `release`。叮、咻、暂停播放、发送全复用。
///
/// ⚠️ 还没真机验过的：锁屏时手势给不给、会话不是通话模式（`mode: .default`）系统认不认、捏两下 / 三下还来不来。
/// 所以每一步都落盘（标签 `CCHeadset`），一看日志就知道卡在哪。
@MainActor
@Observable
final class CCHeadsetMute {
    static let shared = CCHeadsetMute()

    private(set) var active = false
    @ObservationIgnored private var state = CCHeadsetMuteRules.State()
    @ObservationIgnored private weak var note: CCVoiceNote?
    @ObservationIgnored private var micOn: () -> Bool = { false }
    @ObservationIgnored private var started = false
    @ObservationIgnored private var settleTask: Task<Void, Never>?

    private init() {}

    var idleLabel: String? { active ? CCHeadsetMuteRules.idleLabel : nil }

    func attach(_ note: CCVoiceNote?, micOn: @escaping () -> Bool) {
        self.note = note
        self.micOn = micOn
        evaluate("换房间 / 连接变化")
    }

    /// App 启动、音频会话接管之后调一次（在 `CCExternalMic.start` 之后）。
    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: AVAudioApplication.inputMuteStateChangeNotification,
                                               object: nil, queue: .main) { n in
            let muted = (n.userInfo?[AVAudioApplication.muteStateKey] as? NSNumber)?.boolValue
            MainActor.assumeIsolated { CCHeadsetMute.shared.changed(muted) }
        }
        evaluate("启动")
    }

    /// 路由 / 独占开关 / 外接麦变了，回前台，或挂断全部 / 闲置休眠：重新判一次该不该在模式里。
    func evaluate(_ why: String) {
        guard started else { return }
        let suspended = CCAudioSessionPolicy.shared.isSessionSuspended || CCAudioSessionPolicy.shared.screenLocalMicActive
        let route = AVAudioSession.sharedInstance().currentRoute
        let bt = route.inputs.contains { $0.portType == .bluetoothHFP }
        let want = !suspended && CCHeadsetMuteRules.shouldBeActive(
            exclusive: CCAudioSessionPolicy.shared.isExclusiveActive,
            bluetoothInput: bt,
            externalMic: CCExternalMic.shared.active,
            micAlwaysOn: micOn()
        )
        guard want != active else { return }
        if want {
            let enteredAt = Date()
            active = true
            CCBackgroundMic.shared.setHeadset(true)
            CCIdleSleep.shared.externalMicChanged(true)
            log("进模式（\(why)）：入=\(route.inputs.map(\.portName)) 出=\(route.outputs.map { $0.portType.rawValue })"
                + " \(Self.quality(route)) 引擎\(CCBackgroundMic.shared.isRunning ? "在跑" : "没起来")")
            run(state.enter(at: enteredAt))
            // 防回声窗结束后核对一次系统静音真值：若切换期间被系统重置成不静音，补设回去以免首捏反相。
            settleTask?.cancel()
            settleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(CCHeadsetMuteRules.enterEchoWindow + 0.05))
                guard let self, !Task.isCancelled, self.active, !(self.note?.phase.isHeld ?? false) else { return }
                if self.state.muted && !AVAudioApplication.shared.isInputMuted {
                    do {
                        try AVAudioApplication.shared.setInputMuted(true)
                        self.log("进模式稳定后补设静音 → 系统现在\(AVAudioApplication.shared.isInputMuted ? "静音" : "不静音")")
                    } catch {
                        self.log("⚠️ 进模式稳定后补设静音失败：\(error.localizedDescription)")
                        self.state.sync(muted: AVAudioApplication.shared.isInputMuted)
                    }
                }
            }
        } else {
            settleTask?.cancel()
            settleTask = nil
            log("出模式（\(why)）")
            // 界面按钮按住说话暂离 HFP 时，正在按住的是界面按钮本身，不能替它调 note.release()（否则按下 +22ms 就被误松手）。
            let shouldReleaseHeld = !CCAudioSessionPolicy.shared.screenLocalMicActive && (note?.phase.isHeld ?? false)
            run(state.exit(held: shouldReleaseHeld))
            active = false
            CCBackgroundMic.shared.setHeadset(false)
            CCIdleSleep.shared.externalMicChanged(CCExternalMic.shared.active)
        }
    }

    private func changed(_ muted: Bool?) {
        let now = Date()
        let app = UIApplication.shared.applicationState == .active ? "前台" : "后台"
        let inEcho = state.isInEnterEchoWindow(at: now)
        let echoNote: String
        if inEcho, let e = state.enteredAt {
            let ms = Int((now.timeIntervalSince(e) * 1000).rounded())
            echoNote = "，进模式回声窗内+\(ms)ms忽略"
        } else {
            echoNote = ""
        }
        log("系统通知：\(muted.map { $0 ? "静音" : "解除静音" } ?? "没带状态")（\(app)，模式\(active ? "开" : "关")，账本\(state.muted ? "静音" : "没静音")\(echoNote)）")
        run(state.changed(muted: muted ?? AVAudioApplication.shared.isInputMuted, held: note?.phase.isHeld ?? false, at: now))
    }

    /// `CCVoiceNote` 接下了一次按下、还没开录（任何来源）。
    func recordingWillStart() { run(state.recordingWillStart()) }
    /// 录完 / 取消 / 没录成。
    func recordingDidEnd() { run(state.recordingDidEnd()) }

    /// `CCNowPlaying` 收到「捏一下」遥控命令：刚处理过同一下的静音手势就吞掉。
    func swallowsRemoteSingle() -> Bool {
        let s = state.swallowsRemoteSingle(at: Date())
        if s { log("同一下又来了遥控命令，忽略") }
        return s
    }

    private func run(_ actions: [CCHeadsetMuteRules.Action]) {
        for a in actions {
            switch a {
            case let .setMuted(on):
                do {
                    try AVAudioApplication.shared.setInputMuted(on)
                    log("设成\(on ? "静音" : "不静音") → 系统现在\(AVAudioApplication.shared.isInputMuted ? "静音" : "不静音")")
                } catch {
                    log("⚠️ 设\(on ? "静音" : "不静音")失败：\(error.localizedDescription)")
                    state.sync(muted: AVAudioApplication.shared.isInputMuted)
                }
            case .press:
                guard let note else {
                    log("解除静音 → 没有连着的房间，不录")
                    run(state.pressRefused())
                    continue
                }
                log("解除静音 → 按下（\(note.roomName)）")
                note.press(micAlwaysOn: micOn())
                if !note.phase.isHeld {
                    log("按下没被接（阶段 \(note.phase)），静回去")
                    run(state.pressRefused())
                }
            case .release:
                log("静音 → 松开")
                if let note, note.phase.isHeld { note.release() }
            }
        }
    }

    private static func quality(_ r: AVAudioSessionRouteDescription) -> String {
        guard let e = r.inputs.first?.bluetoothMicrophoneExtension else { return "高音质录音 不支持" }
        return "高音质录音 支持=\(e.highQualityRecording.isSupported) 生效=\(e.highQualityRecording.isEnabled)"
            + " 采样率=\(Int(AVAudioSession.sharedInstance().sampleRate))"
    }

    private func log(_ s: String) { CCDiagLog.log("CCHeadset", s) }
}

#endif
