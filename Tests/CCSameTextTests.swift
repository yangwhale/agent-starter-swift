// 「连发同样的 hi」（设计稿 CloseCrab docs/app-chat-pipeline-design.md §6 测试先行表第 4 行、铁律一）。
//
// 要钉住的：同一句话发 N 次就是 N 行，无论从哪台设备发、本机先有几条、补拉怎么来；每一行按 id 认，不按文字认。
//
// **测试先行**：第 1 步写下时，被测的是旧的补拉合并 `CCChatSyncRules.lines(from:local:…)`（G1 `appEchoWindow`
// 「本机 600 秒内有同一句我说的话就跳过」），这几条必然失败——这就是 Chris 看到的「连发同样的 hi 被吞」。
// 第 3–4 步换成 `CCChatStore` 后，只改下面 `visible(…)` 这一个适配函数，断言一条不动，必须全过。
//
// 跑法：
//   mkdir -p /tmp/swtest-same && cp VoiceAgent/CloseCrab/{CCChatSyncRules,CCChatHistory,CCReactionRules,CCChatStore}.swift /tmp/swtest-same/
//   cp Tests/CCSameTextTests.swift /tmp/swtest-same/main.swift
//   docker run --rm -v /tmp/swtest-same:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor *.swift -o t && ./t'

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

typealias R = CCChatSyncRules
typealias Line = CCChatHistory.Line

let t0 = 1_765_000_000.0

/// 服务端影子里的一行「我」打的字。
func shadow(_ id: String, _ text: String, at: Double, seq: Int) -> R.Row {
    R.Row(id: id, ts: at, side: "user", source: "app", text: text, voiceRef: "", seq: seq, cut: false)
}

/// 本机记录里的一行「我」打的字。
func mine(_ id: String, _ text: String, at: Double) -> Line {
    Line(id: id, date: Date(timeIntervalSince1970: at), agent: false, text: text)
}

/// 适配函数：本机记录 ＋ 一页补拉 ⇒ 屏幕上「我」那一侧的行（id 列表）。
/// 第 1 步写下时接的是旧规则 `R.lines(from:local:…)`（4 条失败）；第 3 步起接 `CCChatStore`：
/// 本机记录当成本机发出、已有回执的行，补拉行按 id 合并。
func visible(local: [Line], backfill: [R.Row]) -> [String] {
    let store = CCChatStore()
    for l in local {
        store.sendLocal(id: l.id, text: l.text, now: l.date.timeIntervalSince1970)
    }
    store.apply(backfill.map { r in
        CCServerLine(id: r.id, side: .mine, text: r.text, oseq: r.seq, trev: r.seq, ts: r.ts)
    })
    return store.ids
}

// ① 多设备：iPhone 发了一条「hi」，Mac 几秒后又发了两条「hi」；iPhone 补拉回来应该看到三条。
do {
    let local = [mine("cca-p1", "hi", at: t0)]
    let page = [shadow("cca-p1", "hi", at: t0, seq: 1),
                shadow("cca-m1", "hi", at: t0 + 5, seq: 2),
                shadow("cca-m2", "hi", at: t0 + 8, seq: 3)]
    let ids = visible(local: local, backfill: page)
    check("多设备连发三条 hi，补拉后三条都在", ids.count == 3, "实际 \(ids.count) 条：\(ids)")
    check("Mac 发的两条按 id 都在", ids.contains("cca-m1") && ids.contains("cca-m2"), "\(ids)")
}

// ② 新装 / 重装：本机只剩一条「hi」（发件箱里那条），影子里有三条，应该三条。
do {
    let local = [mine("cca-x", "hi", at: t0 + 20)]
    let page = (1 ... 3).map { shadow("cca-s\($0)", "hi", at: t0 + Double($0), seq: $0) }
    let ids = visible(local: local, backfill: page)
    check("本机一条、影子三条同文：一个都不能吞", ids.filter { $0.hasPrefix("cca-s") }.count == 3, "\(ids)")
}

// ③ 铁律一：同一条消息在本机和影子里是同一个 id，补拉不能多出一行（不靠文字去重也不重）。
do {
    let local = (1 ... 3).map { mine("cca-c\($0)", "hi", at: t0 + Double($0)) }
    let page = (1 ... 3).map { shadow("cca-c\($0)", "hi", at: t0 + Double($0), seq: $0) }
    let ids = visible(local: local, backfill: page)
    check("本机三条 ＋ 影子同 id 三条 ⇒ 正好三条", ids.count == 3, "\(ids)")
}

// ④ 10 分钟以外的同文也不能吞、10 分钟以内也不能吞（不按时间窗判）。
do {
    let local = [mine("cca-a", "好的", at: t0)]
    let page = [shadow("cca-b", "好的", at: t0 + 599, seq: 1), shadow("cca-c", "好的", at: t0 + 601, seq: 2)]
    let ids = visible(local: local, backfill: page)
    check("同文不论隔多久都按 id 各算一条", ids.count == 3, "\(ids)")
}

print("CCSameTextTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
