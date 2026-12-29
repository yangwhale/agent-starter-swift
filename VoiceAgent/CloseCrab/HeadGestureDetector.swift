import Foundation

/// AirPods 头部动作识别配置（极简四步架构，参数集中在一处）。
///
/// 管线结构：
/// 1. 输入层：重力对齐世界竖直正交基（`HeadGestureGravityProjection`）+ 1-Euro Filter 低通平滑；
/// 2. 判定层：主轴峰值触发 + 积分位移确认并回正 + 短窗零交叉（默认翻转 2 次）+ 三轴主轴纯度择优；
/// 3. 走路抑制：单一总开关（OS 走路态 或 竖直脚步冲击，保留高速甩头离心伪影排除），真走路统一拦截全部手势；
/// 4. 冷却与画圈：主手势触发后统一 0.80s 简单冷却；画圈（一圈半）原样冻结保留。
nonisolated struct HeadGestureConfig: Sendable, Equatable {
    // MARK: 1. 输入平滑（1-Euro Filter）
    /// 静止/低速时的最小截止频率（Hz），抹平高频陀螺毛刺。
    var filterMinCutoffHz: Double = 4.0
    /// 速度自适应增益：快速摆头时放开截止频率，保持极低相位延迟。
    var filterBeta: Double = 0.60
    /// 导数估计低通截止频率（Hz）。
    var filterDerivativeCutoffHz: Double = 1.0

    // MARK: 2. 三主手势门槛（点头 nod / 摆头 wobble / 摇头 shake）
    /// 是否启用低灵敏度（一去一回完整动作 minRev=2，默认开；关闭切高灵敏度 minRev=1，半个动作即触发）。
    var requireDoubleGesture: Bool = true
    /// 峰值角速度下限（rad/s；wobble 0.85→1.10 挡掉停步转身 0.86–1.00 慢歪误触，12-25 滤波真样本 2.87–3.35 余量充足）。
    var nodPeakRate: Double = 0.85
    var wobblePeakRate: Double = 1.10
    var shakePeakRate: Double = 1.00
    /// 积分单程最小/最大角位移（rad）：确认头部确实转够弧度；
    /// - nod 加单边幅度上限（0.20 rad ≈ 11.5°）挡掉低头抬头等大幅误触（Chris 12-27 09:46：快速小幅 0.11–0.13 rad，误触 0.22–0.60 rad）；
    /// - shake 另加单边幅度上限（0.78 rad ≈ 44.7°）防大幅转头看路误触。
    var nodMinAmplitudeRad: Double = 0.07
    var nodMaxAmplitudeRad: Double = 0.20
    var wobbleMinAmplitudeRad: Double = 0.08
    var shakeMinAmplitudeRad: Double = 0.12
    var shakeMaxAmplitudeRad: Double = 0.78
    /// 主轴累计位移纯度下限：cumPrimary / max(cumOther1, cumOther2)。
    var nodDominanceRatio: Double = 1.45
    var wobbleDominanceRatio: Double = 1.45
    var shakeDominanceRatio: Double = 1.95
    /// 启动跟踪角速度比例（相对该轴 peakRate）与零交叉反向确认比例。
    var startRateRatio: Double = 0.50
    var reversalRateRatio: Double = 0.45
    /// 回正比例：相对峰值位移至少回摆 45%，确认一去一回而非单向偏头。
    var returnToCenterRatio: Double = 0.45
    /// 动作窗口最短/最长总时长（秒）；
    /// - nod 收紧至 0.80s（Chris 12-27 09:49 定：挡掉 960–1200ms 慢误触，保留 12-24 正常 0.50–0.70s 点头；780ms/420ms 大幅误触由 nodMaxAmplitudeRad=0.20 拦截）；
    /// - wobble 收紧至 0.85s（挡掉 1060–1140ms 停步慢歪，真摆头 300–700ms）；
    /// - shake 收紧至 0.95s。
    var minDurationSec: Double = 0.16
    var maxDurationSec: Double = 1.60
    var nodMaxDurationSec: Double = 0.80
    var wobbleMaxDurationSec: Double = 0.85
    var shakeMaxDurationSec: Double = 0.95
    /// 段间最长低速停顿（秒；超过 0.40s 清零重来，断续动作不凑数，同时不误杀 1s 慢摇）。
    var maxPauseSec: Double = 0.40
    /// 相邻两次零交叉的最短间隔（秒），过滤高频毛刺。
    var minReversalGapSec: Double = 0.07
    /// 触发后统一简单冷却（秒），取代多层静止重武装与合并状态机。
    var cooldownSec: Double = 0.80
    /// 候选被拒日志记录比例（达到阈值 60% 未命中时记录原因）。
    var candidateLogRatio: Double = 0.60

    // MARK: 3. 走路抑制（单一总开关，保留高速甩头离心伪影排除）
    /// OS 活动态切回静止后的惯性保持（秒）。
    var walkingHoldSec: Double = 2.0
    /// 独立竖直脚步冲击检测前窗（秒）与起点保护间隔（秒）。
    var gaitPreWindowSec: Double = 2.20
    var gaitPreGuardSec: Double = 0.08
    /// 独立竖直脚步冲击门槛（单位 g）与 1–3.5Hz 半周范围（秒）。
    var gaitVerticalAccelThreshold: Double = 0.14
    var gaitVerticalAccelMinRms: Double = 0.09
    var gaitMinVerticalStepReversals: Int = 4
    var gaitMinHalfPeriodSec: Double = 0.14
    var gaitMaxHalfPeriodSec: Double = 0.50
    /// 高转速甩头离心伪影排除（b5aadb6）：|ω| >= 2.50 或 |ω_shake| >= 2.00 rad/s 占比 >= 22% 视为原地甩头伪影，不误判走路。
    var gaitHighSpinRateRadPerSec: Double = 2.50
    var gaitHighYawSpinRateRadPerSec: Double = 2.00
    var gaitHighSpinArtifactRatio: Double = 0.22

    // MARK: 4. 画圈 circleULDR / circleURDL（完整一圈 360°，其余防护全部保留）
    var circleWindowSec: Double = 1.70
    var circleSustainSec: Double = 0.16
    var circleMinAxisRms: Double = 0.45
    var circleMinAxisBalance: Double = 0.62
    var circleMaxRollRatio: Double = 0.90
    var circleMinSignedArea: Double = 0.15
    var circleMinCoherence: Double = 0.65
    var circleMinSweptAngleRad: Double = 6.15
    var circleMergeWindowSec: Double = 2.80
    var circlePostSuppressShakeSec: Double = 1.50

    // MARK: 诊断与跨端常量
    var heartbeatIntervalSec: Double = 10.0

    static let chatTopic = "lk.chat"
    static let gestureAttr = "cc.gesture"
    static let labelAttr = "cc.optl"

    static let round2 = HeadGestureConfig()
    static var singleMode: HeadGestureConfig {
        var c = HeadGestureConfig()
        c.requireDoubleGesture = false
        return c
    }
}

/// 基于 CMDeviceMotion.gravity 的世界竖直轴正交投影（纯 Foundation，离线可测）。
///
/// CoreMotion 右手系（AirPods 平视戴正时）：+X=右耳（nod），+Y=前方（wobble），+Z=头顶（shake），gravity ≈ (0, 0, -1)。
/// - 世界竖直向上单位轴：û = -g / ‖g‖
/// - 左右摇头轴：ω_shake = ω · û（平视、低头 30°/45°/60° 看桌面手机、仰头时，水平摇头 100% 落在世界竖直轴，不再与 roll 劈半）
/// - 水平分量 ω_perp = ω - (ω · û)û 正交分离 nod / wobble：
///   - 常规姿态（‖e_x_perp‖ >= 0.25，覆盖平视及低头/仰头直至 90°）：ê_nod = normalize(e_x - (e_x·û)û)，ê_wobble = û × ê_nod
///   - 奇异点保护（侧躺耳朵几乎竖直朝下 >75°，‖e_x_perp‖ < 0.25）：改把前向轴 e_y 投到水平面 ê_wobble = normalize(e_y - (e_y·û)û)，ê_nod = ê_wobble × û
///   - 若无有效重力（‖g‖ < 0.2 或未提供），直接安全退回原始局部 (rotX, rotY, rotZ)。
nonisolated enum HeadGestureGravityProjection {
    struct Result: Sendable, Equatable {
        let omegaNod: Double
        let omegaWobble: Double
        let omegaShake: Double
        let usedGravity: Bool
    }

    static func project(
        rotX: Double,
        rotY: Double,
        rotZ: Double,
        gravityX: Double?,
        gravityY: Double?,
        gravityZ: Double?
    ) -> Result {
        guard let gx = gravityX, let gy = gravityY, let gz = gravityZ,
              gx.isFinite, gy.isFinite, gz.isFinite else {
            return Result(omegaNod: rotX, omegaWobble: rotY, omegaShake: rotZ, usedGravity: false)
        }
        let gNorm = sqrt(gx * gx + gy * gy + gz * gz)
        guard gNorm >= 0.2 else {
            return Result(omegaNod: rotX, omegaWobble: rotY, omegaShake: rotZ, usedGravity: false)
        }

        // 世界竖直向上单位向量 û = -g / ‖g‖
        let ux = -gx / gNorm
        let uy = -gy / gNorm
        let uz = -gz / gNorm

        // 水平左右摇头：绕世界竖直轴 û
        let wShake = rotX * ux + rotY * uy + rotZ * uz

        // 水平分量 ω_perp = ω - (ω · û)û
        let px = rotX - wShake * ux
        let py = rotY - wShake * uy
        let pz = rotZ - wShake * uz

        // 优先把头左右轴 e_x = (1, 0, 0) 投到水平面并正交化
        let xpx = 1.0 - ux * ux
        let xpy = -ux * uy
        let xpz = -ux * uz
        let xpNorm = sqrt(xpx * xpx + xpy * xpy + xpz * xpz)

        let nx: Double, ny: Double, nz: Double
        let wx: Double, wy: Double, wz: Double

        if xpNorm >= 0.25 {
            nx = xpx / xpNorm
            ny = xpy / xpNorm
            nz = xpz / xpNorm
            // 右手系 ê_wobble = û × ê_nod（平视 û=(0,0,1), ê_nod=(1,0,0) ⇒ ê_wobble=(0,1,0)）
            wx = uy * nz - uz * ny
            wy = uz * nx - ux * nz
            wz = ux * ny - uy * nx
        } else {
            // 侧躺奇异点退化保护（|u_x| > 0.968）：改把前向轴 e_y = (0, 1, 0) 投到水平面
            let ypx = -uy * ux
            let ypy = 1.0 - uy * uy
            let ypz = -uy * uz
            let ypNorm = sqrt(ypx * ypx + ypy * ypy + ypz * ypz)
            guard ypNorm >= 0.25 else {
                return Result(omegaNod: rotX, omegaWobble: rotY, omegaShake: rotZ, usedGravity: false)
            }
            wx = ypx / ypNorm
            wy = ypy / ypNorm
            wz = ypz / ypNorm
            nx = wy * uz - wz * uy
            ny = wz * ux - wx * uz
            nz = wx * uy - wy * ux
        }

        let wNod = px * nx + py * ny + pz * nz
        let wWobble = px * wx + py * wy + pz * wz
        guard wNod.isFinite, wWobble.isFinite, wShake.isFinite else {
            return Result(omegaNod: rotX, omegaWobble: rotY, omegaShake: rotZ, usedGravity: false)
        }
        return Result(omegaNod: wNod, omegaWobble: wWobble, omegaShake: wShake, usedGravity: true)
    }
}


/// 轻量 3 轴 1-Euro Filter（Casiez et al. 2012，纯 Foundation、nonisolated）。
/// 静止/慢速时以 `minCutoffHz` 抹平高频陀螺毛刺；快速摆头时随角加速度自动抬高截止频率，几乎不引入相位延迟。
nonisolated struct HeadGestureOneEuroFilter3D: Sendable {
    private struct AxisState: Sendable {
        var xPrev: Double = 0
        var dxPrev: Double = 0
    }

    private var initialized = false
    private var lastTime: TimeInterval = 0
    private var nod = AxisState()
    private var wobble = AxisState()
    private var shake = AxisState()

    mutating func reset() {
        initialized = false
        lastTime = 0
        nod = AxisState()
        wobble = AxisState()
        shake = AxisState()
    }

    mutating func filter(
        t: TimeInterval,
        nod rawNod: Double,
        wobble rawWobble: Double,
        shake rawShake: Double,
        config: HeadGestureConfig
    ) -> (nod: Double, wobble: Double, shake: Double) {
        let dt = initialized ? (t - lastTime) : 0
        guard initialized, dt >= 0.002, dt <= 0.5 else {
            initialized = true
            lastTime = t
            nod = AxisState(xPrev: rawNod, dxPrev: 0)
            wobble = AxisState(xPrev: rawWobble, dxPrev: 0)
            shake = AxisState(xPrev: rawShake, dxPrev: 0)
            return (rawNod, rawWobble, rawShake)
        }
        lastTime = t
        let fNod = stepAxis(&nod, x: rawNod, dt: dt, config: config)
        let fWobble = stepAxis(&wobble, x: rawWobble, dt: dt, config: config)
        let fShake = stepAxis(&shake, x: rawShake, dt: dt, config: config)
        return (fNod, fWobble, fShake)
    }

    private func stepAxis(_ st: inout AxisState, x: Double, dt: Double, config: HeadGestureConfig) -> Double {
        let dx = (x - st.xPrev) / dt
        let aD = Self.alpha(cutoffHz: config.filterDerivativeCutoffHz, dt: dt)
        let edx = aD * dx + (1.0 - aD) * st.dxPrev
        let cutoff = max(0.5, config.filterMinCutoffHz + config.filterBeta * abs(edx))
        let aX = Self.alpha(cutoffHz: cutoff, dt: dt)
        let fx = aX * x + (1.0 - aX) * st.xPrev
        st.xPrev = fx
        st.dxPrev = edx
        return fx
    }

    private static func alpha(cutoffHz: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * .pi * max(0.1, cutoffHz))
        return 1.0 / (1.0 + tau / dt)
    }
}

/// 一帧耳机运动采样（与 CoreMotion 解耦，方便离线单元测试）。
nonisolated struct HeadGestureSample: Sendable, Equatable {
    let timestamp: TimeInterval
    let pitch: Double
    let yaw: Double
    let roll: Double
    let rotX: Double
    let rotY: Double
    let rotZ: Double
    /// 沿重力竖直方向的用户线性加速度（单位 g，向上为正），用于独立判定步行脚步冲击。
    let verticalAccelG: Double
    /// 可选设备坐标系重力向量（来自 `CMDeviceMotion.gravity`，单位 g）；提供时启用世界竖直轴正交投影。
    let gravityX: Double?
    let gravityY: Double?
    let gravityZ: Double?

    init(
        timestamp: TimeInterval,
        pitch: Double,
        yaw: Double,
        roll: Double = 0,
        rotX: Double,
        rotY: Double,
        rotZ: Double,
        verticalAccelG: Double = 0,
        gravityX: Double? = nil,
        gravityY: Double? = nil,
        gravityZ: Double? = nil
    ) {
        self.timestamp = timestamp
        self.pitch = pitch
        self.yaw = yaw
        self.roll = roll
        self.rotX = rotX
        self.rotY = rotY
        self.rotZ = rotZ
        self.verticalAccelG = verticalAccelG
        self.gravityX = gravityX
        self.gravityY = gravityY
        self.gravityZ = gravityZ
    }
}

nonisolated enum HeadGestureKind: String, Sendable, Equatable {
    case nod
    case shake
    case wobble
    case circleULDR
    case circleURDL
    case tiltLeft
    case tiltRight
    case chinUp
}

nonisolated enum HeadGestureRejectReason: String, Sendable, Equatable {
    case timeout = "超时"
    case tooSlow = "太慢"
    case lowAmplitude = "幅度不够"
    case excessiveAmplitude = "幅度过大"
    case lowSpeed = "速度不够"
    case cooldown = "冷却中"
    case notStill = "未静止"
    case lowDominance = "主轴优势不够"
    case insufficientReversals = "反向次数不够"
    case outlier = "野值"
    case singleNod = "single_nod"
    case singleShake = "single_shake"
    case singleWobble = "single_wobble"
    case walkingGait = "走路抑制"
}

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

/// 50Hz 头部画圈识别器（纯 Foundation，离线可测）。
///
/// 数学与实测核对（CoreMotion 右手系：+X 仰头 +rx，+Z 左转 +rz）：
/// - 「上→左→下→右」：y = ∫rx ≈ A cos(ωt)、x = ∫rz ≈ A sin(ωt)，pitch 相对 yaw 超前 +90°（实测 +89°）；
/// - 开放鞋带公式有向面积 `0.5 * Σ(x_i y_{i+1} - x_{i+1} y_i) ≈ -0.5 * A² * ω * T < 0`（实测 26/26 窗口为负）；
/// - 反方向（「上→右→下→左」）：pitch 相对 yaw 滞后 -90°（实测 -103°），有向面积 `> 0`（实测 23/24 窗口为正）；
/// - 要求 pitch/yaw 双轴 RMS 达标且能量均衡、有向面积同号且方向一致性高、累计扫角接近一圈并持续 `circleSustainSec`，
///   天然与单轴主导的 nod / shake / wobble 互斥。
nonisolated struct HeadGestureCircleTracker: Sendable {
    struct Entry: Sendable {
        let t: TimeInterval
        let rotX: Double
        let rotY: Double
        let rotZ: Double
    }

    struct Detection: Sendable, Equatable {
        let kind: HeadGestureKind
        let signedArea: Double
        let coherence: Double
        let sweptAngleRad: Double
        let rmsPitch: Double
        let rmsYaw: Double
        let rmsRoll: Double
        let peakRate: Double
        let durationMs: Int
    }

    private var entries: [Entry] = []
    private var sustainSign: Int = 0
    private var sustainStartTime: TimeInterval = -.infinity

    mutating func reset() {
        entries.removeAll(keepingCapacity: true)
        sustainSign = 0
        sustainStartTime = -.infinity
    }

    mutating func appendAndEvaluate(
        t: TimeInterval,
        rotX: Double,
        rotY: Double,
        rotZ: Double,
        config: HeadGestureConfig
    ) -> Detection? {
        if let last = entries.last, t < last.t || t - last.t > 0.5 {
            reset()
        }
        entries.append(Entry(t: t, rotX: rotX, rotY: rotY, rotZ: rotZ))

        let keepCutoff = t - (config.circleWindowSec + 0.6)
        if entries.count > 200, let firstKeep = entries.firstIndex(where: { $0.t >= keepCutoff }) {
            if firstKeep > 0 { entries.removeFirst(firstKeep) }
        }

        let winStart = t - config.circleWindowSec
        guard let startIdx = entries.firstIndex(where: { $0.t >= winStart }) else {
            sustainSign = 0
            return nil
        }
        let n = entries.count - startIdx
        let span = t - entries[startIdx].t
        let minSpan = min(config.circleWindowSec * 0.85, 1.20)
        guard n >= 25, span >= minSpan else {
            sustainSign = 0
            return nil
        }

        var sumX2 = 0.0
        var sumY2 = 0.0
        var sumZ2 = 0.0
        var peakRate = 0.0

        // 梯形积分得到 x = ∫rz dt, y = ∫rx dt
        var xs = [Double](repeating: 0, count: n)
        var ys = [Double](repeating: 0, count: n)
        var meanX = 0.0
        var meanY = 0.0

        for k in 0 ..< n {
            let e = entries[startIdx + k]
            sumX2 += e.rotX * e.rotX
            sumY2 += e.rotY * e.rotY
            sumZ2 += e.rotZ * e.rotZ
            let pr = sqrt(e.rotX * e.rotX + e.rotZ * e.rotZ)
            if pr > peakRate { peakRate = pr }
            if k > 0 {
                let prev = entries[startIdx + k - 1]
                let dt = max(0, min(0.1, e.t - prev.t))
                xs[k] = xs[k - 1] + 0.5 * (prev.rotZ + e.rotZ) * dt
                ys[k] = ys[k - 1] + 0.5 * (prev.rotX + e.rotX) * dt
            }
            meanX += xs[k]
            meanY += ys[k]
        }

        let invN = 1.0 / Double(n)
        let rmsPitch = sqrt(sumX2 * invN)
        let rmsRoll = sqrt(sumY2 * invN)
        let rmsYaw = sqrt(sumZ2 * invN)

        let minPY = min(rmsPitch, rmsYaw)
        let maxPY = max(rmsPitch, rmsYaw)
        guard minPY >= config.circleMinAxisRms,
              maxPY > 1e-6,
              (minPY / maxPY) >= config.circleMinAxisBalance,
              rmsRoll <= maxPY * config.circleMaxRollRatio
        else {
            sustainSign = 0
            return nil
        }

        meanX *= invN
        meanY *= invN

        var varX = 0.0
        var varY = 0.0
        for k in 0 ..< n {
            xs[k] -= meanX
            ys[k] -= meanY
            varX += xs[k] * xs[k]
            varY += ys[k] * ys[k]
        }
        let stdX = sqrt(varX * invN)
        let stdY = sqrt(varY * invN)
        guard stdX > 1e-4, stdY > 1e-4 else {
            sustainSign = 0
            return nil
        }

        // 开放鞋带公式有向面积 + 归一化轨迹累计扫角
        var signedArea2 = 0.0
        var unsignedArea2 = 0.0
        var swept = 0.0
        for k in 0 ..< (n - 1) {
            let cross = xs[k] * ys[k + 1] - xs[k + 1] * ys[k]
            signedArea2 += cross
            unsignedArea2 += abs(cross)

            let u0 = xs[k] / stdX
            let v0 = ys[k] / stdY
            let u1 = xs[k + 1] / stdX
            let v1 = ys[k + 1] / stdY
            let nCross = u0 * v1 - v0 * u1
            let nDot = u0 * u1 + v0 * v1
            if abs(nCross) + abs(nDot) > 1e-9 {
                swept += atan2(nCross, nDot)
            }
        }

        let signedArea = 0.5 * signedArea2
        let unsignedArea = 0.5 * unsignedArea2
        let coherence = unsignedArea > 1e-9 ? abs(signedArea) / unsignedArea : 0
        let areaSign = signedArea < 0 ? -1 : (signedArea > 0 ? 1 : 0)
        let sweptSign = swept < 0 ? -1 : (swept > 0 ? 1 : 0)

        guard areaSign != 0,
              areaSign == sweptSign,
              abs(signedArea) >= config.circleMinSignedArea,
              coherence >= config.circleMinCoherence,
              abs(swept) >= config.circleMinSweptAngleRad
        else {
            sustainSign = 0
            return nil
        }

        if sustainSign != areaSign {
            sustainSign = areaSign
            sustainStartTime = t
        }
        guard t - sustainStartTime >= config.circleSustainSec else { return nil }

        let kind: HeadGestureKind = areaSign < 0 ? .circleULDR : .circleURDL
        let totalDurMs = Int(((span + (t - sustainStartTime)) * 1000.0).rounded())
        return Detection(
            kind: kind,
            signedArea: signedArea,
            coherence: coherence,
            sweptAngleRad: swept,
            rmsPitch: rmsPitch,
            rmsYaw: rmsYaw,
            rmsRoll: rmsRoll,
            peakRate: peakRate,
            durationMs: totalDurMs
        )
    }
}

nonisolated struct HeadGestureEvent: Sendable, Equatable {
    let kind: HeadGestureKind
    let timestamp: TimeInterval
    let peakRateRadPerSec: Double
    let durationMs: Int
    let amplitudeRad: Double
    let dominanceRatio: Double
    let reversals: Int
    let detail: String
}

nonisolated struct HeadGestureRejection: Sendable, Equatable {
    let candidate: HeadGestureKind
    let reason: HeadGestureRejectReason
    let timestamp: TimeInterval
    let peakRateRadPerSec: Double
    let amplitudeRad: Double
    let durationMs: Int
    let dominanceRatio: Double
    let reversals: Int
}

nonisolated struct HeadGestureStepOutput: Sendable, Equatable {
    var events: [HeadGestureEvent] = []
    var rejections: [HeadGestureRejection] = []
}

/// 每 10 秒统计一次 `CMDeviceMotion.timestamp` 的间隔分布（中位 / 最大 dt 与实际 Hz）。
nonisolated struct HeadGestureRateAudit: Sendable, Equatable {
    struct Report: Sendable, Equatable {
        let windowSec: Double
        let frameCount: Int
        let hz: Double
        let medianDtMs: Double
        let maxDtMs: Double
    }

    private let intervalSec: Double
    private var windowStart: TimeInterval?
    private var lastTimestamp: TimeInterval?
    private var frameCount: Int = 0
    private var dts: [Double] = []

    init(intervalSec: Double = 10.0) {
        self.intervalSec = intervalSec
    }

    mutating func reset() {
        windowStart = nil
        lastTimestamp = nil
        frameCount = 0
        dts.removeAll(keepingCapacity: true)
    }

    mutating func record(timestamp: TimeInterval) -> Report? {
        if windowStart == nil {
            windowStart = timestamp
            lastTimestamp = timestamp
            frameCount = 1
            return nil
        }
        if let prev = lastTimestamp {
            let dt = timestamp - prev
            if dt > 0, dt < 5.0 {
                dts.append(dt)
            } else if dt < 0 || dt >= 5.0 {
                // 断连或时间戳重启，重置窗口
                reset()
                windowStart = timestamp
                lastTimestamp = timestamp
                frameCount = 1
                return nil
            }
        }
        lastTimestamp = timestamp
        frameCount += 1

        guard let start = windowStart, timestamp - start >= intervalSec else { return nil }
        let elapsed = timestamp - start
        let sorted = dts.sorted()
        let medMs: Double
        if sorted.isEmpty {
            medMs = 0
        } else {
            let mid = sorted.count / 2
            let med = sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) * 0.5
            medMs = med * 1000.0
        }
        let maxMs = (sorted.last ?? 0) * 1000.0
        let hz = elapsed > 0.01 ? Double(dts.count) / elapsed : 0
        let report = Report(
            windowSec: elapsed,
            frameCount: frameCount,
            hz: hz,
            medianDtMs: medMs,
            maxDtMs: maxMs
        )
        // 开新窗，保留当前 timestamp 作下一帧差值起点
        windowStart = timestamp
        frameCount = 1
        dts.removeAll(keepingCapacity: true)
        return report
    }
}

/// 极简四步头部动作分类器（nod / shake / wobble + 冻结保留的一圈半画圈）。
///
/// 四步结构：
/// 1. 输入层：`HeadGestureGravityProjection` 唯一世界竖直正交基 + `HeadGestureOneEuroFilter3D` 低通平滑；
/// 2. 动作判定层（三轴统一逻辑）：主轴峰值触发 → 积分位移确认弧度并回正（≥45%）→ 短窗内零交叉确认（默认翻转 2 次）→ 三轴累计位移纯度择优；
/// 3. 走路抑制：单一总开关（OS 走路态 或 竖直脚步冲击，保留高速甩头离心伪影排除），真走路统一抑制所有头部手势；
/// 4. 冷却：触发后统一 0.80s 简单冷却，无多级静止重武装/合并状态机。
nonisolated struct HeadGestureClassifier: Sendable {
    var config: HeadGestureConfig

    private struct AxisSpec: Sendable {
        let kind: HeadGestureKind
        let peakRate: Double
        let minAmplitude: Double
        let maxAmplitude: Double?
        let maxDuration: Double
        let dominanceRatio: Double
        let label: String
    }

    private struct AxisTrack: Sendable {
        var startTime: TimeInterval
        var lastDir: Double
        var lastReversalTime: TimeInterval
        var reversals: Int
        var peakPrimaryRate: Double
        var pos: Double
        var peakExcursion: Double
        var peakSign: Double
        var returnedTowardCenter: Bool
        var cumNod: Double
        var cumWobble: Double
        var cumShake: Double
        var pauseSince: TimeInterval?
    }

    private struct AxisCandidate: Sendable {
        let event: HeadGestureEvent
        let cumPrimary: Double
    }

    private var filter = HeadGestureOneEuroFilter3D()
    private var lastTimestamp: TimeInterval?
    private var nodTrack: AxisTrack?
    private var wobbleTrack: AxisTrack?
    private var shakeTrack: AxisTrack?

    // 统一简单冷却 + 画圈冻结状态
    private var lastTriggerTime: TimeInterval = -.infinity
    private var circleTracker = HeadGestureCircleTracker()
    private var lastCircleMergeUntil: TimeInterval = -.infinity
    private var suppressShakeAfterCircleUntil: TimeInterval = -.infinity

    // 单一走路总开关状态（OS + 竖直步频前窗 + 高速甩头伪影排除）
    private var walkingState = HeadGestureWalkingState()
    private var gaitBuffer = HeadGestureGaitBuffer()
    private(set) var isRecording: Bool = false

    // 被拒日志节流（防 50Hz 刷屏）
    private var lastRejectLogTimes: [String: TimeInterval] = [:]

    init(config: HeadGestureConfig = .round2) {
        self.config = config
    }

    var isPhoneWalking: Bool {
        walkingState.phoneWalking
    }

    func isRecentHighSpinArtifact(at t: TimeInterval? = nil) -> Bool {
        let ts = t ?? lastTimestamp ?? 0
        return gaitBuffer.isRecentHighSpinArtifact(at: ts, config: config)
    }

    /// 更新 OS 活动状态；若耳机单方在原地高速水平甩头期间触发 walking=true 上升沿误报，则忽略并返回 false。
    @discardableResult
    mutating func setOSWalking(_ walking: Bool, source: HeadGestureActivitySource, at t: TimeInterval? = nil) -> Bool {
        let ts = t ?? lastTimestamp ?? 0
        if source == .headphone,
           walking,
           !walkingState.headphoneWalking,
           !walkingState.phoneWalking,
           gaitBuffer.isRecentHighSpinArtifact(at: ts, config: config) {
            return false
        }
        walkingState.update(source: source, walking: walking, at: ts)
        return true
    }

    mutating func setRecording(_ recording: Bool) {
        isRecording = recording
    }

    func currentWalkingTag(at t: TimeInterval? = nil) -> String {
        let ts = t ?? lastTimestamp ?? 0
        let pre = gaitBuffer.analyzePreWindow(before: ts + config.gaitPreGuardSec, config: config)
        return walkingState.tag(at: ts, holdSec: config.walkingHoldSec, verticalStepActive: pre.verticalStepActive)
    }

    mutating func reset(preserveOSActivity: Bool = true) {
        filter.reset()
        lastTimestamp = nil
        nodTrack = nil
        wobbleTrack = nil
        shakeTrack = nil
        lastTriggerTime = -.infinity
        circleTracker.reset()
        lastCircleMergeUntil = -.infinity
        suppressShakeAfterCircleUntil = -.infinity
        gaitBuffer.reset()
        if !preserveOSActivity {
            walkingState.reset()
        }
        lastRejectLogTimes.removeAll(keepingCapacity: true)
    }

    mutating func process(_ s: HeadGestureSample) -> HeadGestureStepOutput {
        var out = HeadGestureStepOutput()
        let t = s.timestamp
        guard t.isFinite, s.rotX.isFinite, s.rotY.isFinite, s.rotZ.isFinite else {
            return out
        }

        // 时间跳变（断连重启）自动复位内部窗口
        let dt: Double
        if let prev = lastTimestamp {
            let rawDt = t - prev
            if rawDt < 0 || rawDt > 0.5 {
                filter.reset()
                nodTrack = nil
                wobbleTrack = nil
                shakeTrack = nil
                circleTracker.reset()
                dt = 0.02
            } else {
                dt = max(0.002, min(0.10, rawDt))
            }
        } else {
            dt = 0.02
        }
        lastTimestamp = t

        // Step 1: 输入层 — 唯一世界竖直正交基投影 + 1-Euro Filter 平滑
        let proj = HeadGestureGravityProjection.project(
            rotX: s.rotX,
            rotY: s.rotY,
            rotZ: s.rotZ,
            gravityX: s.gravityX,
            gravityY: s.gravityY,
            gravityZ: s.gravityZ
        )
        let smoothed = filter.filter(
            t: t,
            nod: proj.omegaNod,
            wobble: proj.omegaWobble,
            shake: proj.omegaShake,
            config: config
        )
        let wNod = smoothed.nod
        let wWobble = smoothed.wobble
        let wShake = smoothed.shake

        let vertAcc = s.verticalAccelG.isFinite ? s.verticalAccelG : 0
        // gaitBuffer 喂入投影后的原始角速度，保证 4–6 rad/s 甩头高速伪影判定不因平滑衰减
        gaitBuffer.append(t: t, rotX: proj.omegaNod, rotY: proj.omegaWobble, rotZ: proj.omegaShake, verticalAccelG: vertAcc)
        walkingState.tick(at: t)

        // 统一简单冷却：触发后 cooldownSec（0.80s）内静默吸收尾段
        if t - lastTriggerTime < config.cooldownSec {
            return out
        }

        // 冻结保留：画圈（一圈半，受单一走路总开关与 2.80s 合并冷却保护）
        if t > lastCircleMergeUntil {
            if let det = circleTracker.appendAndEvaluate(t: t, rotX: wNod, rotY: wWobble, rotZ: wShake, config: config) {
                let balance = min(det.rmsPitch, det.rmsYaw) / max(max(det.rmsPitch, det.rmsYaw), 1e-4)
                let isWalking = isWalkingActive(at: t, preAnchor: t - config.circleWindowSec, includeCurrentWindow: true)
                if isWalking {
                    emitRejection(HeadGestureRejection(
                        candidate: det.kind,
                        reason: .walkingGait,
                        timestamp: t,
                        peakRateRadPerSec: det.peakRate,
                        amplitudeRad: abs(det.signedArea),
                        durationMs: det.durationMs,
                        dominanceRatio: balance,
                        reversals: 0
                    ), out: &out)
                } else {
                    let detail = String(
                        format: "area=%.3f coh=%.2f swept=%.2frad rmsP=%.2f rmsY=%.2f rmsR=%.2f walk=否",
                        det.signedArea, det.coherence, det.sweptAngleRad, det.rmsPitch, det.rmsYaw, det.rmsRoll
                    )
                    let event = HeadGestureEvent(
                        kind: det.kind,
                        timestamp: t,
                        peakRateRadPerSec: det.peakRate,
                        durationMs: det.durationMs,
                        amplitudeRad: abs(det.signedArea),
                        dominanceRatio: balance,
                        reversals: 0,
                        detail: detail
                    )
                    commitTrigger(event, out: &out)
                    return out
                }
            }
        }

        // Step 2 & 3: 三主轴统一四步判定（峰值触发 → 积分位移并回正 → 短窗零交叉 → 主轴纯度择优）
        let nodSpec = AxisSpec(
            kind: .nod,
            peakRate: config.nodPeakRate,
            minAmplitude: config.nodMinAmplitudeRad,
            maxAmplitude: config.nodMaxAmplitudeRad,
            maxDuration: config.nodMaxDurationSec,
            dominanceRatio: config.nodDominanceRatio,
            label: "点头"
        )
        let wobbleSpec = AxisSpec(
            kind: .wobble,
            peakRate: config.wobblePeakRate,
            minAmplitude: config.wobbleMinAmplitudeRad,
            maxAmplitude: nil,
            maxDuration: config.wobbleMaxDurationSec,
            dominanceRatio: config.wobbleDominanceRatio,
            label: "摆头"
        )
        let shakeSpec = AxisSpec(
            kind: .shake,
            peakRate: config.shakePeakRate,
            minAmplitude: config.shakeMinAmplitudeRad,
            maxAmplitude: config.shakeMaxAmplitudeRad,
            maxDuration: config.shakeMaxDurationSec,
            dominanceRatio: config.shakeDominanceRatio,
            label: "摇头"
        )

        let nodCand = stepAxis(spec: nodSpec, t: t, dt: dt, wNod: wNod, wWobble: wWobble, wShake: wShake, out: &out)
        let wobbleCand = stepAxis(spec: wobbleSpec, t: t, dt: dt, wNod: wNod, wWobble: wWobble, wShake: wShake, out: &out)
        let shakeCand = stepAxis(spec: shakeSpec, t: t, dt: dt, wNod: wNod, wWobble: wWobble, wShake: wShake, out: &out)

        // Step 4: 三轴择优 + 走路总开关最终裁决 + 统一 0.80s 冷却
        let ready = [nodCand, wobbleCand, shakeCand].compactMap { $0 }
        if let winner = ready.max(by: { $0.cumPrimary < $1.cumPrimary }) {
            if !otherAxisDominantInFlight(for: winner.event.kind) {
                commitTrigger(winner.event, out: &out)
                return out
            }
        }

        return out
    }

    // MARK: - 走路单一总开关

    private func isWalkingActive(at t: TimeInterval, preAnchor: TimeInterval, includeCurrentWindow: Bool = false) -> Bool {
        if walkingState.isOSWalking(at: t, holdSec: config.walkingHoldSec) {
            return true
        }
        if gaitBuffer.analyzePreWindow(before: preAnchor, config: config).verticalStepActive {
            return true
        }
        if includeCurrentWindow, gaitBuffer.analyzePreWindow(before: t, config: config).verticalStepActive {
            return true
        }
        return false
    }

    // MARK: - 三主轴统一四步核心

    private func track(for kind: HeadGestureKind) -> AxisTrack? {
        switch kind {
        case .nod: nodTrack
        case .wobble: wobbleTrack
        case .shake: shakeTrack
        default: nil
        }
    }

    private mutating func setTrack(_ v: AxisTrack?, for kind: HeadGestureKind) {
        switch kind {
        case .nod: nodTrack = v
        case .wobble: wobbleTrack = v
        case .shake: shakeTrack = v
        default: break
        }
    }

    private func otherAxisDominantInFlight(for winnerKind: HeadGestureKind) -> Bool {
        func axisCum(_ tr: AxisTrack, _ kind: HeadGestureKind) -> Double {
            switch kind {
            case .nod: tr.cumNod
            case .wobble: tr.cumWobble
            case .shake: tr.cumShake
            default: 0
            }
        }
        let checks: [(HeadGestureKind, AxisTrack?, Double)] = [
            (.nod, nodTrack, config.nodPeakRate),
            (.wobble, wobbleTrack, config.wobblePeakRate),
            (.shake, shakeTrack, config.shakePeakRate),
        ]
        for (otherKind, maybeTr, otherThresh) in checks {
            guard otherKind != winnerKind, let tr = maybeTr else { continue }
            if axisCum(tr, otherKind) > axisCum(tr, winnerKind) * 1.15 && tr.peakPrimaryRate >= otherThresh * 0.75 {
                return true
            }
        }
        return false
    }

    private mutating func stepAxis(
        spec: AxisSpec,
        t: TimeInterval,
        dt: Double,
        wNod: Double,
        wWobble: Double,
        wShake: Double,
        out: inout HeadGestureStepOutput
    ) -> AxisCandidate? {
        let primaryRate: Double = switch spec.kind {
        case .nod: wNod
        case .wobble: wWobble
        case .shake: wShake
        default: 0
        }
        let absPrimary = abs(primaryRate)
        let startRate = spec.peakRate * config.startRateRatio
        let revRate = spec.peakRate * config.reversalRateRatio
        let pauseRate = spec.peakRate * 0.30
        let minRev = config.requireDoubleGesture ? 2 : 1

        guard var tr = track(for: spec.kind) else {
            guard absPrimary >= startRate else { return nil }
            let dir: Double = primaryRate >= 0 ? 1 : -1
            let d0 = primaryRate * dt
            setTrack(AxisTrack(
                startTime: t,
                lastDir: dir,
                lastReversalTime: t,
                reversals: 0,
                peakPrimaryRate: absPrimary,
                pos: d0,
                peakExcursion: abs(d0),
                peakSign: dir,
                returnedTowardCenter: false,
                cumNod: abs(wNod * dt),
                cumWobble: abs(wWobble * dt),
                cumShake: abs(wShake * dt),
                pauseSince: nil
            ), for: spec.kind)
            return nil
        }

        let elapsed = t - tr.startTime
        if elapsed < 0 {
            setTrack(nil, for: spec.kind)
            return nil
        }

        // 1) 积分位移并检查回正（确认确实转够弧度并回摆）
        tr.pos += primaryRate * dt
        tr.peakPrimaryRate = max(tr.peakPrimaryRate, absPrimary)
        tr.cumNod += abs(wNod * dt)
        tr.cumWobble += abs(wWobble * dt)
        tr.cumShake += abs(wShake * dt)

        if abs(tr.pos) > tr.peakExcursion {
            tr.peakExcursion = abs(tr.pos)
            tr.peakSign = tr.pos >= 0 ? 1 : -1
        }
        if tr.peakExcursion >= spec.minAmplitude * 0.60 {
            let returnDrop = tr.peakExcursion - (tr.pos * tr.peakSign)
            if returnDrop >= tr.peakExcursion * config.returnToCenterRatio {
                tr.returnedTowardCenter = true
            }
        }

        // 2) 段间低速停顿检测（超过 maxPauseSec 即清零，防断续拼凑）
        let currentPause: Double
        if absPrimary <= pauseRate {
            if tr.pauseSince == nil { tr.pauseSince = t }
            currentPause = t - (tr.pauseSince ?? t)
        } else {
            tr.pauseSince = nil
            currentPause = 0
        }
        let pausedTooLong = currentPause > config.maxPauseSec
        let timedOut = elapsed > spec.maxDuration

        // 3) 短窗零交叉（速度反号）计数
        if !pausedTooLong, !timedOut,
           -tr.lastDir * primaryRate >= revRate,
           t - tr.lastReversalTime >= config.minReversalGapSec {
            tr.reversals += 1
            tr.lastDir = -tr.lastDir
            tr.lastReversalTime = t
            tr.pauseSince = nil
        }

        let cumPrimary: Double
        let cumOther: Double
        switch spec.kind {
        case .nod:
            cumPrimary = tr.cumNod
            cumOther = max(tr.cumWobble, tr.cumShake)
        case .wobble:
            cumPrimary = tr.cumWobble
            cumOther = max(tr.cumNod, tr.cumShake)
        case .shake:
            cumPrimary = tr.cumShake
            cumOther = max(tr.cumNod, tr.cumWobble)
        default:
            cumPrimary = 0
            cumOther = 0
        }
        let ratio = cumPrimary / max(cumOther, 1e-4)
        let amp = tr.peakExcursion
        let ampTooWide = spec.maxAmplitude.map { amp > $0 } ?? false

        // 4) 确认命中：峰值 + 位移在上下限内并回正 + 零交叉 + 主轴纯度
        let ready = tr.reversals >= minRev
            && tr.returnedTowardCenter
            && !pausedTooLong
            && !ampTooWide
            && elapsed >= config.minDurationSec
            && elapsed <= spec.maxDuration
            && tr.peakPrimaryRate >= spec.peakRate
            && amp >= spec.minAmplitude
            && cumPrimary >= spec.minAmplitude * 1.5
            && ratio >= spec.dominanceRatio

        if ready {
            setTrack(nil, for: spec.kind)
            let durMs = Int((elapsed * 1000).rounded())

            // 画圈后 1.5s 短冷却抑制 shake 收势余波
            if spec.kind == .shake, t < suppressShakeAfterCircleUntil {
                emitRejection(HeadGestureRejection(
                    candidate: .shake,
                    reason: .cooldown,
                    timestamp: t,
                    peakRateRadPerSec: tr.peakPrimaryRate,
                    amplitudeRad: amp,
                    durationMs: durMs,
                    dominanceRatio: ratio,
                    reversals: tr.reversals
                ), out: &out)
                return nil
            }

            // 单一走路总开关：真走路时统一拦截全部头部手势
            if isWalkingActive(at: t, preAnchor: tr.startTime) {
                emitRejection(HeadGestureRejection(
                    candidate: spec.kind,
                    reason: .walkingGait,
                    timestamp: t,
                    peakRateRadPerSec: tr.peakPrimaryRate,
                    amplitudeRad: amp,
                    durationMs: durMs,
                    dominanceRatio: ratio,
                    reversals: tr.reversals
                ), out: &out)
                return nil
            }

            let detail = String(
                format: "%@ rev=%d cumP=%.2f cumY=%.2f cumR=%.2f walk=否",
                spec.label, tr.reversals, tr.cumNod, tr.cumShake, tr.cumWobble
            )
            let ev = HeadGestureEvent(
                kind: spec.kind,
                timestamp: t,
                peakRateRadPerSec: tr.peakPrimaryRate,
                durationMs: durMs,
                amplitudeRad: amp,
                dominanceRatio: ratio,
                reversals: tr.reversals,
                detail: detail
            )
            return AxisCandidate(event: ev, cumPrimary: cumPrimary)
        }

        // 窗口超时或停顿过长 → 清理并在达到候选线时记一行被拒原因
        if pausedTooLong || timedOut {
            setTrack(nil, for: spec.kind)
            let isCandidate = tr.peakPrimaryRate >= spec.peakRate * config.candidateLogRatio
                || amp >= spec.minAmplitude * config.candidateLogRatio
            if isCandidate {
                let reason: HeadGestureRejectReason
                if isWalkingActive(at: t, preAnchor: tr.startTime) {
                    reason = .walkingGait
                } else if ampTooWide {
                    reason = spec.kind == .nod ? .excessiveAmplitude : .outlier
                } else if spec.kind == .nod && timedOut && !pausedTooLong
                    && tr.reversals >= 1
                    && tr.peakPrimaryRate >= spec.peakRate
                    && amp >= spec.minAmplitude
                    && ratio >= spec.dominanceRatio {
                    reason = .tooSlow
                } else if tr.reversals < minRev || !tr.returnedTowardCenter {
                    reason = .insufficientReversals
                } else if amp < spec.minAmplitude || cumPrimary < spec.minAmplitude * 1.5 {
                    reason = .lowAmplitude
                } else if tr.peakPrimaryRate < spec.peakRate {
                    reason = .lowSpeed
                } else if ratio < spec.dominanceRatio {
                    reason = .lowDominance
                } else {
                    reason = (spec.kind == .nod && timedOut) ? .tooSlow : .timeout
                }
                emitRejection(HeadGestureRejection(
                    candidate: spec.kind,
                    reason: reason,
                    timestamp: t,
                    peakRateRadPerSec: tr.peakPrimaryRate,
                    amplitudeRad: amp,
                    durationMs: Int((elapsed * 1000).rounded()),
                    dominanceRatio: ratio,
                    reversals: tr.reversals
                ), out: &out)
            }
            return nil
        }

        setTrack(tr, for: spec.kind)
        return nil
    }

    private mutating func commitTrigger(_ event: HeadGestureEvent, out: inout HeadGestureStepOutput) {
        out.events.append(event)
        nodTrack = nil
        wobbleTrack = nil
        shakeTrack = nil
        if event.kind == .circleULDR {
            lastTriggerTime = event.timestamp
            circleTracker.reset()
            lastCircleMergeUntil = event.timestamp + config.circleMergeWindowSec
            suppressShakeAfterCircleUntil = event.timestamp + config.circlePostSuppressShakeSec
        } else if event.kind == .circleURDL {
            circleTracker.reset()
            lastCircleMergeUntil = event.timestamp + config.circleMergeWindowSec
            suppressShakeAfterCircleUntil = event.timestamp + config.circlePostSuppressShakeSec
        } else {
            lastTriggerTime = event.timestamp
            circleTracker.reset()
        }
    }

    private mutating func emitRejection(_ rej: HeadGestureRejection, out: inout HeadGestureStepOutput) {
        let key = "\(rej.candidate.rawValue):\(rej.reason.rawValue)"
        if let prev = lastRejectLogTimes[key], rej.timestamp - prev < 0.35 {
            return
        }
        lastRejectLogTimes[key] = rej.timestamp
        out.rejections.append(rej)
    }
}

/// 头部动作触发后写入聊天窗口的本地 DEBUG 气泡文案（纯 Foundation，离线可测）。
/// 带时间戳、动作名、执行结果与关键数值，方便 Chris 直接在聊天框里长按/右键「引用」反馈误触发。
nonisolated enum HeadGestureDebugLine {
    /// 是否向聊天窗口写入本地 DEBUG 气泡（受全局设置「显示头部动作调试信息」实时控制；不影响 `[CCHeadGesture]` 诊断日志）。
    static func shouldAppendBubble(debugBubbleEnabled: Bool, chatPipelineEnabled: Bool) -> Bool {
        debugBubbleEnabled && chatPipelineEnabled
    }

    static func displayName(for kind: HeadGestureKind) -> String {
        switch kind {
        case .nod: "点头(nod)"
        case .wobble: "摆头(wobble)"
        case .shake: "摇头(shake)"
        case .circleULDR: "画圈·上左下右(circleULDR)"
        case .circleURDL: "画圈·反方向(circleURDL)"
        case .tiltLeft: "左歪头(tiltLeft)"
        case .tiltRight: "右歪头(tiltRight)"
        case .chinUp: "抬下巴(chinUp)"
        }
    }

    static func summarizeOutcome(
        kind: HeadGestureKind,
        actions: [HeadGestureAnswerArmer.Action],
        mode: HeadGestureMode
    ) -> (room: String?, summary: String) {
        for a in actions {
            switch a {
            case let .startTalking(room):
                return (room, "开始说话")
            case let .stopTalking(room):
                return (room, "结束并发送语音")
            case let .skipAudio(room):
                return (room, "跳过音频")
            case let .replay(room):
                return (room, "重播")
            case let .send(room, _, _, label):
                return (room, "选「\(label)」")
            case .log:
                continue
            }
        }
        // 没有执行动作时从日志说明简要原因（如无音频在播 / 无选项卡 / 录音中禁用 / 仅记录）
        for a in actions {
            if case let .log(msg) = a {
                if msg.contains("录音中禁用") { return (nil, "忽略(录音中禁用)") }
                if msg.contains("未勾选") { return (nil, "仅记录(未勾选)") }
                if msg.contains("没有音频在播") { return (nil, "忽略(无音频在播)") }
                if msg.contains("无选项卡") { return (nil, "忽略(无选项卡)") }
                if msg.contains("仅打日志") { return (nil, "仅记录") }
            }
        }
        if kind == .circleURDL { return (nil, "仅记录") }
        return (nil, "仅记录")
    }

    static func format(event: HeadGestureEvent, outcome: String, timeText: String) -> String {
        let name = displayName(for: event.kind)
        if event.kind == .circleULDR || event.kind == .circleURDL {
            return String(
                format: "🧪 [手势 %@] %@ → %@ | peak=%.2f dur=%dms (%@)",
                timeText, name, outcome, event.peakRateRadPerSec, event.durationMs, event.detail
            )
        }
        let walkPart = extractWalkField(from: event.detail)
        return String(
            format: "🧪 [手势 %@] %@ → %@ | peak=%.2f amp=%.2f dur=%dms ratio=%.2f walk=%@",
            timeText, name, outcome, event.peakRateRadPerSec, event.amplitudeRad,
            event.durationMs, event.dominanceRatio, walkPart
        )
    }

    static func extractWalkField(from detail: String) -> String {
        guard let r = detail.range(of: "walk=") else { return "-" }
        let tail = detail[r.upperBound...]
        if let sp = tail.firstIndex(of: " ") {
            return String(tail[..<sp])
        }
        return String(tail)
    }
}

/// 头部手势回答武装所需的单个房间快照（纯 Foundation，离线可测）。
nonisolated struct HeadGestureAnswerRoomState: Sendable, Equatable {
    let room: String
    let isActiveRoom: Bool
    let connected: Bool
    let botOn: Bool
    let wait: String
    let opts: [String]
    let optl: [String]
    let logID: String?
    let voicePlaying: Bool
    let holdingToTalk: Bool
}

/// 「头部控制」档下的四个独立手势开关（Chris 2026-12-27 17:08 定，默认全部勾上，各自单独持久化）。
nonisolated struct HeadGestureToggles: Sendable, Equatable {
    var nod: Bool = true
    var shake: Bool = true
    var wobble: Bool = true
    var circle: Bool = true

    static let allOn = HeadGestureToggles(nod: true, shake: true, wobble: true, circle: true)
    static let allOff = HeadGestureToggles(nod: false, shake: false, wobble: false, circle: false)

    func isEnabled(_ kind: HeadGestureKind) -> Bool {
        switch kind {
        case .nod: nod
        case .shake: shake
        case .wobble: wobble
        case .circleULDR: circle
        case .circleURDL, .tiltLeft, .tiltRight, .chinUp: false
        }
    }

    var enabledCount: Int {
        [nod, shake, wobble, circle].filter { $0 }.count
    }

    var logSummary: String {
        "点头=\(nod ? "开" : "关"),摇头=\(shake ? "开" : "关"),摆头=\(wobble ? "开" : "关"),画圈=\(circle ? "开" : "关")"
    }
}

/// 三档语音模式（Chris 2026-12-27 17:08 最终规格，递进关系）：
/// - `defaultMode`（默认模式）：不常开麦；头部手势不触发任何动作，仅记日志。
/// - `voiceAlwaysOn`（语音常开）：麦一直待命（未插外接麦走耳机麦 HFP，插外接麦走外接麦且静音键即说话键）；头部手势同样仅记日志。
/// - `headControl`（头部控制）：包含语音常开的全部行为，再加上四个独立勾选的头部手势（点头/摇头/摆头/画圈）。
nonisolated enum HeadGestureMode: String, Sendable, Equatable {
    case defaultMode = "default"
    case voiceAlwaysOn = "voiceAlwaysOn"
    case headControl = "headControl"

    var displayName: String {
        switch self {
        case .defaultMode: "默认模式"
        case .voiceAlwaysOn: "语音常开"
        case .headControl: "头部控制"
        }
    }

    /// 只有「头部控制」档才响应头部手势；「默认模式」与「语音常开」一律仅记日志。
    var enablesHeadControl: Bool {
        self == .headControl
    }
}

/// 头部手势回答武装状态机与动作路由器（纯逻辑，零 CoreMotion / LiveKit 依赖）。
///
/// 规则（2026-12-27 17:08 三档递进规格）：
/// - 「默认模式」与「语音常开」两档：头部手势不触发任何动作、不武装选项卡，一律仅记日志；
/// - 「头部控制」档：四项手势（点头 / 摇头 / 摆头 / 画圈）各自勾选才生效，未勾选仅记日志；
///   - 点头（pitch）：未录音 → 开始说话（`.startTalking`），录音中 → 结束并发送（`.stopTalking`）；
///   - 摇头（yaw）：未录音且有音频在播 → 跳过当前音频（`.skipAudio`）；无音频在播只打日志；
///   - 摆头（roll）：未录音且有选项卡 → 选推荐项 `opts[0]`（`cc.gesture=wobble`，`cc.optl=optl[0]`）；无选项卡只打日志；
///   - 画圈（上→左→下→右 `circleULDR`）：未录音 → 重播（`.replay`）；反方向画圈 `circleURDL` 始终仅打日志；
///   - 录音中照旧禁用摇头、摆头、画圈（防说话晃头误触）；
/// - 选项卡武装：仅在「头部控制」且「摆头」勾选时看选项卡（`wait` 非空且有效 `opts` >= 1），同一 `waitKey` 只发一次，耳机断开暂停不消费。
nonisolated struct HeadGestureAnswerArmer: Sendable {
    struct Target: Sendable, Equatable {
        let room: String
        let waitKey: String
        let wait: String
        let opts: [String]
        let optl: [String]
        let logID: String?
    }

    enum Phase: Sendable, Equatable {
        case idle
        case armed(Target)
    }

    enum Action: Sendable, Equatable {
        case log(String)
        case send(room: String, gesture: HeadGestureKind, text: String, label: String)
        case startTalking(room: String)
        case stopTalking(room: String)
        case replay(room: String)
        case skipAudio(room: String)
    }

    let config: HeadGestureConfig
    private(set) var mode: HeadGestureMode
    private(set) var toggles: HeadGestureToggles
    private(set) var phase: Phase = .idle
    private var consumedKeys: [String] = []
    private let maxConsumedKeys = 64

    init(
        config: HeadGestureConfig = .round2,
        mode: HeadGestureMode = .defaultMode,
        toggles: HeadGestureToggles = .allOn
    ) {
        self.config = config
        self.mode = mode
        self.toggles = toggles
    }

    var isArmed: Bool {
        if case .armed = phase { return true }
        return false
    }

    private var isWobbleArmedAllowed: Bool {
        mode == .headControl && toggles.wobble
    }

    /// 切换模式或四个独立手势勾选（不消费未答选项卡；若离开可武装态则清回 idle）。
    @discardableResult
    mutating func setConfig(mode nextMode: HeadGestureMode, toggles nextToggles: HeadGestureToggles) -> [Action] {
        guard nextMode != mode || nextToggles != toggles else { return [] }
        let modeChanged = nextMode != mode
        mode = nextMode
        toggles = nextToggles
        var actions: [Action] = []
        if modeChanged {
            actions.append(.log("模式切换：\(nextMode.displayName) 手势(\(nextToggles.logSummary))"))
        } else {
            actions.append(.log("手势勾选更新：模式=\(nextMode.displayName) 手势(\(nextToggles.logSummary))"))
        }
        if case let .armed(target) = phase, !isWobbleArmedAllowed {
            disarm(target: target, reason: modeChanged ? "模式切换(\(nextMode.displayName))" : "摆头手势已取消勾选", consume: false, actions: &actions)
        }
        return actions
    }

    @discardableResult
    mutating func setMode(_ next: HeadGestureMode) -> [Action] {
        setConfig(mode: next, toggles: toggles)
    }

    @discardableResult
    mutating func setToggles(_ next: HeadGestureToggles) -> [Action] {
        setConfig(mode: mode, toggles: next)
    }

    private var minOptionCount: Int { 1 }

    mutating func reconcile(
        rooms: [HeadGestureAnswerRoomState],
        headphoneConnected: Bool = true,
        now: TimeInterval = 0
    ) -> [Action] {
        _ = now
        var actions: [Action] = []

        // 1. 若当前不在「头部控制 + 摆头已勾选」，撤掉武装（不消费 waitKey）
        if !isWobbleArmedAllowed {
            if case let .armed(target) = phase {
                disarm(target: target, reason: "当前档位或摆头未启用", consume: false, actions: &actions)
            }
            return actions
        }

        // 2. 检查当前已武装目标是否仍有效（所有非手势原因均不消费 waitKey）
        if case let .armed(target) = phase {
            if let reason = invalidationReason(target: target, rooms: rooms) {
                disarm(target: target, reason: reason, consume: false, actions: &actions)
            } else if !headphoneConnected {
                disarm(target: target, reason: "耳机已断开（暂停，重戴继续）", consume: false, actions: &actions)
            }
        }

        // 3. 空闲且耳机连着时，只要有房间挂着选项卡就立刻武装（不管语音是否在播）
        if case .idle = phase, headphoneConnected {
            let minOpts = minOptionCount
            let candidates: [(HeadGestureAnswerRoomState, Target)] = rooms.compactMap { st in
                guard st.connected, !st.holdingToTalk,
                      let target = Self.makeTarget(from: st, minOptions: minOpts)
                else { return nil }
                guard !consumedKeys.contains(target.waitKey) else { return nil }
                return (st, target)
            }
            let picked = candidates.first(where: { $0.0.isActiveRoom })
                ?? candidates.first(where: { $0.0.voicePlaying })
                ?? candidates.first
            if let (_, target) = picked {
                phase = .armed(target)
                actions.append(.log(
                    "武装开始(\(mode.displayName))：房间=\(target.room) opts=\(target.opts.count) wobble(认可)=「\(target.optl[0])」"
                ))
            }
        }

        return actions
    }

    mutating func handleGesture(
        _ kind: HeadGestureKind,
        rooms: [HeadGestureAnswerRoomState] = [],
        now: TimeInterval = 0
    ) -> [Action] {
        _ = now
        guard kind == .nod || kind == .shake || kind == .wobble || kind == .circleULDR || kind == .circleURDL else { return [] }
        let tag = mode.displayName

        // 默认模式 & 语音常开：所有头部手势一律不触发动作，只记日志
        guard mode == .headControl else {
            return [.log("\(tag)：\(Self.shortChineseName(kind))（仅打日志，不触发动作）")]
        }

        if kind == .circleURDL {
            return [.log("\(tag)：反方向画圈（仅打日志，不触发动作）")]
        }

        // 未勾选该手势：仅打日志，不触发动作
        guard toggles.isEnabled(kind) else {
            return [.log("\(tag)：\(Self.shortChineseName(kind))未勾选（仅打日志，不触发动作）")]
        }

        // 录音中：摇头、摆头、画圈禁用（防说话晃头误触）；点头用于结束并发送
        if let recordingRoom = rooms.first(where: { $0.holdingToTalk })?.room {
            switch kind {
            case .nod:
                return [
                    .log("\(tag)：录音中点头 → 结束并发送（房间=\(recordingRoom)）"),
                    .stopTalking(room: recordingRoom),
                ]
            case .shake:
                return [.log("\(tag)：录音中禁用摇头（忽略，防说话晃头误触）")]
            case .wobble:
                return [.log("\(tag)：录音中禁用摆头（忽略，防说话晃头误触）")]
            case .circleULDR, .circleURDL:
                return [.log("\(tag)：录音中禁用画圈（忽略，防说话晃头误触）")]
            default:
                return []
            }
        }

        switch kind {
        case .nod:
            guard let room = rooms.first(where: { $0.isActiveRoom })?.room
                ?? rooms.first(where: { $0.connected })?.room
                ?? rooms.first?.room
            else {
                return [.log("\(tag)：点头忽略（没有可用房间）")]
            }
            return [
                .log("\(tag)：点头 → 开始说话（房间=\(room)）"),
                .startTalking(room: room),
            ]

        case .wobble:
            guard case let .armed(target) = phase,
                  let text = target.opts.first,
                  let label = target.optl.first
            else {
                return [.log("\(tag)：摆头（无选项卡，忽略）")]
            }
            var actions: [Action] = []
            actions.append(.log(
                "\(tag)：摆头（认可）→ 房间=\(target.room) gesture=wobble "
                + "idx=0/\(target.opts.count) label=「\(label)」 text=「\(text)」"
            ))
            disarm(target: target, reason: "已通过\(tag)摆头选择推荐项", consume: true, actions: &actions)
            actions.append(.send(room: target.room, gesture: .wobble, text: text, label: label))
            return actions

        case .shake:
            guard let room = rooms.first(where: { $0.isActiveRoom && $0.voicePlaying })?.room
                ?? rooms.first(where: { $0.voicePlaying })?.room
            else {
                return [.log("\(tag)：摇头（当前没有音频在播，忽略）")]
            }
            return [
                .log("\(tag)：摇头 → 跳过当前音频（房间=\(room)）"),
                .skipAudio(room: room),
            ]

        case .circleULDR:
            guard let room = rooms.first(where: { $0.isActiveRoom })?.room
                ?? rooms.first(where: { $0.voicePlaying })?.room
                ?? rooms.first(where: { $0.connected })?.room
                ?? rooms.first?.room
            else {
                return [.log("\(tag)：画圈(上左下右)忽略（没有可用房间）")]
            }
            return [
                .log("\(tag)：画圈(上左下右) → 重播当前/最近回复（房间=\(room)）"),
                .replay(room: room),
            ]

        default:
            return []
        }
    }

    private static func shortChineseName(_ kind: HeadGestureKind) -> String {
        switch kind {
        case .nod: "点头"
        case .shake: "摇头"
        case .wobble: "摆头"
        case .circleULDR: "画圈"
        case .circleURDL: "反方向画圈"
        case .tiltLeft: "左歪头"
        case .tiltRight: "右歪头"
        case .chinUp: "抬下巴"
        }
    }

    private func invalidationReason(target: Target, rooms: [HeadGestureAnswerRoomState]) -> String? {
        guard let st = rooms.first(where: { $0.room == target.room }), st.connected else {
            return "房间断开"
        }
        if st.holdingToTalk {
            return "用户按住说话"
        }
        if let newLog = st.logID, let oldLog = target.logID, !newLog.isEmpty, !oldLog.isEmpty, newLog != oldLog {
            return "新一轮开始"
        }
        let w = st.wait.trimmingCharacters(in: .whitespacesAndNewlines)
        if w.isEmpty {
            return st.botOn ? "新一轮开始" : "wait已清除"
        }
        let minOpts = minOptionCount
        guard let nextTarget = Self.makeTarget(from: st, minOptions: minOpts) else {
            return "选项不足\(minOpts)个"
        }
        if nextTarget.waitKey != target.waitKey {
            return "新问题到来"
        }
        return nil
    }

    private mutating func disarm(target: Target, reason: String, consume: Bool, actions: inout [Action]) {
        phase = .idle
        if consume {
            rememberConsumed(target.waitKey)
        }
        actions.append(.log("武装结束：房间=\(target.room) 原因=\(reason)"))
    }

    private mutating func rememberConsumed(_ key: String) {
        if !consumedKeys.contains(key) {
            consumedKeys.append(key)
            if consumedKeys.count > maxConsumedKeys {
                consumedKeys.removeFirst(consumedKeys.count - maxConsumedKeys)
            }
        }
    }

    static func makeTarget(from st: HeadGestureAnswerRoomState, minOptions: Int = 2) -> Target? {
        let w = st.wait.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return nil }
        var cleanOpts: [String] = []
        var cleanOptl: [String] = []
        for (i, rawOpt) in st.opts.enumerated() {
            let opt = rawOpt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !opt.isEmpty, !cleanOpts.contains(opt) else { continue }
            let rawLabel = st.optl.indices.contains(i)
                ? st.optl[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            cleanOpts.append(opt)
            cleanOptl.append(rawLabel.isEmpty ? opt : rawLabel)
        }
        guard cleanOpts.count >= minOptions else { return nil }
        let key = "\(st.room)|\(w)|\(cleanOpts.joined(separator: ","))|\(st.logID ?? "")"
        return Target(room: st.room, waitKey: key, wait: w, opts: cleanOpts, optl: cleanOptl, logID: st.logID)
    }

    private static func fmt(_ v: Double) -> String {
        String(format: "%.1f", v)
    }
}

/// 后台 / 锁屏采样连续性统计窗口（纯逻辑）。
nonisolated struct HeadGestureTelemetryWindow: Sendable, Equatable {
    struct Summary: Sendable, Equatable {
        let stateLabel: String
        let locked: Bool
        let elapsedSec: Double
        let sampleCount: Int
        let hz: Double
        let maxGapMs: Int
    }

    private(set) var stateLabel: String
    private(set) var locked: Bool
    private(set) var startWall: TimeInterval
    private(set) var sampleCount: Int = 0
    private(set) var lastSampleWall: TimeInterval?
    private(set) var maxGapSec: Double = 0

    init(stateLabel: String, locked: Bool, startWall: TimeInterval) {
        self.stateLabel = stateLabel
        self.locked = locked
        self.startWall = startWall
    }

    mutating func recordSample(wallNow: TimeInterval) {
        if let prev = lastSampleWall {
            let gap = max(0, wallNow - prev)
            if gap > maxGapSec { maxGapSec = gap }
        }
        lastSampleWall = wallNow
        sampleCount += 1
    }

    func snapshot(wallNow: TimeInterval) -> Summary {
        let elapsed = max(0, wallNow - startWall)
        let hz = elapsed > 0.01 ? Double(sampleCount) / elapsed : 0
        return Summary(
            stateLabel: stateLabel,
            locked: locked,
            elapsedSec: elapsed,
            sampleCount: sampleCount,
            hz: hz,
            maxGapMs: Int((maxGapSec * 1000).rounded())
        )
    }

    mutating func reset(stateLabel: String, locked: Bool, startWall: TimeInterval) {
        self.stateLabel = stateLabel
        self.locked = locked
        self.startWall = startWall
        self.sampleCount = 0
        self.lastSampleWall = nil
        self.maxGapSec = 0
    }
}

/// 手势选择短提示音的纯 Foundation WAV 合成规则（44.1kHz 16-bit PCM 单声道，各 <= 0.30 秒）。
///
/// - 选左（nod）：清脆上扬两声（C6 1046.5Hz 90ms + 20ms 间隔 + F6 1396.9Hz 120ms，共 230ms）
/// - 选中（wobble）：平稳中间一声（A5 880.0Hz 恒定平音，共 200ms）
/// - 选右（shake）：柔和下行一声（E5 659.3Hz → B4 493.9Hz 连续下滑，共 210ms）
nonisolated enum HeadGestureEarconRules {
    static let sampleRate: Int = 44_100
    static let nodDurationSec: Double = 0.23
    static let wobbleDurationSec: Double = 0.20
    static let shakeDurationSec: Double = 0.21
    static let circleDurationSec: Double = 0.24

    static func durationSec(for kind: HeadGestureKind) -> Double? {
        switch kind {
        case .nod: nodDurationSec
        case .wobble: wobbleDurationSec
        case .shake: shakeDurationSec
        case .circleULDR: circleDurationSec
        case .circleURDL, .tiltLeft, .tiltRight, .chinUp: nil
        }
    }

    static func makeWAV(for kind: HeadGestureKind) -> Data? {
        switch kind {
        case .nod:
            return encodePCM16WAV(samples: synthNod(), sampleRate: sampleRate)
        case .wobble:
            return encodePCM16WAV(samples: synthWobble(), sampleRate: sampleRate)
        case .shake:
            return encodePCM16WAV(samples: synthShake(), sampleRate: sampleRate)
        case .circleULDR:
            return encodePCM16WAV(samples: synthCircleULDR(), sampleRate: sampleRate)
        case .circleURDL, .tiltLeft, .tiltRight, .chinUp:
            return nil
        }
    }

    /// 选左（点头）：上扬两声（C6 → F6，230ms）。
    private static func synthNod() -> [Int16] {
        let sr = Double(sampleRate)
        let n = Int((nodDurationSec * sr).rounded())
        var out = [Int16](repeating: 0, count: n)
        let gain = 0.38
        for i in 0 ..< n {
            let t = Double(i) / sr
            let val: Double
            if t < 0.090 {
                // 第一声 C6 (1046.5 Hz)
                let env = envelope(localT: t, dur: 0.090, attack: 0.008, release: 0.025)
                let f = 1046.5
                val = env * (sin(2.0 * .pi * f * t) + 0.16 * sin(4.0 * .pi * f * t))
            } else if t >= 0.110 {
                // 第二声 F6 (1396.9 Hz)，上扬纯四度
                let lt = t - 0.110
                let env = envelope(localT: lt, dur: 0.120, attack: 0.008, release: 0.040)
                let f = 1396.9
                val = env * (sin(2.0 * .pi * f * lt) + 0.16 * sin(4.0 * .pi * f * lt))
            } else {
                val = 0
            }
            let clamped = max(-1.0, min(1.0, val * gain))
            out[i] = Int16((clamped * 32_767.0).rounded())
        }
        return out
    }

    /// 选中（摆头）：中间平稳一声（A5 880.0Hz，200ms）。
    private static func synthWobble() -> [Int16] {
        let sr = Double(sampleRate)
        let n = Int((wobbleDurationSec * sr).rounded())
        var out = [Int16](repeating: 0, count: n)
        let gain = 0.38
        let f = 880.0
        for i in 0 ..< n {
            let t = Double(i) / sr
            let env = envelope(localT: t, dur: wobbleDurationSec, attack: 0.010, release: 0.050)
            let val = env * (sin(2.0 * .pi * f * t) + 0.12 * sin(4.0 * .pi * f * t))
            let clamped = max(-1.0, min(1.0, val * gain))
            out[i] = Int16((clamped * 32_767.0).rounded())
        }
        return out
    }

    /// 选右（摇头）：下行一声（E5 659.3Hz → B4 493.9Hz，210ms）。
    private static func synthShake() -> [Int16] {
        let sr = Double(sampleRate)
        let n = Int((shakeDurationSec * sr).rounded())
        var out = [Int16](repeating: 0, count: n)
        let gain = 0.38
        let fStart = 659.3
        let fEnd = 493.9
        var phase = 0.0
        for i in 0 ..< n {
            let t = Double(i) / sr
            let u = min(1.0, max(0.0, t / shakeDurationSec))
            let freq = fStart + (fEnd - fStart) * u
            phase += 2.0 * .pi * freq / sr
            let env = envelope(localT: t, dur: shakeDurationSec, attack: 0.010, release: 0.055)
            let val = env * (sin(phase) + 0.14 * sin(2.0 * phase))
            let clamped = max(-1.0, min(1.0, val * gain))
            out[i] = Int16((clamped * 32_767.0).rounded())
        }
        return out
    }

    /// 画圈重播（上→左→下→右）：柔和回环弧音（G5 784Hz → C6 1046.5Hz → G5 784Hz，240ms）。
    private static func synthCircleULDR() -> [Int16] {
        let sr = Double(sampleRate)
        let n = Int((circleDurationSec * sr).rounded())
        var out = [Int16](repeating: 0, count: n)
        let gain = 0.36
        var phase = 0.0
        for i in 0 ..< n {
            let t = Double(i) / sr
            let u = min(1.0, max(0.0, t / circleDurationSec))
            let f = 784.0 + 262.5 * sin(.pi * u)
            phase += 2.0 * .pi * f / sr
            let env = envelope(localT: t, dur: circleDurationSec, attack: 0.012, release: 0.055)
            let val = env * (sin(phase) + 0.14 * sin(2.0 * phase))
            let clamped = max(-1.0, min(1.0, val * gain))
            out[i] = Int16((clamped * 32_767.0).rounded())
        }
        return out
    }

    private static func envelope(localT: Double, dur: Double, attack: Double, release: Double) -> Double {
        guard localT >= 0, localT <= dur else { return 0 }
        var e = 1.0
        if localT < attack {
            e = 0.5 - 0.5 * cos(.pi * (localT / attack))
        }
        let rem = dur - localT
        if rem < release {
            e *= 0.5 - 0.5 * cos(.pi * (rem / release))
        }
        return e
    }

    private static func encodePCM16WAV(samples: [Int16], sampleRate: Int) -> Data {
        let dataBytes = samples.count * 2
        let riffSize = 36 + dataBytes
        var d = Data(capacity: 44 + dataBytes)
        func appendASCII(_ s: String) { d.append(contentsOf: s.utf8) }
        func appendUInt32LE(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func appendUInt16LE(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        appendASCII("RIFF")
        appendUInt32LE(UInt32(riffSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32LE(16)                      // PCM chunk size
        appendUInt16LE(1)                       // PCM format
        appendUInt16LE(1)                       // mono
        appendUInt32LE(UInt32(sampleRate))
        appendUInt32LE(UInt32(sampleRate * 2))  // byte rate
        appendUInt16LE(2)                       // block align
        appendUInt16LE(16)                      // bits per sample
        appendASCII("data")
        appendUInt32LE(UInt32(dataBytes))
        for s in samples {
            var le = s.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        return d
    }
}

#if os(iOS) && canImport(CoreMotion)

import AVFoundation
import CoreMotion
import UIKit

/// 手势选择本地短提示音播放器：
/// 复用 App 现有 `AVAudioSession`（不改 category/active、不打断正在播的语音回复、混音直走耳机、不受静音键影响）。
@MainActor
private final class HeadGestureEarcon {
    static let shared = HeadGestureEarcon()

    private var players: [HeadGestureKind: AVAudioPlayer] = [:]

    private init() {}

    func prepare() {
        for kind in [HeadGestureKind.nod, HeadGestureKind.wobble, HeadGestureKind.shake, HeadGestureKind.circleULDR] {
            _ = player(for: kind)
        }
    }

    @discardableResult
    func play(_ kind: HeadGestureKind) -> Bool {
        guard let p = player(for: kind) else { return false }
        p.stop()
        p.currentTime = 0
        return p.play()
    }

    private func player(for kind: HeadGestureKind) -> AVAudioPlayer? {
        if let existing = players[kind] { return existing }
        guard let wav = HeadGestureEarconRules.makeWAV(for: kind),
              let p = try? AVAudioPlayer(data: wav, fileTypeHint: AVFileType.wav.rawValue)
        else { return nil }
        p.volume = 1.0
        p.prepareToPlay()
        players[kind] = p
        return p
    }
}

/// AirPods 头部动作识别原型（第二轮：只打 `[CCHeadGesture]` 诊断日志，不触发任何动作）。
nonisolated final class HeadGestureDetector: @unchecked Sendable {
    static let shared = HeadGestureDetector()
    static let logTag = "CCHeadGesture"

    private struct RuntimeContext: Sendable, Equatable {
        var inBackground: Bool = false
        var screenLocked: Bool = false
        var audioState: String = "普通前台"
        var isRecording: Bool = false
    }

    private let config = HeadGestureConfig.round2
    private let motionManager = CMHeadphoneMotionManager()
    private let headphoneActivityManager = CMHeadphoneActivityManager()
    private let motionActivityManager = CMMotionActivityManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "cc.headgesture.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()
    private let contextLock = NSLock()
    private var context = RuntimeContext()
    private var restartingMotion = false

    // ⬇︎ 以下只在 `motionQueue` 上读写。
    private var classifier: HeadGestureClassifier
    private var rateAudit: HeadGestureRateAudit
    private var bgWindow: HeadGestureTelemetryWindow?
    private var heartbeatWindow: HeadGestureTelemetryWindow?
    private var loggedFirstFrame = false
    private var loggedErrorOnce = false
    private var lastRateRecoveryWall: TimeInterval = -.infinity
    private var lastLoggedOSWalking: (headphone: Bool, phone: Bool) = (false, false)
    private var activityUpdatesStarted = false

    // ⬇︎ 以下只在 MainActor 上读写。
    @MainActor private var started = false
    @MainActor private var headphoneConnected = false
    @MainActor private weak var rooms: CCRooms?
    @MainActor private var observers: [NSObjectProtocol] = []
    @MainActor private var contextTimer: Timer?
    @MainActor private var armer = HeadGestureAnswerArmer(config: .round2)
    private var delegateProxy: DelegateProxy?

    private init() {
        var initial = HeadGestureConfig.round2
        initial.requireDoubleGesture = CCStore.headGestureRequireDouble
        self.classifier = HeadGestureClassifier(config: initial)
        self.rateAudit = HeadGestureRateAudit(intervalSec: initial.heartbeatIntervalSec)
    }

    /// 设置开关切换「低灵敏度」时实时生效（绝不在 MainActor 闭包里直接入队 motionQueue）。
    @MainActor
    func setRequireDoubleGesture(_ enabled: Bool) {
        applyRequireDoubleOnMotionQueue(enabled)
    }

    nonisolated private func applyRequireDoubleOnMotionQueue(_ enabled: Bool) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.config.requireDoubleGesture = enabled
            self.classifier.reset()
            self.log("设置切换：低灵敏度=\(enabled ? "开（完整来回 minRev=2）" : "关（高灵敏度 minRev=1）")")
        }
    }

    /// 三档语音模式或四个独立手势勾选变化时实时生效。
    @MainActor
    func setVoiceMode(_ mode: HeadGestureMode, toggles: HeadGestureToggles) {
        let actions = armer.setConfig(mode: mode, toggles: toggles)
        executeAnswerActions(actions)
        if started {
            reconcileAnswerArmer()
        }
    }

    @MainActor
    func start(rooms: CCRooms) {
        self.rooms = rooms
        guard !started else { return }
        started = true

        let avail = motionManager.isDeviceMotionAvailable
        let auth = Self.authDescription(CMHeadphoneMotionManager.authorizationStatus())
        let dbl = CCStore.headGestureRequireDouble
        let voiceMode = CCStore.voiceMode
        let mode = HeadGestureMode(voiceMode)
        let toggles = HeadGestureToggles(
            nod: CCStore.headGestureNod,
            shake: CCStore.headGestureShake,
            wobble: CCStore.headGestureWobble,
            circle: CCStore.headGestureCircle
        )
        _ = armer.setConfig(mode: mode, toggles: toggles)
        applyRequireDoubleOnMotionQueue(dbl)
        log(
            "启动(极简四步)：isDeviceMotionAvailable=\(avail) auth=\(auth) 模式=\(mode.displayName) "
            + "手势(\(toggles.logSummary)) 零交叉要求=\(dbl ? "2次" : "1次") "
            + "1-Euro(fc=\(fmt(config.filterMinCutoffHz))Hz β=\(fmt(config.filterBeta))) "
            + "点头(>=\(fmt(config.nodPeakRate))rad/s/\(fmt(config.nodMinAmplitudeRad))–\(fmt(config.nodMaxAmplitudeRad))rad/r>=\(fmt(config.nodDominanceRatio))/<=\(fmt(config.nodMaxDurationSec))s) "
            + "摆头(>=\(fmt(config.wobblePeakRate))rad/s/\(fmt(config.wobbleMinAmplitudeRad))rad/r>=\(fmt(config.wobbleDominanceRatio))/<=\(fmt(config.wobbleMaxDurationSec))s) "
            + "摇头(>=\(fmt(config.shakePeakRate))rad/s/\(fmt(config.shakeMinAmplitudeRad))–\(fmt(config.shakeMaxAmplitudeRad))rad/r>=\(fmt(config.shakeDominanceRatio))/<=\(fmt(config.shakeMaxDurationSec))s) "
            + "窗<=\(fmt(config.maxDurationSec))s 停顿<=\(Int((config.maxPauseSec * 1000).rounded()))ms 冷却=\(fmt(config.cooldownSec))s 走路=单一总开关"
        )

        let proxy = DelegateProxy(owner: self)
        self.delegateProxy = proxy
        motionManager.delegate = proxy
        HeadGestureEarcon.shared.prepare()

        installLifecycleObservers()
        refreshContext(reason: "启动")

        if avail {
            beginMotionUpdates(reason: "启动")
        }
        beginActivityUpdates()
    }

    // MARK: - 生命周期与音频状态感知

    @MainActor
    private func installLifecycleObservers() {
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor () -> Void) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { body() }
            })
        }

        on(UIApplication.didEnterBackgroundNotification) { [weak self] in
            self?.handleBackgroundChange(inBackground: true, reason: "进入后台")
        }
        on(UIApplication.willEnterForegroundNotification) { [weak self] in
            self?.handleBackgroundChange(inBackground: false, reason: "回到前台")
            if self?.motionManager.isDeviceMotionAvailable == true,
               self?.motionManager.isDeviceMotionActive == false {
                self?.beginMotionUpdates(reason: "回前台补起")
            }
        }
        on(UIApplication.protectedDataWillBecomeUnavailableNotification) { [weak self] in
            self?.handleLockChange(locked: true, reason: "锁屏")
        }
        on(UIApplication.protectedDataDidBecomeAvailableNotification) { [weak self] in
            self?.handleLockChange(locked: false, reason: "解锁")
        }

        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshContext(reason: nil)
                if self.motionManager.isDeviceMotionAvailable,
                   !self.motionManager.isDeviceMotionActive,
                   !self.readRestartingMotion() {
                    self.beginMotionUpdates(reason: "定时自检补起")
                }
                self.reconcileAnswerArmer()
            }
        }
        t.tolerance = 0.25
        contextTimer = t
    }

    // MARK: - 头部手势回答（武装 / 解除 / 发送）

    /// bot 状态（wait/opts/on）或房间状态变化时调用（前后台/锁屏/按住说话事件驱动）。
    @MainActor
    func botOrAudioStateChanged() {
        guard started else { return }
        refreshContext(reason: nil)
        reconcileAnswerArmer()
    }

    @MainActor
    private func snapshotRoomStates() -> [HeadGestureAnswerRoomState] {
        guard let rooms else { return [] }
        let activeName = rooms.active?.name
        return rooms.slots.map { slot in
            let snap = slot.botStatus.snap
            let local = CCLocalReplyPlayer.shared
            let syncedPlaying = CCPlaySyncDriver.shared.effective(slot.name)?.st == .playing
            let localPlaying = (local.room == slot.name && local.isPlaying)
            let remotePlaying = slot.playback.isActive && !slot.playback.isPaused
            let voicePlaying = !slot.isMuted && (
                slot.isSpeaking || localPlaying || syncedPlaying || remotePlaying
            )
            return HeadGestureAnswerRoomState(
                room: slot.name,
                isActiveRoom: slot.name == activeName,
                connected: slot.session.isConnected,
                botOn: snap?.on ?? false,
                wait: snap?.wait ?? "",
                opts: snap?.opts ?? [],
                optl: snap?.optl ?? [],
                logID: snap?.log,
                voicePlaying: voicePlaying,
                holdingToTalk: slot.isHoldingToTalk
            )
        }
    }

    @MainActor
    private func reconcileAnswerArmer() {
        let states = snapshotRoomStates()
        guard !states.isEmpty else { return }
        let actions = armer.reconcile(
            rooms: states,
            headphoneConnected: headphoneConnected,
            now: Date().timeIntervalSinceReferenceDate
        )
        executeAnswerActions(actions)
    }

    @MainActor
    private func updateHeadphoneConnectedOnMain(_ connected: Bool) {
        guard started else { return }
        if headphoneConnected != connected {
            headphoneConnected = connected
            reconcileAnswerArmer()
        }
    }

    @MainActor
    private func handleDetectedGestureOnMain(_ event: HeadGestureEvent) {
        guard started else { return }
        let states = snapshotRoomStates()
        let now = Date().timeIntervalSinceReferenceDate
        let reconcileActions = armer.reconcile(
            rooms: states,
            headphoneConnected: headphoneConnected,
            now: now
        )
        executeAnswerActions(reconcileActions)
        let actions = armer.handleGesture(event.kind, rooms: states, now: now)
        executeAnswerActions(actions)
        appendGestureDebugNotice(event: event, actions: actions)
    }

    @MainActor
    private func appendGestureDebugNotice(event: HeadGestureEvent, actions: [HeadGestureAnswerArmer.Action]) {
        guard HeadGestureDebugLine.shouldAppendBubble(
            debugBubbleEnabled: CCStore.headGestureDebugBubble,
            chatPipelineEnabled: CCChatPipeline.enabled
        ), let rooms else { return }
        let outcome = HeadGestureDebugLine.summarizeOutcome(kind: event.kind, actions: actions, mode: armer.mode)
        let targetSlot = outcome.room.flatMap { name in rooms.slots.first(where: { $0.name == name }) }
            ?? rooms.active
            ?? rooms.slots.first(where: { $0.session.isConnected })
            ?? rooms.slots.first
        guard let slot = targetSlot else { return }
        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute, .second], from: Date())
        let timeText = String(format: "%02d:%02d:%02d", comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0)
        let line = HeadGestureDebugLine.format(event: event, outcome: outcome.summary, timeText: timeText)
        slot.feed.appendLocalNotice(line)
    }

    @MainActor
    private func executeAnswerActions(_ actions: [HeadGestureAnswerArmer.Action]) {
        for action in actions {
            switch action {
            case let .log(msg):
                log(msg)
            case let .send(roomName, gesture, text, label):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部手势回答发送失败：找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                let played = HeadGestureEarcon.shared.play(gesture)
                let toneDesc: String = switch gesture {
                case .nod: "左·上扬两声"
                case .wobble: "中·平稳一声"
                case .shake: "右·下行一声"
                default: gesture.rawValue
                }
                log("播放选择提示音：gesture=\(gesture.rawValue) (\(toneDesc)) ok=\(played)")
                Task { @MainActor [weak self] in
                    let ok = await slot.quickReply.sendGesture(text, gesture: gesture.rawValue, label: label)
                    self?.log(
                        "头部手势回答发送\(ok ? "成功" : "失败")：房间=\(roomName) "
                        + "gesture=\(gesture.rawValue) label=「\(label)」"
                        + (ok ? "" : " err=\(slot.quickReply.lastError ?? "未知")")
                    )
                }
            case let .startTalking(roomName):
                guard !CCAudioSessionPolicy.shared.isSessionSuspended else {
                    log("头部控制：已挂断或休眠，忽略点头开始说话")
                    continue
                }
                guard let slot = rooms?.slots.first(where: { $0.name == roomName && $0.session.isConnected }) else {
                    log("⚠️ 头部控制：开始说话失败，房间未连接 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                CCAudioSessionPolicy.shared.reclaimIfYielded(source: "点头说话")
                slot.voiceNote.press(micAlwaysOn: slot.localMedia.isMicrophoneEnabled)
            case let .stopTalking(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部控制：结束说话失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                if slot.voiceNote.phase.isHeld {
                    slot.voiceNote.release()
                }
            case let .replay(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部手势：重播失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                let played = HeadGestureEarcon.shared.play(.circleULDR)
                log("播放选择提示音：gesture=circleULDR (画圈·回环音·重播) ok=\(played)")
                Task { @MainActor [weak self] in
                    await CCLocalReplyPlayer.shared.perform(.replay, slot: slot, fid: nil, refreshFirst: true)
                    self?.log("头部手势重播完成：房间=\(roomName) result=\(slot.playback.lastError ?? "ok")")
                }
            case let .skipAudio(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 头部手势：跳过音频失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                let played = HeadGestureEarcon.shared.play(.shake)
                log("播放选择提示音：gesture=shake (右·下行一声·跳过) ok=\(played)")
                Task { @MainActor [weak self] in
                    await CCLocalReplyPlayer.shared.perform(.skip, slot: slot, fid: nil, refreshFirst: true)
                    self?.log("头部手势跳过完成：房间=\(roomName) result=\(slot.playback.lastError ?? "ok")")
                }
            }
        }
    }

    @MainActor
    private func computeAudioState(inBackground: Bool) -> String {
        if let rooms {
            if rooms.slots.contains(where: { $0.isHoldingToTalk }) {
                return "按住说话"
            }
            if rooms.slots.contains(where: { $0.localMedia.isMicrophoneEnabled }) {
                return "语音常开(房间麦)"
            }
        }
        if CCBackgroundMic.shared.isRunning {
            let mode = CCExternalMic.shared.active ? "外接麦"
                : (CCHeadsetMute.shared.active ? "耳机静音模式" : "后台挂麦")
            return "语音常开(\(mode))"
        }
        return inBackground ? "普通后台" : "普通前台"
    }

    @MainActor
    private func isCurrentlyRecording() -> Bool {
        rooms?.slots.contains(where: { $0.isHoldingToTalk }) ?? false
    }

    @MainActor
    private func handleBackgroundChange(inBackground: Bool, reason: String) {
        let locked = !UIApplication.shared.isProtectedDataAvailable
        let audio = computeAudioState(inBackground: inBackground)
        let next = RuntimeContext(
            inBackground: inBackground,
            screenLocked: locked,
            audioState: audio,
            isRecording: isCurrentlyRecording()
        )
        updateContext(next, reason: reason)
    }

    @MainActor
    private func handleLockChange(locked: Bool, reason: String) {
        let inBg = UIApplication.shared.applicationState == .background
        let audio = computeAudioState(inBackground: inBg)
        let next = RuntimeContext(
            inBackground: inBg,
            screenLocked: locked,
            audioState: audio,
            isRecording: isCurrentlyRecording()
        )
        updateContext(next, reason: reason)
    }

    @MainActor
    private func refreshContext(reason: String?) {
        let inBg = UIApplication.shared.applicationState == .background
        let locked = !UIApplication.shared.isProtectedDataAvailable
        let audio = computeAudioState(inBackground: inBg)
        let next = RuntimeContext(
            inBackground: inBg,
            screenLocked: locked,
            audioState: audio,
            isRecording: isCurrentlyRecording()
        )
        let prev = readContext()
        if reason != nil || next != prev {
            updateContext(next, reason: reason ?? "音频状态变化")
        }
    }

    @MainActor
    private func updateContext(_ next: RuntimeContext, reason: String) {
        let prev = writeContext(next)
        let now = Date().timeIntervalSinceReferenceDate
        let active = motionManager.isDeviceMotionActive
        let avail = motionManager.isDeviceMotionAvailable
        log(
            "状态[\(reason)]：前后台=\(next.inBackground ? "后台" : "前台") "
            + "锁屏=\(next.screenLocked ? "是" : "否") 音频=\(next.audioState) "
            + "motionAvail=\(avail) motionActive=\(active)"
        )
        syncTelemetryWindow(prev: prev, next: next, now: now)
    }

    // ⚠️ 必须保持 nonisolated：在 @MainActor 方法里写给非主线程 OperationQueue / ObjC 回调的闭包，
    //    Swift 6 (-default-isolation=MainActor) 会隐式插 _swift_task_checkIsolatedSwift，
    //    回调落到 cc.headgesture.motion 队列时直接 dispatch_assert_queue_fail (SIGTRAP) 闪退。
    nonisolated private func syncTelemetryWindow(prev: RuntimeContext, next: RuntimeContext, now: TimeInterval) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            let wasBgOrLocked = prev.inBackground || prev.screenLocked
            let isBgOrLocked = next.inBackground || next.screenLocked

            if wasBgOrLocked, !isBgOrLocked {
                if let w = self.bgWindow {
                    let s = w.snapshot(wallNow: now)
                    self.log(
                        "回前台汇总：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                        + "时长=\(self.fmt(s.elapsedSec))s 期间样本=\(s.sampleCount) "
                        + "(\(self.fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                    )
                }
                self.bgWindow = nil
                self.heartbeatWindow = nil
            } else if !wasBgOrLocked, isBgOrLocked {
                self.bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
                self.heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
            } else if isBgOrLocked,
                      prev.audioState != next.audioState || prev.screenLocked != next.screenLocked {
                if let w = self.bgWindow {
                    let s = w.snapshot(wallNow: now)
                    self.log(
                        "后台段汇总：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                        + "时长=\(self.fmt(s.elapsedSec))s 期间样本=\(s.sampleCount) "
                        + "(\(self.fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                    )
                }
                self.bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
                self.heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: next.audioState, locked: next.screenLocked, startWall: now
                )
            }
        }
    }

    // MARK: - CoreMotion 订阅与处理

    /// 仅在 `motionQueue` 上调用：启动耳机 + 手机运动活动检测（走路/跑步识别）。
    /// ⚠️ 必须保持 nonisolated，避免 Swift 6 给 motionQueue 回调插 MainActor 隔离断言。
    nonisolated private func beginActivityUpdates() {
        motionQueue.addOperation { [weak self] in
            guard let self, !self.activityUpdatesStarted else { return }
            self.activityUpdatesStarted = true
            let hpAvail = self.headphoneActivityManager.isActivityAvailable
            let phoneAvail = CMMotionActivityManager.isActivityAvailable()
            self.log("启动走路检测：CMHeadphoneActivity=\(hpAvail) CMMotionActivity=\(phoneAvail)")
            if hpAvail {
                self.headphoneActivityManager.startActivityUpdates(to: self.motionQueue) { [weak self] activity, error in
                    guard let self else { return }
                    if let error {
                        self.log("⚠️ 耳机活动识别报错：\(error.localizedDescription)")
                        return
                    }
                    guard let activity else { return }
                    self.handleActivityUpdate(activity, source: .headphone)
                }
            }
            if phoneAvail {
                self.motionActivityManager.startActivityUpdates(to: self.motionQueue) { [weak self] activity in
                    guard let self, let activity else { return }
                    self.handleActivityUpdate(activity, source: .phone)
                }
            }
        }
    }

    nonisolated private func handleActivityUpdate(_ activity: CMMotionActivity, source: HeadGestureActivitySource) {
        CCMotionCaptureCore.shared.recordActivity(activity, source: source)
        // 忽略低置信度的瞬时抖动（但 stationary 且非 walking/running 时允许解除走路态）
        let isMovingOnFoot = activity.walking || activity.running
        if isMovingOnFoot && activity.confidence == .low { return }
        if !isMovingOnFoot && !activity.stationary && activity.confidence == .low { return }

        // 原地猛烈甩头（4–6 rad/s）会骗过耳机 CMHeadphoneActivityManager 上升沿误报 walking=true（12-25 10:23 实测）；
        // 统一由 classifier.setOSWalking 在手机未报走路且近期为高速水平甩头伪影时拦截。
        let accepted = classifier.setOSWalking(isMovingOnFoot, source: source)
        if !accepted {
            log("活动状态变化[耳机]：walking=\(activity.walking) running=\(activity.running) 忽略（疑似原地高速甩头伪影）")
            return
        }
        let prev = lastLoggedOSWalking
        let next: (headphone: Bool, phone: Bool) = switch source {
        case .headphone: (isMovingOnFoot, prev.phone)
        case .phone: (prev.headphone, isMovingOnFoot)
        }
        if next.headphone != prev.headphone || next.phone != prev.phone {
            lastLoggedOSWalking = next
            let confStr = activity.confidence == .high ? "高" : (activity.confidence == .medium ? "中" : "低")
            log(
                "活动状态变化[\(source.rawValue)]：walking=\(activity.walking) running=\(activity.running) "
                + "stationary=\(activity.stationary) conf=\(confStr) → 走路状态=\(classifier.currentWalkingTag())"
            )
        }
    }

    nonisolated private func beginMotionUpdates(reason: String) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            let avail = self.motionManager.isDeviceMotionAvailable
            guard avail else {
                self.log("不启动监听（\(reason)）：isDeviceMotionAvailable=false")
                return
            }
            guard !self.motionManager.isDeviceMotionActive else { return }
            self.startMotionUpdatesLocked(reason: reason)
        }
    }

    /// 仅在 `motionQueue` 上调用：实际注册 CoreMotion 回调。
    nonisolated private func startMotionUpdatesLocked(reason: String) {
        let avail = motionManager.isDeviceMotionAvailable
        guard avail else { return }
        log("开始监听耳机姿态（\(reason)）：isDeviceMotionAvailable=\(avail)")
        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, error in
            guard let self else { return }
            if let error {
                if !self.loggedErrorOnce {
                    self.loggedErrorOnce = true
                    self.log("⚠️ 运动数据回调报错：\(error.localizedDescription)")
                }
                return
            }
            guard let motion else { return }
            self.loggedErrorOnce = false
            self.handleMotion(motion)
        }
    }

    /// 低采样率（<20Hz）自愈重启：先 stop，等 CoreMotion 异步拆完（0.35s）再 start，
    /// 且重启期间忽略 stop 引发的假性 DidDisconnect，绝不在 handleConnected 里调用。
    nonisolated private func restartMotionUpdatesAfterLowRate(reason: String) {
        guard !readRestartingMotion() else { return }
        writeRestartingMotion(true)
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            if self.motionManager.isDeviceMotionActive {
                self.motionManager.stopDeviceMotionUpdates()
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                self.motionQueue.addOperation { [weak self] in
                    guard let self else { return }
                    self.writeRestartingMotion(false)
                    self.rateAudit.reset()
                    self.loggedFirstFrame = false
                    if !self.motionManager.isDeviceMotionActive {
                        self.startMotionUpdatesLocked(reason: reason)
                    }
                }
            }
        }
    }

    nonisolated private func handleConnected() {
        let avail = motionManager.isDeviceMotionAvailable
        let active = motionManager.isDeviceMotionActive
        let route = AVAudioSession.sharedInstance().currentRoute
        let outNames = route.outputs.map(\.portName).joined(separator: ",")
        log("耳机运动传感器已连接：isDeviceMotionAvailable=\(avail) active=\(active) 输出=[\(outNames)]")
        Task { @MainActor [weak self] in
            self?.updateHeadphoneConnectedOnMain(true)
        }
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.reset()
            self.rateAudit.reset()
            self.loggedFirstFrame = false
            if !self.motionManager.isDeviceMotionActive {
                self.startMotionUpdatesLocked(reason: "耳机连接")
            }
        }
    }

    nonisolated private func handleDisconnected() {
        let avail = motionManager.isDeviceMotionAvailable
        if readRestartingMotion() {
            log("耳机运动传感器断开（低采样率重启中，保留武装状态）：isDeviceMotionAvailable=\(avail)")
            return
        }
        log("耳机运动传感器已断开：isDeviceMotionAvailable=\(avail)")
        Task { @MainActor [weak self] in
            self?.updateHeadphoneConnectedOnMain(false)
        }
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.reset()
            self.rateAudit.reset()
            self.loggedFirstFrame = false
        }
    }

    nonisolated private func handleMotion(_ m: CMDeviceMotion) {
        CCMotionCaptureCore.shared.recordHeadphoneMotion(m)
        CCStemEarProbe.shared.record(m)
        let wallNow = Date().timeIntervalSinceReferenceDate
        let ctx = readContext()
        let g = m.gravity
        let gNorm = sqrt(g.x * g.x + g.y * g.y + g.z * g.z)
        let ua = m.userAcceleration
        let verticalAccelG: Double = gNorm > 0.2
            ? -(ua.x * g.x + ua.y * g.y + ua.z * g.z) / gNorm
            : 0.0
        let sample = HeadGestureSample(
            timestamp: m.timestamp,
            pitch: m.attitude.pitch,
            yaw: m.attitude.yaw,
            roll: m.attitude.roll,
            rotX: m.rotationRate.x,
            rotY: m.rotationRate.y,
            rotZ: m.rotationRate.z,
            verticalAccelG: verticalAccelG,
            gravityX: g.x,
            gravityY: g.y,
            gravityZ: g.z
        )

        if !loggedFirstFrame {
            loggedFirstFrame = true
            Task { @MainActor [weak self] in
                self?.updateHeadphoneConnectedOnMain(true)
            }
            log(
                "首帧到达：pitch=\(fmt(sample.pitch)) yaw=\(fmt(sample.yaw)) roll=\(fmt(sample.roll)) "
                + "rot=(\(fmt(sample.rotX)),\(fmt(sample.rotY)),\(fmt(sample.rotZ))) "
                + "状态=\(ctx.audioState) 后台=\(ctx.inBackground ? "是" : "否") 锁屏=\(ctx.screenLocked ? "是" : "否")"
            )
        }

        // 每 10 秒按 CMDeviceMotion.timestamp 核对真实采样率与 dt 分布；若掉到 <20Hz 自动重启恢复 50Hz
        if let report = rateAudit.record(timestamp: sample.timestamp) {
            log(
                "采样率核对：窗口=\(fmt(report.windowSec))s 帧数=\(report.frameCount) "
                + "推算=\(String(format: "%.1f", report.hz))Hz "
                + "dt中位=\(String(format: "%.1f", report.medianDtMs))ms "
                + "dt最大=\(String(format: "%.1f", report.maxDtMs))ms"
            )
            if report.hz < 20.0, report.frameCount >= 10, wallNow - lastRateRecoveryWall >= 30.0 {
                lastRateRecoveryWall = wallNow
                log("⚠️ 采样率掉到 \(String(format: "%.1f", report.hz))Hz (<20Hz)，延迟重启耳机运动订阅以恢复 50Hz")
                rateAudit.reset()
                restartMotionUpdatesAfterLowRate(reason: "低采样率自愈")
            }
        }

        if ctx.inBackground || ctx.screenLocked {
            if bgWindow == nil {
                bgWindow = HeadGestureTelemetryWindow(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
            if heartbeatWindow == nil {
                heartbeatWindow = HeadGestureTelemetryWindow(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
            bgWindow?.recordSample(wallNow: wallNow)
            heartbeatWindow?.recordSample(wallNow: wallNow)
            if let hb = heartbeatWindow, wallNow - hb.startWall >= config.heartbeatIntervalSec {
                let s = hb.snapshot(wallNow: wallNow)
                log(
                    "后台采样心跳：状态=\(s.stateLabel) 锁屏=\(s.locked ? "是" : "否") "
                    + "窗口=\(fmt(s.elapsedSec))s 样本=\(s.sampleCount) "
                    + "(\(fmt(s.hz))Hz) 最大间隔=\(s.maxGapMs)ms"
                )
                heartbeatWindow?.reset(
                    stateLabel: ctx.audioState, locked: ctx.screenLocked, startWall: wallNow
                )
            }
        }

        classifier.setRecording(ctx.isRecording)
        let step = classifier.process(sample)
        for event in step.events {
            log(
                "识别到动作：type=\(event.kind.rawValue) "
                + "peak=\(fmt(event.peakRateRadPerSec))rad/s "
                + "amp=\(fmt(event.amplitudeRad))rad "
                + "duration=\(event.durationMs)ms "
                + "ratio=\(fmt(event.dominanceRatio)) "
                + "rev=\(event.reversals) "
                + "(\(event.detail)) "
                + "状态=\(ctx.audioState) 后台=\(ctx.inBackground ? "是" : "否") 锁屏=\(ctx.screenLocked ? "是" : "否")"
            )
            if event.kind == .nod || event.kind == .shake || event.kind == .wobble
                || event.kind == .circleULDR || event.kind == .circleURDL
            {
                let detectedEvent = event
                Task { @MainActor [weak self] in
                    self?.handleDetectedGestureOnMain(detectedEvent)
                }
            }
        }
        for rej in step.rejections {
            let walkSuffix = rej.reason == .walkingGait ? " 走路=\(classifier.currentWalkingTag(at: sample.timestamp))" : ""
            log(
                "被拒：候选=\(rej.candidate.rawValue) 原因=\(rej.reason.rawValue) "
                + "peak=\(fmt(rej.peakRateRadPerSec))rad/s "
                + "amp=\(fmt(rej.amplitudeRad))rad "
                + "duration=\(rej.durationMs)ms "
                + "ratio=\(fmt(rej.dominanceRatio)) "
                + "rev=\(rej.reversals)\(walkSuffix)"
            )
        }
    }

    // MARK: - 工具

    nonisolated private func readContext() -> RuntimeContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        return context
    }

    @discardableResult
    nonisolated private func writeContext(_ next: RuntimeContext) -> RuntimeContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        let prev = context
        context = next
        return prev
    }

    nonisolated private func readRestartingMotion() -> Bool {
        contextLock.lock()
        defer { contextLock.unlock() }
        return restartingMotion
    }

    nonisolated private func writeRestartingMotion(_ value: Bool) {
        contextLock.lock()
        defer { contextLock.unlock() }
        restartingMotion = value
    }

    nonisolated private func log(_ s: String) {
        CCDiagLog.log(Self.logTag, s)
    }

    nonisolated private func fmt(_ v: Double) -> String {
        String(format: "%.2f", v)
    }

    nonisolated private static func authDescription(_ status: CMAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "notDetermined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorized: "authorized"
        @unknown default: "unknown(\(status.rawValue))"
        }
    }

    nonisolated private final class DelegateProxy: NSObject, CMHeadphoneMotionManagerDelegate, @unchecked Sendable {
        private weak var owner: HeadGestureDetector?

        init(owner: HeadGestureDetector) {
            self.owner = owner
        }

        nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
            owner?.handleConnected()
        }

        nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
            owner?.handleDisconnected()
        }
    }
}

nonisolated extension HeadGestureMode {
    init(_ mode: CCVoiceMode) {
        switch mode {
        case .defaultMode: self = .defaultMode
        case .voiceAlwaysOn: self = .voiceAlwaysOn
        case .headControl: self = .headControl
        }
    }
}

#endif
