#if os(iOS) && canImport(WatchConnectivity)
import LiveKit
import WatchConnectivity

/// 手表上的「按住说话」—— 手机这一半。
///
/// ## 2026-12-07 起：手表录一段，手机转发给 bot
///
/// Chris：手表上那个大按钮也改成「按住录音、松手发送」，跟手机说话条一样，送到 bot 的
/// `cc.voice`，不再连 Gemini Live。现在手表自己录 m4a，松手 `transferFile` 过来；
/// 这边收下（`CCWatchForwarder.didReceive file`，回调返回前必须把文件挪走）、交给当前房间的
/// `CCVoiceNote.upload` 发出去，再把结果回给手表（`voiceResult`，`sendMessage` ＋
/// `transferUserInfo` 双发，手表按 clip id 只认第一份）。
///
/// ## 2026-12-07 17:53 起：手表不录音，只当说话条的遥控
///
/// 手表按下（`pttDown`）= 手机说话条按下，松手（`pttUp`）= 松手，取消区松手（`pttCancel`）= 取消；
/// 直接调当前房间同一个 `CCVoiceNote.press / release`，手机用当前设备的麦录。按住期间手表每秒 `ping`，
/// 超过 3.5 秒收不到就自己松手（照常发）；`CCVoiceNote` 自己还有最长 120 秒自动停。
/// 录音阶段放进 `state` 消息（`n`）推给手表。旧版手表发的 begin / end 按同样处理；
/// 手表录好传文件那条（`relayVoice`）：2026-12-08 16:30 起又是**主路**（手表自己录、手机只转发）。
///
/// 手表只是又一个外部触发源，跟当年 Mac 的全局热键（2026-12-10 已删）同一个用法：
/// 按下 → 当前房间 `micPolicy.beginHold`，松手 → `endHold`（**900ms 尾巴照留**，
/// 那是给模型判断「说完了」的静音，见 `CCMicPolicy.releaseTailMs`）。不另起一套开麦逻辑。
///
/// 「真的通了」的判据原来跟手机说话条（`CCTalkBar.isLive`）共用一份；2026-12-07 说话条改成
/// 录一段发 bot（`CCVoiceNote`）后那份删了，这里是唯一一份：接管了音频会话时要等引擎真的在采集，
/// 没接管时看轨道开没开。状态一变就推给手表，手表据此变绿 + 震一下。
///
/// ## 不改「不说话时让出麦克风」
/// 闭麦让出麦克风照旧（2026-12-16 起固定开、不再有开关） —— Chris 2026-11-30：一直占麦费电，
/// 宁可按下去多等一会儿。所以按下之后有一段「连接中」（`.warming`），这是**故意的**。
///
/// ## 防卡死
/// 手表按住期间每秒发一次 `ping`。手机超过 `heartbeatTimeout` 收不到，或者手表变得不可达，
/// 就自己松手 —— 不然 `end` 丢了的话麦克风会一直开着。
@MainActor
final class CCWatchLink {
    static let shared = CCWatchLink()

    private weak var rooms: CCRooms?
    /// 系统只弱引用 delegate，这里持有它。
    private var forwarder: CCWatchForwarder?

    /// 手表那边按着没有（以手机收到的为准）。
    private var holding = false
    /// 按下时是哪个房间 —— 松手要松**同一个**，中途切了房间也不能去松别人的。
    private weak var heldSlot: CCRoomSlot?
    private var lastPing = Date.distantPast
    private var watchdog: Task<Void, Never>?
    private var lastPushed: CCWatchProtocol.Phase?
    private var lastNote = ""
    private var lastAsk: [String] = []
    private var lastMuted = false
    private var lastAvatars: [String: String] = [:]
    private var askPoller: Task<Void, Never>?

    /// 手表 App 此刻在不在前台（手机这边看 WCSession 可达 ＝ 手表 App 开着）。
    /// 手表开着时手机不再发「bot 在等你」的系统通知 —— 通知会镜像到手表、盖住大按钮（Chris 19:56），
    /// 选项改成直接显示在手表上。
    var watchAppFrontmost: Bool { WCSession.isSupported() && WCSession.default.isReachable }

    /// 手表上选的房间（Chris 12-09 21:15：表上左右滑，滑到谁就是谁，不跟手机的麦克风）。
    /// 空 ＝ 手表还没选过（旧版手表），跟手机当前房间。
    private var watchRoom = ""

    /// 手表这边的操作发给谁：表上选的那个；没选过 / 那个房间已经被删了，退回手机当前房间。
    private var target: CCRoomSlot? {
        rooms?.slots.first(where: { $0.name == watchRoom }) ?? rooms?.active
    }

    /// 手表选的那个房间 bot 在等你回话时的选项（没在等 ＝ 空）。
    private func currentAsk() -> [CCQuickReply.Choice] {
        guard let snap = target?.botStatus.snap, !snap.wait.isEmpty else { return [] }
        return CCQuickReply.choices(options: snap.opts, labels: snap.optl)
    }
    private var seq = 0

    func attach(rooms: CCRooms) {
        guard WCSession.isSupported() else { return }
        self.rooms = rooms
        let f = CCWatchForwarder { [weak self] event, reply in
            await self?.handle(event, reply: reply)
        }
        forwarder = f
        WCSession.default.delegate = f
        WCSession.default.activate()
    }

    // MARK: - 收

    /// `reply`：手表这条消息带了回执（12-30 起的手表都带）。**一定要回一次**，不回手表那头会当成没发到。
    private func handle(_ event: CCWatchForwarder.Event, reply: CCWatchReply?) {
        if case let .voiceFile(url, id, room) = event {
            CCIdleSleep.shared.touch(.watch)
            Task {
                await relayVoice(url: url, id: id, room: room)
                reply?.send(voiceAnswer(id))
            }
            return
        }
        apply(event)
        switch event {
        case let .voiceCheck(id), let .voiceFailed(id, _): reply?.send(voiceAnswer(id))
        default: reply?.send(stateMessage())
        }
    }

    /// 这段录音的结果；还没有就说还没有。
    private func voiceAnswer(_ id: String) -> [String: Any] {
        if let r = voiceResults[id] { return CCWatchProtocol.voiceResultMessage(id: id, error: r.error, room: r.room) }
        return [CCWatchProtocol.kind: CCWatchProtocol.voicePending, CCWatchProtocol.clipID: id]
    }

    private func apply(_ event: CCWatchForwarder.Event) {
        // 手表上的操作 ＝ 用户在关注（闲置计时复位，`CCIdleSleep`）。心跳、可达性变化、失败回执是机器发的，不算。
        switch event {
        case .command(CCWatchProtocol.ping), .reachable, .voiceFailed, .voiceCheck, .sync(_, hello: false): break
        default: CCIdleSleep.shared.touch(.watch)
        }
        switch event {
        // 手表是说话条的遥控（2026-12-07 17:53 起手表不录音）：按下 / 松手直接调同一个 CCVoiceNote。
        // 旧版手表发的 begin / end 也按这个处理。
        case .command(CCWatchProtocol.pttDown), .command(CCWatchProtocol.begin): begin()
        case .command(CCWatchProtocol.pttUp), .command(CCWatchProtocol.end): end(reason: "松手")
        case .command(CCWatchProtocol.pttCancel): end(reason: "取消区松手", cancel: true)
        case .command(CCWatchProtocol.ping): lastPing = .now
        case let .sync(room, hello):
            if !room.isEmpty { watchRoom = room }
            if hello {
                CCDiagLog.shared.write("CCWatchLink", "手表打开，选的 \(room.isEmpty ? "-" : room) \(Self.linkState())")
                push(force: true)
            }
            startAskPoller()
        case let .muteSet(muted, room):
            if !room.isEmpty { watchRoom = room }
            if let slot = target, slot.isMuted != muted { slot.applyMute(muted) }
            CCDiagLog.shared.write("CCWatchLink", "手表静音 \(target?.name ?? "-") → \(muted)")
            push(force: true)
        case .voiceCheck: break
        // 四角遥控跟气泡同一套判断（Chris 12-09）：本地有当前那段的完整音频就控本地，没有照旧 RPC。
        case .command(CCWatchProtocol.playToggle):
            playback { await CCLocalReplyPlayer.shared.perform(.toggle, slot: $0, fid: nil, refreshFirst: true) }
        case .command(CCWatchProtocol.replay):
            playback { await CCLocalReplyPlayer.shared.perform(.replay, slot: $0, fid: nil, refreshFirst: true) }
        case .command(CCWatchProtocol.seekBack): seek(-1)
        case .command(CCWatchProtocol.seekFwd): seek(1)
        case .command(CCWatchProtocol.muteToggle):
            if let slot = target { rooms?.toggleMute(slot.name) }
            push(force: true)
        case .command: break
        case let .quick(t): quick(t)
        case let .pick(name):
            watchRoom = name
            push(force: true)
        case .voiceFile: break      // `handle` 里已经接走了
        case let .voiceFailed(id, why): replyVoice(id: id, error: why, room: "")
        case .reachable(let ok):
            if !ok, holding { end(reason: "手表不可达") }
            if ok { push(force: true) }
        }
    }

    /// 手表开着时每秒看一眼 bot 有没有在等你回话、选项变没变，变了就推给手表。手表关了就停。
    private func startAskPoller() {
        guard askPoller == nil else { return }
        askPoller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                guard self.watchAppFrontmost else { self.askPoller = nil; return }
                self.push(force: false)
            }
        }
    }

    /// 手表点了竖条上的选项：照手机快捷回复那条路发给 bot。
    private func quick(_ text: String) {
        guard let slot = target, !text.isEmpty else { return }
        // 手机不震；前台或戴耳机时响「咻」（`CCSendFeedbackRules` 手表转发那段）。
        Task { await CCSendFeedback.send(.watchChoice) { await slot.quickReply.send(text) } }
    }

    /// 手表角上的播放遥控：交给当前房间。
    ///
    /// 2026-12-09 起不再直接打服务端播放器：本地有当前那段的完整音频（`CCReplyAudioStore`）就控
    /// 本地播放器，没有才照旧 RPC（同锁屏 / 耳机那一套）—— 判断在 `CCPlaybackRules`、执行在 `CCLocalReplyPlayer.perform`，
    /// 跟聊天气泡上的按钮共用（Chris 12-09 08:10）。手表上没有单独的「切到本地」（气泡上那颗 12-14 也去掉了）。
    private func playback(_ op: @escaping @MainActor (CCRoomSlot) async -> Void) {
        guard let slot = target else { return }
        Task { await op(slot) }
    }

    /// 前进 / 倒退 10 秒。走远程时服务端收的是比例：长度未知时退回 15%（同 CCNowPlaying），
    /// 换算在 `CCPlaybackRules.ratio` 里。
    private func seek(_ sign: Double) {
        playback { slot in
            await CCLocalReplyPlayer.shared.perform(.seek(sign * CCWatchProtocol.seekSeconds), slot: slot, fid: nil,
                                                    refreshFirst: true)
        }
    }

    private func begin() {
        // 不要求房间此刻连着（刚回前台常在重连）：先录，松手后 CCVoiceNote 等连上再发。
        guard let slot = target else {
            print("[CCWatchLink] 按下：没有连着的房间")
            push(force: true)
            return
        }
        lastPing = .now
        if holding { return }
        holding = true
        heldSlot = slot
        CCPTTTrace.mark("手表按下 → \(slot.name)")
        slot.voiceNote.press(micAlwaysOn: slot.localMedia.isMicrophoneEnabled)
        push(force: true)
        startWatchdog()
    }

    private func end(reason: String, cancel: Bool = false) {
        guard holding else { return }
        holding = false
        CCPTTTrace.mark("手表\(reason)")
        if cancel { heldSlot?.voiceNote.releaseCancelled() } else { heldSlot?.voiceNote.release() }
        push(force: true)
        // 松手之后继续跟一会儿：把「发送中 → 已发 / 失败 → 待机」推给手表（watchdog 里跟到待机为止）。
    }

    /// 按住期间：盯「通没通」推给手表，顺便查心跳。
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                if self.holding, Date.now.timeIntervalSince(self.lastPing) > CCWatchProtocol.heartbeatTimeout {
                    // 手表的松手消息丢了 / 手表走远了：自己松手（照常发），别一直录。
                    self.end(reason: "心跳超时")
                }
                self.push(force: false)
                // 松手后跟到这段走完（回到待机）再停。
                if !self.holding, (self.heldSlot?.voiceNote.phase ?? .idle) == .idle {
                    self.heldSlot = nil
                    return
                }
            }
        }
    }

    // MARK: - 手表录的一段 → bot

    /// 最近转发过的手表语音 id。同一段可能从快通道和 transferFile **各到一次**：
    /// 快通道其实送到了，手表那头却等到超时报错、又退回 transferFile 补发（tommy 12-08 18:10 实测
    /// 同一个 clip 4555BB07 转发了两次，bot 收到两条一样的话）。按 id 只认第一份。
    private var relayedIDs: [String] = []
    /// 每段的结果，手表来问（`voiceCheck`）或者同一段又到一次时照它回。跟 `relayedIDs` 一起淘汰。
    private var voiceResults: [String: (error: String?, room: String)] = [:]

    private func relayVoice(url: URL, id: String, room: String) async {
        // 发完之后挪进聊天框的原声里（跟手机按住说话同一套气泡，Chris 17:45）；挪不走才删。
        var kept = false
        defer { if !kept { try? FileManager.default.removeItem(at: url) } }
        if relayedIDs.contains(id) {
            // 又到一次 ＝ 手表没收到上次的结果：不再转发，但要把结果再告诉它一遍（原来一声不吭，手表就一直等到超时）。
            CCDiagLog.shared.write("CCWatchLink", "手表语音 \(id) 重复到达，不再转发 \(Self.linkState())")
            if let r = voiceResults[id] { replyVoice(id: id, error: r.error, room: r.room) }
            return
        }
        relayedIDs.append(id)
        if relayedIDs.count > 50 { voiceResults[relayedIDs.removeFirst()] = nil }
        // 手表说了发给谁就发给谁（左右滑选的）；旧版手表不带，按手表选的 / 手机当前房间。
        let slot = room.isEmpty ? target : rooms?.slots.first(where: { $0.name == room })
        guard let slot else {
            print("[CCWatchLink] 手表语音 \(id)：没有房间 \(room)")
            replyVoice(id: id, error: room.isEmpty ? "手机上没有连着的房间" : "手机上没有 \(room)", room: "")
            return
        }
        guard slot.isConnected else {
            print("[CCWatchLink] 手表语音 \(id)：\(slot.name) 没连上")
            replyVoice(id: id, error: "\(slot.name) 没连上", room: slot.name)
            return
        }
        // 用同一个 id 发：服务端转写回来按它挂回聊天框里这条气泡（跟手机按住说话一样）。
        let clipID = UUID().uuidString
        let err = await slot.voiceNote.upload(url, id: clipID)
        print("[CCWatchLink] 手表语音 \(id) → \(slot.name)：\(err ?? "已发出")")
        kept = slot.voiceNote.clips.add(from: url, duration: nil, sent: err == nil, id: clipID) != nil
        // 原来手表这条转发成功是哑的，手机本机按住说话却有「咻」（Chris 2026-12-14 16:47）。
        // 手机不震（人看着手表、手表收到回话自己 .success）；前台或戴耳机时响「咻」。
        CCSendFeedback.fire(.watchVoice, err == nil ? .sent : .failed)
        replyVoice(id: id, error: err, room: slot.name)
    }

    private func replyVoice(id: String, error: String?, room: String) {
        voiceResults[id] = (error, room)
        CCDiagLog.shared.write("CCWatchLink", "手表语音 \(id) → \(room.isEmpty ? "-" : room)：\(error ?? "已发出") \(Self.linkState())")
        let msg = CCWatchProtocol.voiceResultMessage(id: id, error: error, room: room)
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        // 双发：sendMessage 快但手表 app 不在前台就收不到；transferUserInfo 慢但排队保证送到。
        // 手表按 clip id 只认第一份。
        if session.isReachable {
            session.sendMessage(msg, replyHandler: nil, errorHandler: Self.logSendError)
        }
        session.transferUserInfo(msg)
    }

    // MARK: - 判

    private func currentPhase() -> (CCWatchProtocol.Phase, String) {
        if holding, let slot = heldSlot {
            return (.live, slot.name)
        }
        guard let slot = target, slot.isConnected else { return (.noRoom, "") }
        return (.idle, slot.name)
    }

    // MARK: - 发

    func notifyAvatarsChanged() {
        guard rooms != nil else { return }
        push(force: false)
    }

    private func currentAvatars() -> [String: String] {
        let iconMap = CCRoomIcons.shared.map
        var out: [String: String] = [:]
        for slot in rooms?.slots ?? [] {
            if let v = iconMap[slot.name]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                out[slot.name] = v
            }
        }
        return out
    }

    private func push(force: Bool) {
        let (phase, _) = currentPhase()
        let note = CCWatchProtocol.encodeNote((heldSlot ?? target)?.voiceNote.phase ?? .idle)
        let muted = target?.isMuted ?? false
        let ask = currentAsk().map(\.text)
        let avatars = currentAvatars()
        guard force || phase != lastPushed || note != lastNote || ask != lastAsk
                || muted != lastMuted || avatars != lastAvatars else { return }
        lastNote = note
        lastMuted = muted
        lastAvatars = avatars
        if phase == .live, lastPushed != .live {
            print("[CCWatchLink] 通了 → 推 live")
        }
        lastPushed = phase
        lastAsk = ask
        let msg = stateMessage()
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else {
            if force { CCDiagLog.shared.write("CCWatchLink", "状态推不出去 \(Self.linkState())") }
            return
        }
        if session.isReachable {
            session.sendMessage(msg, replyHandler: nil, errorHandler: Self.logSendError)
        } else {
            // 手表 app 没在前台：留一份最新状态，它下次打开就能读到。
            try? session.updateApplicationContext(msg)
        }
    }

    /// 手机眼里这条通道的样子（诊断日志用）。
    private static func linkState() -> String {
        let s = WCSession.default
        return "[激活=\(s.activationState == .activated) 配对=\(s.isPaired) 装了=\(s.isWatchAppInstalled) 可达=\(s.isReachable)]"
    }

    /// 此刻的状态。主动推和回执共用这一份。
    private func stateMessage() -> [String: Any] {
        let (phase, room) = currentPhase()
        let note = CCWatchProtocol.encodeNote((heldSlot ?? target)?.voiceNote.phase ?? .idle)
        let ask = currentAsk()
        let roomNames = rooms?.slots.map(\.name) ?? []
        seq += 1
        return [
            CCWatchProtocol.kind: CCWatchProtocol.state,
            CCWatchProtocol.phase: phase.rawValue,
            CCWatchProtocol.room: room,
            CCWatchProtocol.seq: seq,
            CCWatchProtocol.noteKey: note,
            CCWatchProtocol.askTexts: ask.map(\.text),
            CCWatchProtocol.askShorts: ask.map(\.short),
            CCWatchProtocol.rooms: roomNames,
            CCWatchProtocol.names: Dictionary(roomNames.map { ($0, CCBotName.display($0)) },
                                              uniquingKeysWith: { a, _ in a }),
            CCWatchProtocol.avatars: currentAvatars(),
            CCWatchProtocol.mutedKey: target?.isMuted ?? false,
        ]
    }

    /// **必须 nonisolated**：系统在自己的队列上回调。写成闭包字面量的话，
    /// 在默认 MainActor 隔离下它会被推断成主线程隔离，一被后台调用就撞断言
    /// （跟 2026-10-06 通知按钮那次崩溃同一类）。
    nonisolated private static func logSendError(_ error: any Error) {
        let e = error as NSError
        CCDiagLog.log("CCWatchLink", "发给手表失败：\(e.domain) \(e.code) \(e.localizedDescription)")
    }
}

/// 手表那条消息的回执。系统给的闭包不是 Sendable，包一层带回主线程用；只会用一次。
nonisolated final class CCWatchReply: @unchecked Sendable {
    private let handler: ([String: Any]) -> Void
    init(_ handler: @escaping ([String: Any]) -> Void) { self.handler = handler }
    func send(_ msg: [String: Any]) { handler(msg) }
}

/// WCSession 的 delegate。**整个类型 nonisolated**：系统在自己的后台队列上回调，
/// 要是让 MainActor 的 `CCWatchLink` 自己当 delegate，遵循会被推断成主线程隔离，
/// 回调被当成主线程的来跑就会撞断言。这里只把消息抠成纯字符串，再交给一个
/// `@Sendable` 闭包自己 `await` 进 MainActor（`CCAskNotifyDelegate` 同一个套路）。
nonisolated final class CCWatchForwarder: NSObject, WCSessionDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case command(String)
        case quick(String)
        case reachable(Bool)
        /// 手表录的一段，已经挪到我们自己的临时目录里了。
        case voiceFile(URL, id: String, room: String)
        /// 手表左右滑选了哪个房间。
        case pick(String)
        /// 手表打开（`hello`）或定时（12-30）来对一次状态，带着表上选的房间
        case sync(room: String, hello: Bool)
        case muteSet(Bool, room: String)
        case voiceCheck(id: String)
        /// 收到了但没能落盘 —— 也要回手表一声，别让它干等到超时。
        case voiceFailed(id: String, why: String)
    }

    private let onEvent: @Sendable (Event, CCWatchReply?) async -> Void

    init(onEvent: @escaping @Sendable (Event, CCWatchReply?) async -> Void) {
        self.onEvent = onEvent
        super.init()
    }

    private func forward(_ e: Event, _ reply: CCWatchReply? = nil) {
        let f = onEvent
        Task { await f(e, reply) }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        if let error { print("[CCWatchLink] 激活失败：\(error.localizedDescription)") }
        forward(.reachable(session.isReachable))
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    /// 换了一块手表：重新激活才能跟新表说话。
    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        forward(.reachable(session.isReachable))
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        take(message, nil)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        take(message, CCWatchReply(replyHandler))
    }

    private func take(_ message: [String: Any], _ reply: CCWatchReply?) {
        guard let k = message[CCWatchProtocol.kind] as? String else { reply?.send([:]); return }
        // 手表把整段录音装在消息里直接发来（快通道）：同步落盘，再走跟传文件同一条转发。
        if k == CCWatchProtocol.voiceData {
            guard let id = message[CCWatchProtocol.clipID] as? String,
                  let data = message[CCWatchProtocol.dataKey] as? Data else { reply?.send([:]); return }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("cc-watch-\(id).m4a")
            do {
                try data.write(to: dest, options: .atomic)
                forward(.voiceFile(dest, id: id, room: CCWatchProtocol.voiceRoom(message)), reply)
            } catch {
                forward(.voiceFailed(id: id, why: "手机存不下这段录音"), reply)
            }
            return
        }
        if k == CCWatchProtocol.pick, let r = message[CCWatchProtocol.room] as? String {
            forward(.pick(r), reply)
            return
        }
        if k == CCWatchProtocol.hello || k == CCWatchProtocol.sync {
            forward(.sync(room: CCWatchProtocol.voiceRoom(message), hello: k == CCWatchProtocol.hello), reply)
            return
        }
        if k == CCWatchProtocol.muteSet, let m = message[CCWatchProtocol.mutedKey] as? Bool {
            forward(.muteSet(m, room: CCWatchProtocol.voiceRoom(message)), reply)
            return
        }
        if k == CCWatchProtocol.voiceCheck, let id = message[CCWatchProtocol.clipID] as? String {
            forward(.voiceCheck(id: id), reply)
            return
        }
        if k == CCWatchProtocol.quickReply, let t = message[CCWatchProtocol.textKey] as? String {
            forward(.quick(t), reply)
            return
        }
        forward(.command(k), reply)
    }

    /// 手表 `transferFile` 过来的录音。⚠️ **回调一返回系统就删这个文件**，
    /// 所以必须在这里同步挪走，不能交给异步任务再去读。
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let id = CCWatchProtocol.voiceClipID(fromMetadata: file.metadata) else { return }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("cc-watch-\(id).m4a")
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: file.fileURL, to: dest)
        } catch {
            print("[CCWatchLink] 手表语音落盘失败：\(error.localizedDescription)")
            forward(.voiceFailed(id: id, why: "手机存不下这段录音"))
            return
        }
        forward(.voiceFile(dest, id: id, room: CCWatchProtocol.voiceRoom(file.metadata)))
    }
}
#endif
