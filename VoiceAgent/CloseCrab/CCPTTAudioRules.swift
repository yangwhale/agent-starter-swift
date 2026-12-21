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
/// 要继续就异步发继续、不等回执（Chris 09:36：「松手直接把音量调回来，然后告诉服务器接着播就完了」）。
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
    /// - Parameter resumePending: 上一次松手的继续还在发 / 重试或欠着 —— 状态可能还停着，也算在放（不然这次按下不停、
    ///   松手也不发继续，欠的那次就没人还了）。
    static func shouldPause(_ v: View, localPlayingThisRoom: Bool, resumePending: Bool = false) -> Bool {
        v.st == .playing || localPlayingThisRoom || resumePending
    }

    /// 按住期间本机用户的这一下，要不要让松手**不**继续：只有暂停 / 停止 / 跳过（他明确不想接着听这段）。
    /// 继续、重播、±10 秒、一颗键都不算 —— 那些本来就是要放。
    static func blocksResume(_ m: Manual) -> Bool { m != .other }

    /// 松手要不要发继续（Chris 12-21 08:20 之后的简化版）：**这次按住期间我们发过暂停，松手就发继续**；
    /// 唯一例外是按住期间本机用户手动点过暂停 / 停止 / 跳过（`blocksResume`）。
    ///
    /// **不看此刻的状态**（停在哪段、换没换段、有没有「下一段先停住」）。原来要求「还停在按下时那段 / 排在后面的段」，
    /// 12-21 00:18 那次判成不继续、一次继续都没发，服务端从此一直「用户暂停中」，后面 4 段推到 App 都不放
    /// （服务端 12-20 17:45 起新消息不再自动解除暂停，没了兜底）。服务端的继续本身就是「从当前状态接着放」，
    /// 已经在放时是空操作，没有必要在 App 这边再判一次。连按时由最后一次松手负责继续（`CCPTTPause`）。
    static func shouldResume(paused: Bool, manualStop: Bool) -> Bool { paused && !manualStop }

    // MARK: - 继续的可靠性（Chris 12-21 08:45）

    /// 继续没收到回执（超时 / 报错 / 服务端那张嘴不在）后的重试间隔：0.5、1、2 秒，最多再试 3 次（一共 4 次、约 3.5 秒加 RPC 超时）。
    /// 暂停不重试：丢了只是按住那几秒没停服务端（本地已静音），不值得。
    static let resumeRetryDelays: [Double] = [0.5, 1, 2]

    enum ResumeStep: Equatable {
        /// 收到回执（`ok` 真假都算 —— 服务端答了就是到了），停。
        case done
        /// 隔这么多秒再发一次。
        case retry(after: Double)
        /// 都失败了（多半断线）：记「欠一次继续」，连上后补发。
        case owe
    }

    /// 第 `attempt` 次（从 0 数）发完继续之后下一步。又按下 / 手动点了暂停等在执行层取消，不在这里。
    static func nextResumeStep(attempt: Int, acked: Bool) -> ResumeStep {
        if acked { return .done }
        return attempt < resumeRetryDelays.count ? .retry(after: resumeRetryDelays[attempt]) : .owe
    }

    /// 连上服务端时要不要补发欠着的继续：欠着、没在按着说话（那次松手会发）、没有正在发的。
    /// 手动点了暂停 / 停止 / 跳过时欠账已经当场清掉（`blocksResume`），所以这里不用再看手动。
    static func replayOwed(owed: Bool, holding: Bool, sending: Bool) -> Bool { owed && !holding && !sending }
}
