import Foundation

/// 按住说话时的音频会话与「压低播放」规则 —— **纯逻辑**，只依赖 Foundation，离线可测
/// （`Tests/CCPTTAudioRulesTests.swift`）。执行在 `CCAudioSessionPolicy.Observer.apply`（选会话）、
/// `CCAudioSessionPolicy.beginVoiceNote / endVoiceNote`（切换时机）、`CCPTTDuck`（压低播放）。
///
/// ## 来由（耗电案例第 8 项，`docs/power-background-2026-12.md`）
///
/// 2026-12-07 起两种模式都**常驻**一个可录的 `.playAndRecord` 会话，图的是按下零等待。
/// 2026-12-20 通宵 2×2 实测：`.playAndRecord` 这个**类别本身**就让系统音频进程 audiomxd
/// 多吃约 3 个百分点 CPU（12.26% → 8.89%，0 房间也一样 −2.86%），跟开没开语音处理基本无关。
/// Chris 12-20 08:01 拍板：**平时纯播放，按住说话时才开麦。**
///
/// 原则（Chris）：
/// - 后台、锁屏能持续播放是根本，不能动 —— `.playback` 照样后台出声（`UIBackgroundModes: audio`）。
/// - 说话是按住说话（半双工），不需要回声消除；bot 正在外放时按下，**先把播放压低**，松手恢复。
///
/// ## 会话怎么选
///
/// | 情况 | 会话 |
/// |---|---|
/// | 引擎在录（语音常开，连语音助手） | SDK 的通话配置（`.call`），不变 |
/// | 独占音频开着 | 常驻 `voiceNoteResident`（`.resident`），不变 —— 后台挂麦、锁屏捏 AirPods 开录都靠它 |
/// | 独占音频关着、正在按住说话（含松手后的 `releaseLinger`） | `voiceNoteTransient`（`.recordTransient`） |
/// | 独占音频关着、平时 | `.playback`（SDK 那份，带混音）—— **这次改的就是这一格** |
///
/// 耗电测试参数 `-ccPowerNoVP`（`forcePlayback`）沿用原来的语义：不在按住说话时一律 `.playback`。
nonisolated enum CCPTTAudioRules {
    enum SessionKind: Equatable, CustomStringConvertible {
        /// 引擎在录（语音常开）：SDK 的 `.playAndRecordSpeaker / Receiver`。
        case call
        /// 独占音频：常驻可录、不混音（`voiceNoteResident`）。
        case resident
        /// 共享模式按住说话：临时可录、混音、只用机身麦（`voiceNoteTransient`）。
        case recordTransient
        /// 平时只放音（`AudioSessionConfiguration.playback`）。
        case playback

        var canRecord: Bool { self != .playback }

        var description: String {
            switch self {
            case .call: "通话"
            case .resident: "常驻可录"
            case .recordTransient: "临时可录"
            case .playback: "只放音"
            }
        }
    }

    /// 选会话。
    /// - Parameters:
    ///   - recording: 引擎报上来的 `isRecordingEnabled`（LiveKit 麦克风在采集）。
    ///   - voiceNote: 正在按住说话（或刚松手、还在 `releaseLinger` 里）。
    ///   - headsetControl: 「独占音频」开着。
    ///   - forcePlayback: 耗电测试参数 `-ccPowerNoVP`（只在 Debug ＋ 总开关下为真）。
    static func sessionKind(recording: Bool, voiceNote: Bool, headsetControl: Bool,
                            forcePlayback: Bool = false) -> SessionKind {
        if recording { return .call }
        if forcePlayback, !voiceNote { return .playback }
        if headsetControl { return .resident }
        return voiceNote ? .recordTransient : .playback
    }

    /// 按下时会不会要切会话（日志里报「按下到开录」时一起报，方便对照：切了的那次慢多少）。
    static func pressNeedsSwitch(recording: Bool, lingering: Bool, headsetControl: Bool,
                                 forcePlayback: Bool = false) -> Bool {
        let before = sessionKind(recording: recording, voiceNote: lingering, headsetControl: headsetControl,
                                 forcePlayback: forcePlayback)
        let during = sessionKind(recording: recording, voiceNote: true, headsetControl: headsetControl,
                                 forcePlayback: forcePlayback)
        return before != during
    }

    // MARK: - 松手后先别急着切回

    /// 松手后可录会话再留多久才切回 `.playback`。
    ///
    /// 连着说几段（说一段、补一句）时，每段都切一来一回，第二段按下又要等一次切换。
    /// 留 2 秒：够「松手 → 想起来再补一句」，又短到不影响省电（省的是挂一整天的那部分）。
    static let releaseLinger: TimeInterval = 2

    // MARK: - 压低播放

    /// 按住说话期间，App 自己放出来的声音（远程 bot 的流、本地回复文件、时移积压、历史语音）压到多少。
    ///
    /// **压低、不暂停**：暂停要跟服务端播放状态同步（`CCPlaybackRules` / `CCPlaySyncDriver` 会把本地
    /// 暂停当成用户意图同步出去、或者按服务端状态又放起来），按一下说话不该改别的设备上的播放状态。
    /// 0.1 ≈ −20 dB：外放时漏进麦克风的 bot 声音比你说话小得多（STT 听不出来），又还能隐约听见在说什么，
    /// 松手原样恢复。戴耳机时本来就没有回声，压低只是让你听清自己在说什么。
    static let duckGain: Float = 0.1

    /// 播放器该用的音量。
    static func playerVolume(ducked: Bool) -> Float { ducked ? duckGain : 1 }

    /// 远程音轨该用的音量（`CCRoomSlot.enforceMute`）。
    /// - Parameters:
    ///   - muted: 这个房间静音了。
    ///   - silenced: bot 那张嘴在本端被拧到 0（直播时移 / 本机接管 live 段，`speakerSilenced`）。
    ///   - isSpeaker: 这条是 `<房间>-speaker`（bot 本体），`silenced` 只管它。
    ///   - ducked: 正在按住说话。
    static func remoteVolume(muted: Bool, silenced: Bool, isSpeaker: Bool, ducked: Bool) -> Double {
        if muted || (silenced && isSpeaker) { return 0 }
        return Double(playerVolume(ducked: ducked))
    }

    // MARK: - 「按下 → 真正录到声音」

    /// 录音机 `record()` 返回以后，多久看一眼「有没有采样进来」（`AVAudioRecorder.currentTime > 0`）。
    static let firstAudioPoll: TimeInterval = 0.005
    /// 最多等多久；等不到就报超时（多半是会话没真切到可录）。
    static let firstAudioTimeout: TimeInterval = 3

    /// 日志行（`CCPTTTrace`，category `ptt`）：装机后按 `PTT_LATENCY` grep。
    /// - Parameters:
    ///   - firstAudioMs: 按下到第一批采样进来（nil ＝ 超时没等到）。
    ///   - sessionMs: 按下时等会话就绪花了多久。
    ///   - switched: 这次按下有没有切会话。
    static func latencyLine(firstAudioMs: Int?, sessionMs: Int, switched: Bool) -> String {
        let first = firstAudioMs.map(String.init) ?? "timeout"
        return "PTT_LATENCY first_audio_ms=\(first) session_ms=\(sessionMs) switched=\(switched ? 1 : 0)"
    }
}
