import Foundation

/// 服务端播放状态轮询（`CCPlaybackRemote` 的 `cc.playback.state` / 老服务端 `progress`）的节奏 —— **纯逻辑**。
/// **只依赖 Foundation，离线可测**（`Tests/CCPlaybackPollPolicyTests.swift`）。执行在 `CCPlaybackRemote.startPollerIfNeeded`。
///
/// ## 来由
///
/// - 2026-10-06 起一律每秒一次。Chris：「省电不是重要的，实时的同步才是重要的。」
///   （原来播完放慢到 4 秒，漏了「按钮不在这台手机上」—— 飞书 / Mac 上点暂停、新的一段开始，手机要等 4 秒。）
/// - **Chris 12-19 21:59：后台放慢。前台照旧每秒一次，一点不变。**
///   实测 App 在后台时这个 RPC 一分钟约 57 次，挂号的是锁屏实时活动（`CCLiveActivity.holdPolling`）。
///   后台放慢的依据：
///   1. 服务端每次状态变化都主动推一包 `cc.playback.state`（reliable 数据包，`CCPlaySyncDriver.ingestPush`）——
///      状态变化本来就不靠轮询，轮询只是兜底（漏推送）外加校时；
///   2. 锁屏卡片在后台约 20 秒后系统就不再收更新（`CCLiveActivity` 类注释「后台」一节：
///      「退到后台约 20 秒后系统就不再收 `Activity.update`」），每秒拉一次喂给它也是白拉。
///
/// ## 规则
///
/// | | 间隔 |
/// |---|---|
/// | 前台 | 1 秒（不管在不在放）|
/// | 后台、这个房间正在放 | 1 秒 |
/// | 后台、没在放 | 10 秒 |
///
/// **后台在放为什么还是 1 秒**：查过，锁屏系统播放进度（Now Playing）**不靠轮询走**——
/// `CCNowPlaying.publish` 写的是「已播秒数 ＋ 速率 1.0」，系统按自己的钟往前推；跟服务端状态走时
/// `CCPlaySyncDriver` 在放的那段时间自己每秒按本机校过的钟重算一次进度再 publish，也不等轮询。
/// 所以不是 Now Playing 需要它。保持 1 秒是因为：
/// - 这时候用户正拿着锁屏 / 耳机在听，实时同步最要紧（飞书 / Mac 上一按暂停，锁屏这边要跟上），
///   推送万一丢了，轮询是唯一兜底，10 秒太久；
/// - 老服务端（不支持 `cc.playback.state`）既不推送、也没有上面那个每秒重算，后台在听时只有轮询；
/// - 代价有上限：只在放的那几十秒 / 几分钟里每秒拉，一分钟 57 次的大头是后台闲着挂着号的那段。
///
/// 「在放」＝ 服务端说这段在放（`isActive && !isPaused`），或者本机播放器正在放这个房间的段。
/// 只看自己这个房间：后台挂号的只有锁屏卡片那一个房间，别的房间在放跟它无关。
///
/// 节奏只在每次拉完之后挑下一个间隔；后台 10 秒的那一觉中途开始放了不提前醒 —— 开始放本身已经推送过来了，
/// 下一次醒来就换回 1 秒。**回前台不等**：立刻刷一次、恢复每秒一次（`refreshNowOnSceneChange`）。
nonisolated enum CCPlaybackPollPolicy {
    /// 前台 / 后台在放：每秒一次（Chris 10-06，前台不许变）。
    static let activeInterval: TimeInterval = 1
    /// 后台没在放：10 秒一次（Chris 12-19 21:59）。
    static let backgroundIdleInterval: TimeInterval = 10

    /// 下一次拉之前睡多久。
    static func interval(foreground: Bool, playing: Bool) -> TimeInterval {
        if foreground || playing { return activeInterval }
        return backgroundIdleInterval
    }

    /// 这个房间算不算「在放」。
    /// - Parameters:
    ///   - remoteActive / remotePaused: 服务端那份（`CCPlaybackRemote.isActive` / `isPaused`）。暂停时 active 也是 true。
    ///   - localPlayingThisRoom: 本机播放器（`CCLocalReplyPlayer`）正在放的是这个房间。
    static func isPlaying(remoteActive: Bool, remotePaused: Bool, localPlayingThisRoom: Bool) -> Bool {
        (remoteActive && !remotePaused) || localPlayingThisRoom
    }

    /// 前后台切换时要不要**立刻**刷一次并按新节奏重开轮询：只有「后台 → 前台」要（不等后台那一觉睡完）。
    /// 前台 → 后台不用：正在睡的那 1 秒睡完，下一次自然挑 10 秒；重开反而多拉一次。
    static func refreshNowOnSceneChange(wasForeground: Bool, isForeground: Bool) -> Bool {
        !wasForeground && isForeground
    }
}
