#if os(iOS)
import AVFAudio
import CallKit
import Foundation
import LiveKit
import UIKit

extension CCAudioSessionPolicy {
    // MARK: - 被打断之后自己爬起来

    /// **跟「让出麦克风」那个开关无关，永远装。**
    ///
    /// 这两件事是两个毛病，不该绑在一个开关上：让出麦克风是想让别的 App
    /// 能用麦；这一段是防「App 还活着但彻底哑了」。
    ///
    /// ## 症状
    ///
    /// Chris 2026-09-20：「后台放久了以后就没声了。下一次 bot 说话它不出声，
    /// 我去点，应用也没退出，就是单纯的不出声。」
    ///
    /// ## 为什么会哑
    ///
    /// iOS 会在来电话、Siri、闹钟、别的 App 抢独占音频、以及音频服务自己
    /// 重启的时候**把我们的 session 停掉**，然后发一条通知。
    ///
    /// ⚠️ **中断结束时 iOS 不会替你重新激活** —— 这是最容易漏的一条：
    /// `.ended` 只是告诉你「可以了」，`setActive(true)` 得自己调。
    /// 不调的话 session 就一直停着：WebRTC 照收音频帧，一个字也出不了喇叭。
    /// **App 活着、连接正常、界面一切如常，就是没声音** —— 正是 Chris 描述的样子。
    ///
    /// 扒过了：app 里一处中断处理都没有，`client-sdk-swift` 2.17.0 的 Swift 层
    /// 也没有（WebRTC 那个 xcframework 里有没有我看不到源码，**不下结论**；
    /// 但这个毛病现在就在发生，说明现有的那些不够）。
    func installRecovery() {
        guard !recoveryInstalled else { return }
        recoveryInstalled = true

        let nc = NotificationCenter.default

        #if os(iOS)
            let co = CXCallObserver()
            let relay = CallObserverRelay { [weak self] hasActive, total, justEnded in
                Task { @MainActor in
                    self?.handleCallStateChanged(hasActiveCall: hasActive, totalCalls: total, callJustEnded: justEnded)
                }
            }
            co.setDelegate(relay, queue: .main)
            callObserver = co
            callObserverRelay = relay
        #endif

        nc.addObserver(forName: AVAudioSession.interruptionNotification,
                       object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            // 打断原因（iOS 14.5+）与「结束后该不该接着放」。
            var why = ""
            var rawReason: UInt = 0
            if let r = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt {
                rawReason = r
                why = " reason=\(r)"
            }
            let shouldResume: Bool
            if let o = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt {
                shouldResume = AVAudioSession.InterruptionOptions(rawValue: o).contains(.shouldResume)
                if shouldResume { why += " shouldResume" }
            } else {
                shouldResume = false
            }
            let detail = why   // 不能把 var 捕获进并发闭包（Swift 6 报错）
            let reasonCode = rawReason
            Task { @MainActor in
                self?.log("打断\(type == .began ? "开始" : "结束")\(detail)")
                switch type {
                case .began:
                    // 进入「已让出」态：电话类打断由 CallKit 全部通话结束直接驱动恢复；非电话类保留每 2s 兜底探测。
                    let activeCall = self?.hasActivePhoneCall ?? false
                    self?.enterYielded(
                        reason: "音频被打断(reason=\(reasonCode))",
                        startPassiveProbe: true,
                        hasActiveCall: activeCall
                    )
                case .ended:
                    self?.handleInterruptionEnded(shouldResume: shouldResume)
                @unknown default:
                    self?.handleInterruptionEnded(shouldResume: false)
                }
            }
        }

        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                       object: nil, queue: .main) { [weak self] _ in
            // 音频服务整个重启了，所有音频对象都作废。重设一遍是必须的第一步；
            // 光这一步够不够我不确定，所以**要在诊断页看得见它发生过** ——
            // 「偶尔哑一次」和「音频服务崩过」必须能分开。
            Task { @MainActor in self?.recover(reason: "⚠️ 音频服务重启过") }
        }

        nc.addObserver(forName: AVAudioSession.routeChangeNotification,
                       object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return }
            let reasonEnum = AVAudioSession.RouteChangeReason(rawValue: raw)
            let unplugged = reasonEnum == .oldDeviceUnavailable
            let newlyAvailable = reasonEnum == .newDeviceAvailable
            let eventUptime = ProcessInfo.processInfo.systemUptime
            #if os(iOS)
                // 0ms 通知外接麦监测器进入路由稳定期，防止摘戴 AirPods 引起的抖动/假零在跳主线程前就误触发开麦。
                CCExternalMic.monitor.noteRouteChange(at: eventUptime)
            #endif
            let cat = AVAudioSession.sharedInstance().category.rawValue
                .replacingOccurrences(of: "AVAudioSessionCategory", with: "")
            Task { @MainActor in
                self?.lastRouteChangeAt = Date()
                self?.lastRouteChangeUptime = eventUptime
                let routeNow = AVAudioSession.sharedInstance().currentRoute
                let hasBTNow = (routeNow.outputs + routeNow.inputs).contains {
                    $0.portType == .bluetoothHFP || $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE
                }
                if newlyAvailable && hasBTNow {
                    self?.lastBTNewDeviceUptime = eventUptime
                }
                if unplugged {
                    self?.lastBTOldDeviceUptime = eventUptime
                }
                // 每次路由变化都记（类别变了也走这条），只有拔设备才自愈 ——
                // 耳机拔了 / 蓝牙断了时 iOS 会暂停，我们要接着放。
                let outs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
                let ins = AVAudioSession.sharedInstance().currentRoute.inputs.map(\.portType.rawValue).joined(separator: ",")
                let pref = AVAudioSession.sharedInstance().preferredInput.map { "\($0.portType.rawValue)「\($0.portName)」" } ?? "无"
                let opts = AVAudioSession.sharedInstance().categoryOptions
                let bt = opts.contains(.allowBluetoothHFP) ? "HFP+A2DP" : opts.contains(.allowBluetoothA2DP) ? "A2DP" : "无蓝牙"
                self?.log("路由变化 reason=\(raw) 类别=\(cat)(\(bt)) 出=\(outs) 入=\(ins) 首选入=\(pref)")
                if self?.isYielded == true {
                    // 已让给其他 App（如微信输入法刚切 HFP）：不抢回会话、不设首选输入、不进耳机静音模式。
                    #if os(iOS)
                        CCHeadsetMute.shared.evaluate("路由变化(已让出)")
                    #endif
                    return
                }
                if unplugged { self?.recover(reason: "设备拔掉了") }
                // 戴上 / 摘下耳机、别的 App（比如输入法）用完把路由还回来时：输入跟着输出重新对齐。
                // 不会跟用户抢输出：推外接麦把耳机拽走过就撤回、不再推（`CCInputPickRules.Guard`）。
                CCAudioSessionPolicy.followOutputForInput(why: "路由变化 reason=\(raw)")
                #if os(iOS)
                    // 外接麦插 / 拔 → 外接麦模式进 / 出（静音键 ＝ 按住说话，见 CCExternalMic）。
                    CCExternalMic.shared.routeChanged()
                    CCHeadsetMute.shared.evaluate("路由变化 reason=\(raw)")
                #endif
                self?.transitionSignalChanged()
            }
        }

        #if os(iOS)
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification,
                       object: nil, queue: .main) { [weak self] _ in
            // **兜底。** 上面三条哪条漏了，回前台这一下也能救回来 ——
            // 而「我去点开」正是 Chris 发现哑掉的那个时刻。
            CCPTTTrace.mark("didBecomeActive")
            Task { @MainActor in
                guard let self else { return }
                if self.isYielded {
                    self.lastRecovery = "回前台自检 → 跳过（已让给其他 App：\(self.yieldReason ?? "被打断")）"
                    self.log("自愈：\(self.lastRecovery)")
                    return
                }
                self.recover(reason: "回前台自检")
                #if os(iOS)
                    CCHeadsetMute.shared.evaluate("回前台")
                #endif
            }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification,
                       object: nil, queue: .main) { _ in
            CCPTTTrace.mark("willEnterForeground")
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                       object: nil, queue: .main) { _ in
            CCPTTTrace.mark("didEnterBackground")
        }
        #endif
    }

    /// ⚠️ **不做「只在哑了的时候才修」的聪明判断。**
    ///
    /// 系统**没有公开 API 能查 session 还是不是激活的**（`isOtherAudioPlaying`
    /// 问的是别人，不是自己）。想省这一下就只能靠一个猜出来的判据 ——
    /// 而这个 bug 本身就难复现，一个猜错的判据会让它继续难复现。
    ///
    /// 直接无条件 `setActive(true)`：对已经激活的 session 它基本是空操作，
    /// 一次前台切换一次，代价可以忽略。
    /// 界面顶部「音频通道恢复失败」提示条的手动重试入口。
    func retryNow() {
        retryTask?.cancel()
        retryTask = nil
        if isYielded {
            reclaimIfYielded(source: "手动重试")
            return
        }
        recover(reason: "手动重试")
    }

}
#endif
