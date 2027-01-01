import Combine
import LiveKit
import Network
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
    let session: Session
    let localMedia: LocalMedia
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

    private var bag = Set<AnyCancellable>()

    /// 连接从「连着」掉到「断了」的那一刻叫一声。`CCRooms` 靠它接手重连。
    ///
    /// 只在 true → false 那一下触发，不在「本来就没连」时触发 ——
    /// 后者（启动连不上）由 `connectAwait` 自己兜，不走这里。
    /// 注意 `session.isConnected` 在 SDK 自己重连（`.reconnecting`）时仍是 true，
    /// 所以这里叫的时候，SDK 那 10 次已经试完、彻底放弃了。
    var onConnectionLost: (() -> Void)?
    /// SDK 卡在 `.reconnecting` 太久（`CCReconnectPolicy.stuckReconnectingSeconds`）时调。
    /// 这时 `isConnected` 仍是 true，`onConnectionLost` 永远不会来，得单独一条路。
    var onStuckReconnecting: (() -> Void)?
    private var reconnectingSince: Date?
    private var stuckCheck: Task<Void, Never>?

    init(name: String, isLocal: Bool = false) {
        self.name = name
        self.isLocal = isLocal
        // 跨重启恢复。**恢复的是状态，动作由 `enforceMute()` 在轨道出现时补上** ——
        // 这里直接调 applyMute 没用，此刻一条远端轨都还没有。
        isMuted = CCStore.mutedRooms.contains(name)
        // **token source 绑死这个房间名**，不能像单房间时代那样现读全局当前房间 ——
        // 否则 N 条连接会全部跑去连同一个房间。
        session = Session(
            tokenSource: CloseCrabTokenSource(room: name, isLocal: isLocal),
            options: SessionOptions(
                room: Room(roomOptions: RoomOptions(
                    defaultScreenShareCaptureOptions: ScreenShareCaptureOptions(useBroadcastExtension: true),
                    // 单 PeerConnection（Chris 12-19 省电）：收发共用一条媒体连接，每房间 2 条 → 1 条，
                    // STUN / ICE 保活、DTLS 各少一份。SDK 2.17.0 走 `/rtc/v1` 信令路径；服务端要 LiveKit OSS ≥ 1.9.2
                    // （lk-hk 是 1.13.x；12-19 实测 `wss://live.higcp.com/native/lk/rtc/v1` 经 GCLB / Caddy 返回 401 鉴权错 ＝ 路径通）。
                    // 服务端不认（`/rtc/v1/validate` 404）时 SDK 自己退回双连接（`Room+Engine.swift` fullConnectSequence），
                    // 快速重连沿用首连时选定的模式（`signalClient.useV0SignalPath`）。
                    // 耗电对照测试可以用 `-ccPowerDualPC YES` 关掉做对照（只在 Debug 构建，见 `CCPowerTest`）。
                    singlePeerConnection: !CCPowerTest.current.dualPC
                )),
                preConnectAudio: false
            ),
            // 新聊天页自己注册 `lk.transcription`（读完整流 ＋ 属性），不用 SDK 默认接收器（R16）；关掉开关回老界面才用它
            receivers: CCChatPipeline.enabled ? [] : nil
        )
        localMedia = LocalMedia(session: session)
        // ⭐ **必须紧跟在这一句后面。** `LocalMedia` 的 init 里会把全局的
        //    静音模式改成 `.inputMixer`，而 SDK 自己的文档写着那个模式下
        //    **「The mic indicator remains on」** —— 麦克风一直开着、灯一直亮。
        //    `AudioManager` 是单例、`LocalMedia` 是每房间一份，
        //    所以每加一个房间就被覆盖一次。这就是「加第二个 bot 就抢麦」的真因。
        //    详见 `CCAudioSessionPolicy.reassertMuteMode()` 上面那段。
        #if os(iOS) || os(visionOS)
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
        uiStore.feed = feed
        quickReply.feed = feed
        feed.onReplyLogs = { [weak bs = botStatus] pairs in bs?.noteReplyLogs(pairs) }
        feed.onUILines = { [weak ui = uiStore] items in ui?.reconcileFromHistory(items) }
        botStatus.onProfileAttributesChanged = { [weak self] in self?.refreshProfileAttributes() }
        feed.replayPersistedUILines()
        if CCChatPipeline.enabled {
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
        }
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

        // 把连接的变化转发出去，方块才会自己刷新。
        // 包 `Task { @MainActor }`：sink 的闭包是 nonisolated 的，
        // 直接碰 MainActor 类的成员在 Swift 6 下编译不过。
        session.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.scheduleRefresh()
                }
            }
            .store(in: &bag)

        // 网络质量打分变了只会通知参与者和房间（`Participant.swift` 里
        // `objectWillChange` 同时发给两者），不一定经过 `session` —— 所以房间也订一份。
        // 走同一个 80 ms 合并窗口，不会多算。
        session.room.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.scheduleRefresh()
                }
            }
            .store(in: &bag)
    }

    /// 这个房间里**会出声的那些远端参与者**。
    ///
    /// ## 为什么不能只看「agent」
    ///
    /// 一个房间里其实有**两个**会说话的东西，而且走的是完全不同的两条路：
    ///
    ///   语音助手   `agent-AJ_xxx`，Gemini Live 那条实时对话链路。
    ///              它有 `lk.agent.state` 属性，`session.agent` 指的就是它。
    ///   本体旁路   `<bot>-speaker`，bot 查完东西之后把结论念进房间的那条。
    ///              它**没有** agent 状态 —— 它不是一个会话，就是一路音频。
    ///
    /// 而 `session.agent` 只认前者：SDK 的 `Room.agentParticipants` 明确过滤掉
    /// 带 `lk.publish_on_behalf` 的参与者，而旁路那条正好带着这个属性
    /// （服务端当初加它是为了让网页前端别把旁路误当成助手本人）。
    ///
    /// 结果就是 Chris 09-15 看到的：跟语音助手对话时绿框和柱子都正常，
    /// 而 bunny / jarvis 查完东西在房间里播报时，**一点反应都没有** ——
    /// 因为那路声音根本不在 `session.agent.audioTrack` 上。
    ///
    /// 这里按 `kind == .agent` 取：两条路的 token 都签了 `with_kind("agent")`，
    /// 所以这一条同时抓得到它们俩，又不会把房间里的真人算进来
    /// （真人说话不该让 bot 的头像亮绿框）。
    var botParticipants: [Participant] { session.ccBotParticipants }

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

    /// 给波形用的**全部** bot 音轨 —— 语音助手的 ＋ 旁路的。
    ///
    /// 返回数组不是单条：两条路可能同时有声（助手在说话时本体也播了个提示音），
    /// 而且哪条在响是运行时才知道的。表头把它们一起量，取最大值。
    private(set) var botAudioTracks: [any AudioTrack] = []

    // MARK: - 派生镜像
    //
    // ## ⛔ 为什么要镜像，而不是让界面直接读 `session`
    //
    // 这一段是 2026-09-20 耗电改造的核心。原来的写法是：
    //
    //     session.objectWillChange.sink { … self.objectWillChange.send() }
    //
    // 把 LiveKit 的**每一条**变更通知原样转发成「我变了」，而订阅槽位的是
    // 整屏布局 `CCShell` —— 于是音量抖一下、有人进房、某个属性改了，
    // 全都翻译成**整棵界面树重算**（含分页里当前看不见的那些页）。
    // 实测静止不动就 72–81% CPU、两分钟内存涨 1.7 GB。
    //
    // 现在改成：**一条订阅算出一份快照，逐项比对，只有真的变了才写。**
    // 配合 `@Observable`（属性级追踪），「谁读了哪个属性」才会被重算 ——
    // 一个只显示连接状态的方块，不会因为音量抖动而重绘。
    //
    // ## ⚠️ 界面读镜像，逻辑读 `session`
    //
    // 镜像是在**下一个 runloop** 才更新的（`objectWillChange` 是「即将改变」，
    // 在 sink 里直接读拿到的是旧值，所以必须 `Task` 跳一拍）。
    // 所以：
    //   · 界面显示 → 读镜像（晚一拍无所谓，而且这才有属性级追踪）
    //   · 判断逻辑 → 直接读 `session`（比如「连上了才发属性」那种守卫，
    //     读镜像会拿到旧值，后果是 2026-09-20 那种「守卫放行、SDK 拒收」）

    /// 连上了没有。**界面用这个**，别读 `session.isConnected`。
    private(set) var isConnected: Bool = false
    /// 语音助手那一路连上没有。**跟 `isConnected` 不是一回事** ——
    /// 房间连着不代表助手 worker 已经进来了，控制栏那几个按钮看的是后者。
    private(set) var agentConnected: Bool = false
    /// 在线小圆点用的三个原始信号（规则在 `CCPresenceDot`）。
    private(set) var presencePhase: CCPresencePhase = .disconnected
    private(set) var presenceQuality: CCPresenceQuality = .unknown
    /// bot 在不在房间里：语音助手或 `<房间名>-speaker` 任一在场就算。
    private(set) var botPresent: Bool = false
    /// 连接错误 / 助手错误 —— 错误条要显示它们，所以也得镜像。
    private(set) var connectionError: Error?
    private(set) var agentError: Error?
    /// 自己连（`connectWithoutMic`）失败的原因。不走 `session.start()` 之后
    /// `session.error` 不再被写，错误条改读这一份。
    private var connectFailure: Error?
    /// 403 等鉴权被拒后禁止自动重连，避免反复重试触发限流；用户重新配对或手动点「开始」时解除。
    private(set) var authRetryBlocked = false

    func clearConnectFailure(unblockAuth: Bool = false) {
        connectFailure = nil
        if unblockAuth { authRetryBlocked = false }
        scheduleRefresh()
    }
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

    /// 同一批事件只干一次活。
    ///
    /// ⛔ 2026-09-20 真机实测（200 秒窗口）：
    ///   连接建立那几秒   `session.objectWillChange` 冲到 **310 次/秒**
    ///   之后的稳态       落到 **6 ~ 18 次/秒**
    ///
    /// ⚠️ 别被「稳态才 6 次」骗了去掉这个合并 —— **连接那几秒的尖峰才是要命的**。
    /// 每一次回调都要跑一遍 `enforceMute()`（遍历全部远端音轨）、
    /// `rescan()`（遍历参与者读属性）、以及六项逐项比对。
    /// 不合并的话，光是建立连接那一下就要跑三百多轮遍历。
    ///
    /// （顺带记一笔方法论：之前每轮只采 20 秒，正好罩住连接那一段，
    ///  于是把 306/504/830 当成了稳态特征 —— **窗口太短会把尖峰读成常态**。）
    ///
    /// 合并做法：第一条事件排一次活并立旗，睡满一个窗口，
    /// 这期间来的全部被吃掉。实测尖峰段合并比 **最高 310 : 1**；
    /// 稳态 6 : 1（上游只来 6 次，数学上就到顶了）。
    private var refreshScheduled = false

    /// 合并窗口。**这是「多久算一次」的唯一旋钮。**
    ///
    /// ⚠️ 上一版只立了个旗标就排活，实测合并比**稳定在 2.0 : 1** ——
    /// 因为旗标只在「同一批 main actor 任务」内有效：排出去的那个 Task
    /// 排在当前队列尾，它一跑完就清旗，紧接着到的事件又立一次。
    /// 事件源源不断时，队列几乎不积压，**根本没有批可合**。
    ///
    /// 改成**按时间**合并：排活之后先睡一个窗口，这段时间里来的全部被吃掉。
    /// 80 ms ≈ 12.5 次/秒 —— 对「连上没有、在不在说话」这类显示状态，
    /// 12 Hz 远远够用（人眼分辨不出 80 ms 的延迟），而上游是 500 次/秒。
    ///
    /// **代价写清楚**：镜像最多晚 80 ms。所以判断逻辑仍然直接读 `session`，
    /// 见上面那条分界。
    private static let refreshWindow = Duration.milliseconds(80)

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            // 先睡一个窗口 —— 这段时间里来的事件全部被上面那个旗标吃掉。
            try? await Task.sleep(for: Self.refreshWindow)
            guard let self else { return }
            self.refreshScheduled = false
            // ⭐ 每次房间有变化都补一次静音 —— 把静音从「按一下做一次」
            //    变成「一直维持住」。新参与者、重连、重新发布都从这儿过。
            self.enforceMute()
            // 状态属性只在变化时才推，bot 在我们连上之前发的那一份只能自己扫。
            if self.session.isConnected {
                self.botStatus.rescan()
            } else {
                self.botStatus.clear()
            }
            self.refresh()
        }
    }

    /// 盯「还没通」（`.connecting` / `.reconnecting`）待了多久；超时就喊 `onStuckReconnecting`。
    ///
    /// 用一个睡到点的 Task 而不是在 `refresh()` 里比时间：真卡住的时候 SDK
    /// 往往不再发事件，`refresh()` 根本不会被调到。
    ///
    /// 2026-12-19 两处改动：
    /// - `.connecting` 也掐表 —— `session.isConnected` 在连接中也是 true，挂住的连接同样没人接手。
    /// - **响过一次之后接着掐**：原来只响一次，要是强制重进那一下（`end()`）自己也没能把状态
    ///   带出去，就再也没有下一次了。现在每过一个阈值还卡着就再响一次。
    private func trackReconnecting(_ ph: CCPresencePhase) {
        guard CCReconnectPolicy.watchesForStuck(ph) else {
            reconnectingSince = nil
            stuckCheck?.cancel()
            stuckCheck = nil
            return
        }
        guard reconnectingSince == nil else { return }
        let since = Date()
        reconnectingSince = since
        stuckCheck?.cancel()
        stuckCheck = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CCReconnectPolicy.stuckReconnectingSeconds))
                guard let self, !Task.isCancelled, self.reconnectingSince == since else { return }
                let phase: CCPresencePhase = switch self.session.room.connectionState {
                case .connecting: .connecting
                case .reconnecting: .reconnecting
                case .connected: .connected
                case .disconnected, .disconnecting: .disconnected
                }
                guard CCReconnectPolicy.watchesForStuck(phase),
                      CCReconnectPolicy.isStuckReconnecting(seconds: Date().timeIntervalSince(since))
                else { return }
                CCDiagLog.log("CCReconnect", "\(self.name) 卡在\(phase == .connecting ? "连接" : "重连") \(Int(Date().timeIntervalSince(since))) 秒，强制重进")
                self.onStuckReconnecting?()
            }
        }
    }

    /// 端到端问一句「通不通」：给 bot 那张嘴发一个它不认识的 RPC（规则和来龙去脉见
    /// `CCReconnectPolicy` 的「连着但不通」一节）。
    ///
    /// 只在 `.connected` 且房间里看得见 bot 时探 —— 别的阶段由断线重连 / 卡住看门狗管，
    /// bot 不在时没有对端可问（那种情况小圆点本来就显示 bot 不在）。
    ///
    /// ⚠️ 硬超时自己掐，不交给 `withTaskGroup`：任务组退出时要等**所有**子任务结束，
    /// 而数据通道坏掉时 `performRpc` 不保证按时返回 —— 那样探测本身就挂住了。
    /// 这里用一次性的 continuation，谁先到算谁，迟到的那个结果直接丢掉。
    func probeLiveness() async -> CCReconnectPolicy.ProbeOutcome {
        let room = session.room
        let botID = CCVoiceNoteRules.speakerIdentity(room: name)
        // 诊断日志（`CCDiagLog`，12-21）：探没探、为什么没探、结果、用时 —— 「判定连着但其实不通」就看这几行。
        guard room.connectionState == .connected else {
            CCDiagLog.shared.write("CCReconnect", "\(name) 探活跳过：连接阶段 \(room.connectionState)")
            return .skipped
        }
        let target = Participant.Identity(from: botID)
        guard room.remoteParticipants[target] != nil else {
            CCDiagLog.shared.write("CCReconnect", "\(name) 探活跳过：\(botID) 不在房间")
            return .skipped
        }
        let gate = CCProbeGate()
        let started = Date()
        CCDiagLog.shared.write("CCReconnect", "\(name) 探活开始 \(CCDiagLog.roomState(room, bot: botID))")
        return await withCheckedContinuation { (cont: CheckedContinuation<CCReconnectPolicy.ProbeOutcome, Never>) in
            Task { @MainActor in
                let r: CCReconnectPolicy.ProbeOutcome
                var why = "有回音"
                do {
                    CCPowerCount.rpc(self.name, CCReconnectPolicy.probeMethod)
                    _ = try await room.localParticipant.performRpc(
                        destinationIdentity: target,
                        method: CCReconnectPolicy.probeMethod,
                        payload: "{}",
                        responseTimeout: CCReconnectPolicy.probeResponseTimeout,
                        maxRoundTripLatency: CCReconnectPolicy.probeAckTimeout
                    )
                    r = .alive
                } catch let e as RpcError {
                    r = CCReconnectPolicy.probeOutcome(rpcErrorCode: e.code)
                    why = CCDiagLog.describe(e)
                } catch {
                    r = CCReconnectPolicy.probeOutcome(rpcErrorCode: nil)
                    why = CCDiagLog.describe(error)
                }
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                if gate.claim() {
                    CCDiagLog.shared.write("CCReconnect", "\(self.name) 探活 → \(r) 用时 \(ms)ms（\(why)）")
                    cont.resume(returning: r)
                } else {
                    CCDiagLog.shared.write("CCReconnect", "\(self.name) 探活迟到的结果（已按硬超时判不通）：\(r) 用时 \(ms)ms（\(why)）")
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(CCReconnectPolicy.probeHardTimeout))
                if gate.claim() {
                    CCDiagLog.shared.write("CCReconnect", "\(self.name) 探活 → dead（硬超时 \(Int(CCReconnectPolicy.probeHardTimeout)) 秒 RPC 没返回）"
                        + " \(CCDiagLog.roomState(room, bot: botID))")
                    cont.resume(returning: .dead)
                }
            }
        }
    }

    /// 算一份快照，逐项比对，**只有变了才写**。
    ///
    /// 这个「只有变了才写」是整件事的关键：`@Observable` 在赋值时通知，
    /// 无脑赋值等于每次都通知，属性级追踪就白做了。
    private func refresh() {
        let wasLocReady = isConnected && botPresent
        let c = session.isConnected
        if c != isConnected {
            let lost = isConnected && !c
            CCDiagLog.shared.write("CCRooms", "\(name) isConnected \(isConnected) → \(c)\(lost ? "（掉线：SDK 已放弃自带重连）" : "")")
            isConnected = c
            if lost { onConnectionLost?() }
        }

        updateSpeaking()

        let ph: CCPresencePhase = switch session.room.connectionState {
        case .connecting: .connecting
        case .reconnecting: .reconnecting
        case .connected: .connected
        case .disconnected, .disconnecting: .disconnected
        }
        if ph != presencePhase {
            CCDiagLog.shared.write("CCRooms", "\(name) 连接阶段 \(presencePhase) → \(ph)")
            presencePhase = ph
        }
        trackReconnecting(ph)
        let q: CCPresenceQuality = switch session.room.localParticipant.connectionQuality {
        case .unknown: .unknown
        case .lost: .lost
        case .poor: .poor
        case .good: .good
        case .excellent: .excellent
        }
        if q != presenceQuality {
            CCDiagLog.shared.write("CCRooms", "\(name) 网络质量 \(presenceQuality) → \(q)")
            presenceQuality = q
        }
        let bp = !botParticipants.isEmpty
        if bp != botPresent {
            CCDiagLog.shared.write("CCRooms", "\(name) bot \(bp ? "进房" : "全部离开")"
                + "（\(botParticipants.compactMap { $0.identity?.stringValue }.joined(separator: ","))）")
            botPresent = bp
            if !bp {
                botStatus.clear()
            } else {
                botStatus.rescan(force: true)
            }
        }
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
        if CCChatPipeline.enabled { feed.observe() } else { chatSync.observe() }

        let ac = session.agent.isConnected
        if ac != agentConnected {
            CCDiagLog.shared.write("CCRooms", "\(name) 语音助手 \(ac ? "连上" : "断开")")
            agentConnected = ac
        }

        // 轨道比 id 不比对象：重连会换新对象但内容没变，比对象会误判成「变了」。
        let tracks = session.ccBotAudioTracks
        if tracks.map(\.id) != botAudioTracks.map(\.id) { botAudioTracks = tracks }

        // Error 没法直接比，比文案 —— 错误条显示的本来也就是这个。
        let e = connectFailure ?? session.error
        if e?.localizedDescription != connectionError?.localizedDescription {
            CCDiagLog.shared.write("CCRooms", "\(name) 连接错误 → \(e.map { CCDiagLog.describe($0) } ?? "清除")")
            connectionError = e
        }
        let ae = session.agent.error
        if ae?.localizedDescription != agentError?.localizedDescription {
            CCDiagLog.shared.write("CCRooms", "\(name) 助手错误 → \(ae.map { CCDiagLog.describe($0) } ?? "清除")")
            agentError = ae
        }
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

    /// 连房间，**但不开麦** —— 替代 `session.start()`。
    ///
    /// Chris 2026-10-05：「启动的时候麦克风先变绿了，又被关上了，声音也会滋溜放一小节。」
    /// 一半原因在 SDK 的 `Session.start()`（2.17.0 第 287 行）：连上之后
    /// **无条件** `setMicrophone(enabled: true)`，我们只能等它返回再按回去 ——
    /// 灯已经亮过、录音引擎已经起过一次了。按回去再快也是「先开后关」。
    ///
    /// 所以干脆不调它，自己做 `start()` 里真正有用的那两步：要 token、`room.connect`。
    /// `Session` 订着 `room.changes`，连接状态、agent 状态照样跟着房间走
    /// （`Session.updateAgent`），`isConnected` / `end()` 都不受影响。
    /// 丢掉的只有它的「agent N 秒没来就报超时」—— 我们的 bot 常驻房间，用不上。
    ///
    /// 代价：麦克风轨要到**第一次按住说话**时才发布，那一下比原来多一次协商。
    /// 「可以开口了」的绿灯看的是引擎真在采集（`CCAudioSessionPolicy.isCapturing`），
    /// 所以慢的那一下不会丢字，只是等得久一点。
    func connectWithoutMic() async {
        guard !session.isConnected else {
            CCDiagLog.shared.write("CCRooms", "\(name) 不连：已经是「连着」（\(session.room.connectionState)）")
            return
        }
        let started = Date()
        func ms() -> Int { Int(Date().timeIntervalSince(started) * 1000) }
        CCDiagLog.shared.write("CCRooms", "\(name) 开始连接（取 token → room.connect）")
        do {
            let r = try await CloseCrabTokenSource(room: name, isLocal: isLocal).fetch(TokenRequestOptions())
            let forceRelay = isLocal ? false : CCStore.forceRelay
            let connectOptions = ConnectOptions(iceTransportPolicy: forceRelay ? .relay : .all)
            CCDiagLog.shared.write("CCRooms", "\(name) 拿到 token（\(ms())ms），连 \(r.serverURL.host() ?? "?")\(forceRelay ? " [ice=relay]" : "")")
            try await session.room.connect(url: r.serverURL.absoluteString, token: r.participantToken,
                                           connectOptions: connectOptions)
            connectFailure = nil
            authRetryBlocked = false
            CCDiagLog.shared.write("CCRooms", "\(name) 连上（共 \(ms())ms）")
        } catch {
            connectFailure = error
            authRetryBlocked = !isLocal && (error as? CCTokenError)?.shouldRetry == false
            CCDiagLog.log("CCRooms", "\(name) 连接失败：\(error.localizedDescription)（\(CCDiagLog.describe(error))，\(ms())ms）")
        }
        scheduleRefresh()
    }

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

/// 「这个房间里谁会出声」的单一定义。
///
/// 放在 `Session` 上而不是 `CCRoomSlot` 上，是因为**分页里的每个 `AgentView`
/// 拿到的是自己那一页的 `Session`，拿不到对应的槽位**。从 `rooms.active` 取的话，
/// 每一页画的都会是当前页的数据 —— 横滑过去还没切完的那一帧就穿帮了。
///
/// 判据是 `kind == .agent`：语音助手和本体旁路的 token 都签了
/// `with_kind("agent")`，一条抓俩；房间里的真人是 `.standard`，不会被算进来。
extension Session {
    var ccBotParticipants: [Participant] {
        room.remoteParticipants.values.filter { $0.kind == .agent }
    }

    var ccBotAudioTracks: [any AudioTrack] {
        ccBotParticipants
            .flatMap(\.audioTracks)
            .compactMap { $0.track as? (any AudioTrack) }
    }

    /// 这一路在不在出声。语义状态优先，旁路退回服务端的活跃说话人检测。
    var ccIsSpeaking: Bool {
        if case .speaking = agent.agentState { return true }
        return ccBotParticipants.contains(where: \.isSpeaking)
    }
}

/// 多房间连接层 —— **同时连着好几个房间，话筒一次只给一个**。
///
/// ## 它解决什么
///
/// 在它之前，app 一次只能连一个房间：切房间 = 挂断当前的再拨下一个，
/// 所以要等一两秒，而且另一个房间说话你根本听不见。
/// 现在几条线同时通着，切换只是把话筒挪一下，是瞬间的。
///
/// ## 为什么不用改那 19 处读全局连接对象的界面
///
/// 关键取巧：**环境里始终只注入一个 `Session`，只不过它来自「当前选中的槽位」。**
/// 所有既有界面照常从环境里读，一行都不用动；切房间时换的是注入的那个对象，
/// SwiftUI 自己会重建订阅。真正要感知「有好几个房间」的只有顶部那排方块，
/// 它直接观察 `slots`。
///
/// ## 麦克风只有一份
///
/// 全进程只有一个音频采集设备。**任何时刻最多一个槽位开麦** —— 切换时先把旧的
/// 关掉再说。这样永远不存在两条本地音轨同时采集，绕开了那个我没法离线验证的
/// 「同一个麦克风能不能挂多条轨」的问题。
///
/// 播放那一头相反：音频引擎是进程级一份，各房间的远端轨**自动混进同一路输出**，
/// 所以「都听得见」这件事不用写一行代码。
@MainActor
@Observable
final class CCRooms {
    private(set) var slots: [CCRoomSlot] = []
    /// 话筒现在对着谁。空串 = 还没选。
    private(set) var activeName: String = ""
    /// 正在连接中的房间名，用来在界面上转圈。
    private(set) var connecting: Set<String> = []

    var active: CCRoomSlot? { slots.first { $0.name == activeName } }
    var isAnyConnected: Bool { slots.contains { $0.session.isConnected } }

    private let config = CloseCrabConfig.shared

    // MARK: 断线重连（规则见 `CCReconnectPolicy`）

    /// 用户的意图：按过「开始」、还没按「挂断」。**重连只看这个，不看界面在哪一页。**
    private(set) var wantConnected = false
    /// 每个房间最多一条重连循环。带个 id —— `kick()` 会换掉旧循环，
    /// 旧循环收尾时只能清自己那一格，不能把新换上的清掉。
    private var reconnectTasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    /// 每个房间的重连进度：已经失败几次、下一次什么时候试。界面拿它显示「正在重连」。
    /// 循环结束（连上 / 挂断 / 房间移除）时清掉。
    private(set) var retryStatus: [String: (failures: Int, nextAt: Date)] = [:]
    /// 网络从「没有」变成「有」的那一刻立刻重连，不等退避。
    private let pathMonitor = NWPathMonitor()
    private var pathSatisfied = true
    /// 当前网络出口的指纹（可用接口的类型＋名字）。变了 ＝ 换了网（Wi-Fi ↔ 蜂窝等），也要踢一下。
    private var pathSignature = ""

    // MARK: 连着但不通（规则见 `CCReconnectPolicy` 的「连着但不通」一节，2026-12-19）

    /// 每个房间的探活记账。
    private var liveness: [String: CCReconnectPolicy.Liveness] = [:]
    /// 正在探的房间，同一个房间不叠着探。
    private var probing: Set<String> = []
    /// App 在不在前台 —— 决定探活间隔。`CCRootView` 跟着 scenePhase 喂进来。
    private var foreground = true
    private var livenessLoop: Task<Void, Never>?
    /// 前台时当前房间每 30 秒补拉一次聊天记录（`CCReconnectPolicy.foregroundSyncSeconds`）。
    private var foregroundSyncLoop: Task<Void, Never>?
    /// 每个房间上一次因为「属性不通」强制重进的时刻。
    private var stateForcedAt: [String: Date] = [:]

    init() {
        activeName = config.room
        sync()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            let sig = path.availableInterfaces.map { "\($0.type)-\($0.name)" }.joined(separator: ",")
            Task { @MainActor in self?.networkChanged(satisfied: ok, signature: sig) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "cc.reconnect.path"))
        startLivenessLoop()
        startForegroundSyncLoop()
        // 勾选变了就增删槽位。用 `objectWillChange` 而不是盯具体字段：
        // 勾选、当前房间、服务端名单三者都会影响 onlineRooms，盯一个会漏。
        //
        // ⚠️ **那个 `Task` 跳跃是承重的，不是为了 actor 隔离才加的。**
        // `objectWillChange` 顾名思义是在值**改变之前**发的 —— 在 sink 里直接读
        // `config.onlineRooms` 拿到的是**旧值**，于是刚勾上的房间要等下一次
        // 无关变更才被建出来。表现是「勾了没反应，再随便点一下它才出现」。
        // 丢进 Task 推到下一个 runloop tick，那时新值已经写进去了。
        // ⚠️ 从「订阅 config.objectWillChange」换成了显式回调。
        //    原来那条要 `Task` 跳一拍才拿得到新值（objectWillChange 是
        //    「即将改变」）；`didSet` 回调触发时值已经是新的，**不用跳**。
        //    而且范围收窄了：改背景图、拨震动开关不会再来跑一遍 sync()。
        config.onSelectionChanged = { [weak self] in self?.sync() }
        config.onAuthChanged = { [weak self] in self?.handleAuthChanged() }
        // 语音处理是全局设置，但每个房间有自己的麦克风轨 —— 这里一处订阅、
        // 扇给全部槽位。比「每个 AudioOptions 各订一份」少 N-1 个订阅者，
        // 而且新建的槽位不会漏（它的初值本来就从 CCStore 读）。
        config.onVoiceProcessingChanged = { [weak self] mode in
            self?.slots.forEach { $0.audioOptions.apply(mode) }
        }
        #if os(macOS)
            CCLocalStack.shared.onChanged = { [weak self] in self?.sync() }
            CCLocalStack.shared.onSecretChanged = { [weak self] in self?.reconnectLocalIfNeeded() }
            Task { await CCLocalStack.shared.probe() }
        #endif
    }

    // MARK: - 槽位增删

    /// 让槽位和「勾了哪几个在线」对齐。多退少补，已有的原样保留 ——
    /// **不能整份重建**，那会把正连着的房间也挂掉重连。
    func sync() {
        // 增删排的决定全在 `CCRoomSelection.planSlots` 里 —— 纯函数，已离线测过。
        // 这儿只负责按计划动手：建连接、断连接、重排。
        var want = config.onlineRooms
        var localName: String?
        #if os(macOS)
            let onlineAll = Set(CCStore.rooms + CCRoomDirectory.shared.rooms.map(\.name))
            localName = CCLocalStack.shared.activeRoomName(excluding: onlineAll)
            want = CCLocalStackRules.mergeWant(online: want, localRoom: localName)
        #endif
        let targetActive = want.contains(activeName) ? activeName : config.room
        let plan = CCRoomSelection.planSlots(
            current: slots.map(\.name),
            want: want,
            active: targetActive
        )
        guard !plan.toAdd.isEmpty || !plan.toRemove.isEmpty
            || plan.order != slots.map(\.name) || plan.active != activeName
        else { return }      // 没变化就别动，免得白触发一轮界面刷新
        CCDiagLog.shared.write("CCRooms", "名单：加 \(plan.toAdd) 减 \(plan.toRemove) 顺序 \(plan.order) 当前 \(plan.active)")

        // 先补。如果已经有房间连着，新勾的也立刻连上 —— 否则用户勾完要等下次
        // 点连接才生效，中间那段方块是灰的，看着像坏了。
        let shouldConnect = isAnyConnected
        for name in plan.toAdd {
            let isLocal = (name == localName)
            let slot = CCRoomSlot(name: name, isLocal: isLocal)
            slot.onConnectionLost = { [weak self, weak slot] in
                guard let self, let slot else { return }
                CCDiagLog.log("CCReconnect", "\(slot.name) 断线（SDK 已放弃自带重连）")
                self.scheduleReconnect(slot)
            }
            slot.onStuckReconnecting = { [weak self, weak slot] in
                guard let self, let slot else { return }
                self.forceRejoin(slot, reason: "卡在连接 / 重连")
            }
            // 活脸的「叮」：**只接这一处**。只在当前房间响 —— 隔壁房间的 bot 等你，
            // 方块上的脸会瞪大＋问号，但不该打断你正在听的这一个。
            slot.botStatus.onBoot = { [weak slot] in
                slot?.feed.sync(reason: "bot 重启过")
                slot?.botStatus.rescan(force: true)
            }
            slot.botStatus.onStateStale = { [weak self, weak slot] log in
                guard let self, let slot else { return }
                self.recoverStateChannel(slot, log: log)
            }
            slot.botStatus.onFaceEvent = { [weak self, weak slot] ev in
                guard let self, let slot else { return }
                CCFaceChime.shared.note(ev, room: slot.name, isActiveRoom: slot.name == self.activeName)
            }
            slots.append(slot)
            if shouldConnect || (isLocal && wantConnected) { connect(slot) }
        }

        // 再退。断开要等它真的断干净再丢引用，直接 removeAll 的话
        // Session 没人持有、end() 那个 Task 可能还没跑完就被回收。
        let removing = slots.filter { plan.toRemove.contains($0.name) }
        for slot in removing {
            Task {
                // ⭐ **先闭麦再断开。** 这一句是 2026-09-22 补的，补的是一处**不对称**：
                //
                //   连接那条路显式做了「SDK 开了麦 → 我们按回去」
                //     （`connectAwait` 里的 `enforceMutedAfterConnect`）
                //   退出那条路**没有对应的「先按回去再走」** —— 直接 `end()`。
                //
                // ## 现象（Chris 2026-09-22 10:19，三步确定性复现）
                //
                //   只连 bunny        → 灯不亮
                //   加上 jarvis       → **灯亮**
                //   退出 jarvis       → **灯还亮**
                //
                // 第三步是关键：**扰动停止之后没有自愈**。
                // 纯时序问题会自愈（下一次状态重算就按回去了），
                // 这个不会 ⇒ 不是时序，是**状态没被撤销**。
                //
                // ⇒ 采集设备是全进程唯一的，而 `setMicrophone` 是每房间的。
                //   带着一条还 enabled 的麦克风轨直接 `end()`，
                //   那一份在 SDK 的计数里可能减不掉 —— 于是全局录音停不下来。
                //
                // ⚠️ SDK 那层的计数实现我看不到，所以这是**对症不是对因**。
                //   但「拆的时候撤销装的时候做过的事」这条本身就该成立，
                //   不需要等真因也该补。
                _ = try? await slot.session.room.localParticipant.setMicrophone(enabled: false)
                await slot.session.end()
            }
        }
        for name in plan.toRemove { cancelReconnect(name) }
        slots.removeAll { plan.toRemove.contains($0.name) }

        slots.sort { (plan.order.firstIndex(of: $0.name) ?? 0) < (plan.order.firstIndex(of: $1.name) ?? 0) }
        if activeName != plan.active { activeName = plan.active }
    }

    // MARK: - 连接

    /// 把所有在线房间都连上。启动页那颗按钮走这里。
    func startAll() async {
        CCDiagLog.shared.write("CCRooms", "开始：连全部勾选的房间（\(config.onlineRooms)）")
        #if os(iOS) || os(visionOS)
            // 若此前点过「挂断全部」，先按用户开关恢复音频会话 / NowPlaying / 耳机模式 / 后台挂麦，再连房间。
            CCAudioSessionPolicy.shared.resumeFromDisconnect()
        #endif
        wantConnected = true
        sync()
        for slot in slots where !slot.isLocal && slot.authRetryBlocked {
            slot.clearConnectFailure(unblockAuth: true)
        }
        // 并发连，不要一个个排队 —— 六个房间串行连，最后一个要等到天荒地老。
        await withTaskGroup(of: Void.self) { group in
            for slot in slots where !slot.session.isConnected {
                group.addTask { await self.connectAwait(slot) }
            }
        }
    }

    func endAll() async {
        // 先撤意图、停掉所有重连循环 —— 否则挂断途中某个循环醒来，又把房间连回去。
        CCDiagLog.shared.write("CCRooms", "挂断全部（\(slots.map(\.name))）")
        wantConnected = false
        for name in Array(reconnectTasks.keys) { cancelReconnect(name) }
        liveness.removeAll()
        // 先清「连接中」：挂断发生在某个房间还在连的途中时，
        // 那个名字会永远留在集合里，方块上的转圈就再也停不下来。
        connecting.removeAll()
        // 1. 先停掉正在录的语音段和本地回复播放
        for slot in slots where slot.voiceNote.phase.isHeld {
            slot.voiceNote.cancel()
        }
        CCLiveTimeshift.shared.jumpToLatest()
        if CCLocalReplyPlayer.shared.room != nil { CCLocalReplyPlayer.shared.stop() }
        // 2. 退出独占音频 / 无手模式一的实际占用（保留用户开关，重连再恢复）：
        //    退出 CCHeadsetMute（取消系统静音）、停 CCBackgroundMic、撤 NowPlaying 与远程命令。
        #if os(iOS) || os(visionOS)
            CCAudioSessionPolicy.shared.prepareDisconnect()
        #endif
        // 3. 逐房闭麦并断开连接，让 LiveKit 音频引擎真正停下来
        for slot in slots {
            _ = try? await slot.session.room.localParticipant.setMicrophone(enabled: false)
            await slot.session.end()
            slot.session.restoreMessageHistory([])
        }
        // 4. 引擎停掉后交还音频会话（setActive false + .notifyOthersOnDeactivation），把音频还给别的 App
        #if os(iOS) || os(visionOS)
            CCAudioSessionPolicy.shared.releaseForDisconnect()
        #elseif os(macOS)
            await CCMacMicRelease.dropAlwaysPrepared(reason: "挂断全部")
        #endif
    }

    /// 闲置休眠（`CCIdleSleep`，iOS）：断开所有房间，**不触发重连**。
    ///
    /// 跟 `endAll` 的差别：不清 SDK 的消息历史（醒来接着用，聊天页的仓库本来也不在那儿），
    /// 断之前先闭麦（同 `sync()` 退房那条路的理由：带着 enabled 的麦克风轨直接 `end()`，全局录音可能停不下来）。
    /// `wantConnected` 置假在最前面 —— `end()` 会让 `onConnectionLost` 触发，靠它挡掉重连；
    /// 锁屏实时活动也跟着它结束（`CCLiveActivityPolicy.lifecycle`）。
    func suspendForIdle() async {
        wantConnected = false
        for name in Array(reconnectTasks.keys) { cancelReconnect(name) }
        liveness.removeAll()
        connecting.removeAll()
        for slot in slots {
            _ = try? await slot.session.room.localParticipant.setMicrophone(enabled: false)
            await slot.session.end()
        }
        CCDiagLog.log("CCRooms", "闲置休眠：\(slots.count) 个房间已断开")
    }

    /// 从闲置休眠回来（回前台）：照「开始」那条路把勾选的房间全连上。
    /// bot 那张嘴进房时聊天页自己补拉挂起期间的记录（`CCChatFeed.observe` / `CCChatSync.observe`）。
    func resumeFromIdle() async {
        CCDiagLog.log("CCRooms", "从闲置休眠恢复：重连全部房间")
        await startAll()
    }

    private func connect(_ slot: CCRoomSlot) {
        Task { await connectAwait(slot) }
    }

    private func connectAwait(_ slot: CCRoomSlot) async {
        connecting.insert(slot.name)
        // 一律绕开 `session.start()` 那次无条件开麦（见 `CCRoomSlot.connectWithoutMic`）。
        // 原来 iOS 上受「不说话时让出麦克风」开关管，关掉走 start()；开关 2026-12-16 删了，固定绕开。
        await slot.connectWithoutMic()
        // 保险：万一 SDK 在连上那一刻还是开了麦，按回去
        // （靠监听连接状态拦不住，见 CCMicPolicy.enforceMutedAfterConnect）。
        await slot.micPolicy.enforceMutedAfterConnect()
        #if os(iOS) || os(visionOS)
            await CCAudioSessionPolicy.shared.dropAlwaysPrepared(reason: "连上 \(slot.name)")
        #elseif os(macOS)
            await CCMacMicRelease.dropAlwaysPrepared(reason: "连上 \(slot.name)")
        #endif
        // ⭐ 再过一次总闸。**上面那句只按住了这一个房间** ——
        //    而 SDK 在每条 session 连上时都会开一次麦（`Session.swift:287`），
        //    并发连多个房间时，别人那一下可能刚好落在这一句之后。
        //    总闸是幂等的，多跑一次不花什么。
        enforceGlobalMic(foreground: true)
        connecting.remove(slot.name)
        CCDiagLog.shared.write("CCRooms", "\(slot.name) 连接流程结束：\(slot.session.isConnected ? "连着" : (slot.authRetryBlocked ? "鉴权被拒，停止自动重试" : "没连上 → 交给重连循环"))"
            + " \(CCDiagLog.roomState(slot.session.room, bot: CCVoiceNoteRules.speakerIdentity(room: slot.name)))")
        // 没连上（网络不通、取 token 失败）：交给重连循环；403 等鉴权被拒不自动重试。
        if !slot.session.isConnected, !slot.authRetryBlocked { scheduleReconnect(slot) }
    }

    // MARK: - 断线重连

    /// 给这个房间起一条重连循环（已经有了就什么都不做）。
    ///
    /// 循环一直跑到：连上了 / 用户挂断了 / 房间被移除了。**没有次数上限。**
    /// `immediate`：第一次不等退避直接试 —— 回前台、网络恢复时用。
    func scheduleReconnect(_ slot: CCRoomSlot, immediate: Bool = false) {
        let name = slot.name
        // 必须还在名单里：退掉一个房间时 `sync()` 会异步 `end()` 它，
        // 那一下同样触发「断线」回调 —— 不挡的话，刚退掉的房间会被自己连回来。
        guard wantConnected, reconnectTasks[name] == nil, !slot.authRetryBlocked,
              slots.contains(where: { $0 === slot }) else {
            // 「决定不重连」的原因（诊断日志，12-21）
            let why = !wantConnected ? "用户没在连（挂断 / 闲置休眠）"
                : slot.authRetryBlocked ? "鉴权被拒，等待重新配对"
                : reconnectTasks[name] != nil ? "已有重连循环在跑" : "房间已不在名单"
            CCDiagLog.shared.write("CCReconnect", "\(name) 不起新的重连循环：\(why)")
            return
        }
        let id = UUID()
        let task = Task { [weak self, weak slot] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self, let slot, self.slots.contains(where: { $0 === slot }) else { break }
                #if os(macOS)
                    if slot.isLocal {
                        await CCLocalStack.shared.probe()
                        guard CCLocalStack.shared.isRunning(room: name) else {
                            CCDiagLog.shared.write("CCReconnect", "\(name) 本机服务已停止，停止重连")
                            break
                        }
                    }
                #endif
                if !(immediate && attempt == 0) {
                    let wait = CCReconnectPolicy.delay(attempt: attempt)
                    self.retryStatus[name] = (attempt, Date().addingTimeInterval(wait))
                    CCDiagLog.log("CCReconnect", "\(name) \(Int(wait)) 秒后第 \(attempt + 1) 次重连")
                    try? await Task.sleep(for: .seconds(wait))
                    if Task.isCancelled { break }
                }
                // 睡醒再判一次：这段时间里用户可能挂断了，SDK 也可能自己连回来了。
                guard CCReconnectPolicy.shouldRetry(
                    wantConnected: self.wantConnected,
                    isConnected: slot.session.isConnected,
                    inFlight: self.connecting.contains(name)
                ) else {
                    let why = !self.wantConnected ? "用户没在连"
                        : slot.session.isConnected ? "已经是「连着」（\(slot.session.room.connectionState)）" : "正在连"
                    CCDiagLog.shared.write("CCReconnect", "\(name) 重连循环收手（第 \(attempt + 1) 次前）：\(why)")
                    break
                }
                await self.connectAwait(slot)
                if slot.session.isConnected {
                    CCDiagLog.log("CCReconnect", "\(name) 第 \(attempt + 1) 次重连成功")
                    break
                }
                if slot.authRetryBlocked {
                    CCDiagLog.log("CCReconnect", "\(name) 第 \(attempt + 1) 次重连遭鉴权拒绝，停止自动重试")
                    break
                }
                CCDiagLog.shared.write("CCReconnect", "\(name) 第 \(attempt + 1) 次重连没连上")
                attempt += 1
            }
            // 只清自己那一格：`kick()` 可能已经换上了新循环。
            if let self, self.reconnectTasks[name]?.id == id {
                self.reconnectTasks[name] = nil
                self.retryStatus[name] = nil
            }
        }
        reconnectTasks[name] = (id, task)
    }

    /// 这个房间头像上那颗小圆点该是什么颜色。
    func presence(for slot: CCRoomSlot) -> CCPresenceDot {
        CCPresenceDot.derive(
            wantConnected: wantConnected,
            phase: slot.presencePhase,
            botPresent: slot.botPresent,
            quality: slot.presenceQuality
        )
    }

    private func cancelReconnect(_ name: String) {
        reconnectTasks[name]?.task.cancel()
        reconnectTasks[name] = nil
        retryStatus[name] = nil
    }

    /// 「现在很可能连得上」—— 回前台、网络恢复 / 切换时调。
    ///
    /// 对每个断着的房间：掐掉正在睡退避的那条循环，立刻重试一次。
    /// 正在连的不碰。
    ///
    /// **「连着」的也要问一句**（2026-12-19）：原来这里只踢 `!isConnected` 的，
    /// 而 12-19 bunny 那次房间一直自称连着 —— Chris 回前台两次都没把它踢醒，只能划掉 App。
    /// 现在连着的房间各探一次活，不通的按探活规则强制重进。
    func kick(reason: String) {
        #if os(macOS)
            Task { await CCLocalStack.shared.probe() }
        #endif
        guard wantConnected else {
            CCDiagLog.shared.write("CCReconnect", "不踢（\(reason)）：用户没在连")
            return
        }
        CCDiagLog.shared.write("CCReconnect", "踢一下（\(reason)）："
            + slots.map { "\($0.name)=\($0.session.room.connectionState)\(connecting.contains($0.name) ? "/连接中" : "")" }.joined(separator: " "))
        for slot in slots where !slot.session.isConnected && !connecting.contains(slot.name) && !slot.authRetryBlocked {
            CCDiagLog.log("CCReconnect", "\(slot.name) 立刻重连（\(reason)）")
            cancelReconnect(slot.name)
            scheduleReconnect(slot, immediate: true)
        }
        for slot in slots where slot.session.isConnected {
            slot.botStatus.rescan(force: true)
        }
        probeAll(reason: reason)
    }

    private func networkChanged(satisfied: Bool, signature: String) {
        defer {
            pathSatisfied = satisfied
            if satisfied { pathSignature = signature }
        }
        let reason = CCReconnectPolicy.networkKickReason(
            wasSatisfied: pathSatisfied, satisfied: satisfied,
            oldSignature: pathSignature, newSignature: signature
        )
        if satisfied != pathSatisfied || (satisfied && signature != pathSignature) {
            CCDiagLog.shared.write("CCReconnect", "网络 \(satisfied ? "通" : "断") 出口=[\(signature)] → \(reason ?? "不踢")")
        }
        if let reason { kick(reason: reason) }
    }

    /// App 前后台切换（`CCRootView` 跟着 scenePhase 调）。只影响探活间隔；
    /// 回前台那一下的「立刻探」走 `kick`。
    func setForeground(_ fg: Bool) {
        if fg != foreground { CCDiagLog.shared.write("CCRooms", fg ? "App 回到前台（active）" : "App 离开前台（inactive / background）") }
        foreground = fg
    }

    /// 丢掉这个房间现在的会话，全新进房。卡住看门狗和探活两条路共用。
    ///
    /// `end()` 让 `isConnected` 落到 false，`onConnectionLost` 随之起重连循环；
    /// 这里再补一次 immediate，循环已在就被 `scheduleReconnect` 自己挡掉，不会重复。
    /// `end()` 本身也给个上限：它要是也挂住了，至少把日志留下，等卡住看门狗下一轮再来。
    func forceRejoin(_ slot: CCRoomSlot, reason: String) {
        guard wantConnected, slots.contains(where: { $0 === slot }) else {
            CCDiagLog.shared.write("CCReconnect", "\(slot.name) 不强制重进（\(reason)）：\(wantConnected ? "房间已不在名单" : "用户没在连")")
            return
        }
        CCDiagLog.log("CCReconnect", "\(slot.name) 强制重进（\(reason)）")
        Task { @MainActor in
            let gate = CCProbeGate()
            let ended: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                Task { @MainActor in
                    await slot.session.end()
                    if gate.claim() { cont.resume(returning: true) }
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(CCReconnectPolicy.probeHardTimeout))
                    if gate.claim() { cont.resume(returning: false) }
                }
            }
            CCDiagLog.shared.write("CCReconnect", "\(slot.name) 旧会话\(ended ? "已断开" : "断开超时")，立刻重连")
            if !ended { CCDiagLog.log("CCReconnect", "\(slot.name) 断开旧会话 \(Int(CCReconnectPolicy.probeHardTimeout)) 秒没返回") }
            self.scheduleReconnect(slot, immediate: true)
        }
    }

    // MARK: - 探活

    /// 不再有定时探活节拍（Chris 12-19：别定期探，省电）；只靠事件：回前台 / 换网 / 切到房间。
    private func startLivenessLoop() {
        livenessLoop?.cancel()
        livenessLoop = nil
    }

    /// 只拉当前房间、只在前台：别的房间切过去时会补拉。补拉走 RPC，属性那一路断了也管用。
    private func startForegroundSyncLoop() {
        foregroundSyncLoop?.cancel()
        foregroundSyncLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CCReconnectPolicy.foregroundSyncSeconds))
                guard let self, !Task.isCancelled else { return }
                guard self.foreground, self.wantConnected, let slot = self.active, slot.session.isConnected else { continue }
                slot.feed.sync(reason: "前台定时")
            }
        }
    }

    /// 数据包通、属性不通：探活探不出来（RPC 是通的），只能全新进房。
    private func recoverStateChannel(_ slot: CCRoomSlot, log: String) {
        guard slot.session.isConnected, !connecting.contains(slot.name) else { return }
        let now = Date()
        guard CCReconnectPolicy.mayForce(lastForceAt: stateForcedAt[slot.name], now: now) else {
            CCDiagLog.log("CCReconnect", "\(slot.name) 收到 \(log) 的数据包但没收到它的状态；刚重进过，先不重进")
            return
        }
        stateForcedAt[slot.name] = now
        forceRejoin(slot, reason: "收到 \(log) 的数据包但没收到它的状态，属性这一路断了")
    }

    /// 给每个「连着」的房间探一次活。各房间并发、互不等待。
    func probeAll(reason: String) {
        guard wantConnected else { return }
        for slot in slots { probe(slot, reason: reason) }
    }

    private func probe(_ slot: CCRoomSlot, reason: String) {
        let name = slot.name
        guard CCReconnectPolicy.shouldProbe(
            wantConnected: wantConnected,
            phaseConnected: slot.session.room.connectionState == .connected,
            inFlight: probing.contains(name) || connecting.contains(name)
        ) else {
            let why = !wantConnected ? "用户没在连"
                : probing.contains(name) ? "上一次还在探" : connecting.contains(name) ? "正在连"
                : "连接阶段 \(slot.session.room.connectionState)（不是 connected，归断线重连 / 卡住看门狗管）"
            CCDiagLog.shared.write("CCReconnect", "\(name) 不探活（\(reason)）：\(why)")
            return
        }
        probing.insert(name)
        Task { @MainActor [weak self, weak slot] in
            defer { self?.probing.remove(name) }
            while !Task.isCancelled {
                guard let self, let slot, self.wantConnected,
                      self.slots.contains(where: { $0 === slot }) else { return }
                let outcome = await slot.probeLiveness()
                var book = self.liveness[name] ?? CCReconnectPolicy.Liveness()
                let now = Date()
                let lastForce = book.lastForceAt
                let action = book.record(outcome, now: now)
                self.liveness[name] = book
                var note = ""
                if outcome == .dead, action == CCReconnectPolicy.ProbeAction.none, let lastForce {
                    note = "；不重进：距上次强制重进 \(Int(now.timeIntervalSince(lastForce))) 秒 < \(Int(CCReconnectPolicy.minForceGap)) 秒保护"
                } else if outcome == .inconclusive {
                    note = "；说不清（对端忙 / 限流），不算不通"
                }
                CCDiagLog.shared.write("CCReconnect", "\(name) 探活记账（\(reason)）：\(outcome) → \(action) 连续不通 \(book.failures)\(note)")
                switch action {
                case .none:
                    return
                case .reprobeSoon:
                    CCDiagLog.log("CCReconnect", "\(name) 探活没回音（\(reason)），\(Int(CCReconnectPolicy.probeRetryGap)) 秒后再探")
                    try? await Task.sleep(for: .seconds(CCReconnectPolicy.probeRetryGap))
                case .forceRejoin:
                    self.forceRejoin(slot, reason: "连着但不通：探活连续 \(CCReconnectPolicy.probeFailuresToForce) 次没回音（\(reason)）")
                    return
                }
            }
        }
    }

    // MARK: - 切换 / 静音

    /// 把话筒切给某个房间。**不重连** —— 房间本来就连着。
    ///
    /// 切之前先把旧房间的麦克风关掉：全进程只有一个采集设备，
    /// 两个槽位同时开麦是没定义的状态。
    func activate(_ name: String) {
        guard name != activeName, slots.contains(where: { $0.name == name }) else { return }
        let previous = active
        CCDiagLog.shared.write("CCRooms", "切房间 \(activeName) → \(name)")
        let targetSlot = slots.first(where: { $0.name == name })
        activeName = name
        if targetSlot?.isLocal != true {
            config.room = name          // 让抽屉、启动页那些读 config.room 的地方跟上
        }
        // 切到这个房间时顺手探一下活并强制校准 bot 状态属性，避免切回来还停在旧 wait 选项卡。
        if let slot = slots.first(where: { $0.name == name }) {
            if slot.session.isConnected { slot.botStatus.rescan(force: true) }
            slot.feed.sync(reason: "切到这个房间")
            probe(slot, reason: "切到这个房间")
        }
        _ = previous
        // ⭐ 不再只关「上一个」—— 走总闸，一次把所有不该开的都关掉。
        //    只关上一个在两个房间时就漏：第三个、第四个没人管。
        enforceGlobalMic(foreground: true)
        // ⚠️ **锁屏卡片/耳机按键的归属不在这里改** —— 它跟着 `activeName` 走，
        //    而 `CCShell` 已经在监听那个值了（搜 `CCNowPlaying.shared.attach`）。
        //    在这儿再调一次是同一件事说两遍：这个函数**只管早退那一条路**，
        //    第一次连上时它根本不会被调（`name == activeName` 直接 return），
        //    所以它做不了「唯一入口」，只会变成两个入口里不完整的那个。
    }

    // MARK: - 麦克风总闸

    /// **全进程只有一个采集设备，所以关麦这件事必须有一个统一的判断。**
    ///
    /// Chris 2026-09-22 10:28：
    /// 「它是不是看见有别的房间在，就不给你真正地关麦？
    ///  谁也不想去关这个还有其他房间在的麦。**这应该有一个统一的 check**，
    ///  看看是不是所有房间都不再用，就把它关了。
    ///  后台的房间默认就是不开麦的，甭管它。
    ///  所有房间即使开着麦，切到后台的时候也马上关上 ——
    ///  **别让它有『后台开麦』这一说**。」
    ///
    /// ## 为什么之前的做法不成立
    ///
    /// 原来是**每个房间各管各的**：
    /// - `connectAwait` 连上之后把**自己**按回去
    /// - `activate()` 切房间时关**上一个**
    /// - 退出时关**要走的那个**（2026-09-22 才补的）
    ///
    /// 每一处单独看都对，**但没有任何一处回答「现在到底该不该录音」** ——
    /// 而采集设备是全局的。三个局部正确的决定凑不出一个全局正确的状态：
    /// 只要有**任何一条**麦克风轨还开着，引擎就继续录，灯就继续亮。
    ///
    /// ⇒ 这就是 Chris 说的「互锁」的实质 —— 不是谁在拦着谁，
    ///   是**没有人在回答那个全局问题**。
    ///
    /// ## 规则（只有一条）
    ///
    /// **只有「当前这个房间」时，麦克风才可能开着；进了后台还得是手动常开的。**
    /// 其余一律关。
    ///
    /// - 后台房间：永远关，不管它自己怎么想
    /// - app 进后台 / 锁屏：当前房间**手动常开**的麦保留，其余全部关
    ///   （按住说话的临时麦、松手后还没落地的尾巴都算临时，照关）。
    ///   Chris 2026-11-30：「手动常开的麦锁屏和切后台都保持开着，其他照旧关」——
    ///   原来是 09-22 定的「没有后台开麦」，锁屏一下 scenePhase 掉到 `.inactive`
    ///   就把常开的麦也断了。
    /// - 当前房间在前台：**不在这里开** —— 开麦是用户按出来的，
    ///   这里只负责「该关的都关掉」，不负责替谁开
    ///
    /// ⚠️ 最后这条很要紧：这个函数是**单向**的（只关不开）。
    /// 双向的话它会跟「按住说话」抢方向盘 —— 用户松手它就给开回去，
    /// 或者反过来。**总闸只管断电，不管谁开灯。**
    func enforceGlobalMic(foreground: Bool) {
        for slot in slots {
            let mayKeep = slot.name == activeName
                && (foreground || slot.micPolicy.isManuallyOn(
                    isMicrophoneEnabled: slot.localMedia.isMicrophoneEnabled))
            guard !mayKeep else { continue }
            Task { [weak slot] in
                guard let slot else { return }
                _ = try? await slot.session.room.localParticipant.setMicrophone(enabled: false)
            }
        }
    }

    func toggleMute(_ name: String) {
        guard let slot = slots.first(where: { $0.name == name }) else { return }
        slot.applyMute(!slot.isMuted)
        // ⛔ 这里原来还有一句 objectWillChange.send()。不需要了 ——
        //    `slot.isMuted` 现在是 @Observable 属性，读它的方块会自己更新，
        //    而不读它的那些不会被打扰。
    }

    private func handleAuthChanged() {
        for slot in slots where !slot.isLocal {
            slot.clearConnectFailure(unblockAuth: true)
        }
        guard wantConnected else { return }
        for slot in slots where !slot.isLocal {
            if slot.session.isConnected {
                forceRejoin(slot, reason: "设备配对已更新")
            } else if !connecting.contains(slot.name) {
                cancelReconnect(slot.name)
                scheduleReconnect(slot, immediate: true)
            }
        }
    }

    #if os(macOS)
        private func reconnectLocalIfNeeded() {
            guard wantConnected else { return }
            for slot in slots where slot.isLocal && !slot.session.isConnected && !connecting.contains(slot.name) {
                cancelReconnect(slot.name)
                scheduleReconnect(slot, immediate: true)
            }
        }
    #endif
}

/// `CCRoomSlot.probeLiveness` 的「谁先到算谁」：RPC 结果和硬超时两条路只放行第一条，
/// continuation 只 resume 一次。两条路都在主线程上跑，不用锁。
@MainActor
final class CCProbeGate {
    private var done = false
    func claim() -> Bool {
        if done { return false }
        done = true
        return true
    }
}
