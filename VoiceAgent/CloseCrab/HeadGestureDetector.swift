import Foundation

/// AirPods 头部动作识别原型配置（第二轮，全部参数集中在一处，方便调参）。
///
/// 基线策略：**慢跟随指数平滑基线（每帧 α = 0.01，约 2s 时间常数 @50Hz）**。
/// - 首帧直接用当前姿态初始化基线，避免冷启动收敛延迟；
/// - 仅在未处于活动动作跟踪态时缓慢更新，避免把真实点头/歪头/抬下巴漂进基线；
/// - 全部角度与野值判定均基于相对基线的 wrap-safe 偏移量（处理 yaw ±π 边界）。
nonisolated struct HeadGestureConfig: Sendable, Equatable {
    // MARK: 基线与野值
    /// 慢跟随基线平滑系数（每帧 α = 0.01）。
    var baselineAlpha: Double = 0.01
    /// pitch 相对基线超过该弧度（60°）判为野值并丢弃。
    var outlierMaxPitchRad: Double = 60.0 * .pi / 180.0
    /// yaw 相对基线超过该弧度（90°）判为野值并丢弃。
    var outlierMaxYawRad: Double = 90.0 * .pi / 180.0

    // MARK: 点头 nod
    /// 点头峰值角速度下限（rad/s；1.60 → 1.25：19:00-19:08 实测小幅点头中位 1.40 rad/s，下调后首试命中率 3/12→11/12）。
    var nodRateThreshold: Double = 1.25
    /// 点头最小角度幅度（rad，0.09 rad ≈ 5.2°；原 0.14 rad 拦掉 27 次真实轻点头，中位 0.10 rad）。
    var nodMinAmplitudeRad: Double = 0.09
    /// 点头常规时长上限（秒；收紧 1.20→0.95s 过滤说话/看屏慢低头漂移）。
    var nodMaxDurationSec: Double = 0.95
    /// 慢点头兜底时长上限（秒；收紧 1.50→1.20s，实测真点头 220–980ms，慢漂移误报在 1.34–1.50s）。
    var nodSlowMaxDurationSec: Double = 1.20
    /// 点头最短总时长（秒），过滤触碰耳机毛刺。
    var nodMinDurationSec: Double = 0.12
    /// 回位判据：相对基线偏移回到峰值偏移的该比例以内即算完成（0.45 = 45%）。
    var returnToPeakRatio: Double = 0.45

    // MARK: 摇头 shake
    /// 摇头峰值角速度下限（rad/s；2.00 → 1.65，保持 rev>=2 下零日常误报且捞回 3 次轻摇头）。
    var shakeRateThreshold: Double = 1.65
    /// 摇头最小角度幅度（rad，0.17 rad ≈ 9.7°；原 0.25 rad 拦掉 3 次 rev=2–3 的真实轻摇头）。
    var shakeMinAmplitudeRad: Double = 0.17
    /// 摇头至少需要的反向次数（2 = 左→右→左 或 右→左→右，排除扭头看一眼再回来）。
    var shakeMinReversals: Int = 2
    /// 摇头总时长上限（秒）：略放宽到 1.8s，避免连续多来回摇头被 1.5s 误杀。
    var shakeMaxDurationSec: Double = 1.8
    /// 摇头最短总时长（秒）。
    var shakeMinDurationSec: Double = 0.16
    /// 0.9s 内的连续摇头合并成一次。
    var shakeMergeWindowSec: Double = 0.90
    /// 两次反向之间的最短时间间隔（秒），过滤高频抖动。
    var minReversalGapSec: Double = 0.06
    /// 摇头反向计数角速度比例（0.45 × 1.65 ≈ 0.74 rad/s）：回中减速段比首摆稍缓，
    /// 单独放宽反向计数门槛可减少真摇头只数到 rev=1 的漏检，同时保持 rev >= 2 防扭头误报。
    var shakeReversalRateRatio: Double = 0.45
    /// 判定摇头收尾的静止/减速角速度比例。
    var shakeEndRateRatio: Double = 0.35
    /// 摇头最后一次反向后等待确认不再继续摇晃的收尾静默窗口（秒）。
    var shakeSettleHoldSec: Double = 0.12

    // MARK: 主轴优势与被拒候选门槛
    /// 主轴优势比（按幅度比：主轴幅度 / 副轴幅度 >= 1.38；实测真点头均 >= 1.80、真摇头均 >= 3.13，1.38 可滤掉低优势比误报）。
    var axisDominanceRatio: Double = 1.38
    /// 候选门槛比例：任一轴幅度或角速度达到该手势阈值的 60% 以上未触发时记录被拒原因。
    var candidateLogRatio: Double = 0.60

    // MARK: 冷却与静止重武装
    /// 识别成功后的固定冷却时长（秒）。
    var cooldownSec: Double = 0.50
    /// 动作结束后需连续相对静止满该时长（秒）才重新武装。
    var rearmStillSec: Double = 0.30
    /// 走路/晃动场景兜底重武装时长（秒）。
    var maxRearmWaitSec: Double = 2.0
    /// 相对静止阈值比例（占动作触发角速度阈值的比例，0.34 ⇒ pitch < 0.43 rad/s, yaw < 0.56 rad/s）：
    /// 走路/站立自然微晃（0.10–0.35 rad/s）视作静止，真点头/摇头之间的短停顿也能立刻重武装。
    var stillRateRatio: Double = 0.34
    var stillRateXRadPerSec: Double { nodRateThreshold * stillRateRatio }
    var stillRateYRadPerSec: Double { repeatWobbleRateThreshold * 0.55 }
    var stillRateZRadPerSec: Double { shakeRateThreshold * stillRateRatio }

    // MARK: 左右歪头并停住 tiltLeft / tiltRight
    /// 歪头进入阈值（20°）。
    var tiltEnterRad: Double = 20.0 * .pi / 180.0
    /// 歪头退出迟滞阈值（10°）。
    var tiltExitRad: Double = 10.0 * .pi / 180.0
    /// 歪头需保持的最短时长（秒）。
    var tiltHoldMinSec: Double = 0.35
    /// 歪头期间允许的 |Δpitch| 与 |Δyaw| 最大偏移（12°）。
    var tiltMaxOtherAngleRad: Double = 12.0 * .pi / 180.0

    // MARK: 抬下巴再放回 chinUp（hareeshduro 状态机）
    /// 抬下巴相对慢跟随基线的最小抬起角度（15°）。
    var chinUpEnterRad: Double = 15.0 * .pi / 180.0
    /// 抬下巴停留最短时长（秒）。
    var chinUpHoldMinSec: Double = 0.25
    /// 抬下巴停留最长时长（秒）。
    var chinUpHoldMaxSec: Double = 1.80
    /// 抬下巴回落到峰值 45% 以内的最长允许时长（秒）。
    var chinUpReturnMaxSec: Double = 0.80
    /// 抬下巴期间允许的最大 |Δyaw|（11°）。
    var chinUpMaxYawRad: Double = 11.0 * .pi / 180.0
    /// 抬下巴期间允许的最大 |Δroll|（15°）。
    var chinUpMaxRollRad: Double = 15.0 * .pi / 180.0
    /// 抬下巴离开保持区进入回落态的比例（回落到峰值 75% 以下）。
    var chinUpLeaveHoldRatio: Double = 0.75

    // MARK: 重复/一次半手势模式（默认开，可在 App 设置「手势需连做两次」切换对比）
    /// 是否启用重复手势模式（默认开：连续一次半即触发、单下幅度仍轻、段间停顿即清零；关闭则恢复单次触发）。
    var requireDoubleGesture: Bool = true
    /// 重复模式·相邻两段之间允许的最长静止/低速停顿（秒）：超过 220ms 清零重来，防「左-右，停一下，再左」误触。
    var repeatMaxPauseBetweenSegmentsSec: Double = 0.22
    /// 重复模式·点头整体峰值角速度下限（rad/s；轻快点头 0.8–2.8 rad/s，挡掉慢速活动脖子）。
    var repeatNodRateThreshold: Double = 0.80
    /// 重复模式·点头每段最低角速度（rad/s，确保 3 段里每一段都是有效摆动而非慢拧）。
    var repeatNodMinSegmentRate: Double = 0.65
    /// 重复模式·点头反向计数角速度下限（rad/s；下-上-下 3 个方向段 / 2 次反向）。
    var repeatNodReversalRate: Double = 0.50
    /// 重复模式·点头单程最小幅度（rad ≈ 3.2°；保持轻点头灵敏度不丢）。
    var repeatNodMinAmplitudeRad: Double = 0.055
    /// 重复模式·点头所需最少反向次数（2 = 下-上-下 3 段，一次半即触发，不强求回中位）。
    var repeatNodMinReversals: Int = 2
    /// 重复模式·点头最短/最长总时长（秒；今晚连续一次半实测 580–620ms，收紧上限 2.00→1.10s 挡掉慢转/停顿）。
    var repeatNodMinDurationSec: Double = 0.16
    var repeatNodMaxDurationSec: Double = 1.10
    /// 重复模式·点头相邻两次反向最大间隔（秒；1.20→0.55s，防止慢悠悠单段拖长凑数）。
    var repeatNodMaxReversalGapSec: Double = 0.55

    /// 重复模式·摇头整体峰值角速度下限（rad/s；保持轻摇头好认、挡掉慢速活动脖子）。
    var repeatShakeRateThreshold: Double = 1.05
    /// 重复模式·摇头每段最低角速度（rad/s）。
    var repeatShakeMinSegmentRate: Double = 0.85
    /// 重复模式·摇头反向计数角速度下限（rad/s；左-右-左 3 个方向段 / 2 次反向）。
    var repeatShakeReversalRate: Double = 0.65
    /// 重复模式·摇头单程最小幅度（rad ≈ 5.7°；保持轻摇头灵敏度）。
    var repeatShakeMinAmplitudeRad: Double = 0.10
    /// 重复模式·摇头所需最少反向次数（2 = 左-右-左 3 段，一次半即触发）。
    var repeatShakeMinReversals: Int = 2
    /// 重复模式·摇头最短/最长总时长（秒；今晚连续一次半实测 520–560ms，收紧上限 2.20→1.20s）。
    var repeatShakeMinDurationSec: Double = 0.18
    var repeatShakeMaxDurationSec: Double = 1.20
    /// 重复模式·摇头相邻两次反向最大间隔（秒；1.20→0.55s）。
    var repeatShakeMaxReversalGapSec: Double = 0.55
    /// 重复模式·摇头专属主轴纯度下限（1.38 → 2.05：基于 12-25 09:43 实测挡掉 1.51/1.82/1.83 三轴混动误触，保留 2.47/3.82 真摇头；不影响 nod/wobble）。
    var repeatShakeAxisDominanceRatio: Double = 2.05

    /// 重复模式·摆头（印度式点头，roll 轴）整体峰值角速度下限（rad/s；与点头/摇头一致，挡掉慢速活动脖子）。
    var repeatWobbleRateThreshold: Double = 0.85
    /// 重复模式·摆头每段最低角速度（rad/s）。
    var repeatWobbleMinSegmentRate: Double = 0.70
    /// 重复模式·摆头反向计数角速度下限（rad/s；左歪-右歪-左歪 3 个方向段 / 2 次反向）。
    var repeatWobbleReversalRate: Double = 0.55
    /// 重复模式·摆头单程最小幅度（rad ≈ 4.6°；保持轻摆头灵敏度）。
    var repeatWobbleMinAmplitudeRad: Double = 0.08
    /// 重复模式·摆头所需最少反向次数（2 = 左歪-右歪-左歪 3 段，一次半即触发）。
    var repeatWobbleMinReversals: Int = 2
    /// 重复模式·摆头最短/最长总时长（秒；与点头/摇头一致，挡掉慢歪/停顿）。
    var repeatWobbleMinDurationSec: Double = 0.16
    var repeatWobbleMaxDurationSec: Double = 1.20
    /// 重复模式·摆头相邻两次反向最大间隔（秒）。
    var repeatWobbleMaxReversalGapSec: Double = 0.55

    // MARK: 走路检测与步态抑制（nod / shake 抬高门槛 + 步态节律抑制；wobble 照常）
    /// OS 活动态从 walking/running 切回静止后的短暂惯性保持（秒）。
    var walkingHoldSec: Double = 2.0
    /// 候选开始前的步态前窗长度（秒）与避开候选起点的保护间隔（秒）。
    var gaitPreWindowSec: Double = 2.20
    var gaitPreGuardSec: Double = 0.08
    /// 连续手势串排除参数：相邻尝试间隔 <= 0.55s 视为同一串手势，前窗锚点锁定在该串起点之前（最长回溯 2.5s），
    /// 防止正在识别的这一串点头/重试点头本身进入步态检测窗口造成自我锁死。
    var gaitBurstContinuationGapSec: Double = 0.55
    var gaitBurstMaxExclusionSec: Double = 2.50
    /// 独立走路证据·竖直 userAcceleration 步频冲击：必须有 OS 活动态或竖直冲击步频才算走路，绝不单凭 pitch 节律判走路。
    var gaitVerticalAccelThreshold: Double = 0.14
    var gaitVerticalAccelMinRms: Double = 0.09
    var gaitMinVerticalStepReversals: Int = 4
    /// 原地高速甩头离心伪影防护：|ω| >= 2.50 rad/s 或水平摇头 |ω_shake| >= 2.00 rad/s 的帧由耳机偏心旋转主导线性加速度，
    /// 不计入脚步竖直冲击；窗口内高转速帧占比 >= 22% 判为原地旋转伪影，不误判竖直步频走路。
    var gaitHighSpinRateRadPerSec: Double = 2.50
    var gaitHighYawSpinRateRadPerSec: Double = 2.00
    var gaitHighSpinArtifactRatio: Double = 0.22
    /// 步态节律辅助判定（仅在已有独立走路证据时生效）：前窗 pitch 交替反向角速度门槛（rad/s）、单半周间隔范围（秒）、最少交替次数。
    var gaitCadenceRateThreshold: Double = 0.35
    var gaitMinHalfPeriodSec: Double = 0.14
    var gaitMaxHalfPeriodSec: Double = 0.50
    var gaitMinCadenceReversals: Int = 3
    /// 多轴持续剧烈晃动辅助指标（仅在已有独立走路证据时生效）：前窗三轴合成角速度 RMS >= 0.85 rad/s 且活跃帧占比 >= 50%。
    var gaitTurbulenceRms: Double = 0.85
    var gaitTurbulenceActiveRate: Double = 0.55
    var gaitTurbulenceActiveRatio: Double = 0.50
    /// 走路态（非录音）下点头抬高门槛（11:22–11:23 四次误触 ratio 均在 1.44–1.97 且伴有强背景晃动）。
    var walkingNodRateThreshold: Double = 1.60
    var walkingNodMinSegmentRate: Double = 1.20
    var walkingNodMinAmplitudeRad: Double = 0.13
    var walkingNodMaxDurationSec: Double = 0.65
    var walkingNodAxisDominanceRatio: Double = 2.10
    /// 走路态（非录音）下步态节律活跃时，刻意点头峰值需显著高于前窗步态 pitch 峰值（>= 1.55×），纯周期步态一律拦截。
    var walkingNodProminenceRatio: Double = 1.55
    /// 走路态（录音中结束发送）下点头仅适当抬高门槛，绝不因前窗步态峰值或连续反向整段禁用。
    var walkingRecordingNodRateThreshold: Double = 1.40
    var walkingRecordingNodMinSegmentRate: Double = 1.00
    var walkingRecordingNodMinAmplitudeRad: Double = 0.10
    var walkingRecordingNodMaxDurationSec: Double = 0.85
    var walkingRecordingNodAxisDominanceRatio: Double = 1.85
    /// 走路态下摇头抬高门槛（防走路东张西望/转头误触；温和抬高不锁死，挡掉 09:31:59 walk=是 ratio=2.82 dur=700ms pause=100ms 误触，保留走路中干脆真摇头）。
    var walkingShakeRateThreshold: Double = 2.20
    var walkingShakeMinSegmentRate: Double = 1.60
    var walkingShakeMinAmplitudeRad: Double = 0.18
    var walkingShakeMaxDurationSec: Double = 0.65
    var walkingShakeMaxPauseSec: Double = 0.10
    var walkingShakeAxisDominanceRatio: Double = 3.00
    var walkingShakeProminenceRatio: Double = 1.45

    // MARK: 画圈 circleULDR（上→左→下→右，重播）/ circleURDL（反方向，仅打日志）
    /// 画圈滑动分析窗口时长（秒）：22:20 实测 0.66–0.71Hz（一圈 1.41–1.52s，一圈半 2.11–2.27s），
    /// 扩到 2.40s（1.25→2.40s）确保真实画一圈半稳稳装进窗口。
    var circleWindowSec: Double = 2.40
    /// 窗口内连续满足画圈条件且有向面积同号的最短持续时间（秒；窗口扩至 2.40s 后取 0.16s 防抖）。
    var circleSustainSec: Double = 0.16
    /// pitch(rx) 与 yaw(rz) 各自窗口 RMS 最低门槛（rad/s；实测画圈 0.7–1.1 rad/s）。
    var circleMinAxisRms: Double = 0.45
    /// pitch/yaw 能量均衡度下限：min(rmsP, rmsY) / max(rmsP, rmsY) >= 0.62（0.45→0.62，拦掉扁弧如 0.68 vs 1.40）。
    var circleMinAxisBalance: Double = 0.62
    /// roll(ry) RMS 与 max(rmsP, rmsY) 的比值上限（实测画圈 roll 约为 pitch/yaw 一半，0.90 防止摆头串类）。
    var circleMaxRollRatio: Double = 0.90
    /// 去均值 (x=∫rz, y=∫rx) 开放鞋带公式有向面积绝对值下限（rad²；0.08→0.15，拦掉 0.086–0.133 擦边误触，22:20 下界一圈半约 0.23–0.25 rad²）。
    var circleMinSignedArea: Double = 0.15
    /// 有向面积方向一致性 |signedArea| / unsignedArea 下限（连续同向画圈接近 0.85–1.00，往返/折线接近 0）。
    var circleMinCoherence: Double = 0.65
    /// 归一化轨迹累计扫角绝对值下限（rad；4.2→9.2 rad ≈ 527°，严格要求至少一圈半，拦掉 240°–360° 弯弧/单圈误触）。
    var circleMinSweptAngleRad: Double = 9.2
    /// 触发画圈后的连续画圈冷却/合并窗口（秒；1.20→2.80s，防 09:32 类连续刷屏连发）。
    var circleMergeWindowSec: Double = 2.80
    /// 画圈（circleULDR / circleURDL）触发后抑制 shake 的短冷却时长（秒），防止画圈收势余波误触摇头。
    var circlePostSuppressShakeSec: Double = 1.50

    // MARK: 诊断与采样率核对
    /// 后台 / 锁屏采样心跳与 timestamp 采样率核对周期（秒）。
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
    case lowAmplitude = "幅度不够"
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

/// 50Hz 步态节律与前窗背景晃动检测（纯 Foundation，离线可测）。
///
/// ⚠️ 重要约束：独立走路证据仅来自 OS 活动态（`HeadGestureWalkingState`）或竖直用户加速度冲击步频（`verticalStepActive`）；
/// 头部 pitch 节律（`pitchRhythmActive`）只能作为已有走路证据时的辅助突出度判据，绝不能单独把坐着连续点头判成走路。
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
        let pitchCadenceReversals: Int
        let prePitchPeak: Double
        let preYawPeak: Double
        let preRmsTotal: Double
        let preActiveRatio: Double
        let pitchRhythmActive: Bool
        /// 窗口由高速原地转头（|ω| >= 2.5 rad/s 或 |ω_shake| >= 2.0 rad/s）主导，线性加速度受耳机偏心离心伪影污染，不是真实走路。
        let rotationalArtifact: Bool
        /// 窗口内高速水平摇头帧（|ω_shake| >= 2.0 rad/s）占比，用于精准拦截耳机 CMHeadphoneActivityManager 上升沿误报 walking=true。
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

    /// 分析候选/手势串起点之前 `[anchorTime - preWindow, anchorTime - preGuard]` 的独立竖直步频冲击与背景晃动强度。
    func analyzePreWindow(before anchorTime: TimeInterval, config: HeadGestureConfig) -> Summary {
        let lo = anchorTime - config.gaitPreWindowSec
        let hi = anchorTime - config.gaitPreGuardSec
        return analyzeRange(lo: lo, hi: hi, config: config)
    }

    /// 检查最近窗口 `[t - 3.0s, t]` 是否由高速原地水平甩头主导且缺乏低转速竖直脚步冲击（用于拦截耳机活动分类器上升沿误报 walking=true）。
    func isRecentHighSpinArtifact(at t: TimeInterval, config: HeadGestureConfig) -> Bool {
        let s = analyzeRange(lo: t - 3.0, hi: t, config: config)
        return s.rotationalArtifact && !s.verticalStepActive && s.highYawSpinRatio >= 0.15
    }

    private func analyzeRange(lo: TimeInterval, hi: TimeInterval, config: HeadGestureConfig) -> Summary {
        var count = 0
        var lowSpinCount = 0
        var highSpinCount = 0
        var highYawSpinCount = 0
        var sumSq = 0.0
        var sumLowSpinVertSq = 0.0
        var activeCount = 0
        var maxPitch = 0.0
        var maxYaw = 0.0

        var lastPitchSign = 0
        var lastPitchPeakTime: TimeInterval = -.infinity
        var cadenceReversals = 0

        var lastVertSign = 0
        var lastVertPeakTime: TimeInterval = -.infinity
        var vertReversals = 0

        let highSpinSq = config.gaitHighSpinRateRadPerSec * config.gaitHighSpinRateRadPerSec

        for e in entries {
            guard e.t >= lo else { continue }
            if e.t > hi { break }
            count += 1
            let ax = abs(e.rotX)
            let az = abs(e.rotZ)
            let av = abs(e.verticalAccelG)
            if ax > maxPitch { maxPitch = ax }
            if az > maxYaw { maxYaw = az }
            let magSq = e.rotX * e.rotX + e.rotY * e.rotY + e.rotZ * e.rotZ
            sumSq += magSq
            if magSq >= config.gaitTurbulenceActiveRate * config.gaitTurbulenceActiveRate {
                activeCount += 1
            }
            let isHighYaw = az >= config.gaitHighYawSpinRateRadPerSec
            if isHighYaw {
                highYawSpinCount += 1
            }
            if magSq >= highSpinSq || isHighYaw {
                highSpinCount += 1
            } else {
                // 仅在低/中角速度帧统计竖直步频冲击，避免 4–6 rad/s 原地甩头离心加速度伪装成脚步冲击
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
            if ax >= config.gaitCadenceRateThreshold {
                let sign = e.rotX >= 0 ? 1 : -1
                if lastPitchSign == 0 {
                    lastPitchSign = sign
                    lastPitchPeakTime = e.t
                } else if sign != lastPitchSign {
                    let dt = e.t - lastPitchPeakTime
                    if dt >= config.gaitMinHalfPeriodSec && dt <= config.gaitMaxHalfPeriodSec {
                        cadenceReversals += 1
                        lastPitchSign = sign
                        lastPitchPeakTime = e.t
                    } else if dt > config.gaitMaxHalfPeriodSec {
                        // 间隔太长，重起一段步频计数
                        lastPitchSign = sign
                        lastPitchPeakTime = e.t
                    }
                }
            }
        }

        let rms = count > 0 ? sqrt(sumSq / Double(count)) : 0
        let vertRms = lowSpinCount > 0 ? sqrt(sumLowSpinVertSq / Double(lowSpinCount)) : 0
        let activeRatio = count > 0 ? Double(activeCount) / Double(count) : 0
        let highSpinRatio = count > 0 ? Double(highSpinCount) / Double(count) : 0
        let highYawSpinRatio = count > 0 ? Double(highYawSpinCount) / Double(count) : 0
        let rotationalArtifact = count >= 15 && highSpinRatio >= config.gaitHighSpinArtifactRatio
        let verticalStepActive = !rotationalArtifact
            && lowSpinCount >= 20
            && vertReversals >= config.gaitMinVerticalStepReversals
            && vertRms >= config.gaitVerticalAccelMinRms
        let pitchRhythm = cadenceReversals >= config.gaitMinCadenceReversals
            || (count >= 25 && rms >= config.gaitTurbulenceRms && activeRatio >= config.gaitTurbulenceActiveRatio)
        return Summary(
            sampleCount: count,
            verticalStepReversals: vertReversals,
            preVerticalAccelRms: vertRms,
            verticalStepActive: verticalStepActive,
            pitchCadenceReversals: cadenceReversals,
            prePitchPeak: maxPitch,
            preYawPeak: maxYaw,
            preRmsTotal: rms,
            preActiveRatio: activeRatio,
            pitchRhythmActive: pitchRhythm,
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

/// 纯逻辑头部动作分类器（nod / shake / tiltLeft / tiltRight / chinUp + 被拒原因）。
///
/// 设计要点：
/// 1. 使用慢跟随基线（每帧 α = 0.01），首帧初始化，活动手势进行中冻结基线；
/// 2. 先做野值丢弃（相对基线 |Δpitch|>60° 或 |Δyaw|>90° 或非有限值）；
/// 3. 冷却 0.5s + 静止 0.3s（|rotX|<0.10, |rotZ|<0.15）后重新武装；
/// 4. shake 要求至少 2 次反向且 0.9s 内连续摇头合并成一次；
/// 5. nod 要求回到峰值 45% 以内、常规 1.2s / 慢点头兜底 1.5s；
/// 6. tiltLeft / tiltRight 要求 |Δroll|≥20° 保持 ≥350ms、退出阈值 10°、期间 |Δpitch|,|Δyaw|<12°；
/// 7. chinUp 要求相对基线抬起 Δpitch≥+15° 停留 0.25–1.8s、0.8s 内回落至 45% 以内、期间 |Δyaw|≤11° 且 |Δroll|≤15°。
nonisolated struct HeadGestureClassifier: Sendable {
    var config: HeadGestureConfig

    private struct RepeatTrack: Sendable {
        var startTime: TimeInterval
        var startPitch: Double
        var startYaw: Double
        var startRoll: Double
        var lastDir: Double
        var lastReversalTime: TimeInterval
        var reversals: Int
        var peakPrimaryRate: Double
        var peakOtherRate: Double
        var currentSegPeakRate: Double
        var maxPrimaryPos: Double
        var maxPrimaryNeg: Double
        var cumPitch: Double
        var cumYaw: Double
        var cumRoll: Double
        /// 启用重力投影时，用投影角速度积分得到的主轴净位移（避免低头时 Euler 姿态角 roll/yaw 耦合）。
        var integratedPrimary: Double = 0
        var settleSince: TimeInterval?
        var maxPauseSec: Double
    }

    private struct RepeatCandidate: Sendable {
        let event: HeadGestureEvent
        let cumPrimary: Double
    }

    private struct Baseline: Sendable {
        var pitch: Double
        var yaw: Double
        var roll: Double
    }

    private struct NodTrack: Sendable {
        var startTime: TimeInterval
        var startPitch: Double
        var startYaw: Double
        var startRoll: Double
        var peakRate: Double
        var peakYawRate: Double
        var peakPitchAmp: Double
        var peakPitchSign: Double // +1 or -1
        var maxYawAmp: Double
        var maxRollAmp: Double
        var sawPeak: Bool
        var lastRateSign: Double
    }

    private struct ShakeTrack: Sendable {
        var startTime: TimeInterval
        var startPitch: Double
        var startYaw: Double
        var startRoll: Double
        var lastDir: Double
        var lastReversalTime: TimeInterval
        var reversals: Int
        var peakRate: Double
        var maxYawPos: Double
        var maxYawNeg: Double
        var maxPitchAmp: Double
        var maxRollAmp: Double
        var settleSince: TimeInterval?
    }

    private enum TiltState: Sendable {
        case idle
        case holding(dir: Double, startTime: TimeInterval, peakRollAmp: Double, peakRate: Double, maxOtherAmp: Double)
        case latched(dir: Double) // 已触发，等待 |Δroll| <= tiltExitRad 才退出
    }

    private enum ChinUpState: Sendable {
        case idle
        case holding(startTime: TimeInterval, peakPitch: Double, peakRate: Double, maxYawAmp: Double, maxRollAmp: Double)
        case returning(
            startTime: TimeInterval,
            holdEndTime: TimeInterval,
            holdDuration: Double,
            peakPitch: Double,
            peakRate: Double,
            maxYawAmp: Double,
            maxRollAmp: Double
        )
    }

    private var baseline: Baseline?
    private var lastSample: HeadGestureSample?
    private var nodTrack: NodTrack?
    private var shakeTrack: ShakeTrack?
    private var repeatNodTrack: RepeatTrack?
    private var repeatShakeTrack: RepeatTrack?
    private var repeatWobbleTrack: RepeatTrack?
    private var tiltState: TiltState = .idle
    private var chinUpState: ChinUpState = .idle

    // 冷却与静止重武装（nod/shake 与纯日志的 tilt/chinUp 各自独立，避免 chinUp 误触锁死点头/摇头）
    private var lastTriggerTime: TimeInterval = -.infinity
    private var lastTriggerKind: HeadGestureKind?
    private var lastAuxTriggerTime: TimeInterval = -.infinity
    private var lastShakeMergeUntil: TimeInterval = -.infinity
    private var armed: Bool = true
    private var stillSince: TimeInterval?

    // 走路检测（OS 活动状态 + 50Hz 独立竖直步频前窗缓冲 + 当前手势串排除锚点）
    private var walkingState = HeadGestureWalkingState()
    private var gaitBuffer = HeadGestureGaitBuffer()
    private var circleTracker = HeadGestureCircleTracker()
    private var lastCircleMergeUntil: TimeInterval = -.infinity
    /// 画圈触发后的短冷却截止时间（在此之前抑制 shake 防止收势余波误触）。
    private var suppressShakeAfterCircleUntil: TimeInterval = -.infinity
    private(set) var isRecording: Bool = false
    private var nodBurstStartTime: TimeInterval?
    private var nodBurstLastEndTime: TimeInterval = -.infinity
    private var shakeBurstStartTime: TimeInterval?
    private var shakeBurstLastEndTime: TimeInterval = -.infinity

    // 野值 / 被拒日志节流（防止姿势偏移时 50Hz 刷屏）
    private var lastOutlierLogTime: TimeInterval = -.infinity
    private var lastRejectLogTimes: [String: TimeInterval] = [:]

    init(config: HeadGestureConfig = .round2) {
        self.config = config
    }

    var isPhoneWalking: Bool {
        walkingState.phoneWalking
    }

    func isRecentHighSpinArtifact(at t: TimeInterval? = nil) -> Bool {
        let ts = t ?? lastSample?.timestamp ?? 0
        return gaitBuffer.isRecentHighSpinArtifact(at: ts, config: config)
    }

    /// 更新 OS 活动状态；若耳机单方在原地高速水平甩头期间触发 walking=true 上升沿误报，则忽略并返回 false。
    @discardableResult
    mutating func setOSWalking(_ walking: Bool, source: HeadGestureActivitySource, at t: TimeInterval? = nil) -> Bool {
        let ts = t ?? lastSample?.timestamp ?? 0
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
        let ts = t ?? lastSample?.timestamp ?? 0
        var anchor = ts + config.gaitPreGuardSec
        if let tr = repeatNodTrack {
            anchor = min(anchor, min(tr.startTime, nodBurstStartTime ?? tr.startTime))
        } else if let burst = nodBurstStartTime, ts - nodBurstLastEndTime <= config.gaitBurstContinuationGapSec {
            anchor = min(anchor, burst)
        }
        let pre = gaitBuffer.analyzePreWindow(before: anchor, config: config)
        let osWalk = walkingState.isOSWalking(at: ts, holdSec: config.walkingHoldSec)
        return walkingState.tag(
            at: ts,
            holdSec: config.walkingHoldSec,
            verticalStepActive: pre.verticalStepActive,
            pitchRhythmActive: (osWalk || pre.verticalStepActive) && pre.pitchRhythmActive
        )
    }

    mutating func reset(preserveOSActivity: Bool = true) {
        baseline = nil
        lastSample = nil
        nodTrack = nil
        shakeTrack = nil
        repeatNodTrack = nil
        repeatShakeTrack = nil
        repeatWobbleTrack = nil
        tiltState = .idle
        chinUpState = .idle
        lastTriggerTime = -.infinity
        lastTriggerKind = nil
        lastAuxTriggerTime = -.infinity
        lastShakeMergeUntil = -.infinity
        armed = true
        stillSince = nil
        gaitBuffer.reset()
        circleTracker.reset()
        lastCircleMergeUntil = -.infinity
        suppressShakeAfterCircleUntil = -.infinity
        nodBurstStartTime = nil
        nodBurstLastEndTime = -.infinity
        shakeBurstStartTime = nil
        shakeBurstLastEndTime = -.infinity
        if !preserveOSActivity {
            walkingState.reset()
        }
        lastOutlierLogTime = -.infinity
        lastRejectLogTimes.removeAll()
    }

    private mutating func emitRejection(_ rej: HeadGestureRejection, out: inout HeadGestureStepOutput) {
        let key = "\(rej.candidate.rawValue)|\(rej.reason.rawValue)"
        if let prev = lastRejectLogTimes[key], rej.timestamp - prev < 0.8 {
            return
        }
        lastRejectLogTimes[key] = rej.timestamp
        out.rejections.append(rej)
    }

    mutating func process(_ s: HeadGestureSample) -> HeadGestureStepOutput {
        var out = HeadGestureStepOutput()
        let t = s.timestamp

        // 0. 非有限数直接丢弃
        guard s.pitch.isFinite, s.yaw.isFinite, s.roll.isFinite,
              s.rotX.isFinite, s.rotY.isFinite, s.rotZ.isFinite else {
            return out
        }

        // 1. 首帧初始化慢跟随基线
        guard let base = baseline else {
            baseline = Baseline(pitch: s.pitch, yaw: s.yaw, roll: s.roll)
            lastSample = s
            return out
        }

        // 2. 野值过滤：单帧角度跳变（pitch 超 60° / yaw 超 90°）或极端角速度（>15 rad/s）丢弃。
        //    不拿相对慢基线的绝对偏角判野值，避免正常转身 >90° 被误杀并锁死基线。
        let dt = lastSample.map { max(0.0, min(0.1, t - $0.timestamp)) } ?? 0.02
        let rawStepDp = lastSample.map { Self.wrapAngle(s.pitch - $0.pitch) } ?? 0
        let rawStepDy = lastSample.map { Self.wrapAngle(s.yaw - $0.yaw) } ?? 0
        let rawStepDr = lastSample.map { Self.wrapAngle(s.roll - $0.roll) } ?? 0
        let extremeRate = max(abs(s.rotX), max(abs(s.rotY), abs(s.rotZ))) > 15.0
        if abs(rawStepDp) > config.outlierMaxPitchRad || abs(rawStepDy) > config.outlierMaxYawRad || extremeRate {
            if t - lastOutlierLogTime >= 0.5 {
                lastOutlierLogTime = t
                let cand: HeadGestureKind = abs(rawStepDy) > config.outlierMaxYawRad ? .shake : .nod
                let amp = cand == .shake ? abs(rawStepDy) : abs(rawStepDp)
                let rate = cand == .shake ? abs(s.rotZ) : abs(s.rotX)
                let other = cand == .shake ? max(abs(rawStepDp), 1e-4) : max(abs(rawStepDy), 1e-4)
                out.rejections.append(HeadGestureRejection(
                    candidate: cand,
                    reason: .outlier,
                    timestamp: t,
                    peakRateRadPerSec: rate,
                    amplitudeRad: amp,
                    durationMs: 0,
                    dominanceRatio: amp / other,
                    reversals: 0
                ))
            }
            return out
        }
        lastSample = s
        walkingState.tick(at: t)

        // 基于 CMDeviceMotion.gravity 投影到世界竖直轴坐标系（û=世界向上 → shake；水平面正交分离 nod / wobble）
        let proj = HeadGestureGravityProjection.project(
            rotX: s.rotX,
            rotY: s.rotY,
            rotZ: s.rotZ,
            gravityX: s.gravityX,
            gravityY: s.gravityY,
            gravityZ: s.gravityZ
        )
        let wNod = proj.omegaNod
        let wWobble = proj.omegaWobble
        let wShake = proj.omegaShake
        let stepDp = proj.usedGravity ? (wNod * dt) : rawStepDp
        let stepDy = proj.usedGravity ? (wShake * dt) : rawStepDy
        let stepDr = proj.usedGravity ? (wWobble * dt) : rawStepDr

        let vertAcc = s.verticalAccelG.isFinite ? s.verticalAccelG : 0
        gaitBuffer.append(t: t, rotX: wNod, rotY: wWobble, rotZ: wShake, verticalAccelG: vertAcc)

        let dp = Self.wrapAngle(s.pitch - base.pitch)
        let dy = Self.wrapAngle(s.yaw - base.yaw)
        let dr = Self.wrapAngle(s.roll - base.roll)

        // 3. 更新静止重武装状态（冷却过期后，连续静止满 0.3s 才重新武装）
        updateArming(t: t, rotX: wNod, rotY: wWobble, rotZ: wShake)

        // 4. 0.9s 内的连续动作合并窗口：触发后若仍在同轴摆动则吸收尾段，避免一次连动拆成两次
        if let kind = lastTriggerKind, t <= lastShakeMergeUntil {
            if kind == .shake {
                let mergeRate = (config.requireDoubleGesture ? config.repeatShakeRateThreshold : config.shakeRateThreshold) * config.candidateLogRatio
                if abs(wShake) >= mergeRate {
                    stillSince = nil
                    return out
                }
            } else if kind == .nod, config.requireDoubleGesture {
                let mergeRate = config.repeatNodRateThreshold * config.candidateLogRatio
                if abs(wNod) >= mergeRate {
                    stillSince = nil
                    return out
                }
            } else if kind == .wobble {
                let mergeRate = config.repeatWobbleRateThreshold * config.candidateLogRatio
                if abs(wWobble) >= mergeRate {
                    stillSince = nil
                    return out
                }
            } else if kind == .circleULDR || kind == .circleURDL {
                let pyRate = sqrt(wNod * wNod + wShake * wShake)
                if pyRate >= config.circleMinAxisRms {
                    stillSince = nil
                    return out
                }
            }
        }

        // 4.5 画圈检测（上→左→下→右 circleULDR / 反方向 circleURDL）：
        // 仅在不在画圈冷却/合并期内更新，避免连发刷屏；使用重力投影后的 (wNod, wWobble, wShake)，低头画圈同样稳定；
        // 走路态（OS 走路或竖直步频冲击）下抑制画圈并记「被拒：原因=走路抑制」。
        if t > lastCircleMergeUntil {
            if let det = circleTracker.appendAndEvaluate(t: t, rotX: wNod, rotY: wWobble, rotZ: wShake, config: config) {
                let isULDR = det.kind == .circleULDR
                let balance = min(det.rmsPitch, det.rmsYaw) / max(max(det.rmsPitch, det.rmsYaw), 1e-4)
                let preBeforeCircle = gaitBuffer.analyzePreWindow(before: t - config.circleWindowSec, config: config)
                let curWindowGait = gaitBuffer.analyzePreWindow(before: t, config: config)
                let verticalStepActive = preBeforeCircle.verticalStepActive || curWindowGait.verticalStepActive
                let osWalking = walkingState.isOSWalking(at: t, holdSec: config.walkingHoldSec)
                let isWalking = osWalking || verticalStepActive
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
                } else if let gate = gateRejectReason(at: t, isPrimary: isULDR) {
                    emitRejection(HeadGestureRejection(
                        candidate: det.kind,
                        reason: gate,
                        timestamp: t,
                        peakRateRadPerSec: det.peakRate,
                        amplitudeRad: abs(det.signedArea),
                        durationMs: det.durationMs,
                        dominanceRatio: balance,
                        reversals: 0
                    ), out: &out)
                } else {
                    let walkTag = walkingState.tag(
                        at: t,
                        holdSec: config.walkingHoldSec,
                        verticalStepActive: verticalStepActive,
                        pitchRhythmActive: false
                    )
                    let detail = String(
                        format: "area=%.3f coh=%.2f swept=%.2frad rmsP=%.2f rmsY=%.2f rmsR=%.2f walk=%@",
                        det.signedArea, det.coherence, det.sweptAngleRad, det.rmsPitch, det.rmsYaw, det.rmsRoll, walkTag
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

        // 5. 推进辅助纯日志手势（tilt / chinUp）与主手势（nod / shake / wobble）；纯日志事件不阻塞主手势
        stepTilt(t: t, dp: dp, dy: dy, dr: dr, rotY: s.rotY, out: &out)
        stepChinUp(t: t, dp: dp, dy: dy, dr: dr, rotX: s.rotX, out: &out)

        let chinUpBusy: Bool = switch chinUpState {
        case .idle: false
        case .holding, .returning: true
        }

        if config.requireDoubleGesture {
            nodTrack = nil
            shakeTrack = nil
            let shakeCand = stepRepeatAxis(
                kind: .shake,
                t: t,
                pitch: s.pitch,
                yaw: s.yaw,
                roll: s.roll,
                stepDp: stepDp,
                stepDy: stepDy,
                stepDr: stepDr,
                rotX: wNod,
                rotY: wWobble,
                rotZ: wShake,
                useIntegratedPrimary: proj.usedGravity,
                out: &out
            )
            let nodCand = stepRepeatAxis(
                kind: .nod,
                t: t,
                pitch: s.pitch,
                yaw: s.yaw,
                roll: s.roll,
                stepDp: stepDp,
                stepDy: stepDy,
                stepDr: stepDr,
                rotX: wNod,
                rotY: wWobble,
                rotZ: wShake,
                useIntegratedPrimary: proj.usedGravity,
                out: &out
            )
            let wobbleCand = stepRepeatAxis(
                kind: .wobble,
                t: t,
                pitch: s.pitch,
                yaw: s.yaw,
                roll: s.roll,
                stepDp: stepDp,
                stepDy: stepDy,
                stepDr: stepDr,
                rotX: wNod,
                rotY: wWobble,
                rotZ: wShake,
                useIntegratedPrimary: proj.usedGravity,
                out: &out
            )
            // 三轴候选同时满足时，按累计位移选主轴最大的；若另一轴在途中且累计位移明显占优，不让副轴抢跑
            let ready = [shakeCand, nodCand, wobbleCand].compactMap { $0 }
            if let winner = ready.max(by: { $0.cumPrimary < $1.cumPrimary }) {
                if !otherRepeatAxisDominantInFlight(for: winner.event.kind) {
                    commitTrigger(winner.event, out: &out)
                    return out
                }
            }
        } else {
            repeatNodTrack = nil
            repeatShakeTrack = nil
            let beforePrimary = out.events.count
            stepShake(t: t, pitch: s.pitch, yaw: s.yaw, roll: s.roll, rotZ: wShake, out: &out)
            if out.events.count > beforePrimary {
                return out
            }
            stepNod(t: t, pitch: s.pitch, yaw: s.yaw, roll: s.roll, rotX: wNod, rotZ: wShake, out: &out)
            if out.events.count > beforePrimary {
                return out
            }
            if let wobbleCand = stepRepeatAxis(
                kind: .wobble,
                t: t,
                pitch: s.pitch,
                yaw: s.yaw,
                roll: s.roll,
                stepDp: stepDp,
                stepDy: stepDy,
                stepDr: stepDr,
                rotX: wNod,
                rotY: wWobble,
                rotZ: wShake,
                useIntegratedPrimary: proj.usedGravity,
                out: &out
            ) {
                commitTrigger(wobbleCand.event, out: &out)
                return out
            }
        }

        // 6. 所有活动手势空闲时更新基线；静止满 1s 后加快收敛避免换姿势后长期偏移
        let anyActive = nodTrack != nil || shakeTrack != nil || repeatNodTrack != nil || repeatShakeTrack != nil || repeatWobbleTrack != nil || {
            if case .idle = tiltState { return false }
            return true
        }() || chinUpBusy
        if !anyActive {
            let calmLong = stillSince.map { t - $0 >= 1.0 } ?? false
            let a = calmLong ? max(config.baselineAlpha, 0.05) : config.baselineAlpha
            baseline = Baseline(
                pitch: Self.wrapAngle(base.pitch + a * dp),
                yaw: Self.wrapAngle(base.yaw + a * dy),
                roll: Self.wrapAngle(base.roll + a * dr)
            )
        }

        return out
    }

    // MARK: - 冷却与静止重武装

    private mutating func updateArming(t: TimeInterval, rotX: Double, rotY: Double, rotZ: Double) {
        let isStill = abs(rotX) < config.stillRateXRadPerSec
            && abs(rotY) < config.stillRateYRadPerSec
            && abs(rotZ) < config.stillRateZRadPerSec
        if isStill {
            if stillSince == nil { stillSince = t }
        } else {
            stillSince = nil
        }
        if !armed, t - lastTriggerTime >= config.cooldownSec {
            if let ss = stillSince, t - ss >= config.rearmStillSec {
                armed = true
            } else if t - lastTriggerTime >= config.maxRearmWaitSec {
                armed = true
            }
        }
    }

    /// 检查当前是否允许触发；不允许则返回具体被拒原因（冷却中 / 未静止）。
    private func gateRejectReason(at t: TimeInterval, isPrimary: Bool = true) -> HeadGestureRejectReason? {
        if isPrimary {
            if t - lastTriggerTime < config.cooldownSec {
                return .cooldown
            }
            if !armed {
                return .notStill
            }
            return nil
        } else {
            if t - lastAuxTriggerTime < config.cooldownSec {
                return .cooldown
            }
            return nil
        }
    }

    private mutating func commitTrigger(_ event: HeadGestureEvent, out: inout HeadGestureStepOutput) {
        out.events.append(event)
        let isPrimary = (event.kind == .nod || event.kind == .shake || event.kind == .wobble || event.kind == .circleULDR)
        if isPrimary {
            lastTriggerTime = event.timestamp
            lastTriggerKind = event.kind
            armed = false
            stillSince = nil
            nodTrack = nil
            shakeTrack = nil
            repeatNodTrack = nil
            repeatShakeTrack = nil
            repeatWobbleTrack = nil
            circleTracker.reset()
            nodBurstStartTime = nil
            nodBurstLastEndTime = -.infinity
            shakeBurstStartTime = nil
            shakeBurstLastEndTime = -.infinity
            chinUpState = .idle
            if event.kind == .circleULDR {
                lastShakeMergeUntil = event.timestamp + config.shakeMergeWindowSec
                lastCircleMergeUntil = event.timestamp + config.circleMergeWindowSec
                suppressShakeAfterCircleUntil = event.timestamp + config.circlePostSuppressShakeSec
            } else if event.kind == .shake || event.kind == .wobble || (event.kind == .nod && config.requireDoubleGesture) {
                lastShakeMergeUntil = event.timestamp + config.shakeMergeWindowSec
            } else {
                lastShakeMergeUntil = -.infinity
            }
            if case .holding = tiltState { tiltState = .idle }
        } else {
            // 纯日志的 tilt / chinUp / circleURDL 不锁死 nod / shake 的冷却与静止重武装；
            // 但 chinUp 确认完成时清掉其回落段带起的 nodTrack，避免残留 startPitch 污染紧随其后的真 nod；
            // circleURDL 完成后同样对 shake 加短冷却并清掉残留 shakeTrack，避免画圈收势余波误触 shake。
            lastAuxTriggerTime = event.timestamp
            if event.kind == .chinUp {
                chinUpState = .idle
                nodTrack = nil
            } else if event.kind == .circleURDL {
                circleTracker.reset()
                repeatShakeTrack = nil
                shakeTrack = nil
                lastCircleMergeUntil = event.timestamp + config.circleMergeWindowSec
                suppressShakeAfterCircleUntil = event.timestamp + config.circlePostSuppressShakeSec
            }
        }
    }

    // MARK: - 点头 nod

    private mutating func stepNod(
        t: TimeInterval,
        pitch: Double,
        yaw: Double,
        roll: Double,
        rotX: Double,
        rotZ: Double,
        out: inout HeadGestureStepOutput
    ) {
        let absRx = abs(rotX)
        let absRz = abs(rotZ)

        let startAmp = config.nodMinAmplitudeRad * config.candidateLogRatio
        let startRate = config.nodRateThreshold * config.candidateLogRatio

        if nodTrack == nil {
            // 必须由角速度触发入栈，严禁凭静态偏角入栈锁死基线
            guard absRx >= startRate else { return }
            let sign: Double = rotX >= 0 ? 1 : -1
            nodTrack = NodTrack(
                startTime: t,
                startPitch: pitch,
                startYaw: yaw,
                startRoll: roll,
                peakRate: absRx,
                peakYawRate: absRz,
                peakPitchAmp: 0,
                peakPitchSign: sign,
                maxYawAmp: 0,
                maxRollAmp: 0,
                sawPeak: false,
                lastRateSign: sign
            )
            return
        }

        var tr = nodTrack!
        let dp = Self.wrapAngle(pitch - tr.startPitch)
        let dy = Self.wrapAngle(yaw - tr.startYaw)
        let dr = Self.wrapAngle(roll - tr.startRoll)
        let absDp = abs(dp)
        let absDy = abs(dy)
        let absDr = abs(dr)
        let elapsed = t - tr.startTime
        if elapsed < 0 {
            nodTrack = nil
            return
        }

        tr.peakRate = max(tr.peakRate, absRx)
        tr.peakYawRate = max(tr.peakYawRate, absRz)
        if absDp > tr.peakPitchAmp {
            tr.peakPitchAmp = absDp
            tr.peakPitchSign = dp >= 0 ? 1 : -1
        }
        tr.maxYawAmp = max(tr.maxYawAmp, absDy)
        tr.maxRollAmp = max(tr.maxRollAmp, absDr)

        // 达到单程拐点（开始回摆或已从峰值回落）
        if tr.peakPitchAmp >= startAmp, absDp < tr.peakPitchAmp * 0.85 {
            tr.sawPeak = true
        }

        let ratio = tr.peakPitchAmp / max(max(tr.maxYawAmp, tr.maxRollAmp), 1e-4)

        // 情况 A：回到峰值的 45% 以内 → 结算本次点头候选
        if tr.sawPeak, absDp <= tr.peakPitchAmp * config.returnToPeakRatio {
            nodTrack = nil
            let durMs = Int((elapsed * 1000).rounded())
            // 若幅度与速度都没达到候选线，静默丢弃
            guard tr.peakPitchAmp >= startAmp || tr.peakRate >= startRate else { return }

            if let gate = gateRejectReason(at: t) {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: gate, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            if elapsed < config.nodMinDurationSec || elapsed > config.nodSlowMaxDurationSec {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            if tr.peakPitchAmp < config.nodMinAmplitudeRad {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .lowAmplitude, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            if tr.peakRate < config.nodRateThreshold {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .lowSpeed, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            // 防摇头开头抢跑成点头：角速度相位领先角度，若同时已有明显 yaw 角速度或正在进行摇头跟踪，让位给 shake
            let shakeInProgress: Bool = {
                guard let st = shakeTrack else { return false }
                let sAmp = max(max(st.maxYawPos, st.maxYawNeg), (st.maxYawPos + st.maxYawNeg) * 0.5)
                return st.reversals >= 1
                    || st.peakRate >= config.shakeRateThreshold * 0.75
                    || sAmp >= config.shakeMinAmplitudeRad * 0.60
            }()
            let yawRateCompeting = tr.peakYawRate >= 0.80 && tr.peakRate < tr.peakYawRate * 1.15
            if ratio < config.axisDominanceRatio || shakeInProgress || yawRateCompeting {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: 1
                ))
                return
            }
            let slowTag = elapsed > config.nodMaxDurationSec ? "慢点头兜底" : "常规"
            let axisTag = String(format: "%@ yawAmp=%.2f peakRz=%.2f", slowTag, tr.maxYawAmp, tr.peakYawRate)
            commitTrigger(HeadGestureEvent(
                kind: .nod, timestamp: t,
                peakRateRadPerSec: tr.peakRate, durationMs: durMs,
                amplitudeRad: tr.peakPitchAmp, dominanceRatio: ratio,
                reversals: 1, detail: axisTag
            ), out: &out)
            return
        }

        // 情况 B：超时未回位（超过慢点头兜底 1.5s）
        if elapsed > config.nodSlowMaxDurationSec {
            nodTrack = nil
            if tr.peakPitchAmp >= startAmp || tr.peakRate >= startRate {
                out.rejections.append(HeadGestureRejection(
                    candidate: .nod, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: tr.peakPitchAmp,
                    durationMs: Int((elapsed * 1000).rounded()),
                    dominanceRatio: ratio, reversals: tr.sawPeak ? 1 : 0
                ))
            }
            return
        }

        nodTrack = tr
    }

    // MARK: - 重复/一次半手势（点头=下-上-下 / 摇头=左-右-左 / 摆头=左歪-右歪-左歪，三轴按累计位移判主轴）

    private func otherRepeatAxisDominantInFlight(for winnerKind: HeadGestureKind) -> Bool {
        func axisCum(_ tr: RepeatTrack, _ kind: HeadGestureKind) -> Double {
            switch kind {
            case .nod: tr.cumPitch
            case .shake: tr.cumYaw
            case .wobble: tr.cumRoll
            default: 0
            }
        }
        let checks: [(HeadGestureKind, RepeatTrack?, Double)] = [
            (.nod, repeatNodTrack, config.repeatNodRateThreshold),
            (.shake, repeatShakeTrack, config.repeatShakeRateThreshold),
            (.wobble, repeatWobbleTrack, config.repeatWobbleRateThreshold),
        ]
        for (otherKind, maybeTrack, otherThresh) in checks {
            guard otherKind != winnerKind, let tr = maybeTrack else { continue }
            let otherCum = axisCum(tr, otherKind)
            let winnerCum = axisCum(tr, winnerKind)
            if otherCum > winnerCum * 1.15 && tr.peakPrimaryRate >= otherThresh * 0.75 {
                return true
            }
        }
        return false
    }

    private mutating func stepRepeatAxis(
        kind: HeadGestureKind,
        t: TimeInterval,
        pitch: Double,
        yaw: Double,
        roll: Double,
        stepDp: Double,
        stepDy: Double,
        stepDr: Double,
        rotX: Double,
        rotY: Double,
        rotZ: Double,
        useIntegratedPrimary: Bool = false,
        out: inout HeadGestureStepOutput
    ) -> RepeatCandidate? {
        let rateThresh: Double
        let minSegRate: Double
        let revRate: Double
        let ampThresh: Double
        let minRev: Int
        let minDur: Double
        let maxDur: Double
        let maxRevGap: Double
        let primaryRate: Double
        let absOther: Double
        let tag: String
        let singleReason: HeadGestureRejectReason
        switch kind {
        case .nod:
            rateThresh = config.repeatNodRateThreshold
            minSegRate = config.repeatNodMinSegmentRate
            revRate = config.repeatNodReversalRate
            ampThresh = config.repeatNodMinAmplitudeRad
            minRev = config.repeatNodMinReversals
            minDur = config.repeatNodMinDurationSec
            maxDur = config.repeatNodMaxDurationSec
            maxRevGap = config.repeatNodMaxReversalGapSec
            primaryRate = rotX
            absOther = max(abs(rotY), abs(rotZ))
            tag = "连续一次半点头"
            singleReason = .singleNod
        case .shake:
            rateThresh = config.repeatShakeRateThreshold
            minSegRate = config.repeatShakeMinSegmentRate
            revRate = config.repeatShakeReversalRate
            ampThresh = config.repeatShakeMinAmplitudeRad
            minRev = config.repeatShakeMinReversals
            minDur = config.repeatShakeMinDurationSec
            maxDur = config.repeatShakeMaxDurationSec
            maxRevGap = config.repeatShakeMaxReversalGapSec
            primaryRate = rotZ
            absOther = max(abs(rotX), abs(rotY))
            tag = "连续一次半摇头"
            singleReason = .singleShake
        case .wobble:
            rateThresh = config.repeatWobbleRateThreshold
            minSegRate = config.repeatWobbleMinSegmentRate
            revRate = config.repeatWobbleReversalRate
            ampThresh = config.repeatWobbleMinAmplitudeRad
            minRev = config.repeatWobbleMinReversals
            minDur = config.repeatWobbleMinDurationSec
            maxDur = config.repeatWobbleMaxDurationSec
            maxRevGap = config.repeatWobbleMaxReversalGapSec
            primaryRate = rotY
            absOther = max(abs(rotX), abs(rotZ))
            tag = "连续一次半摆头"
            singleReason = .singleWobble
        default:
            return nil
        }

        let maxPause = config.repeatMaxPauseBetweenSegmentsSec
        let absPrimary = abs(primaryRate)
        let startRate = revRate
        let pauseRate = revRate * 0.65
        let candAmp = ampThresh * config.candidateLogRatio
        let candRate = rateThresh * config.candidateLogRatio

        let track: RepeatTrack? = switch kind {
        case .nod: repeatNodTrack
        case .shake: repeatShakeTrack
        case .wobble: repeatWobbleTrack
        default: nil
        }
        func saveTrack(_ v: RepeatTrack?) {
            switch kind {
            case .nod: repeatNodTrack = v
            case .shake: repeatShakeTrack = v
            case .wobble: repeatWobbleTrack = v
            default: break
            }
        }

        if track == nil {
            guard absPrimary >= startRate else { return nil }
            let dir: Double = primaryRate >= 0 ? 1 : -1
            // 记录当前连续手势串的起点：短间隔重起仍归入同一串，使步态前窗始终排除正在识别的这一串动作本身
            switch kind {
            case .nod:
                if let prevStart = nodBurstStartTime, t - nodBurstLastEndTime <= config.gaitBurstContinuationGapSec {
                    nodBurstStartTime = max(prevStart, t - config.gaitBurstMaxExclusionSec)
                } else {
                    nodBurstStartTime = t
                }
            case .shake:
                if let prevStart = shakeBurstStartTime, t - shakeBurstLastEndTime <= config.gaitBurstContinuationGapSec {
                    shakeBurstStartTime = max(prevStart, t - config.gaitBurstMaxExclusionSec)
                } else {
                    shakeBurstStartTime = t
                }
            default:
                break
            }
            let initStepPrimary: Double = switch kind {
            case .nod: stepDp
            case .shake: stepDy
            case .wobble: stepDr
            default: 0
            }
            saveTrack(RepeatTrack(
                startTime: t,
                startPitch: pitch,
                startYaw: yaw,
                startRoll: roll,
                lastDir: dir,
                lastReversalTime: t,
                reversals: 0,
                peakPrimaryRate: absPrimary,
                peakOtherRate: absOther,
                currentSegPeakRate: absPrimary,
                maxPrimaryPos: max(0, initStepPrimary),
                maxPrimaryNeg: max(0, -initStepPrimary),
                cumPitch: abs(stepDp),
                cumYaw: abs(stepDy),
                cumRoll: abs(stepDr),
                integratedPrimary: initStepPrimary,
                settleSince: nil,
                maxPauseSec: 0
            ))
            return nil
        }

        var tr = track!
        let elapsed = t - tr.startTime
        if elapsed < 0 {
            saveTrack(nil)
            return nil
        }

        let stepPrimary: Double = switch kind {
        case .nod: stepDp
        case .shake: stepDy
        case .wobble: stepDr
        default: 0
        }
        tr.integratedPrimary += stepPrimary

        let primaryDelta: Double
        if useIntegratedPrimary {
            primaryDelta = tr.integratedPrimary
        } else {
            let dp = Self.wrapAngle(pitch - tr.startPitch)
            let dy = Self.wrapAngle(yaw - tr.startYaw)
            let dr = Self.wrapAngle(roll - tr.startRoll)
            primaryDelta = switch kind {
            case .nod: dp
            case .shake: dy
            case .wobble: dr
            default: 0
            }
        }

        tr.peakPrimaryRate = max(tr.peakPrimaryRate, absPrimary)
        tr.peakOtherRate = max(tr.peakOtherRate, absOther)
        tr.maxPrimaryPos = max(tr.maxPrimaryPos, primaryDelta)
        tr.maxPrimaryNeg = max(tr.maxPrimaryNeg, -primaryDelta)
        tr.cumPitch += abs(stepDp)
        tr.cumYaw += abs(stepDy)
        tr.cumRoll += abs(stepDr)

        // 段间低速/静止计时：连续低速超过 repeatMaxPauseBetweenSegmentsSec（0.22s）即判定中间停顿，立刻清零重来
        let isSlow = absPrimary <= pauseRate
        let currentPause: Double
        if isSlow {
            if tr.settleSince == nil { tr.settleSince = t }
            currentPause = t - (tr.settleSince ?? t)
            tr.maxPauseSec = max(tr.maxPauseSec, currentPause)
        } else {
            if let s0 = tr.settleSince {
                tr.maxPauseSec = max(tr.maxPauseSec, t - s0)
            }
            tr.settleSince = nil
            currentPause = 0
        }

        let pausedTooLong = currentPause > maxPause
        let revGapExpired = (t - tr.lastReversalTime) > maxRevGap
        let timedOut = elapsed > maxDur

        // 反向计数：上一段必须达到每段最低速度（防慢拧脖子），新段角速度反号达标，且未发生段间超长停顿
        if !pausedTooLong, !revGapExpired, !timedOut,
           tr.currentSegPeakRate >= minSegRate,
           -tr.lastDir * primaryRate >= revRate,
           t - tr.lastReversalTime >= config.minReversalGapSec
        {
            tr.reversals += 1
            tr.lastDir = -tr.lastDir
            tr.lastReversalTime = t
            tr.currentSegPeakRate = absPrimary
            tr.settleSince = nil
        } else if tr.lastDir * primaryRate > 0 {
            tr.currentSegPeakRate = max(tr.currentSegPeakRate, absPrimary)
        }

        let amp = max(max(tr.maxPrimaryPos, tr.maxPrimaryNeg), (tr.maxPrimaryPos + tr.maxPrimaryNeg) * 0.5)
        let cumPrimary: Double
        let cumOther: Double
        switch kind {
        case .nod:
            cumPrimary = tr.cumPitch
            cumOther = max(tr.cumYaw, tr.cumRoll)
        case .shake:
            cumPrimary = tr.cumYaw
            cumOther = max(tr.cumPitch, tr.cumRoll)
        case .wobble:
            cumPrimary = tr.cumRoll
            cumOther = max(tr.cumPitch, tr.cumYaw)
        default:
            cumPrimary = 0
            cumOther = 0
        }
        let ratio = cumPrimary / max(cumOther, 1e-4)

        // 走路/步态抑制：
        // 1) 必须有独立走路证据（OS 活动态 walking/running 或前窗竖直加速度步频冲击），绝不单凭头部 pitch 节律判走路；
        // 2) 前窗锚点排除当前这一串连续手势本身（min(tr.startTime, burstStartTime)）；
        // 3) 录音中结束发送点头：走路时只抬高门槛，绝不因前窗步态峰值或连续反向整段禁用；
        // 4) 静止时（!isWalking）门槛与行为与 e701ea2 完全一致；wobble 保持原门槛。
        let preAnchor: TimeInterval = switch kind {
        case .nod: min(tr.startTime, nodBurstStartTime ?? tr.startTime)
        case .shake: min(tr.startTime, shakeBurstStartTime ?? tr.startTime)
        default: tr.startTime
        }
        let preGait = gaitBuffer.analyzePreWindow(before: preAnchor, config: config)
        let osWalking = walkingState.isOSWalking(at: t, holdSec: config.walkingHoldSec)
        let isWalking = osWalking || preGait.verticalStepActive
        let walkTag = walkingState.tag(
            at: t,
            holdSec: config.walkingHoldSec,
            verticalStepActive: preGait.verticalStepActive,
            pitchRhythmActive: isWalking && preGait.pitchRhythmActive
        )

        let effRateThresh: Double
        let effMinSegRate: Double
        let effAmpThresh: Double
        let effMaxDur: Double
        let effDominance: Double
        let effMaxPause: Double
        let prominenceOK: Bool
        let normalDominance: Double = (kind == .shake) ? config.repeatShakeAxisDominanceRatio : config.axisDominanceRatio
        if isWalking, kind == .nod, isRecording {
            effRateThresh = config.walkingRecordingNodRateThreshold
            effMinSegRate = config.walkingRecordingNodMinSegmentRate
            effAmpThresh = config.walkingRecordingNodMinAmplitudeRad
            effMaxDur = config.walkingRecordingNodMaxDurationSec
            effDominance = config.walkingRecordingNodAxisDominanceRatio
            effMaxPause = maxPause
            prominenceOK = true
        } else if isWalking, kind == .nod {
            effRateThresh = config.walkingNodRateThreshold
            effMinSegRate = config.walkingNodMinSegmentRate
            effAmpThresh = config.walkingNodMinAmplitudeRad
            effMaxDur = config.walkingNodMaxDurationSec
            effDominance = config.walkingNodAxisDominanceRatio
            effMaxPause = maxPause
            prominenceOK = !preGait.pitchRhythmActive
                || preGait.prePitchPeak < config.gaitCadenceRateThreshold
                || tr.peakPrimaryRate >= preGait.prePitchPeak * config.walkingNodProminenceRatio
        } else if isWalking, kind == .shake {
            effRateThresh = config.walkingShakeRateThreshold
            effMinSegRate = config.walkingShakeMinSegmentRate
            effAmpThresh = config.walkingShakeMinAmplitudeRad
            effMaxDur = config.walkingShakeMaxDurationSec
            effDominance = config.walkingShakeAxisDominanceRatio
            effMaxPause = config.walkingShakeMaxPauseSec
            prominenceOK = !preGait.pitchRhythmActive
                || preGait.preYawPeak < 0.45
                || tr.peakPrimaryRate >= preGait.preYawPeak * config.walkingShakeProminenceRatio
        } else {
            effRateThresh = rateThresh
            effMinSegRate = minSegRate
            effAmpThresh = ampThresh
            effMaxDur = maxDur
            effDominance = normalDominance
            effMaxPause = maxPause
            prominenceOK = true
        }

        // 连续一次半（reversals >= 2，3 段且第 3 段自身也达每段速度门槛，段间无停顿）→ 立即产出候选
        let minCumPath = ampThresh * 2.0
        let effMinCumPath = effAmpThresh * 2.0
        let readyNormal = tr.reversals >= minRev
            && !pausedTooLong
            && tr.currentSegPeakRate >= minSegRate
            && elapsed >= minDur
            && elapsed <= maxDur
            && amp >= ampThresh
            && cumPrimary >= minCumPath
            && tr.peakPrimaryRate >= rateThresh
            && ratio >= normalDominance
        let readyNow = tr.reversals >= minRev
            && !pausedTooLong
            && tr.maxPauseSec <= effMaxPause
            && tr.currentSegPeakRate >= effMinSegRate
            && elapsed >= minDur
            && elapsed <= effMaxDur
            && amp >= effAmpThresh
            && cumPrimary >= effMinCumPath
            && tr.peakPrimaryRate >= effRateThresh
            && ratio >= effDominance
            && prominenceOK

        if readyNow {
            saveTrack(nil)
            let durMs = Int((elapsed * 1000).rounded())
            // 画圈触发后短冷却内抑制 shake（防止画圈收势余波误触摇头）
            if kind == .shake, t <= suppressShakeAfterCircleUntil {
                shakeBurstLastEndTime = t
                out.rejections.append(HeadGestureRejection(
                    candidate: kind, reason: .cooldown, timestamp: t,
                    peakRateRadPerSec: tr.peakPrimaryRate, amplitudeRad: amp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return nil
            }
            if let gate = gateRejectReason(at: t) {
                switch kind {
                case .nod: nodBurstLastEndTime = t
                case .shake: shakeBurstLastEndTime = t
                default: break
                }
                out.rejections.append(HeadGestureRejection(
                    candidate: kind, reason: gate, timestamp: t,
                    peakRateRadPerSec: tr.peakPrimaryRate, amplitudeRad: amp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return nil
            }
            let pauseMs = Int((tr.maxPauseSec * 1000).rounded())
            let detail = String(
                format: "%@ rev=%d pause=%dms cumP=%.2f cumY=%.2f cumR=%.2f walk=%@",
                tag, tr.reversals, pauseMs, tr.cumPitch, tr.cumYaw, tr.cumRoll, walkTag
            )
            let event = HeadGestureEvent(
                kind: kind, timestamp: t,
                peakRateRadPerSec: tr.peakPrimaryRate, durationMs: durMs,
                amplitudeRad: amp, dominanceRatio: ratio,
                reversals: tr.reversals, detail: detail
            )
            return RepeatCandidate(event: event, cumPrimary: cumPrimary)
        }

        // 走路连续步态（非录音下 rev >= 3 仍未达走路刻意手势门槛）或超时/段间停顿 → 清零重来并记日志；
        // 录音中点头不走 walkSustainedGait 整段禁用，允许连续多点直到达标
        let walkSustainedGait = isWalking
            && ((kind == .nod && !isRecording) || kind == .shake)
            && tr.reversals >= minRev + 1
        let walkTimedOut = isWalking && (kind == .nod || kind == .shake) && elapsed > effMaxDur
        let subThresholdSettled = tr.reversals >= minRev && currentPause >= 0.16
        if pausedTooLong || revGapExpired || timedOut || walkTimedOut || walkSustainedGait || subThresholdSettled {
            saveTrack(nil)
            switch kind {
            case .nod: nodBurstLastEndTime = t
            case .shake: shakeBurstLastEndTime = t
            default: break
            }
            let durMs = Int((elapsed * 1000).rounded())
            guard amp >= candAmp || tr.peakPrimaryRate >= candRate else { return nil }

            let blockedByWalking = isWalking && (kind == .nod || kind == .shake) && (readyNormal || walkSustainedGait || !prominenceOK)
            let reason: HeadGestureRejectReason
            if let gate = gateRejectReason(at: t) {
                reason = gate
            } else if blockedByWalking {
                reason = .walkingGait
            } else if tr.reversals == 1
                        && amp >= ampThresh
                        && tr.peakPrimaryRate >= rateThresh
                        && ratio >= config.axisDominanceRatio
            {
                // 单次往返后停顿（未连续做第三段）：记 single_nod / single_shake / single_wobble 并清零重来
                reason = singleReason
            } else if tr.reversals < minRev {
                reason = .insufficientReversals
            } else if ratio < effDominance {
                reason = .lowDominance
            } else if amp < effAmpThresh || cumPrimary < effMinCumPath {
                reason = .lowAmplitude
            } else if tr.peakPrimaryRate < effRateThresh || tr.currentSegPeakRate < effMinSegRate {
                reason = .lowSpeed
            } else {
                reason = .timeout
            }

            let rej = HeadGestureRejection(
                candidate: kind, reason: reason, timestamp: t,
                peakRateRadPerSec: tr.peakPrimaryRate, amplitudeRad: amp,
                durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
            )
            if reason == .walkingGait {
                emitRejection(rej, out: &out)
            } else {
                out.rejections.append(rej)
            }
            return nil
        }

        saveTrack(tr)
        return nil
    }

    // MARK: - 单次模式·摇头 shake（至少 2 次反向；0.9s 合并）

    private mutating func stepShake(
        t: TimeInterval,
        pitch: Double,
        yaw: Double,
        roll: Double,
        rotZ: Double,
        out: inout HeadGestureStepOutput
    ) {
        let absRz = abs(rotZ)

        let candAmp = config.shakeMinAmplitudeRad * config.candidateLogRatio
        let candRate = config.shakeRateThreshold * config.candidateLogRatio

        if shakeTrack == nil {
            // 必须由角速度触发入栈，严禁凭静态 yaw 偏角入栈锁死基线
            guard absRz >= candRate else { return }
            let dir: Double = rotZ >= 0 ? 1 : -1
            shakeTrack = ShakeTrack(
                startTime: t,
                startPitch: pitch,
                startYaw: yaw,
                startRoll: roll,
                lastDir: dir,
                lastReversalTime: t,
                reversals: 0,
                peakRate: absRz,
                maxYawPos: 0,
                maxYawNeg: 0,
                maxPitchAmp: 0,
                maxRollAmp: 0,
                settleSince: nil
            )
            return
        }

        var tr = shakeTrack!
        let dp = Self.wrapAngle(pitch - tr.startPitch)
        let dy = Self.wrapAngle(yaw - tr.startYaw)
        let dr = Self.wrapAngle(roll - tr.startRoll)
        let absDp = abs(dp)
        let absDr = abs(dr)
        let elapsed = t - tr.startTime
        if elapsed < 0 {
            shakeTrack = nil
            return
        }

        tr.peakRate = max(tr.peakRate, absRz)
        tr.maxYawPos = max(tr.maxYawPos, dy)
        tr.maxYawNeg = max(tr.maxYawNeg, -dy)
        tr.maxPitchAmp = max(tr.maxPitchAmp, absDp)
        tr.maxRollAmp = max(tr.maxRollAmp, absDr)

        // 统计有效反向次数（反方向角速度达到反向门槛且距上次反向 >= minReversalGapSec）
        let reversalRate = config.shakeRateThreshold * config.shakeReversalRateRatio
        if -tr.lastDir * rotZ >= reversalRate, t - tr.lastReversalTime >= config.minReversalGapSec {
            tr.reversals += 1
            tr.lastDir = -tr.lastDir
            tr.lastReversalTime = t
            tr.settleSince = nil
        }

        // 单程或双边最大幅度（取 max(单侧最大偏移, 峰峰一半) 以兼容不对称摇头）
        let shakeAmp = max(max(tr.maxYawPos, tr.maxYawNeg), (tr.maxYawPos + tr.maxYawNeg) * 0.5)
        let ratio = shakeAmp / max(max(tr.maxPitchAmp, tr.maxRollAmp), 1e-4)

        // 达到 >= 2 次反向且角速度回落并静默 settleHoldSec → 判定完成
        let isSlow = absRz <= config.shakeRateThreshold * config.shakeEndRateRatio
        if isSlow {
            if tr.settleSince == nil { tr.settleSince = t }
        } else {
            tr.settleSince = nil
        }

        let settled = (tr.settleSince.map { t - $0 >= config.shakeSettleHoldSec } ?? false)
        let timedOut = elapsed > config.shakeMaxDurationSec
        let earlyValid = tr.reversals >= config.shakeMinReversals + 1
            && elapsed >= config.shakeMinDurationSec
            && shakeAmp >= config.shakeMinAmplitudeRad
            && tr.peakRate >= config.shakeRateThreshold
            && ratio >= config.axisDominanceRatio

        // 若已经达到 >= 3 次反向且各项达标（不必等完全停稳，防连续摇头拖到超时），
        // 或 >= 2 次反向并回稳，或超时收尾，结算本次候选
        if earlyValid || (tr.reversals >= config.shakeMinReversals && settled) || (settled && elapsed >= 0.25) || timedOut {
            shakeTrack = nil
            let durMs = Int((elapsed * 1000).rounded())
            guard shakeAmp >= candAmp || tr.peakRate >= candRate else { return }

            if let gate = gateRejectReason(at: t) {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: gate, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if timedOut && tr.reversals < config.shakeMinReversals {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if tr.reversals < config.shakeMinReversals {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .insufficientReversals, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if elapsed < config.shakeMinDurationSec {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if shakeAmp < config.shakeMinAmplitudeRad {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .lowAmplitude, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if tr.peakRate < config.shakeRateThreshold {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .lowSpeed, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }
            if ratio < config.axisDominanceRatio {
                out.rejections.append(HeadGestureRejection(
                    candidate: .shake, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: tr.peakRate, amplitudeRad: shakeAmp,
                    durationMs: durMs, dominanceRatio: ratio, reversals: tr.reversals
                ))
                return
            }

            commitTrigger(HeadGestureEvent(
                kind: .shake, timestamp: t,
                peakRateRadPerSec: tr.peakRate, durationMs: durMs,
                amplitudeRad: shakeAmp, dominanceRatio: ratio,
                reversals: tr.reversals, detail: "rev=\(tr.reversals)"
            ), out: &out)
            return
        }

        shakeTrack = tr
    }

    // MARK: - 左右歪头并停住 tiltLeft / tiltRight

    private mutating func stepTilt(
        t: TimeInterval,
        dp: Double,
        dy: Double,
        dr: Double,
        rotY: Double,
        out: inout HeadGestureStepOutput
    ) {
        let absDr = abs(dr)
        let otherAmp = max(abs(dp), abs(dy))
        let absRy = abs(rotY)

        switch tiltState {
        case .idle:
            guard absDr >= config.tiltEnterRad else { return }
            // 进入前若副轴已超限：记一次节流被拒但不进 holding，避免冻结基线并 50Hz 震荡刷屏
            if otherAmp >= config.tiltMaxOtherAngleRad {
                let kind: HeadGestureKind = dr < 0 ? .tiltLeft : .tiltRight
                emitRejection(HeadGestureRejection(
                    candidate: kind, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: absRy, amplitudeRad: absDr,
                    durationMs: 0, dominanceRatio: absDr / max(otherAmp, 1e-4), reversals: 0
                ), out: &out)
                return
            }
            let dir: Double = dr < 0 ? -1 : 1
            tiltState = .holding(
                dir: dir,
                startTime: t,
                peakRollAmp: absDr,
                peakRate: absRy,
                maxOtherAmp: otherAmp
            )

        case let .holding(dir, startTime, peakRollAmp, peakRate, maxOtherAmp):
            let kind: HeadGestureKind = dir < 0 ? .tiltLeft : .tiltRight
            let elapsed = t - startTime
            let newPeakRoll = max(peakRollAmp, absDr)
            let newPeakRate = max(peakRate, absRy)
            let newOther = max(maxOtherAmp, otherAmp)
            let ratio = newPeakRoll / max(newOther, 1e-4)

            // 期间 |pitch| 或 |yaw| 偏移超 12° → 作废
            if newOther >= config.tiltMaxOtherAngleRad {
                tiltState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: kind, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: newPeakRate, amplitudeRad: newPeakRoll,
                    durationMs: Int((max(0, elapsed) * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            // 未满 350ms 就回正（退到退出阈值或反方向）→ 记被拒（超时/保持不足）
            if dr * dir < config.tiltExitRad {
                tiltState = .idle
                if newPeakRoll >= config.tiltEnterRad {
                    out.rejections.append(HeadGestureRejection(
                        candidate: kind, reason: .timeout, timestamp: t,
                        peakRateRadPerSec: newPeakRate, amplitudeRad: newPeakRoll,
                        durationMs: Int((max(0, elapsed) * 1000).rounded()),
                        dominanceRatio: ratio, reversals: 0
                    ))
                }
                return
            }

            // 保持满 350ms 且仍 >= 20° → 触发并进入 latched（迟滞退出）
            if elapsed >= config.tiltHoldMinSec, dr * dir >= config.tiltEnterRad {
                if let gate = gateRejectReason(at: t, isPrimary: false) {
                    tiltState = .latched(dir: dir)
                    out.rejections.append(HeadGestureRejection(
                        candidate: kind, reason: gate, timestamp: t,
                        peakRateRadPerSec: newPeakRate, amplitudeRad: newPeakRoll,
                        durationMs: Int((elapsed * 1000).rounded()),
                        dominanceRatio: ratio, reversals: 0
                    ))
                    return
                }
                tiltState = .latched(dir: dir)
                let deg = Int((dr * 180.0 / .pi).rounded())
                commitTrigger(HeadGestureEvent(
                    kind: kind, timestamp: t,
                    peakRateRadPerSec: newPeakRate,
                    durationMs: Int((elapsed * 1000).rounded()),
                    amplitudeRad: newPeakRoll, dominanceRatio: ratio,
                    reversals: 0, detail: "roll=\(deg)deg"
                ), out: &out)
                return
            }

            tiltState = .holding(
                dir: dir,
                startTime: startTime,
                peakRollAmp: newPeakRoll,
                peakRate: newPeakRate,
                maxOtherAmp: newOther
            )

        case let .latched(dir):
            // 迟滞退出：必须回正到 10° 以内（或反向）才解除锁存
            if dr * dir <= config.tiltExitRad {
                tiltState = .idle
            }
        }
    }

    // MARK: - 抬下巴再放回 chinUp（hareeshduro 状态机）

    private mutating func stepChinUp(
        t: TimeInterval,
        dp: Double,
        dy: Double,
        dr: Double,
        rotX: Double,
        out: inout HeadGestureStepOutput
    ) {
        let absDy = abs(dy)
        let absDr = abs(dr)
        let absRx = abs(rotX)

        switch chinUpState {
        case .idle:
            // 相对慢跟随基线向上抬起 >= 15°（+Δpitch）
            guard dp >= config.chinUpEnterRad else { return }
            if absDy > config.chinUpMaxYawRad || absDr > config.chinUpMaxRollRad {
                let other = max(absDy, absDr)
                emitRejection(HeadGestureRejection(
                    candidate: .chinUp, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: absRx, amplitudeRad: dp,
                    durationMs: 0, dominanceRatio: dp / max(other, 1e-4), reversals: 0
                ), out: &out)
                return
            }
            chinUpState = .holding(
                startTime: t,
                peakPitch: dp,
                peakRate: absRx,
                maxYawAmp: absDy,
                maxRollAmp: absDr
            )

        case let .holding(startTime, peakPitch, peakRate, maxYawAmp, maxRollAmp):
            let elapsed = t - startTime
            let newPeak = max(peakPitch, dp)
            let newRate = max(peakRate, absRx)
            let newYaw = max(maxYawAmp, absDy)
            let newRoll = max(maxRollAmp, absDr)
            let other = max(newYaw, newRoll)
            let ratio = newPeak / max(other, 1e-4)

            if newYaw > config.chinUpMaxYawRad || newRoll > config.chinUpMaxRollRad {
                chinUpState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: .chinUp, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: newRate, amplitudeRad: newPeak,
                    durationMs: Int((max(0, elapsed) * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            if elapsed > config.chinUpHoldMaxSec {
                chinUpState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: .chinUp, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: newRate, amplitudeRad: newPeak,
                    durationMs: Int((elapsed * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            // 离开保持区（回落到峰值 75% 以下）
            if dp < newPeak * config.chinUpLeaveHoldRatio {
                if elapsed < config.chinUpHoldMinSec {
                    // 停留不到 0.25s：不属于抬下巴，静默退回（快速动作交由 nod 处理）
                    chinUpState = .idle
                    return
                }
                // 已经一步回落到 45% 以内时直接结算，否则进 returning 等待 0.8s 内回落
                if dp <= newPeak * config.returnToPeakRatio {
                    chinUpState = .idle
                    finalizeChinUp(
                        t: t, totalDuration: elapsed, holdDuration: elapsed,
                        peakPitch: newPeak, peakRate: newRate, ratio: ratio, out: &out
                    )
                    return
                }
                chinUpState = .returning(
                    startTime: startTime,
                    holdEndTime: t,
                    holdDuration: elapsed,
                    peakPitch: newPeak,
                    peakRate: newRate,
                    maxYawAmp: newYaw,
                    maxRollAmp: newRoll
                )
                return
            }

            chinUpState = .holding(
                startTime: startTime,
                peakPitch: newPeak,
                peakRate: newRate,
                maxYawAmp: newYaw,
                maxRollAmp: newRoll
            )

        case let .returning(startTime, holdEndTime, holdDuration, peakPitch, peakRate, maxYawAmp, maxRollAmp):
            let retElapsed = t - holdEndTime
            let totalElapsed = t - startTime
            let newPeak = max(peakPitch, dp)
            let newRate = max(peakRate, absRx)
            let newYaw = max(maxYawAmp, absDy)
            let newRoll = max(maxRollAmp, absDr)
            let other = max(newYaw, newRoll)
            let ratio = newPeak / max(other, 1e-4)

            if newYaw > config.chinUpMaxYawRad || newRoll > config.chinUpMaxRollRad {
                chinUpState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: .chinUp, reason: .lowDominance, timestamp: t,
                    peakRateRadPerSec: newRate, amplitudeRad: newPeak,
                    durationMs: Int((max(0, totalElapsed) * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            if retElapsed > config.chinUpReturnMaxSec {
                chinUpState = .idle
                out.rejections.append(HeadGestureRejection(
                    candidate: .chinUp, reason: .timeout, timestamp: t,
                    peakRateRadPerSec: newRate, amplitudeRad: newPeak,
                    durationMs: Int((max(0, totalElapsed) * 1000).rounded()),
                    dominanceRatio: ratio, reversals: 0
                ))
                return
            }

            if dp <= newPeak * config.returnToPeakRatio {
                chinUpState = .idle
                finalizeChinUp(
                    t: t, totalDuration: totalElapsed, holdDuration: holdDuration,
                    peakPitch: newPeak, peakRate: newRate, ratio: ratio, out: &out
                )
                return
            }

            chinUpState = .returning(
                startTime: startTime,
                holdEndTime: holdEndTime,
                holdDuration: holdDuration,
                peakPitch: newPeak,
                peakRate: newRate,
                maxYawAmp: newYaw,
                maxRollAmp: newRoll
            )
        }
    }

    private mutating func finalizeChinUp(
        t: TimeInterval,
        totalDuration: Double,
        holdDuration: Double,
        peakPitch: Double,
        peakRate: Double,
        ratio: Double,
        out: inout HeadGestureStepOutput
    ) {
        let durMs = Int((max(0, totalDuration) * 1000).rounded())
        if let gate = gateRejectReason(at: t, isPrimary: false) {
            out.rejections.append(HeadGestureRejection(
                candidate: .chinUp, reason: gate, timestamp: t,
                peakRateRadPerSec: peakRate, amplitudeRad: peakPitch,
                durationMs: durMs, dominanceRatio: ratio, reversals: 1
            ))
            return
        }
        commitTrigger(HeadGestureEvent(
            kind: .chinUp, timestamp: t,
            peakRateRadPerSec: peakRate, durationMs: durMs,
            amplitudeRad: peakPitch, dominanceRatio: ratio,
            reversals: 1, detail: "hold=\(Int((holdDuration * 1000).rounded()))ms"
        ), out: &out)
    }

    private static func wrapAngle(_ a: Double) -> Double {
        var x = a
        while x > .pi { x -= 2 * .pi }
        while x < -.pi { x += 2 * .pi }
        return x
    }
}

/// 头部动作触发后写入聊天窗口的本地 DEBUG 气泡文案（纯 Foundation，离线可测）。
/// 带时间戳、动作名、执行结果与关键数值，方便 Chris 直接在聊天框里长按/右键「引用」反馈误触发。
nonisolated enum HeadGestureDebugLine {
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
                if msg.contains("没有音频在播") { return (nil, "忽略(无音频在播)") }
                if msg.contains("无选项卡") { return (nil, "忽略(无选项卡)") }
                if msg.contains("仅打日志") { return (nil, "仅记录") }
            }
        }
        if kind == .circleURDL { return (nil, "仅记录") }
        return (nil, mode == .multipleChoice ? "仅记录(选择题未武装)" : "仅记录")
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

/// 头部手势模式：与「独占音频」开关解耦。
/// - `multipleChoice`：现有选择题模式（点头左 / 摆头中 / 摇头右）。
/// - `handsFree1`：无手模式一（点头开始/发送说话、摆头印度式认可发推荐项 opts[0]、摇头跳过当前音频、画圈上左下右重播；录音中禁摇头/摆头/画圈）。
nonisolated enum HeadGestureMode: String, Sendable, Equatable {
    case multipleChoice
    case handsFree1

    /// 两个开关（「独占音频」与「无手模式一」）都开时以无手模式一为准，避免同一手势两种语义；
    /// 且无手模式一完全不依赖「独占音频」开关状态。
    static func resolve(handsFreeMode1: Bool) -> HeadGestureMode {
        handsFreeMode1 ? .handsFree1 : .multipleChoice
    }

    /// 实际音频独占与持麦态（供 `CCAudioSessionPolicy.isExclusiveActive` 复用并离线单测）：
    /// 两个开关相互独立，任一打开即持麦、切独占 PlayAndRecord 会话、启锁屏卡片与耳机静音手势。
    static func effectiveExclusive(audioExclusive: Bool, handsFreeMode1: Bool) -> Bool {
        audioExclusive || handsFreeMode1
    }
}

/// 头部手势回答武装状态机与模式路由器（纯逻辑，零 CoreMotion / LiveKit 依赖）。
///
/// 规则：
/// - 武装只看选项卡在不在：选择题模式需 `wait` 非空且有效 `opts` >= 2；无手模式一只需 `wait` 非空且 `opts` >= 1；
/// - 无窗口、无倒计时；
/// - 任何外部操作（发语音/打字/点别的）均不消费武装（按住说话期间仅暂避，松手卡还在就继续武装）；
/// - 唯一消费条件：同一个 `waitKey` 已通过手势发出过一次，防止重复发送；
/// - 耳机断开时暂停武装（不消费），重戴继续；
/// - 选择题模式映射：
///   - 2 个选项：nod=opts[0]、shake=opts[1]、wobble 不做事（仅打日志，不解除武装）；
///   - 3 个选项：nod=opts[0]（左）、wobble=opts[1]（中）、shake=opts[2]（右）；
///   - >=4 个选项：nod=第一个（opts[0]）、wobble=第二个（opts[1]）、shake=最后一个（opts.last）；
/// - 无手模式一映射（Chris 12-24 22:23 重排）：
///   - 点头：未录音 ⇒ 开始说话（`.startTalking`）；录音中 ⇒ 结束并发送（`.stopTalking`，绝不再开新段）；
///   - 摆头（roll，印度式认可）：未录音且有选项卡 ⇒ 发推荐项 `opts[0]`（`cc.gesture=wobble`，`cc.optl=optl[0]`）；无选项卡只打日志；
///   - 摇头（yaw）：未录音且有音频在播 ⇒ 跳过当前音频（`.skipAudio`，走与跳过/下一条播放控制同一条路）；没音频在播只打日志；
///   - 画圈（上→左→下→右 `circleULDR`）：未录音 ⇒ 重播当前/最近一段回复（`.replay`）；
///   - 反方向画圈（`circleURDL`）：所有模式下只打日志、不绑功能；
///   - 录音中禁用摇头、摆头、画圈（只打日志，防说话晃头误触）；
/// - 歪头/抬下巴在所有模式下均只打日志、绝不触发动作。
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
    private(set) var phase: Phase = .idle
    private var consumedKeys: [String] = []
    private let maxConsumedKeys = 64

    init(config: HeadGestureConfig = .round2, mode: HeadGestureMode = .multipleChoice) {
        self.config = config
        self.mode = mode
    }

    var isArmed: Bool {
        if case .armed = phase { return true }
        return false
    }

    /// 切换手势模式（不消费未答选项卡；若当前处于武装态则清回 idle，等待紧随其后的 reconcile 按新模式重武装）。
    @discardableResult
    mutating func setMode(_ next: HeadGestureMode) -> [Action] {
        guard next != mode else { return [] }
        mode = next
        var actions: [Action] = [.log("手势模式切换：\(next == .handsFree1 ? "无手模式一（点头说话/摆头选推荐/摇头跳过/画圈重播）" : "选择题模式（点头左/摆头中/摇头右）")")]
        if case let .armed(target) = phase {
            disarm(target: target, reason: "手势模式切换", consume: false, actions: &actions)
        }
        return actions
    }

    private var minOptionCount: Int {
        mode == .handsFree1 ? 1 : 2
    }

    mutating func reconcile(
        rooms: [HeadGestureAnswerRoomState],
        headphoneConnected: Bool = true,
        now: TimeInterval = 0
    ) -> [Action] {
        _ = now
        var actions: [Action] = []

        // 1. 检查当前已武装目标是否仍有效（所有非手势原因均不消费 waitKey）
        if case let .armed(target) = phase {
            if let reason = invalidationReason(target: target, rooms: rooms) {
                disarm(target: target, reason: reason, consume: false, actions: &actions)
            } else if !headphoneConnected {
                disarm(target: target, reason: "耳机已断开（暂停，重戴继续）", consume: false, actions: &actions)
            }
        }

        // 2. 空闲且耳机连着时，只要有房间挂着选项卡就立刻武装（不管语音是否在播）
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
                if mode == .handsFree1 {
                    actions.append(.log(
                        "武装开始(无手模式一)：房间=\(target.room) opts=\(target.opts.count) wobble(认可)=「\(target.optl[0])」"
                    ))
                } else {
                    let shakeIdx = target.opts.count - 1
                    let wobblePart = target.opts.count >= 3 ? " wobble=「\(target.optl[1])」" : ""
                    actions.append(.log(
                        "武装开始：房间=\(target.room) opts=\(target.opts.count) nod=「\(target.optl[0])」\(wobblePart) shake=「\(target.optl[shakeIdx])」"
                    ))
                }
            }
        }

        return actions
    }

    static func optionIndex(for kind: HeadGestureKind, optionCount: Int) -> Int? {
        guard optionCount >= 2 else { return nil }
        switch kind {
        case .nod:
            return 0
        case .wobble:
            return optionCount >= 3 ? 1 : nil
        case .shake:
            return optionCount - 1
        case .tiltLeft, .tiltRight, .chinUp, .circleULDR, .circleURDL:
            return nil
        }
    }

    mutating func handleGesture(
        _ kind: HeadGestureKind,
        rooms: [HeadGestureAnswerRoomState] = [],
        now: TimeInterval = 0
    ) -> [Action] {
        _ = now
        guard kind == .nod || kind == .shake || kind == .wobble || kind == .circleULDR || kind == .circleURDL else { return [] }

        switch mode {
        case .multipleChoice:
            // 选择题模式：只允许武装内 nod / shake / wobble（>=3 选项）触发回答；画圈只打日志不动作
            if kind == .circleULDR || kind == .circleURDL {
                return []
            }
            guard case let .armed(target) = phase else { return [] }
            guard let idx = Self.optionIndex(for: kind, optionCount: target.opts.count),
                  target.opts.indices.contains(idx),
                  target.optl.indices.contains(idx)
            else { return [] }

            var actions: [Action] = []
            let text = target.opts[idx]
            let label = target.optl[idx]
            actions.append(.log(
                "头部手势回答触发：房间=\(target.room) gesture=\(kind.rawValue) "
                + "idx=\(idx)/\(target.opts.count) label=「\(label)」 text=「\(text)」"
            ))
            disarm(target: target, reason: "已通过手势回答(\(kind.rawValue))", consume: true, actions: &actions)
            actions.append(.send(room: target.room, gesture: kind, text: text, label: label))
            return actions

        case .handsFree1:
            // 无手模式一：录音中点头＝结束并发送（不再开新段），摇头、摆头、画圈全部禁用
            if let recordingRoom = rooms.first(where: { $0.holdingToTalk })?.room {
                switch kind {
                case .nod:
                    return [
                        .log("无手模式一：录音中点头 → 结束并发送（房间=\(recordingRoom)）"),
                        .stopTalking(room: recordingRoom),
                    ]
                case .shake:
                    return [.log("无手模式一：录音中禁用摇头（忽略，防说话晃头误触）")]
                case .wobble:
                    return [.log("无手模式一：录音中禁用摆头（忽略，防说话晃头误触）")]
                case .circleULDR, .circleURDL:
                    return [.log("无手模式一：录音中禁用画圈（忽略，防说话晃头误触）")]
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
                    return [.log("无手模式一：点头忽略（没有可用房间）")]
                }
                return [
                    .log("无手模式一：点头 → 开始说话（房间=\(room)）"),
                    .startTalking(room: room),
                ]

            case .wobble:
                guard case let .armed(target) = phase,
                      let text = target.opts.first,
                      let label = target.optl.first
                else {
                    return [.log("无手模式一：摆头（无选项卡，忽略）")]
                }
                var actions: [Action] = []
                actions.append(.log(
                    "无手模式一：摆头（认可）→ 房间=\(target.room) gesture=wobble "
                    + "idx=0/\(target.opts.count) label=「\(label)」 text=「\(text)」"
                ))
                disarm(target: target, reason: "已通过无手模式一摆头选择推荐项", consume: true, actions: &actions)
                actions.append(.send(room: target.room, gesture: .wobble, text: text, label: label))
                return actions

            case .shake:
                guard let room = rooms.first(where: { $0.isActiveRoom && $0.voicePlaying })?.room
                    ?? rooms.first(where: { $0.voicePlaying })?.room
                else {
                    return [.log("无手模式一：摇头（当前没有音频在播，忽略）")]
                }
                return [
                    .log("无手模式一：摇头 → 跳过当前音频（房间=\(room)）"),
                    .skipAudio(room: room),
                ]

            case .circleULDR:
                guard let room = rooms.first(where: { $0.isActiveRoom })?.room
                    ?? rooms.first(where: { $0.voicePlaying })?.room
                    ?? rooms.first(where: { $0.connected })?.room
                    ?? rooms.first?.room
                else {
                    return [.log("无手模式一：画圈(上左下右)忽略（没有可用房间）")]
                }
                return [
                    .log("无手模式一：画圈(上左下右) → 重播当前/最近回复（房间=\(room)）"),
                    .replay(room: room),
                ]

            case .circleURDL:
                return [.log("无手模式一：反方向画圈（仅打日志，不触发动作）")]

            default:
                return []
            }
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
        for kind in [HeadGestureKind.nod, HeadGestureKind.wobble, HeadGestureKind.shake] {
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

    /// 设置页开关切换「手势需连做两次」时实时生效（绝不在 MainActor 闭包里直接入队 motionQueue）。
    @MainActor
    func setRequireDoubleGesture(_ enabled: Bool) {
        applyRequireDoubleOnMotionQueue(enabled)
    }

    nonisolated private func applyRequireDoubleOnMotionQueue(_ enabled: Bool) {
        motionQueue.addOperation { [weak self] in
            guard let self else { return }
            self.classifier.config.requireDoubleGesture = enabled
            self.classifier.reset()
            self.log("模式切换：手势需连做两次=\(enabled ? "开（双次触发）" : "关（单次触发）")")
        }
    }

    /// 「无手模式一」开关切换时实时生效：开启切到无手模式一，关闭退回选择题模式。
    @MainActor
    func setHandsFreeMode1(_ enabled: Bool) {
        let mode = HeadGestureMode.resolve(handsFreeMode1: enabled)
        let actions = armer.setMode(mode)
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
        let hf1 = CCStore.handsFreeMode1
        _ = armer.setMode(HeadGestureMode.resolve(handsFreeMode1: hf1))
        applyRequireDoubleOnMotionQueue(dbl)
        log(
            "启动(R2)：isDeviceMotionAvailable=\(avail) auth=\(auth) 手势模式=\(hf1 ? "无手模式一" : "选择题模式") 连续一次半模式=\(dbl ? "开" : "关") "
            + "(停顿上限<=\(Int((config.repeatMaxPauseBetweenSegmentsSec * 1000).rounded()))ms "
            + "点头>=\(fmt(config.repeatNodRateThreshold))/段>=\(fmt(config.repeatNodMinSegmentRate))rad/s/\(fmt(config.repeatNodMinAmplitudeRad))rad/rev>=\(config.repeatNodMinReversals)/<=\(fmt(config.repeatNodMaxDurationSec))s "
            + "摆头>=\(fmt(config.repeatWobbleRateThreshold))/段>=\(fmt(config.repeatWobbleMinSegmentRate))rad/s/\(fmt(config.repeatWobbleMinAmplitudeRad))rad/rev>=\(config.repeatWobbleMinReversals)/<=\(fmt(config.repeatWobbleMaxDurationSec))s "
            + "摇头>=\(fmt(config.repeatShakeRateThreshold))/段>=\(fmt(config.repeatShakeMinSegmentRate))rad/s/\(fmt(config.repeatShakeMinAmplitudeRad))rad/rev>=\(config.repeatShakeMinReversals)/<=\(fmt(config.repeatShakeMaxDurationSec))s) "
            + "基线=慢跟随α=\(fmt(config.baselineAlpha)) "
            + "单次nod(>=\(fmt(config.nodRateThreshold))/\(fmt(config.nodMinAmplitudeRad))) 单次shake(>=\(fmt(config.shakeRateThreshold))/\(fmt(config.shakeMinAmplitudeRad))) "
            + "优势比>=\(fmt(config.axisDominanceRatio)) 冷却=\(fmt(config.cooldownSec))s+相对静止\(fmt(config.rearmStillSec))s(<\(fmt(config.stillRateXRadPerSec))/\(fmt(config.stillRateYRadPerSec))/\(fmt(config.stillRateZRadPerSec)))"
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
        guard CCChatPipeline.enabled, let rooms else { return }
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
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 无手模式一：开始说话失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                slot.voiceNote.press(micAlwaysOn: slot.localMedia.isMicrophoneEnabled)
            case let .stopTalking(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 无手模式一：结束说话失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                if slot.voiceNote.phase.isHeld {
                    slot.voiceNote.release()
                }
            case let .replay(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 无手模式一：重播失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                let played = HeadGestureEarcon.shared.play(.circleULDR)
                log("播放选择提示音：gesture=circleULDR (画圈·回环音·重播) ok=\(played)")
                Task { @MainActor [weak self] in
                    await CCLocalReplyPlayer.shared.perform(.replay, slot: slot, fid: nil, refreshFirst: true)
                    self?.log("无手模式一重播完成：房间=\(roomName) result=\(slot.playback.lastError ?? "ok")")
                }
            case let .skipAudio(roomName):
                guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else {
                    log("⚠️ 无手模式一：跳过音频失败，找不到房间 \(roomName)")
                    continue
                }
                CCIdleSleep.shared.touch(.remoteCommand)
                let played = HeadGestureEarcon.shared.play(.shake)
                log("播放选择提示音：gesture=shake (右·下行一声·跳过) ok=\(played)")
                Task { @MainActor [weak self] in
                    await CCLocalReplyPlayer.shared.perform(.skip, slot: slot, fid: nil, refreshFirst: true)
                    self?.log("无手模式一跳过完成：房间=\(roomName) result=\(slot.playback.lastError ?? "ok")")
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

#endif
