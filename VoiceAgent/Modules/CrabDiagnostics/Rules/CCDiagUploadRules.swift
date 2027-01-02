import Foundation

/// App 诊断日志远程上传的纯逻辑规则（Chris 12-24 19:20，与服务端 CloseCrab 8629c8e 对齐）。
/// 只依赖 Foundation，可离线单元测试（`Tests/CCDiagUploadTests.swift`）。
nonisolated enum CCDiagUploadRules {
    /// 服务端 → App 的 RPC 方法名。
    static let rpcMethod = "cc.diag.upload"
    /// App → 服务端的字节流 topic。
    static let byteTopic = "cc.diag"
    /// 字节流 attributes 中携带设备名的键。
    static let deviceAttr = "cc.device"
    /// 日志标签。
    static let logTag = "CCDiagUpload"

    /// 单次上传字节上限：30 MiB（与服务端 `DIAG_MAX_BYTES` 一致）。
    static let maxUploadBytes = 30 * 1024 * 1024
    /// 按需请求默认与合法分钟数范围（与服务端 `_take_diag_request` 一致）。
    static let defaultMinutes = 30
    static let minMinutes = 1
    static let maxMinutes = 1440
    /// 定时主动上传周期：30 分钟。
    static let periodicIntervalSec: TimeInterval = 30 * 60
    /// 字节流分片大小（15 KiB，适配 WebRTC 数据通道分包）。
    static let streamChunkBytes = 15 * 1024

    /// 定时增量上传的水位标记：记录已成功上传到的文件名与字节偏移。
    struct Watermark: Sendable, Equatable {
        var fileName: String
        var byteOffset: Int
    }

    struct IncrementalResult: Sendable, Equatable {
        let data: Data
        let nextWatermark: Watermark?
    }

    // MARK: - RPC 协议编解码

    /// 解析 `cc.diag.upload` 入参 JSON `{"minutes": N}`，非法或缺失退回 30，钳位到 `1...1440`。
    static func parseRequestMinutes(_ payload: String) -> Int {
        guard let d = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else {
            return defaultMinutes
        }
        let raw: Int?
        if let n = obj["minutes"] as? Int {
            raw = n
        } else if let n = obj["minutes"] as? Double, n.isFinite {
            raw = Int(n.rounded())
        } else if let s = obj["minutes"] as? String {
            raw = Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            raw = nil
        }
        guard let v = raw else { return defaultMinutes }
        return max(minMinutes, min(maxMinutes, v))
    }

    /// 编码 RPC 回包：`{"ok":true,"bytes":N}` 或 `{"ok":false,"error":"..."}`。
    static func encodeReply(ok: Bool, bytes: Int? = nil, error: String? = nil) -> String {
        var dict: [String: Any] = ["ok": ok]
        if let bytes { dict["bytes"] = bytes }
        if let error, !error.isEmpty { dict["error"] = error }
        guard let d = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8)
        else {
            return ok ? "{\"ok\":true}" : "{\"ok\":false,\"error\":\"encode_failed\"}"
        }
        return s
    }

    /// 上传文件名（纯 ASCII 安全字符，服务端落盘为 `<HKT时间>-<name>`）。
    static func uploadFileName(tag: String) -> String {
        let ok = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let clean = String(tag.prefix(32).map { ok.contains($0) ? $0 : "-" })
        let stem = clean.isEmpty ? "diag" : clean
        return "diag-\(stem).log"
    }

    /// 定时主动上传触发条件：前台始终允许；后台仅在持麦后台（常开挂麦 / 独占音频 / 无手模式一）时允许。
    static func shouldRunPeriodicUpload(inBackground: Bool, holdingMicInBackground: Bool) -> Bool {
        !inBackground || holdingMicInBackground
    }

    // MARK: - 行时间戳解析（纯 ASCII，无 DateFormatter，线程安全）

    /// 解析 `CCDiagLogRules.line` 开头固定 29 字符时间戳：`2026-12-24 19:20:03.123+08:00`。
    static func parseLineTimestamp(_ line: Substring) -> Date? {
        let bytes = Array(line.utf8.prefix(29))
        guard bytes.count == 29 else { return nil }
        // 校验分隔符: YYYY-MM-DD HH:MM:SS.SSS±HH:MM
        guard bytes[4] == 45, bytes[7] == 45, bytes[10] == 32,
              bytes[13] == 58, bytes[16] == 58, bytes[19] == 46,
              (bytes[23] == 43 || bytes[23] == 45), bytes[26] == 58
        else { return nil }

        func digits(_ start: Int, _ len: Int) -> Int? {
            var v = 0
            for i in start ..< (start + len) {
                let b = bytes[i]
                guard b >= 48, b <= 57 else { return nil }
                v = v * 10 + Int(b - 48)
            }
            return v
        }

        guard let year = digits(0, 4),
              let month = digits(5, 2), (1 ... 12).contains(month),
              let day = digits(8, 2), (1 ... 31).contains(day),
              let hour = digits(11, 2), (0 ... 23).contains(hour),
              let minute = digits(14, 2), (0 ... 59).contains(minute),
              let second = digits(17, 2), (0 ... 59).contains(second),
              let ms = digits(20, 3),
              let tzH = digits(24, 2), (0 ... 23).contains(tzH),
              let tzM = digits(27, 2), (0 ... 59).contains(tzM)
        else { return nil }

        let tzSign = bytes[23] == 45 ? -1 : 1
        let tzOffsetSec = tzSign * (tzH * 3600 + tzM * 60)

        // 使用 Howard Hinnant civil-from-days 逆算法求 UTC 纪元秒，避免 Calendar 分配开销
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mAdj = month + (month > 2 ? -3 : 9)
        let doy = (153 * mAdj + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let daysSinceEpoch = era * 146_097 + doe - 719_468
        let localSec = daysSinceEpoch * 86_400 + hour * 3600 + minute * 60 + second
        let utcSec = Double(localSec - tzOffsetSec) + Double(ms) / 1000.0
        return Date(timeIntervalSince1970: utcSec)
    }

    // MARK: - 按分钟收集与 30 MiB 截尾

    /// 截断到不超过 `maxBytes`（保留最新尾部，并尽量对齐到换行符之后，避免截断 UTF-8 字符或半行）。
    static func capTail(_ data: Data, maxBytes: Int = maxUploadBytes) -> Data {
        guard maxBytes > 0 else { return Data() }
        guard data.count > maxBytes else { return data }
        let startIdx = data.index(data.endIndex, offsetBy: -maxBytes)
        let tail = data[startIdx...]
        if let nl = tail.firstIndex(of: 0x0A) {
            let after = tail.index(after: nl)
            if after < tail.endIndex {
                return Data(tail[after...])
            }
        }
        return Data(tail)
    }

    /// 收集最近 `minutes` 分钟的日志（按 `files` 从旧到新合并），超 `maxBytes` 截取最近尾部。
    static func collectRecent(
        files: [URL],
        minutes: Int,
        now: Date = Date(),
        maxBytes: Int = maxUploadBytes
    ) -> Data {
        let clamped = max(minMinutes, min(maxMinutes, minutes))
        let cutoff = now.addingTimeInterval(-Double(clamped) * 60.0)
        var chunksNewestFirst: [Data] = []
        var accumulatedBytes = 0

        for url in files.reversed() {
            guard let content = try? String(contentsOf: url, encoding: .utf8), !content.isEmpty else {
                continue
            }
            var keptLines: [Substring] = []
            var sawAnyTimestamp = false
            var sawAnyAfterCutoff = false
            var keepingContinuation = false

            for rawLine in content.split(separator: "\n", omittingEmptySubsequences: false) {
                if rawLine.isEmpty { continue }
                if let ts = parseLineTimestamp(rawLine) {
                    sawAnyTimestamp = true
                    if ts >= cutoff {
                        sawAnyAfterCutoff = true
                        keepingContinuation = true
                        keptLines.append(rawLine)
                    } else {
                        keepingContinuation = false
                    }
                } else if keepingContinuation {
                    keptLines.append(rawLine)
                }
            }

            if !keptLines.isEmpty {
                let joined = keptLines.joined(separator: "\n") + "\n"
                let d = Data(joined.utf8)
                chunksNewestFirst.append(d)
                accumulatedBytes += d.count
                if accumulatedBytes >= maxBytes {
                    break
                }
            }
            // 该文件里已经有时间戳但全部早于 cutoff，说明更旧的文件肯定也早于 cutoff，提前结束
            if sawAnyTimestamp, !sawAnyAfterCutoff {
                break
            }
        }

        guard !chunksNewestFirst.isEmpty else { return Data() }
        var merged = Data(capacity: min(accumulatedBytes, maxBytes))
        for chunk in chunksNewestFirst.reversed() {
            merged.append(chunk)
        }
        return capTail(merged, maxBytes: maxBytes)
    }

    /// 收集定时增量日志：
    /// - 首次（`watermark == nil`）：取最近 `fallbackMinutes` 分钟日志，并将新水位推到最新文件末尾；
    /// - 后续：只取 `(watermark.fileName, watermark.byteOffset)` 之后的新增字节（跨滚动文件）。
    static func collectIncremental(
        files: [URL],
        watermark: Watermark?,
        fallbackMinutes: Int = defaultMinutes,
        now: Date = Date(),
        maxBytes: Int = maxUploadBytes
    ) -> IncrementalResult {
        guard let newest = files.last else {
            return IncrementalResult(data: Data(), nextWatermark: watermark)
        }
        let newestSize = fileSize(newest)
        let endMark = Watermark(fileName: newest.lastPathComponent, byteOffset: newestSize)

        guard let mark = watermark else {
            let initial = collectRecent(files: files, minutes: fallbackMinutes, now: now, maxBytes: maxBytes)
            return IncrementalResult(data: initial, nextWatermark: endMark)
        }

        var merged = Data()
        if let idx = files.firstIndex(where: { $0.lastPathComponent == mark.fileName }) {
            // 读取标记文件新增部分
            if let fileData = try? Data(contentsOf: files[idx]) {
                let off = max(0, min(mark.byteOffset, fileData.count))
                if off < fileData.count {
                    merged.append(fileData[off...])
                }
            }
            // 读取之后滚动出的新文件
            if idx + 1 < files.count {
                for url in files[(idx + 1)...] {
                    if let d = try? Data(contentsOf: url), !d.isEmpty {
                        merged.append(d)
                    }
                }
            }
        } else {
            // 上次水位文件已被滚动删掉：回退收集最近 fallbackMinutes 分钟
            let recent = collectRecent(files: files, minutes: fallbackMinutes, now: now, maxBytes: maxBytes)
            return IncrementalResult(data: recent, nextWatermark: endMark)
        }

        return IncrementalResult(data: capTail(merged, maxBytes: maxBytes), nextWatermark: endMark)
    }

    private static func fileSize(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }
}
