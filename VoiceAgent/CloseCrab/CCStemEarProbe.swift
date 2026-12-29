#if os(iOS)

import CoreMotion
import Foundation

/// 只记日志，不影响任何行为：每来一条耳机遥控命令，把前 2 秒、后 1.5 秒的耳机运动数据记下来。
///
/// 要回答的问题（Chris 12-29 16:13）：插着外接麦时，捏一下耳机柄和只摘一只耳机，iOS 发来的都是 `pause`，
/// 也都没有路由变化 —— 靠运动数据（晃动大小、传感器换到另一只、采样断档）能不能分开。
/// 时间一律用系统开机时长，跟 `CMDeviceMotion.timestamp` 同一个钟。
nonisolated final class CCStemEarProbe: @unchecked Sendable {
    static let shared = CCStemEarProbe()

    private struct Sample { let t: TimeInterval; let side: Int; let rot: Double; let acc: Double }
    private static let before: TimeInterval = 2
    private static let after: TimeInterval = 1.5
    private static let bin: TimeInterval = 0.1

    private let lock = NSLock()
    private var ring: [Sample] = []
    private var side = -1

    private static func name(_ s: Int) -> String { s == 1 ? "左" : s == 2 ? "右" : "未知" }

    /// CoreMotion 回调线程上调（约 50 Hz）。
    func record(_ m: CMDeviceMotion) {
        let r = m.rotationRate, a = m.userAcceleration
        let s = Sample(t: m.timestamp, side: m.sensorLocation.rawValue,
                       rot: (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot(),
                       acc: (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot())
        let old: Int = lock.withLock {
            ring.append(s)
            if ring.count > 400 { ring.removeFirst(200) }
            let o = side
            side = s.side
            return o
        }
        if old != s.side { CCDiagLog.log("CCStem", "运动传感器在哪一只：\(Self.name(old)) → \(Self.name(s.side))") }
    }

    /// 遥控命令到了。
    func command(_ name: String) {
        let t0 = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.after + 0.3) { self.dump(name, t0) }
    }

    private func dump(_ name: String, _ t0: TimeInterval) {
        let s = lock.withLock { ring }.filter { $0.t >= t0 - Self.before && $0.t <= t0 + Self.after }
        guard let first = s.first else {
            CCDiagLog.log("CCStem", "\(name)：前后没有运动数据")
            return
        }
        func peak(_ a: Double, _ b: Double) -> String {
            let w = s.filter { $0.t - t0 >= a && $0.t - t0 < b }
            return String(format: "转%.2f 加%.3f n%d", w.map(\.rot).max() ?? 0, w.map(\.acc).max() ?? 0, w.count)
        }
        var gap = 0.0, sides = [Self.name(first.side)]
        for (p, q) in zip(s, s.dropFirst()) {
            gap = max(gap, q.t - p.t)
            if q.side != p.side { sides.append(String(format: "%@@%+.2fs", Self.name(q.side), q.t - t0)) }
        }
        CCDiagLog.log("CCStem", "\(name)：前2~0.5s[\(peak(-2, -0.5))] 前0.5s[\(peak(-0.5, 0))] 后0.5s[\(peak(0, 0.5))]"
            + " 后0.5~1.5s[\(peak(0.5, 1.5))] 最大断档\(Int(gap * 1000))ms 传感器=\(sides.joined(separator: "→"))")
        let bins = stride(from: -Self.before, to: Self.after, by: Self.bin).map { b -> String in
            let w = s.filter { $0.t - t0 >= b && $0.t - t0 < b + Self.bin }
            return w.isEmpty ? "-" : String(format: "%.1f/%.2f", w.map(\.rot).max() ?? 0, w.map(\.acc).max() ?? 0)
        }
        CCDiagLog.log("CCStem", "\(name) 每0.1s 转/加（从-2s起）：\(bins.joined(separator: " "))")
    }
}

#endif
