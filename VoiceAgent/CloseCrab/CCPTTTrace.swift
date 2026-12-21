import Foundation
import os

/// 按住说话的分步计时，毫秒时间戳（HH:mm:ss.SSS，跟诊断页「音频事件」同一个格式）。
///
/// 2026-12-07 Chris：按下去要等约 3 秒才变绿。慢在哪一步 —— 切音频会话、起录音机、
/// 还是别的 —— 没有时间戳就只能猜。每一步打一行：
///
/// - `os.Logger`（subsystem `com.higcp.closecrab`，category `ptt`）—— 进系统日志，
///   跟抓下来的 syslog（微秒时间戳）能对照；Console.app 里按 category 过滤
/// - 诊断页「音频事件」那张表（iOS / visionOS）
/// - 同一次按下的每一行都带「+N ms」（距按下），一眼看出哪一段长
///
/// 线程安全：音频会话的观察者在音频线程上调用它。
nonisolated enum CCPTTTrace {
    private static let logger = Logger(subsystem: "com.higcp.closecrab", category: "ptt")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var t0: Date?

    nonisolated(unsafe) private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// 一次按下的起点。之后每一行都报距它多少毫秒。
    static func begin(_ what: String) {
        lock.lock()
        t0 = Date()
        lock.unlock()
        mark(what)
    }

    static func mark(_ what: String) {
        let now = Date()
        lock.lock()
        let since = t0.map { Int(now.timeIntervalSince($0) * 1000) }
        let ts = stamp.string(from: now)
        lock.unlock()
        let line = since.map { "PTT +\($0)ms \(what)" } ?? "PTT \(what)"
        logger.notice("\(ts, privacy: .public) \(line, privacy: .public)")
        print("[CCPTTTrace] \(ts) \(line)")
        // 落盘（`CCDiagLog`）：iPhone 和 Mac 都写；转进「音频事件」那张表时不再重复落盘。
        CCDiagLog.shared.write("ptt", line)
        #if os(iOS) || os(visionOS)
            Task { @MainActor in CCAudioSessionPolicy.shared.log(line, persist: false) }
        #endif
    }
}
