import Foundation

/// 手机 ↔ 手表「按住说话」的消息格式。**两边共用这一份**（手表 target 通过
/// 文件夹例外清单编进去），改字段只改这里，免得两头各写一份对不上。
///
/// 只用 String / Int 这种 plist 安全的值：WatchConnectivity 的消息字典只收这些。
nonisolated enum CCWatchProtocol {
    /// 每条消息都带这个键，值是下面某个命令 / 回报。
    static let kind = "k"

    // MARK: 手表 → 手机

    /// 手指按下。
    static let begin = "begin"
    /// 手指抬起。
    static let end = "end"
    /// 按住期间的心跳。手机收不到就自己松手 —— 防「end 丢了麦一直开着」。
    static let ping = "ping"
    /// 手表 app 打开 / 回前台时问一句现在什么状态。
    static let hello = "hello"

    // MARK: 手机 → 手表

    /// 状态回报，字段见下面三个键。
    static let state = "state"
    static let phase = "p"
    static let room = "r"
    static let seq = "s"

    /// 手表上按钮该长什么样，全由手机判，手表只照着画。
    enum Phase: String, Sendable {
        /// 没有连着的房间 —— 按钮不能假装能用。
        case noRoom
        /// 连着，没按。
        case idle
        /// 按下去了，麦还没真的开始采集 —— 「先别说话」。
        case warming
        /// 引擎真的在采集了 —— 变绿、震一下，可以开口。
        case live
    }

    /// 按住期间手表多久发一次心跳。
    static let heartbeatInterval: TimeInterval = 1.0
    /// 手机超过这么久收不到心跳就当手表丢了，自动松手。
    static let heartbeatTimeout: TimeInterval = 3.5
}
