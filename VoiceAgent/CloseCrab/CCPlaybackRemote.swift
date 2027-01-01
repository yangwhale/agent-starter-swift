import Foundation
import LiveKit
import Observation

/// 遥控**服务端那个播放器** —— 跟飞书卡片上那五个按钮是同一个东西。
///
/// ## 这不是控制本地播放
///
/// bot 说话的音频是服务端合成好、通过 LiveKit 推下来的一条实时流。
/// 手机这边只是**听众**，没有可以暂停的本地缓冲。
/// 所以「暂停」必须是一次**回到服务端的调用**：让那边的播放器停止往外推帧。
///
/// ⇒ 顺带的好处：手机上按暂停，**飞书卡片上的进度条会跟着停** ——
/// 两边操作的本来就是同一个播放器实例，不是两套状态。
///
/// ## 服务端早就做好了，这边一直是空的
///
/// `closecrab/voice/livekit_out.py` 里的 `_register_playback_rpc()`
/// 把六个方法注册在 `<房间名>-speaker` 这个参与者上，注释原话是
/// 「让 app 能遥控」—— 当初就是按这个目标做的。
/// 2026-09-22 之前客户端一个调用都没有。
///
/// ## 为什么是 RPC 不是数据消息
///
/// 抄服务端注释里的理由：这几个都是**动作**，而且调用方要知道成没成 ——
/// 「已经播完了」之后按暂停应该返回失败，不是静默无事发生。
/// 数据消息是单向的，给不了回执。
@MainActor
@Observable
final class CCPlaybackRemote {
    /// 播放器里**有没有东西**。⚠️ **暂停时它也是 true** ——
    /// 服务端那一位是 `state != IDLE`，暂停时播放器还咬着这段音频。
    /// 所以它只能用来判断「要不要显示这条控制栏」，
    /// **不能用来画暂停/播放按钮**（那是 `isPaused`）。
    private(set) var isActive = false

    /// 停住了、但随时能继续。
    ///
    /// ⚠️ **这一位必须从服务端单独拿，不能用 `!isActive` 推。**
    /// 2026-09-22 第一版就是用 `isActive` 画的按钮，
    /// 结果**暂停之后图标不变**，Chris 的原话是
    /// 「我上哪去找播放按钮去？等于现在只能暂停，不能再恢复播放」。
    ///
    /// ⇒ 一般化：**一个布尔值的名字告诉你它叫什么，不告诉你它排除了什么。**
    /// `active` 排除的是「空」，不是「暂停」—— 这得去读服务端实现才知道。
    private(set) var isPaused = false
    /// 已播秒数。
    private(set) var played: Double = 0
    /// 总秒数。
    ///
    /// ⚠️ **可以是 nil，而且必须当回事。** 服务端在音频还没生成完时
    /// 会如实传 null（它的注释写着「别编一个分母」）。
    /// 这里跟着传 nil，界面**不许**在这种时候画进度条 ——
    /// 画了就会显示成「快播完了」，而实际上它还在生成。
    private(set) var total: Double?
    /// 当前这段的 id。重播用得上，但一般不用自己传（不传就是重播当前段）。
    private(set) var fid = ""
    /// 服务端队列里排在当前段后面还没轮到的段数（2026-12-14 22:49 起 `progress` 带；老服务端没有 ＝ 0）。
    /// 12-14 ~ 12-21 气泡上「跳过本段」据此置灰；12-21 13:49 起最后一段也能跳（`CCPlaybackRules.skipButton`），只剩诊断用。
    private(set) var queued = 0
    /// 搁置的段 → 停在第几秒（服务端 `cc.playback.state` 的 `shelved`，2026-12-22）。老服务端没有，一直是空。
    private(set) var shelved: [String: Double] = [:]

    /// **播完了，但还能再听一遍。**
    ///
    /// 服务端播完时是这么收尾的（`player.py` 里的原话）：
    /// 「播完保留 fid 和位置，只把 active 翻成 False —— 卡片要靠这个
    ///  显示『已播完』并且让重播按钮还知道播的是哪一段」。
    ///
    /// ⇒ **飞书卡片一直用对了，是我这边把它扔了。** 第一版界面挂在
    /// `isActive` 上，播完就整条消失 —— Chris 2026-09-22：
    /// 「现在最高频的操作就是『刚才那一段没听懂，我再点重播』，
    ///  但一段音频播完后控制面板就消失了，没有地方让用户点重播。」
    ///
    /// ⚠️ 教训：**「播完了」和「没有东西」是两回事**，
    /// 而我用同一个 `isActive` 去判了两者。服务端特意把它们分开了
    /// （active 翻假、fid 保留），信息就在那儿，是我没接。
    var canReplay: Bool { !fid.isEmpty }
    /// 最近一次调用失败的原因；成功时清空。**界面要显示它** ——
    /// 遥控失败如果是静默的，用户只会觉得「这按钮有时候不灵」。
    private(set) var lastError: String?

    /// 有没有找到那个 speaker 参与者。没有就说明服务端那一路没连进来，
    /// 按钮该是灰的 —— 而不是按下去等 15 秒超时。
    private(set) var reachable = false

    private let room: Room
    private let target: Participant.Identity
    /// 房间名。本地播放器（`CCLocalReplyPlayer`）靠它认出进度是哪个房间的。
    private let roomName: String
    @ObservationIgnored private var poller: Task<Void, Never>?
    /// 自己所在的槽位（`CCRoomSlot.init` 里挂上）。拉服务端播放状态要它（2026-12-15）。
    @ObservationIgnored weak var owner: CCRoomSlot?

    /// - Parameter roomName: 房间名 ＝ bot 名。服务端那个参与者的 identity
    ///   是 `<bot>-speaker`（`livekit_out.py:690`，`f"{bot_name}-speaker"`）。
    init(room: Room, roomName: String) {
        self.room = room
        self.roomName = roomName
        target = Participant.Identity(from: "\(roomName)-speaker")
    }

    // MARK: - 五个按钮

    func pause() async { await call("pause") }
    func resume() async { await call("resume") }

    /// 点名暂停 / 继续某一段（2026-12-14 晚）。服务端只在它的播放器正放着**这一段**时才动播放器，
    /// 另外记下「App 把这段停了」—— 这段要是轮到 App 本地播（`cc.reply.turn local`），服务端据此
    /// 不把它当成「等超时、播完了」、不往下轮（CloseCrab `livekit_out.note_local_pause`）。
    /// 老服务端不认 fid，照旧停 / 放当前段 —— 所以调用方只在「服务端也在管这段」时才调（`CCPlaybackRules.serverTracks`）。
    func pause(fid: String) async { await call("pause", payload: ["fid": fid]) }
    func resume(fid: String) async { await call("resume", payload: ["fid": fid]) }
    func stop() async { await call("stop") }

    /// 跳过本段（2026-12-14 22:49）：`fid` 那段结束（可重播），服务端队列里的下一段立刻开播；暂停着按也一样。
    /// `scope` 为 `"section"` 时只跳当前 1 节；默认 nil 沿用服务端 `"turn"`（整轮跳过）。
    func skip(fid: String, scope: String? = nil) async {
        var payload: [String: Any] = fid.isEmpty ? [:] : ["fid": fid]
        if let scope, scope == "section" || scope == "turn" { payload["scope"] = scope }
        await call("skip", payload: payload)
    }

    /// 重播当前这一段。**不传 fid** —— 服务端会自己查当前段，
    /// 让客户端先查一次进度再重播是没必要的往返（它注释里专门写了这点）。
    func replay() async { await call("replay") }

    /// 重播**指定的那一段**（聊天框里点哪条回复就重播哪条，Chris 12-08 22:29）。
    /// `queue` 可选后续连播 fid 列表（最多 16 个非空）。
    func replay(fid: String, queue: [String]? = nil) async {
        var payload: [String: Any] = ["fid": fid]
        let clean = CCPlaySync.sanitizeReplayQueue(queue, excluding: fid)
        if !clean.isEmpty { payload["queue"] = clean }
        await call("replay", payload: payload)
    }

    /// 同 `replay(fid:)`，但告诉你服务端认不认（回执 `ok`）。服务端重播缓存没了（7 天）或播放器不在时是 false ——
    /// 历史回复行这时改走 `cc.audio` 取音频（`CCLocalReplyPlayer.replayOrFetch`，2026-12-10）。
    func replayChecked(fid: String) async -> Bool {
        guard let json = await invoke("replay", payload: ["fid": fid]) else { return false }
        await refresh()
        return json["ok"] as? Bool == true
    }

    /// 「一颗键」的判定：在播就停，停着就继续，**播完了就重播**。
    /// 返回 refresh 之后、动手之前的状态和做了什么（给诊断日志看 —— 2026-09-24 查
    /// 「耳机 resume 不好使」就是靠「之前什么状态」那一栏）。
    ///
    /// 捏 AirPods（`CCNowPlaying`）和锁屏实时活动上那颗暂停键（`CCLiveActivity`）共用 ——
    /// 两处原来要各写一份同样的三档判断，迟早写歪一个。
    ///
    /// ⚠️ **先 `refresh()` 再判断，这条是承重的**：锁屏时进度可能没在轮询（实时活动没开 /
    /// 被划掉时，只剩渲染闸门管着的播放条，它锁屏就停），就算在轮询，后台没在放时也是 10 秒一次
    /// （`CCPlaybackPollPolicy`，Chris 12-19），可能差最多 10 秒，
    /// 本地状态可能是旧的，拿旧状态判断的后果是**做反**（想停，它反而从头重播）。
    /// 完整理由见 `CCNowPlaying.toggle(via:)` 上面那段。
    func smartToggle() async -> (before: String, action: String) {
        await refresh()
        let before = "active=\(isActive) paused=\(isPaused)"
        if isActive {
            if isPaused { await resume(); return (before, "resume") }
            await pause()
            return (before, "pause")
        }
        if canReplay { await replay(); return (before, "replay") }
        return (before, "无事可做")
    }

    /// 前后拖。`delta` 是**比例**不是秒数，范围 -1…1，
    /// 超出范围服务端会直接回失败（不会静默截断）。
    func seek(_ delta: Double) async {
        await call("seek", payload: ["delta": delta])
    }

    // MARK: - 进度

    /// 拉一次进度。**失败时不清空已有状态** ——
    /// 一次网络抖动把进度条清零，看起来像播放中断了。
    ///
    /// 2026-12-15：服务端支持「服务端播放状态」（`cc.playback.state`）时改拉状态 —— 字段由 `applySynced` 从状态算出来，
    /// 本地播放器也跟着状态对齐（`CCPlaySyncDriver`）。老服务端回 unsupported，退回下面的 `progress`。
    func refresh() async {
        if let slot = owner, await CCPlaySyncDriver.shared.pull(slot) { return }
        guard let json = await invoke("progress") else { return }
        isActive = json["active"] as? Bool ?? false
        let rawPaused = json["paused"] as? Bool ?? false
        #if os(iOS) || os(visionOS)
            isPaused = CCAudioRecoveryRules.AudioYield.effectiveDisplayedPaused(
                active: isActive,
                paused: rawPaused,
                isYielded: CCAudioSessionPolicy.shared.isYielded
            )
        #else
            isPaused = rawPaused
        #endif
        played = json["played"] as? Double ?? 0
        // `total` 可能是 JSON null ⇒ `as? Double` 自然得到 nil，正是我们要的。
        total = json["total"] as? Double
        fid = json["fid"] as? String ?? ""
        queued = (json["queued"] as? NSNumber)?.intValue ?? 0

        // 本地在放的就是远程正在推的这段时，让直播时移丢掉重复的那份（Chris 12-09 10:19，见 `CCLocalReplyPlayer`）。
        // 同样挂在这里而不是按钮上：远程自己往前走（换段、播完）只有这一处看得到。
        CCLocalReplyPlayer.shared.remoteDidRefresh(room: roomName, fid: fid, active: isActive,
                                                    paused: isPaused, played: played)

        #if os(iOS)
            // ⭐ 顺手把锁屏那张卡片和耳机按键同步上。
            //
            // **挂在 `refresh()` 里而不是各个按钮里**：状态的唯一来源是服务端，
            // 而这里是唯一一处「刚从服务端拿到最新状态」的地方。挂在按钮上的话，
            // 服务端自己推进（播完、下一段开始）就同步不到 —— 那恰恰是
            // 锁屏用户唯一能看到的变化。
            //
            // 这个调用对非当前房间是空操作（`publish` 自己校验身份）。
            CCNowPlaying.shared.publish(from: self)
        #endif
    }

    /// 服务端播放状态算出来的远程进度（`CCPlaySyncDriver` 调；收到推送、拉到状态、在放时每秒一次）。
    func applySynced(_ v: CCPlaySync.RemoteView) {
        #if os(iOS) || os(visionOS)
            let shownPaused = CCAudioRecoveryRules.AudioYield.effectiveDisplayedPaused(
                active: v.active,
                paused: v.paused,
                isYielded: CCAudioSessionPolicy.shared.isYielded
            )
        #else
            let shownPaused = v.paused
        #endif
        if isActive != v.active { isActive = v.active }
        if isPaused != shownPaused { isPaused = shownPaused }
        if fid != v.fid { fid = v.fid }
        if abs(played - v.played) > 0.05 { played = v.played }
        if total != v.total { total = v.total }
        if queued != v.queued { queued = v.queued }
        if shelved != v.shelved { shelved = v.shelved }
        reachable = true
        #if os(iOS)
            CCNowPlaying.shared.publish(from: self)
        #endif
    }

    /// 发一个 `cc.playback.<method>`，返回回执 JSON（`CCPlaySyncDriver` 用：改状态的 RPC、拉状态）。
    /// `refresh` ＝ 调完再拉一次进度（老路的习惯）。
    func command(_ method: String, payload: [String: Any], refresh doRefresh: Bool = true) async -> [String: Any]? {
        let json = await invoke(method, payload: payload)
        if json != nil, doRefresh { await refresh() }
        return json
    }

    /// 谁在要进度。**引用计数，不是一个开关**（2026-10-05 起）。
    ///
    /// 原来是 `startPolling` / `stopPolling` 一对，只有 `CCPlaybackBar` 在用，
    /// 界面看不见（锁屏）就停 —— 而锁屏实时活动上的进度条**恰恰是在锁屏时看的**。
    /// 两个使用方各管一个开关的话，播放条一消失就把实时活动那份也关了。
    /// ⇒ 每个使用方拿一个自己的名字来挂号，**最后一个走了才停**。
    ///
    /// 用 `Set` 不用整数：同一个使用方重复挂号 / 重复退号都是幂等的
    /// （`onAppear` 和 `onChange` 可能对同一次出现各调一遍）—— 整数计数会多数一次、永远停不下来。
    @ObservationIgnored private var pollOwners: Set<String> = []

    /// 挂号：要轮询进度。第一个挂号的人把轮询开起来。
    /// 节奏见 `CCPlaybackPollPolicy`：前台每秒一次；后台在放每秒一次、没在放 10 秒一次（Chris 12-19 21:59）。
    func acquirePolling(_ owner: String) {
        pollOwners.insert(owner)
        startPollerIfNeeded()
    }

    /// 闲置休眠中（`CCIdleSleep`，iOS）：所有房间的轮询都停，挂号照记，醒来按号恢复。
    /// 静态一份：休眠是全进程的事，不分房间。
    private(set) static var idleSuspended = false

    /// 进 / 出闲置休眠。出来时把还有人挂着号的那几个轮询重新开起来。
    static func setIdleSuspended(_ on: Bool, slots: [CCRoomSlot]) {
        idleSuspended = on
        for s in slots {
            if on {
                s.playback.poller?.cancel()
                s.playback.poller = nil
            } else {
                s.playback.startPollerIfNeeded()
            }
        }
    }

    /// App 在不在前台（iOS：`CCRootView` 跟着 scenePhase 喂，`phase == .active` ＝ 前台，跟 `CCIdleSleep` 同一个来源；
    /// Mac 不喂，永远算前台 —— Mac 照旧每秒一次）。静态一份：前后台是全进程的事。
    private(set) static var foreground = true

    /// 前后台变了（Chris 12-19 21:59，后台放慢）。回前台**立刻**刷一次、恢复每秒一次，不等后台那 10 秒睡完。
    /// 闲置休眠中不动：醒来时 `setIdleSuspended(false)` 按这里记下的前后台重开。
    static func setForeground(_ fg: Bool, slots: [CCRoomSlot]) {
        let now = CCPlaybackPollPolicy.refreshNowOnSceneChange(wasForeground: foreground, isForeground: fg)
        foreground = fg
        guard now, !idleSuspended else { return }
        for s in slots where !s.playback.pollOwners.isEmpty {
            s.playback.poller?.cancel()
            s.playback.poller = nil
            s.playback.startPollerIfNeeded()     // 循环一开头就 refresh，即「立刻刷一次」
        }
    }

    /// 这个房间算不算在放（决定后台节奏）：服务端说在放，或本机播放器正放着这个房间的段。
    private var playingHere: Bool {
        let local = CCLocalReplyPlayer.shared
        return CCPlaybackPollPolicy.isPlaying(remoteActive: isActive, remotePaused: isPaused,
                                              localPlayingThisRoom: local.isPlaying && local.room == roomName)
    }

    private func startPollerIfNeeded() {
        guard poller == nil, !pollOwners.isEmpty, !Self.idleSuspended else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                // ⚠️ **`guard let self else { return }`，不是 `await self?.refresh()`。**
                //    后者在对象没了之后不报错也不停 —— 循环每秒空转一次，
                //    永远转下去。弱引用防的是「泄漏对象」，
                //    **它不防「泄漏循环」**，这两件事得分开处理。
                guard let self else { return }
                if Self.idleSuspended { self.poller = nil; return }
                await refresh()
                // **前台一律 1 秒一次**（2026-10-06 起，12-19 也没变）。原来播完之后放慢到 4 秒，理由是「那时唯一的
                // 变化来自用户按按钮或新的一段开始，几秒内跟上够用」—— 漏了**按钮不在这台手机上**
                // 的情况：在飞书上点暂停 / 重播 / 新的一段开始，手机要等最多 4 秒才知道。
                // Chris：「省电不是重要的，实时的同步才是重要的。」
                //
                // **后台放慢**（Chris 12-19 21:59）：后台没在放 10 秒一次，后台在放仍 1 秒。状态变化有服务端推送兜着，
                // 锁屏卡片后台约 20 秒后系统也不收更新了；完整理由和「在放为什么不放慢」见 `CCPlaybackPollPolicy`。
                // 回前台由 `setForeground` 立刻重开，不等这一觉睡完。
                let gap = CCPlaybackPollPolicy.interval(foreground: Self.foreground, playing: playingHere)
                try? await Task.sleep(for: .seconds(gap))
            }
        }
    }

    /// 退号。没人要了才真停 —— 常驻轮询是一条纯耗电的链路。
    func releasePolling(_ owner: String) {
        pollOwners.remove(owner)
        guard pollOwners.isEmpty else { return }
        poller?.cancel()
        poller = nil
    }

    // ⛔ 这里**不能写 `deinit { poller?.cancel() }`** —— `deinit` 是
    //    nonisolated 的，碰 `@MainActor` 的存储属性在 Swift 6 下过不去。
    //    循环的终止改由上面那个 `guard let self` 兜底：对象一没，下一轮就退。

    // MARK: - 底层

    /// 按一个按钮：调完**立刻刷一次进度**。
    ///
    /// 不等下一个轮询周期 —— 那要等最多 1 秒，而按钮按下去 1 秒没反应
    /// 的体感就是「没按到」，用户会再按一次。
    private func call(_ method: String, payload: [String: Any] = [:]) async {
        guard await invoke(method, payload: payload) != nil else { return }
        await refresh()
    }

    /// 返回解出来的 JSON；失败返回 nil 并把原因写进 `lastError`。
    private func invoke(_ method: String, payload: [String: Any] = [:]) async -> [String: Any]? {
        // 先看那个参与者在不在。不在就直接失败 ——
        // 否则 `performRpc` 会老老实实等满超时，界面卡 15 秒。
        guard room.remoteParticipants[target] != nil else {
            reachable = false
            lastError = "播放器没连进这个房间"
            return nil
        }
        reachable = true

        let body: String
        if payload.isEmpty {
            body = "{}"
        } else if let data = try? JSONSerialization.data(withJSONObject: payload),
                  let text = String(data: data, encoding: .utf8) {
            body = text
        } else {
            lastError = "参数编码失败"
            return nil
        }

        do {
            CCPowerCount.rpc(roomName, "cc.playback.\(method)")
            let reply = try await room.localParticipant.performRpc(
                destinationIdentity: target,
                method: "cc.playback.\(method)",
                payload: body,
                // 默认 15 秒太长。这几个都是本地动作，服务端不该想那么久；
                // 真超了也是出问题了，早点告诉用户比干等着强。
                responseTimeout: 5
            )
            guard let data = reply.data(using: .utf8),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                lastError = "服务端回了看不懂的东西"
                return nil
            }
            // ⚠️ **`ok: false` 不是错误，是「这个动作现在做不了」** ——
            //    比如已经播完了还按暂停。服务端专门为此设计了回执，
            //    这里要如实反映，但不该当成故障刷红。
            if json["ok"] as? Bool == false {
                lastError = json["error"] as? String ?? "现在做不了这个操作"
            } else {
                lastError = nil
            }
            return json
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }
}
