import Combine
import Foundation
import LiveKit
import Observation

/// 单个房间的底层连接、探活与派生镜像（从 `CCRoomSlot` 机械拆出，见 `docs/architecture.md` §4.3.1）。
@MainActor
@Observable
final class CCRoomConnection {
    let name: String
    let isLocal: Bool
    let session: Session
    let localMedia: LocalMedia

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

    @ObservationIgnored var onBeforeRefresh: (() -> Void)?
    @ObservationIgnored var onUpdateSpeaking: (() -> Void)?
    @ObservationIgnored var onBotPresentChanged: ((Bool) -> Void)?
    @ObservationIgnored var onAfterBotPresence: ((Bool) -> Void)?

    init(name: String, isLocal: Bool = false) {
        self.name = name
        self.isLocal = isLocal
        // **token source 绑死这个房间名**，不能像单房间时代那样现读全局当前房间 ——
        // 否则 N 条连接会全部跑去连同一个房间。
        session = Session(
            tokenSource: CloseCrabTokenSource(room: name, isLocal: isLocal),
            options: SessionOptions(
                room: Room(roomOptions: RoomOptions(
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
            // 自己注册 `lk.transcription`（读完整流 ＋ 属性），不用 SDK 默认接收器（R16）
            receivers: []
        )
        localMedia = LocalMedia(session: session)
    }

    /// 开始订阅 `session` 与 `room` 的变更通知（由 `CCRoomSlot` 在挂好刷新回调后调用）。
    func startObserving() {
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
            self.onBeforeRefresh?()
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

        onUpdateSpeaking?()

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
            onBotPresentChanged?(bp)
        }
        onAfterBotPresence?(wasLocReady)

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
