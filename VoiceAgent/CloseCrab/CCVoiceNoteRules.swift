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

    /// 短于这个当误触，不发。手指擦过去也会触发 `DragGesture(minimumDistance: 0)`。
    public static let minDuration: TimeInterval = 0.5
    /// 最长录这么久，到点自动当松手发出去 —— 防「松手事件丢了，一直在录」。
    /// 服务端上限是 5 MB，16 kHz 单声道 AAC 120 秒才 0.5 MB 左右，离得很远。
    public static let maxDuration: TimeInterval = 120
    /// 文件小于这个当空录音（m4a 光文件头就几百字节）。**跟服务端 `_VOICE_MIN_BYTES` 对齐。**
    public static let minBytes = 512
    /// 跟服务端 `_VOICE_MAX_BYTES` 对齐：超了服务端整段丢，这边就别白传了。
    public static let maxBytes = 5 * 1024 * 1024

    /// 录音参数：16 kHz 单声道 AAC。STT 用不着更高，文件小、传得快。
    public static let sampleRate: Double = 16000
    public static let channels = 1

    /// bot 本体在房间里的 identity。跟 `CCPlaybackRemote` 同一条：`f"{bot_name}-speaker"`。
    public static func speakerIdentity(room: String) -> String { "\(room)-speaker" }

    /// 结果提示停留多久。失败的多留一会儿 —— 要看得清原因。
    public static let flashOK: TimeInterval = 1.5
    public static let flashFail: TimeInterval = 3

    // MARK: - 能不能开始

    /// - Parameter micAlwaysOn: 用户手动把麦常开着。那时声音本来就实时流给语音助手，
    ///   再录一段发 bot 等于一句话两边各答一次 —— 这一条不干，跟原来一样。
    public static func canBegin(phase: CCVoiceNotePhase, isConnected: Bool, micAlwaysOn: Bool) -> Bool {
        phase.acceptsPress && isConnected && !micAlwaysOn
    }

    // MARK: - 松手之后发不发

    public enum Verdict: Equatable, Sendable {
        case send
        /// 按得太短（误触）
        case tooShort
        /// 录下来是空的 / 太大 —— 录音本身出了问题
        case bad(String)
    }

    public static func verdict(duration: TimeInterval, bytes: Int) -> Verdict {
        if duration < minDuration { return .tooShort }
        if bytes < minBytes { return .bad("没录到声音") }
        if bytes > maxBytes { return .bad("太长了，分段说") }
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
    public static func look(phase: CCVoiceNotePhase, micAlwaysOn: Bool, micHeld: Bool = false,
                            botName: String) -> Look {
        if micHeld, phase == .idle {
            return Look(label: "松开结束", icon: "waveform", tone: .live)
        }
        switch phase {
        case .idle:
            return micAlwaysOn
                ? Look(label: "麦克风常开中", icon: "mic.fill", tone: .micOn)
                : Look(label: "按住说话", icon: "mic", tone: .idle)
        case .starting:
            return Look(label: "准备录音，先别说", icon: "hourglass", tone: .warming)
        case .recording:
            return Look(label: "松开发送", icon: "waveform", tone: .live)
        case .sending:
            return Look(label: "发送中…", icon: "arrow.up.circle", tone: .busy)
        case .sent:
            let who = botName.isEmpty ? "bot" : botName
            return Look(label: "已发给 \(who)", icon: "checkmark.circle", tone: .ok)
        case .tooShort:
            return Look(label: "太短了，按住再说", icon: "hand.raised", tone: .warn)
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
    /// 下面三个是结果提示，停一会儿自己回 idle
    case sent
    case tooShort
    case failed(String)

    /// 这一档还能不能接一次新的按下。发送中不接（上一段还没出门）；
    /// 结果提示期间接 —— 提示只是给眼睛看的，不该挡住下一句。
    public var acceptsPress: Bool {
        switch self {
        case .idle, .sent, .tooShort, .failed: true
        case .starting, .recording, .sending: false
        }
    }

    /// 手指还按着（准备中或在录）。脸摆「在听」、快捷回复条收起，都认这个 ——
    /// 跟原来 `CCMicPolicy.isHolding` 的语义一样：从手指落下那一刻算。
    public var isHeld: Bool { self == .starting || self == .recording }
}
