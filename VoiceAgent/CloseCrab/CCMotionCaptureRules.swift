import Foundation
import zlib

/// 「运动采集模式」纯逻辑规则：JSONL 记录格式化、`cc.label` RPC 编解码、gzip 压缩与大文件自动分段。
/// 仅依赖 Foundation + 系统 zlib，支持离线单元测试（`Tests/CCMotionCaptureTests.swift`）。
nonisolated enum CCMotionCaptureRules {
    static let rpcLabelMethod = "cc.label"
    static let logTag = "CCMotionCapture"
    static let filePrefix = "motion-"
    static let targetHz: Double = 50.0
    static let targetIntervalSec: TimeInterval = 1.0 / targetHz

    /// 顶部快捷标签按钮（按 Chris 21:11 指定顺序）。
    static let presetLabels: [String] = [
        "静坐",
        "坐着点头",
        "坐着摇头",
        "站立",
        "走路",
        "走路中点头",
        "椭圆机",
        "说话聊天",
    ]

    /// 单个原始采集段达到该大小（6 MiB ≈ 6–8 分钟 50Hz 数据，gzip 后约 1.2–1.6 MiB）时自动轮转并上传。
    static let segmentRotateRawBytes = 6 * 1024 * 1024
    /// 单个压缩分段上传字节上限（24 MiB，稳妥低于服务端 `cc.diag` 30 MiB 硬上限）。
    static let maxCompressedChunkBytes = 24 * 1024 * 1024
    /// 单个压缩分段对应的最大原始切分尺寸（12 MiB 原始文本，gzip 后远小于 24 MiB）。
    static let defaultUploadRawChunkBytes = 12 * 1024 * 1024

    struct CompressedSegment: Sendable, Equatable {
        let fileName: String
        let data: Data
        let rawBytes: Int
    }

    // MARK: - RPC cc.label 编解码

    /// 解析 `cc.label` 入参 JSON `{"label": "..."}`，返回非空裁剪后的标签（最长 64 字符）。
    static func parseLabelPayload(_ payload: String) -> String? {
        guard let d = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let raw = obj["label"] as? String
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(64))
    }

    /// 编码 `cc.label` RPC 回包。
    static func encodeLabelReply(ok: Bool, label: String? = nil, capturing: Bool? = nil, error: String? = nil) -> String {
        var dict: [String: Any] = ["ok": ok]
        if let label { dict["label"] = label }
        if let capturing { dict["capturing"] = capturing }
        if let error, !error.isEmpty { dict["error"] = error }
        guard let d = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8)
        else {
            return ok ? "{\"ok\":true}" : "{\"ok\":false,\"error\":\"encode_failed\"}"
        }
        return s
    }

    // MARK: - JSONL 记录格式化（高频 50Hz 避免 JSONSerialization 开销）

    private static func f4(_ v: Double) -> String {
        v.isFinite ? String(format: "%.4f", v) : "0"
    }

    private static func f3(_ v: Double) -> String {
        v.isFinite ? String(format: "%.3f", v) : "0"
    }

    private static func escapeJSON(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count + 4)
        for ch in s {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out
    }

    /// 会话/分段头信息。
    static func formatMetaLine(
        ts: TimeInterval,
        device: String,
        sessionID: String,
        segmentIndex: Int,
        hpAvail: Bool,
        phAvail: Bool,
        pedAvail: Bool,
        hpActAvail: Bool,
        phActAvail: Bool
    ) -> String {
        "{\"k\":\"meta\",\"ts\":\(f3(ts)),\"dev\":\"\(escapeJSON(device))\",\"sid\":\"\(escapeJSON(sessionID))\","
            + "\"seg\":\(segmentIndex),\"hz\":50,"
            + "\"hpAvail\":\(hpAvail),\"phAvail\":\(phAvail),\"pedAvail\":\(pedAvail),"
            + "\"hpActAvail\":\(hpActAvail),\"phActAvail\":\(phActAvail)}\n"
    }

    /// 耳机 CMDeviceMotion 50Hz 原始帧：attitude(p,r,y) + rotationRate(rx,ry,rz) + userAcceleration(ax,ay,az) + gravity(gx,gy,gz)。
    static func formatHeadphoneLine(
        ts: TimeInterval,
        mt: TimeInterval,
        pitch: Double,
        roll: Double,
        yaw: Double,
        rotX: Double,
        rotY: Double,
        rotZ: Double,
        accX: Double,
        accY: Double,
        accZ: Double,
        gravX: Double,
        gravY: Double,
        gravZ: Double
    ) -> String {
        "{\"k\":\"hp\",\"ts\":\(f3(ts)),\"mt\":\(f4(mt)),"
            + "\"p\":\(f4(pitch)),\"r\":\(f4(roll)),\"y\":\(f4(yaw)),"
            + "\"rx\":\(f4(rotX)),\"ry\":\(f4(rotY)),\"rz\":\(f4(rotZ)),"
            + "\"ax\":\(f4(accX)),\"ay\":\(f4(accY)),\"az\":\(f4(accZ)),"
            + "\"gx\":\(f4(gravX)),\"gy\":\(f4(gravY)),\"gz\":\(f4(gravZ))}\n"
    }

    /// 手机 CMDeviceMotion 50Hz 原始帧：userAcceleration(ax,ay,az) + gravity(gx,gy,gz)。
    static func formatPhoneLine(
        ts: TimeInterval,
        mt: TimeInterval,
        accX: Double,
        accY: Double,
        accZ: Double,
        gravX: Double,
        gravY: Double,
        gravZ: Double
    ) -> String {
        "{\"k\":\"ph\",\"ts\":\(f3(ts)),\"mt\":\(f4(mt)),"
            + "\"ax\":\(f4(accX)),\"ay\":\(f4(accY)),\"az\":\(f4(accZ)),"
            + "\"gx\":\(f4(gravX)),\"gy\":\(f4(gravY)),\"gz\":\(f4(gravZ))}\n"
    }

    /// 手机 CMMotionActivityManager / 耳机 CMHeadphoneActivityManager 活动状态变化。
    static func formatActivityLine(
        ts: TimeInterval,
        source: String,
        stationary: Bool,
        walking: Bool,
        running: Bool,
        cycling: Bool,
        automotive: Bool,
        unknown: Bool,
        confidence: String
    ) -> String {
        "{\"k\":\"act\",\"ts\":\(f3(ts)),\"src\":\"\(escapeJSON(source))\","
            + "\"st\":\(stationary),\"wk\":\(walking),\"rn\":\(running),\"cy\":\(cycling),"
            + "\"au\":\(automotive),\"uk\":\(unknown),\"conf\":\"\(escapeJSON(confidence))\"}\n"
    }

    /// 手机计步器 CMPedometer 步数 / 步频 / 配速 / 距离。
    static func formatPedometerLine(
        ts: TimeInterval,
        steps: Int,
        cadence: Double?,
        pace: Double?,
        distance: Double?
    ) -> String {
        let cadStr = cadence.map { $0.isFinite ? f4($0) : "null" } ?? "null"
        let paceStr = pace.map { $0.isFinite ? f4($0) : "null" } ?? "null"
        let distStr = distance.map { $0.isFinite ? f3($0) : "null" } ?? "null"
        return "{\"k\":\"ped\",\"ts\":\(f3(ts)),\"steps\":\(steps),\"cad\":\(cadStr),\"pace\":\(paceStr),\"dist\":\(distStr)}\n"
    }

    /// 标签打点（来自 App 顶部按钮或 `cc.label` RPC）。
    static func formatLabelLine(ts: TimeInterval, label: String, source: String, caller: String? = nil) -> String {
        var s = "{\"k\":\"lbl\",\"ts\":\(f3(ts)),\"label\":\"\(escapeJSON(label))\",\"src\":\"\(escapeJSON(source))\""
        if let caller, !caller.isEmpty {
            s += ",\"caller\":\"\(escapeJSON(caller))\""
        }
        s += "}\n"
        return s
    }

    // MARK: - 文件名与安全字符

    /// 生成以 `motion-` 开头的安全上传文件名（例：`motion-20261224-213000-s01.jsonl.gz`）。
    static func uploadFileName(stem: String, part: Int? = nil, compressed: Bool = true) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        var clean = String(stem.prefix(48).map { allowed.contains($0) ? $0 : "-" })
        if clean.hasPrefix(filePrefix) {
            clean = String(clean.dropFirst(filePrefix.count))
        }
        if clean.isEmpty { clean = "capture" }
        let partSuffix = part.map { String(format: "-p%02d", $0) } ?? ""
        let ext = compressed ? ".jsonl.gz" : ".jsonl"
        return "\(filePrefix)\(clean)\(partSuffix)\(ext)"
    }

    /// 格式化 UTC/本地时间戳作会话标识（纯 ASCII，无 DateFormatter）。
    static func sessionStamp(date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d",
            c.year ?? 2026, c.month ?? 1, c.day ?? 1,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    // MARK: - 标准 RFC 1952 Gzip 压缩 / 解压

    static func gzipCompress(_ input: Data) -> Data? {
        guard !input.isEmpty else { return Data() }
        var stream = z_stream()
        let initRC = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initRC == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data(capacity: max(64, input.count / 4))
        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = input.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(input.count)

            while true {
                let status: Int32 = buffer.withUnsafeMutableBytes { outBuf in
                    guard let outPtr = outBuf.bindMemory(to: Bytef.self).baseAddress else { return Z_MEM_ERROR }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
                if status == Z_STREAM_END { return true }
                if status != Z_OK && status != Z_BUF_ERROR { return false }
                if stream.avail_out != 0 && status == Z_BUF_ERROR { return false }
            }
        }
        return ok ? output : nil
    }

    static func gzipDecompress(_ input: Data) -> Data? {
        guard !input.isEmpty else { return Data() }
        var stream = z_stream()
        let initRC = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initRC == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data(capacity: input.count * 3)
        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let ok: Bool = input.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(input.count)

            while true {
                let status: Int32 = buffer.withUnsafeMutableBytes { outBuf in
                    guard let outPtr = outBuf.bindMemory(to: Bytef.self).baseAddress else { return Z_MEM_ERROR }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
                if status == Z_STREAM_END { return true }
                if status != Z_OK { return false }
            }
        }
        return ok ? output : nil
    }

    // MARK: - 按换行边界自动分段并 gzip 压缩

    /// 把原始 JSONL 数据按换行符切分成不超过 `maxRawChunkBytes` 的分片并逐片 gzip 压缩；
    /// 若某片压缩后仍超 `maxCompressedBytes`，递归二分切分确保每一片严格满足上传上限。
    static func makeCompressedSegments(
        rawData: Data,
        baseStem: String,
        maxRawChunkBytes: Int = defaultUploadRawChunkBytes,
        maxCompressedBytes: Int = maxCompressedChunkBytes
    ) -> [CompressedSegment] {
        guard !rawData.isEmpty else { return [] }
        let rawSlices = splitByNewline(rawData, maxBytes: max(1024, maxRawChunkBytes))
        var compressedPairs: [(Data, Int)] = []

        func appendSlice(_ slice: Data) {
            guard !slice.isEmpty else { return }
            if let gz = gzipCompress(slice) {
                if gz.count <= maxCompressedBytes || slice.count <= 1024 {
                    compressedPairs.append((gz, slice.count))
                    return
                }
                let half = max(512, slice.count / 2)
                let sub = splitByNewline(slice, maxBytes: half)
                if sub.count > 1 {
                    for s in sub { appendSlice(s) }
                } else {
                    compressedPairs.append((gz, slice.count))
                }
            }
        }

        for s in rawSlices {
            appendSlice(s)
        }

        let multi = compressedPairs.count > 1
        return compressedPairs.enumerated().map { idx, pair in
            CompressedSegment(
                fileName: uploadFileName(stem: baseStem, part: multi ? (idx + 1) : nil, compressed: true),
                data: pair.0,
                rawBytes: pair.1
            )
        }
    }

    static func splitByNewline(_ data: Data, maxBytes: Int) -> [Data] {
        guard data.count > maxBytes else { return [data] }
        var out: [Data] = []
        var pos = data.startIndex
        let end = data.endIndex
        while pos < end {
            let remaining = data.distance(from: pos, to: end)
            if remaining <= maxBytes {
                out.append(Data(data[pos ..< end]))
                break
            }
            let limit = data.index(pos, offsetBy: maxBytes)
            // 往前找最后一个换行符，保持每片是完整 JSONL 行
            var cut = limit
            if let nl = data[pos ..< limit].lastIndex(of: 0x0A) {
                cut = data.index(after: nl)
            }
            if cut == pos { cut = limit }
            out.append(Data(data[pos ..< cut]))
            pos = cut
        }
        return out
    }
}
