import Foundation

/// 按住说话时「暂停播放、松手继续」的规则 —— **纯逻辑**，只依赖 Foundation，离线可测
/// （`Tests/CCPTTAudioRulesTests.swift`）。执行在 `CCPTTPause`。
///
/// ## 来由（耗电案例第 8 项，`docs/power-background-2026-12.md`）
///
/// 原来按下是把播放**压低**到 0.1（只在外放时压）。Chris 12-20 09:19：「按住按钮的时候，你能先把声音扣住吗？
/// 不管是本地还是远程的，先暂停一下，我松手以后你再继续播。」—— 改成按下**暂停**、松手**继续**，走服务端播放状态
/// （`cc.playback.pause` / `resume`）：暂停会同步到所有设备，一起停一起继续（听的只有他一个人，09:20 认可）。
/// 不看耳机 / 外放路由：不管戴不戴耳机都暂停。
///
/// 按下当场本地先静（Chris 12-20 09:32：「无脑先把本地停一下，停了以后再发信号给服务器」）：本地播放器 pause、
/// 这个房间的远程音轨音量拧 0，同一帧做完；服务端暂停随后异步发。松手当场还原音量、撤掉本地「先停着」，
/// 再按播放（Chris 09:36：「松手直接把音量调回来，然后告诉服务器接着播就完了」）。
///
/// 12-21 08:57：按住说话不再有自己的一套暂停 / 继续 —— 按下在放就等于点一下「暂停」按钮、松手等于点一下「播放 / 继续」
/// 按钮，同一个函数同一条路径（`CCLocalReplyPlayer.perform`），可靠性跟按钮一样，不另加重试。
///
/// 服务端的暂停 ＝ 把状态的锚点记在当前位置、钟停（`playstate.pause`），直播段连播放器一起停（不再推流）；
/// 继续 ＝ 从锚点接着放（`playstate.resume`），不跳段、不重放。
nonisolated enum CCPTTAudioRules {
    /// 服务端播放状态里跟「按下要不要停」有关的那一位（`CCPlaySync.State.st`；老服务端由远程进度换算）。
    enum Play: Equatable { case playing, paused, idle }

    struct View: Equatable {
        var st: Play
        /// 当前段（只写日志用）。
        var fid: String
    }

    /// 按住期间本机用户自己按的播放控制。
    enum Manual: Equatable { case pause, stop, skip, other }

    /// 远程音轨该用的音量（`CCRoomSlot.enforceMute`）。三样叠加，任何一样要 0 就是 0：
    /// - `muted`：房间静音（用户设的，松手后照旧是 0）；
    /// - `silenced && isSpeaker`：bot 那张嘴被时移 / 本机接管 live 段压着（只管 `<房间>-speaker`）；
    /// - `pttSilenced`：按住说话期间整个房间临时静掉（Chris 12-20 09:32：按下当场就得停，不能等服务端停推流）。
    static func remoteVolume(muted: Bool, silenced: Bool, isSpeaker: Bool, pttSilenced: Bool) -> Double {
        (muted || pttSilenced || (silenced && isSpeaker)) ? 0 : 1
    }

    /// 按下时要不要发服务端暂停：**这个房间**在放（服务端说在放且没暂停，或本机正放着这个房间的段）。没在放什么都不做。
    static func shouldPause(_ v: View, localPlayingThisRoom: Bool) -> Bool {
        v.st == .playing || localPlayingThisRoom
    }

    /// 按住期间本机用户的这一下，要不要让松手**不**继续：只有暂停 / 停止 / 跳过（他明确不想接着听这段）。
    /// 继续、重播、±10 秒、一颗键都不算 —— 那些本来就是要放。
    static func blocksResume(_ m: Manual) -> Bool { m != .other }

    /// 松手要不要点「播放 / 继续」：按下时点过「暂停」就点（Chris 12-21 08:57：按住说话就是替用户点那两颗播放控制按钮）；
    /// 唯一例外是按住期间本机用户手动点了暂停 / 停止 / 跳过（`blocksResume`）—— 停止之后再点播放会变成从头重播，
    /// 暂停之后再点就把他的暂停顶掉了。
    static func shouldResume(paused: Bool, manualStop: Bool) -> Bool { paused && !manualStop }
}
