import Foundation

/// 诊断日志落盘（Chris 12-21 19:21，来龙去脉见 `CCDiagLogRules`）。只依赖 Foundation，离线测过。
///
/// ## 用法
///
///     CCDiagLog.shared.write("reconnect", "hulk 探活 → 通 用时 120ms")   // 只落盘
///     CCDiagLog.log("CCReconnect", "hulk 强制重进（…）")                  // 落盘 ＋ 照旧 print
///
/// 任何线程都能调（音频会话观察者在音频线程上、`NWPathMonitor` 在自己的队列上）。
///
/// ## 不卡主线程、不卡音频线程
///
/// `write` 只做两件事：取当前时间、把一个块丢进**后台串行队列**。格式化、抹凭据、写文件全在队列上。
/// 队列上先攒在内存里，攒够 32 KB 或者过 2 秒就一次写下去（批量 flush）；App 进后台 / 被杀前
/// 由 `CCDiagBoot` 调 `flush()` 同步落盘。
///
/// ## 文件
///
/// `<Application Support>/diag/diag-<UTC 时间>.log`，单文件 1.5 MB 换新、最多 6 个、总量封顶 10 MB
/// （数字在 `CCDiagLogRules`）。iOS 上用 devicectl 拉、Mac 上的路径见 `Tests/README.md`「诊断日志」一节。
///
/// ## 写盘失败
///
/// 不抛、不 print（print 在这里会变成日志写日志）；内存里最多攒 1 MB，再多就丢最旧的，
/// 丢了多少记在 `dropped`，下一次写成功时补一行说明。
nonisolated final class CCDiagLog: @unchecked Sendable {
    static let shared = CCDiagLog(directory: CCDiagLog.defaultDirectory())

    /// `<Application Support>/diag`。拿不到就 nil（那就只 print、不落盘）。
    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(CCDiagLogRules.dirName, isDirectory: true)
    }

    /// 落盘 ＋ 照旧 print `[tag] text`。替换原来的 `print("[tag] …")` 用 —— 行为不变，多一份落盘。
    static func log(_ tag: String, _ text: String) {
        print("[\(tag)] \(text)")
        shared.write(tag, text)
    }

    let directory: URL?
    private let timeZone: TimeZone
    private let maxFileBytes: Int
    private let maxFiles: Int
    private let maxTotalBytes: Int
    private let flushDelay: TimeInterval
    private let autoFlushBytes: Int
    private let maxPendingBytes = 1_000_000

    private let queue = DispatchQueue(label: "cc.diaglog", qos: .utility)
    // ⬇︎ 下面这些只在 `queue` 上碰。
    private var pending: [String] = []
    private var pendingBytes = 0
    private var flushScheduled = false
    private var current: URL?
    private var currentBytes = 0
    private var handle: FileHandle?
    private var dropped = 0

    init(directory: URL?, timeZone: TimeZone = .current,
         maxFileBytes: Int = CCDiagLogRules.maxFileBytes,
         maxFiles: Int = CCDiagLogRules.maxFiles,
         maxTotalBytes: Int = CCDiagLogRules.maxTotalBytes,
         flushDelay: TimeInterval = 2, autoFlushBytes: Int = 32_768) {
        self.directory = directory
        self.timeZone = timeZone
        self.maxFileBytes = maxFileBytes
        self.maxFiles = maxFiles
        self.maxTotalBytes = maxTotalBytes
        self.flushDelay = flushDelay
        self.autoFlushBytes = autoFlushBytes
    }

    // MARK: - 写

    /// 记一条。时间取调用这一刻（不是落盘那一刻）。
    func write(_ tag: String, _ text: String) {
        let now = Date()
        queue.async { [self] in
            let line = CCDiagLogRules.line(date: now, timeZone: timeZone, tag: tag, text: text)
            pending.append(line)
            pendingBytes += line.utf8.count
            while pendingBytes > maxPendingBytes, pending.count > 1 {
                pendingBytes -= pending.removeFirst().utf8.count
                dropped += 1
            }
            if pendingBytes >= autoFlushBytes {
                flushOnQueue()
            } else if !flushScheduled {
                flushScheduled = true
                queue.asyncAfter(deadline: .now() + flushDelay) { [self] in
                    flushScheduled = false
                    flushOnQueue()
                }
            }
        }
    }

    /// 同步落盘（App 进后台、被杀前、导出前）。**别在音频线程上调。**
    func flush() {
        queue.sync { flushOnQueue() }
    }

    /// 关掉当前文件句柄（测试用；App 里不需要）。
    func close() {
        queue.sync {
            flushOnQueue()
            try? handle?.close()
            handle = nil
            current = nil
            currentBytes = 0
        }
    }

    private func flushOnQueue() {
        guard !pending.isEmpty, let dir = directory else { return }
        if dropped > 0 {
            let note = CCDiagLogRules.line(date: Date(), timeZone: timeZone, tag: "diaglog",
                                           text: "⚠️ 之前写盘失败，丢了 \(dropped) 行")
            pending.insert(note, at: 0)
            dropped = 0
        }
        var chunk = Data()
        var ok = true
        for line in pending {
            let data = Data(line.utf8)
            if current == nil || CCDiagLogRules.shouldRoll(currentBytes: currentBytes + chunk.count,
                                                           incomingBytes: data.count, maxFileBytes: maxFileBytes) {
                if !chunk.isEmpty {
                    ok = append(chunk) && ok
                    chunk.removeAll(keepingCapacity: true)
                }
                guard openFile(in: dir, forceNew: current != nil) else { ok = false; break }
            }
            chunk.append(data)
        }
        if ok, !chunk.isEmpty { ok = append(chunk) }
        if ok {
            pending.removeAll(keepingCapacity: true)
            pendingBytes = 0
        }
    }

    /// 打开要写的文件。`forceNew == false`（刚启动）时续写最新那个没写满的，免得每次启动一个新文件。
    private func openFile(in dir: URL, forceNew: Bool) -> Bool {
        let fm = FileManager.default
        try? handle?.close()
        handle = nil
        current = nil
        currentBytes = 0
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return false
        }
        var target: URL?
        var size = 0
        if !forceNew, let last = CCDiagLogRules.sortedOldestFirst(names(in: dir)).last {
            let u = dir.appendingPathComponent(last)
            let s = fileSize(u)
            if s < maxFileBytes { target = u; size = s }
        }
        if target == nil {
            let now = Date()
            var seq = 0
            var u = dir.appendingPathComponent(CCDiagLogRules.fileName(for: now, seq: seq))
            while fm.fileExists(atPath: u.path) {
                seq += 1
                u = dir.appendingPathComponent(CCDiagLogRules.fileName(for: now, seq: seq))
            }
            guard fm.createFile(atPath: u.path, contents: nil) else { return false }
            target = u
            size = 0
        }
        guard let t = target, let h = try? FileHandle(forWritingTo: t) else { return false }
        _ = try? h.seekToEnd()
        handle = h
        current = t
        currentBytes = size
        pruneOnQueue(dir)
        return true
    }

    private func append(_ data: Data) -> Bool {
        guard let h = handle else { return false }
        do {
            try h.write(contentsOf: data)
            currentBytes += data.count
            return true
        } catch {
            return false
        }
    }

    private func pruneOnQueue(_ dir: URL) {
        let files = names(in: dir).map { (name: $0, bytes: fileSize(dir.appendingPathComponent($0))) }
        for name in CCDiagLogRules.prune(files: files, maxFiles: maxFiles, maxTotalBytes: maxTotalBytes)
            where dir.appendingPathComponent(name) != current {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private func names(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter(CCDiagLogRules.isLogFile)
    }

    private func fileSize(_ u: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    // MARK: - 读（导出 / 拷贝）

    /// 目前在盘上的日志文件，从旧到新。会先落盘。
    func files() -> [URL] {
        queue.sync {
            flushOnQueue()
            guard let dir = directory else { return [] }
            return CCDiagLogRules.sortedOldestFirst(names(in: dir)).map { dir.appendingPathComponent($0) }
        }
    }

    /// 把所有文件从旧到新拼成一个，放在 `into` 目录（默认临时目录下的 `diag-export/`）。
    /// 开头写一段 `header`（设备、版本……）。失败 nil。**别在主线程上调**（几 MB 的拷贝）。
    func exportMerged(device: String, header: String, into: URL? = nil) -> URL? {
        let srcs = files()
        let fm = FileManager.default
        let outDir = into ?? fm.temporaryDirectory.appendingPathComponent("diag-export", isDirectory: true)
        // 上一次导出的留着没用，清掉（分享面板关掉之后系统不会替我们删）。
        try? fm.removeItem(at: outDir)
        do { try fm.createDirectory(at: outDir, withIntermediateDirectories: true) } catch { return nil }
        let out = outDir.appendingPathComponent(
            CCDiagLogRules.exportFileName(device: device, date: Date(), timeZone: timeZone))
        guard fm.createFile(atPath: out.path, contents: Data(header.utf8)),
              let h = try? FileHandle(forWritingTo: out) else { return nil }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        for u in srcs {
            guard let d = try? Data(contentsOf: u) else { continue }
            try? h.write(contentsOf: Data("===== \(u.lastPathComponent) =====\n".utf8))
            try? h.write(contentsOf: d)
        }
        return out
    }

    /// 最近 n 行（跨文件往回凑）。会先落盘。
    func tail(_ n: Int) -> String {
        guard n > 0 else { return "" }
        var collected: [Substring] = []
        for u in files().reversed() {
            guard let s = try? String(contentsOf: u, encoding: .utf8) else { continue }
            var lines = s.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.last == "" { lines.removeLast() }
            collected = lines + collected
            if collected.count >= n { break }
        }
        return CCDiagLogRules.tail(collected.joined(separator: "\n"), lines: n)
    }
}
