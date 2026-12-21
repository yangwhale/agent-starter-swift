// 诊断日志落盘（Chris 12-21 19:21）的测试：纯规则（行格式、抹凭据、截断、滚动、清理、导出文件名）
// ＋ 写盘器本身（批量 flush、按大小换文件、只留最近几个、续写、导出合并、tail、多线程并发写）。
//
// 写盘器也只依赖 Foundation，所以在 Linux docker 里直接往临时目录真写文件。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCDiagLogRules.swift VoiceAgent/CloseCrab/CCDiagLog.swift /tmp/swtest/
//   cp Tests/CCDiagLogTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCDiagLogRules.swift CCDiagLog.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0

func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")")
    }
}

typealias R = CCDiagLogRules
let hkt = TimeZone(identifier: "Asia/Hong_Kong")!
let utc = TimeZone(identifier: "UTC")!
let ny = TimeZone(identifier: "America/New_York")!
// 2026-12-21 11:21:03.123 UTC = 19:21:03.123 HKT
let t0 = Date(timeIntervalSince1970: 1_797_852_063.123_4)

// MARK: - 时间戳

do {
    let s = R.stamp(t0, timeZone: hkt)
    check("⭐ HKT 带毫秒带偏移", s == "2026-12-21 19:21:03.123+08:00", s)
    check("UTC 偏移写 +00:00", R.stamp(t0, timeZone: utc) == "2026-12-21 11:21:03.123+00:00", R.stamp(t0, timeZone: utc))
    check("西半球负偏移（纽约冬令时 -05:00）",
          R.stamp(t0, timeZone: ny) == "2026-12-21 06:21:03.123-05:00", R.stamp(t0, timeZone: ny))
    let nepal = TimeZone(identifier: "Asia/Kathmandu")!
    check("半点 / 45 分偏移（加德满都 +05:45）", R.stamp(t0, timeZone: nepal).hasSuffix("+05:45"), R.stamp(t0, timeZone: nepal))
    // .9995 秒：向下取整是 .999，不能进位到下一秒
    let edge = Date(timeIntervalSince1970: 1_797_852_063.999_7)
    check("毫秒向下取整，不进位到下一秒", R.stamp(edge, timeZone: hkt) == "2026-12-21 19:21:03.999+08:00", R.stamp(edge, timeZone: hkt))
    let whole = Date(timeIntervalSince1970: 1_797_852_063)
    check("整秒写 .000", R.stamp(whole, timeZone: hkt) == "2026-12-21 19:21:03.000+08:00", R.stamp(whole, timeZone: hkt))
    check("跨日：HKT 07:59 = UTC 前一天 23:59",
          R.stamp(Date(timeIntervalSince1970: 1_797_811_140), timeZone: hkt).hasPrefix("2026-12-21 07:59:00")
              && R.stamp(Date(timeIntervalSince1970: 1_797_811_140), timeZone: utc).hasPrefix("2026-12-20 23:59:00"))
    // 毫秒单调：连续 1000 个毫秒，戳严格递增（字典序）
    var prev = ""
    var mono = true
    for i in 0 ..< 1000 {
        let s = R.stamp(Date(timeIntervalSince1970: 1_797_852_063 + Double(i) / 1000 + 0.000_1), timeZone: hkt)
        if s <= prev { mono = false }
        prev = s
    }
    check("连续 1000 毫秒，时间戳严格递增", mono)
}

// MARK: - 行格式

do {
    let l = R.line(date: t0, timeZone: hkt, tag: "reconnect", text: "hulk 探活 → 通")
    check("⭐ 一行 = 时间 [标签] 内容 + 换行", l == "2026-12-21 19:21:03.123+08:00 [reconnect] hulk 探活 → 通\n", l)
    let ml = R.line(date: t0, timeZone: hkt, tag: "x", text: "a\nb\r\nc\rd\te")
    check("⭐ 内容里的换行全压掉：一条事件永远一行", ml.filter { $0 == "\n" }.count == 1 && ml.hasSuffix("\n"), ml)
    check("换行变 ⏎、制表变空格", ml.hasSuffix("a⏎b⏎c⏎d e\n"), ml)
    check("标签里的怪字符换成 _", R.cleanTag("CC Re/conn]") == "CC_Re_conn_")
    check("标签截到上限", R.cleanTag(String(repeating: "a", count: 100)).count == R.maxTagChars)
    check("空标签写 -", R.cleanTag("") == "-")
    check("标签里的 ] 不会提前闭合方括号",
          R.line(date: t0, timeZone: hkt, tag: "a]b", text: "x").contains("[a_b] x"))
    let long = String(repeating: "字", count: 5000)
    let ll = R.line(date: t0, timeZone: hkt, tag: "t", text: long)
    check("⭐ 超长截断，尾巴写丢了多少字", ll.contains("…(+\(5000 - R.maxTextChars) 字)"), String(ll.suffix(30)))
    check("截断后正文正好 maxTextChars 个字", ll.filter { $0 == "字" }.count == R.maxTextChars + 1) // +1 是「字)」里那个
    check("不超长不截", R.truncate("abc", max: 3) == "abc")
    check("超一个字就截", R.truncate("abcd", max: 3) == "abc…(+1 字)")
    check("max 0 ⇒ 空", R.truncate("abc", max: 0) == "")
    check("截断按字符不按字节（不劈坏中文 / emoji）", R.truncate("🦀🦀🦀", max: 2) == "🦀🦀…(+1 字)")
}

// MARK: - 抹凭据

do {
    let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJjaHJpcyIsInZpZGVvIjp7fX0.abcDEF123_-xyz"
    let r1 = R.redact("连接失败 wss://live.example.com/rtc?access_token=\(jwt)&auto_subscribe=1")
    check("⭐ URL 里的 access_token 抹掉", !r1.contains("eyJhbG") && r1.contains("auto_subscribe=1"), r1)
    check("裸 JWT 抹掉", R.redact("token \(jwt) end") == "token <jwt> end", R.redact("token \(jwt) end"))
    check("token= 抹掉", R.redact("a token=abc123 b") == "a token=<redacted> b", R.redact("a token=abc123 b"))
    check("api_key: 抹掉（冒号分隔、大小写不敏感）", R.redact("API_KEY: sk-12345") == "API_KEY: <redacted>", R.redact("API_KEY: sk-12345"))
    check("Bearer 抹掉", R.redact("Authorization: Bearer abc.def-ghi") == "Authorization: Bearer <redacted>",
          R.redact("Authorization: Bearer abc.def-ghi"))
    check("secret=\"…\" 带引号也抹", !R.redact("{\"secret\": \"s3cr3t\"}").contains("s3cr3t"), R.redact("{\"secret\": \"s3cr3t\"}"))
    check("普通文字不动", R.redact("hulk 探活 → 不通（RpcError 1502）用时 5003ms") == "hulk 探活 → 不通（RpcError 1502）用时 5003ms")
    check("tokens=5 这种不是凭据（不误伤）", R.redact("tokens=5") == "tokens=5")
    // 先抹后截：token 正好跨在截断线上也不能漏半截
    let pad = String(repeating: "x", count: R.maxTextChars - 10)
    let l = R.line(date: t0, timeZone: hkt, tag: "t", text: pad + " token=SECRETSECRETSECRET")
    check("⭐ 先抹再截：截断线劈在 token 中间也不漏", !l.contains("SECRET"), String(l.suffix(60)))
    // JWT 跨在截断线上：先截的话只剩「头段 + 半截第二段」，不再长得像 JWT，就漏出去了
    let pad2 = String(repeating: "x", count: R.maxTextChars - 30)
    let l2 = R.line(date: t0, timeZone: hkt, tag: "t", text: pad2 + " " + jwt + " 尾巴")
    check("⭐ 先抹再截：JWT 跨在截断线上也不漏半截", !l2.contains("eyJhbG"), String(l2.suffix(60)))
}

// MARK: - 消息只记元数据

do {
    let m = R.messageMeta(id: "cca-123", text: "我的银行卡密码是 123456", kind: "typed")
    check("⭐ 消息只写 id / 长度 / 类型，不写正文", m == "id=cca-123 len=15 kind=typed" && !m.contains("密码"), m)
    check("没有正文 ⇒ len=0", R.messageMeta(id: "x", text: nil, kind: "voice") == "id=x len=0 kind=voice")
}

// MARK: - 滚动判定

do {
    check("没到上限不换", !R.shouldRoll(currentBytes: 100, incomingBytes: 50, maxFileBytes: 200))
    check("正好到上限不换（≤ 上限可以写）", !R.shouldRoll(currentBytes: 150, incomingBytes: 50, maxFileBytes: 200))
    check("超一个字节就换", R.shouldRoll(currentBytes: 151, incomingBytes: 50, maxFileBytes: 200))
    check("⭐ 空文件永远不换（一条超长行不会无限开新文件）", !R.shouldRoll(currentBytes: 0, incomingBytes: 10_000, maxFileBytes: 200))
    check("默认上限在 1–2 MB", R.maxFileBytes >= 1_000_000 && R.maxFileBytes <= 2_000_000)
    check("保留 3–6 个", R.maxFiles >= 3 && R.maxFiles <= 6)
    check("总量封顶约 10 MB，且装得下 maxFiles 个满文件",
          R.maxTotalBytes <= 10_000_000 && R.maxFiles * R.maxFileBytes <= R.maxTotalBytes)
}

// MARK: - 文件名与排序

do {
    let n = R.fileName(for: t0)
    check("⭐ 文件名用 UTC：diag-20261221-112103-123.log", n == "diag-20261221-112103-123.log", n)
    check("同毫秒撞名加序号", R.fileName(for: t0, seq: 2) == "diag-20261221-112103-123-2.log", R.fileName(for: t0, seq: 2))
    check("认得自己的文件", R.isLogFile(n) && R.isLogFile("diag-x.log"))
    check("别的文件不认", !R.isLogFile("diag-.log") && !R.isLogFile("notes.txt") && !R.isLogFile("diag-1.log.tmp")
        && !R.isLogFile("CloseCrab-diag-iPhone.log"))
    let a = R.fileName(for: t0)
    let b = R.fileName(for: t0.addingTimeInterval(0.001))
    let c = R.fileName(for: t0.addingTimeInterval(3600 * 24 * 40))
    let a2 = R.fileName(for: t0, seq: 2)
    let a10 = R.fileName(for: t0, seq: 10)
    let sorted = R.sortedOldestFirst([c, a10, b, "x.txt", a2, a])
    check("⭐ 从旧到新：时间序，同毫秒按序号（10 排在 2 后面，不按字典序）", sorted == [a, a2, a10, b, c], "\(sorted)")
    check("排序时把非日志文件丢掉", !sorted.contains("x.txt"))
}

// MARK: - 清理

do {
    let names = (0 ..< 8).map { R.fileName(for: t0.addingTimeInterval(Double($0) * 60)) }
    let files = names.map { (name: $0, bytes: 1_000) }
    let d1 = R.prune(files: files, maxFiles: 5, maxTotalBytes: 1_000_000)
    check("⭐ 超过个数从最旧的删起", d1 == Array(names.prefix(3)), "\(d1)")
    let d2 = R.prune(files: files.shuffled(), maxFiles: 5, maxTotalBytes: 1_000_000)
    check("输入乱序也删最旧的", d2 == Array(names.prefix(3)), "\(d2)")
    let d3 = R.prune(files: files, maxFiles: 100, maxTotalBytes: 3_500)
    check("⭐ 超过总量也从最旧的删起，删到不超", d3 == Array(names.prefix(5)), "\(d3)")
    let big = [(name: names[0], bytes: 50_000), (name: names[1], bytes: 60_000)]
    let d4 = R.prune(files: big, maxFiles: 5, maxTotalBytes: 10)
    check("⭐ 最新那个永远不删（哪怕它自己就超总量）", d4 == [names[0]], "\(d4)")
    check("只有一个文件 ⇒ 什么都不删", R.prune(files: [(name: names[0], bytes: 99_999)], maxFiles: 1, maxTotalBytes: 1).isEmpty)
    check("maxFiles 0 当 1 用（不把正在写的删掉）", R.prune(files: files, maxFiles: 0, maxTotalBytes: 1_000_000).count == 7)
    check("没超不删", R.prune(files: Array(files.prefix(3)), maxFiles: 5, maxTotalBytes: 1_000_000).isEmpty)
    let withJunk = files + [(name: "readme.txt", bytes: 9_999_999)]
    check("非日志文件不参与、不被删", !R.prune(files: withJunk, maxFiles: 5, maxTotalBytes: 1_000_000).contains("readme.txt"))
}

// MARK: - 导出文件名 / tail

do {
    let e = R.exportFileName(device: "Chris's iPhone 17 Pro", date: t0, timeZone: hkt)
    check("⭐ 导出名带设备和本地时间", e == "CloseCrab-diag-Chris-s-iPhone-17-Pro-20261221-192103.log", e)
    check("设备名全是中文 ⇒ device", R.fileComponent("克里斯的手机") == "device")
    check("设备名截 32", R.fileComponent(String(repeating: "a", count: 80)).count == 32)
    check("没有路径分隔符", !R.exportFileName(device: "a/b\\c", date: t0, timeZone: hkt).dropFirst(1).contains("/"))
    check("tail 取最后 2 行", R.tail("a\nb\nc\n", lines: 2) == "b\nc")
    check("tail 行数不够给全部", R.tail("a\nb", lines: 10) == "a\nb")
    check("tail 0 ⇒ 空", R.tail("a\nb", lines: 0) == "")
    check("tail 不带末尾空行", R.tail("a\n", lines: 5) == "a")
}

// MARK: - 写盘器（真写临时目录）

func tmpDir(_ name: String) -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("ccdiag-\(name)-\(UUID().uuidString)")
    try? FileManager.default.removeItem(at: u)
    return u
}

func logFiles(_ d: URL) -> [String] {
    R.sortedOldestFirst((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? [])
}

func readAll(_ d: URL) -> String {
    logFiles(d).map { (try? String(contentsOf: d.appendingPathComponent($0), encoding: .utf8)) ?? "" }.joined()
}

do {
    let d = tmpDir("basic")
    let log = CCDiagLog(directory: d, timeZone: hkt, flushDelay: 60, autoFlushBytes: 1_000_000)
    log.write("a", "一")
    log.write("b", "二")
    // 自动 flush 设得很远 ⇒ 还没 flush 时盘上什么都没有（证明确实是批量写，不是每行一写）
    Thread.sleep(forTimeInterval: 0.2)
    check("⭐ 批量：没到时间 / 没攒够之前不落盘", logFiles(d).isEmpty || readAll(d).isEmpty)
    log.flush()
    let s = readAll(d)
    check("⭐ flush 之后两行都在、顺序对", s.contains("[a] 一\n") && s.contains("[b] 二\n")
        && s.range(of: "[a] 一")!.lowerBound < s.range(of: "[b] 二")!.lowerBound, s)
    check("目录不存在时自动建", FileManager.default.fileExists(atPath: d.path))
    check("只有一个文件", logFiles(d).count == 1)
    log.close()
}

do {
    let d = tmpDir("timer")
    let log = CCDiagLog(directory: d, timeZone: hkt, flushDelay: 0.1, autoFlushBytes: 1_000_000)
    log.write("t", "定时")
    Thread.sleep(forTimeInterval: 0.6)
    check("⭐ 过了 flushDelay 自己落盘（不靠显式 flush）", readAll(d).contains("[t] 定时"))
    log.close()
}

do {
    let d = tmpDir("autobytes")
    let log = CCDiagLog(directory: d, timeZone: hkt, flushDelay: 60, autoFlushBytes: 500)
    for i in 0 ..< 20 { log.write("t", "第 \(i) 行 " + String(repeating: "x", count: 40)) }
    Thread.sleep(forTimeInterval: 0.3)
    check("⭐ 攒够字节数自己落盘", readAll(d).contains("第 5 行"))
    log.close()
}

do {
    let d = tmpDir("roll")
    let log = CCDiagLog(directory: d, timeZone: hkt, maxFileBytes: 1_000, maxFiles: 3, maxTotalBytes: 1_000_000,
                        flushDelay: 60, autoFlushBytes: 1_000_000)
    for i in 0 ..< 200 {
        log.write("r", String(format: "行%04d ", i) + String(repeating: "y", count: 60))
        if i % 10 == 9 { log.flush() }   // 分批落盘，文件名的毫秒才会不同（也覆盖同毫秒撞名的序号）
    }
    log.flush()
    let fs = logFiles(d)
    check("⭐ 只留最近 maxFiles 个", fs.count == 3, "\(fs)")
    let sizes = fs.map { (try? FileManager.default.attributesOfItem(atPath: d.appendingPathComponent($0).path)[.size] as? NSNumber)?.intValue ?? 0 }
    check("⭐ 每个文件都不超过上限", sizes.allSatisfy { $0 <= 1_000 }, "\(sizes)")
    let s = readAll(d)
    check("⭐ 留下的是最新的（最后一行在）", s.contains("行0199"))
    check("最旧的已经删掉", !s.contains("行0000"))
    // 留下的那几行是连续的：按文件名顺序拼起来，行号严格递增、没有洞
    let nums = s.split(separator: "\n").compactMap { l -> Int? in
        guard let r = l.range(of: "行") else { return nil }
        return Int(l[r.upperBound...].prefix(4))
    }
    check("⭐ 拼起来行号连续递增（换文件不丢行、不乱序）",
          !nums.isEmpty && zip(nums, nums.dropFirst()).allSatisfy { $1 == $0 + 1 } && nums.last == 199, "\(nums.prefix(5))…\(nums.suffix(3))")
    log.close()
}

do {
    let d = tmpDir("total")
    let log = CCDiagLog(directory: d, timeZone: hkt, maxFileBytes: 1_000, maxFiles: 100, maxTotalBytes: 2_500,
                        flushDelay: 60, autoFlushBytes: 1_000_000)
    for i in 0 ..< 300 {
        log.write("r", "\(i) " + String(repeating: "z", count: 60))
        if i % 10 == 9 { log.flush() }
    }
    log.flush()
    let total = logFiles(d).reduce(0) { a, n in
        a + ((try? FileManager.default.attributesOfItem(atPath: d.appendingPathComponent(n).path)[.size] as? NSNumber)?.intValue ?? 0)
    }
    // 封顶在「换新文件那一刻」检查，所以正在写的那个最多再多一个文件的量
    check("⭐ 总量封顶（容差 = 一个文件）", total <= 2_500 + 1_000, "\(total)")
    log.close()
}

do {
    let d = tmpDir("resume")
    let l1 = CCDiagLog(directory: d, timeZone: hkt, flushDelay: 60)
    l1.write("a", "第一次启动")
    l1.close()
    let l2 = CCDiagLog(directory: d, timeZone: hkt, flushDelay: 60)
    l2.write("a", "第二次启动")
    l2.close()
    check("⭐ 重启后续写最新那个没写满的文件（不是每次启动开一个新文件）", logFiles(d).count == 1, "\(logFiles(d))")
    let s = readAll(d)
    check("两次的内容都在", s.contains("第一次启动") && s.contains("第二次启动"))
}

do {
    let d = tmpDir("resume-full")
    let l1 = CCDiagLog(directory: d, timeZone: hkt, maxFileBytes: 100, flushDelay: 60)
    l1.write("a", String(repeating: "满", count: 60))
    l1.close()
    let l2 = CCDiagLog(directory: d, timeZone: hkt, maxFileBytes: 100, flushDelay: 60)
    l2.write("a", "新的")
    l2.close()
    check("上一个已经写满 ⇒ 重启开新文件", logFiles(d).count == 2, "\(logFiles(d))")
}

do {
    let d = tmpDir("export")
    let out = tmpDir("export-out")
    let log = CCDiagLog(directory: d, timeZone: hkt, maxFileBytes: 300, maxFiles: 10, maxTotalBytes: 1_000_000,
                        flushDelay: 60, autoFlushBytes: 1_000_000)
    for i in 0 ..< 30 {
        log.write("e", String(format: "E%02d ", i) + String(repeating: "q", count: 30))
        if i % 3 == 2 { log.flush() }
    }
    // 最后一条不 flush：导出自己要先落盘
    log.write("e", "最后一条还在内存里")
    let url = log.exportMerged(device: "Test Phone", header: "# 头部\n", into: out)
    check("⭐ 导出成功", url != nil)
    let s = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    check("导出文件名带设备", url?.lastPathComponent.hasPrefix("CloseCrab-diag-Test-Phone-") == true, url?.lastPathComponent ?? "nil")
    check("⭐ 导出前先落盘：内存里最后一条也在", s.contains("最后一条还在内存里"))
    check("头部在最前", s.hasPrefix("# 头部\n"))
    let idx = (0 ..< 30).compactMap { s.range(of: String(format: "E%02d ", $0))?.lowerBound }
    check("⭐ 多个文件从旧到新拼接", idx.count == 30 && zip(idx, idx.dropFirst()).allSatisfy { $0 < $1 })
    check("多个源文件（确实跨文件拼了）", logFiles(d).count > 1, "\(logFiles(d).count)")
    check("每个源文件前有分隔行", s.components(separatedBy: "===== diag-").count - 1 == logFiles(d).count)
    Thread.sleep(forTimeInterval: 1.1)   // 导出名精确到秒：隔开一秒，两次导出的文件名才不同（否则覆盖掉看不出清没清）
    let url2 = log.exportMerged(device: "Test Phone", header: "", into: out)
    let left = (try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []
    check("再导出一次：旧的导出文件被清掉，只剩一个", left.count == 1 && left.first == url2?.lastPathComponent, "\(left)")
    check("导出目录不在日志目录里（不会被当日志再导一遍）", !logFiles(d).contains { $0.hasPrefix("CloseCrab") })

    let t = log.tail(5)
    let tl = t.split(separator: "\n")
    check("⭐ tail(5) 正好 5 行、最后一行是最新的", tl.count == 5 && tl.last?.contains("最后一条还在内存里") == true, t)
    let t12 = log.tail(12).split(separator: "\n")
    check("⭐ tail 跨文件往回凑", t12.count == 12 && t12.first?.contains("E19") == true, "\(t12.first ?? "")")
    check("tail(0) 空", log.tail(0).isEmpty)
    log.close()
}

do {
    let d = tmpDir("concurrent")
    let log = CCDiagLog(directory: d, timeZone: hkt, flushDelay: 0.05, autoFlushBytes: 4_096)
    DispatchQueue.concurrentPerform(iterations: 8) { th in
        for i in 0 ..< 250 { log.write("th\(th)", "n=\(i)") }
    }
    log.flush()
    let lines = readAll(d).split(separator: "\n")
    check("⭐ 8 个线程并发写 2000 行：一行不丢", lines.count == 2000, "\(lines.count)")
    check("每行都完整（时间 [标签] 内容）", lines.allSatisfy { $0.contains("+08:00 [th") && $0.contains("] n=") })
    var perThreadOrdered = true
    for th in 0 ..< 8 {
        let ns = lines.filter { $0.contains("[th\(th)]") }.compactMap { Int($0.split(separator: "=").last ?? "") }
        if ns != Array(0 ..< 250) { perThreadOrdered = false }
    }
    check("⭐ 同一线程内的先后顺序保持", perThreadOrdered)
    log.close()
}

do {
    let log = CCDiagLog(directory: nil, timeZone: hkt)
    log.write("x", "没目录")
    log.flush()
    check("没有目录（拿不到 Application Support）不崩、什么都不导", log.files().isEmpty && log.tail(3).isEmpty)
}

do {
    let d = tmpDir("redact-e2e")
    let log = CCDiagLog(directory: d, timeZone: hkt, flushDelay: 60)
    log.write("rooms", "连接失败 wss://x/rtc?access_token=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ4In0.sig123456&x=1")
    log.close()
    check("⭐ 端到端：落到盘上的也是抹过的", !readAll(d).contains("eyJhbG") && readAll(d).contains("<redacted>"), readAll(d))
}

nonisolated func writeFromNonisolated() {
    CCDiagLog.shared.write("ni", "x")
    _ = CCDiagLogRules.line(date: Date(), timeZone: .current, tag: "ni", text: "x")
}
check("能从 nonisolated 上下文调（编译过就算过：音频线程、NWPathMonitor 队列上要调）", { writeFromNonisolated(); return true }())

print(failed == 0 ? "✓ \(passed) 条全过" : "✗ \(failed) 条失败 / \(passed) 条通过")
exit(failed == 0 ? 0 : 1)
