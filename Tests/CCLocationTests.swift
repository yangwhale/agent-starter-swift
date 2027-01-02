// CCLocationRules 离线单测
// 跑法：python3 tools/run-offline-tests.py CCLocationTests
// deps: CCLocationRules.swift
import Foundation

private var passed = 0
private var failed = 0

private func check(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if cond() {
        passed += 1
    } else {
        failed += 1
        print("FAIL [line \(line)]: \(msg)")
    }
}

// 1. 粗略地名：香港「西贡 桥咀洲」
do {
    let p = CCLocationRules.PlacemarkParts(
        administrativeArea: "香港",
        locality: "香港",
        subLocality: "西贡",
        areasOfInterest: ["桥咀洲"],
        name: "西贡海傍街12号",
        thoroughfare: "西贡海傍街",
        subThoroughfare: "12号"
    )
    let name = CCLocationRules.formatCoarseName(p)
    check(name == "西贡 桥咀洲", "expected '西贡 桥咀洲', got '\(name)'")
}

// 2. 粗略地名：过滤中文门牌号，回退「市 + 区」
do {
    let p = CCLocationRules.PlacemarkParts(
        administrativeArea: "广东省",
        locality: "深圳市",
        subLocality: "南山区",
        name: "海德三道188号",
        thoroughfare: "海德三道",
        subThoroughfare: "188号"
    )
    let name = CCLocationRules.formatCoarseName(p)
    check(name == "深圳市 南山区", "expected '深圳市 南山区', got '\(name)'")
    check(!name.contains("188"), "must not contain door number: '\(name)'")
}

// 3. 粗略地名：过滤英文门牌号
do {
    let p = CCLocationRules.PlacemarkParts(
        administrativeArea: "CA",
        locality: "San Francisco",
        subLocality: "Mission District",
        name: "1234 Valencia St",
        thoroughfare: "Valencia St",
        subThoroughfare: "1234"
    )
    let name = CCLocationRules.formatCoarseName(p)
    check(name == "San Francisco Mission District", "expected 'San Francisco Mission District', got '\(name)'")
    check(!name.contains("1234"), "must not contain street number")
}

// 4. 粗略地名：无 AOI 但有非门牌地标 name
do {
    let p = CCLocationRules.PlacemarkParts(
        administrativeArea: "香港",
        locality: "香港",
        subLocality: "中环",
        name: "国际金融中心"
    )
    let name = CCLocationRules.formatCoarseName(p)
    check(name == "中环 国际金融中心", "expected '中环 国际金融中心', got '\(name)'")
}

// 5. 粗略地名：超 60 字截断
do {
    let longAOI = String(repeating: "桥", count: 80)
    let p = CCLocationRules.PlacemarkParts(subLocality: "西贡", areasOfInterest: [longAOI])
    let name = CCLocationRules.formatCoarseName(p)
    check(name.count <= CCLocationRules.maxNameLength, "name length \(name.count) exceeds 60")
}

// 6. 分享文案格式：5 位小数 + Google Maps URL
do {
    let msg = CCLocationRules.formatShareMessage(name: "西贡 桥咀洲", lat: 22.3612345, lng: 114.2945678)
    let expected = "📍 我在：西贡 桥咀洲（22.36123, 114.29457）\nhttps://www.google.com/maps/search/?api=1&query=22.36123,114.29457"
    check(msg == expected, "unexpected share message:\n\(msg)\nvs\n\(expected)")

    let emptyFallback = CCLocationRules.formatShareMessage(name: "   ", lat: -33.86882, lng: 151.20929)
    check(emptyFallback.hasPrefix("📍 我在：当前位置（-33.86882, 151.20929）\n"), "empty name fallback failed: \(emptyFallback)")
}

// 7. RPC payload 编解码：不含坐标、遵守 60 字上限
do {
    let payload = CCLocationRules.encodePayload(name: "西贡 桥咀洲", tz: "Asia/Hong_Kong")
    check(payload == #"{"name":"西贡 桥咀洲","tz":"Asia\/Hong_Kong"}"# || payload == #"{"name":"西贡 桥咀洲","tz":"Asia/Hong_Kong"}"#,
          "unexpected payload: \(payload)")
    check(!payload.contains("lat") && !payload.contains("lng"), "payload must not contain coordinates")

    let okReply = CCLocationRules.parseReply(#"{"ok":true}"#)
    check(okReply.ok && okReply.error == nil, "expected ok reply")
    let errReply = CCLocationRules.parseReply(#"{"ok":false,"error":"bad_request"}"#)
    check(!errReply.ok && errReply.error == "bad_request", "expected error reply")
    let badJson = CCLocationRules.parseReply("not-json")
    check(!badJson.ok && badJson.error == "invalid_json", "expected invalid_json")
}

// 8. 重试策略：最多重试一次；1400 不重试
do {
    check(CCLocationRules.shouldRetry(attempt: 0, isUnsupportedMethod: false), "attempt 0 should retry once")
    check(!CCLocationRules.shouldRetry(attempt: 1, isUnsupportedMethod: false), "attempt 1 must not retry again")
    check(!CCLocationRules.shouldRetry(attempt: 0, isUnsupportedMethod: true), "unsupported method must not retry")
}

// 9. Haversine 距离校验（赤道/香港纬度约 0.005° ≈ 556m）
do {
    let a = CCLocationRules.Coordinate(lat: 22.3600, lng: 114.2900)
    let b = CCLocationRules.Coordinate(lat: 22.3650, lng: 114.2900)
    let d = CCLocationRules.distanceMeters(a, b)
    check(d > 540 && d < 570, "expected ~556m, got \(d)")
}

// 10. ReportTracker 触发规则全覆盖
do {
    var tracker = CCLocationRules.ReportTracker()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let c0 = CCLocationRules.Coordinate(lat: 22.3600, lng: 114.2900)
    let snap0 = CCLocationRules.Snapshot(coord: c0, name: "西贡 桥咀洲", tz: "Asia/Hong_Kong")

    // 冷启动首次上报
    let d1 = tracker.evaluate(room: "jarvis", snapshot: snap0, now: t0)
    check(d1.shouldReport && d1.reason == .coldStart, "cold start should report: \(d1)")
    tracker.recordReported(room: "jarvis", snapshot: snap0, now: t0)

    // 第二个房间连上：立刻给它报一次
    let dRoom2 = tracker.evaluate(room: "tommy", snapshot: snap0, now: t0.addingTimeInterval(30))
    check(dRoom2.shouldReport && dRoom2.reason == .roomConnected, "new room should report: \(dRoom2)")
    tracker.recordReported(room: "tommy", snapshot: snap0, now: t0.addingTimeInterval(30))

    // 同一房间原地不动 10 分钟 → 不报
    let dSkip1 = tracker.evaluate(room: "jarvis", snapshot: snap0, now: t0.addingTimeInterval(600))
    check(!dSkip1.shouldReport, "stationary 10m should skip")

    // 移动 300m（< 500m）且未满 30 分钟 → 不报
    let c300 = CCLocationRules.Coordinate(lat: 22.3627, lng: 114.2900)
    let snap300 = CCLocationRules.Snapshot(coord: c300, name: "西贡 桥咀洲", tz: "Asia/Hong_Kong")
    let dSkip2 = tracker.evaluate(room: "jarvis", snapshot: snap300, now: t0.addingTimeInterval(600))
    check(!dSkip2.shouldReport, "300m move before 30m should skip")

    // 移动 556m（≥ 500m）→ 立刻报
    let c556 = CCLocationRules.Coordinate(lat: 22.3650, lng: 114.2900)
    let snap556 = CCLocationRules.Snapshot(coord: c556, name: "西贡 码头", tz: "Asia/Hong_Kong")
    let dMoved = tracker.evaluate(room: "jarvis", snapshot: snap556, now: t0.addingTimeInterval(700))
    check(dMoved.shouldReport && dMoved.reason == .moved, "556m move should report: \(dMoved)")
    tracker.recordReported(room: "jarvis", snapshot: snap556, now: t0.addingTimeInterval(700))

    // 过 35 分钟但完全没动（<10m 且地名相同）→ 不报
    let dSkip3 = tracker.evaluate(room: "jarvis", snapshot: snap556, now: t0.addingTimeInterval(700 + 2100))
    check(!dSkip3.shouldReport, "35m stationary must skip")

    // 过 35 分钟且位置有小幅变化（~80m）→ 定期复报
    let c556Plus = CCLocationRules.Coordinate(lat: 22.3657, lng: 114.2900)
    let snapPeriodic = CCLocationRules.Snapshot(coord: c556Plus, name: "西贡 码头", tz: "Asia/Hong_Kong")
    let dPeriodic = tracker.evaluate(room: "jarvis", snapshot: snapPeriodic, now: t0.addingTimeInterval(700 + 2100))
    check(dPeriodic.shouldReport && dPeriodic.reason == .periodic, "35m + 80m move should report periodic: \(dPeriodic)")
    tracker.recordReported(room: "jarvis", snapshot: snapPeriodic, now: t0.addingTimeInterval(700 + 2100))

    // 时区变化（原地、1 秒后）→ 立刻报
    let snapTZ = CCLocationRules.Snapshot(coord: c556Plus, name: "东京 涩谷", tz: "Asia/Tokyo")
    let dTZ = tracker.evaluate(room: "jarvis", snapshot: snapTZ, now: t0.addingTimeInterval(700 + 2101))
    check(dTZ.shouldReport && dTZ.reason == .timezoneChanged, "tz change should report immediately: \(dTZ)")
    tracker.recordReported(room: "jarvis", snapshot: snapTZ, now: t0.addingTimeInterval(700 + 2101))

    // 房间断线重连后 → 重新报一次
    tracker.markRoomDisconnected("jarvis")
    let dReconnect = tracker.evaluate(room: "jarvis", snapshot: snapTZ, now: t0.addingTimeInterval(700 + 2200))
    check(dReconnect.shouldReport && dReconnect.reason == .roomConnected, "reconnected room should report: \(dReconnect)")
}

// 11. Geocode 节流校验
do {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let c0 = CCLocationRules.Coordinate(lat: 22.3600, lng: 114.2900)
    let cNear = CCLocationRules.Coordinate(lat: 22.36005, lng: 114.2900)
    let cFar = CCLocationRules.Coordinate(lat: 22.3660, lng: 114.2900)
    check(CCLocationRules.shouldGeocode(coord: c0, tz: "Asia/Hong_Kong", lastCoord: nil, lastAt: nil, lastTZ: nil, now: t0),
          "first fix should geocode")
    check(!CCLocationRules.shouldGeocode(coord: cNear, tz: "Asia/Hong_Kong", lastCoord: c0, lastAt: t0, lastTZ: "Asia/Hong_Kong", now: t0.addingTimeInterval(60)),
          "tiny jitter should skip geocode")
    check(CCLocationRules.shouldGeocode(coord: cFar, tz: "Asia/Hong_Kong", lastCoord: c0, lastAt: t0, lastTZ: "Asia/Hong_Kong", now: t0.addingTimeInterval(60)),
          ">=500m should geocode")
    check(CCLocationRules.shouldGeocode(coord: cNear, tz: "Asia/Tokyo", lastCoord: c0, lastAt: t0, lastTZ: "Asia/Hong_Kong", now: t0.addingTimeInterval(60)),
          "tz change should geocode")
}

print("CCLocationTests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
