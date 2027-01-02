import Foundation
import LiveKit
import Observation
import SwiftUI

/// 一个房间的全套家当：连接、本地媒体、音频选项、麦克风策略。
///
/// 之所以把这四样捆在一起，是因为它们本来就是一对一的 —— 每条连接有自己的
/// 麦克风轨、自己的处理选项。上游 starter 在 app 入口建了各一个，
/// 那是「只有一个房间」时代的写法。
@MainActor
@Observable
final class CCRoomSlot: Identifiable {
    let name: String
    let isLocal: Bool
    let connection: CCRoomConnection
    var session: Session { connection.session }
    var localMedia: LocalMedia { connection.localMedia }
    let audioOptions: AudioOptions
    let micPolicy: CCMicPolicy
    /// 这个房间里 bot 在忙什么。**一房一份，槽位建的时候绑定，此后不换。**
    /// 为什么不能是全局单例，见 `CCBotStatus` 类文档那条 ⛔。
    let botStatus: CCBotStatus
    /// 遥控服务端那个播放器（bot 说话时那条控制栏）。
    /// **每个房间一份** —— 五个房间各播各的，共用一个就会控错人。
    let playback: CCPlaybackRemote
    /// 「等你回话」时的快捷回复出口（主界面那两颗按钮、锁屏实时活动共用）。
    /// **一个槽位一份**：「已回复」记在这里，两处看到的是同一个时刻。
    let quickReply: CCQuickReplySender
    /// 「按住说话」：按住录一段、松手发给这个房间的 bot（2026-12-07 起，见 `CCVoiceNoteRules`）。
    /// **一个槽位一份**：发给谁由房间名决定。
    let voiceNote: CCVoiceNote
    /// 断线回来补拉聊天记录（服务端 `cc.history`，2026-12-10）。**一个槽位一份**：按房间记 seq。
    let chatSync: CCChatSync
    /// 发图片和文件（托盘、上传、`cc.post`，附件第一期 2026-12-14）。**一个槽位一份**：发给谁由房间名决定。
    let attach: CCAttachSender
    /// 新聊天页的仓库 ＋ LiveKit 那一层（`feat/chat-pipeline`，`CCChatFeed`）。**一个槽位一份**。
    let feed: CCChatFeed
    /// A2UI Surface 状态仓库（收 `cc.ui` 文本流、发 `cc.ui.action` / `cc.ui.sync` RPC）。**一个槽位一份**。
    let uiStore: CCUISurfaceStore
    /// 斜杠命令补全缓存（`cc.commands`，契约 1.1）。**一个槽位一份**。
    let slashCommands: CCSlashCommandStore

    /// 输入框上挂着的引用（App「引用」第一期，2026-12-15，`docs/quote-design.md` §2）。**跟着会话走**：
    /// 一个槽位一条，切出去再切回来还在，不会带到别的会话；再点别的「引用」就替换；App 重启不保留（第一期只在内存里）。
    var quote: CCQuoteRef?
    /// 输入框里打的字（手机 `ChatInputView` / Mac `CCMacComposer` 出现时挂上）。按住说话松手要把它
    /// 和托盘一起带走（12-21，`takeVoiceBundle`）；字本身也同步缓存在 `draftText` 里，切换房间回来不丢草稿。
    @ObservationIgnored var draft: CCDraftBridge?
    @ObservationIgnored var draftText: String = ""
    /// 「跳到原消息」的请求：引用条 / 气泡下的引用块点了写它，聊天页（`ChatView`）滚过去后清掉。
    var quoteJump: CCQuoteRef?

    /// 手指正按着说话 —— 不管走的是哪条路：说话条录一段（`voiceNote`），
    /// 还是 Mac 热键（以及旧版手表）那条开麦（`micPolicy`）。脸摆「在听」、快捷回复收起、
    /// 「在等你」不算，都认这一个。
    var isHoldingToTalk: Bool { micPolicy.isHolding || voiceNote.phase.isHeld }

    nonisolated var id: String { name }

    /// 被我静音了 —— 连着，但它说什么我都听不见。**跨重启记住。**
    private(set) var isMuted = false

    /// 已经按当前状态处理过的远端音轨。
    ///
    /// ⚠️ 光记一个 `isMuted` 布尔是不够的，这正是 2026-09-20 那个 bug：
    /// 静音是**一次性动作**（把当时在场的轨道音量拧到 0），而远端音轨是会变的
    /// —— 参与者进出、断线重连、助手重新发布，**每来一条新轨都是 volume 1**。
    /// 于是重启（或者后台待久了自动重连）之后，小喇叭图标还在，声音却回来了：
    /// 状态记住了，动作没跟上。
    ///
    /// 记下已处理的**发布项**（publication，不是 track）是为了**只对新来的
    /// 那几条动手** —— 读写 `volume` 会阻塞调用线程直到 WebRTC 信令线程应用完，
    /// 而 `set(enabled:)` 还要走一趟信令，更不能每次刷新都全量重设一遍。
    ///
    /// 用 `ObjectIdentifier` 不用 `track.sid`：sid 那个类型来自另一个包，
    /// 它的字符串表示我在 SDK 源码里核不到 —— **核不到就不用**。
    /// 对象身份在这里反而更准：一条轨道只要还是同一个对象，就已经处理过；
    /// 重连换了新对象，那本来就该重新处理。
    private var handledTracks: Set<ObjectIdentifier> = []

    var onConnectionLost: (() -> Void)? {
        get { connection.onConnectionLost }
        set { connection.onConnectionLost = newValue }
    }
    var onStuckReconnecting: (() -> Void)? {
        get { connection.onStuckReconnecting }
        set { connection.onStuckReconnecting = newValue }
    }
    var botParticipants: [Participant] { connection.botParticipants }
    var botAudioTracks: [any AudioTrack] { connection.botAudioTracks }
    var isConnected: Bool { connection.isConnected }
    var agentConnected: Bool { connection.agentConnected }
    var presencePhase: CCPresencePhase { connection.presencePhase }
    var presenceQuality: CCPresenceQuality { connection.presenceQuality }
    var botPresent: Bool { connection.botPresent }
    var connectionError: Error? { connection.connectionError }
    var agentError: Error? { connection.agentError }
    var authRetryBlocked: Bool { connection.authRetryBlocked }

    func clearConnectFailure(unblockAuth: Bool = false) {
        connection.clearConnectFailure(unblockAuth: unblockAuth)
    }

    func probeLiveness() async -> CCReconnectPolicy.ProbeOutcome {
        await connection.probeLiveness()
    }

    func connectWithoutMic() async {
        await connection.connectWithoutMic()
    }

    init(name: String, isLocal: Bool = false) {
        self.name = name
        self.isLocal = isLocal
        // 跨重启恢复。**恢复的是状态，动作由 `enforceMute()` 在轨道出现时补上** ——
        // 这里直接调 applyMute 没用，此刻一条远端轨都还没有。
        isMuted = CCStore.mutedRooms.contains(name)
        let connection = CCRoomConnection(name: name, isLocal: isLocal)
        self.connection = connection
        let session = connection.session
        let localMedia = connection.localMedia
        // ⭐ **必须紧跟在这一句后面。** `LocalMedia` 的 init 里会把全局的
        //    静音模式改成 `.inputMixer`，而 SDK 自己的文档写着那个模式下
        //    **「The mic indicator remains on」** —— 麦克风一直开着、灯一直亮。
        //    `AudioManager` 是单例、`LocalMedia` 是每房间一份，
        //    所以每加一个房间就被覆盖一次。这就是「加第二个 bot 就抢麦」的真因。
        //    详见 `CCAudioSessionPolicy.reassertMuteMode()` 上面那段。
        #if os(iOS)
            CCAudioSessionPolicy.shared.reassertMuteMode()
            // 同一个 `LocalMedia` init 里还异步打开了「录音一直预热」—— 见 `dropAlwaysPrepared`。
            // 它是个排在后面的 Task，这里同步关会被它盖回去，所以也排一个 Task、稍等再关；
            // 连上房间时（`connectAwait`）再关一次兜底。
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                await CCAudioSessionPolicy.shared.dropAlwaysPrepared(reason: "新建房间 \(name)")
            }
        #elseif os(macOS)
            // Mac 同样要做，原来漏了 —— 橙色麦克风常亮的根因（见 `CCMacMicRelease`）。
            CCMacMicRelease.reassertMuteMode()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                await CCMacMicRelease.dropAlwaysPrepared(reason: "新建房间 \(name)")
            }
        #endif
        audioOptions = AudioOptions(localMedia: localMedia)
        micPolicy = CCMicPolicy(session: session)
        // ⭐ 现在就绑定，绑一次。**不要挪到界面 onAppear 里去** ——
        //    分页界面横滑时两页同时在场，那样会一页绑一次，后来的把先来的挤掉。
        botStatus = CCBotStatus(room: session.room, roomName: name)
        // 目标参与者是 `<房间名>-speaker`，名字在这儿就定死了，
        // 不用等连上 —— `CCPlaybackRemote` 每次调用前自己查它在不在。
        playback = CCPlaybackRemote(room: session.room, roomName: name)
        quickReply = CCQuickReplySender(session: session)
        voiceNote = CCVoiceNote(session: session, roomName: name)
        chatSync = CCChatSync(room: session.room, roomName: name, voiceNote: voiceNote)
        attach = CCAttachSender(session: session, roomName: name)
        feed = CCChatFeed(room: session.room, roomName: name)
        uiStore = CCUISurfaceStore(room: session.room, roomName: name)
        slashCommands = CCSlashCommandStore(room: session.room, roomName: name)
        uiStore.feed = feed
        quickReply.feed = feed
        feed.onReplyLogs = { [weak bs = botStatus] pairs in bs?.noteReplyLogs(pairs) }
        feed.onUILines = { [weak ui = uiStore] items in ui?.reconcileFromHistory(items) }
        botStatus.onProfileAttributesChanged = { [weak self] in self?.refreshProfileAttributes() }
        feed.replayPersistedUILines()
        // 附件消息（托盘）仍走 `CCAttachSender` 的上传 / `cc.post`，本机那一行同时进仓库
        attach.onLocalSend = { [weak f = feed] id, text, atts, quote in
            f?.store.sendLocal(id: id, text: text, quote: quote, atts: atts)
        }
        attach.onFinished = { [weak f = feed] id, ok, why in
            if ok { f?.confirm(id) } else { f?.store.setSend(id, .failed, error: why) }
        }
        // 按住说话：录音落盘那一刻上屏一行 `ccv-<clip>`，转写回来改正文，然后跟服务端核对拿 oseq
        // 本机字节流发完 ≠ 服务端收到（Chris 12-17 13:54）：发完以后跟服务端核对，
        // 拿到那一行才算送达；15 秒还是没有 ⇒「没有送达」，亮重发键（同一个 clip id）＋「删除」。
        voiceNote.clips.onAdded = { [weak f = feed] clip in
            let id = "ccv-\(clip.id)"
            // 随这段一起带走的输入框附件（12-21）：同一行带 atts，气泡上方画缩略图（`ChatView` 语音 ＋ 附件那一支）
            f?.store.sendLocal(id: id, text: clip.transcript?.text ?? "", atts: clip.bundle?.atts, voiceRef: clip.id,
                               now: clip.date.timeIntervalSince1970)
            if clip.sent { f?.confirmVoice(id) } else { f?.store.setSend(id, .failed, error: "没发出去") }
        }
        voiceNote.clips.onResent = { [weak f = feed] clipID in
            let id = "ccv-\(clipID)"
            f?.store.setSend(id, .pending)
            f?.confirmVoice(id)
        }
        voiceNote.clips.onTranscript = { [weak f = feed] t in
            let id = "ccv-\(t.id)"
            f?.store.setLocalText(id, t.text)
            f?.confirmVoice(id, fresh: false)
        }
        feed.voiceEcho = { [weak c = voiceNote.clips] clipID in
            guard let clip = c?.clips.first(where: { $0.id == clipID }) else { return nil }
            guard let t = clip.transcript else { return (false, false) }
            return (true, t.status != .ok)
        }
        feed.onVoiceUndelivered = { [weak c = voiceNote.clips] clipID in c?.markUnsent(clipID) }
        feed.onVoiceDelivered = { [weak c = voiceNote.clips] clipID in c?.markSent(clipID) }
        // 补拉来的回复行「属于哪一轮」记进同一本账（步骤图标按它挂，不按先后猜，2026-12-14）。
        chatSync.onReplyLogs = { [weak bs = botStatus] logs in bs?.noteReplyLogs(logs) }
        chatSync.ownCIDs = { [weak a = attach] in a?.ownCIDs ?? [] }
        // 每段回复的完整音频（`cc.reply-audio`）→ 本地缓存，气泡上的播放控制优先用它（Chris 12-09）。
        // 跟上面几样一样：一个 Room 挂一次，此后不换。
        CCReplyAudioStore.shared.register(on: session.room, roomName: name)
        // 历史行的音频按需取回（`cc.audio` 字节流，2026-12-10）。同样一个 Room 只挂一次。
        CCHistoryAudio.shared.register(on: session.room, roomName: name)
        // 回复语音本地按序播放（服务端 `cc.reply.turn` / `cc.reply.stop`，2026-12-14）。同样一个 Room 只挂一次。
        CCReplyQueue.shared.register(slot: self)
        // 按住说话时暂停这个房间的播放、松手继续（`CCPTTPause`）。
        CCPTTPause.shared.register(self)
        // 服务端播放状态（`cc.playback.state`，2026-12-15）：所有设备跟着它走。同样一个 Room 只挂一次。
        playback.owner = self
        // 按住说话带引用（R6）：松手那一刻取输入框上挂着的引用；服务端不支持（老服务端）就不带、引用条留着。
        // 发出去了引用条收起。重发时从 `CCQuoteBook` 取回同一条。
        voiceNote.quoteSource = { [weak self] in
            guard let self, let q = self.quote, self.serverSupportsQuote else { return nil }
            return q
        }
        voiceNote.onQuoteSent = { [weak self] q in
            if self?.quote == q { self?.quote = nil }
        }
        // 按住说话带上输入框里的附件和字（Chris 12-21 13:08）：松手那一刻看托盘，服务端认就整组随语音走。
        voiceNote.bundleSource = { [weak self] in self?.takeVoiceBundle() }
        CCPlaySyncDriver.shared.register(slot: self)
        // 附件的收（cc.file 字节流 → 缓存，附件第一期）；发在上面的 `attach`（顺带收 cc.file.ack 和 cc.line.atts）。
        // 同样一个 Room 只挂一次。
        CCFileStore.shared.register(on: session.room, roomName: name)
        #if os(iOS)
            // 耗电对照测试的每分钟打点（`-ccPowerTest YES` 才挂，平时什么都不做）。
            CCPowerMeter.shared.register(room: session.room, name: name)
        #endif


        connection.onBeforeRefresh = { [weak self] in
            guard let self else { return }
            // ⭐ 每次房间有变化都补一次静音 —— 把静音从「按一下做一次」
            //    变成「一直维持住」。新参与者、重连、重新发布都从这儿过。
            self.enforceMute()
            // 状态属性只在变化时才推，bot 在我们连上之前发的那一份只能自己扫。
            if self.session.isConnected {
                self.botStatus.rescan()
            } else {
                self.botStatus.clear()
            }
        }
        connection.onUpdateSpeaking = { [weak self] in self?.updateSpeaking() }
        connection.onBotPresentChanged = { [weak self] bp in
            guard let self else { return }
            if !bp {
                self.botStatus.clear()
            } else {
                self.botStatus.rescan(force: true)
            }
        }
        connection.onAfterBotPresence = { [weak self] wasLocReady in
            guard let self else { return }
            self.handleAfterBotPresence(wasLocReady: wasLocReady)
        }
        connection.startObserving()
    }

    /// 这个房间在不在出声。
    ///
    /// 两个来源取或：
    /// - 语音助手的**语义状态**（准，而且在它开口之前就为真）
    /// - 旁路参与者的 `isSpeaking`（服务端的活跃说话人检测，是音量驱动的）
    ///
    /// 语义状态优先是有道理的：它表达的是「轮到它了」，比音量早一点点，
    /// 界面反应会显得跟手。旁路那条没有语义状态可用，只能退回音量。
    ///
    /// 2026-12-09 起还有第三个来源：**本地在放这个房间某段回复**（`CCLocalReplyPlayer.isSpeaking`，
    /// 本地电平按服务端同一套门槛算的）。而 bot 那张嘴（`<房间>-speaker`）在本端被静音
    /// （`speakerDucked`）时，它的 `isSpeaking` **不算** —— 听不见的声音不该亮绿框
    /// （本地暂停时远程还在推，不排除的话绿框照闪）。合并在 `updateSpeaking`。
    private(set) var isSpeaking: Bool = false
    /// 最近一次「停止出声」的时刻。活脸的说话宽限用（`CCFaceMood.speakingHold`）。
    private(set) var speechEndedAt: Date?
    /// 界面「在说话」样子（绿框、头像位置的金属柱子）用这个：`isSpeaking` 加 1 秒保持。
    /// （Chris 12-09 09:56：0.3 秒太短，短句之间常隔 0.5 秒，头像和柱子还是来回闪，改 1 秒。）
    ///
    /// Chris 12-09 09:43：bot 一直在说、句子之间短停顿时，柱子和头像来回闪。
    /// 变真立刻变真；变假要连续 `speakingShownHold` 没声音才变假，期间又出声就接着亮。
    private(set) var speakingShown: Bool = false
    @ObservationIgnored private var speakingShownOff: Task<Void, Never>?
    static let speakingShownHold = Duration.milliseconds(1000)

    /// `<room>-speaker` 参与者属性镜像（变了才写，供 `@Observable` 精确追踪 `cc.caps` / `cc.lecture_media`）。
    private(set) var serverCapsRaw: String = ""
    private(set) var serverLectureMediaAttr: String = ""
    /// 切换多媒体讲课模式时的轻提示文案（自动消失）。
    private(set) var lectureToast: String?
    @ObservationIgnored private var lectureToastTask: Task<Void, Never>?

    func refreshProfileAttributes() {
        let id = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        let attrs = session.room.remoteParticipants[id]?.attributes
        let caps = attrs?[CCQuoteRules.capsAttr] ?? ""
        if caps != serverCapsRaw { serverCapsRaw = caps }
        let lm = attrs?[CCBotProfileRules.lectureMediaAttr] ?? ""
        if lm != serverLectureMediaAttr { serverLectureMediaAttr = lm }
        slashCommands.observe(capsOverride: attrs?[CCContract.capsAttr])
    }

    func applyLectureMediaLocal(_ enabled: Bool) {
        let raw = enabled ? "1" : "0"
        if serverLectureMediaAttr != raw { serverLectureMediaAttr = raw }
    }

    func showLectureToast(_ message: String) {
        lectureToast = message
        lectureToastTask?.cancel()
        lectureToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled, self?.lectureToast == message else { return }
            self?.lectureToast = nil
        }
    }

    private func handleAfterBotPresence(wasLocReady: Bool) {
        let nowLocReady = isConnected && botPresent
        if nowLocReady != wasLocReady {
            #if os(iOS) || os(macOS)
                CCLocationManager.shared.roomConnectionChanged(room: name, ready: nowLocReady)
            #endif
        }
        #if os(iOS) || os(macOS)
            if isConnected {
                CCDiagUploader.shared.roomConnectionChanged(slot: self, connected: true)
            }
        #endif
        #if os(iOS)
            if isConnected {
                CCMotionCapture.shared.roomConnectionChanged(slot: self, connected: true)
            }
        #endif
        // bot 那张嘴刚进房间（连上 / 重连 / 服务端重启回来）→ 补拉断线期间的聊天记录。
        refreshProfileAttributes()
        feed.observe()
        slashCommands.observe()
    }

    /// 合并「在出声」来源（见 `isSpeaking` 文档；12-09 10:19 起多一个直播时移），变了才写。
    ///
    /// 除了 `refresh` 每轮调，`CCLocalReplyPlayer`（本地说话翻转）和 `setSpeakerDucked`
    /// （远程那条算不算）也直接调 —— 它们的变化不经过 `session.objectWillChange`。
    private func updateSpeaking() {
        let speakerID = "\(name)-speaker"
        let local = CCLocalReplyPlayer.shared
        var sp = local.room == name && local.isSpeaking
        // 直播时移在放积压（Chris 12-09 10:19）：跟本地回放一样算「本地在说」。
        let ts = CCLiveTimeshift.shared
        if !sp { sp = ts.room == name && ts.isSpeaking }
        if !sp, case .speaking = session.agent.agentState { sp = true }
        if !sp {
            let ducked = speakerSilenced
            sp = session.ccBotParticipants.contains { p in
                p.isSpeaking && !(ducked && p.identity?.stringValue == speakerID)
            }
        }
        if sp != isSpeaking {
            // 记下「刚停下」的时刻，活脸靠它把句间停顿吃掉（见 `CCFaceMood.speakingHold`）。
            // 只在 true → false 那一下写 —— 每帧写会让读它的视图白白重算。
            if isSpeaking && !sp { speechEndedAt = Date() }
            isSpeaking = sp
            #if os(iOS)
                HeadGestureDetector.shared.botOrAudioStateChanged()
            #endif
        }
        updateSpeakingShown()
    }

    /// `speakingShown` 的保持（`speakingShownHold`，现为 1 秒）：真 → 立刻；假 → 等满保持时间还没出声才落。
    private func updateSpeakingShown() {
        if isSpeaking {
            speakingShownOff?.cancel()
            speakingShownOff = nil
            if !speakingShown { speakingShown = true }
            return
        }
        guard speakingShown, speakingShownOff == nil else { return }
        speakingShownOff = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.speakingShownHold)
            guard let self, !Task.isCancelled else { return }
            self.speakingShownOff = nil
            if !self.isSpeaking { self.speakingShown = false }
        }
    }

    /// 本地回复播放器的「在说话」翻转了 / 换段了（`CCLocalReplyPlayer` 调）。
    func localSpeechChanged() { updateSpeaking() }

    /// 旧名字留着：方块上的小波形只关心「有没有东西在响」，给它第一条就够。
    var agentAudioTrack: (any AudioTrack)? { session.agent.audioTrack ?? botAudioTracks.first }

    /// 静音 = 把这个房间所有远端音轨的音量拧到 0。
    ///
    /// 不用取消订阅：那要重新协商，切回来有一两秒空白。音量是本地的，瞬间生效。
    /// ⚠️ SDK 明说读写 `volume` 会**阻塞调用线程**直到 WebRTC 信令线程应用完，
    /// 所以丢进 detached task（`RemoteAudioTrack` 是 `@unchecked Sendable`）。
    /// 本地在放这个房间某段回复的完整音频（`CCLocalReplyPlayer`）时，把 bot 那张嘴
    /// （`<房间名>-speaker`）的远程音轨在**本端**拧到 0。
    ///
    /// Chris 2026-12-09 08:10：切本地时「远程推过来的声音在 App 这边静音不播，**不要去干预服务器推不推**」。
    /// 所以跟上面的 `isMuted` 不一样：**只动本地音量，不 `set(enabled:)`** —— 那一步会让 SFU
    /// 停止往这台手机下发，恢复时还要等它重新发；音量是本地的，瞬时生效、瞬时还原。
    /// 语音助手（`agent-*`）那条不动：本地放的只是 bot 本体的回复。
    ///
    /// Chris 12-09 10:19 起「压不压」由直播时移（`CCLiveTimeshift`）决定：本地回放停了、积压里还有东西时
    /// 先放积压、远程继续压着，放空了才还。所以本地回放调 `setSpeakerDucked`（只报告自己出不出声），
    /// 真正拧音量的是 `applySpeakerDuck`（只有 `CCLiveTimeshift` 调）。
    private(set) var speakerDucked = false

    /// 跟服务端状态走、服务端还在推 live 流（给没文件的设备），而这台**本机有文件、接管了这段在放本地**
    /// （`CCPlaySyncDriver.applySuppression`，2026-12-18）：bot 那张嘴在本端拧到 0，别跟本地文件两路一起响。
    ///
    /// 跟 `speakerDucked` 分开记：那一位归直播时移管（本地播放器一停就经 `setSpeakerDucked(false)` 还回来、
    /// 时移还会把压住期间的流攒成积压再放），这一位只归播放状态驱动管 —— 同一段的流不攒、不补放，换段 / 空闲才还。
    /// 也只拧音量、不 `set(enabled:)`（不干预服务器推不推，Chris 12-09）。
    private(set) var liveSuppressed = false

    /// bot 那张嘴此刻在本端是不是被拧到 0（时移压着，或者本机放本地文件接管了 live 段）。「在说话」、卡片都按它判听不听得见。
    var speakerSilenced: Bool { speakerDucked || liveSuppressed }

    /// 按住说话期间这个房间的远程音轨临时拧到 0（`CCPTTPause`，Chris 12-20 09:32：按下当场就得停，不等服务端停推流）。
    /// 跟静音叠加（`CCPTTAudioRules.remoteVolume`）：只拧音量，不碰 `set(enabled:)`，松手按静音设置还原。
    private(set) var pttSilenced = false
    /// 「已让出」给其他 App（微信输入法 / 来电等）期间，把该房间所有远端音轨拧到 0，确保零出声（2026-12-27）。
    private(set) var yieldSilenced = false
    /// 按住说话期间本地播放器别被对齐又放起来（`CCPlaySyncDriver.reconcile` 看它）：服务端暂停还没落定时，状态仍是「在放」。
    var pttLocalHeld = false

    func setPTTSilenced(_ on: Bool) {
        guard on != pttSilenced else { return }
        pttSilenced = on
        handledTracks.removeAll()         // 目标变了，所有轨道都要重新处理一遍
        enforceMute()
    }

    func setYieldSilenced(_ on: Bool) {
        guard on != yieldSilenced else { return }
        yieldSilenced = on
        handledTracks.removeAll()         // 目标变了，所有轨道都要重新处理一遍
        enforceMute()
        updateSpeaking()
    }

    func setLiveSuppressed(_ on: Bool) {
        guard on != liveSuppressed else { return }
        liveSuppressed = on
        handledTracks.removeAll()         // 目标变了，所有轨道都要重新处理一遍
        enforceMute()
        updateSpeaking()
    }

    /// 本地回放出声 / 不出声了（`CCLocalReplyPlayer` 调）。转给时移决定压不压远程。
    func setSpeakerDucked(_ on: Bool) {
        CCLiveTimeshift.shared.localAudible(self, on)
    }

    /// 真正把 bot 那张嘴在本端拧到 0 / 还原。只有 `CCLiveTimeshift` 调。
    func applySpeakerDuck(_ on: Bool) {
        guard on != speakerDucked else { return }
        speakerDucked = on
        handledTracks.removeAll()         // 目标变了，所有轨道都要重新处理一遍
        enforceMute()
        updateSpeaking()                  // 远程那条算不算「在说话」跟着变
    }

    func applyMute(_ muted: Bool) {
        isMuted = muted
        CCStore.setMuted(muted, room: name)
        handledTracks.removeAll()         // 目标变了，所有轨道都要重新处理一遍
        enforceMute()
        // 跟服务端状态走的房间：静音 ＝ 本地不放（只同步状态），取消静音 ＝ 按状态接着放。
        CCPlaySyncDriver.shared.reconcile(name)
    }

    /// 把静音**维持住**，不只是「按下那一刻做一次」。
    ///
    /// 每次房间状态变化都会调到这儿（见 `init` 里那条订阅）。只对还没按当前
    /// 目标处理过的轨道动手，所以反复调用是廉价的。
    /// ## ⚡️ 静音要做两件事，缺一个就只省一半
    ///
    /// 1. **音量拧到 0** —— 立刻生效，本地的事，不用等网络。
    /// 2. **告诉服务端别再往下发这一路** —— `set(enabled: false)`。
    ///
    /// 原来只做了第 1 件，于是「静音」只是**听不见**：收包、解密、解码
    /// 一步没少。两个房间在线就是两套完整的实时音频在跑，不管你听不听得见。
    ///
    /// ⚠️ 用 `set(enabled:)` **不是** `set(subscribed:)`，两者差别很重要：
    ///   `subscribed=false`  真退订 —— 服务端删订阅、track 置 nil，
    ///                       恢复要重新协商，切回来会有明显空白。
    ///   `enabled=false`     只是让服务端停止下发数据，**订阅关系还在**，
    ///                       恢复快得多。SDK 注释里的原话是给
    ///                       「参与者滚出屏幕时省带宽」用的，正是这个场景。
    /// （API 声明由 tommy 在 client-sdk-swift 2.17.0 源码里核过，不是猜的。）
    ///
    /// 所以不需要「静音 30 秒才断」那种延迟策略 —— 恢复够快，直接做就行。
    func enforceMute() {
        // ⛔ **必须是「已经有轨道」的那些，不能是「所有发布项」。**
        //
        // 2026-09-20 我改成后者，当场回归：app 刚起来时发布项先到、轨道后到，
        // 于是那些 track 还是 nil 的发布项**被提前记成「已处理」**，
        // 而设音量那一步作用在 nil 上是空操作 —— 等轨道真到了，
        // 它已经在 handledTracks 里，**永远不会再被处理**。
        // 现象：重启之后图标是静音的，声音照出。
        //
        // 所以这里配对取出，**只保留轨道已经在的**；轨道还没到的自然落在
        // pending 之外，下一次事件来了会重新看一遍。
        //
        // 第三项：这条是不是 bot 那张嘴（`<房间名>-speaker`）—— 本地放回复时只压它（`speakerDucked`）。
        let speakerID = "\(name)-speaker"
        let pairs = session.room.remoteParticipants.values
            .flatMap { part in
                part.audioTracks.compactMap { pub -> (RemoteTrackPublication, RemoteAudioTrack, Bool)? in
                    guard let p = pub as? RemoteTrackPublication,
                          let t = pub.track as? RemoteAudioTrack else { return nil }
                    return (p, t, part.identity?.stringValue == speakerID)
                }
            }

        // ⚠️ 记账**按轨道记，不按发布项记**。发布项的生命周期比轨道长
        //    （轨道可以先没有、后出现），按它记就会出现上面那个「提前记账」。
        let live = Set(pairs.map { ObjectIdentifier($0.1) })
        handledTracks.formIntersection(live)   // 走掉的轨道别一直攒着

        let pending = pairs.filter { !handledTracks.contains(ObjectIdentifier($0.1)) }
        guard !pending.isEmpty else { return }
        handledTracks.formUnion(pending.map { ObjectIdentifier($0.1) })
        // bot 那张嘴重连换了新轨道对象：时移正绑着这个房间的话，renderer 挂到新轨道上。
        for (_, track, isSpeaker) in pending where isSpeaker {
            CCLiveTimeshift.shared.trackAppeared(track, room: name)
        }

        let muted = isMuted
        let silenced = speakerSilenced
        let ptt = pttSilenced || yieldSilenced
        // 本地先静音 —— 瞬时，不受网络影响，而且**这一步才是真正静音的**。
        // 本地在放回复（`speakerDucked`）/ 本机接管 live 段（`liveSuppressed`）时 bot 那张嘴是 0，但**不**走下面那步 ——
        // 不干预服务器推不推（Chris 12-09）。按住说话时整个房间临时拧到 0（`pttSilenced`），跟静音叠加。
        //
        // ⚠️ 音量**当场在这里设**，不放进下面的 Task.detached（12-21 13:28 查重播双声时改）：原来音量和 `set(enabled:)`
        // 一起在 detached 任务里、逐条 await 网络，几次连着的 enforceMute（按住说话按下 / 松手、接管开 / 关）各起一个任务，
        // 谁先落地不保证 —— 旧目标（1）可能晚于新目标（0）写进去，bot 那张嘴就跟本地文件一起响。当场设，最后一次一定赢。
        for (_, track, isSpeaker) in pending {
            track.volume = CCPTTAudioRules.remoteVolume(muted: muted, silenced: silenced,
                                                        isSpeaker: isSpeaker, pttSilenced: ptt)
        }
        let pubs = pending.map(\.0)
        Task.detached {
            // 再让服务端别发了（省一整套解码）。失败不致命：音量已经是 0。
            for pub in pubs { try? await pub.set(enabled: !muted) }
        }
    }
}
