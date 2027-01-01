import AVFoundation
import Foundation
import LiveKit

/// 服务端播放状态的接线（2026-12-15，Chris 11:10：「服务器端维护一个播放状态……其他设备都跟服务器端的播放状态保持一致」）。
/// 规则全在 `CCPlaySync`（离线可测），这里只做三件事：
///
/// - **收**：每个房间挂一个 RoomDelegate 收 `cc.playback.state`；`CCPlaybackRemote.refresh` 改成拉 RPC `cc.playback.state`
///   （也是校时样本）。收到第一包 ＝ 服务端支持，这个房间进入「跟状态走」：`synced(room)`。
/// - **报到**：每次连上（identity 会换）拉一次状态（服务端据此知道这台认状态）、报一遍本机有哪些段
///   （`cc.reply.got {fids, sync}`），服务端才敢让每台各自本地放、重播旧段也能本地放。
/// - **对齐**：状态变了 / 文件到了 / 每秒一次 → `CCPlaySync.reconcile` → 动 `CCLocalReplyPlayer`。
///
/// 操作走 `perform`：每颗键都只发「改状态」的 RPC，本地跟着状态动（`CCLocalReplyPlayer.perform` 在 synced 时转到这里）。
///
/// 老服务端：拉 `cc.playback.state` **明确**报 unsupported method、也不推状态 ⇒ 不进 synced，App 照 12-14 的老路走
/// （`CCPlaybackRules` ＋ `CCReplyQueue`）。拉不到（超时、bot 正在重启）不算老服务端，15 秒后再试，
/// bot 那张嘴重新进房间就立刻再试（`CCPlaySync.Probe`，2026-12-15 13:27 的教训）。
///
/// ## 2026-12-15 13:27 Chris：「手机点了以后，MacBook 那边体现不出来」—— 两处一起造成
///
/// 1. **推送一直没收到（两台都是）。** 下面那个 RoomDelegate 方法原来写成 `func room(_ room: Room, ...)`，
///    而本类里有个同名的嵌套 `private struct Room`（房间账本）把 `LiveKit.Room` 遮住了 —— 参数类型不对，
///    这个方法就**不是** `RoomDelegate` 的那条可选要求，SDK 一次都没调过它；协议方法全是可选的，所以编译照过。
///    Mac 能跟上全靠聊天页每秒一次的拉状态（日志里收到状态的延迟 0.1–1 秒不等、tiemu 那段晚了 21 秒，都是轮询的样子）。
///    现在账本改名 `Entry`，委托方法写全 `LiveKit.Room`；`Tests/CCPlaySyncSymmetryTests.swift` 外加
///    `tools/check-room-delegates.py` 钉住「实现 RoomDelegate 的文件里不许有遮住 `Room` 的类型」。
/// 2. **手机被锁在老路上。** iPhone 13:23:34 装好拉起，13:23:44 拉状态撞上 jarvis 重启失败，被记成「老服务端」，
///    而且按这次连接的 identity 锁死 —— bot 重启 App 不重连、identity 不变，新服务端起来以后手机也永不再试；
///    推送又收不到（第 1 条），手机就一直没进「跟状态走」。之后手机上的重播 / 暂停全走老路 `localPlay` / `localPause`：
///    只动手机自己的播放器，一个 RPC 都没发，服务端状态没变、Mac 当然没反应（iPhone 日志 13:24:00–13:26:26 六下）。
@MainActor
final class CCPlaySyncDriver {
    static let shared = CCPlaySyncDriver()

    /// 一个房间的账。⚠️ **别叫 `Room`**：会遮住 `LiveKit.Room`，下面委托方法的签名就对不上了（见类注释第 1 条）。
    private struct Entry {
        weak var slot: CCRoomSlot?
        /// 收推送 / 拉状态 / 要不要再试 / 要不要报到（纯逻辑，`CCPlaySync.Link`）。
        var link = CCPlaySync.Link()
        /// 正在取文件的段（别每秒发一次 `cc.audio`）。
        var fetching: Set<String> = []
        /// 本机接管了哪段 live（本机有文件就放本地，2026-12-18）。
        var takeover = CCPlaySync.Takeover()
        /// 本机先动了、服务端那一版还没回来（2026-12-18）。
        var pending: CCPlaySync.Pending?
        /// 本机比服务端早动的那一截（秒）：这段里位置差这么多以内不往回拨。换段 / 有人再按键就作废。
        var skew: (fid: String, sec: Double)?
    }

    private var rooms: [String: Entry] = [:]
    private var delegates: [String: Delegate] = [:]
    /// 委托挂在哪个 `LiveKit.Room` 上。槽位重建（Mac 侧栏里把房间勾掉再勾上）会换一个新的 Room 对象，要挂到新的上。
    private var attached: [String: ObjectIdentifier] = [:]
    private var ticker: Task<Void, Never>?
    private var stateListeners: [UUID: (String) -> Void] = [:]

    @discardableResult
    func addStateListener(_ handler: @escaping (String) -> Void) -> UUID {
        let id = UUID()
        stateListeners[id] = handler
        return id
    }

    func removeStateListener(_ id: UUID) {
        stateListeners.removeValue(forKey: id)
    }

    private func notifyListeners(_ room: String) {
        for fn in stateListeners.values { fn(room) }
    }

    func serverNow(_ room: String) -> Double {
        let now = Self.nowMs()
        return rooms[room]?.link.clock.serverNow(local: now) ?? now
    }

    /// 一个房间挂一次（`CCRoomSlot.init` → `CCReplyQueue.register` 里调）。
    func register(slot: CCRoomSlot) {
        let name = slot.name
        rooms[name, default: Entry()].slot = slot
        let room = slot.session.room
        if attached[name] == ObjectIdentifier(room) { return }
        let d = delegates[name] ?? Delegate(
            room: name,
            onState: { data in
                let t1 = CCPlaySyncDriver.nowMs()
                Task { @MainActor in CCPlaySyncDriver.shared.ingestPush(room: name, data, receivedAt: t1) }
            },
            onSpeakerJoined: { Task { @MainActor in CCPlaySyncDriver.shared.speakerJoined(room: name) } })
        delegates[name] = d
        attached[name] = ObjectIdentifier(room)
        room.add(delegate: d)
    }

    /// 这个房间跟服务端状态走（服务端支持，而且这次连接收到过状态）。
    func synced(_ room: String) -> Bool { rooms[room]?.link.synced ?? false }

    func state(_ room: String) -> CCPlaySync.State? { rooms[room]?.link.state }

    /// 本机此刻按哪份状态对齐、界面按哪份画：本机先动了还没落定 ⇒ 本机推出来的那份；否则服务端最新那份。
    func effective(_ room: String) -> CCPlaySync.State? {
        guard let r = rooms[room] else { return nil }
        return r.pending?.predicted ?? r.link.state
    }

    /// 服务端此刻按老服务端对待吗（明确说过没有 `cc.playback.state`、还没到重试时间）。只有这时按键才走老路。
    func isLegacy(_ room: String) -> Bool {
        rooms[room]?.link.route(now: Self.nowMs()) == .legacy
    }

    /// 卡片里的录音要出声了：哪个房间正在出声，就等于在那儿按一下「暂停」（跟播放控制按钮同一条路，别的设备也停）。
    /// 卡片自己的房间在这台静音着也算：Mac 静音、手机在念同一节时，在 Mac 上点卡片，手机那边也得停。
    func pauseAudible(cardRoom: String, reason: String) {
        let local = CCLocalReplyPlayer.shared
        for (name, r) in rooms {
            guard let slot = r.slot, name == cardRoom || !slot.isMuted else { continue }
            let here = local.isPlaying && local.room == name
            let there = effective(name).map { $0.st == .playing } ?? (slot.playback.isActive && !slot.playback.isPaused)
            guard here || there else { continue }
            CCPTTTrace.mark("\(reason)：\(name) 在放，按暂停")
            // 点名是哪段：不点名会先去服务端问一次现在放的是谁，那一下的工夫两边就叠着响了
            let fid = here ? local.fid : (effective(name)?.fid ?? slot.playback.fid)
            if here { local.pauseLocal() }      // 本机当场停，断网也不叠
            Task { await local.perform(.pause, slot: slot, fid: fid) }
        }
    }

    // MARK: - 收

    private func ingestPush(room name: String, _ data: Data, receivedAt t1: Double) {
        let prev = rooms[name]?.link.state
        let took = rooms[name, default: Entry()].link.pushed(data, receivedAt: t1)
        if took == .garbage { CCPTTTrace.mark("播放状态推送 \(name)：看不懂，丢掉（\(data.count) 字节）") }
        adopt(name, took, prev: prev, via: "推送")
        if let slot = rooms[name]?.slot { Task { await self.ensureAnnounced(slot) } }
    }

    /// bot 那张嘴（`<房间>-speaker`）重新进了房间 ＝ 服务端换过进程（重启 / 升级）：之前「不支持」的结论作废、
    /// 服务端那边「谁认状态、谁有哪些文件」的账也没了 —— 马上重拉一次、重新报到（App 没重连，identity 没变，不然没人报）。
    private func speakerJoined(room name: String) {
        rooms[name, default: Entry()].link.speakerJoined()
        CCPTTTrace.mark("播放状态 \(name)：bot 重新进了房间，重拉状态、重新报到")
        if let slot = rooms[name]?.slot { Task { await self.pull(slot) } }
    }

    /// 拉一次状态（`CCPlaybackRemote.refresh` 调）。返回 false ＝ 服务端不支持 / 拉不到，调用方走老的 `progress`。
    @discardableResult
    func pull(_ slot: CCRoomSlot) async -> Bool {
        let name = slot.name
        if rooms[name] == nil { rooms[name] = Entry(slot: slot) }
        let t0 = Self.nowMs()
        guard rooms[name]?.link.shouldPull(now: t0) == true else { return false }
        guard let json = await slot.playback.command(CCPlaySync.rpcState, payload: [:], refresh: false) else {
            // 只有服务端**明确**回「没这个方法」（LiveKit RpcError 1400）才记成老服务端，而且 15 秒后再试。
            // 超时、bot 正在重启、speaker 不在都不算 —— 原来「连着 3 次拉不到也当老服务端、这次连接不再试」
            // 把 13:23:44 撞上 jarvis 重启的 iPhone 锁死在老路上（见类注释第 2 条）。
            let err = slot.playback.lastError
            if rooms[name]?.link.pullFailed(error: err, reachable: slot.playback.reachable, now: Self.nowMs()) == true {
                CCPTTTrace.mark("播放状态 \(name)：服务端说没有 cc.playback.state（\(err ?? "")），按老服务端走，15 秒后再试")
            }
            return false
        }
        let t1 = Self.nowMs()
        let prev = rooms[name]?.link.state
        guard let tk = rooms[name]?.link.pulled(json, sent: t0, received: t1), tk != .garbage else {
            CCPTTTrace.mark("播放状态 \(name)：拉回来的看不懂，下次再试")
            return false
        }
        adopt(name, tk, prev: prev, via: "拉取")
        if rooms[name]?.link.claimAnnounce(me: Self.myIdentity(slot)) == true { reportInventory(slot) }
        return true
    }

    /// 收到推送但这次连接还没报到：拉一次（顺带报到 ＋ 校时）。
    private func ensureAnnounced(_ slot: CCRoomSlot) async {
        guard rooms[slot.name]?.link.announcedFor != Self.myIdentity(slot) else { return }
        await pull(slot)
    }

    /// 收下一版（推送或拉取）之后：界面、「待播」、本地播放器跟着走。
    private func adopt(_ name: String, _ tk: CCPlaySync.Link.Took, prev: CCPlaySync.State?, via: String) {
        guard case let .accepted(s) = tk else {
            if tk == .stale { reconcile(name) }       // 同一版（拉回来的）：只校一下位置
            return
        }
        // 本机接管哪段 live、早动的那一截还算不算、本机先动的那一下落没落定（2026-12-18，规则在 `CCPlaySync`）。
        let sn = rooms[name]?.link.clock.serverNow(local: Self.nowMs()) ?? s.now
        let has = CCReplyAudioStore.shared.has(room: name, fid: s.fid)
        rooms[name]?.takeover.observe(prev: prev, new: s, hasFile: has, serverNow: sn)
        if let k = rooms[name]?.skew, k.fid != s.fid || (prev.map { CCPlaySync.isJump(from: $0, to: s, serverNow: sn) } ?? true) {
            rooms[name]?.skew = nil
        }
        settlePending(name, by: s)
        // 本机先动的那一下还没落定（比如重播别的段、服务端先发来一包旧段的队列变化）：本机接着按它放，接管别被这一包冲掉。
        if let q = rooms[name]?.pending?.predicted, q.st != .idle, CCReplyAudioStore.shared.has(room: name, fid: q.fid) {
            rooms[name]?.takeover.claim(q.fid)
        }
        // 「推送 / 拉取」一起记：推送收不收得到，看这一栏就知道（13:27 那次查了半天才发现推送从没进来过）。
        CCPTTTrace.mark("播放状态 \(name) v\(s.ver)（\(via)\(s.op.isEmpty ? "" : ":\(s.op)")）：\(s.fid.isEmpty ? "-" : s.fid) \(s.st.rawValue) \(s.mode)"
            + String(format: " @%.2fs", s.pos) + (s.hold ? " 下一段先停住" : "") + " 排着 \(s.queued)")
        let explicitSeek = rooms[name]?.pending == nil && CCPlaySync.isExplicitPlayingSeek(from: prev, to: s, serverNow: sn)
        #if os(iOS) || os(visionOS)
            // 服务端转发的用户显式播放操作（resume / replay / seek / 同段重播 start）在非通话态直接结束让出并出声；
            // 自动同步对齐（reanchor / dur / queue / 新回复自动开播）继续留在让出拦截里。
            if CCAudioSessionPolicy.shared.isYielded {
                let shouldReclaim = CCAudioRecoveryRules.AudioYield.shouldReclaimForServerState(
                    op: s.op,
                    newStatusPlaying: s.st == .playing,
                    prevStatusPaused: prev?.st == .paused,
                    sameFid: !s.fid.isEmpty && prev?.fid == s.fid,
                    explicitSeek: explicitSeek,
                    hasPrev: prev != nil,
                    hasActiveCall: CCAudioSessionPolicy.shared.hasActivePhoneCall
                )
                if shouldReclaim {
                    let opTag = s.op.isEmpty ? "状态切为playing" : s.op
                    CCAudioSessionPolicy.shared.reclaimIfYielded(source: "服务端转发用户操作(\(name) \(opTag))")
                }
            }
        #endif
        // bot 这边开始出声（新的一段、继续、重播）：卡片里的录音停下
        if CCPlaybackRules.startsAudible(prevPlaying: prev?.st == .playing, prevFid: prev?.fid ?? "", playing: s.st == .playing, fid: s.fid) {
            // 这台静音着的房间：声音在别的设备上，只停它自己的卡
            CCCardAudio.shared.pauseAll(room: rooms[name]?.slot?.isMuted == true ? name : nil)
        }
        if let slot = rooms[name]?.slot {
            slot.playback.applySynced(view(name) ?? CCPlaySync.remoteView(s, serverNow: s.now))
            // 「待播」撤掉：轮到了 / 不播了的段（服务端队列里没有它了）
            if !s.fid.isEmpty { slot.botStatus.clearQueued(fid: s.fid) }
        }
        reconcile(name, explicitSeek: explicitSeek)
        notifyListeners(name)
        startTicker()
        #if os(iOS)
            HeadGestureDetector.shared.botOrAudioStateChanged()
        #endif
    }

    /// 本机先动的那一下，拿服务端这一版 `s` 对一下：对上了收下（记早动的那一截），RPC 回来了却对不上以服务端为准。
    private func settlePending(_ name: String, by s: CCPlaySync.State) {
        guard let pd = rooms[name]?.pending, let r = rooms[name] else { return }
        let now = Self.nowMs()
        switch CCPlaySync.settle(pd, by: s, localNow: now, serverNow: r.link.clock.serverNow(local: now)) {
        case .keep:
            return
        case let .ours(skew):
            rooms[name]?.pending = nil
            rooms[name]?.skew = (s.fid, skew)
            CCPTTTrace.mark(String(format: "本机先动的那一下服务端跟上了（v%d，晚 %.2fs）", s.ver, skew))
        case .superseded:
            rooms[name]?.pending = nil
            CCPTTTrace.mark("本机先动的那一下服务端没照做（v\(s.ver) \(s.st.rawValue) \(s.fid)），以服务端为准")
        }
    }

    /// 界面用的远程进度（按本机校过的钟往前推）。本机先动了还没落定时画本机推出来的那份。
    func view(_ room: String) -> CCPlaySync.RemoteView? {
        guard let r = rooms[room], let s = effective(room) else { return nil }
        let raw = CCPlaySync.remoteView(s, serverNow: r.link.clock.serverNow(local: Self.nowMs()))
        #if os(iOS) || os(visionOS)
            let paused = CCAudioRecoveryRules.AudioYield.effectiveDisplayedPaused(
                active: raw.active,
                paused: raw.paused,
                isYielded: CCAudioSessionPolicy.shared.isYielded
            )
            if paused != raw.paused {
                return CCPlaySync.RemoteView(
                    active: raw.active, paused: paused, fid: raw.fid,
                    played: raw.played, total: raw.total, queued: raw.queued, shelved: raw.shelved
                )
            }
        #endif
        return raw
    }

    // MARK: - 对齐

    /// 文件到了（`CCReplyQueue.didStore`）/ 静音切换 / 每秒一次。
    func reconcile(_ name: String, explicitSeek: Bool = false) {
        guard let r = rooms[name], let slot = r.slot else { return }
        let local = CCLocalReplyPlayer.shared
        let sn = r.link.clock.serverNow(local: Self.nowMs())
        // 离线兜底播本地文件：自然播完后清掉 pending，界面回到可重播态。
        if let pd = r.pending, pd.offlineFallback, pd.predicted.st == .playing,
           let d = pd.predicted.dur, d > 0, !local.isLoaded(room: name),
           CCPlaySync.position(pd.predicted, serverNow: sn) >= d - 0.05 {
            rooms[name]?.pending = nil
            if let v = view(name) { slot.playback.applySynced(v) }
            notifyListeners(name)
        }
        guard let r = rooms[name], let s = effective(name) else { return }
        defer { applySuppression(name) }
        let mine = local.room == name
        let l = CCPlaySync.Local(fid: mine ? local.fid : nil, playing: mine && local.isPlaying,
                                 pos: mine ? local.currentPosition : 0, dur: mine ? local.duration : 0)
        let tol = CCPlaySync.driftTolerance + (r.skew.map { $0.fid == s.fid ? $0.sec : 0 } ?? 0)
        let acts = CCPlaySync.reconcile(s, local: l, hasFile: CCReplyAudioStore.shared.has(room: name, fid: s.fid),
                                        muted: slot.isMuted, serverNow: sn,
                                        lead: Self.outputLatency(), takeover: r.takeover.active(s), tolerance: tol,
                                        explicitSeek: explicitSeek)
        guard !acts.isEmpty else { return }
        #if os(iOS) || os(visionOS)
            // 已让出给其他 App（如微信输入法 / 来电）：严禁本地播放器 load/resume 隐式激活 AVAudioSession 抢焦点！
            if CCAudioSessionPolicy.shared.isYielded {
                if local.isPlaying, local.room == name { local.pauseLocal() }
                let filtered = acts.filter { action in
                    switch action {
                    case .stopLocal, .pauseLocal: return true
                    case let .load(_, _, paused): return paused
                    case .resumeLocal, .seekLocal, .fetch: return false
                    }
                }
                if filtered.count < acts.count {
                    CCAudioSessionPolicy.shared.log("让出期间拦截激活尝试：来源=CCPlaySync对齐(\(name) \(acts)) → 已拦下")
                    if let v = view(name) { slot.playback.applySynced(v) }
                }
                guard !filtered.isEmpty else { return }
                for a in filtered {
                    switch a {
                    case .stopLocal:
                        if local.isLoaded(room: name) { local.stop() }
                    case let .pauseLocal(at):
                        local.pauseLocal()
                        local.setPosition(at)
                    case let .load(fid, at, paused) where paused:
                        _ = local.play(slot: slot, fid: fid, at: at, paused: true, duck: false)
                    default:
                        break
                    }
                }
                return
            }
        #endif
        CCPTTTrace.mark("对齐 \(name)：\(acts)\(s.isLocal ? "" : (r.takeover.active(s) ? "（live 段，本机有文件、放本地）" : ""))")
        for a in acts {
            switch a {
            case .stopLocal:
                if local.isLoaded(room: name) { local.stop() }
            case let .load(fid, at, paused):
                // 按住说话中（`CCPTTPause`）：装好先停着，松手再跟状态走。
                if !local.play(slot: slot, fid: fid, at: at, paused: paused || slot.pttLocalHeld, duck: false) {
                    CCPTTTrace.mark("对齐 \(name)：本地放不了 \(fid)\(s.isLocal ? "" : "，交还直播流")")
                    if !s.isLocal { rooms[name]?.takeover.release() }
                } else if rooms[name]?.pending?.predicted.fid == fid, rooms[name]?.pending?.predicted.dur == nil,
                          local.duration > 0 {
                    // 本机先动重播了一段别的（服务端的总长还没回来）：用本机文件的总长，放完不会再从结尾装一遍。
                    rooms[name]?.pending?.predicted.dur = local.duration
                }
            case let .pauseLocal(at):
                local.pauseLocal()
                local.setPosition(at)
            case let .resumeLocal(at):
                local.setPosition(at)
                if slot.pttLocalHeld { continue }     // 按住说话中：本机先停着（`CCPTTPause`）
                local.resumeLocal()
            case let .seekLocal(t):
                local.setPosition(t)
            case let .fetch(fid):
                guard rooms[name]?.fetching.contains(fid) != true else { continue }
                rooms[name]?.fetching.insert(fid)
                Task {
                    _ = await CCHistoryAudio.shared.fetch(slot, kind: .reply, ref: fid)
                    self.rooms[name]?.fetching.remove(fid)
                    self.reconcile(name)
                }
            }
        }
    }

    /// live 段本机接管着（放本地文件）时，服务端推给别的设备的同一段流在本端拧到 0；不接管了还回来。
    private func applySuppression(_ name: String) {
        guard let r = rooms[name], let slot = r.slot else { return }
        let on: Bool
        if let s = effective(name) {
            on = CCPlaySync.suppressLive(s, takeover: r.takeover.active(s),
                                         hasFile: CCReplyAudioStore.shared.has(room: name, fid: s.fid), muted: slot.isMuted,
                                         serverNow: r.link.clock.serverNow(local: Self.nowMs()))
        } else {
            on = false
        }
        if on != slot.liveSuppressed {
            CCPTTTrace.mark("播放状态 \(name)：直播流在本端\(on ? "拧到 0（本机放本地文件）" : "还回来")")
            slot.setLiveSuppressed(on)
        }
    }

    /// 在放（或本地还装着）时每秒对一次：起播 / 文件到了 / 来电打断后回到同一条时间线上。
    private func startTicker() {
        guard ticker == nil, !CCPlaybackRemote.idleSuspended else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                // 闲置休眠了（`CCIdleSleep`）：房间都断了，残留的「在放」状态别让它每秒空转。醒来下一份状态进来再起。
                if CCPlaybackRemote.idleSuspended { self.ticker = nil; return }
                let busy = self.rooms.filter {
                    self.effective($0.key)?.st == .playing || CCLocalReplyPlayer.shared.room == $0.key
                }
                if busy.isEmpty {
                    for name in self.rooms.keys { self.applySuppression(name) }
                    self.ticker = nil
                    return
                }
                for name in busy.keys where self.synced(name) {
                    self.reconcile(name)
                    if let slot = self.rooms[name]?.slot, let v = self.view(name) { slot.playback.applySynced(v) }
                }
            }
        }
    }

    // MARK: - 操作

    /// 用户按了一颗播放控制（`CCLocalReplyPlayer.perform` 转过来；只有服务端明确是老的才不来这里）：发改状态的 RPC。
    /// 还没拉到过状态时按最近的远程进度换算 —— 照样发 RPC，**不退回只动本机的老路**。
    ///
    /// 2026-12-18（Chris：「本地已经下载好了，播放 / 暂停 / 重播应该是本地操作」）：这一下作用的那段**本机有完整文件**时，
    /// 先按这一下的意思动本地播放器（`CCPlaySync.predict`，live 段顺带接管、直播流在本端拧到 0），再发 RPC 让别的设备跟上；
    /// 服务端那一版回来对上了就收下（`settlePending`）。本机没文件才跟原来一样等服务端广播。
    /// 一颗键（耳机 / 锁屏 / 手表）原来一律先拉一次状态再判断（锁屏时状态可能是旧的，`refreshFirst`）；本地播放器正装着
    /// 当前这段时不用问 —— 本机就是出声的那一方，信号差时也不在按键前白等一次往返。
    ///
    /// `fromPTT` ＝ 按住说话自动发的（`CCPTTPause`）：RPC 带 `reason:"ptt"`，服务端据此区分「松手就接着放」和
    /// 「用户手动停的」（后者来了新消息就把旧段搁置、先放新回复，2026-12-22）。
    func perform(_ intent: CCPlaybackRules.Intent, slot: CCRoomSlot, fid: String?, refreshFirst: Bool,
                 fromPTT: Bool = false, reclaimedFromYield: Bool = false,
                 skipScope: String? = nil, replayQueue: [String]? = nil) async {
        let name = slot.name
        let local = CCLocalReplyPlayer.shared
        let ownsCurrent = effective(name).map { !$0.fid.isEmpty && local.isLoaded(room: name, fid: $0.fid) } ?? false
        let roomConnected = slot.session.room.connectionState == .connected
        let cachedTargetOffline = !roomConnected && (fid.map { CCReplyAudioStore.shared.has(room: name, fid: $0) } ?? false)
        if !cachedTargetOffline, ((refreshFirst && !ownsCurrent) || rooms[name]?.link.state == nil) { await pull(slot) }
        let p = slot.playback
        let s = effective(name) ?? CCPlaySync.fallbackState(CCPlaySync.RemoteView(
            active: p.isActive, paused: p.isPaused, fid: p.fid, played: p.played, total: p.total, queued: p.queued,
            shelved: p.shelved))
        // 刚才处于让出态且服务端本来就是 playing（本机界面因让出呈现为暂停/播放键）：
        // 用户点播放 / 继续 / toggle 是要立刻出声，不要当成「已在播没事可做」或把 toggle 误翻成暂停。
        if reclaimedFromYield, s.st == .playing, (intent == .resume || intent == .toggle),
           (fid == nil || fid == s.fid) {
            if let v = view(name) { p.applySynced(v) }
            reconcile(name)
            startTicker()
            return
        }
        guard let cmd = fromPTT ? CCPlaySync.pttCommand(intent, s) : CCPlaySync.command(intent, fid: fid, s) else {
            CCPTTTrace.mark("播放控制 \(intent) \(fid ?? "当前段")：状态 \(s.fid) \(s.st.rawValue)，没事可做")
            return
        }
        let (method, payload) = CCPlaySync.rpc(cmd, ptt: fromPTT, skipScope: skipScope, replayQueue: replayQueue)
        // 要换到别的段（重播 / 接着放搁置的段）：哪段、从几秒起。服务端明确放不了时退回本机自己放。
        let switching: (fid: String, at: Double)? = switch cmd {
        case let .replay(f): (fid: f, at: 0)
        case let .resume(f?): s.shelvedAt(f).map { (fid: f, at: $0) }
        default: nil
        }
        let baseVer = rooms[name]?.link.state?.ver ?? 0
        let pressedAt = Self.nowMs()
        let pressedServerMs = rooms[name]?.link.clock.serverNow(local: pressedAt) ?? pressedAt
        var early = false
        if rooms[name] != nil, !fromPTT || CCPlaySync.pttMayActEarly(cmd, s),
           let target = CCPlaySync.target(cmd, s), !slot.isMuted,
           CCReplyAudioStore.shared.has(room: name, fid: target),
           let predicted = CCPlaySync.predict(cmd, s, serverNow: pressedServerMs) {
            if predicted.st != .idle { rooms[name]?.takeover.claim(target) }
            rooms[name]?.pending = CCPlaySync.Pending(predicted: predicted, baseVer: baseVer, pressedAt: pressedAt,
                                                      pressedServerMs: pressedServerMs)
            rooms[name]?.skew = nil
            early = true
            CCPTTTrace.mark("播放控制 \(intent) \(fid ?? "当前段") → \(method) \(payload)：\(target) 在本机，本地先动")
            if let v = view(name) { p.applySynced(v) }
            reconcile(name, explicitSeek: predicted.op == "seek" || predicted.op == "start")
            notifyListeners(name)
            startTicker()
        } else {
            CCPTTTrace.mark("播放控制 \(intent) \(fid ?? "当前段") → \(method) \(payload)")
        }
        let json = await p.command(method, payload: payload, refresh: false)
        if json == nil {
            if early, rooms[name]?.pending?.pressedAt == pressedAt {
                rooms[name]?.pending?.offlineFallback = true
                rooms[name]?.pending?.rpcDone = true
                CCPTTTrace.mark("播放控制 \(method)：没发成（\(p.lastError ?? "?")）—— 本机有缓存，离线照常播完（仅认 ver > \(Int(pressedServerMs)) 的新操作）")
            } else {
                CCPTTTrace.mark("播放控制 \(method)：没发成（\(p.lastError ?? "?")）—— 本机不自己动，等状态")
            }
            return
        }
        let refused = json?["ok"] as? Bool == false
        if early, rooms[name]?.pending?.pressedAt == pressedAt {
            if refused, switching == nil {
                // 服务端明确不认（比如已经放完了还按 ±10 秒）：服务端状态没变，本机回到服务端那份。
                rooms[name]?.pending = nil
                CCPTTTrace.mark("播放控制 \(method)：服务端不认（\(json?["error"] as? String ?? "")），本机回到服务端状态")
                reconcile(name)
                notifyListeners(name)
            } else {
                rooms[name]?.pending?.rpcDone = true
                if let st = rooms[name]?.link.state, st.ver > baseVer { settlePending(name, by: st); reconcile(name) }
            }
        }
        if let (f, at) = switching, refused {
            // 服务端**明确**说重播不了（重播缓存过了 7 天）：只有这时退回本机自己放 —— 服务端手里没这段音频，别的设备本来也放不了。
            // 没回音（超时、断线）不算：那时本机自己放就又成了「只有这台响」。本机已经先动着放了就不用再装一遍。
            CCPTTTrace.mark("重播 \(f)：服务端放不了（\(json?["error"] as? String ?? "")），退回本机自己放")
            if local.isLoaded(room: name, fid: f), local.isPlaying { return }
            var ok = local.play(slot: slot, fid: f, at: at)
            if !ok, await CCHistoryAudio.shared.fetch(slot, kind: .reply, ref: f) != nil {
                ok = local.play(slot: slot, fid: f, at: at)
            }
            // 本机自己放的这段服务端不知道：记成本机先动的一下（RPC 已回），服务端下一版来之前对齐不去停它 ——
            // 原来下一秒的对齐看到服务端「空闲」就把它停了。
            if ok, rooms[name] != nil,
               var q = CCPlaySync.predict(cmd, s, serverNow: rooms[name]!.link.clock.serverNow(local: Self.nowMs())) {
                if local.duration > 0 { q.dur = local.duration }
                rooms[name]?.takeover.claim(f)
                rooms[name]?.pending = CCPlaySync.Pending(predicted: q, baseVer: baseVer, pressedAt: pressedAt, rpcDone: true)
                startTicker()
            }
            return
        }
        // 推送一般比这一步先到；没到的话拉一次，界面别等。
        if rooms[name]?.link.state?.ver ?? 0 == baseVer { await pull(slot) }
    }

    // MARK: - 音频「已让出」联动：静音远端音轨、暂停正在播的房间、shouldResume 时续播

    /// 让出 / 恢复时统一把所有房间的远端音轨拧到 0 或还原，确保让出期间零出声，并同步刷新对外展示态。
    func setYieldSilenced(_ on: Bool) {
        for (name, entry) in rooms {
            entry.slot?.setYieldSilenced(on)
            if let slot = entry.slot, let v = view(name) {
                slot.playback.applySynced(v)
            }
        }
    }

    /// 进入「已让出」时检查所有房间：对正在出声（`playing`）的房间立刻本地暂停并发送 `cc.playback.pause {fid, reason:"interrupt"}`。
    /// 返回被暂停的房间列表（含 fid 与暂停位置），供日志记录及 `.shouldResume` 续播。
    func pausePlayingRoomsForYield() -> [CCAudioRecoveryRules.AudioYield.PausedEntry] {
        var pausedList: [CCAudioRecoveryRules.AudioYield.PausedEntry] = []
        let local = CCLocalReplyPlayer.shared
        let now = Self.nowMs()
        for (name, r) in rooms {
            guard let slot = r.slot else { continue }
            let sn = r.link.clock.serverNow(local: now)
            let s = effective(name)
            let localPlayingHere = local.isPlaying && local.room == name
            let statePlaying = (s?.st == .playing) && !(s?.fid.isEmpty ?? true)
            let remotePlaying = slot.playback.isActive && !slot.playback.isPaused && !slot.playback.fid.isEmpty
            guard localPlayingHere || statePlaying || remotePlaying else { continue }

            let fid: String
            if localPlayingHere, let lf = local.fid, !lf.isEmpty {
                fid = lf
            } else if let sf = s?.fid, !sf.isEmpty {
                fid = sf
            } else {
                fid = slot.playback.fid
            }
            guard !fid.isEmpty else { continue }

            let pos: Double
            if localPlayingHere {
                pos = local.currentPosition
                local.pauseLocal()
            } else if let s {
                pos = CCPlaySync.position(s, serverNow: sn)
            } else {
                pos = slot.playback.played
            }

            // 立刻在本地把预测态翻成 paused，防止 1s ticker 或延迟包再把它当 playing 对齐起播。
            if let s, let pred = CCPlaySync.predict(.pause(fid), s, serverNow: sn) {
                let baseVer = r.link.state?.ver ?? 0
                rooms[name]?.pending = CCPlaySync.Pending(
                    predicted: pred,
                    baseVer: baseVer,
                    pressedAt: now,
                    pressedServerMs: sn
                )
                rooms[name]?.skew = nil
                if let v = view(name) { slot.playback.applySynced(v) }
            }

            pausedList.append(CCAudioRecoveryRules.AudioYield.PausedEntry(room: name, fid: fid, pos: pos))
            let payload: [String: Any] = [
                "fid": fid,
                "reason": CCAudioRecoveryRules.AudioYield.interruptPauseReason,
            ]
            let p = slot.playback
            let baseVer = r.link.state?.ver ?? 0
            Task { @MainActor [weak self] in
                let json = await p.command("pause", payload: payload, refresh: false)
                guard let self else { return }
                if self.rooms[name]?.pending?.pressedAt == now {
                    if json == nil {
                        self.rooms[name]?.pending?.offlineFallback = true
                        self.rooms[name]?.pending?.rpcDone = true
                    } else {
                        self.rooms[name]?.pending?.rpcDone = true
                        if let st = self.rooms[name]?.link.state, st.ver > baseVer {
                            self.settlePending(name, by: st)
                        }
                    }
                }
            }
        }
        return pausedList
    }

    /// 收到 `interruptionEnded(.shouldResume)` 后，把因打断被暂停的房间从暂停位置自动续播（同 YouTube Music）。
    func resumeRoomsAfterInterrupt(_ entries: [CCAudioRecoveryRules.AudioYield.PausedEntry]) {
        for item in entries {
            guard let r = rooms[item.room], let slot = r.slot else { continue }
            let cur = effective(item.room)
            // 只续播仍然停在同一段 fid 上的房间（若期间用户或新消息已切段/停掉则不强续）。
            let stillPausedSameFid: Bool
            if let cur {
                stillPausedSameFid = (cur.st == .paused && cur.fid == item.fid)
            } else {
                stillPausedSameFid = (slot.playback.isPaused && slot.playback.fid == item.fid)
            }
            guard stillPausedSameFid else { continue }
            Task { @MainActor in
                await self.perform(.resume, slot: slot, fid: item.fid, refreshFirst: false, fromPTT: false)
            }
        }
    }

    /// 被动探测恢复时（不自动续播）：把被暂停房间的锁屏卡片刷新为「已暂停，可继续」，由用户自行决定。
    func publishPausedCardsForRooms(_ entries: [CCAudioRecoveryRules.AudioYield.PausedEntry]) {
        #if os(iOS)
            for item in entries {
                guard let slot = rooms[item.room]?.slot else { continue }
                CCNowPlaying.shared.publish(from: slot.playback)
            }
        #endif
    }

    // MARK: - 报到

    private func reportInventory(_ slot: CCRoomSlot) {
        let fids = CCReplyAudioStore.shared.fids(room: slot.name)
        guard !fids.isEmpty else { return }
        let room = slot.session.room
        let target = Participant.Identity(from: "\(slot.name)-speaker")
        guard room.remoteParticipants[target] != nil else { return }
        let payload = CCPlaySync.inventoryPayload(fids)
        Task {
            do {
                CCPowerCount.rpc(slot.name, CCReplyQueueRules.rpcGot)
                _ = try await room.localParticipant.performRpc(
                    destinationIdentity: target, method: CCReplyQueueRules.rpcGot, payload: payload, responseTimeout: 5)
            } catch {
                print("[CCPlaySync] \(slot.name) 报本机清单失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 小工具

    nonisolated static func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }

    private static func myIdentity(_ slot: CCRoomSlot) -> String {
        slot.session.room.localParticipant.identity?.stringValue ?? ""
    }

    /// 本机出声比播放器位置晚多少（蓝牙耳机一两百毫秒）。Mac 上拿不到，当 0。
    private static func outputLatency() -> Double {
        #if os(iOS)
            min(max(AVAudioSession.sharedInstance().outputLatency, 0), 0.5)
        #else
            0
        #endif
    }

    /// ⚠️ 参数类型一律写全 `LiveKit.Room`：RoomDelegate 的方法全是可选的，类型对不上不报错，只是 SDK 永远不调（类注释第 1 条）。
    private final class Delegate: NSObject, RoomDelegate, @unchecked Sendable {
        private let roomName: String
        private let onState: @Sendable (Data) -> Void
        private let onSpeakerJoined: @Sendable () -> Void

        init(room: String, onState: @escaping @Sendable (Data) -> Void,
             onSpeakerJoined: @escaping @Sendable () -> Void) {
            roomName = room
            self.onState = onState
            self.onSpeakerJoined = onSpeakerJoined
            super.init()
        }

        nonisolated func room(_ room: LiveKit.Room, participant: RemoteParticipant?,
                              didReceiveData data: Data, forTopic topic: String,
                              encryptionType: EncryptionType) {
            guard CCPlaySync.isStatePacket(topic: topic, sender: participant?.identity?.stringValue, room: roomName)
            else { return }
            onState(data)
        }

        nonisolated func room(_ room: LiveKit.Room, participantDidConnect participant: RemoteParticipant) {
            guard participant.identity?.stringValue == "\(roomName)-speaker" else { return }
            onSpeakerJoined()
        }
    }
}
