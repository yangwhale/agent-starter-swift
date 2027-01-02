#if os(iOS)
import AVFAudio
import Foundation
import LiveKit

extension CCAudioSessionPolicy {
    // MARK: - 观察者

    /// 引擎每次开/关都会带着「现在在不在放音、在不在录音」调进来。
    ///
    /// ⚠️ **每个方法都必须把调用传给 `next`**，否则后面的 mixer 收不到，
    /// 音频直接没了。协议默认实现会转发，我们重写的这两个要自己转。
    final class Observer: AudioEngineObserver, @unchecked Sendable {
        var next: (any AudioEngineObserver)?
        /// `(文案, 在不在录音, 是不是让出状态, 这次算出来的配置)`
        ///
        /// ⚠️ **`released` 必须是独立的一位，不能用「config 是 nil」去推** ——
        /// 配置失败那条路 config 也是 nil，但那不是让出状态，
        /// 那种时候恰恰需要自愈去救。两件事挤在一个信号里迟早混。
        var onApply: ((String, Bool, Bool, AudioSessionConfiguration?) -> Void)?
        /// 配置 / `setActive(true)` 失败时通知外层安排退避重试。
        var onApplyFailure: ((String) -> Void)?

        func engineWillEnable(_ engine: AVAudioEngine,
                              isPlayoutEnabled: Bool,
                              isRecordingEnabled: Bool) -> Int
        {
            apply(isPlayoutEnabled: isPlayoutEnabled, isRecordingEnabled: isRecordingEnabled)
            return next?.engineWillEnable(engine,
                                          isPlayoutEnabled: isPlayoutEnabled,
                                          isRecordingEnabled: isRecordingEnabled) ?? 0
        }

        func engineWillStart(_ engine: AVAudioEngine,
                             isPlayoutEnabled: Bool,
                             isRecordingEnabled: Bool) -> Int
        {
            // 静音模式 .restart 下，开/关麦是「引擎重启」而不是「引擎开关」，
            // 有些路径只走到 willStart。两处都配一次，`apply` 自己会去重。
            apply(isPlayoutEnabled: isPlayoutEnabled, isRecordingEnabled: isRecordingEnabled)
            return next?.engineWillStart(engine,
                                         isPlayoutEnabled: isPlayoutEnabled,
                                         isRecordingEnabled: isRecordingEnabled) ?? 0
        }

        func engineDidDisable(_ engine: AVAudioEngine,
                              isPlayoutEnabled: Bool,
                              isRecordingEnabled: Bool) -> Int
        {
            // 先让下游收拾完自己的东西，再去停 session —— 反过来的话
            // mixer 还在往一个已经失效的 session 上写。
            let result = next?.engineDidDisable(engine,
                                                isPlayoutEnabled: isPlayoutEnabled,
                                                isRecordingEnabled: isRecordingEnabled) ?? 0
            apply(isPlayoutEnabled: isPlayoutEnabled, isRecordingEnabled: isRecordingEnabled)
            return result
        }

        // MARK: -

        private var lastKey: String?
        /// 引擎最近一次报上来的放音 / 录音状态。切耳机模式时要按它原样重算一遍。
        private var last: (playout: Bool, recording: Bool)?
        /// 耳机控制模式。从主线程写、从音频线程读 —— 跟 `apply` 共用一把锁。
        private var headsetControl = true
        /// 正在录一段按住说话（`CCVoiceNote`）。为真时就算引擎没在录，也要能录的类别。
        private var voiceNote = false
        /// App 在前台（只用于日志；会话不跟前后台变）。
        private var foreground = false
        /// 最近一次 setActive(true) 用的配置。同一套已经激活着就不再碰会话。释放时清空。
        private var activeKey: String?
        /// 会话挂起态（闲置休眠 或 挂断全部）：引擎闲着时交还会话，不常驻。
        private var sessionSuspended = false
        private var suspendLabel = "闲置休眠"
        /// 已让给其他 App（如微信输入法 / 来电）：为真时引擎回调绝不触发 setCategory / setActive(true)。
        private var yielded = false
        /// 插着外接麦（`CCExternalMic`）：独占时用 `voiceNoteExternalMic`（不带 HFP）。
        private var externalMic = false

        private let lock = NSLock()

        func engineFlags() -> (playout: Bool, recording: Bool)? {
            lock.lock()
            defer { lock.unlock() }
            return last
        }

        /// 切模式：记下新值，并且**如果正在放音就立刻重设类别**（清掉去重键再算一遍）。
        /// 按住说话开始 / 结束。跟 `setHeadsetControl` 同一个做法：记下、清去重键、按引擎
        /// 最近一次的状态立刻重算。引擎还没报过状态时按「两边都不要」算 ——
        /// 开始时于是会激活一个能录的会话，结束时把它释放掉。
        func setVoiceNote(_ on: Bool) {
            lock.lock()
            voiceNote = on
            lastKey = nil
            let state = last ?? (playout: false, recording: false)
            lock.unlock()
            apply(isPlayoutEnabled: state.playout, isRecordingEnabled: state.recording)
        }

        /// 只记日志：前后台切换时会话 / 路由是什么样（会话本身不跟前后台变）。
        func setForeground(_ on: Bool) {
            lock.lock()
            foreground = on
            lock.unlock()
            let s = AVAudioSession.sharedInstance()
            let outs = s.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
            let ins = s.currentRoute.inputs.map(\.portType.rawValue).joined(separator: ",")
            CCPTTTrace.mark("\(on ? "回前台" : "进后台")：会话 \(s.category.rawValue)/\(s.mode.rawValue) 出=\(outs) 入=\(ins) 采样率=\(Int(s.sampleRate))")
        }

        /// 自愈刚按这套配置激活过：记下来，引擎下一次报状态时不用再重设。
        func markActive(_ config: AudioSessionConfiguration?) {
            guard let config else { return }
            lock.lock()
            activeKey = "\(config.category.rawValue)|\(config.mode.rawValue)|\(config.categoryOptions.rawValue)"
            lock.unlock()
        }

        /// 会话被系统停掉（打断）之后调：忘掉「已经按某套配置激活着」，下次 apply 重新激活。
        func invalidateActive() {
            lock.lock()
            activeKey = nil
            lastKey = nil
            lock.unlock()
        }

        /// 进 / 出「已让出」态：让出期间屏蔽引擎回调的自动 setActive(true)，防止抢回其他 App 焦点。
        func setYielded(_ on: Bool) {
            lock.lock()
            yielded = on
            activeKey = nil
            lastKey = nil
            lock.unlock()
        }

        /// 进 / 出挂起态（闲置休眠 或 挂断全部）。
        /// `forceIfEngineStopped`：挂断全部后若引擎已停但 `last` 还留着旧的 `playout=true`，按 `(false, false)` 立刻交还。
        func setSessionSuspended(_ on: Bool, label: String, forceIfEngineStopped: Bool = false) {
            lock.lock()
            sessionSuspended = on
            suspendLabel = label
            lastKey = nil
            if !on { activeKey = nil }    // 交还过了：醒来必须重新 setActive(true)，别被「已激活」挡住
            let state: (playout: Bool, recording: Bool) = (on && forceIfEngineStopped)
                ? (playout: false, recording: false)
                : (last ?? (playout: false, recording: false))
            lock.unlock()
            apply(isPlayoutEnabled: state.playout, isRecordingEnabled: state.recording)
        }

        /// 外接麦插 / 拔（见外层 `setExternalMic`）。做法同 `setHeadsetControl`。
        func setExternalMic(_ on: Bool) {
            lock.lock()
            guard externalMic != on else { lock.unlock(); return }
            externalMic = on
            lastKey = nil
            let state = last ?? (playout: false, recording: false)
            lock.unlock()
            apply(isPlayoutEnabled: state.playout, isRecordingEnabled: state.recording)
        }

        @discardableResult
        func setHeadsetControl(_ on: Bool) -> (ok: Bool, errorText: String?) {
            lock.lock()
            headsetControl = on
            lastKey = nil
            // 引擎还没报过状态也要立刻算一遍：开着时会话要常驻（按住说话零切换），
            // 不能等到 bot 第一次开口。关着且引擎闲着，这一遍就是释放。
            let state = last ?? (playout: false, recording: false)
            lock.unlock()
            return apply(isPlayoutEnabled: state.playout, isRecordingEnabled: state.recording)
        }

        @discardableResult
        private func apply(isPlayoutEnabled: Bool, isRecordingEnabled: Bool) -> (ok: Bool, errorText: String?) {
            lock.lock()
            defer { lock.unlock() }
            last = (isPlayoutEnabled, isRecordingEnabled)
            // 去重键带上模式：同一个放音状态、模式变了，也要重设。
            // 前后台**不进**去重键：会话只跟「耳机控制」开关绑定，不跟前后台绑定（Chris 12-07 18:40）。
            let key = "\(isPlayoutEnabled)-\(isRecordingEnabled)-\(headsetControl)-\(voiceNote)-\(sessionSuspended)-\(yielded)-\(externalMic)"
            guard key != lastKey else { return (true, nil) }   // 同一个状态别反复 setCategory
            lastKey = key

            // 已让给其他 App：除非用户主动按住说话（voiceNote），否则绝不自动 setCategory / setActive 抢焦点。
            if yielded, !voiceNote {
                report("让出期间拦截激活尝试：来源=LiveKit引擎回调(playout=\(isPlayoutEnabled) rec=\(isRecordingEnabled)) → 已拦下", capturing: false, released: true)
                return (true, nil)
            }

            let session = AVAudioSession.sharedInstance()

            // 挂断全部 / 闲置休眠：引擎闲着就交还会话（`.notifyOthersOnDeactivation`），把音频还给别的 App。
            // 引擎还在放 / 录（房间还没断干净）就等 `engineDidDisable` 带着「都不要」再进来，或由兜底重试触发。
            if sessionSuspended, !isPlayoutEnabled, !isRecordingEnabled, !voiceNote {
                do {
                    try session.setActive(false, options: .notifyOthersOnDeactivation)
                    activeKey = nil
                    report("\(suspendLabel) → 交还音频会话（setActive false）", capturing: false, released: true)
                    return (true, nil)
                } catch {
                    // 多半是还有 I/O 在跑（别的播放器或 WebRTC 还没停净）。清去重键以便下一次回调或兜底重试再交还。
                    lastKey = nil
                    report("⚠️ \(suspendLabel)：交还音频会话失败 \(error.localizedDescription)", capturing: false, released: true)
                    return (false, "\(error)")
                }
            }

            // 2026-12-07 19:06 Chris 拍板：两种模式**都常驻**一个可录的 playAndRecord 会话，引擎闲着也不释放；
            // 进后台 / 锁屏 / 回前台都不碰会话，只在「独占音频」开关切换那一刻换一次配置。
            // 麦克风平时不采集（类别是 playAndRecord 不等于输入在跑，橙点只在 record() 后亮）。
            //   开（独占）：voiceNoteResident —— 不混音，占 Now Playing / 耳机按键
            //   关（共享）：voiceNoteTransient —— 带 mixWithOthers，不抢别的 App 的音频、不占 Now Playing
            // 按住说话按下两种模式都只剩 record()。（原来「关」时放掉会话、按下才切，setCategory 要 4 秒。）
            // 麦克风常开（连语音助手）时用 SDK 的通话配置；其余情况按「独占音频」开关二选一。
            let config: AudioSessionConfiguration = isRecordingEnabled
                ? (AudioManager.shared.audioSession.isSpeakerOutputPreferred
                    ? .playAndRecordSpeaker : .playAndRecordReceiver)
                : (CCPowerTest.current.noVP && !voiceNote) ? AudioSessionConfiguration.playback
                : CCAudioSessionPolicy.residentConfig(exclusive: headsetControl, externalMic: externalMic)

            do {
                // 类别 / 模式 / 选项都没变就不再 setCategory —— 运行中的引擎被重设一次类别
                // 就要重配路由（按住说话「按下 3 秒才变绿」的嫌疑之一）。
                // ⚠️ 只比类别和模式，**不比选项**：系统读回来的 categoryOptions 会被规整
                // （比如当前路由不支持时去掉 bluetoothHighQualityRecording），跟我们设的对不上，
                // 原来每次都判成「变了」而重设一遍类别 —— 回前台那次没人按也跑起来、
                // 耗时 2.85 s 的 setCategory 很可能就是这个。我们设过什么记在 activeKey 里。
                let same = session.category == config.category && session.mode == config.mode
                // 已经按这套配置激活过了（预热常驻时按下 / 松手都走到这里）：什么都不碰。
                // Chris 16:30：「按下时不要切换任何东西」。
                let cfgKey = "\(config.category.rawValue)|\(config.mode.rawValue)|\(config.categoryOptions.rawValue)"
                if same, activeKey == cfgKey {
                    report("\(isRecordingEnabled ? "录音中" : voiceNote ? "按住说话录一段" : "只放音")（会话已就绪，不切）",
                           capturing: isRecordingEnabled, released: false, config: config)
                    return (true, nil)
                }
                // 我们这次要的跟上次设的不一样（比如切「独占音频」只差一个混音选项），或者类别 / 模式被
                // 别人改了，才 setCategory。
                if !same || activeKey != cfgKey {
                    CCPTTTrace.mark("setCategory 开始 → \(config.category.rawValue)/\(config.mode.rawValue)（当前 \(session.category.rawValue)/\(session.mode.rawValue)，\(Thread.isMainThread ? "⚠️ 主线程" : "后台线程")，放音=\(isPlayoutEnabled) 录音=\(isRecordingEnabled)）")
                    try session.setCategory(config.category,
                                            mode: config.mode,
                                            options: config.categoryOptions)
                    CCPTTTrace.mark("setCategory 返回")
                }
                // WebRTC 想要 20 ms 的 IO 缓冲。SDK 自己管类别时也会设这一句，
                // 我们接管了就得跟着设 —— 不设的话某些机器会协商出更大的缓冲，
                // 报 kAudioUnitErr_TooManyFramesToProcess (-10874)。
                try session.setPreferredIOBufferDuration(0.02)
                CCPTTTrace.mark("setActive(true) 开始")
                try session.setActive(true)
                CCPTTTrace.mark("setActive(true) 返回")
                activeKey = cfgKey
                if config.category == .playAndRecord {
                    // 录音期间 iOS 默认压掉触感和系统声音 —— 按住说话变绿那一下就会不震。
                    try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                }
                if config === CCAudioSessionPolicy.voiceNoteResident || config === CCAudioSessionPolicy.voiceNoteTransient
                    || config === CCAudioSessionPolicy.voiceNoteExternalMic
                {
                    CCAudioSessionPolicy.followOutputForInput(session, why: "会话配好")
                }
                report("\(isRecordingEnabled ? "录音中" : voiceNote ? "按住说话录一段" : "只放音") → \(config.category.rawValue)",
                       capturing: isRecordingEnabled, released: false, config: config)
                return (true, nil)
            } catch {
                // 配置失败：必须清去重键与激活态，否则后续同状态 apply 会被静默吞掉；并通知外层走指数退避重试。
                lastKey = nil
                activeKey = nil
                report("配置失败: \(error)", capturing: false)
                onApplyFailure?("\(error)")
                return (false, "\(error)")
            }
        }

        private func report(_ text: String, capturing: Bool,
                            released: Bool = false,
                            config: AudioSessionConfiguration? = nil) {
            print("[CCAudioSessionPolicy] \(text)")
            onApply?(text, capturing, released, config)
        }
    }
}
#endif
