import Foundation

/// 按住说话时「压低播放」的规则 —— **纯逻辑**，只依赖 Foundation，离线可测
/// （`Tests/CCPTTAudioRulesTests.swift`）。执行在 `CCPTTDuck`（各播放器）和 `CCRoomSlot.enforceMute`（远程音轨）。
///
/// ## 来由（耗电案例第 8 项，`docs/power-background-2026-12.md`）
///
/// 12-20 同一批改动里本来还有「共享模式平时纯播放、按下才切到可录」，实测按下切类别开麦至少 1.5 秒，
/// Chris 08:42 判定不可接受、撤回，会话回到常驻 `.playAndRecord`（见 `CCAudioSessionPolicy`）。
/// 压低这部分 Chris 要求留着：bot 外放时按下插话，压低后漏进麦克风的那点比你说话小得多，也听得清自己。
nonisolated enum CCPTTAudioRules {
    /// 按住说话期间，App 自己放出来的声音（远程 bot 的流、本地回复文件、时移积压、历史语音）压到多少。
    ///
    /// **压低、不暂停**：暂停要跟服务端播放状态同步（`CCPlaybackRules` / `CCPlaySyncDriver` 会把本地
    /// 暂停当成用户意图同步出去、或者按服务端状态又放起来），按一下说话不该改别的设备上的播放状态。
    /// 0.1 ≈ −20 dB：外放时漏进麦克风的 bot 声音比你说话小得多（STT 听不出来），又还能隐约听见在说什么，
    /// 松手原样恢复。戴耳机时本来就没有回声，不压（见 `shouldDuck`）。
    static let duckGain: Float = 0.1

    /// 这次按下要不要压低：**只有外放（扬声器）才压**。戴耳机（有线 / 蓝牙 / AirPods）、听筒时
    /// 声音不会漏进麦克风，压低没有意义，反而让人以为声音坏了（Chris 12-20 09:02：「为啥用耳机听的时候也被压低了」）。
    /// - Parameter outputIsSpeaker: 当前音频输出走的是不是扬声器（iOS 看 `currentRoute.outputs` 里有没有
    ///   `.builtInSpeaker`；Mac 拿不到可靠的路由时按扬声器算）。
    static func shouldDuck(outputIsSpeaker: Bool) -> Bool { outputIsSpeaker }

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
}
