import Foundation

/// 按住说话的音频会话规则 —— **纯逻辑**，只依赖 Foundation，离线可测（`Tests/CCPTTAudioRulesTests.swift`）。
/// 执行在 `CCAudioSessionPolicy.Observer.apply`（选会话）、`CCAudioSessionPolicy.beginVoiceNote / endVoiceNote`（切换时机）。
///
/// ## 来由（耗电案例第 8 项，`docs/power-background-2026-12.md`）
///
/// 2026-12-07 起两种模式都**常驻**一个可录的 `.playAndRecord` 会话，图的是按下零等待。
/// 2026-12-20 通宵 2×2 实测：`.playAndRecord` 这个**类别本身**就让系统音频进程 audiomxd
/// 多吃约 3 个百分点 CPU（12.26% → 8.89%，0 房间也一样 −2.86%），跟开没开语音处理基本无关。
///
/// Chris 12-20：
/// - 08:01 平时纯播放、按住说话才开麦；后台、锁屏能持续播放是根本，不能动。
/// - 08:15 按下时**不做任何额外处理**（不暂停、不压低播放，有回声就让它有）。目标只有一个：
///   **按下到开始录到声音越快越好**。而从 `.playback` 切到可录本身就是一次转换，可能慢 ——
///   所以做成两档都留着，装机实测后定：
///
/// | 档 | 平时（共享模式） | 按下 | 语音处理 |
/// |---|---|---|---|
/// | **A 省电档**（默认） | `.playback` | 切到 `voiceNoteTransient` 再 `record()`；松手 `releaseLinger` 秒后切回 | 不动 |
/// | **B 最快档** | 常驻 `voiceNoteTransient`（PlayAndRecord） | 直接 `record()`，不切类别 | 平台语音处理关（`setPlatformVoiceProcessingAllowed(false)`） |
///
/// 切档：启动参数 `-ccPTTSessionMode B`（或 `A`），任何构建都认（读 `UserDefaults`，启动参数会映射进去）；
/// 没给就用 `defaultMode`。档位在启动时定，运行中不变。
///
/// ## 会话怎么选
///
/// | 情况 | 会话 |
/// |---|---|
/// | 引擎在录（语音常开，连语音助手） | SDK 的通话配置（`.call`），两档都不变 |
/// | 独占音频开着 | 常驻 `voiceNoteResident`（`.resident`），两档都不变 —— 后台挂麦、锁屏捏 AirPods 开录都靠它 |
/// | 独占音频关着、正在按住说话（含松手后的 `releaseLinger`） | `voiceNoteTransient`（`.recordTransient`） |
/// | 独占音频关着、平时 | A 档 `.playback` ／ B 档 `.recordTransient` |
///
/// 耗电测试参数 `-ccPowerNoVP`（`forcePlayback`）沿用原来的语义：不在按住说话时一律 `.playback`。
nonisolated enum CCPTTAudioRules {
    enum Mode: String, Equatable {
        /// A 省电档：平时 `.playback`，按下才切可录。
        case saver = "A"
        /// B 最快档：始终可录（PlayAndRecord）、关平台语音处理，按下不切类别。
        case fastest = "B"
    }

    /// 没给启动参数时用哪档。先用 A（Chris 12-20 08:15），装机实测后再定。
    static let defaultMode: Mode = .saver

    /// 启动参数的键：`-ccPTTSessionMode A|B`。
    static let modeKey = "ccPTTSessionMode"

    /// 解析启动参数。认 `A` / `B`（大小写不敏感，前后空白去掉），别的一律退回 `defaultMode`。
    static func mode(launchValue: String?) -> Mode {
        guard let v = launchValue?.trimmingCharacters(in: .whitespaces).uppercased(), !v.isEmpty else { return defaultMode }
        return Mode(rawValue: v) ?? defaultMode
    }

    /// 本次进程用哪档（启动时定）。
    static let current: Mode = mode(launchValue: UserDefaults.standard.string(forKey: modeKey))

    /// 这一档要不要关平台语音处理。
    static func disablesPlatformVoiceProcessing(_ mode: Mode) -> Bool { mode == .fastest }

    enum SessionKind: Equatable, CustomStringConvertible {
        /// 引擎在录（语音常开）：SDK 的 `.playAndRecordSpeaker / Receiver`。
        case call
        /// 独占音频：常驻可录、不混音（`voiceNoteResident`）。
        case resident
        /// 共享模式可录：混音、只用机身麦（`voiceNoteTransient`）。A 档按住说话时用，B 档常驻。
        case recordTransient
        /// 平时只放音（`AudioSessionConfiguration.playback`）。
        case playback

        var canRecord: Bool { self != .playback }

        var description: String {
            switch self {
            case .call: "通话"
            case .resident: "常驻可录"
            case .recordTransient: "共享可录"
            case .playback: "只放音"
            }
        }
    }

    /// 选会话。
    /// - Parameters:
    ///   - recording: 引擎报上来的 `isRecordingEnabled`（LiveKit 麦克风在采集）。
    ///   - voiceNote: 正在按住说话（或刚松手、还在 `releaseLinger` 里）。
    ///   - headsetControl: 「独占音频」开着。
    ///   - mode: A / B 档。
    ///   - forcePlayback: 耗电测试参数 `-ccPowerNoVP`（只在 Debug ＋ 总开关下为真）。
    static func sessionKind(recording: Bool, voiceNote: Bool, headsetControl: Bool,
                            mode: Mode = defaultMode, forcePlayback: Bool = false) -> SessionKind {
        if recording { return .call }
        if forcePlayback, !voiceNote { return .playback }
        if headsetControl { return .resident }
        if voiceNote || mode == .fastest { return .recordTransient }
        return .playback
    }

    /// 按下时会不会要切会话（打点里一起报：切了的那次慢多少）。
    static func pressNeedsSwitch(recording: Bool, lingering: Bool, headsetControl: Bool,
                                 mode: Mode = defaultMode, forcePlayback: Bool = false) -> Bool {
        let before = sessionKind(recording: recording, voiceNote: lingering, headsetControl: headsetControl,
                                 mode: mode, forcePlayback: forcePlayback)
        let during = sessionKind(recording: recording, voiceNote: true, headsetControl: headsetControl,
                                 mode: mode, forcePlayback: forcePlayback)
        return before != during
    }

    // MARK: - 松手后先别急着切回（A 档）

    /// 松手后可录会话再留多久才切回 `.playback`。
    ///
    /// 连着说几段（说一段、补一句）时，每段都切一来一回，第二段按下又要等一次切换。
    /// 留 2 秒：够「松手 → 想起来再补一句」，又短到不影响省电（省的是挂一整天的那部分）。
    static let releaseLinger: TimeInterval = 2

    // MARK: - 「按下 → 第一帧有效录音」

    /// 录音机 `record()` 返回以后，多久看一眼「有没有采样进来」（`AVAudioRecorder.currentTime > 0`）。
    static let firstAudioPoll: TimeInterval = 0.005
    /// 最多等多久；等不到就报超时（多半是会话没真切到可录）。
    static let firstAudioTimeout: TimeInterval = 3

    /// 日志行（`CCPTTTrace`，category `ptt`）：装机后按 `PTT_LATENCY` grep。
    /// - Parameters:
    ///   - firstAudioMs: 按下到第一批采样进来（nil ＝ 超时没等到）。
    ///   - sessionMs: 按下时等会话就绪花了多久。
    ///   - switched: 这次按下有没有切会话。
    ///   - mode: 当前档位（A / B）。
    static func latencyLine(firstAudioMs: Int?, sessionMs: Int, switched: Bool, mode: Mode) -> String {
        let first = firstAudioMs.map(String.init) ?? "timeout"
        return "PTT_LATENCY mode=\(mode.rawValue) first_audio_ms=\(first) session_ms=\(sessionMs) switched=\(switched ? 1 : 0)"
    }
}
