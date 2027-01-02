import Foundation

/// 「按住说话」的**纯规则** —— 录一段、松手发给 bot（`CCVoiceNote` 是干活的那一半）。
///
/// ## 2026-12-07 改了语义
///
/// Chris：「原来是按着说话，然后发给 Gemini Live。现在改成按住就录音，松手就发送，
/// 直接发给 bot。跟飞书直接推语音走同一条路就行。」
///
/// 原来按住＝开麦，声音实时流给房间里的语音助手；现在按住＝**本地录一段**，
/// 松手把这段 m4a 经 LiveKit 字节流（topic `cc.voice`）只发给 `<房间名>-speaker`
/// （bot 本体）。服务端用跟飞书语音消息同一个 STT 转文字，以 `[channel: voice]`
/// 注入 bot 的对话，回复照文字消息那样回来（文字 ＋ 语音播报）。
/// 服务端那半、失败时谁来说话，见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md` 的 3c。
///
/// Apple Watch 大按钮同日也改成这条（手表录、`transferFile` 给手机、手机 `CCVoiceNote.upload` 发出），
/// 这份规则两边共用。⚠️ 只有 Mac 的全局热键**没改**，仍是开 / 闭麦（`CCMicPolicy`）。
///
/// ## 为什么单独抽出来
///
/// 哪些情况不录、多短算误触、界面每一档写什么 —— 这些写在 View 里，真机之前
/// 没人能说它对不对。抽成只依赖 Foundation 的一份，就能在 Linux 上离线测。
public nonisolated enum CCVoiceNoteRules {
    /// 字节流 topic。**跟服务端 `livekit_out._VOICE_TOPIC` 逐字对齐。**
    /// 不用 `lk.` 前缀：那是 LiveKit 自家的命名空间（`lk.chat`、`lk.transcription`）。
    public static let topic = "cc.voice"
    public static let mimeType = "audio/mp4"
    public static let fileName = "ptt.m4a"

    /// 最长录这么久，到点自动当松手发出去 —— 防「松手事件丢了，一直在录」。
    /// 服务端上限是 5 MB，16 kHz 单声道 AAC 120 秒才 0.5 MB 左右，离得很远。
    public static let maxDuration: TimeInterval = 120
    /// 后台（手表 / 耳机遥控、App 不在前台）一段最长多久。Chris 2026-12-08 15:26 定：30 秒自动停 ——
    /// 后台是「捏一下开始、再捏一下停」，第二下没捏上就会把旁边的谈话一直录进去（15:22 那段）。
    public static let maxDurationBackground: TimeInterval = 30
    /// 跟服务端 `_VOICE_MAX_BYTES` 对齐：超了服务端整段丢，这边就别白传了。
    public static let maxBytes = 5 * 1024 * 1024

    // MARK: - 上滑取消（2026-12-07 Chris：「像飞书 / 微信那样，按住时手指上滑取消」）

    /// 手机上手指往上拖多远进入「松开取消」（pt）。
    ///
    /// 60 pt ≈ 一个指腹的高度再多一点：比说话条本身（`CC.Size.bar`，约 50 pt）略高，
    /// 说话时手指自然的抖动、滑动（十几 pt）碰不到；而拇指有意往上一推轻松就过。
    /// 微信 / 飞书的取消区也大致在按钮上方一指的距离。
    public static let cancelDistancePhone: Double = 60
    /// 手表上按屏幕高度的比例算（手表尺寸从 41 mm 到 Ultra 差得多，写死 pt 在小表上推不动、
    /// 大表上又太灵）。1/4 屏高在 41–49 mm 上约 45–60 pt，正好跟手机那一指的距离相当；
    /// 而那颗大圆按钮占了大半屏，手指一直按在按钮里来回挪不会误触发。
    public static let cancelFractionWatch: Double = 0.25
    /// 已经进了「松开取消」之后，拖回到阈值的这个比例以下才恢复「松开发送」。
    /// 留一段回差：手指正好停在阈值附近时，状态不会来回闪。
    public static let cancelReleaseRatio: Double = 0.8

    /// 拖动中算「现在是不是要取消」。
    /// - Parameters:
    ///   - armed: 当前是不是已经在「松开取消」
    ///   - dy: 手指相对按下点的竖直位移（SwiftUI `translation.height`，**往上是负数**）
    ///   - threshold: 取消距离（pt，正数）
    public static func cancelArmed(current armed: Bool, dy: Double, threshold: Double) -> Bool {
        guard threshold > 0 else { return false }
        let up = -dy
        return armed ? up >= threshold * cancelReleaseRatio : up >= threshold
    }

    /// 松手后再多录这么久才 stop()（Chris 12-07 17:32 最终定 200 ms；17:18 试过 400，嫌多）。
    /// 说完最后一个字就松手很常见，尾音其实还没出完 —— 实测转写常被截掉最后一两个字
    /// （「就是能不能听得」）。微信 / 飞书的按住说话也都在松手后多收一小段。这段时间按钮显示「发送中」。
    public static let releaseTail: TimeInterval = 0.2

    /// 录音参数：AAC 48 kHz 单声道、64 kbps。
    ///
    /// 原来是 16 kHz、码率不设（实测约 24 kbps）—— Chris 12-07 17:30 回放觉得音质偏低。
    /// 64 kbps 下 120 秒约 0.96 MB，离 5 MB 上限很远；chirp_3 吃 48 kHz 没问题（服务端解码会重采样）。
    /// ⚠️ 编码参数只决定「存下来」的质量：戴 AirPods 走 HFP 窄带时，麦克风本身就只给 8–16 kHz，
    /// 编码开到 48 kHz 也救不回来 —— 那要靠 `.bluetoothHighQualityRecording` 真的生效（录音开始后
    /// `CCVoiceNote.logRoute` 会把实际采样率和这个选项是否生效打进日志）。
    public static let sampleRate: Double = 48000
    public static let bitRate = 64000
    public static let channels = 1

    /// 本地保留最近多少条原声（聊天框里的语音气泡，`CCVoiceClips`）。20 条 × 最长 1 MB 上下，占不了多少地方。
    public static let keepClips = 20

    // MARK: - 转写回传（服务端 `cc.voice.transcript`，2026-12-07）

    /// **跟服务端 `livekit_out._TRANSCRIPT_TOPIC` 逐字对齐。**
    public static let transcriptTopic = "cc.voice.transcript"

    public enum TranscriptStatus: String, Equatable, Sendable {
        case ok
        case noVoice = "no_voice"
        case failed
    }

    public struct Transcript: Equatable, Sendable {
        public let id: String
        public let status: TranscriptStatus
        public let text: String
    }

    /// 解析服务端发回来的 `{"id", "status", "text"}`。认不出的返回 nil。
    public static func parseTranscript(_ data: Data) -> Transcript? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String, !id.isEmpty,
              let raw = obj["status"] as? String, let st = TranscriptStatus(rawValue: raw) else { return nil }
        let text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Transcript(id: id, status: st, text: st == .ok ? text : "")
    }

    /// 气泡下面那行字。还没回来时为 nil（不显示）。
    public static func transcriptLine(_ t: Transcript?) -> String? {
        guard let t else { return nil }
        switch t.status {
        case .ok: return t.text.isEmpty ? "没听到声音" : t.text
        case .noVoice: return "没听到声音"
        case .failed: return "没识别出来"
        }
    }

    // MARK: - 耳机按键（耳机控制开着时，Chris 2026-12-07 17:56）

    /// AirPods 捏一下 / 两下 / 三下，系统分别发 togglePlayPause（或 play / pause）/ nextTrack / previousTrack。
    public enum HeadsetPress: Equatable, Sendable { case single, double, triple }
    public enum HeadsetAction: Equatable, Sendable {
        case startTalking       // 开始录（等同按下说话条）
        case stopTalking        // 结束并发送（等同松手）
        case togglePlayback     // 暂停 / 继续 bot 的播放（12-14 22:49 起没有手势映射到它，留着好换回来）
        case replay             // 重播刚才那段
        case skip               // 跳过本段：这段结束、下一段立刻开播（Chris 12-14 22:49）
    }

    /// - Parameter talking: 现在是不是正在按住说话（准备中或在录）。
    public static func headsetAction(_ press: HeadsetPress, talking: Bool) -> HeadsetAction {
        switch press {
        case .single: talking ? .stopTalking : .startTalking
        // 捏两下（系统发「下一曲」）＝ 跳过本段（Chris 12-14 22:49：耳机「下一曲」或 AirPods 双击等同跳过本段）。
        // ⚠️ 代价：捏一下是按住说话、捏三下是重播，耳机上从此**没有暂停 / 继续**的手势了 —— 要换回来改这一行。
        case .double: .skip
        case .triple: .replay
        }
    }

    // MARK: - AirPods 自动入耳检测防误触（Chris 2026-12-28 13:57）

    /// 戴上 AirPods 后收到蓝牙 `newDeviceAvailable` 起算的防误触窗（秒）：窗内来的 `play` 视为入耳自动恢复，忽略。
    public static let earResumeGuardWindow: TimeInterval = 1.5
    /// 摘下 AirPods 收到 `oldDeviceUnavailable` 起算的窗（秒）：录音中窗内或非蓝牙路由来的 `pause` 改为取消，不发送半截录音。
    public static let earRemoveGuardWindow: TimeInterval = 1.5

    public enum RemoteCommandKind: String, Equatable, Sendable {
        case play
        case pause
        case toggle
        case other
    }

    public enum EarFilterVerdict: Equatable, Sendable {
        /// 放行，按正常单捏手势处理（开始说话 / 结束发送）。
        case allow
        /// 判定为入耳自动恢复（或摘耳机闲置态 pause）：忽略，不开始录音。
        case ignoreEarResume(reason: String)
        /// 正在录音时摘下耳机触发的 pause：取消录音、丢弃半截音频，不发送。
        case cancelOnEarRemove(reason: String)
    }

    /// 过滤 iOS AirPods 入耳检测自动发出的遥控命令（`play` / `toggle` / `pause`）。
    ///
    /// 规则：
    /// 1. 未在录音时，收到 `play` / `toggle`（以及闲置态 `pause`），若当前出声路由不是蓝牙耳机（如 Speaker / Receiver），
    ///    视为入耳自动恢复或摘耳机残留事件，忽略、不开始录音。
    /// 2. 未在录音时，收到 `play` / `toggle` 若处于「摘下耳机（`oldDeviceUnavailable`）后、新的 `newDeviceAvailable` 尚未到达」
    ///    的重连空窗期（`awaitingBTReconnect`），即使 iOS 提前把 `currentRoute.outputs` 切成了 BluetoothHFP（12-28 14:16:03 实证），
    ///    仍判为入耳自动恢复并忽略。
    /// 3. 未在录音时，刚收到蓝牙耳机 `newDeviceAvailable` 后 1.5 秒内来的 `play`，同样视为入耳恢复，忽略。
    /// 4. 正在录音时，收到 `pause`（或 `toggle`）且当前出声已非蓝牙耳机、或刚在 1.5 秒内收到 `oldDeviceUnavailable`，
    ///    视为摘下耳机中断录音：取消并丢弃半截录音，不误发给 bot。
    public static func earDetectionFilter(
        command: RemoteCommandKind,
        talking: Bool,
        outputIsBluetooth: Bool,
        outputName: String,
        awaitingBTReconnect: Bool = false,
        msSinceNewBTDevice: Int?,
        msSinceOldBTDevice: Int?,
        msSinceRouteChange: Int?
    ) -> EarFilterVerdict {
        let outDesc = outputName.isEmpty ? "无" : outputName
        let routeMs = msSinceRouteChange.map(String.init) ?? "?"
        let resumeLimitMs = Int((earResumeGuardWindow * 1000).rounded())
        let removeLimitMs = Int((earRemoveGuardWindow * 1000).rounded())

        if !talking {
            if command == .play || command == .toggle {
                if !outputIsBluetooth {
                    return .ignoreEarResume(reason: "入耳恢复 \(command.rawValue)，忽略（出=\(outDesc) 距路由变化 \(routeMs)ms）")
                }
                if awaitingBTReconnect {
                    let oldMs = msSinceOldBTDevice.map(String.init) ?? routeMs
                    return .ignoreEarResume(reason: "入耳恢复 \(command.rawValue)，忽略（出=\(outDesc) 距拔出 \(oldMs)ms，newDeviceAvailable尚未到达）")
                }
                if command == .play, let newMs = msSinceNewBTDevice, newMs >= 0, newMs <= resumeLimitMs {
                    return .ignoreEarResume(reason: "入耳恢复 play，忽略（出=\(outDesc) 距路由变化 \(newMs)ms）")
                }
            } else if command == .pause, !outputIsBluetooth {
                return .ignoreEarResume(reason: "摘下耳机闲置 pause，忽略（出=\(outDesc) 距路由变化 \(routeMs)ms）")
            }
            return .allow
        }

        // 正在录音（talking == true）：区分「戴着耳机捏一下发送」与「摘下耳机自动发 pause」。
        if command == .pause || command == .toggle {
            let recentUnplug = msSinceOldBTDevice.map { $0 >= 0 && $0 <= removeLimitMs } ?? false
            if !outputIsBluetooth || recentUnplug {
                let unplugMs = msSinceOldBTDevice.map(String.init) ?? routeMs
                return .cancelOnEarRemove(reason: "摘下耳机 \(command.rawValue)，取消录音不发送（出=\(outDesc) 距路由变化 \(unplugMs)ms）")
            }
        }
        return .allow
    }

    // MARK: - 外接麦模式：耳机命令只管播放

    public enum ExternalMicRemote: Equatable, Sendable { case ignore, pause, resume, toggle }

    /// 外接麦模式下，耳机 / 锁屏来的 `pause` / `play` / `toggle` 一律不开始、也不结束录音 —— 开麦只认外接麦自己的键。
    ///
    /// 只摘一只 AirPod 时另一只还在出声，音频路由一点不变，`earDetectionFilter` 看不出来；而 iOS 照样自动发 `pause`、
    /// 戴回去发 `play`，跟捏一下发的命令一模一样，没法区分（12-29 15:40 两段空录音就是这么来的）。
    /// - `pause` 只暂停、`play` 只在暂停着时继续，不照「捏一下 ＝ 开关」翻转，也不重播已经播完的。
    /// - 正在录音时全部忽略：摘戴耳机不能截断这一段，也不能让 bot 的声音在录音中途响起来。
    public static func externalMicRemote(command: RemoteCommandKind, talking: Bool,
                                         playbackPaused: Bool) -> ExternalMicRemote {
        guard !talking else { return .ignore }
        switch command {
        case .pause: return playbackPaused ? .ignore : .pause
        case .play: return playbackPaused ? .resume : .ignore
        case .toggle: return .toggle
        case .other: return .ignore
        }
    }

    /// bot 本体在房间里的 identity。跟 `CCPlaybackRemote` 同一条：`f"{bot_name}-speaker"`。
    public static func speakerIdentity(room: String) -> String { "\(room)-speaker" }

    /// 结果提示停留多久。失败的多留一会儿 —— 要看得清原因。
    public static let flashOK: TimeInterval = 1.5
    public static let flashFail: TimeInterval = 3

    // MARK: - 能不能开始

    /// - Parameter micAlwaysOn: 用户手动把麦常开着。那时声音本来就实时流给语音助手，
    ///   再录一段发 bot 等于一句话两边各答一次 —— 这一条不干，跟原来一样。
    ///
    /// **不看房间连没连上**（Chris 12-07 19:44：切后台再回来按住说话没反应，要等很久）。
    /// 回前台时房间常在重连，原来这里要求「连着」，按了就被静默挡掉。现在先录，松手后
    /// 等房间连上再发（`CCVoiceNote.upload` 最多等 `connectWait`），等不到就明说失败。
    public static func canBegin(phase: CCVoiceNotePhase, micAlwaysOn: Bool) -> Bool {
        phase.acceptsPress && !micAlwaysOn
    }

    /// 松手后房间还没连上时，最多等这么久再发；单次发送本身最多等 `sendTimeout`。
    /// 发送卡住不能把按钮一直挂在「发送中」—— 那正是「按了没反应、要等很久」的另一个来源。
    public static let connectWait: TimeInterval = 15
    public static let sendTimeout: TimeInterval = 15

    // MARK: - 松手之后发不发

    public enum Verdict: Equatable, Sendable {
        case send
        /// 录下来是空的 / 太大 —— 录音本身出了问题
        case bad(String)
        /// 不到 `minDuration`：丢掉，不留气泡、不发（Chris 12-17 16:10）
        case tooShort
    }

    /// 短于这个的录音直接丢（Chris 12-17 16:10：0.1″ / 0.2″ 两段近乎静音，hulk 的服务端转写编出了
    /// 「零点零分」和一大段 Coze 教程的话，还留了气泡）。改掉 12-07「多短都发」的旧规矩。
    /// 不到 1 秒的丢掉：正常说一句有效内容怎么也要超过 1 秒（Chris 12-20 09:39；原来 0.5 秒，12-17 16:10）。
    public static let minDuration: TimeInterval = 1.0

    /// 客户端不判静音；**太短的丢**（< `minDuration`），录音坏了（空 / 超大）的拦。
    /// `duration` 为 nil（手表那段，时长要从文件读）时不判时长。
    public static func verdict(bytes: Int, duration: TimeInterval? = nil) -> Verdict {
        if bytes <= 0 { return .bad("没录到声音") }
        if bytes > maxBytes { return .bad("太长了，分段说") }
        if let d = duration, d < minDuration { return .tooShort }
        return .send
    }

    // MARK: - 界面

    /// 说话条的色调。View 把它翻译成具体颜色 / 玻璃染色。
    public enum Tone: Equatable, Sendable {
        case idle       // 待机
        case warming    // 按下了、还没开始录（黄：先别说）
        case live       // 在录（绿）
        case busy       // 发送中
        case ok         // 发出去了
        case warn       // 太短 / 失败
        case cancel     // 「松开取消」（红）
        case micOn      // 麦克风手动常开中（这条此刻不起作用）
    }

    public struct Look: Equatable, Sendable {
        public let label: String
        public let icon: String
        public let tone: Tone
    }

    /// - Parameters:
    ///   - micAlwaysOn: 麦克风手动常开着（不是按住开的）。
    ///   - micHeld: Mac 热键（或旧版手表）正按着开麦（`CCMicPolicy.isHolding`）。那条路没改，
    ///     这时条上照旧显示它的状态，不显示「按住说话」骗人。
    /// 外接麦开麦触发的那段在录时的文案（对应手指按着时的「松开发送」，见 `CCExternalMicRules`）。
    public static let externalHeldLabel = "关麦发送"

    /// - Parameter cancelArmed: 手指上滑到了取消区（只在按着的时候有意义）。
    /// - Parameters:
    ///   - externalIdle: 外接麦模式的待机文案（`CCExternalMicRules.idleLabel`）；nil ＝ 不在模式里。
    ///   - externalHeld: 这段是外接麦开麦触发的（没有手指）：在录时写「关麦发送」不写「松开发送」。
    public static func look(phase: CCVoiceNotePhase, micAlwaysOn: Bool, micHeld: Bool = false,
                            cancelArmed: Bool = false, botName: String,
                            externalIdle: String? = nil, externalHeld: Bool = false) -> Look {
        if micHeld, phase == .idle {
            return Look(label: "松开结束", icon: "waveform", tone: .live)
        }
        if cancelArmed, phase.isHeld {
            return Look(label: "松开取消", icon: "xmark.circle", tone: .cancel)
        }
        switch phase {
        case .idle:
            if micAlwaysOn { return Look(label: "麦克风常开中", icon: "mic.fill", tone: .micOn) }
            if let externalIdle { return Look(label: externalIdle, icon: "mic.circle", tone: .idle) }
            return Look(label: "按住说话", icon: "mic", tone: .idle)
        case .starting:
            // Chris 12-07 17:17 / 17:45：手指一接触就变绿 ＋ 震，跟 press 同一帧，不等录音机起来。
            // （实测录音本身是即时开始的，开头的字录得进去；慢的只是视觉反馈。）
            return Look(label: externalHeld ? externalHeldLabel : "松开发送", icon: "waveform", tone: .live)
        case .recording:
            return Look(label: externalHeld ? externalHeldLabel : "松开发送", icon: "waveform", tone: .live)
        case .sending:
            return Look(label: "发送中…", icon: "arrow.up.circle", tone: .busy)
        case .sent:
            let who = botName.isEmpty ? "bot" : botName
            return Look(label: "已发给 \(who)", icon: "checkmark.circle", tone: .ok)
        case .tooShort:
            return Look(label: "松得太快，没录上", icon: "hand.raised", tone: .warn)
        case .cancelled:
            return Look(label: "已取消", icon: "xmark", tone: .warn)
        case let .failed(why):
            return Look(label: "没发出去：\(clip(why, 18))", icon: "exclamationmark.triangle", tone: .warn)
        }
    }

    /// 按字符截断，留省略号。
    public static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n > 0, t.count > n else { return t }
        return String(t.prefix(n - 1)) + "…"
    }
}

/// 一次按住说话走到哪了。
public nonisolated enum CCVoiceNotePhase: Equatable, Sendable {
    case idle
    /// 手指落下，正在配音频会话 / 要权限 / 起录音机
    case starting
    case recording
    case sending
    /// 下面几个是结果提示，停一会儿自己回 idle
    case sent
    /// 会话 / 录音机还没起来手指就松了，这一次作废（没录、没发）
    case tooShort
    /// 上滑取消了，没发
    case cancelled
    case failed(String)

    /// 这一档还能不能接一次新的按下。结果提示期间接 —— 提示只是给眼睛看的；
    /// **发送中也接**（19:44 起）：上一段在后台发，不该挡住下一句（原来挡住，网络一慢按钮就「没反应」）。
    public var acceptsPress: Bool {
        switch self {
        case .idle, .sending, .sent, .tooShort, .cancelled, .failed: true
        case .starting, .recording: false
        }
    }

    /// 手指还按着（准备中或在录）。脸摆「在听」、快捷回复条收起，都认这个 ——
    /// 跟原来 `CCMicPolicy.isHolding` 的语义一样：从手指落下那一刻算。
    public var isHeld: Bool { self == .starting || self == .recording }
}
