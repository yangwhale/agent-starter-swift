import Foundation

nonisolated enum HeadGestureActivitySource: String, Sendable, Equatable {
    case headphone = "耳机"
    case phone = "手机"
}

/// OS 级走路/跑步活动状态融合（CMHeadphoneActivityManager + CMMotionActivityManager，纯 Foundation）。
nonisolated struct HeadGestureWalkingState: Sendable, Equatable {
    private(set) var headphoneWalking: Bool = false
    private(set) var phoneWalking: Bool = false
    private var lastActiveTime: TimeInterval = -.infinity

    mutating func reset() {
        headphoneWalking = false
        phoneWalking = false
        lastActiveTime = -.infinity
    }

    mutating func update(source: HeadGestureActivitySource, walking: Bool, at t: TimeInterval) {
        switch source {
        case .headphone: headphoneWalking = walking
        case .phone: phoneWalking = walking
        }
        if headphoneWalking || phoneWalking {
            lastActiveTime = max(lastActiveTime, t)
        }
    }

    mutating func tick(at t: TimeInterval) {
        if headphoneWalking || phoneWalking {
            lastActiveTime = max(lastActiveTime, t)
        }
    }

    func isOSWalking(at t: TimeInterval, holdSec: Double) -> Bool {
        if headphoneWalking || phoneWalking { return true }
        let dt = t - lastActiveTime
        return dt >= 0 && dt <= holdSec
    }

    func tag(at t: TimeInterval, holdSec: Double, verticalStepActive: Bool, pitchRhythmActive: Bool = false) -> String {
        var parts: [String] = []
        if headphoneWalking { parts.append("耳机") }
        if phoneWalking { parts.append("手机") }
        let osWalk = isOSWalking(at: t, holdSec: holdSec)
        if parts.isEmpty, osWalk { parts.append("惯性") }
        if verticalStepActive { parts.append("竖直步频") }
        if (osWalk || verticalStepActive) && pitchRhythmActive { parts.append("步态") }
        return parts.isEmpty ? "否" : "是(\(parts.joined(separator: "+")))"
    }
}

/// 50Hz 独立竖直脚步冲击检测 + 高转速甩头离心伪影排除（纯 Foundation，离线可测）。
///
/// 仅依赖独立竖直加速度步频冲击（`verticalStepActive`）配合 OS 走路态构成单一走路总开关；
/// 保留 `b5aadb6` 已验证的高转速甩头排除逻辑，防止 4–6 rad/s 原地甩头离心加速度与耳机活动误报锁死手势。
nonisolated struct HeadGestureGaitBuffer: Sendable {
    struct Entry: Sendable {
        let t: TimeInterval
        let rotX: Double
        let rotY: Double
        let rotZ: Double
        let verticalAccelG: Double
    }

    struct Summary: Sendable, Equatable {
        let sampleCount: Int
        let verticalStepReversals: Int
        let preVerticalAccelRms: Double
        let verticalStepActive: Bool
        /// 窗口由高速原地甩头（|ω| >= 2.5 rad/s 或 |ω_shake| >= 2.0 rad/s）主导，不是真实走路。
        let rotationalArtifact: Bool
        /// 窗口内高速水平摇头帧占比，用于精准拦截耳机 CMHeadphoneActivityManager 上升沿误报 walking=true。
        let highYawSpinRatio: Double
    }

    private var entries: [Entry] = []

    mutating func reset() {
        entries.removeAll(keepingCapacity: true)
    }

    mutating func append(t: TimeInterval, rotX: Double, rotY: Double, rotZ: Double, verticalAccelG: Double = 0) {
        if let last = entries.last, t < last.t || t - last.t > 2.0 {
            entries.removeAll(keepingCapacity: true)
        }
        entries.append(Entry(t: t, rotX: rotX, rotY: rotY, rotZ: rotZ, verticalAccelG: verticalAccelG))
        let cutoff = t - 5.5
        if entries.count > 300, let firstKeep = entries.firstIndex(where: { $0.t >= cutoff }) {
            if firstKeep > 0 { entries.removeFirst(firstKeep) }
        }
    }

    func analyzePreWindow(before anchorTime: TimeInterval, config: HeadGestureConfig) -> Summary {
        analyzeRange(lo: anchorTime - config.gaitPreWindowSec, hi: anchorTime - config.gaitPreGuardSec, config: config)
    }

    /// 检查最近 3s 是否由高速原地水平甩头主导且缺乏低转速竖直脚步冲击（用于拦截耳机上升沿误报 walking=true）。
    func isRecentHighSpinArtifact(at t: TimeInterval, config: HeadGestureConfig) -> Bool {
        let s = analyzeRange(lo: t - 3.0, hi: t, config: config)
        return s.rotationalArtifact && !s.verticalStepActive && s.highYawSpinRatio >= 0.15
    }

    private func analyzeRange(lo: TimeInterval, hi: TimeInterval, config: HeadGestureConfig) -> Summary {
        var count = 0
        var lowSpinCount = 0
        var highSpinCount = 0
        var highYawSpinCount = 0
        var sumLowSpinVertSq = 0.0

        var lastVertSign = 0
        var lastVertPeakTime: TimeInterval = -.infinity
        var vertReversals = 0

        let highSpinSq = config.gaitHighSpinRateRadPerSec * config.gaitHighSpinRateRadPerSec

        for e in entries {
            guard e.t >= lo else { continue }
            if e.t > hi { break }
            count += 1
            let az = abs(e.rotZ)
            let av = abs(e.verticalAccelG)
            let magSq = e.rotX * e.rotX + e.rotY * e.rotY + e.rotZ * e.rotZ
            let isHighYaw = az >= config.gaitHighYawSpinRateRadPerSec
            if isHighYaw { highYawSpinCount += 1 }
            if magSq >= highSpinSq || isHighYaw {
                highSpinCount += 1
            } else {
                lowSpinCount += 1
                sumLowSpinVertSq += e.verticalAccelG * e.verticalAccelG
                if av >= config.gaitVerticalAccelThreshold {
                    let sign = e.verticalAccelG >= 0 ? 1 : -1
                    if lastVertSign == 0 {
                        lastVertSign = sign
                        lastVertPeakTime = e.t
                    } else if sign != lastVertSign {
                        let dt = e.t - lastVertPeakTime
                        if dt >= config.gaitMinHalfPeriodSec && dt <= config.gaitMaxHalfPeriodSec {
                            vertReversals += 1
                            lastVertSign = sign
                            lastVertPeakTime = e.t
                        } else if dt > config.gaitMaxHalfPeriodSec {
                            lastVertSign = sign
                            lastVertPeakTime = e.t
                        }
                    }
                }
            }
        }

        let vertRms = lowSpinCount > 0 ? sqrt(sumLowSpinVertSq / Double(lowSpinCount)) : 0
        let highSpinRatio = count > 0 ? Double(highSpinCount) / Double(count) : 0
        let highYawSpinRatio = count > 0 ? Double(highYawSpinCount) / Double(count) : 0
        let rotationalArtifact = count >= 15 && highSpinRatio >= config.gaitHighSpinArtifactRatio
        let verticalStepActive = !rotationalArtifact
            && lowSpinCount >= 20
            && vertReversals >= config.gaitMinVerticalStepReversals
            && vertRms >= config.gaitVerticalAccelMinRms

        return Summary(
            sampleCount: count,
            verticalStepReversals: vertReversals,
            preVerticalAccelRms: vertRms,
            verticalStepActive: verticalStepActive,
            rotationalArtifact: rotationalArtifact,
            highYawSpinRatio: highYawSpinRatio
        )
    }
}
