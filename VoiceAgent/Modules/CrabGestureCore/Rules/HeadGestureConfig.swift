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
