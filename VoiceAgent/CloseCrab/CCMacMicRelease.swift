#if os(macOS)
import LiveKit

/// Mac 上闭麦时真的把麦克风让出来 —— iOS 那份在 `CCAudioSessionPolicy`（整个文件只编 iOS / visionOS）。
///
/// ## 为什么要单独一份
///
/// `CCAudioSessionPolicy` 被 `#if os(iOS) || os(visionOS)` 整个包住，里面那两句
/// 「静音模式改 `.restart`」「关掉录音预热」在 Mac 上**从来没执行过**。
/// 而 SDK 每建一个 `LocalMedia` 就把静音模式改成 `.inputMixer`（SDK 文档原话：
/// 「The mic indicator remains on」）、并打开录音预热（引擎按录音配置一直跑）。
/// 结果就是 Mac App 一连上房间，菜单栏橙色麦克风常亮（Chris 12-21 13:55 截图）。
///
/// tommy 12-21 13:57 在 Mac 上实测：Cmd+Q 退出同一毫秒橙灯灭，重开 2.7 秒、
/// 自动连房间建 `LocalMedia` 那一下重新亮；控制中心记的占麦方就是 CloseCrab。
///
/// 两个 SDK 接口本身是跨平台的（`AudioManager+MuteMode.swift`、
/// `setRecordingAlwaysPreparedMode`），只是我们的调用点被平台条件挡掉了。
/// Mac 上按住说话走 `AVAudioRecorder`，不靠 LiveKit 的麦克风轨，所以这里放手没有代价。
@MainActor
enum CCMacMicRelease {
    /// 紧跟 `LocalMedia(session:)` 之后调：把被 SDK 改成 `.inputMixer` 的静音模式改回 `.restart`。
    static func reassertMuteMode() {
        do {
            try AudioManager.shared.set(microphoneMuteMode: .restart)
            CCDiagLog.log("CCMacMicRelease", "静音模式：restart（闭麦真的停录音）")
        } catch {
            CCDiagLog.log("CCMacMicRelease", "⚠️ 静音模式设置失败，闭麦仍占麦: \(error.localizedDescription)")
        }
    }

    /// 关掉 SDK 的录音预热。每建一个房间都会被打开，所以每次都要关。
    static func dropAlwaysPrepared(reason: String) async {
        guard AudioManager.shared.isRecordingAlwaysPreparedMode else { return }
        do {
            try await AudioManager.shared.setRecordingAlwaysPreparedMode(false)
            CCDiagLog.log("CCMacMicRelease", "关掉录音预热（\(reason)）")
        } catch {
            CCDiagLog.log("CCMacMicRelease", "⚠️ 关录音预热失败（\(reason)）：\(error.localizedDescription)")
        }
    }
}
#endif
