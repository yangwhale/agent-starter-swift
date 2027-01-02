import Foundation

/// 录音实时音量波形与「没听到声音」提示的**纯规则**（纯 Foundation，离线可测，见 `Tests/CCVoiceMeterRulesTests.swift`）。
///
/// ## 波形样式（Chris 2026-12-28 15:51）
///
/// 参考 iOS 系统「语音备忘录」：竖线按音量强弱定高矮，从右往左滚动，没声音时退成一排小点。
/// 刷新率 25 Hz（40 ms 一帧，落在 20–30 Hz 区间）；只在 `phase == .recording` 期间采集，录音结束即停。
///
/// ## 「没听到声音」判定
///
/// 同时覆盖两种真实场景：
/// 1. **外接麦物理静音**（如猛玛静音键关闭）：采样严格全零（`rms == 0` / `dBFS <= -75 dB`）；
/// 2. **内置麦 / AirPods 安静环境未说话**：有环境底噪（约 `-55 ~ -46 dB`），低于正常说话门槛（平均 `-42 dB` / 峰值 `-34 dB`）。
///
/// 连续超过 `noVoiceDelay`（1.2 秒）一直没听到声音 ⇒ 显示「没听到声音」轻提示；
/// 一旦检测到持续人声（连续 2 帧 ≥ 说话门槛，或单帧明显人声 ≥ `-32 dB` 平均 / `-24 dB` 峰值）⇒ 立即自动消失，
/// 且本段后续句间停顿不再误报。
public nonisolated enum CCVoiceMeterRules {
    /// 波形刷新间隔（秒）：25 Hz。
    public static let sampleInterval: TimeInterval = 0.04
    /// 环形历史最多保留的柱子数（宽屏/长条铺满绰绰有余）。
    public static let maxSamples = 96

    /// 视觉映射地板（dBFS）：低于此值归 0（退成小点），与 `CCVoiceBars` 口径一致。
    public static let dbFloor: Double = -50.0
    /// 视觉映射天花板（dBFS）：正常大声说话到此封顶为 1.0。
    public static let dbCeiling: Double = -6.0

    /// 超过这么久一直没听到声音，就显示「没听到声音」提示（秒）。
    public static let noVoiceDelay: TimeInterval = 1.2
    /// 严格静音 / 数字全零上限（dBFS）：外接麦静音或系统掐麦时落在它以下（约 `rms <= 0.00018`）。
    public static let strictZeroDb: Double = -75.0
    /// 常规人声平均电平门槛（dBFS）：高于安静室内内置麦底噪（约 -55 ~ -46 dB），低于轻声说话（约 -38 ~ -15 dB）。
    public static let speechAverageDb: Double = -42.0
    /// 常规人声峰值电平门槛（dBFS）：辅音 / 短音节峰值容易先过线。
    public static let speechPeakDb: Double = -34.0
    /// 强人声单帧即时确认门槛（dBFS）：无需等 2 帧，立刻消除提示。
    public static let strongAverageDb: Double = -32.0
    public static let strongPeakDb: Double = -24.0
    /// 连续多少帧过常规门槛才确认「有声音」（过滤单帧按键咔哒声；2 帧 ≈ 80 ms）。
    public static let voiceConfirmTicks = 2

    /// 线性幅值（Float32 RMS 或峰值，0...1）换算为 dBFS（-160...0）。
    public static func dbfs(fromLinear value: Float) -> Double {
        guard value.isFinite, value > 1e-7 else { return -160.0 }
        return min(0.0, 20.0 * log10(Double(value)))
    }

    /// 将平均/峰值 dBFS 映射为 0...1 的视觉柱高。
    /// 静音或环境微弱底噪归 0（界面画成小点）；人声按轻微幂函数曲线展开，轻声也有明显起伏。
    public static func visualLevel(averageDb: Double, peakDb: Double? = nil) -> Float {
        let avg = averageDb.isFinite ? min(averageDb, 0.0) : -160.0
        let eff: Double
        if let p = peakDb, p.isFinite {
            let clampedPeak = min(p, 0.0)
            eff = 0.70 * avg + 0.30 * clampedPeak
        } else {
            eff = avg
        }
        let span = dbCeiling - dbFloor
        guard span > 0 else { return 0 }
        let norm = (eff - dbFloor) / span
        if norm <= 0.02 { return 0 }
        let clamped = min(max(norm, 0.0), 1.0)
        return Float(pow(clamped, 0.85))
    }

    /// 这一帧是否明显高于全零与安静环境底噪（疑似人声）。
    public static func isSpeechSample(averageDb: Double, peakDb: Double? = nil) -> Bool {
        let avg = averageDb.isFinite ? averageDb : -160.0
        let peak = (peakDb?.isFinite == true) ? peakDb! : -160.0
        if avg <= strictZeroDb && peak <= strictZeroDb { return false }
        if avg >= speechAverageDb { return true }
        if peak >= speechPeakDb && avg > strictZeroDb { return true }
        return false
    }

    /// 这一帧是否强到单帧即可直接确认「有声音」（不用等连续 2 帧）。
    public static func isStrongSpeechSample(averageDb: Double, peakDb: Double? = nil) -> Bool {
        let avg = averageDb.isFinite ? averageDb : -160.0
        let peak = (peakDb?.isFinite == true) ? peakDb! : -160.0
        guard avg > strictZeroDb || peak > strictZeroDb else { return false }
        if avg >= strongAverageDb { return true }
        if peak >= strongPeakDb && avg > strictZeroDb { return true }
        return false
    }

    /// 一次录音期间的实时波形缓冲 + 「没听到声音」状态机。值类型，便于离线单测。
    public struct State: Equatable, Sendable {
        /// 从旧到新排列的 0...1 视觉柱高（`last` 是最新一帧，画在最右侧）。
        public private(set) var samples: [Float] = []
        /// 本次录音已累计采样的时长（秒）。
        public private(set) var elapsed: TimeInterval = 0
        /// 本次录音是否已经听到过有效人声。
        public private(set) var heardVoice = false
        private var voiceStreak = 0

        public init() {}

        /// 是否在绿条上显示「没听到声音」轻提示。
        public var showNoVoiceHint: Bool {
            !heardVoice && elapsed + 1e-9 >= CCVoiceMeterRules.noVoiceDelay
        }

        /// 喂入一帧 dBFS 读数（`AVAudioRecorder` 路径）。
        public mutating func push(averageDb: Double, peakDb: Double? = nil, dt: TimeInterval = CCVoiceMeterRules.sampleInterval) {
            let step = max(0, dt.isFinite ? dt : 0)
            elapsed += step

            let level = CCVoiceMeterRules.visualLevel(averageDb: averageDb, peakDb: peakDb)
            samples.append(level)
            if samples.count > CCVoiceMeterRules.maxSamples {
                samples.removeFirst(samples.count - CCVoiceMeterRules.maxSamples)
            }

            guard !heardVoice else { return }
            if CCVoiceMeterRules.isStrongSpeechSample(averageDb: averageDb, peakDb: peakDb) {
                heardVoice = true
                voiceStreak = 0
            } else if CCVoiceMeterRules.isSpeechSample(averageDb: averageDb, peakDb: peakDb) {
                voiceStreak += 1
                if voiceStreak >= CCVoiceMeterRules.voiceConfirmTicks {
                    heardVoice = true
                    voiceStreak = 0
                }
            } else {
                voiceStreak = 0
            }
        }

        /// 喂入一帧线性 RMS / 峰值读数（`CCBackgroundMic` 常开引擎 tap 路径）。
        public mutating func pushLinear(rms: Float, peak: Float, dt: TimeInterval = CCVoiceMeterRules.sampleInterval) {
            push(
                averageDb: CCVoiceMeterRules.dbfs(fromLinear: rms),
                peakDb: CCVoiceMeterRules.dbfs(fromLinear: peak),
                dt: dt
            )
        }

        /// 重置为新一段录音的初始状态。
        public mutating func reset() {
            self = State()
        }
    }
}
