import Foundation

// 运动采集模式纯逻辑离线单测（CCMotionCaptureRules）：
//   (cat VoiceAgent/CloseCrab/CCMotionCaptureRules.swift; echo ""; sed '/^import Foundation$/d' Tests/CCMotionCaptureTests.swift) | xcrun swift -

private var passed = 0
private var failed = 0

private func check(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if cond() {
        passed += 1
    } else {
        failed += 1
        print("FAIL [L\(line)]: \(msg)")
    }
}

// 1. 预设 8 个标签顺序与内容
do {
    check(CCMotionCaptureRules.presetLabels == ["静坐", "坐着点头", "坐着摇头", "站立", "走路", "走路中点头", "椭圆机", "说话聊天"],
          "预设标签应与需求一致，实际 \(CCMotionCaptureRules.presetLabels)")
}

// 2. cc.label RPC 入参解析与回包编码
do {
    check(CCMotionCaptureRules.parseLabelPayload("{\"label\":\"走路\"}") == "走路", "正常 label 解析")
    check(CCMotionCaptureRules.parseLabelPayload("{\"label\":\"  椭圆机 \\n\"}") == "椭圆机", "应裁剪首尾空白")
    check(CCMotionCaptureRules.parseLabelPayload("{\"label\":\"\"}") == nil, "空字符串拒绝")
    check(CCMotionCaptureRules.parseLabelPayload("{}") == nil, "缺 label 拒绝")
    check(CCMotionCaptureRules.parseLabelPayload("bad") == nil, "非法 JSON 拒绝")
    let longLabel = String(repeating: "a", count: 100)
    check(CCMotionCaptureRules.parseLabelPayload("{\"label\":\"\(longLabel)\"}")?.count == 64, "超长标签应截断到 64")

    let okReply = CCMotionCaptureRules.encodeLabelReply(ok: true, label: "走路", capturing: true)
    let okObj = try? JSONSerialization.jsonObject(with: Data(okReply.utf8)) as? [String: Any]
    check(okObj?["ok"] as? Bool == true && okObj?["label"] as? String == "走路" && okObj?["capturing"] as? Bool == true,
          "ok 回包应包含 ok/label/capturing，实际 \(okReply)")

    let errReply = CCMotionCaptureRules.encodeLabelReply(ok: false, capturing: false, error: "capture_not_enabled")
    let errObj = try? JSONSerialization.jsonObject(with: Data(errReply.utf8)) as? [String: Any]
    check(errObj?["ok"] as? Bool == false && errObj?["error"] as? String == "capture_not_enabled",
          "错误回包应包含 ok=false 与 error，实际 \(errReply)")
}

// 3. JSONL 各类型记录均为合法 JSON（可被标准 JSONSerialization 解析）
do {
    let lines: [String] = [
        CCMotionCaptureRules.formatMetaLine(
            ts: 1735046400.123, device: "iPhone-iPhone18,2", sessionID: "20261224-213000", segmentIndex: 1,
            hpAvail: true, phAvail: true, pedAvail: true, hpActAvail: true, phActAvail: true
        ),
        CCMotionCaptureRules.formatHeadphoneLine(
            ts: 1735046400.143, mt: 1234.5678,
            pitch: 0.1234, roll: -0.0567, yaw: 1.2345,
            rotX: 0.5, rotY: -0.2, rotZ: 0.1,
            accX: 0.01, accY: -0.02, accZ: 0.18,
            gravX: 0.0, gravY: 0.0, gravZ: -1.0
        ),
        CCMotionCaptureRules.formatPhoneLine(
            ts: 1735046400.144, mt: 1234.5688,
            accX: 0.05, accY: -0.04, accZ: 0.22,
            gravX: 0.1, gravY: -0.9, gravZ: -0.4
        ),
        CCMotionCaptureRules.formatActivityLine(
            ts: 1735046400.200, source: "phone",
            stationary: false, walking: true, running: false, cycling: false, automotive: false, unknown: false,
            confidence: "high"
        ),
        CCMotionCaptureRules.formatPedometerLine(
            ts: 1735046401.000, steps: 42, cadence: 1.95, pace: 0.85, distance: 31.2
        ),
        CCMotionCaptureRules.formatPedometerLine(
            ts: 1735046402.000, steps: 44, cadence: nil, pace: nil, distance: nil
        ),
        CCMotionCaptureRules.formatLabelLine(
            ts: 1735046402.500, label: "走路中点头", source: "rpc", caller: "jarvis-speaker"
        ),
    ]
    for (idx, ln) in lines.enumerated() {
        check(ln.hasSuffix("\n"), "第 \(idx) 行应以换行结尾")
        let obj = try? JSONSerialization.jsonObject(with: Data(ln.utf8)) as? [String: Any]
        check(obj != nil, "第 \(idx) 行应为合法 JSON：\(ln)")
    }
    let hpObj = try? JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any]
    check(hpObj?["k"] as? String == "hp" && hpObj?["az"] as? Double == 0.18 && hpObj?["gz"] as? Double == -1.0,
          "耳机帧应包含 attitude/rot/acc/grav 字段")
    let lblObj = try? JSONSerialization.jsonObject(with: Data(lines[6].utf8)) as? [String: Any]
    check(lblObj?["k"] as? String == "lbl" && lblObj?["label"] as? String == "走路中点头" && lblObj?["caller"] as? String == "jarvis-speaker",
          "标签帧应包含 label/src/caller")
}

// 4. 文件名必须带 motion- 前缀
do {
    let n1 = CCMotionCaptureRules.uploadFileName(stem: "20261224-213000-s01")
    check(n1 == "motion-20261224-213000-s01.jsonl.gz", "自动加 motion- 前缀，实际 \(n1)")
    let n2 = CCMotionCaptureRules.uploadFileName(stem: "motion-20261224-213000-s01", part: 2)
    check(n2 == "motion-20261224-213000-s01-p02.jsonl.gz", "已有 motion- 前缀不重复拼接，实际 \(n2)")
}

// 5. Gzip 压缩/解压往返验证（标准 RFC 1952 gzip 魔数 1f 8b）
do {
    var sample = ""
    for i in 0 ..< 500 {
        sample += CCMotionCaptureRules.formatHeadphoneLine(
            ts: 1735046400.0 + Double(i) * 0.02, mt: Double(i) * 0.02,
            pitch: sin(Double(i) * 0.1), roll: 0.01, yaw: 0.02,
            rotX: cos(Double(i) * 0.1), rotY: 0, rotZ: 0,
            accX: 0.01, accY: 0.02, accZ: 0.25 * sin(Double(i) * 0.25),
            gravX: 0, gravY: 0, gravZ: -1.0
        )
    }
    let raw = Data(sample.utf8)
    let gz = CCMotionCaptureRules.gzipCompress(raw)
    check(gz != nil, "gzip 压缩应成功")
    if let gz {
        check(gz.count >= 18 && gz[0] == 0x1F && gz[1] == 0x8B, "应包含标准 gzip 魔数 0x1F 0x8B")
        check(gz.count < raw.count / 2, "JSONL 运动数据 gzip 压缩比应 >2x（raw=\(raw.count), gz=\(gz.count)）")
        let back = CCMotionCaptureRules.gzipDecompress(gz)
        check(back == raw, "gzip 解压后应与原数据逐字节一致")
    }

    // 6. 大文件自动分段压缩（每片按换行切分，全部解压拼回与原数据完全一致）
    let segs = CCMotionCaptureRules.makeCompressedSegments(
        rawData: raw,
        baseStem: "motion-test-s01",
        maxRawChunkBytes: 20_000,
        maxCompressedBytes: 100_000
    )
    check(segs.count >= 3, "按 20KB 切分应产生 >=3 个分段，实际 \(segs.count)")
    check(segs.allSatisfy { $0.fileName.hasPrefix("motion-") && $0.fileName.hasSuffix(".jsonl.gz") },
          "每个分段名都应带 motion- 前缀与 .jsonl.gz 后缀")
    var rebuilt = Data()
    for seg in segs {
        guard let part = CCMotionCaptureRules.gzipDecompress(seg.data) else {
            check(false, "分段 \(seg.fileName) 解压失败")
            continue
        }
        check(part.last == 0x0A, "每个分段应严格按换行边界切分")
        rebuilt.append(part)
    }
    check(rebuilt == raw, "所有分段解压拼接后应与原 JSONL 逐字节一致")
}

print("CCMotionCaptureTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
