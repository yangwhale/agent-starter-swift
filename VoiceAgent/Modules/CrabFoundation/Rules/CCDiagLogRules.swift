import Foundation

/// 诊断日志落盘的纯规则（只依赖 Foundation，离线测过：`Tests/CCDiagLogTests.swift`）。
///
/// ## 为什么要落盘（Chris 12-21 19:21）
///
/// 12-21 18:2x 手机 App 自以为连着 Hulk 的房间、其实发不出消息（服务端 hulk 进程和房间都正常，
/// 14:48 以后一条消息都没收到），重启 App 才连上。事后想查查不了：诊断页的「音频事件」、
/// 连接 / 重连日志、`CCPTTTrace` **只在内存里**，重启就丢；大多是 `print`，也不进系统日志。
/// ⇒ 写进本机存储、滚动保留、诊断页能导出。写盘的那一半在 `CCDiagLog`，这里只放判定。
///
/// ## 一行长什么样
///
///     2026-12-21 19:21:03.123+08:00 [reconnect] hulk 探活 → 不通（RpcError 1502）用时 5003ms
///
/// - 时间带毫秒和时区：Chris 在 HKT，手机可能出差在别的时区；带偏移才能跟服务端 UTC 日志对上
/// - 标签方括号括起来，`grep '\[reconnect\]'` 一把捞
/// - 内容里的换行转成 `⏎`：**一条事件永远一行**，按行 tail / grep / 合并不会切坏
/// - 超长截断，尾巴标出丢了多少字（防某个错误描述把一整段 JSON 甩进来）
///
/// ## 隐私
///
/// 调用方负责不传消息正文（只记 id / 长度 / 类型，见 `messageMeta`）。这里再兜一层：
/// JWT（LiveKit token 就是 JWT）、`token=` / `access_token=` / `api_key=` / `secret=` 这类查询参数、
/// `Bearer xxx` 一律抹掉 —— 错误描述里偶尔会带上连接 URL，URL 里有 token。
nonisolated enum CCDiagLogRules {
    /// 目录名（Application Support 下）。
    static let dirName = "diag"
    static let filePrefix = "diag-"
    static let fileSuffix = ".log"

    /// 单文件上限。到了就换新文件。
    static let maxFileBytes = 1_500_000
    /// 最多留几个文件（含正在写的那个）。
    static let maxFiles = 6
    /// 总量封顶。6 × 1.5 MB = 9 MB，本来就不会超；这一条防的是单行很长时某个文件写超了。
    static let maxTotalBytes = 10_000_000
    /// 一行内容（不含时间和标签）最多多少字符。
    static let maxTextChars = 1_000
    /// 标签最多多少字符。
    static let maxTagChars = 24

    // MARK: - 行格式

    /// `2026-12-21 19:21:03.123+08:00`。不用 DateFormatter：后台队列、音频线程都可能来，
    /// 而且要逐位可测。
    static func stamp(_ date: Date, timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        // 毫秒按「向下取整」算，跟 `HH:mm:ss.SSS` 的 DateFormatter 一致（不能四舍五入进位到下一秒）。
        let msTotal = (date.timeIntervalSince1970 * 1000).rounded(.down)
        let ms = Int(msTotal.truncatingRemainder(dividingBy: 1000) + 1000) % 1000
        let whole = Date(timeIntervalSince1970: (msTotal - Double(ms)) / 1000)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: whole)
        let off = timeZone.secondsFromGMT(for: date)
        let sign = off < 0 ? "-" : "+"
        let a = abs(off)
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d.%03d%@%02d:%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0, ms,
                      sign, a / 3600, (a % 3600) / 60)
    }

    /// 标签只留 `[A-Za-z0-9._-]`，别的换成 `_`，截到 `maxTagChars`。空 ⇒ `-`。
    static func cleanTag(_ tag: String) -> String {
        let ok = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let s = String(tag.prefix(maxTagChars).map { ok.contains($0) ? $0 : "_" })
        return s.isEmpty ? "-" : s
    }

    /// 换行 / 回车 / 制表符压成可见符号：一条事件永远一行。
    static func oneLine(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for ch in text {
            switch ch {
            case "\r\n", "\n", "\r": out += "⏎"
            case "\t": out += " "
            default: out.append(ch)
            }
        }
        return out
    }

    /// 超过 `max` 个字符截断，尾巴写「…(+N 字)」。
    static func truncate(_ text: String, max: Int) -> String {
        guard max > 0 else { return "" }
        let n = text.count
        guard n > max else { return text }
        return String(text.prefix(max)) + "…(+\(n - max) 字)"
    }

    nonisolated(unsafe) private static let jwt = try! NSRegularExpression(
        pattern: "eyJ[A-Za-z0-9_-]{5,}\\.[A-Za-z0-9_-]{5,}\\.[A-Za-z0-9_-]*")
    nonisolated(unsafe) private static let kv = try! NSRegularExpression(
        pattern: "((?:access_token|token|api_key|apikey|api_secret|secret|password|passwd|signature|sig|key)[\"']?\\s*[=:]\\s*)[\"']?[^&\\s\"',;}]+",
        options: [.caseInsensitive])
    nonisolated(unsafe) private static let bearer = try! NSRegularExpression(
        pattern: "(Bearer\\s+)[A-Za-z0-9._~+/=-]+", options: [.caseInsensitive])

    /// 抹掉看着像凭据的东西。宁可错抹（日志里少几个字），不可漏抹。
    static func redact(_ text: String) -> String {
        var s = text
        for (re, tpl) in [(jwt, "<jwt>"), (bearer, "$1<redacted>"), (kv, "$1<redacted>")] {
            let r = NSRange(s.startIndex..., in: s)
            s = re.stringByReplacingMatches(in: s, options: [], range: r, withTemplate: tpl)
        }
        return s
    }

    /// 完整的一行（带结尾换行）。顺序：先抹凭据再截断 —— 反过来的话，截断可能把 token 劈成
    /// 两半，后半截就不再长得像 token 了。
    static func line(date: Date, timeZone: TimeZone, tag: String, text: String) -> String {
        let body = truncate(oneLine(redact(text)), max: maxTextChars)
        return "\(stamp(date, timeZone: timeZone)) [\(cleanTag(tag))] \(body)\n"
    }

    /// 发出去 / 收到的一条消息在日志里只写这些：id、长度、类型。**从不写正文。**
    static func messageMeta(id: String, text: String?, kind: String) -> String {
        "id=\(id) len=\(text?.count ?? 0) kind=\(kind)"
    }

    // MARK: - 滚动

    /// 这一批要写进去之前，当前文件要不要先换新的。
    ///
    /// 空文件永远不换（否则一条超过上限的行会一直开新文件、每个文件里只有零行）。
    static func shouldRoll(currentBytes: Int, incomingBytes: Int, maxFileBytes: Int = maxFileBytes) -> Bool {
        currentBytes > 0 && currentBytes + incomingBytes > maxFileBytes
    }

    /// 新文件叫什么：`diag-20261221-112103-123.log`，**UTC**。用 UTC 是为了按文件名排序 ＝ 按时间排序，
    /// 出差换时区、夏令时都不会把顺序搅乱。`seq` 防同一毫秒撞名。
    static func fileName(for date: Date, seq: Int = 0) -> String {
        let s = stamp(date, timeZone: TimeZone(identifier: "UTC")!)
        // "2026-12-21 11:21:03.123+00:00" → "20261221-112103-123"
        let d = s.prefix(23).replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        return filePrefix + d + (seq > 0 ? "-\(seq)" : "") + fileSuffix
    }

    /// 目录里哪些是我们的日志文件（导出、清理只碰这些）。
    static func isLogFile(_ name: String) -> Bool {
        name.hasPrefix(filePrefix) && name.hasSuffix(fileSuffix) && name.count > filePrefix.count + fileSuffix.count
    }

    /// 从旧到新排好。文件名就是 UTC 时间，字典序即时间序；同一毫秒的 `-1` `-2` 排在不带序号的后面。
    static func sortedOldestFirst(_ names: [String]) -> [String] {
        names.filter(isLogFile).sorted { a, b in
            let ka = sortKey(a), kb = sortKey(b)
            return ka.0 != kb.0 ? ka.0 < kb.0 : ka.1 < kb.1
        }
    }

    private static func sortKey(_ name: String) -> (String, Int) {
        let core = String(name.dropFirst(filePrefix.count).dropLast(fileSuffix.count))
        // core = "20261221-112103-123" 或 "20261221-112103-123-2"
        let parts = core.split(separator: "-")
        if parts.count >= 4, let n = Int(parts[3]) { return (parts.prefix(3).joined(separator: "-"), n) }
        return (core, 0)
    }

    /// 该删哪些（从最旧的删起）。**最新那个永远不删** —— 它就是正在写的。
    static func prune(files: [(name: String, bytes: Int)],
                      maxFiles: Int = maxFiles, maxTotalBytes: Int = maxTotalBytes) -> [String] {
        let order = sortedOldestFirst(files.map(\.name))
        let size = Dictionary(files.map { ($0.name, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        var keep = order
        var total = keep.reduce(0) { $0 + (size[$1] ?? 0) }
        var drop: [String] = []
        while keep.count > 1, keep.count > maxFiles || total > maxTotalBytes {   // `> 1` 兜住 maxFiles ≤ 0
            let old = keep.removeFirst()
            total -= size[old] ?? 0
            drop.append(old)
        }
        return drop
    }

    // MARK: - 导出

    /// 文件名里能放的字符：字母数字和 `-_`，别的（空格、撇号、中文）换成 `-`，连续的压成一个，截 32。
    static func fileComponent(_ s: String) -> String {
        var out = ""
        for ch in s {
            let ok = ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-")
            if ok { out.append(ch) } else if !out.hasSuffix("-") { out.append("-") }
        }
        while out.hasPrefix("-") { out.removeFirst() }
        while out.hasSuffix("-") { out.removeLast() }
        let t = String(out.prefix(32))
        return t.isEmpty ? "device" : t
    }

    /// 导出文件名：`CloseCrab-diag-iPhone-20261221-192103.log`（本地时间，给人看的）。
    static func exportFileName(device: String, date: Date, timeZone: TimeZone) -> String {
        let s = stamp(date, timeZone: timeZone)   // "2026-12-21 19:21:03.123+08:00"
        let d = s.prefix(19).replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "-")
        return "CloseCrab-diag-\(fileComponent(device))-\(d).log"
    }

    /// 最后 n 行（不含末尾空行）。n ≤ 0 ⇒ 空。
    static func tail(_ text: String, lines n: Int) -> String {
        guard n > 0 else { return "" }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        return lines.suffix(n).joined(separator: "\n")
    }
}
