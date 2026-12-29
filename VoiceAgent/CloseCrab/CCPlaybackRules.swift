import Foundation

/// 回复语音的播放控制该作用在谁身上 —— **纯逻辑**（2026-12-14 晚，Chris 21:51 那个 bug 之后抽出来）。
/// **只依赖 Foundation，离线可测**（`Tests/CCPlaybackRulesTests.swift`）。执行在 `CCLocalReplyPlayer.perform`。
///
/// ## 起因
///
/// Chris 12-14 21:51：「播着播着，服务器端把完整的音频文件生成完了，就推了过来，我的播放器随即切成播放本地文件。
/// 这时我点暂停……本地的播放没有暂停。结果就是在这种边界条件下我没法暂停，非得一直播到结束。」
///
/// 根因（原来的 `CCLocalReplyPlayer.routeToggle` / `toggle`）：
///
/// - 直播那段收到完整文件后点暂停，走 `handoffIfLive(mode: .toggle)`：把本地装好、**停在当前位置**，
///   但按 12-09 的设计**不给服务端发 pause**，而本地暂停又会**立刻把远程那路还回来**（`setSpeakerDucked(false)`）。
///   服务端还在推同一段 ⇒ 用户照样听见，界面上却已经是「继续」。
/// - 切到本地在放时点暂停（`toggle`）同理：本地停了、远程那路被还回来、服务端还在推同一段 ⇒ 声音不停。
/// - 就算给服务端发了 pause，服务端 `wait_playout` 原来见到暂停就「放行下一条」，下一段立刻开播，还是停不住
///   （服务端那半边一起修了，见 CloseCrab `voice/playback.py`）。
///
/// ## 规则
///
/// - **谁在出声就停谁**：本地装着这段 → 停本地；远程在推、本端听得见 → 停远程。
/// - **服务端也在管这段时同步过去**（远程正推着同一段，或者服务端说过这段轮到 App 本地播 `cc.reply.turn local`）：
///   暂停发 `cc.playback.pause {fid}`、继续发 `cc.playback.resume {fid}`，两边状态一致；
///   本地切过来在放、远程还推着同一段时，暂停先保持远程静音，等服务端停了再还（`keepDuck` ＋ `releaseDuck`），
///   中间那一下 RPC 往返也听不见重复的声音。
/// - **点的这段此刻没在出声**（按下去那一刻刚好播完、自动接到下一段）：暂停作用在「此刻在出声的那个」上；
///   什么都没在出声 → `holdNext`，接下来自动开播的那段先停住。
/// - 一颗键（耳机、锁屏、手表）不点名：按 `currentFid` 认当前段，再按出声没出声解释成暂停 / 继续。
/// - 正在切到本地（`handoff` 还在拉进度）时按的暂停 / 继续，**当场记进切换里**（`fold`），切完按最后一次的意思停 / 放。
///
/// ## 暂停 / 继续 / 跳过（Chris 2026-12-14 22:49 拍板，服务端配套见 CloseCrab `docs/voice-reply-pipeline.md`）
///
/// - **暂停 ＝ 整个队列一起停**：当前段停住，后面排着的、暂停期间新到的回复都不出声（服务端排着，整段音频照样推过来）。
///   两段之间按的暂停（`holdNext`）也告诉服务端（不点名的 `cc.playback.pause`）：下一段装好先停在 0 秒。
/// - **继续** ＝ 从停住的位置接着放，队列按顺序往下。
/// - **跳过本段**（`skip`，气泡上 ⏭、耳机「下一曲」/ AirPods 双击）＝ 这段结束（按钮回到「播放」，可重播），
///   下一段立刻开播；暂停着按 ＝ 跳过＋继续。后面没段时 ＝ 这段直接播完、结束播放（12-21 13:49 起按钮不再置灰）。
/// - 用户发了新消息而暂停着 ⇒ 服务端解除暂停、丢掉旧的排队段（`cc.reply.turn skip`）、发 `cc.reply.stop`
///   让这边停掉停着的本地段，对新消息的回答立刻播 —— App 这边不用自己判。
/// - 原来「一按暂停就跳到下一段」（09-16 起）不要了，不留开关（Chris 22:49 第 5 条）。
nonisolated enum CCPlaybackRules {
    /// 用户的操作。
    enum Intent: Equatable {
        /// 一颗键（耳机、锁屏、手表），按此刻出声没出声解释。
        case toggle
        case pause
        /// 继续 / 播放。
        case resume
        case stop
        /// 前后拖，秒数（负数往回）。
        case seek(Double)
        case replay
        /// 跳过本段：这段结束（可重播），队列里的下一段立刻开播（暂停着按也一样）。
        case skip
    }

    /// 一个房间此刻的播放状态。**单一来源**：本地播放器、远程进度、远程在本端压没压、服务端说轮到谁，都从这里读。
    struct Snapshot: Equatable {
        /// 本地播放器装着的这个房间的段（暂停也算）；没装 / 装着别的房间 nil。
        var localFid: String?
        var localPlaying = false
        /// 服务端播放器（`cc.playback.progress`）。
        var remoteActive = false
        var remotePaused = false
        var remoteFid = ""
        var remoteTotal: Double?
        /// 远程那路在本端被压着（本地在出声 / 时移在放积压）—— 远程「在推」也听不见。
        var ducked = false
        /// 服务端说轮到 App 本地播的那段（`CCReplyQueue` 正在放的）。
        var turnFid: String?
        /// 服务端队列里排在当前段后面、还没轮到的段数（`cc.playback.progress` 的 `queued`；老服务端没有 ＝ 0）。
        /// 只作诊断记录：12-21 起「跳过本段」不再据此置灰（`skipButton`）。
        var queued = 0

        init(localFid: String? = nil, localPlaying: Bool = false, remoteActive: Bool = false,
             remotePaused: Bool = false, remoteFid: String = "", remoteTotal: Double? = nil,
             ducked: Bool = false, turnFid: String? = nil, queued: Int = 0) {
            self.localFid = localFid
            self.localPlaying = localPlaying
            self.remoteActive = remoteActive
            self.remotePaused = remotePaused
            self.remoteFid = remoteFid
            self.remoteTotal = remoteTotal
            self.ducked = ducked
            self.turnFid = turnFid
            self.queued = queued
        }
    }

    enum Action: Equatable {
        /// 停本地。`keepDuck` ＝ 先别把远程那路还回来（远程还推着同一段，等 `releaseDuck`）。
        case localPause(keepDuck: Bool)
        case localResume
        case localSeek(Double)
        case localStop
        /// 本地从头放这段。
        case localPlay(String)
        /// 从远程当前位置切到本地（再挪 `delta` 秒）；`paused` ＝ 装好先不出声。
        case handoff(String, delta: Double, paused: Bool)
        /// 远程已经停了：丢掉时移里重复的那份，本地没在出声就把远程那路还回来。
        case releaseDuck
        case remotePause(String)
        case remoteResume(String)
        case remoteStop
        /// 比例 -1…1（服务端协议）。
        case remoteSeek(Double)
        /// 远程重播；带 fid 时服务端重播不了再用 `cc.audio` 取回来本地放。nil ＝ 当前段。
        case remoteReplay(String?)
        /// 跳过本段（`cc.playback.skip`）。空串 ＝ 服务端的当前段。
        case remoteSkip(String)
        /// 什么都没在出声：接下来自动开播的那段先停住（`holdWindow` 秒内有效），并告诉服务端（不点名的暂停）。
        case holdNext
        case clearHold
    }

    /// `holdNext` 管多久：按下暂停那一刻刚好在两段之间，下一段一般 0.25 秒内就开播（`CCReplyQueue` 的节拍）。
    static let holdWindow: TimeInterval = 3
    /// 远程总长未知时 ±N 秒换成的比例（同耳机遥控、原来的 `remoteRatio`）。
    static let unknownTotalRatio = 0.15

    // MARK: - 派生

    /// 服务端状态从 prev 变到现在，算不算「开始出声」（新的一段 / 从停着变成在放）。同一段在放着的对表、拖动不算。
    static func startsAudible(prevPlaying: Bool, prevFid: String, playing: Bool, fid: String) -> Bool {
        playing && !fid.isEmpty && !(prevPlaying && prevFid == fid)
    }

    /// 远程正在推（含暂停）这一段。
    static func remoteOn(_ s: Snapshot, _ fid: String) -> Bool {
        s.remoteActive && !fid.isEmpty && s.remoteFid == fid
    }

    /// 远程那路此刻听得见。
    static func remoteAudible(_ s: Snapshot) -> Bool {
        s.remoteActive && !s.remotePaused && !s.ducked && !s.remoteFid.isEmpty
    }

    /// 服务端也在管这段（推着它，或者在等 App 本地播完它）：暂停 / 继续要同步过去。
    static func serverTracks(_ s: Snapshot, _ fid: String) -> Bool {
        remoteOn(s, fid) || s.turnFid == fid
    }

    /// 这段此刻在出声。
    /// ⚠️ 本地装着这段**也要看远程**：本地停着、远程还推着同一段（老版本切过来暂停后的样子）时，这段是在出声的。
    static func audible(_ s: Snapshot, _ fid: String) -> Bool {
        (s.localFid == fid && s.localPlaying) || (remoteOn(s, fid) && !s.remotePaused && !s.ducked)
    }

    /// 一颗键不点名时作用于哪段：在出声的优先（本地 → 远程），其次本地装着的，最后远程记着的（可重播）。
    static func currentFid(_ s: Snapshot) -> String? {
        if let l = s.localFid, s.localPlaying { return l }
        if remoteAudible(s) { return s.remoteFid }
        if let l = s.localFid { return l }
        return s.remoteFid.isEmpty ? nil : s.remoteFid
    }

    /// 气泡上「跳过本段」那颗：只画在**当前段**上（服务端在推它、或者轮到 App 本地播它），画了就能按。
    /// **后面没有排着的段也能按**（Chris 12-21 13:49：「哪一条都可以点，最后一条就等于直接播完，直接让它结束播放」）——
    /// 服务端把这段结束、状态回空闲（不重播、不跳到别处），结果照常经 `cc.playback.state` 同步到各端。
    /// 12-14 22:49 ~ 12-21 是按 `queued > 0` 置灰的。返回 (画不画, 能不能按)。
    static func skipButton(_ s: Snapshot, _ fid: String?) -> (show: Bool, enabled: Bool) {
        guard let fid, serverTracks(s, fid) else { return (false, false) }
        return (true, true)
    }

    /// 秒数换成服务端 seek 的比例。总长未知退回 ±15%。
    static func ratio(_ seconds: Double, total: Double?) -> Double {
        guard let total, total > 0 else { return seconds >= 0 ? unknownTotalRatio : -unknownTotalRatio }
        return min(max(seconds / total, -1), 1)
    }

    /// 自动开播的那段要不要先停住（`holdNext` 还在有效期内）。
    static func startsPaused(now: Date, holdUntil: Date?) -> Bool {
        guard let holdUntil else { return false }
        return now < holdUntil
    }

    // MARK: - 切换途中按的

    /// 正在切到本地（还没装好）时按了键：返回切完以后该不该停着；不影响切换的操作返回 nil。
    /// `toggle` 按切换此刻的意思翻（调用方还要把它换成明确的 pause / resume 再排队，别切完又翻一次）。
    static func fold(_ intent: Intent, wantPaused: Bool) -> Bool? {
        switch intent {
        case .pause, .stop: true
        case .resume: false
        case .toggle: !wantPaused
        case .seek, .replay, .skip: nil
        }
    }

    // MARK: - 决定

    /// 用户对 `fid` 这段（nil ＝ 一颗键，不点名）做了 `intent`：按顺序要做的动作。
    static func decide(_ intent: Intent, fid: String?, hasFile: (String) -> Bool, _ s: Snapshot) -> [Action] {
        let f = fid ?? currentFid(s)
        switch intent {
        case .toggle:
            guard let f else { return [] }
            return decide(audible(s, f) ? .pause : .resume, fid: f, hasFile: hasFile, s)
        case .pause:
            return pause(f, hasFile: hasFile, s)
        case .resume:
            guard let f else { return [] }
            return resume(f, hasFile: hasFile, s)
        case .stop:
            var a: [Action] = [.clearHold]
            if s.localFid != nil { a.append(.localStop) }
            if s.remoteActive, fid == nil || s.remoteFid == fid { a.append(.remoteStop) }
            return a
        case let .seek(d):
            return seek(d, f, hasFile: hasFile, s)
        case .replay:
            guard let f else { return [.clearHold, .remoteReplay(nil)] }
            var a: [Action] = [.clearHold]
            if hasFile(f) {
                a.append(.localPlay(f))
                // 服务端还停在这一段上：一并放开（不然它一直等着、后面的段全卡住），远程那路本端压着听不见。
                if remoteOn(s, f), s.remotePaused { a.append(.remoteResume(f)) }
                return a
            }
            if s.localFid != nil { a.append(.localStop) }
            a.append(.remoteReplay(f))
            return a
        case .skip:
            // 本地装着这段（在放 / 停着都算）先停掉 —— 按钮回到「播放」，文件还在，点了从头放；
            // 再告诉服务端结束这段、开播下一段（两段之间暂停着时，它顺带取消「下一段先停住」）。
            var a: [Action] = [.clearHold]
            guard let f else { return a + [.remoteSkip("")] }
            if s.localFid == f { a.append(.localStop) }
            a.append(.remoteSkip(f))
            return a
        }
    }

    private static func pause(_ f: String?, hasFile: (String) -> Bool, _ s: Snapshot) -> [Action] {
        if let f, let a = pauseSounding(f, hasFile: hasFile, s) { return a }
        // 点的这段此刻没在出声（按下去那一刻刚好放完 / 换段）：停此刻在出声的那个。
        if let l = s.localFid, s.localPlaying, let a = pauseSounding(l, hasFile: hasFile, s) { return a }
        if remoteAudible(s), let a = pauseSounding(s.remoteFid, hasFile: hasFile, s) { return a }
        return [.holdNext]
    }

    /// `f` 在出声就停它；没在出声 nil。
    private static func pauseSounding(_ f: String, hasFile: (String) -> Bool, _ s: Snapshot) -> [Action]? {
        if s.localFid == f, s.localPlaying {
            if remoteOn(s, f), !s.remotePaused {
                // ⭐ Chris 12-14 21:51 那一条：切到本地在放、服务端还推着同一段。
                // 本地先停、远程先别还；等服务端停了再还（中间那一下往返也听不见重复）。
                return [.localPause(keepDuck: true), .remotePause(f), .releaseDuck]
            }
            if serverTracks(s, f) { return [.localPause(keepDuck: false), .remotePause(f)] }
            return [.localPause(keepDuck: false)]
        }
        if s.localFid == f, remoteOn(s, f), !s.remotePaused {
            // 本地已经停着、远程还推着同一段（老版本切过来暂停后留下的状态）：停服务端。
            return [.remotePause(f), .releaseDuck]
        }
        if remoteOn(s, f), !s.remotePaused, !s.ducked {
            // 远程在出声：停服务端。文件到了就顺手装到本地、停在同一个位置（继续时本地接着放）——
            // 先停服务端再装，位置是停住那一刻的，不用补偿往返时间。
            var a: [Action] = [.remotePause(f)]
            if hasFile(f) { a.append(.handoff(f, delta: 0, paused: true)) }
            return a
        }
        return nil
    }

    private static func resume(_ f: String, hasFile: (String) -> Bool, _ s: Snapshot) -> [Action] {
        var a: [Action] = [.clearHold]
        if s.localFid == f {
            if !s.localPlaying { a.append(.localResume) }
            // 服务端也在管这段：它停着（或者只是记着「App 暂停了」）就一起放开。
            if serverTracks(s, f), !remoteOn(s, f) || s.remotePaused { a.append(.remoteResume(f)) }
            return a
        }
        if remoteOn(s, f) {
            if s.remotePaused {
                if hasFile(f) {
                    // 先按停住的位置装到本地接着放，再放开服务端（它本端压着，听不见重复）。
                    a.append(.handoff(f, delta: 0, paused: false))
                }
                a.append(.remoteResume(f))
                return a
            }
            if s.ducked {
                // 远程在推、本端压着（本地装着别的段）：界面上是「播放」，按了就该听见这段。
                if hasFile(f) {
                    a.append(.handoff(f, delta: 0, paused: false))
                } else if s.localFid != nil {
                    a.append(.localStop)
                }
            }
            return a
        }
        // 不在放：从头放。
        if hasFile(f) {
            a.append(.localPlay(f))
            return a
        }
        if s.localFid != nil { a.append(.localStop) }
        a.append(.remoteReplay(f))
        return a
    }

    private static func seek(_ d: Double, _ f: String?, hasFile: (String) -> Bool, _ s: Snapshot) -> [Action] {
        guard let f else { return [.remoteSeek(ratio(d, total: s.remoteTotal))] }
        if s.localFid == f {
            var a: [Action] = [.localSeek(d)]
            // 远程还推着同一段：跟着挪，两边位置一致（不然本地先播完、远程那截尾巴会被还回来再念一遍）。
            if remoteOn(s, f), let t = s.remoteTotal, t > 0 { a.append(.remoteSeek(ratio(d, total: t))) }
            return a
        }
        guard remoteOn(s, f) else { return [] }
        if hasFile(f) {
            // 在远程位置上挪 d 秒切到本地；远程暂停着就还停着。远程跟着挪。
            let paused = s.remotePaused && !s.ducked
            var a: [Action] = [.handoff(f, delta: d, paused: paused)]
            if let t = s.remoteTotal, t > 0 { a.append(.remoteSeek(ratio(d, total: t))) }
            return a
        }
        var a: [Action] = []
        if s.localFid != nil { a.append(.localStop) }   // 本地装着别的段：停掉、还远程，不然远程动了也听不见
        a.append(.remoteSeek(ratio(d, total: s.remoteTotal)))
        return a
    }
}
