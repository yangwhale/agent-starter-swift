import Foundation

/// 「用户在看 App」的全局联动（Chris 2026-12-19 14:41）。**只依赖 Foundation，离线可测**
/// （跟 `CCIdleSleepPolicy` 一起在 `Tests/CCIdleSleepPolicyTests.swift` 里测）。
///
/// ## 为什么要
///
/// Chris 常在 Mac 上操作、在手机上听。手机的闲置休眠（`CCIdleSleep`）只看本机的话，
/// 他在 Mac 上忙了一小时，手机照样 30 分钟就睡了、bot 的回复听不到。
/// 所以任何一台 App 上的操作都要让手机的计时从零开始。
///
/// ## 怎么走
///
///     App（Mac / iPhone / iPad）有用户操作
///        → 给当前房间 bot 的嘴（`<房间>-speaker`）发 RPC `cc.attention`（节流，最多 60 秒一次）
///     服务端收到 cc.attention / cc.post / lk.chat / cc.voice / cc.playback.*（这些本身就是用户动作）
///        → 记「用户最后活跃时刻」（服务端钟，毫秒）
///        → 写成 bot 那张嘴的参与者属性 `cc.attention` = `{"t":<ms>}`（限频）
///     手机在这个房间里看到属性变了 → 计时起点 ＝ max(本机最后互动, t)
///
/// 跨房间：手机的计时是**全局一份**，它同时连着勾选的全部房间 —— 任何一个房间广播的 t 都会复位它，
/// 取各房间里最大的那个。服务端不需要跨 bot 共享（bot 分布在 cc-tw / gLinux 不同机器上）。
/// 代价：Mac 上操作的房间手机没勾（没连）时，那个房间的广播手机收不到。
///
/// ## 边界
///
/// 手机一旦已经挂起（房间已断开），Mac 上的操作**叫不醒它**（没有推送），只能等用户把手机 App 拿回前台。
///
/// 老服务端不认 `cc.attention`（RPC 回 1400 方法不存在）：App 照样发、错误忽略；属性永远不来，手机只看本机。
nonisolated enum CCAttentionRules {
    /// App → bot 的 RPC 名。
    static let rpc = "cc.attention"
    /// bot 那张嘴的参与者属性键。值 `{"t":<毫秒>}`（服务端钟）。
    static let attr = "cc.attention"
    /// 同一台 App 两次 RPC 至少隔多久。手机计时精度是分钟级，再密没有意义。
    static let minSendGap: TimeInterval = 60

    /// 这一下要不要发（节流）。没发过 ⇒ 发；时钟往回拨 ⇒ 发（卡在未来的「上次」上就再也不发了）。
    static func shouldSend(lastSent: Date?, now: Date) -> Bool {
        guard let last = lastSent else { return true }
        let dt = now.timeIntervalSince(last)
        return dt < 0 || dt >= minSendGap
    }

    /// 属性原文 → 时刻。解不出来 / 非正数 ⇒ nil（当没收到）。
    static func parse(_ raw: String?) -> Date? {
        guard let raw, let d = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let n = obj["t"] as? NSNumber
        else { return nil }
        let ms = n.doubleValue
        guard ms.isFinite, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }
}
