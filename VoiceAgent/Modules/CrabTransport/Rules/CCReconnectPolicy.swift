import Foundation

/// 断线之后「什么时候再连、还连不连」的规则。**只依赖 Foundation，离线可测。**
///
/// ## 为什么 app 自己要管重连
///
/// Chris 2026-10-05：网络一差连接就断，断了就再也不连 —— 有时 app 挂着没声，
/// 点进去也没声。查下来：
///
/// - LiveKit SDK（client-sdk-swift 2.17.0）自己只重试 **10 次**
///   （`ConnectOptions.reconnectAttempts = 10`，间隔 0.3 → 7 秒，合计约 40 秒）。
///   10 次都失败，房间就落到 `.disconnected`。
/// - 而 app 里调 `session.start()` 的只有两处：启动页那颗按钮、新勾一个房间。
///   **没有任何一处在断线之后再调一次。** 于是 SDK 一放弃，这条连接就永远断着。
///
/// ⇒ SDK 管「短抖动」，app 管「长断线」。两层各司其职，不重叠：
///   SDK 在重连时 `session.isConnected` 仍是 true（`.reconnecting` 也算连着），
///   app 这层只在它彻底变成 false 之后才接手。
///
/// ## 规则
///
/// - **只要用户没主动挂断，就一直试，不设上限。** 设上限＝把今天这个 bug 换个时长再犯一次。
/// - 间隔指数退避，封顶 30 秒：网络刚恢复时别等太久，长时间没网时别白耗电。
/// - 回前台、网络恢复这两个时刻**立刻试一次**，不等退避 —— 那正是最可能连上的时候。
public enum CCReconnectPolicy {
    /// 第 n 次（从 0 起）重试前等多少秒。最后一档之后一直用最后一档。
    public static let delays: [Double] = [1, 2, 4, 8, 15, 30]

    public static func delay(attempt: Int) -> Double {
        guard attempt > 0 else { return delays[0] }
        return delays[min(attempt, delays.count - 1)]
    }

    /// 前几次重试**不亮红条**，只显示一行安静的「正在重连」。
    ///
    /// Chris 2026-10-05 截图：jarvis 那边正好在重启，app 一连就超时，屏幕上挂一条
    /// 红色「jarvis 连不上」—— 而 app 其实正在后台自己重试，几秒后就会好。
    /// 红条只该留给「试了一阵还不行、需要人看一眼」的情况。
    /// 前 4 次的等待合计 1+2+4+8 = 15 秒（再加每次连接本身的超时），够吃掉一次 bot 重启。
    public static let quietAttempts = 4

    /// 已经失败 `failures` 次（从 0 起）时，界面该不该亮红条。
    public static func showsError(failures: Int) -> Bool {
        failures >= quietAttempts
    }

    /// 该不该再试一次。
    ///
    /// - `wantConnected`：用户的意图 —— 按过「开始」且没按「挂断」。
    /// - `isConnected`：`session.isConnected`，SDK 自己在重连时也是 true。
    /// - `inFlight`：这个房间已经有一次连接在路上（启动页、勾选、或上一轮重试）。
    public static func shouldRetry(wantConnected: Bool, isConnected: Bool, inFlight: Bool) -> Bool {
        wantConnected && !isConnected && !inFlight
    }

    /// SDK 卡在 `.reconnecting` 超过这么久，就当它死了：app 主动 `end()` 再全新进房。
    ///
    /// 2026-12-12：服务端 hk-jmp 停机三分钟后回来，SDK 一直拿旧会话做「恢复」
    /// （服务端日志 `could not restart participant`，一小时里 28 次），房间卡在
    /// `.reconnecting` 不前进也不落到 `.disconnected`。上面那套重连只在
    /// `isConnected` 变 false 后接手，而 `.reconnecting` 时它一直是 true ——
    /// 于是 app 一直显示黄点，bot 明明就在房间里却连不上，只能划掉 app 重开。
    ///
    /// 45 秒 ＞ SDK 自己一整轮重试（约 40 秒）：正常的短抖动 SDK 自己就扛过去了，
    /// 不会被这条误伤。
    public static let stuckReconnectingSeconds: Double = 45

    /// 已经在 `.reconnecting` 待了 `seconds` 秒，该不该强制重进。
    public static func isStuckReconnecting(seconds: Double) -> Bool {
        seconds >= stuckReconnectingSeconds
    }

    /// 哪些阶段要掐表。**`.connecting` 也算**（2026-12-19 补）：
    /// `session.isConnected` 在 `.connecting` 时同样是 true（SDK `Session.swift:87`），
    /// 一次挂住的连接跟挂住的重连一样，上面那套断线重连永远接不了手。
    /// 两个阶段之间来回切不重新起表 —— 它们都是「还没通」。
    public static func watchesForStuck(_ phase: CCPresencePhase) -> Bool {
        phase == .connecting || phase == .reconnecting
    }

    // MARK: - 连着但不通（2026-12-19）
    //
    // Chris 12-19 11:18–12:30：iPhone 上 bunny 那个房间「像挂了」，划掉 App 重开才好。
    // 服务端证据（lk-hk SFU 日志）：03:18:52 UTC 手机上 7 个房间的连接同时被服务端判死
    // （PEER_CONNECTION_DISCONNECTED，蜂窝网）。另外 6 个 14–50 秒内都回来了
    // （SDK 先 resume → 服务端回 `could not restart participant` → 全量重进成功），
    // **bunny 那一条此后 71 分钟一个请求都没再发到服务端**，直到 04:30:31 App 重开换了新身份。
    // 期间 04:01 / 04:07 App 回过前台，别的房间都补拉了聊天记录，bunny 没有。
    //
    // ⇒ App 那一路的房间认为自己还「连着」，于是：
    //   · `onConnectionLost` 不来（`isConnected` 没变 false）
    //   · 卡重连看门狗不响（不在 `.reconnecting`）—— SDK 的 quick 重连**故意不改连接状态**
    //     （client-sdk-swift 2.17.0 `Room+Engine.swift:310`），挂在里面就一直是 `.connected`
    //   · 回前台的 `kick` 只踢 `!isConnected` 的房间
    // 三道保险全看 SDK 报的状态，没有一道真去问一句「通不通」。
    //
    // 补法：定时给 bot 那张嘴（`<房间名>-speaker`）发一个 RPC。**方法名故意是服务端不认识的**
    // `cc.ping`：对端回「Method not supported」（1400）同样证明一来一回走通了，
    // 老服务端不用改、也不在 bot 日志里留痕。收不到回音（ack 超时 / 响应超时 / 发不出去 /
    // 我们自己的硬超时）记一次「不通」，连续两次就丢掉这条连接、全新进房。

    /// 探活用的 RPC 方法名。服务端没注册 ⇒ 回 1400，这正是我们要的「活着」。
    public static let probeMethod = "cc.ping"
    /// **不定时探活**（Chris 12-19 14:17：「别定期探活」）。「连着但不通」几天才一回，
    /// 只在用户要用的那一刻探：回前台、换网（`kick`）、切到某个房间（`activate`）。
    public static let periodicProbe = false
    /// 一次探测的硬上限。SDK 的 `performRpc` 在数据通道坏掉时不保证按时返回，自己掐表。
    public static let probeHardTimeout: Double = 10
    /// 交给 SDK 的 ack 等待（`maxRoundTripLatency`）和响应等待。都短于硬上限。
    public static let probeAckTimeout: Double = 5
    public static let probeResponseTimeout: Double = 8
    /// 一次不通后隔多久再探一次确认（不等下一个周期）。
    public static let probeRetryGap: Double = 5
    /// 连续几次不通才强制重进。1 次太敏感：网络切换那一下 SDK 自己 resume 也要几秒。
    public static let probeFailuresToForce = 2
    /// 两次强制重进之间至少隔多久。防的是 bot 进程卡死（RPC 永远没回音）时
    /// App 每分钟把自己拆了重连 —— 那种情况重进也治不好，别白折腾。
    public static let minForceGap: Double = 120


    /// 一次探测的结论。
    public enum ProbeOutcome: Equatable {
        /// 对端回了话（成功，或者回了一个错误码 —— 能回错误码就说明路是通的）。
        case alive
        /// 没有回音。
        case dead
        /// 说不清：比如「对端不在」，可能是 bot 正在重启，不怪这条连接。
        case inconclusive
        /// 没探：不在 `.connected`、或者房间里看不见 bot。
        case skipped
    }

    /// RPC 抛出的错误码 → 结论。`nil` ＝ 不是 `RpcError`（SDK 状态错误之类），按不通算。
    ///
    /// 1501 ack 超时 / 1502 响应超时 / 1505 发不出去 ⇒ 不通；
    /// 1401 找不到对端 / 1403 服务端不支持 RPC / 1503 对端断开 ⇒ 说不清（不怪我们这条连接）；
    /// 其余（1400 方法不认识、1500 对端处理出错、1404、1402、1504……）都是对端回的话 ⇒ 活着。
    public static func probeOutcome(rpcErrorCode code: Int?) -> ProbeOutcome {
        guard let code else { return .dead }
        switch code {
        case 1501, 1502, 1505: return .dead
        case 1401, 1403, 1503: return .inconclusive
        default: return .alive
        }
    }

    /// 该不该发起一次探测。
    /// - `phaseConnected`：`room.connectionState == .connected`（不是 `isConnected`，那个把连接中也算进去）。
    /// - `inFlight`：这个房间已经有一次探测或连接在路上。
    public static func shouldProbe(wantConnected: Bool, phaseConnected: Bool, inFlight: Bool) -> Bool {
        wantConnected && phaseConnected && !inFlight
    }

    /// 探完以后做什么。
    public enum ProbeAction: Equatable {
        case none
        /// 隔 `probeRetryGap` 秒再探一次确认。
        case reprobeSoon
        /// 丢掉这条连接，全新进房。
        case forceRejoin
    }

    /// 每个房间一份的探活记账。纯值类型，离线可测。
    public struct Liveness: Equatable {
        public private(set) var failures = 0
        public private(set) var lastForceAt: Date?

        public init() {}

        public mutating func record(_ outcome: ProbeOutcome, now: Date) -> ProbeAction {
            switch outcome {
            case .alive, .skipped:
                failures = 0
                return .none
            case .inconclusive:
                return .none
            case .dead:
                failures += 1
                guard failures >= CCReconnectPolicy.probeFailuresToForce else { return .reprobeSoon }
                if let last = lastForceAt, now.timeIntervalSince(last) < CCReconnectPolicy.minForceGap,
                   now >= last {
                    return .none
                }
                failures = 0
                lastForceAt = now
                return .forceRejoin
            }
        }
    }

    /// 网络变化时要不要立刻踢一下，返回原因（`nil` ＝ 不踢）。
    ///
    /// 原来只认「没网 → 有网」。可手机从 Wi-Fi 切到蜂窝、或蜂窝换了基站拿到新地址时，
    /// 网络状态一直是「有网」，只是换了出口 —— 这正是连接最容易悄悄死掉的时刻，也要踢。
    /// `oldSignature` 为空 ＝ 第一次拿到网络信息（刚启动），不算切换。
    public static func networkKickReason(wasSatisfied: Bool, satisfied: Bool,
                                         oldSignature: String, newSignature: String) -> String? {
        guard satisfied else { return nil }
        if !wasSatisfied { return "网络恢复" }
        if !oldSignature.isEmpty, oldSignature != newSignature { return "网络切换" }
        return nil
    }

    // MARK: - 数据通、属性不通（2026-12-30）
    //
    // Chris 12-30 11:57：Mac 不挂断重连，jarvis 的卡片就不出来。Mac 日志：11:03:17 断过一次网，SDK 走 quick 重连；
    // 之后 11:08–11:56 七个房间的 `cc.bot.state` 一份都没实时收到，而 RPC、数据包、文字流全都正常 ——
    // 探活问的是 RPC，所以一直判「活着」。属性走信令（WebSocket），数据包走 WebRTC，是两条路。
    //
    // 判法只用数据包这一路：收到某一轮的步骤 / 回复附加信息，等几秒还没见过那一轮的状态，
    // 期间也没有别的状态进来 ⇒ 属性这一路断了，全新进房。

    /// 数据包先到、属性晚一点到是正常的，等这么久再下结论。
    public static let stateGraceSeconds: Double = 5

    /// `stateSeen`：这一轮的状态到过。`lastStateAt`：最近一次收到任何状态的时刻。
    public static func stateChannelStale(stateSeen: Bool, packetAt: Date, lastStateAt: Date?) -> Bool {
        if stateSeen { return false }
        guard let lastStateAt else { return true }
        return lastStateAt < packetAt
    }

    /// 离上次强制重进够不够久（跟探活共用 `minForceGap`；时钟倒退按够久算，不卡死）。
    public static func mayForce(lastForceAt: Date?, now: Date) -> Bool {
        guard let last = lastForceAt else { return true }
        let gap = now.timeIntervalSince(last)
        return gap < 0 || gap >= minForceGap
    }

    /// `cc.boot` 变了 ＝ 服务端重启过。第一次看到、键没了（老服务端）都不算。
    public static func bootChanged(from old: String?, to new: String?) -> Bool {
        guard let old, let new, !old.isEmpty, !new.isEmpty else { return false }
        return old != new
    }

    /// 前台时当前房间隔多久补拉一次聊天记录。只看前台，不看 bot 忙不忙 —— 忙不忙正是从属性来的。
    public static let foregroundSyncSeconds: Double = 30
}
