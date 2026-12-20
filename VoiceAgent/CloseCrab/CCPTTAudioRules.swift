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
/// 这个房间的远程音轨音量拧 0，同一帧做完；服务端暂停随后异步发。
///
/// 服务端的暂停 ＝ 把状态的锚点记在当前位置、钟停（`playstate.pause`），直播段连播放器一起停（不再推流）；
/// 继续 ＝ 从锚点接着放（`playstate.resume`），不跳段、不重放。
nonisolated enum CCPTTAudioRules {
    /// 服务端播放状态里跟这件事有关的几位（`CCPlaySync.State` 的子集；老服务端由远程进度换算）。
    enum Play: Equatable { case playing, paused, idle }

    struct View: Equatable {
        var st: Play
        /// 当前段（idle 时是刚放完的那段）。
        var fid: String
        /// 暂停按在两段之间：下一段装好先停在 0 秒。
        var hold: Bool = false
        /// 排在当前段后面的段。
        var queue: [String] = []
    }

    /// 按下那一刻记下的「这次是我们停的」。
    struct Hold: Equatable {
        /// 按下时在放的段。
        var fid: String
        /// 按下时排在它后面的段：暂停 RPC 到服务端时这段刚好放完，服务端会记成「下一段先停住」，
        /// 松手时停着的就是队列里的下一段 —— 那也是我们停的。
        var queue: [String]
    }

    /// 远程音轨该用的音量（`CCRoomSlot.enforceMute`）。三样叠加，任何一样要 0 就是 0：
    /// - `muted`：房间静音（用户设的，松手后照旧是 0）；
    /// - `silenced && isSpeaker`：bot 那张嘴被时移 / 本机接管 live 段压着（只管 `<房间>-speaker`）；
    /// - `pttSilenced`：按住说话期间整个房间临时静掉（Chris 12-20 09:32：按下当场就得停，不能等服务端停推流）。
    static func remoteVolume(muted: Bool, silenced: Bool, isSpeaker: Bool, pttSilenced: Bool) -> Double {
        (muted || pttSilenced || (silenced && isSpeaker)) ? 0 : 1
    }

    /// 松手时远程音轨的临时静掉什么时候还原：要继续 ⇒ 等继续发出去、回来以后（服务端那路重新推了再出声）；
    /// 不继续 ⇒ 马上还原（按房间静音设置，见 `remoteVolume`）。本地播放器的「先停着」松手当场撤掉，跟服务端状态走。
    static func restoreRemoteAfterResume(resuming: Bool) -> Bool { resuming }

    /// 按下时要不要发服务端暂停：**这个房间**在放（服务端说在放且没暂停，或本机正放着这个房间的段）。没在放什么都不做。
    static func shouldPause(_ v: View, localPlayingThisRoom: Bool) -> Bool {
        v.st == .playing || localPlayingThisRoom
    }

    /// 按下时要记的那一笔（`shouldPause` 为真时）。
    static func hold(for v: View) -> Hold { Hold(fid: v.fid, queue: v.queue) }

    /// 松手时要不要发继续。只有**我们停的、而且停着的还是我们停的那样**才继续：
    /// - 按下时没停（`hold == nil`）→ 不动；
    /// - 期间本机用户自己按过播放控制（暂停 / 继续 / 重播 / 跳过 / ±10 秒，`manual`）→ 不动，听他的；
    /// - 现在停着、停的是按下时那段（或按下时排在后面的段：暂停撞上换段被记成「下一段先停住」）→ 继续；
    /// - 现在是两段之间「下一段先停住」→ 继续（取消先停住）；
    /// - 其他（已经在放 ＝ 别的设备按了继续 / 重播 / 跳过；空闲 ＝ 被停止或放完；停在一段不相干的段上）→ 不动。
    static func shouldResume(_ hold: Hold?, manual: Bool, now: View) -> Bool {
        guard let hold, !manual else { return false }
        switch now.st {
        case .paused:
            return !now.fid.isEmpty && (now.fid == hold.fid || hold.queue.contains(now.fid))
        case .idle:
            return now.hold
        case .playing:
            return false
        }
    }
}
