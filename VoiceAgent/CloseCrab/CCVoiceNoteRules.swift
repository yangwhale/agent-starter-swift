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

    /// 整段录音的**峰值电平**低于这个（dBFS）就当没说话，不发。
    ///
    /// 2026-12-07 Chris 实测：按住了但没说话，服务端 STT（大模型）把一段静音「转写」成一大段
    /// 无关的解说词 —— 没人声时模型照样要编点什么。最便宜的一道闸在这里：连发都别发。
    ///
    /// 为什么 -40：对着手机 / 手表正常说话，峰值一般在 -20 ~ -5 dBFS；安静房间的底噪峰值在
    /// -55 ~ -45。-40 在两者之间、偏向放过（小声说也能过）—— 错杀一句话比放过一段静音糟，
    /// 而放过的静音服务端还有两道闸（能量判定、STT 提示词）。
    /// 用**峰值**不用平均：长时间沉默里夹一句短话，平均会被沉默拉低，峰值不会。
    public static let silencePeakDBFS: Float = -40
    /// 峰值比整段最安静的那一截（100 ms 平均电平的最小值）至少高这么多 dB 才算有人说话。
    ///
    /// 2026-12-07 真机上光靠绝对电平拦不住：手机麦克风有自动增益，安静房间的底噪被放大，
    /// 峰值也能过 -40。所以录音会话改用 `.measurement` 模式（关掉自动增益，见
    /// `CCAudioSessionPolicy.voiceNoteConfig`），**再加这条相对判据兜底**：底噪再怎么被放大，
    /// 它是稳态的，峰值跟底子差不了几 dB；人说话有音节、有停顿，100 ms 平均电平起伏
    /// 通常 20 dB 以上。10 dB 偏向放过。
    public static let silenceMinDynamicDB: Float = 10
    /// 录音时多久读一次电平。`AVAudioRecorder.peakPower` 只报「上次 updateMeters 以来」的峰值，
    /// 读得太稀会漏掉短促的字；100 ms 一个音节都漏不掉。
    public static let meterInterval: TimeInterval = 0.1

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
        /// 整段都没声音（峰值低于 `silencePeakDBFS`）
        case silent
        /// 录下来是空的 / 太大 —— 录音本身出了问题
        case bad(String)
    }

    /// - Parameter peakDBFS: 整段录音的峰值电平。`nil` ＝ 没测到（电平计没开起来）——
    ///   判不了就不拦，交给服务端那两道闸。
    ///   - floorDBFS: 整段 100 ms 平均电平里最小的那个。`nil` ＝ 没测到，不用相对判据。
    public static func verdict(duration: TimeInterval, bytes: Int, peakDBFS: Float? = nil,
                               floorDBFS: Float? = nil) -> Verdict {
        if duration < minDuration { return .tooShort }
        if let p = peakDBFS, p < silencePeakDBFS { return .silent }
        if let p = peakDBFS, let f = floorDBFS, p - f < silenceMinDynamicDB { return .silent }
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
    /// - Parameter cancelArmed: 手指上滑到了取消区（只在按着的时候有意义）。
    public static func look(phase: CCVoiceNotePhase, micAlwaysOn: Bool, micHeld: Bool = false,
                            cancelArmed: Bool = false, botName: String) -> Look {
        if micHeld, phase == .idle {
            return Look(label: "松开结束", icon: "waveform", tone: .live)
        }
        if cancelArmed, phase.isHeld {
            return Look(label: "松开取消", icon: "xmark.circle", tone: .cancel)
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
        case .silent:
            return Look(label: "没听到声音", icon: "speaker.slash", tone: .warn)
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
    case tooShort
    /// 录了但整段没声音，没发
    case silent
    /// 上滑取消了，没发
    case cancelled
    case failed(String)

    /// 这一档还能不能接一次新的按下。发送中不接（上一段还没出门）；
    /// 结果提示期间接 —— 提示只是给眼睛看的，不该挡住下一句。
    public var acceptsPress: Bool {
        switch self {
        case .idle, .sent, .tooShort, .silent, .cancelled, .failed: true
        case .starting, .recording, .sending: false
        }
    }

    /// 手指还按着（准备中或在录）。脸摆「在听」、快捷回复条收起，都认这个 ——
    /// 跟原来 `CCMicPolicy.isHolding` 的语义一样：从手指落下那一刻算。
    public var isHeld: Bool { self == .starting || self == .recording }
}
