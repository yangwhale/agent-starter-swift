import Foundation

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
