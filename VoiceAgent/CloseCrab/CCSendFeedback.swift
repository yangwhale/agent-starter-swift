import AVFoundation
import Foundation
#if os(iOS)
    import UIKit
#endif

/// 照 `CCSendFeedbackRules` 执行：震（`CCHaptics`）＋ 响「咻」（`CCPTTSound.sent`）。
///
/// 所有会发消息的出口都走这里，不要在按钮里直接调 `CCPTTSound` / `CCHaptics.ptt*`：
/// 规则（哪种来源什么时候震、什么时候响、后台响不响）只在 `CCSendFeedbackRules` 一处。
@MainActor
enum CCSendFeedback {
    static func fire(_ source: CCSendFeedbackRules.Source, _ moment: CCSendFeedbackRules.Moment) {
        // 每一次发送的「按下 / 发出 / 失败」都从这里过（打字、快捷回复、按住说话、重发、手表……），只记来源和结果，不记内容。
        CCDiagLog.shared.write("send", "\(source.rawValue) → \(moment)")
        let plan = CCSendFeedbackRules.plan(source, moment, appActive: appActive, privateOutput: privateOutput)
        switch plan.haptic {
        case .none: break
        case .tap: CCHaptics.sendTap()
        case .success: CCHaptics.pttSent()
        case .error: CCHaptics.pttFailed()
        }
        if plan.sound { CCPTTSound.sent() }
    }

    /// 一次按钮发送的完整反馈：按下那一刻给手感，发完按结果响「咻」或震错误。
    /// `op` 返回是否发出去了。
    @discardableResult
    static func send(_ source: CCSendFeedbackRules.Source,
                     _ op: @MainActor () async -> Bool) async -> Bool
    {
        fire(source, .tapped)
        let ok = await op()
        fire(source, ok ? .sent : .failed)
        return ok
    }

    private static var appActive: Bool {
        #if os(iOS)
            UIApplication.shared.applicationState == .active
        #else
            true
        #endif
    }

    /// 声音此刻走耳机：只有戴着的人听得见，后台响也不扰人。
    private static var privateOutput: Bool {
        #if os(iOS)
            let earphones: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
            return AVAudioSession.sharedInstance().currentRoute.outputs.contains { earphones.contains($0.portType) }
        #else
            false
        #endif
    }
}
