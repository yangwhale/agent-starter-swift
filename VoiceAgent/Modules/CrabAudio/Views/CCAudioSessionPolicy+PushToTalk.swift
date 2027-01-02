#if os(iOS)
import AVFAudio
import Foundation
import LiveKit
import UIKit

extension CCAudioSessionPolicy {
    // MARK: - 按住说话：录一段（`CCVoiceNote`）

    /// 按住说话能录的会话配置，两份只差一个 `.mixWithOthers`：
    ///
    /// - `.playAndRecord`：不然 `AVAudioRecorder` 录不到东西（只放音时会话是 `.playback`）。
    /// - **从「正在听的那个设备」的麦克风录**（Chris 12-07 16:36 / 16:41）：戴 AirPods 就用
    ///   AirPods 的麦，外放就用手机的麦。所以带 `.allowBluetoothHFP`（蓝牙耳机的麦才进得来），
    ///   iOS 26 起再带 `.bluetoothHighQualityRecording`（支持的 AirPods 走高质量双向链路，
    ///   不支持的设备退回 HFP）。代价：退回 HFP 时耳机输出降成通话窄带 —— Chris 16:39 认了
    ///   （App 播的主要是 TTS 语音）。
    /// - 输入跟着输出走：`followOutputForInput`（只在不一致时设一次 preferredInput）。
    ///   插着外接麦时独占改用 `voiceNoteExternalMic`（不带 HFP，耳机只出声），见下面那份的注释。
    /// - `.allowBluetoothA2DP`：不支持 HFP 的纯输出设备照样能放。
    /// - `.defaultToSpeaker`：没戴耳机时 bot 的声音别跑到听筒去。
    /// - `mode: .default`：保留系统自动增益（Chris 16:28：不要 measurement）。客户端不判静音，
    ///   静音交给服务端 chirp_3。
    ///
    /// **常驻**那份（耳机控制开着）不混音 —— 要当 Now Playing、收耳机按键；因为常驻，
    /// 蓝牙链路一直待在可录的模式上，按下不用再从 A2DP 切 HFP（那一切要好几百毫秒到秒级）。
    /// **临时**那份（耳机控制关着，按下才切）带混音 —— 不打断别的 App（比如语音输入法）。
    nonisolated static let recordOptions: AVAudioSession.CategoryOptions = {
        var o: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP, .allowBluetoothHFP, .allowAirPlay]
        #if os(iOS)
            o.insert(.bluetoothHighQualityRecording)
        #endif
        return o
    }()
    nonisolated static let voiceNoteResident = AudioSessionConfiguration(
        category: .playAndRecord, categoryOptions: recordOptions, mode: .default)
    /// **外接麦模式**（独占开着、插着外接麦）用的常驻会话：同 `voiceNoteResident`，
    /// 只是**不带 `.allowBluetoothHFP` / `.bluetoothHighQualityRecording`**（Chris 12-21 17:35：
    /// 「麦克风只走外接麦这一路，出声还是走耳机」）。
    ///
    /// 文档：两个蓝牙选项都带时同一设备 HFP 优先成对接入（入＝出＝耳机）；只带 A2DP 时
    /// A2DP 设备是「输出，录音走类别该用的输入」。所以去掉 HFP 以后耳机只出声，
    /// 输入落到外接麦，`setPreferredInput(USB)` 不再拆耳机链路。`.defaultToSpeaker` 只在没别的
    /// 输出时把声音放到扬声器（没戴耳机照旧外放）。为什么改：见 `CCInputPickRules` 开头 12-21 17:32 那节。
    nonisolated static let voiceNoteExternalMic = AudioSessionConfiguration(
        category: .playAndRecord,
        categoryOptions: [.defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay],
        mode: .default)
    /// **共享模式（独占音频关）只用手机自己的麦，耳机照常放**（Chris 2026-12-08 16:06）：
    /// 「按一下就走手机麦克风采集，不打断耳机上的播放，飞书语音输入法的问题是它会把播放也抢走」。
    ///
    /// 做法是**不带 `.allowBluetoothHFP` / `.bluetoothHighQualityRecording`**：只允许 A2DP 的话，
    /// 蓝牙耳机只能当输出（A2DP 是单向的），输入自然落到机身麦；耳机一直待在 A2DP 高音质上，
    /// 不会为了录音切到通话模式（那一切就是「播放被抢走 / 变窄带」）。再加 `.mixWithOthers`：
    /// 别的 App 的声音照放。独占模式（`voiceNoteResident`）不变，仍从正在听的设备（AirPods）录。
    nonisolated static let voiceNoteTransient = AudioSessionConfiguration(
        category: .playAndRecord,
        categoryOptions: [.defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay, .mixWithOthers],
        mode: .default)

    /// 让输入跟着输出走：插着外接麦（USB / Lightning / 线路输入）一律用它（Chris 12-21）；
    /// 否则输出在蓝牙耳机上就用那个耳机的麦，输出在机身（外放 / 听筒）就用机身麦。
    /// 已经一致就什么都不做 —— 设一次 preferredInput 就是一次路由变化。线程安全（只碰会话单例）。
    /// 输入端口 → `CCInputPickRules.Kind`。外接麦开关（`CCExternalMic`）判「插着没有」也用这一份。
    nonisolated static func inputKind(_ p: AVAudioSession.Port) -> CCInputPickRules.Kind {
        switch p {
        case .builtInMic: .builtIn
        case .headsetMic: .wiredHeadset
        case .usbAudio, .lineIn: .external
        case .bluetoothHFP: .bluetooth
        default: .other
        }
    }

    /// 输入选择的状态机（`CCInputPickRules.Guard`）：推外接麦把耳机拽走过就撤回、记住、不再推。
    /// 主线程（路由变化）和音频线程（`Observer.apply`）都会调，用锁隔开。
    nonisolated(unsafe) private static let inputLock = NSLock()
    nonisolated(unsafe) private static var inputGuard = CCInputPickRules.Guard()
    /// 蓝牙 HFP 多设备优先选有喇叭耳机（AirPods 优先于大疆蓝牙麦）状态机，共用 `inputLock`。
    nonisolated(unsafe) private static var bluetoothGuard = CCInputPickRules.BluetoothHFP.Guard()
    /// 上一条「本来想推外接麦但没推」的原因：变了才记，路由变化一多不刷屏。
    nonisolated(unsafe) private static var lastKeepReason: String?
    /// 上一条蓝牙 HFP 选择日志摘要：避免同一路由连续多次回调刷屏，但候选/选法/原因一变立刻记。
    nonisolated(unsafe) private static var lastBluetoothSummary: String?

    /// - Parameter why: 谁叫的（「路由变化 reason=1」「会话配好」），写进日志好还原现场。
    nonisolated static func followOutputForInput(_ session: AVAudioSession = .sharedInstance(), why: String) {
        guard session.category == .playAndRecord else { return }
        // 选哪类输入交给纯规则（有测试）：`CCInputPickRules.Guard` 包着 `want` ——
        // 插着外接麦就推它，但不在 HFP 输出上推、推完把耳机拽走了就撤回（Chris 12-21 17:32）。
        let kind = inputKind
        func output(_ p: AVAudioSession.Port) -> CCInputPickRules.Output {
            switch p {
            case .bluetoothHFP: .bluetoothHFP
            case .bluetoothA2DP, .bluetoothLE: .bluetooth
            case .builtInSpeaker: .speaker
            case .builtInReceiver: .receiver
            case .headphones: .headphones
            default: .other
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let route = session.currentRoute
        let inputs = session.availableInputs ?? []
        let availableKinds = inputs.map { kind($0.portType) }
        let shared = session.categoryOptions.contains(.mixWithOthers)
        let allowsHFP = session.categoryOptions.contains(.allowBluetoothHFP)
        let hasExternal = availableKinds.contains(.external)
        let outPort = route.outputs.first.map { CCInputPickRules.Port(output($0.portType), $0.uid) }
        let outName = route.outputs.first.map { "\($0.portType.rawValue)「\($0.portName)」" } ?? "?"
        let (decision, keepChanged): (CCInputPickRules.Decision, Bool) = inputLock.withLock {
            let d = inputGuard.decide(now: now,
                                      output: outPort,
                                      current: route.inputs.first.map { kind($0.portType) },
                                      available: availableKinds,
                                      shared: shared)
            var changed = false
            if case let .keep(r) = d {
                changed = r != nil && r != lastKeepReason
                lastKeepReason = r
            } else {
                lastKeepReason = nil
            }
            return (d, changed)
        }
        let mode = shared ? "共享" : "独占"

        // ⭐ 蓝牙 HFP 多设备优先选有喇叭耳机（AirPods 优先于无喇叭蓝牙麦如 DJI Mic Mini 2，Chris 12-28 13:45）。
        // 只在「非共享 + 未插 USB 外接麦 + 会话允许 HFP」下接管蓝牙 HFP 选择，USB-C 外接麦逻辑保持不变。
        if !shared && !hasExternal && allowsHFP {
            let hfpPorts = inputs.filter { $0.portType == .bluetoothHFP }
            let hfpCandidates = hfpPorts.map { CCInputPickRules.BluetoothHFP.Candidate(uid: $0.uid, name: $0.portName) }
            let curHFP = route.inputs.first(where: { $0.portType == .bluetoothHFP }).map {
                CCInputPickRules.BluetoothHFP.Candidate(uid: $0.uid, name: $0.portName)
            }
            let curOutBTUID = route.outputs.first(where: {
                $0.portType == .bluetoothHFP || $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE
            })?.uid
            let wantBT: Bool = {
                if case .set(.bluetooth) = decision { return true }
                return false
            }()
            if !hfpCandidates.isEmpty || curHFP != nil {
                let (btOutcome, summaryChanged): (CCInputPickRules.BluetoothHFP.Outcome, Bool) = inputLock.withLock {
                    let o = bluetoothGuard.evaluate(
                        now: now,
                        candidates: hfpCandidates,
                        currentInput: curHFP,
                        preferredInputUID: session.preferredInput?.uid,
                        currentOutputUID: curOutBTUID,
                        wantBluetoothInput: wantBT
                    )
                    let changed = o.summary != lastBluetoothSummary
                    lastBluetoothSummary = o.summary
                    return (o, changed)
                }
                if btOutcome.notice != .none {
                    let noticeAction = btOutcome.notice
                    Task { @MainActor in CCAudioSessionPolicy.shared.handleMicOnlyNotice(noticeAction) }
                }
                switch btOutcome.action {
                case let .setPreferred(target, _):
                    if let wantPort = hfpPorts.first(where: { $0.uid == target.uid }) {
                        do {
                            try session.setPreferredInput(wantPort)
                            CCPTTTrace.mark("输入选择（\(mode)，\(why)）：出=\(outName) \(btOutcome.summary) → 已设首选入「\(wantPort.portName)」")
                        } catch {
                            inputLock.withLock {
                                let curMicOnly = curHFP.flatMap {
                                    CCInputPickRules.BluetoothHFP.isMicOnlyName($0.name) ? $0.uid : nil
                                }
                                bluetoothGuard.recordFailure(now: now, currentMicOnlyUID: curMicOnly)
                            }
                            CCPTTTrace.mark("⚠️ 输入选择设不上（\(why)）：\(btOutcome.summary) 错误=\(error.localizedDescription)")
                        }
                    }
                    return
                case .keep:
                    if summaryChanged {
                        CCPTTTrace.mark("输入选择（\(mode)，\(why)）：出=\(outName) \(btOutcome.summary)")
                    }
                    // 若外层本来想切 `.bluetooth`（例如刚进独占），此处由蓝牙规则决定不动（去抖/达上限/已有结论），
                    // 不再落下去盲选 `inputs.first`（避免盲选到大疆无喇叭麦）。
                    if wantBT { return }
                }
            }
        } else {
            let noticeAction: CCInputPickRules.BluetoothHFP.NoticeAction = inputLock.withLock {
                lastBluetoothSummary = nil
                return bluetoothGuard.resetForNonHFP()
            }
            if noticeAction != .none {
                Task { @MainActor in CCAudioSessionPolicy.shared.handleMicOnlyNotice(noticeAction) }
            }
        }

        switch decision {
        case let .keep(reason):
            if keepChanged, let reason { CCPTTTrace.mark("输入选择（\(mode)，\(why)）：不动 —— \(reason)") }
        case let .set(k):
            guard let want = inputs.first(where: { kind($0.portType) == k }) else { return }
            do {
                try session.setPreferredInput(want)
                CCPTTTrace.mark("输入选择（\(mode)，\(why)）：出=\(outName) → 首选入设为 \(want.portType.rawValue)「\(want.portName)」")
            } catch {
                CCPTTTrace.mark("⚠️ 输入选择设不上（\(why)）：\(error.localizedDescription)")
            }
        case let .retract(reason):
            do {
                try session.setPreferredInput(nil)
                CCPTTTrace.mark("⚠️ 输入选择（\(mode)，\(why)）：撤回首选入（\(reason)）。插着外接麦期间这副耳机上不再推外接麦，以用户选的输出为准")
            } catch {
                CCPTTTrace.mark("⚠️ 输入选择撤回失败（\(why)）：\(error.localizedDescription)")
            }
        }
    }


    /// 开始录一段之前调：把会话切到能录的配置。返回会话此刻是不是 `.playAndRecord`。
    ///
    /// **接管了会话时不自己 setCategory**，而是告诉观察者「现在要录」—— 否则引擎下一次
    /// 报状态（比如 bot 开始说话）时观察者会按「只放音」把类别切回 `.playback`，
    /// 录音当场哑掉。让唯一管类别的那个人知道这件事，比两个人抢着设可靠。
    /// **主线程同步做**（Chris 12-07 20:11：真变了需要重设时，没设好就该等；挪到后台反而状态不确定）。
    /// fbd043d 曾把这些挪到后台串行队列，那是为了绕开「独占音频」关时按下要 setCategory 4 秒；
    /// 现在两种模式都常驻，按下本来就不切会话（观察者判断「已按这套激活着」直接返回），
    /// 只有切开关那一下会重设。
    ///
    /// 开始录一段之前调。返回会话此刻是不是 `.playAndRecord`。（签名还是 async，调用方不用改。）
    ///
    /// **接管了会话时不自己 setCategory**，而是告诉观察者「现在要录」—— 让唯一管类别的那个人
    /// 知道这件事，比两个人抢着设可靠。
    func beginVoiceNote() async -> Bool {
        if isYielded {
            reclaimIfYielded(source: "按住说话")
        }
        let session = AVAudioSession.sharedInstance()
        CCPTTTrace.mark("会话：开始确认可录（当前 \(session.category.rawValue)/\(session.mode.rawValue)）")
        if installed {
            observer.setVoiceNote(true)
        } else {
            let c = CCAudioSessionPolicy.voiceNoteTransient
            do {
                try session.setCategory(c.category, mode: c.mode, options: c.categoryOptions)
                try session.setActive(true)
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            } catch {
                CCPTTTrace.mark("⚠️ 按住说话：配会话失败 \(error.localizedDescription)")
            }
        }
        let ok = session.category == .playAndRecord
        CCPTTTrace.mark("会话：确认完（\(ok ? "可录" : "⚠️ 不可录 \(session.category.rawValue)")）")
        return ok
    }

    /// 录完（或放弃）之后调。接管时由观察者按引擎当下的状态重算一遍（两种模式都常驻，
    /// 一般什么都不用做）；没接管时退回 SDK 那份只放音配置。
    func endVoiceNote() {
        if installed {
            observer.setVoiceNote(false)
        } else {
            let c = AudioSessionConfiguration.playback
            try? AVAudioSession.sharedInstance().setCategory(c.category, mode: c.mode, options: c.categoryOptions)
        }
        CCPTTTrace.mark("会话：交还")
    }

    /// 进 / 出闲置休眠。进：引擎此刻要是已经停了（房间都断了）就立刻交还；还在跑的话等它停下
    /// （`engineDidDisable` 会再走一遍 `apply`）。出：清去重键，按引擎最近一次的状态重算 ——
    /// 闲着就是把常驻会话重新激活（按住说话零等待、耳机按键要靠它）。
    func setIdleSuspended(_ on: Bool) {
        guard on != idleSuspended else { return }
        idleSuspended = on
        if on {
            cancelRecoveryRetry(clearBanner: true)
            resetYieldState()
        }
        log("闲置休眠 → \(on ? "进（交还音频会话）" : "出（恢复常驻会话）")")
        #if os(iOS)
            CCHeadsetMute.shared.evaluate(on ? "闲置休眠进" : "闲置休眠出")
        #endif
        guard installed else {
            if isSessionSuspended { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
            return
        }
        observer.setSessionSuspended(isSessionSuspended, label: disconnected ? "挂断全部" : "闲置休眠", forceIfEngineStopped: !AudioManager.shared.isEngineRunning)
    }

    /// 休眠中再试一次交还（第一次可能因为房间还没断干净、I/O 还在跑被拒）。不在休眠就什么都不做。
    func retryIdleRelease() {
        guard idleSuspended, installed else { return }
        observer.setSessionSuspended(true, label: "闲置休眠", forceIfEngineStopped: !AudioManager.shared.isEngineRunning)
    }

    /// 「挂断全部」第一步（断房间之前调）：撤掉独占音频 / 无手模式一的实际占用，但**保留用户开关设置**，
    /// 重新连接（`resumeFromDisconnect`）时自动按原开关恢复。
    func prepareDisconnect() {
        disconnectReleaseTask?.cancel()
        disconnectReleaseTask = nil
        cancelTransitionTasks()
        transitionState.cancel()
        Self.writeLatestSwitchToken(transitionState.token)
        transitionPhase = .idle
        cancelRecoveryRetry(clearBanner: true)
        resetYieldState()
        disconnected = true
        log("挂断全部 → 暂停语音常开与头部控制效果（保留配置：模式=\(voiceMode.label) 手势(\(gestureTogglesSummary))）")
        #if os(iOS)
            // 先退耳机静音手势模式（取消系统静音、停后台挂麦的耳机模式）
            CCHeadsetMute.shared.evaluate("挂断全部")
            // 停后台挂麦引擎（含外接麦/场景挂麦及重试）
            CCBackgroundMic.shared.suspendForDisconnect()
            // 撤 NowPlaying 卡片并禁用全部远程命令
            CCNowPlaying.shared.setSystemControls(false)
        #endif
    }

    /// 「挂断全部」第二步（全部房间 `session.end()` 之后调）：停掉引擎后调
    /// `setActive(false, options: .notifyOthersOnDeactivation)` 把音频会话还给别的 App，并带兜底重试。
    func releaseForDisconnect() {
        guard disconnected else { return }
        if installed {
            observer.setHeadsetControl(false)
            observer.setSessionSuspended(true, label: "挂断全部", forceIfEngineStopped: !AudioManager.shared.isEngineRunning)
        } else {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                isReleased = true
                log("挂断全部 → 交还音频会话（setActive false）")
            } catch {
                log("⚠️ 挂断全部：交还音频会话失败 \(error.localizedDescription)")
            }
        }
        // 兜底：断房后 WebRTC 引擎停 I/O 可能有异步尾巴，按固定间隔补交还。
        disconnectReleaseTask?.cancel()
        disconnectReleaseTask = Task { @MainActor [weak self] in
            var prev: TimeInterval = 0
            for delay in CCAudioRecoveryRules.disconnectReleaseFallbackDelays {
                let step = max(0, delay - prev)
                prev = delay
                try? await Task.sleep(for: .seconds(step))
                guard let self, !Task.isCancelled, self.disconnected else { return }
                self.retryDisconnectRelease()
            }
            self?.disconnectReleaseTask = nil
        }
    }

    /// 挂断全部后补试一次交还音频会话（若仍挂断且上次被运行中的 I/O 挡住）。
    func retryDisconnectRelease() {
        guard disconnected, installed else { return }
        observer.setSessionSuspended(true, label: "挂断全部", forceIfEngineStopped: !AudioManager.shared.isEngineRunning)
    }

    /// 重新连接（`CCRooms.startAll()`）时调：取消挂断释放态，按用户保存的开关状态恢复音频会话、NowPlaying、耳机模式与后台挂麦。
    func resumeFromDisconnect() {
        guard disconnected else { return }
        disconnectReleaseTask?.cancel()
        disconnectReleaseTask = nil
        disconnected = false
        log("重新连接 → 按原模式恢复音频会话（模式=\(voiceMode.label) 生效常开=\(isExclusiveActive ? "开" : "关") 生效头控=\(isHeadControlActive ? "开" : "关") 手势(\(gestureTogglesSummary))）")
        if installed {
            observer.setSessionSuspended(isSessionSuspended, label: "闲置休眠")
        }
        syncExclusiveAudio(reason: "重新连接")
        #if os(iOS)
            CCExternalMic.shared.routeChanged()
            CCBackgroundMic.shared.retryIfNeeded(reason: "重新连接")
        #endif
    }

    /// App 进前台 / 后台。**只记日志**（会话 / 路由在那一刻是什么样），会话本身只跟「独占音频」开关绑定。
    func setForeground(_ on: Bool) {
        guard installed else { return }
        observer.setForeground(on)
    }

    /// 把静音模式**重新按回 `.restart`**。
    ///
    /// ## ⭐ 这是「加第二个房间就抢麦」的真因
    ///
    /// SDK 的 `LocalMedia.observeDevices()` 里有这么一句（2.17.0 第 114 行）：
    ///
    /// ```swift
    /// try? AudioManager.shared.set(microphoneMuteMode: .inputMixer) // don't play mute sound effect
    /// ```
    ///
    /// 而 `.inputMixer` 是什么，SDK 自己的文档注释写得清清楚楚：
    ///
    /// > Simply mutes the output of the input mixer.
    /// > **The mic indicator remains on**, and the internal `AVAudioEngine`
    /// > continues running without reconfiguration.
    ///
    /// ⇒ **「闭麦」在这个模式下只是把输入调成静音 —— 麦克风一直开着，灯一直亮。**
    ///
    /// ## 为什么是「第二个房间」
    ///
    /// `AudioManager` 是**全进程单例**，而 `LocalMedia` 是**每个房间一份**。
    /// 每建一个房间槽位就 `LocalMedia(session:)` 一次，
    /// 每一次都把这个全局模式**覆盖成 `.inputMixer`**。
    ///
    /// 我们在 `install()` 里设的 `.restart` 只设一次、在 App 启动时。
    /// 第一个房间的 `LocalMedia` 建在它之前（所以一个房间时是好的），
    /// **而第二个房间建在它之后 —— 一建就把我们那句覆盖掉。**
    /// 退出那个房间也不会恢复，因为没有任何人再设回来。
    ///
    /// ⇒ 三个现象一次全中：
    ///   一个房间不亮 ／ 加第二个就亮 ／ 退出也不灭。
    ///
    /// ⚠️ 「为什么第一个房间不受影响」是**推断**（取决于构造顺序）；
    /// 「每个 `LocalMedia` 都会覆盖成 `.inputMixer`、而那个模式让灯常亮」
    /// 是**SDK 源码和它自己的文档注释**，不是推断。
    ///
    /// ⚠️ 所以这个函数**必须在每次建 `LocalMedia` 之后调**，不能只在启动时调。
    ///
    /// 完整来龙去脉（含三档模式对照、两步接力、已知未解）见
    /// `docs/ios-mic-indicator.md`。
    func reassertMuteMode() {
        do {
            try AudioManager.shared.set(microphoneMuteMode: .restart)
            muteMode = "restart（闭麦真的停录音）"
        } catch {
            muteMode = "⚠️ 设置失败，闭麦仍占麦: \(error.localizedDescription)"
        }
        // ⚠️ **成功路径也要打。** 上一版只在 `catch` 里 print ——
        //    于是我写了一条「加房间时该再打出这行」的验收判据，
        //    而那行在成功时**根本不会出现**。
        //    按那条判据，一次成功的修复会被判成「位置不对」而回退。
        //
        // ⇒ **判据里引用「某行日志会出现」时，必须当场确认那行真的会打。**
        //    我当时没核，是 tommy 在回报前查了实现才没走成那一步。
        CCDiagLog.log("CCAudioSessionPolicy", "静音模式：\(muteMode)")
    }

    /// 关掉 SDK 的「录音一直预热」（`AudioManager.setRecordingAlwaysPreparedMode`）。
    ///
    /// SDK 的 `LocalMedia.observeDevices()`（2.17.0 第 117 行）每建一个 `LocalMedia`
    /// 就开一次它。它的文档原话：「the audio engine is started configured for mic input
    /// in a muted state」—— **闭着麦也让引擎按录音配置跑起来**，图的是开口时快。
    ///
    /// 跟我们「不说话时让出麦克风」正面冲突：它把引擎拉成录音态（麦克风灯亮），
    /// 我们的观察者看到在录又不该录，把会话切回只放音、引擎停掉重来 ——
    /// Chris 2026-10-05 说的「启动时麦克风先绿后关、声音滋溜一小节」，
    /// 那一小节就是放着声的引擎被这么来回拆了一次。
    ///
    /// 跟 `reassertMuteMode` 同一个道理：每建一个房间都会被 SDK 改回去，所以每次都要关。
    func dropAlwaysPrepared(reason: String) async {
        guard AudioManager.shared.isRecordingAlwaysPreparedMode else { return }
        do {
            try await AudioManager.shared.setRecordingAlwaysPreparedMode(false)
            log("关掉录音预热（\(reason)）")
        } catch {
            log("⚠️ 关录音预热失败（\(reason)）：\(error.localizedDescription)")
        }
    }

    /// **在 App 启动时调一次，连房间之前。**
    ///
    /// SDK 的文档明确说 `isAutomaticConfigurationEnabled` 要在连接前设。
    func install() {
        guard !installed else { return }
        installed = true

        let manager = AudioManager.shared
        manager.audioSession.isAutomaticConfigurationEnabled = false
        manager.customConfigureAudioSessionFunc = nil

        // 链的顺序 = 调用顺序。我们排第一个，随后仍然把 SDK 原来那两个接上：
        //   audioSession —— 自动配置已关，它退化成透传，但仍在维护
        //                   `acquireSessionRequirement` 那套记账（SoundPlayer 用）
        //   mixer        —— 干实活的，**绝对不能漏**，漏了就没有混音输出
        manager.set(engineObservers: [observer, manager.audioSession, manager.mixer])

        // 默认的 .voiceProcessing 静音法「引擎照录只是把输入静音」，
        // 那样麦克风还是被占着。.restart 才是真的停录音。
        do {
            try manager.set(microphoneMuteMode: .restart)
            muteMode = "restart（闭麦真的停录音）"
            // ⚠️ **诊断页显示一份，日志也要打一份。**
            //
            // 这一行是 2026-09-22 补的，起因很具体：tommy（跑在 Mac 上、
            // 看不到屏幕）拿不到这个量 —— 它只在诊断页显示。
            // 于是我给它定的失败判据「静音模式 restart 而灯还亮」
            // **它结构上执行不了**，只能拿一个能看到的代理去顶替，然后判错。
            //
            // ⇒ 判据分配是**可以设计的**，不是「这个量恰好在不在日志里」。
            //   一行 print 的成本，换掉一整轮「让人去截图」的往返。
            CCDiagLog.log("CCAudioSessionPolicy", "静音模式：\(muteMode)")
        } catch {
            // 不致命：只是静音时麦克风仍被占着，退回今天的行为。
            // **但一定要让人看得见** —— 见 `muteMode` 上面那段。
            muteMode = "⚠️ 设置失败，闭麦仍占麦: \(error.localizedDescription)"
            CCDiagLog.log("CCAudioSessionPolicy", "静音模式：\(muteMode)")
        }

        if CCPowerTest.current.noVP {
            do {
                try manager.setPlatformVoiceProcessingAllowed(false)
                CCDiagLog.log("CCAudioSessionPolicy", "测试参数：已关平台语音处理（-ccPowerNoVP）")
            } catch {
                CCDiagLog.log("CCAudioSessionPolicy", "⚠️ 测试参数关语音处理失败: \(error.localizedDescription)")
            }
        }

        observer.setHeadsetControl(isExclusiveActive)
        observer.onApply = { [weak self] text, capturing, released, config in
            Task { @MainActor in
                self?.log("引擎 → \(text)")
                self?.lastApplied = text
                self?.isCapturing = capturing
                self?.isReleased = released
                if let config {
                    self?.lastConfig = config
                    if self?.recoveryState.isFailing == true {
                        self?.cancelRecoveryRetry(clearBanner: true)
                    }
                }
                self?.transitionSignalChanged()
            }
        }
        observer.onApplyFailure = { [weak self] errText in
            Task { @MainActor in
                guard let self else { return }
                // 切档过程中单次配置失败（如 '!pri'）绝不立刻弹「切换失败」：
                // 由切档状态机自己走 1s/2s/4s 退避重试，直到 8s 总超时仍失败才提示；
                // 非切档场景才交给通用自愈退避队列，避免两边同时重配打架。
                if !self.transitionState.phase.isSwitching {
                    self.handleApplyFailure(errorText: errText)
                }
            }
        }
        lastApplied = "已接管，等引擎第一次启动"
    }

}
#endif
