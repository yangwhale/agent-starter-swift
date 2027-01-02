#if os(iOS)
import AVFAudio
import CallKit
import Foundation
import LiveKit
import UIKit

extension CCAudioSessionPolicy {
    // MARK: - 「已让出」状态管理（不跟微信输入法 / 来电 / 其他 App 抢焦点）

    /// 进入「已让出」态：暂停正在播的房间（发 cc.playback.pause reason=interrupt）、静音全部远端音轨、停后台挂麦引擎、退耳机静音模式、取消退避重试与错误条。
    func enterYielded(reason: String, startPassiveProbe: Bool, hasActiveCall: Bool = false) {
        let now = Date()
        let activeCallNow = hasActiveCall || hasActivePhoneCall
        let newly = yieldState.beginYield(
            reason: reason,
            startPassiveProbe: startPassiveProbe,
            hasActiveCall: activeCallNow,
            now: now
        )
        isYielded = true
        yieldReason = reason
        cancelRecoveryRetry(clearBanner: true)
        observer.setYielded(true)
        lastRecovery = "已让出（\(reason)）"

        // 先检查所有正在播的房间并发送 cc.playback.pause {reason:"interrupt"}，记下 fid 与位置以便来电结束或 .shouldResume 续播
        let pausedNow = CCPlaySyncDriver.shared.pausePlayingRoomsForYield()
        // 立刻静音所有房间的远端音轨（track.volume = 0），并刷新对外呈现态确保让出期间绝不显示 playing
        CCPlaySyncDriver.shared.setYieldSilenced(true)
        if !pausedNow.isEmpty {
            yieldState.recordPausedRooms(pausedNow)
            let desc = pausedNow.map { "\($0.room) fid=\($0.fid) 位置=\(String(format: "%.2f", $0.pos))s" }.joined(separator: "; ")
            log("让出暂停播放：\(desc)（已发 cc.playback.pause reason=interrupt，全部远端音轨已静音）")
        } else if newly {
            log("让出检查播放：当前无房间在播（全部远端音轨已静音）")
        }

        #if os(iOS)
            CCLocalReplyPlayer.shared.pauseLocal()
            CCCardAudio.shared.pauseAll()
            CCHeadsetMute.shared.evaluate("已让出(\(reason))")
            CCBackgroundMic.shared.suspendForYield()
            CCNowPlaying.shared.setSystemControls(false)
        #endif

        let runNonCallProbe = startPassiveProbe && !yieldState.sawCallDuringYield && !yieldState.callActive
        let probeNote: String
        if yieldState.callActive || yieldState.sawCallDuringYield {
            probeNote = "，检测到活跃通话(CallKit)，等所有通话结束即恢复"
        } else if runNonCallProbe {
            probeNote = "，启动非电话打断兜底探测(每2s)"
        } else {
            probeNote = "，等中断结束或用户操作"
        }
        if newly {
            log("已让出音频：原因=\(reason) 模式=\(voiceMode.label)\(probeNote)")
        } else {
            log("保持已让出：原因=\(reason)\(probeNote)")
        }
        if runNonCallProbe {
            startPassiveProbeLoop()
        } else {
            passiveProbeTask?.cancel()
            passiveProbeTask = nil
        }
    }

    func handleCallStateChanged(hasActiveCall: Bool, totalCalls: Int, callJustEnded: Bool) {
        if isYielded || callJustEnded {
            log("CallKit 通话状态变化：活跃通话=\(hasActiveCall ? "有" : "无")（总计=\(totalCalls) 本次hasEnded=\(callJustEnded ? "是" : "否") 让出中=\(isYielded ? "是" : "否")）")
        }
        let decision = yieldState.updateCallState(hasActiveCall: hasActiveCall, now: Date())
        switch decision {
        case let .stayYielded(cancelPendingRestore):
            passiveProbeTask?.cancel()
            passiveProbeTask = nil
            if cancelPendingRestore {
                callEndRestoreTask?.cancel()
                callEndRestoreTask = nil
                log("CallKit 检测到新活跃通话：已取消待执行的挂断恢复缓冲")
            }
        case let .scheduleCallEndRestore(delaySec):
            passiveProbeTask?.cancel()
            passiveProbeTask = nil
            callEndRestoreTask?.cancel()
            let bufferMs = Int((delaySec * 1000).rounded())
            log("CallKit 报告所有通话已结束 → 等待 \(bufferMs)ms 音频路由切回缓冲后立刻恢复")
            callEndRestoreTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(bufferMs))
                guard let self, !Task.isCancelled else { return }
                self.callEndRestoreTask = nil
                self.executeCallEndRestore()
            }
        case .ignore:
            break
        }
    }

    func executeCallEndRestore() {
        guard isYielded, !isSessionSuspended else { return }
        let savedPaused = yieldState.pausedEntries
        let decision = yieldState.completeCallEndRestore(now: Date())
        guard case let .restoreNow(durationMs) = decision else { return }
        passiveProbeTask?.cancel()
        passiveProbeTask = nil
        callEndRestoreTask?.cancel()
        callEndRestoreTask = nil
        isYielded = false
        yieldReason = nil
        observer.setYielded(false)
        CCPlaySyncDriver.shared.setYieldSilenced(false)
        log("结束让出并恢复：触发来源=通话全部结束(CallKit) 让出时长=\(durationMs)ms 模式=\(voiceMode.label)")
        let ok = recover(reason: "通话全部结束(CallKit)", forceSyncPeripherals: true, forceActivate: true, suppressYieldOnFailure: true)
        if ok {
            resumeAfterCallEnd(savedPaused)
        } else {
            log("通话全部结束(CallKit) 首次激活未成，500ms 后补试一次以等系统电话通道彻底释放")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !self.isYielded, !self.isSessionSuspended else { return }
                let ok2 = self.recover(reason: "通话全部结束(CallKit重试)", forceSyncPeripherals: true, forceActivate: true)
                if ok2 {
                    self.resumeAfterCallEnd(savedPaused)
                }
            }
        }
    }

    func resumeAfterCallEnd(_ savedPaused: [CCAudioRecoveryRules.AudioYield.PausedEntry]) {
        let willResume = CCAudioRecoveryRules.AudioYield.shouldAutoResumePlayback(trigger: .callKitAllCallsEnded) && !savedPaused.isEmpty
        if willResume {
            let desc = savedPaused.map { "\($0.room) fid=\($0.fid) 位置=\(String(format: "%.2f", $0.pos))s" }.joined(separator: "; ")
            log("恢复后自动续播=是（来源=通话全部结束(CallKit)，\(desc)）")
            CCPlaySyncDriver.shared.resumeRoomsAfterInterrupt(savedPaused)
        } else {
            log("恢复后自动续播=否（来源=通话全部结束(CallKit)，来电前无在播房间）")
        }
    }

    func handleInterruptionEnded(shouldResume: Bool) {
        let now = Date()
        let savedPaused = yieldState.pausedEntries
        let decision = yieldState.interruptionEnded(shouldResume: shouldResume, now: now)
        switch decision {
        case let .restoreNow(durationMs):
            passiveProbeTask?.cancel()
            passiveProbeTask = nil
            callEndRestoreTask?.cancel()
            callEndRestoreTask = nil
            isYielded = false
            yieldReason = nil
            observer.setYielded(false)
            CCPlaySyncDriver.shared.setYieldSilenced(false)
            log("结束让出并恢复：触发来源=中断结束(shouldResume) 让出时长=\(durationMs)ms 模式=\(voiceMode.label)")
            recover(reason: "中断结束(shouldResume)", forceSyncPeripherals: true, forceActivate: true)
            let willResume = CCAudioRecoveryRules.AudioYield.shouldAutoResumePlayback(trigger: .interruptionEndedShouldResume) && !savedPaused.isEmpty
            if willResume {
                let desc = savedPaused.map { "\($0.room) fid=\($0.fid) 位置=\(String(format: "%.2f", $0.pos))s" }.joined(separator: "; ")
                log("恢复后自动续播=是（来源=中断结束(shouldResume)，\(desc)）")
                CCPlaySyncDriver.shared.resumeRoomsAfterInterrupt(savedPaused)
            } else {
                log("恢复后自动续播=否（来源=中断结束(shouldResume)，让出前无在播房间）")
            }
        case .stayYieldedStartProbe:
            isYielded = true
            if yieldState.callActive || yieldState.sawCallDuringYield {
                log("中断结束未带 shouldResume（电话主导中）：保持已让出，等待 CallKit 通话全部结束")
            } else {
                log("中断结束未带 shouldResume：保持已让出，启动非电话兜底探测（每 2s 检查，双 false 持续 ≥2s 安静恢复）")
                startPassiveProbeLoop()
            }
        case .notYielded:
            // 极少数未收到 began 直接收到 ended 的情况：只有带 shouldResume 且无其他 App 占音才恢复。
            let s = AVAudioSession.sharedInstance()
            if shouldResume && !s.isOtherAudioPlaying && !s.secondaryAudioShouldBeSilencedHint {
                recover(reason: "中断结束(shouldResume)", forceSyncPeripherals: true)
            } else {
                log("中断结束（非让出态，shouldResume=\(shouldResume ? "是" : "否") otherAudio=\(s.isOtherAudioPlaying ? "是" : "否")）→ 不主动抢焦")
            }
        }
    }

    func startPassiveProbeLoop() {
        passiveProbeTask?.cancel()
        let interval = CCAudioRecoveryRules.AudioYield.passiveProbeIntervalSec
        passiveProbeTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard let self, !Task.isCancelled else { return }
                guard self.isYielded, !self.isSessionSuspended else {
                    self.passiveProbeTask = nil
                    return
                }
                let s = AVAudioSession.sharedInstance()
                let other = s.isOtherAudioPlaying
                let silenced = s.secondaryAudioShouldBeSilencedHint
                let savedPaused = self.yieldState.pausedEntries
                let res = self.yieldState.pollPassive(
                    isOtherAudioPlaying: other,
                    secondarySilenced: silenced,
                    now: Date()
                )
                switch res {
                case .keepWaiting:
                    continue
                case let .quietRestore(durationMs):
                    self.passiveProbeTask = nil
                    self.callEndRestoreTask?.cancel()
                    self.callEndRestoreTask = nil
                    self.isYielded = false
                    self.yieldReason = nil
                    self.observer.setYielded(false)
                    CCPlaySyncDriver.shared.setYieldSilenced(false)
                    self.log("结束让出并恢复：触发来源=非电话兜底探测(双false持续≥2s) 让出时长=\(durationMs)ms 模式=\(self.voiceMode.label)")
                    self.recover(reason: "非电话兜底探测恢复", forceSyncPeripherals: true, forceActivate: true)
                    // 被动探测恢复绝不自动续播，保留暂停态并更新卡片为「已暂停，可继续」由用户决定
                    let willResume = CCAudioRecoveryRules.AudioYield.shouldAutoResumePlayback(trigger: .passiveProbe)
                    if !willResume, !savedPaused.isEmpty {
                        let desc = savedPaused.map { "\($0.room) fid=\($0.fid)" }.joined(separator: "; ")
                        self.log("恢复后自动续播=否（来源=非电话兜底探测，保持暂停由用户决定，已刷卡片为「已暂停，可继续」：\(desc)）")
                        CCPlaySyncDriver.shared.publishPausedCardsForRooms(savedPaused)
                    } else {
                        self.log("恢复后自动续播=否（来源=非电话兜底探测）")
                    }
                    return
                }
            }
        }
    }

    /// 仅清掉让出状态（供 `setVoiceMode` 随后直接走切档激活流用，避免重复 setActive）。
    func clearYieldStateForUserAction(source: String) {
        passiveProbeTask?.cancel()
        passiveProbeTask = nil
        callEndRestoreTask?.cancel()
        callEndRestoreTask = nil
        let savedPaused = yieldState.pausedEntries
        let ms = yieldState.reclaimByUser(now: Date()) ?? 0
        isYielded = false
        yieldReason = nil
        observer.setYielded(false)
        CCPlaySyncDriver.shared.setYieldSilenced(false)
        log("结束让出并恢复：触发来源=\(source) 让出时长=\(ms)ms 模式=\(voiceMode.label)")
        if !savedPaused.isEmpty {
            log("恢复后自动续播=否（来源=用户主动(\(source))，按现有交互逻辑处理）")
        }
    }

    /// 用户主动操作（按住说话 / 点头说话 / 外接麦开麦 / 显式播放控制）时主动把音频焦点接回。
    func reclaimIfYielded(source: String) {
        guard isYielded else { return }
        clearYieldStateForUserAction(source: source)
        guard !isSessionSuspended else { return }
        recover(reason: "用户主动(\(source))", forceSyncPeripherals: true, forceActivate: true)
    }

    func resetYieldState() {
        passiveProbeTask?.cancel()
        passiveProbeTask = nil
        callEndRestoreTask?.cancel()
        callEndRestoreTask = nil
        yieldState.reset()
        isYielded = false
        yieldReason = nil
        observer.setYielded(false)
        CCPlaySyncDriver.shared.setYieldSilenced(false)
    }

    func handleApplyFailure(errorText: String) {
        let s = AVAudioSession.sharedInstance()
        if CCAudioRecoveryRules.AudioYield.shouldYieldInsteadOfRetry(
            errorText: errorText,
            isOtherAudioPlaying: s.isOtherAudioPlaying,
            secondarySilenced: s.secondaryAudioShouldBeSilencedHint
        ) {
            enterYielded(reason: "引擎配置被占(\(CCAudioRecoveryRules.Backoff.shortError(errorText)))", startPassiveProbe: true)
            return
        }
        guard sessionGate.allowsRecovery else { return }
        // 若已经排着下一次退避重试（比如刚由 recover 触发），不重复叠加。
        guard retryTask == nil else { return }
        scheduleRecoveryRetry(reason: "引擎配置失败", errorText: errorText)
    }

    func scheduleRecoveryRetry(reason: String, errorText: String, errorCode: Int? = nil) {
        let s = AVAudioSession.sharedInstance()
        if CCAudioRecoveryRules.AudioYield.shouldYieldInsteadOfRetry(
            errorText: errorText,
            errorCode: errorCode,
            isOtherAudioPlaying: s.isOtherAudioPlaying,
            secondarySilenced: s.secondaryAudioShouldBeSilencedHint
        ) {
            enterYielded(reason: "\(reason)(\(CCAudioRecoveryRules.Backoff.shortError(errorText)))", startPassiveProbe: true)
            return
        }
        guard sessionGate.allowsRecovery else {
            cancelRecoveryRetry(clearBanner: true)
            return
        }
        let wait = recoveryState.recordFailure(reason: reason, error: errorText, now: Date())
        recoveryFailures = recoveryState.failures
        recoveryBannerTitle = recoveryState.bannerTitle
        recoveryBannerDetail = recoveryState.bannerDetail
        lastRecovery = "\(reason) → 重新激活失败（第 \(recoveryState.failures) 次，\(Int(wait))s 后重试）: \(errorText)"
        print("[CCAudioSessionPolicy] \(lastRecovery)")
        log("自愈：\(lastRecovery)")

        retryTask?.cancel()
        let nextAttempt = recoveryState.failures
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            self.recover(reason: "自动重试#\(nextAttempt)")
        }
    }

    func cancelRecoveryRetry(clearBanner: Bool) {
        retryTask?.cancel()
        retryTask = nil
        if clearBanner {
            recoveryState.cancel()
            recoveryFailures = 0
            recoveryBannerTitle = nil
            recoveryBannerDetail = nil
        }
    }

    @discardableResult
    func recover(
        reason: String,
        forceSyncPeripherals: Bool = false,
        forceActivate: Bool = false,
        suppressYieldOnFailure: Bool = false
    ) -> Bool {
        // 挂断全部 / 闲置休眠 / 已让出中：绝不自动抢回音频会话。
        guard sessionGate.allowsRecovery else {
            cancelRecoveryRetry(clearBanner: true)
            let stateLabel = disconnected ? "已挂断全部" : idleSuspended ? "闲置休眠中" : "已让给其他 App"
            lastRecovery = "\(reason) → 跳过（\(stateLabel)）"
            if isYielded {
                log("让出期间拦截激活尝试：来源=自愈(\(reason)) → 已拦下")
            } else {
                log("自愈：\(lastRecovery)")
            }
            return false
        }
        // **让出状态下什么都不做**（除非正处于激活失败退避重试中，或刚结束打断让出需要强制重新激活）。
        guard !isReleased || recoveryState.isFailing || forceActivate else {
            lastRecovery = "\(reason) → 跳过（当前是让出状态，没有东西要恢复）"
            print("[CCAudioSessionPolicy] \(lastRecovery)")
            log("自愈：\(lastRecovery)")
            return true
        }

        // 回前台 / 手动触发时先掐掉还在睡的退避定时器，避免重复触发。
        retryTask?.cancel()
        retryTask = nil

        // 主线程同步做（Chris 12-07 20:11：真要重设时没设好就该等，挪到后台反而状态不确定）。
        // 切档进行中或切档失败后自愈：一律按「当前目标档位」配，不用切档前残余的旧 `lastConfig`。
        let session = AVAudioSession.sharedInstance()
        let desiredConfig = Self.residentConfig(exclusive: isExclusiveActive, externalMic: externalMic)
        let targetConfig = (transitionState.phase.isSwitching || transitionState.phase.isFailed(for: voiceMode))
            ? desiredConfig
            : (lastConfig ?? desiredConfig)
        do {
            let needCategory = session.category != targetConfig.category
                || session.mode != targetConfig.mode
                || recoveryState.isFailing
                || transitionState.phase.isSwitching
                || transitionState.phase.isFailed(for: voiceMode)
            if needCategory {
                CCPTTTrace.mark("自愈（\(reason)）：setCategory 开始（当前 \(session.category.rawValue)/\(session.mode.rawValue)）")
                try session.setCategory(targetConfig.category, mode: targetConfig.mode, options: targetConfig.categoryOptions)
                CCPTTTrace.mark("自愈：setCategory 返回")
            }
            try? session.setPreferredIOBufferDuration(0.02)
            CCPTTTrace.mark("自愈（\(reason)）：setActive(true) 开始")
            try session.setActive(true)
            CCPTTTrace.mark("自愈：setActive(true) 返回")
            if targetConfig.category == .playAndRecord {
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            }
            observer.markActive(targetConfig)
            lastConfig = targetConfig
            isReleased = false
            let prevFailures = recoveryState.recordSuccess()
            recoveryFailures = 0
            recoveryBannerTitle = nil
            recoveryBannerDetail = nil
            let retryNote = prevFailures > 0 ? "（经 \(prevFailures) 次失败后恢复）" : ""
            lastRecovery = "\(reason) → 已重新激活\(retryNote)（引擎在跑：\(AudioManager.shared.isEngineRunning)）"
            print("[CCAudioSessionPolicy] \(lastRecovery)")
            log("自愈：\(lastRecovery)")
            // 激活恢复后同步外围音频状态（路由首选入、NowPlaying、耳机模式、后台挂麦）
            Self.followOutputForInput(session, why: "自愈(\(reason))")
            #if os(iOS)
                if forceSyncPeripherals || prevFailures > 0 || transitionState.phase.isSwitching || transitionState.phase.isFailed(for: voiceMode) {
                    CCNowPlaying.shared.setSystemControls(isExclusiveActive)
                    CCBackgroundMic.shared.exclusiveChanged(isExclusiveActive)
                    CCExternalMic.shared.routeChanged()
                    CCHeadsetMute.shared.evaluate("音频自愈恢复(\(reason))")
                    if isExclusiveActive {
                        CCBackgroundMic.shared.retryIfNeeded(reason: "音频自愈恢复(\(reason))")
                    }
                }
            #endif
            // 接通切档状态机：若正处于切档中或此前超时标了失败，立刻标记会话已应用并核对推进为「已完成 ✓」。
            if transitionState.phase.isSwitching || transitionState.phase.isFailed(for: voiceMode) {
                transitionAppliedToken = transitionState.token
                if transitionState.phase.isSwitching {
                    evaluateTransitionReadiness()
                } else {
                    evaluateTransitionRecovery(reason: "音频自愈(\(reason))")
                }
            }
            return true
        } catch {
            observer.invalidateActive()
            let nsErr = error as NSError
            if suppressYieldOnFailure {
                log("自愈（\(reason)）激活失败（暂不退回让出，等待重试）：\(error)")
                return false
            }
            scheduleRecoveryRetry(reason: reason, errorText: "\(error)", errorCode: nsErr.code)
            return false
        }
    }

    #if os(iOS)
        final class CallObserverRelay: NSObject, CXCallObserverDelegate, @unchecked Sendable {
            private let onChange: @Sendable (Bool, Int, Bool) -> Void

            init(onChange: @escaping @Sendable (Bool, Int, Bool) -> Void) {
                self.onChange = onChange
                super.init()
            }

            nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
                let calls = callObserver.calls
                let hasActive = calls.contains { !$0.hasEnded }
                onChange(hasActive, calls.count, call.hasEnded)
            }
        }
    #endif

}
#endif
