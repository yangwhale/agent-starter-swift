import Foundation

/// 「发出去了」该给什么反馈：哪种发送、到了哪一步、App 在不在前台 ⇒ 震不震、响不响「咻」。
///
/// Chris 2026-12-14 16:47：「我点击选择的时候，它都没有个音效什么的」「我在手表上发的语音，
/// 通过手机发出去的时候，没有那个咻咻咻」。原来「咻」（`CCPTTSound.sent`）只挂在本机按住说话
/// 发送成功那一处，打字、点选项、常用短句、重发、手表转发都是哑的。规则收在这一个函数里，
/// 所有发送出口照它执行（`CCSendFeedback`），以后加新的发送按钮只用选一个来源。
///
/// ## 三个时刻分开
///
/// - **按下**（`tapped`）：手指点在按钮上的那一刻轻震一下 ——「按中了」。不等网络。
/// - **发出**（`sent`）：真发出去了才响「咻」。跟按住说话同一个语义：咻 ＝ 出门了，不是「点了」。
/// - **失败**（`failed`）：错误那一记震动。界面上该写的原因各处自己写。
///
/// ## 手表转发为什么单独一条
///
/// 手表录的语音 / 手表点的选项由手机在后台转发。人看着手表、手表自己会在收到手机回话时
/// `.success`（震动 ＋ 系统提示音），所以手机**不震**（手机常在口袋里，震了只是噪音）。
/// 「咻」在两种情况下响：
/// - 手机 App 在前台 —— 人大概率也看着手机，跟手机本机发送一致；
/// - 手机在后台但声音走耳机 —— 只有戴耳机的人自己听得见，这正是「闭着眼用手表 / 耳机」
///   最需要确认的场景（`CCPTTSound` 那段注释）。
///
/// 后台外放不响：手机揣兜里、桌上突然「咻」一声，旁边的人莫名其妙，而戴手表的人已经有手表那一记了。
///
/// ## 锁屏卡片 / 通知按钮
///
/// `systemUI` 什么都不给：那是系统界面，系统自己有按下反馈，App 此刻在后台。
nonisolated enum CCSendFeedbackRules {
    enum Source: String, CaseIterable, Sendable {
        /// 输入框打字发送（手机 / iPad / Mac）。
        case typed
        /// App 里点一颗写好的答案：举手卡片的推荐答案、步骤页「等你回话」的按钮、常用短句。
        case choice
        /// 本机按住说话。
        case voiceNote
        /// 点气泡旁边的小三角，重发没发出去的那段语音。
        case resend
        /// 手表录的语音，手机转发。
        case watchVoice
        /// 手表竖条上的选项，手机转发。
        case watchChoice
        /// 锁屏实时活动 / 通知上的按钮。
        case systemUI
    }

    enum Moment: String, CaseIterable, Sendable {
        case tapped, sent, failed
    }

    enum Haptic: String, Sendable {
        case none
        /// 轻的一下：「按中了」。
        case tap
        /// 成功通知：跟按住说话发出去那一记同一个（`CCHaptics.pttSent`）。
        case success
        /// 错误通知（`CCHaptics.pttFailed`）。
        case error
    }

    struct Plan: Hashable, Sendable {
        var haptic: Haptic
        /// 响不响「咻」（`CCPTTSound.sent`）。
        var sound: Bool

        static let silent = Plan(haptic: .none, sound: false)
    }

    /// - Parameters:
    ///   - appActive: App 此刻在前台（iOS `applicationState == .active`；Mac 恒为 true）。
    ///   - privateOutput: 声音此刻走耳机（有线 / 蓝牙）。只对手表转发有意义。
    static func plan(_ source: Source, _ moment: Moment, appActive: Bool, privateOutput: Bool) -> Plan {
        switch source {
        case .typed, .choice:
            switch moment {
            case .tapped: return Plan(haptic: .tap, sound: false)
            case .sent: return Plan(haptic: .none, sound: true)     // 按下已经震过，发出只响
            case .failed: return Plan(haptic: .error, sound: false)
            }
        case .voiceNote, .resend:
            switch moment {
            case .tapped: return .silent                            // 按下那一记由按住说话自己管
            case .sent: return Plan(haptic: .success, sound: true)
            case .failed: return Plan(haptic: .error, sound: false)
            }
        case .watchVoice, .watchChoice:
            switch moment {
            case .tapped, .failed: return .silent                   // 手表自己震、自己写原因
            case .sent: return Plan(haptic: .none, sound: appActive || privateOutput)
            }
        case .systemUI:
            return .silent
        }
    }
}
