import LiveKit
import Network
import Observation
import SwiftUI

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
                slot?.slashCommands.forceRefresh(reason: "bot 重启过")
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
        #if os(iOS)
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
        #if os(iOS)
            CCAudioSessionPolicy.shared.prepareDisconnect()
        #endif
        // 3. 逐房闭麦并断开连接，让 LiveKit 音频引擎真正停下来
        for slot in slots {
            _ = try? await slot.session.room.localParticipant.setMicrophone(enabled: false)
            await slot.session.end()
            slot.session.restoreMessageHistory([])
        }
        // 4. 引擎停掉后交还音频会话（setActive false + .notifyOthersOnDeactivation），把音频还给别的 App
        #if os(iOS)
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
        #if os(iOS)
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
