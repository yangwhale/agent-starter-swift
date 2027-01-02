import Foundation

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
