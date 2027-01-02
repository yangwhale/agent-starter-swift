import Foundation

/// 耗电对照测试的计数器（2026-12-19）：每个房间发出去的 RPC 数（按方法）。
///
/// 全平台编（RPC 调用点 Mac 上也编），但**只有 `-ccPowerTest YES` 时才记**，平时 `rpc()` 第一行就返回。
/// 只加计数、不改行为。挂了计数的是后台可能自己发起的那几处（探活、补拉、播放进度 / 状态、
/// 收到回复的确认、`cc.attention`、聊天页的 `cc.*`）；附件、表情、历史音频这些只有用户点了才发的没挂。
nonisolated enum CCPowerCount {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var rpcs: [String: [String: Int]] = [:]

    static func rpc(_ room: String, _ method: String) {
        guard CCPowerTest.current.enabled else { return }
        lock.lock()
        rpcs[room, default: [:]][method, default: 0] += 1
        lock.unlock()
    }

    /// 取走并清零（打点那一刻调）。
    static func drainRPCs() -> [String: [String: Int]] {
        lock.lock()
        defer { lock.unlock() }
        let out = rpcs
        rpcs = [:]
        return out
    }
}
