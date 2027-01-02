#if os(iOS)

    import AudioToolbox
    import AVFAudio
    import MediaPlayer
    import Observation
    import UIKit

    /// 把 bot 的说话接到**系统的媒体控制**上 —— 锁屏那张卡片、控制中心、
    /// 车机方向盘，以及 Chris 真正要的那个：**捏一下 AirPods 就暂停/继续。**
    ///
    /// Chris 2026-09-22 23:39：
    /// 「那这个控件能跟 iPhone 的那个媒体播放控件连上吗，
    ///  目的就是用我的 AirPods 耳机上面的那个按钮来控制开始和暂停。」
    ///
    /// ## 这一层只做「转接」，不做播放
    ///
    /// 音频是服务端合成后推下来的实时流，暂停必须回一趟服务端
    /// （理由见 `CCPlaybackRemote` 的类型注释）。所以这里收到系统的
    /// 「播放/暂停」之后，转手调的还是那六个 RPC 里的两个。
    ///
    /// ⇒ **捏 AirPods 和点飞书卡片上那颗暂停，走的是同一条路。**
    ///
    /// ## 为什么这件事本来就快成了
    ///
    /// 系统把命令交给谁，看的是「谁是当前的 Now Playing app」，而当选要两个条件：
    ///
    /// | 条件 | 我们的状态 |
    /// |---|---|
    /// | 有一个**激活的、媒体类的、不混音的**音频会话 | ⚠️ 第一版以为 ✅ —— 类别确实是 `.playback`，**但 SDK 那份带着 `.mixWithOthers`，混音的 app 当不了 Now Playing**。2026-09-24 真机上捏耳机没反应，才查出来。已改用 `CCAudioSessionPolicy.nowPlayable`（去掉混音）|
    /// | 注册了 `MPRemoteCommandCenter` 的处理器 | ❌ 一直没有。**这个文件就是补这一块** |
    /// | `Info.plist` 有 `UIBackgroundModes: audio` | ✅ 早就有（为后台收音频开的）|
    ///
    /// ⇒ 当初判断是「三缺一」，**实际是三缺二** —— 只看了 category 没看 options。
    /// 教训写在 `CCAudioSessionPolicy.nowPlayable` 上。
    ///
    /// ## ⚠️ 已知的边界，两条，都没在真机上验过
    ///
    /// **一、开着麦的时候大概率不灵。** 我们按住说话时类别会切成
    /// `.playAndRecord`，那更像「通话」而不是「放音乐」，系统可能把耳机按键
    /// 留给通话控制、不转交给我们。**这不影响主场景** —— 你捏 AirPods 的时刻
    /// 正是 bot 在说、你没在说的时刻，那时候类别就是 `.playback`。
    ///
    /// **二、暂停之后还能不能再捏一下继续，取决于会话有没有被释放。**
    /// `CCAudioSessionPolicy` 在「既不放音也不录音」时会**主动释放**会话
    /// （那是让出麦克风那条修复的一部分）。风险是：暂停 ⇒ 没声音 ⇒ 引擎关播放
    /// ⇒ 会话释放 ⇒ 丢掉 Now Playing ⇒ **能捏停，捏不动继续**。
    ///
    /// **服务端这半边已经查实，结论是：暂停不碰音轨。**
    /// `livekit_out.py` 里那条 `bot-speech` 轨是**连接时发布一次、
    /// 断开才收**（`publish_track` 在 `room.connect` 之后紧接着，
    /// 全文件没有任何 `unpublish`）。而 `player.py` 的 `pause()`
    /// 做的全部事情是 `self._state = PAUSED` —— 只是不再喂帧，
    /// 音轨照样发布着、客户端照样订阅着。
    ///
    /// ⇒ **暂停不是「取消订阅」，只是「这条轨暂时是静音的」。**
    /// 所以它不会通过「音轨没了」这条路去关播放引擎。
    ///
    /// ⚠️ **剩下的未知只有一条**：LiveKit 的引擎会不会因为
    /// 「订阅着但长时间没数据」而自己关掉播放。这条我没查
    /// （要读 SDK 内部的 WebRTC 桥接）。但它的后果被限住了 ——
    /// 最坏是「停太久之后失效」，**不是「一停就失效」**。
    ///
    /// ⇒ 仍然**不预先加「暂停时钉住会话」的开关**：为一个已经缩到
    /// 边角的问题加机制不划算，而多加的机制会在别处发作
    /// （麦克风那条链路刚被这类东西咬过）。等真机上看到再说。
    ///
    /// ⇒ 顺带一条方法论：**「我判断不会」和「我查过不会」差得很远。**
    /// 这条边界原来整条是判断，花了三分钟读服务端代码之后，
    /// 一半变成了事实、另一半的严重性降了一档。查证通常比想象中便宜。
    ///
    /// ## 不编分母（跟服务端同一条规矩）
    ///
    /// 音频还在生成时服务端如实回 `total: null`。这里**不猜一个时长** ——
    /// 改成告诉系统「这是直播流」（`IsLiveStream`），锁屏就不会画一条
    /// 骗人的进度条。跟 `CCPlaybackBar` 里那条注释是同一个理由。
    @MainActor
    @Observable
    final class CCNowPlaying {
        static let shared = CCNowPlaying()
        private init() {}

        /// 最近几条系统命令：收到什么、当时什么状态、结果如何。**诊断页读这个。**
        ///
        /// 2026-09-24 Chris：「耳机按钮暂停好使了，resume 不好使。」
        /// 三种可能 —— 第二下根本没到我们（会话释放、丢了 Now Playing）／
        /// 到了但走的是 play 不是 toggle ／ 到了、发了、服务端回失败 ——
        /// **在没有这行之前长得一模一样：都是「按了没反应」。**
        ///
        /// ⇒ 留最近 4 条而不是 1 条：要看的恰恰是「第一下」和「第二下」的**对比**。
        /// 只留最后一条的话，第二下没到时显示的还是第一下，会被误读成「到了」。
        private(set) var events: [String] = []

        private func log(_ text: String) {
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            let line = "\(f.string(from: Date())) \(text)"
            events = Array(([line] + events).prefix(4))
            print("[CCNowPlaying] \(line)")
            CCDiagLog.shared.write("CCNowPlaying", text)
        }

        /// 命令该转给谁。**弱引用** —— 房间销毁时这里不该把它吊着。
        private weak var target: CCPlaybackRemote?
        /// 同一个房间的槽位：有它就走 `CCLocalReplyPlayer.perform`（本地在放就停本地并同步服务端），
        /// 没有才退回只遥控服务端（2026-12-14 晚，Chris 21:51 之后 —— 本地放着时锁屏 / 耳机原来按了没用）。
        private weak var slot: CCRoomSlot?
        /// 卡片上显示哪个房间。
        private var room = ""
        /// 处理器只注册一次。`MPRemoteCommandCenter` 是全进程单例，
        /// 重复 `addTarget` 会挂出多个处理器 —— 一次按键触发好几回。
        private var wired = false
        /// 封面缓存。`publish` 每次拉完进度都会调（在播时一秒一次），
        /// **每次重画一张 600×600 的图是纯浪费** —— 只在换房间时重做。
        private var artwork: (room: String, art: MPMediaItemArtwork)?

        // MARK: - 挂接

        /// 把系统媒体控制指向某个房间的播放器。
        ///
        /// **由 `CCRooms.activate()` 调** —— 五个房间同时挂着时，
        /// 系统只有一张 Now Playing 卡片，**必须有人决定它属于谁**。
        /// 选「当前房间」而不是「正在说话的房间」：后者会在两个 bot
        /// 交替说话时来回跳，而你捏耳机想控制的永远是你正在听的那个。
        func attach(_ remote: CCPlaybackRemote?, room: String, slot: CCRoomSlot? = nil) {
            wireIfNeeded()
            self.slot = slot
            // 2026-12-08：耳机捏一下 20:20 以后一条命令都到不了，而 attach / publish / clear 原来
            // 都不写 console，「卡片建没建起来」从日志里看不出。这几处一律打进 CCPTTTrace（只在状态变了时）。
            CCPTTTrace.mark("NowPlaying attach 房间=\(room) remote=\(remote != nil) 耳机控制=\(CCAudioSessionPolicy.shared.isExclusiveActive)")
            // 开关关着（混音模式）：wireIfNeeded 刚把命令全 enable 了，按回去，
            // 否则 app 一启动锁屏上又冒出那张空白卡片。
            if !CCAudioSessionPolicy.shared.isExclusiveActive {
                target = remote
                self.room = room
                setSystemControls(false)
                return
            }
            target = remote
            self.room = room
            // 换了房间就立刻按新房间的状态重画一次，别让卡片停在上一个房间上。
            if let remote { publish(from: remote) } else { clear() }
        }

        /// 刷新卡片。**由 `CCPlaybackRemote.refresh()` 每次拉完进度调。**
        ///
        /// ⚠️ 带上调用者本人做校验：五个房间都在轮询，
        /// **只有挂接上的那个有资格改卡片**。不校验的话后台房间会把
        /// 前台房间的卡片覆盖掉，而且是随机哪个先轮询到就听谁的。
        func publish(from remote: CCPlaybackRemote) {
            guard remote === target else { return }
            // 闲置休眠了（`CCIdleSleep`）：卡片已经交还，别被残留的进度回调又画回来。
            guard !CCPlaybackRemote.idleSuspended else { return }
            // 已让给其他 App（微信输入法 / 来电等）：不重写锁屏卡片，免得抢回 Now Playing。
            guard !CCAudioSessionPolicy.shared.isYielded else {
                traceCard("撤（已让给其他 App）")
                clear()
                return
            }
            // 耳机控制关着（混音模式）：本来就当不了卡片主人，别往系统里写一张死卡片。
            guard CCAudioSessionPolicy.shared.isExclusiveActive else {
                traceCard("撤（耳机控制关）")
                clear()
                return
            }

            // 既没在播、也没有可重播的东西 ⇒ 让出卡片。
            //
            // **不赖着不走**：Now Playing 只有一张，我们占着它，用户的
            // 音乐 app 就从锁屏上消失了。没东西可控的时候占着它是耍流氓。
            guard remote.isActive || remote.canReplay else {
                traceCard("撤（没在播也没可重播）")
                clear()
                return
            }
            traceCard("挂着（\(remote.isActive ? (remote.isPaused ? "暂停" : "在播") : "播完可重播")）")

            var info: [String: Any] = [
                MPMediaItemPropertyTitle: room,
                MPMediaItemPropertyArtist: remote.isPaused ? "已暂停，可继续" : "CloseCrab",
                // 暂停时速率必须是 0。**这一位就是锁屏上那颗图标的朝向** ——
                // 不给的话系统按 1 算，暂停之后卡片上还画着「正在播」。
                MPNowPlayingInfoPropertyPlaybackRate: remote.isPaused ? 0.0 : 1.0,
                MPNowPlayingInfoPropertyElapsedPlaybackTime: remote.played,
            ]

            if let total = remote.total, total > 0 {
                info[MPMediaItemPropertyPlaybackDuration] = total
            } else {
                // ⚠️ **不编一个分母。** 服务端在音频还没生成完时如实回 null，
                //    这里跟着如实说「长度未知」。`IsLiveStream` 正是为这个存在的：
                //    锁屏会把进度条换成一个走时的计数器，而不是一条
                //    看起来「快播完了」的假进度。
                info[MPNowPlayingInfoPropertyIsLiveStream] = true
            }

            // 封面：房间头像。见 `CCRoomIcons.artwork`。
            if artwork?.room != room, let img = CCRoomIcons.shared.artwork(for: room) {
                artwork = (room, Self.makeArtwork(img))
            }
            if let art = artwork?.art, artwork?.room == room {
                info[MPMediaItemPropertyArtwork] = art
            }

            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }

        /// ⚠️ **必须是 `nonisolated`。** 这个闭包系统会在**后台线程**调来取图。
        /// 写在 `@MainActor` 类的方法里，Swift 6 会把闭包推断成 MainActor 隔离 ——
        /// 编译照过，**运行时在后台被调用就直接崩**（隔离检查断言）。
        /// 放进 nonisolated 函数里构造，闭包就不带隔离了。`UIImage` 是 Sendable，可以捕获。
        nonisolated private static func makeArtwork(_ img: UIImage) -> MPMediaItemArtwork {
            MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }

        /// 卡片状态变了才记一行（publish 前台 / 在放时每秒一次，原样打会刷屏）。
        private var lastCardTrace = ""
        private func traceCard(_ s: String) {
            guard s != lastCardTrace else { return }
            lastCardTrace = s
            CCPTTTrace.mark("NowPlaying 卡片：\(s)")
        }

        /// 交还卡片。断开连接、或者这个房间彻底没东西可播时调。
        func clear() {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }

        /// 「系统播放控件」开关。关的时候**光清 nowPlayingInfo 不够**：
        ///
        /// Chris 2026-10-05 截图：关掉开关后锁屏上还挂着一张空白播放卡片
        /// （没标题、`--:--`，按钮还能按），重启 app 才消失。因为远程命令
        /// （播放 / 暂停 / 下一首…）还是 enabled、处理器也还挂着 —— 系统据此
        /// 认为我们仍是「可被控制的播放 app」，就留着那张卡。
        /// 所以关：清信息 ＋ 把注册过的命令全部 disable；开：重新 enable，
        /// 下一次进度轮询的 `publish` 会把卡片画回来。
        func setSystemControls(_ on: Bool) {
            CCPTTTrace.mark("NowPlaying 系统控件 \(on ? "开" : "关")")
            if on { wireIfNeeded() }
            let c = MPRemoteCommandCenter.shared()
            for cmd in [c.togglePlayPauseCommand, c.playCommand, c.pauseCommand,
                        c.stopCommand, c.nextTrackCommand, c.previousTrackCommand,
                        c.skipForwardCommand, c.skipBackwardCommand] + Self.observeOnlyCommands(c).map({ $0.0 }) {
                cmd.isEnabled = on
            }
            if !on {
                clear()
            } else if let target {
                publish(from: target)
            }
        }

        // MARK: - 注册处理器

        /// ⚠️ **不需要 `beginReceivingRemoteControlEvents()`。**
        /// 那个是给老的 `UIResponder.remoteControlReceived` 那条路用的；
        /// `MPRemoteCommandCenter` 自己就是注册动作。两条路混着用会重复响应。
        private func wireIfNeeded() {
            guard !wired else { return }
            wired = true

            let center = MPRemoteCommandCenter.shared()

            // ⭐ **AirPods 捏一下发的就是这一条。** 蓝牙耳机、有线耳机的中键、
            //    车机的播放/暂停键，绝大多数都走 toggle 而不是分开的 play/pause。
            //    只注册 play 和 pause 的话，耳机按键会**完全没反应** ——
            //    而那正是 Chris 要的唯一一个交互。
            // ⭐ 2026-12-07 17:56 起（耳机控制开着时）：**捏一下 = 按住说话的开关**——
            //    第一次开始录（等同按下说话条：变绿、震、耳机里一声短提示音），再捏一下结束并发送；
            //    捏两下（nextTrack）＝ 跳过本段（12-14 22:49 起；原来是暂停 / 继续）；捏三下（previousTrack）＝ 重播。
            //    映射是纯函数 `CCVoiceNoteRules.headsetAction`。下面 toggle / play / pause 三条
            //    都是「捏一下」（系统按它以为的播放状态挑一条发，见下面 play / pause 那段），
            //    一律按捏一下解释，不照字面执行。
            center.togglePlayPauseCommand.isEnabled = true
            center.togglePlayPauseCommand.addTarget { [weak self] _ in
                CCInputProbe.shared.remote("toggle", handled: true)
                return self?.headset(.single, via: "toggle") ?? .noActionableNowPlayingItem
            }

            // 锁屏卡片和控制中心上那两颗，是分开的 play / pause。
            // ⭐ **play / pause 都不能照字面执行，必须看服务端的真实状态再决定。**
            //
            //    2026-09-24 真机日志（Chris 捏两下，间隔 3 秒）：
            //        [CCNowPlaying] 6:26:45 pause → ok
            //        [CCNowPlaying] 6:26:48 pause → ok
            //    **第二下系统发的还是 pause**，不是 play、也不是 toggle。
            //
            //    原因：iOS 判断「这个 app 在不在播」**看的是它实际有没有往外出声**，
            //    不看我们填的 `PlaybackRate`。而服务端暂停时 WebRTC 的播放引擎照样
            //    在跑、输出静音 —— 所以在系统眼里我们**永远在播**，耳机每一下都是 pause。
            //
            //    ⛔ 别去设 `MPNowPlayingInfoCenter.playbackState` —— 文档原话
            //    「This property only applies to macOS」，iOS 上设了也白设。
            //    （tommy 第一反应是它，查文档才排除；看属性列表会以为 iOS 也有。）
            //
            //    ⇒ 系统那头的判断改不了，那就让命令自己去问服务端：
            //    pause 按 toggle 处理（停着就继续）；play 只在「停着 / 播完」时动作。
            //    代价：锁屏上那颗按钮的图标可能跟实际状态对不上（它跟着系统的判断走），
            //    但按下去做的事一定是对的 —— **动作对比图标对重要**。
            center.playCommand.isEnabled = true
            center.playCommand.addTarget { [weak self] _ in
                CCInputProbe.shared.remote("play", handled: true)
                return self?.headset(.single, via: "play") ?? .noActionableNowPlayingItem
            }
            center.pauseCommand.isEnabled = true
            center.pauseCommand.addTarget { [weak self] _ in
                CCInputProbe.shared.remote("pause", handled: true)
                return self?.headset(.single, via: "pause") ?? .noActionableNowPlayingItem
            }
            center.stopCommand.isEnabled = true
            center.stopCommand.addTarget { [weak self] _ in
                CCInputProbe.shared.remote("stop", handled: true)
                return self?.route("stop", .stop) ?? .noActionableNowPlayingItem
            }

            // 前后拖。系统给的是**秒数**，而服务端收的是**比例** ——
            // 这里做换算，长度未知时退回固定 15%（跟界面上那两颗同一个值）。
            for (command, sign) in [(center.skipForwardCommand, 1.0),
                                    (center.skipBackwardCommand, -1.0)]
            {
                command.preferredIntervals = [15]
                command.isEnabled = true
                command.addTarget { [weak self] event in
                    CCInputProbe.shared.remote(sign > 0 ? "skipForward" : "skipBackward", handled: true,
                                               detail: "interval=\((event as? MPSkipIntervalCommandEvent)?.interval ?? -1)s")
                    guard let self, let remote = target else {
                        return .noActionableNowPlayingItem
                    }
                    CCIdleSleep.shared.touch(.remoteCommand)
                    let seconds = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
                    if slot != nil { return route(sign > 0 ? "skipForward" : "skipBackward", .seek(sign * seconds)) }
                    let ratio: Double = if let total = remote.total, total > 0 {
                        min(seconds / total, 1)
                    } else {
                        0.15
                    }
                    Task {
                        CCAudioSessionPolicy.shared.reclaimIfYielded(source: "锁屏/耳机(\(sign > 0 ? "快进" : "快退"))")
                        await remote.seek(sign * ratio)
                        self.log("\(sign > 0 ? "skipForward" : "skipBackward") → \(remote.lastError ?? "ok")")
                    }
                    return .success
                }
            }

            // ⭐ **AirPods 双击 → 重播刚才那一段。**
            //
            //    Chris 2026-09-24 06:31：「双击映射成重播。」
            //    AirPods 按两下，系统发的是 `nextTrackCommand`（「下一首」）。
            //    这个 app 没有「下一首」的概念，而「刚才那段没听清，再来一遍」
            //    是最高频的操作 —— 把这个现成的手势借过来用。
            //
            //    ⚠️ 代价：锁屏卡片上如果出现 ⏭ 那颗按钮，点它也是重播。图标和动作
            //    对不上，但这颗按钮原来是关着的（按了没反应更坏），而且真正按它的
            //    场景主要就是耳机。
            //
            //    ⚠️ 没验证过的：锁屏同时启用了 skipForward（前进 15 秒）时，系统
            //    会不会把双击改发成 skipForward。所以两条都打日志 —— 双击后诊断页
            //    「耳机命令」里出现的是 `next` 还是 `skipForward`，一眼就知道。
            // ⭐ 2026-12-14 22:49 起：「下一曲」（AirPods 双击、锁屏 ⏭）＝ 跳过本段（Chris 拍板），
            //    映射在 `CCVoiceNoteRules.headsetAction(.double)`。上面「重播」那段是 09-24 的历史。
            center.nextTrackCommand.isEnabled = true
            center.nextTrackCommand.addTarget { [weak self] _ in
                CCInputProbe.shared.remote("next", handled: true)
                return self?.headset(.double, via: "next") ?? .noActionableNowPlayingItem
            }

            // 三击（上一首）＝ 重播（2026-12-07 17:56 起打开；双击原来的重播挪到这里）。
            center.previousTrackCommand.isEnabled = true
            center.previousTrackCommand.addTarget { [weak self] _ in
                CCInputProbe.shared.remote("previous", handled: true)
                return self?.headset(.triple, via: "previous") ?? .noActionableNowPlayingItem
            }

            // 外设输入日志（Chris 12-22，WorkBuddy 小键盘）：原来没处理的几条命令也挂上，**只记一行、回 commandFailed**，
            // 不做任何动作 —— 媒体键里的快进 / 快退（Consumer 0xB3 / 0xB4）系统会发成 seekForward / seekBackward。
            // 开关关着时 `setSystemControls(false)` 一并 disable（列表里有它们），不会把那张空白卡片招回来。
            for (command, name) in Self.observeOnlyCommands(center) {
                command.isEnabled = true
                command.addTarget { event in
                    CCInputProbe.shared.remote(name, handled: false, detail: Self.eventDetail(event))
                    return .commandFailed
                }
            }
        }

        /// 只为外设输入日志挂的命令（没有原有处理，收到只记一行、回 commandFailed）。
        private static func observeOnlyCommands(_ c: MPRemoteCommandCenter) -> [(MPRemoteCommand, String)] {
            [(c.seekForwardCommand as MPRemoteCommand, "seekForward"),
             (c.seekBackwardCommand as MPRemoteCommand, "seekBackward"),
             (c.changePlaybackPositionCommand as MPRemoteCommand, "changePlaybackPosition"),
             (c.changePlaybackRateCommand as MPRemoteCommand, "changePlaybackRate")]
        }

        /// 命令事件里能带的数（拖到哪、倍速、快进开始 / 结束）。
        private static func eventDetail(_ e: MPRemoteCommandEvent) -> String {
            if let s = e as? MPSeekCommandEvent { return "type=\(s.type == .beginSeeking ? "begin" : "end")" }
            if let p = e as? MPChangePlaybackPositionCommandEvent { return "pos=\(String(format: "%.1f", p.positionTime))s" }
            if let r = e as? MPChangePlaybackRateCommandEvent { return "rate=\(r.playbackRate)" }
            return ""
        }

        // MARK: -

        // MARK: - 耳机手势 → 按住说话 / 播放

        /// 当前房间的按住说话（`CCRootView` 跟 `attach` 一起挂）。
        private weak var voiceNote: CCVoiceNote?
        private var micOn: () -> Bool = { false }

        func attachVoice(_ note: CCVoiceNote?, micOn: @escaping () -> Bool) {
            voiceNote = note
            self.micOn = micOn
        }

        /// 每条遥控命令都打进毫秒日志（CCPTTTrace），再按我们自己的状态机解释。
        ///
        /// ⚠️ 录音期间耳机路由会变（走 HFP / 高质量录音），系统还给不给我们发遥控命令要真机验证；
        /// 收不到的话，`CCVoiceNote` 最长 120 秒也会自己停（兜底）。
        private func headset(_ press: CCVoiceNoteRules.HeadsetPress, via name: String) -> MPRemoteCommandHandlerStatus {
            CCIdleSleep.shared.touch(.remoteCommand)     // 锁屏卡片 / 耳机上的操作 ＝ 用户在关注
            if press == .single, CCHeadsetMute.shared.swallowsRemoteSingle() { return .success }
            let talking = voiceNote?.phase.isHeld ?? false
            if press == .single {
                let cmd: CCVoiceNoteRules.RemoteCommandKind = {
                    switch name {
                    case "play": .play
                    case "pause": .pause
                    case "toggle": .toggle
                    default: .other
                    }
                }()
                if CCExternalMic.shared.active { return externalMicRemote(cmd, via: name, talking: talking) }
                let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
                let outBT = outputs.contains {
                    $0.portType == .bluetoothHFP || $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE
                }
                let outName = outputs.map {
                    $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "")
                }.joined(separator: ",")
                let now = ProcessInfo.processInfo.systemUptime
                let policy = CCAudioSessionPolicy.shared
                let msNew = policy.lastBTNewDeviceUptime.map { max(0, Int(((now - $0) * 1000).rounded())) }
                let msOld = policy.lastBTOldDeviceUptime.map { max(0, Int(((now - $0) * 1000).rounded())) }
                let msRoute = policy.lastRouteChangeUptime.map { max(0, Int(((now - $0) * 1000).rounded())) }
                let awaiting = policy.awaitingBTReconnect
                switch CCVoiceNoteRules.earDetectionFilter(
                    command: cmd,
                    talking: talking,
                    outputIsBluetooth: outBT,
                    outputName: outName,
                    awaitingBTReconnect: awaiting,
                    msSinceNewBTDevice: msNew,
                    msSinceOldBTDevice: msOld,
                    msSinceRouteChange: msRoute
                ) {
                case .allow:
                    CCPTTTrace.mark("入耳检查通过：\(name) 出=\(outName) 等待重连=\(awaiting ? "是" : "否") 距新连=\(msNew.map(String.init) ?? "?")ms")
                case let .ignoreEarResume(reason):
                    CCPTTTrace.mark(reason)
                    log(reason)
                    return .success
                case let .cancelOnEarRemove(reason):
                    CCPTTTrace.mark(reason)
                    log(reason)
                    voiceNote?.releaseCancelled()
                    return .success
                }
            }
            let action = CCVoiceNoteRules.headsetAction(press, talking: talking)
            CCPTTTrace.mark("遥控命令 \(name)（\(press)）→ \(action)")
            log("\(name) → \(action)")
            switch action {
            case .startTalking:
                guard let note = voiceNote else { return .noActionableNowPlayingItem }
                // 「开始录」那一声挪到 CCVoiceNote 真正开录的那一刻（CCPTTSound.live），这里不再先响 ——
                // 原来这里一响用户就开口，录音机其实还没起来（12-08 起改）。
                note.press(micAlwaysOn: micOn())
                return .success
            case .stopTalking:
                guard let note = voiceNote else { return .noActionableNowPlayingItem }
                note.release()
                // 结束不再单独响：发出去时 CCPTTSound.sent 会响一声确认。
                return .success
            case .togglePlayback:
                return toggle(via: name)
            case .replay:
                return route("\(name)→重播", .replay)
            case .skip:
                return route("\(name)→跳过本段", .skip)
            }
        }

        /// 外接麦模式：耳机命令只管播放，不碰录音（理由见 `CCVoiceNoteRules.externalMicRemote`）。
        private func externalMicRemote(_ cmd: CCVoiceNoteRules.RemoteCommandKind, via name: String,
                                       talking: Bool) -> MPRemoteCommandHandlerStatus {
            let paused: Bool = {
                if let slot, let st = CCPlaySyncDriver.shared.effective(slot.name)?.st { return st == .paused }
                return target.map { $0.isActive && $0.isPaused } ?? false
            }()
            let action = CCVoiceNoteRules.externalMicRemote(command: cmd, talking: talking, playbackPaused: paused)
            CCPTTTrace.mark("遥控命令 \(name)：外接麦模式，不开麦 → 播放 \(action)（在录=\(talking ? "是" : "否") 暂停着=\(paused ? "是" : "否")）")
            switch action {
            case .ignore: return .success
            case .pause: return route(name, .pause)
            case .resume: return route(name, .resume)
            case .toggle: return toggle(via: name)
            }
        }

        /// 捏一下：在播就停，停着就继续，**播完了就重播**。
        ///
        /// 最后那一档是故意的。播完之后 `isActive` 翻假但 `fid` 还在，
        /// 这时候捏一下最可能的意图就是「刚才那句没听清，再来一遍」——
        /// Chris 原话。让它什么都不做等于白白浪费一个已经在手上的动作。
        ///
        /// ## ⚠️ 必须先 `refresh()` 再判断，这条是承重的
        ///
        /// 这是唯一一个**要先读状态才知道该做什么**的命令（play / pause / stop
        /// 的意图是明确的，它不是）。而锁屏时本地状态**一定是旧的**：
        ///
        /// 进度轮询挂在渲染闸门上（`CCRenderGate`），锁屏就停 ——
        /// 那是省电那轮特意做的，不该为这件事推翻。于是锁屏期间服务端
        /// 播完了、或者开始了新的一段，这边完全不知道。
        ///
        /// 拿旧状态判断的后果不是「不响应」，是**做反**：
        /// 本地记着「已播完」，于是捏一下去重播 —— 而实际上它正在说新的一段，
        /// 用户得到的是「我想让它停，它反而从头开始了」。
        ///
        /// ⇒ 多一次 RPC 往返（几十毫秒，只在按键那一刻发生），
        /// 换掉一整类「按了反而更糟」。**比让轮询一直开着便宜得多** ——
        /// 后者前台每秒一次（后台没在放时 10 秒一次，`CCPlaybackPollPolicy`），前者是一天几次。
        private func toggle(via name: String) -> MPRemoteCommandHandlerStatus {
            if slot != nil { return route(name, .toggle) }
            guard let remote = target else {
                log("\(name) → 没有挂接的房间")
                return .noActionableNowPlayingItem
            }
            Task {
                if CCAudioSessionPolicy.shared.isYielded {
                    CCAudioSessionPolicy.shared.reclaimIfYielded(source: "锁屏/耳机(\(name))")
                }
                // 判定（含先 refresh）在 `CCPlaybackRemote.smartToggle`。
                let r = await remote.smartToggle()
                log("\(name) [\(r.before)] → \(r.action)：\(remote.lastError ?? "ok")")
            }
            return .success
        }

        /// 系统发来「播放」：只在**停着**或**播完**时动作，正在播就什么都不做。
        ///
        /// 跟 toggle 一样先 refresh —— 锁屏时进度轮询是停的，本地状态一定是旧的。
        private func smartPlay() -> MPRemoteCommandHandlerStatus {
            guard let remote = target else {
                log("play → 没有挂接的房间")
                return .noActionableNowPlayingItem
            }
            Task {
                CCAudioSessionPolicy.shared.reclaimIfYielded(source: "锁屏/耳机(play)")
                await remote.refresh()
                let before = "active=\(remote.isActive) paused=\(remote.isPaused)"
                let action: String
                if remote.isActive, remote.isPaused {
                    action = "resume"; await remote.resume()
                } else if !remote.isActive, remote.canReplay {
                    action = "replay"; await remote.replay()
                } else {
                    action = "已经在播，不动"
                }
                log("play [\(before)] → \(action)：\(remote.lastError ?? "ok")")
            }
            return .success
        }

        /// 走跟气泡同一条路（`CCLocalReplyPlayer.perform`，不点名 ＝ 当前段，先拉一次进度再判断 —— 理由同 `toggle`）。
        /// 没挂槽位时退回只遥控服务端。
        private func route(_ name: String, _ intent: CCPlaybackRules.Intent) -> MPRemoteCommandHandlerStatus {
            CCIdleSleep.shared.touch(.remoteCommand)
            guard let slot else {
                switch intent {
                case .stop: return run(name) { await $0.stop() }
                case .replay: return run(name) {
                    CCAudioSessionPolicy.shared.reclaimIfYielded(source: "锁屏/耳机(\(name))")
                    await $0.replay()
                }
                default:
                    log("\(name) → 没有挂接的房间")
                    return .noActionableNowPlayingItem
                }
            }
            Task {
                await CCLocalReplyPlayer.shared.perform(intent, slot: slot, fid: nil, refreshFirst: true)
                log("\(name) → \(slot.playback.lastError ?? "ok")")
            }
            return .success
        }

        /// 处理器**必须立刻返回**一个状态，不能 await —— 卡在这儿系统会认为
        /// 我们没响应。所以一律「派个 Task 出去，然后报成功」。
        ///
        /// ⚠️ 代价写清楚：**这个 `.success` 报的是「收到了」，不是「做成了」。**
        /// RPC 真失败时锁屏上不会有任何提示，只有 app 里那条
        /// `CCPlaybackBar` 的错误文字看得到。这是系统 API 的形状决定的，
        /// 不是我们偷懒 —— 但别以为报了 success 就等于生效了。
        private func run(
            _ name: String,
            _ action: @escaping (CCPlaybackRemote) async -> Void
        ) -> MPRemoteCommandHandlerStatus {
            guard let remote = target else {
                log("\(name) → 没有挂接的房间")
                return .noActionableNowPlayingItem
            }
            Task {
                await action(remote)
                log("\(name) → \(remote.lastError ?? "ok")")
            }
            return .success
        }
    }

#endif
