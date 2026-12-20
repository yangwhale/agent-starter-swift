import Foundation

/// 按住说话期间把 App 自己放出来的声音**压低**，松手恢复（耗电案例第 8 项，Chris 12-20 08:01）。
///
/// 为什么要它：平时会话改成纯播放（`.playback`）以后，按住说话录的是普通麦克风（`AVAudioRecorder`，
/// 本来就没有回声消除）。bot 正在外放时你按下去插话，外放的声音会原样漏进录音。
/// 压低以后漏进来的那点比你说话小得多，就不需要回声消除了。
///
/// 管四路声音（规则、音量值在 `CCPTTAudioRules`）：
/// - 远程 bot 的流（各房间的远程音轨，`CCRoomSlot.enforceMute`）
/// - 本地回复文件（`CCLocalReplyPlayer`）
/// - 直播时移在放的积压（`CCLiveTimeshift`）
/// - 历史语音 / 自己的原声回放（`CCHistoryAudio`、`CCVoiceClips`）
///
/// 只改音量、不暂停：暂停会被当成用户意图同步给服务端和别的设备（见 `CCPTTAudioRules.duckGain`）。
/// 后来才开始放的（压着时新起的播放器）也照压：各播放器建好时读 `volume`。
@MainActor
final class CCPTTDuck {
    static let shared = CCPTTDuck()

    /// 正在按住说话（压着）。
    private(set) var isDucked = false

    /// 各播放器此刻该用的音量。
    var volume: Float { CCPTTAudioRules.playerVolume(ducked: isDucked) }

    private struct Weak { weak var slot: CCRoomSlot? }
    private var slots: [Weak] = []

    private init() {}

    /// 房间槽位建好时登记（弱引用），压 / 还时要把它的远程音轨重设一遍。
    func register(_ slot: CCRoomSlot) {
        slots.removeAll { $0.slot == nil || $0.slot === slot }
        slots.append(Weak(slot: slot))
    }

    func set(_ on: Bool) {
        guard on != isDucked else { return }
        isDucked = on
        CCPTTTrace.mark(on ? "压低播放（按住说话）" : "恢复播放音量")
        for w in slots { w.slot?.refreshRemoteVolumes() }
        let v = volume
        CCLocalReplyPlayer.shared.setDuckVolume(v)
        CCLiveTimeshift.shared.setDuckVolume(v)
        CCHistoryAudio.shared.setDuckVolume(v)
        for w in slots { w.slot?.voiceNote.clips.setDuckVolume(v) }
    }
}
