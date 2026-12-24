import Foundation

// 独立运行：cat VoiceAgent/CloseCrab/CCDiagLogRules.swift VoiceAgent/CloseCrab/CCDiagUploadRules.swift Tests/CCDiagUploadTests.swift | xcrun swift -

private var passed = 0
private var failed = 0

private func check(_ cond: Bool, _ msg: String, line: Int = #line) {
    if cond {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL [L\(line)]: \(msg)\n", stderr)
    }
}

// 1. parseRequestMinutes：正常、默认、边界钳位、异常 JSON
do {
    check(CCDiagUploadRules.parseRequestMinutes("{\"minutes\":45}") == 45, "正常分钟数 45")
    check(CCDiagUploadRules.parseRequestMinutes("{\"minutes\":\"15\"}") == 15, "字符串分钟数 15")
    check(CCDiagUploadRules.parseRequestMinutes("{\"minutes\":0}") == 1, "下限钳位到 1")
    check(CCDiagUploadRules.parseRequestMinutes("{\"minutes\":9999}") == 1440, "上限钳位到 1440")
    check(CCDiagUploadRules.parseRequestMinutes("{}") == 30, "缺省回默认 30")
    check(CCDiagUploadRules.parseRequestMinutes("not-json") == 30, "坏 JSON 回默认 30")
}

// 2. encodeReply：ok+bytes / error 格式校验
do {
    let okStr = CCDiagUploadRules.encodeReply(ok: true, bytes: 12345)
    let okObj = (try? JSONSerialization.jsonObject(with: Data(okStr.utf8))) as? [String: Any]
    check(okObj?["ok"] as? Bool == true && okObj?["bytes"] as? Int == 12345, "成功回包格式错误：\(okStr)")

    let errStr = CCDiagUploadRules.encodeReply(ok: false, error: "no_logs")
    let errObj = (try? JSONSerialization.jsonObject(with: Data(errStr.utf8))) as? [String: Any]
    check(errObj?["ok"] as? Bool == false && errObj?["error"] as? String == "no_logs", "失败回包格式错误：\(errStr)")
}

// 3. parseLineTimestamp：与 CCDiagLogRules.stamp 精确互逆（正/负/零时区）
do {
    let ref = Date(timeIntervalSince1970: 1_798_111_203.456) // 2026-12-24 19:20:03.456+08:00
    for tzId in ["Asia/Hong_Kong", "UTC", "America/Los_Angeles"] {
        let tz = TimeZone(identifier: tzId)!
        let line = CCDiagLogRules.line(date: ref, timeZone: tz, tag: "CCDiagUpload", text: "hello")
        let parsed = CCDiagUploadRules.parseLineTimestamp(line[...])
        check(parsed != nil, "应能解析时区 \(tzId) 的行：\(line)")
        if let p = parsed {
            check(abs(p.timeIntervalSince1970 - ref.timeIntervalSince1970) < 0.002,
                  "解析时间戳偏差过大（\(tzId)）：\(p.timeIntervalSince1970) vs \(ref.timeIntervalSince1970)")
        }
    }
    check(CCDiagUploadRules.parseLineTimestamp("not a timestamp line"[...]) == nil, "非时间戳行应返回 nil")
}

// 4. capTail：不超限原样返回；超限取尾部并对齐到换行后，不截断半行
do {
    let small = Data("line1\nline2\n".utf8)
    check(CCDiagUploadRules.capTail(small, maxBytes: 100) == small, "未超限应原样返回")

    let big = Data("aaaaaaaaaa\nbbbbbbbbbb\ncccccccccc\n".utf8) // 33 bytes
    let capped = CCDiagUploadRules.capTail(big, maxBytes: 20)
    let text = String(data: capped, encoding: .utf8) ?? ""
    check(capped.count <= 20, "截尾后字节数必须 <= maxBytes，实际 \(capped.count)")
    check(text == "cccccccccc\n", "截尾应保留完整最新行，实际 \(text.debugDescription)")
}

// 5. collectRecent + collectIncremental：多文件按时间过滤、跨滚动文件增量收集、30 MiB 截尾
do {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cc-diag-upload-test-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let tz = TimeZone(identifier: "Asia/Hong_Kong")!
    let now = Date(timeIntervalSince1970: 1_798_112_000.0)
    let f1 = tmp.appendingPathComponent("diag-20261224-100000-000.log")
    let f2 = tmp.appendingPathComponent("diag-20261224-110000-000.log")

    let oldLine = CCDiagLogRules.line(date: now.addingTimeInterval(-3600), timeZone: tz, tag: "app", text: "old-60m")
    let recent1 = CCDiagLogRules.line(date: now.addingTimeInterval(-600), timeZone: tz, tag: "app", text: "recent-10m")
    let recent2 = CCDiagLogRules.line(date: now.addingTimeInterval(-60), timeZone: tz, tag: "CCHeadGesture", text: "recent-1m")
    try! Data((oldLine + recent1).utf8).write(to: f1)
    try! Data(recent2.utf8).write(to: f2)

    // 查最近 30 分钟：应排除 old-60m，合并 f1 的 recent-10m 与 f2 的 recent-1m
    let got30 = CCDiagUploadRules.collectRecent(files: [f1, f2], minutes: 30, now: now)
    let str30 = String(data: got30, encoding: .utf8) ?? ""
    check(!str30.contains("old-60m"), "30 分钟窗口不应包含 60 分钟前的行")
    check(str30.contains("recent-10m") && str30.contains("recent-1m"), "应跨文件合并最近 30 分钟日志，实际：\(str30)")

    // 查最近 1 分钟：时间早于 1m 的应为空
    let emptyData = CCDiagUploadRules.collectRecent(files: [f1, f2], minutes: 1, now: now.addingTimeInterval(120))
    check(emptyData.isEmpty, "窗口内无日志应返回空 Data")

    // 定时增量：首次拿最近 30 分钟并推水位到 f2 末尾
    let inc1 = CCDiagUploadRules.collectIncremental(files: [f1, f2], watermark: nil, fallbackMinutes: 30, now: now)
    check(inc1.data == got30, "首次增量应返回最近 30 分钟日志")
    check(inc1.nextWatermark?.fileName == f2.lastPathComponent && inc1.nextWatermark?.byteOffset == recent2.utf8.count,
          "首次增量水位应指向 f2 末尾，实际 \(String(describing: inc1.nextWatermark))")

    // 无新日志时再查增量：返回空 Data
    let incEmpty = CCDiagUploadRules.collectIncremental(files: [f1, f2], watermark: inc1.nextWatermark, now: now)
    check(incEmpty.data.isEmpty, "无新增日志时增量应为空")

    // 往 f2 追加一行并滚动出 f3：增量只取新增两行，不重复传旧内容
    let extra1 = CCDiagLogRules.line(date: now.addingTimeInterval(10), timeZone: tz, tag: "app", text: "delta-f2")
    let f3 = tmp.appendingPathComponent("diag-20261224-113000-000.log")
    let extra2 = CCDiagLogRules.line(date: now.addingTimeInterval(20), timeZone: tz, tag: "app", text: "delta-f3")
    try! Data((recent2 + extra1).utf8).write(to: f2)
    try! Data(extra2.utf8).write(to: f3)

    let inc2 = CCDiagUploadRules.collectIncremental(files: [f1, f2, f3], watermark: inc1.nextWatermark, now: now.addingTimeInterval(30))
    let strInc2 = String(data: inc2.data, encoding: .utf8) ?? ""
    check(!strInc2.contains("recent-1m"), "增量不应重复包含已上传旧行")
    check(strInc2.contains("delta-f2") && strInc2.contains("delta-f3"), "增量应跨文件包含新增两行，实际：\(strInc2)")
    check(inc2.nextWatermark?.fileName == f3.lastPathComponent && inc2.nextWatermark?.byteOffset == extra2.utf8.count,
          "新水位应指向 f3 末尾")
}

// 6. 定时上传触发资格（前台 / 持麦后台 / 普通后台）
do {
    check(CCDiagUploadRules.shouldRunPeriodicUpload(inBackground: false, holdingMicInBackground: false), "前台应允许定时上传")
    check(CCDiagUploadRules.shouldRunPeriodicUpload(inBackground: true, holdingMicInBackground: true), "持麦后台应允许定时上传")
    check(!CCDiagUploadRules.shouldRunPeriodicUpload(inBackground: true, holdingMicInBackground: false), "普通后台不持麦不应定时上传")
}

print("CCDiagUploadTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
