// 聊天记录补拉（`cc.history`）的纯规则（`CCChatSyncRules`）—— 2026-12-10。
//
// 要钉住的：
//   ① 跟服务端逐字对齐：RPC 名 `cc.history`、入参键 `since_seq` / `limit`、回包字段名
//      （CloseCrab `voice/app_chat_shadow.py` 的 `since()`）；
//   ② 解析容错：缺字段的行跳过不作废整页、看不懂的回包 nil、ok=false 照实报；
//   ③ seq：本地空就从 0 起（不信存下的）、只往前走；
//   ④ 去重：本地有这个 clip 的语音不画；App 自己打的字在 10 分钟内有同句就不画（id 对不上）；
//   ⑤ 画法：bot 左、user 右、notice / tally 居中灰字；截短的加省略号；没本地 clip 的语音画成「🎤 文字」。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCChatSyncRules.swift VoiceAgent/CloseCrab/CCChatHistory.swift /tmp/swtest/
//   cp Tests/CCChatSyncRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCChatSyncRules.swift CCChatHistory.swift main.swift -o t && ./t'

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

func row(_ id: String, side: String = "bot", source: String = "feishu", text: String = "x",
         ts: Double = 1_765_000_000, voiceRef: String = "", seq: Int = 1, cut: Bool = false) -> R.Row {
    R.Row(id: id, ts: ts, side: side, source: source, text: text, voiceRef: voiceRef, seq: seq, cut: cut)
}

// MARK: - ① 跟服务端对齐

check("⭐ RPC 名跟服务端 HISTORY_RPC 逐字一致", R.rpcMethod == "cc.history")
check("默认每页 200（服务端 HISTORY_DEFAULT_LIMIT）", R.pageLimit == 200)
let req = R.request(sinceSeq: 1_765_000_000_123)
let reqObj = (try? JSONSerialization.jsonObject(with: Data(req.utf8))) as? [String: Any]
check("入参是合法 JSON", reqObj != nil, req)
check("⭐ 入参键 since_seq / limit", (reqObj?["since_seq"] as? NSNumber)?.int64Value == 1_765_000_000_123
    && (reqObj?["limit"] as? NSNumber)?.intValue == 200, req)
check("负 seq 夹到 0", R.request(sinceSeq: -5).contains("\"since_seq\":0"))

// 服务端真实回包的样子（照 app_chat_shadow.since 的 _dumps 输出抄的：紧凑、中文不转义）
let sample = """
{"ok":true,"lines":[{"id":"ccn-19b0a1","ts":1765000000.123,"side":"notice","source":"inbox","text":"📨 tommy：帮我查天气","voice_ref":"","seq":1765000000123},{"id":"ccm-19b0a2","ts":1765000001.5,"side":"bot","source":"inbox","text":"明天晴","voice_ref":"","seq":1765000001500},{"id":"ccr-f9","ts":1765000002,"side":"bot","source":"voice","text":"长长长","voice_ref":"","seq":1765000002000,"cut":true}],"more":true,"last_seq":1765000002000,"head_seq":1765000009999}
"""
let page = R.parse(sample)
check("⭐ 解出真实样式的回包", page != nil)
check("三行都在", page?.rows.count == 3, "\(page?.rows.count ?? -1)")
check("ok / more / last_seq", page?.ok == true && page?.more == true && page?.lastSeq == 1_765_000_002_000)
check("字段逐个对上", page?.rows.first == row("ccn-19b0a1", side: "notice", source: "inbox",
                                            text: "📨 tommy：帮我查天气", ts: 1_765_000_000.123,
                                            seq: 1_765_000_000_123))
check("cut 读出来", page?.rows.last?.cut == true && page?.rows[1].cut == false)

// MARK: - ② 解析容错

check("看不懂的回包 → nil", R.parse("not json") == nil && R.parse("[1,2]") == nil)
let partial = R.parse("""
{"ok":true,"lines":[{"id":"a","text":"ok","seq":1},{"text":"缺 id","seq":2},{"id":"c","seq":3},{"id":"d","text":"缺 seq"},{"id":"","text":"空 id","seq":5}],"more":false,"last_seq":1}
""")
check("缺字段的行跳过、整页不作废", partial?.rows.map(\.id) == ["a"], "\(partial?.rows.map(\.id) ?? [])")
check("缺 ts / side / source 有默认", partial?.rows.first?.side == "bot" && partial?.rows.first?.ts == 0)
let noShadow = R.parse("{\"ok\":false,\"error\":\"没有聊天影子\",\"lines\":[],\"more\":false,\"last_seq\":0,\"head_seq\":0}")
check("服务端没影子：ok=false 照实报", noShadow?.ok == false && noShadow?.rows.isEmpty == true)
check("ok 缺省当 false", R.parse("{\"lines\":[]}")?.ok == false)

// MARK: - ③ seq

check("⭐ 本地空就从 0 起（不信存下的）", R.startSeq(stored: 999, localEmpty: true) == 0)
check("本地有就用存下的", R.startSeq(stored: 999, localEmpty: false) == 999)
check("存下的是负数夹到 0", R.startSeq(stored: -1, localEmpty: false) == 0)
let p5 = R.Page(ok: true, rows: [], more: false, lastSeq: 5)
check("只往前走：更大的接受", R.advance(stored: 3, page: p5) == 5)
check("⭐ 只往前走：更小的不倒退", R.advance(stored: 9, page: p5) == 9)

// MARK: - ④ 去重

let t0 = Date(timeIntervalSince1970: 1_765_000_000)
let localTyped = Line(id: "5F3A-UUID", date: t0.addingTimeInterval(2), agent: false, text: "几点了")
let rowsDedup = [
    row("cca-S9", side: "user", source: "app", text: "几点了", ts: t0.timeIntervalSince1970),
    row("cca-S10", side: "user", source: "app", text: "几点了", ts: t0.timeIntervalSince1970 + 3600),
    row("cca-S11", side: "user", source: "app", text: "别的话", ts: t0.timeIntervalSince1970),
    row("ccv-CLIP7", side: "user", source: "voice", text: "打开灯", voiceRef: "CLIP7"),
    row("ccv-CLIP8", side: "user", source: "voice", text: "关灯", voiceRef: "CLIP8"),
]
let outDedup = R.lines(from: rowsDedup, local: [localTyped], clipIDs: ["CLIP7"])
check("⭐ App 打的字本地 10 分钟内有同句 → 不画", !outDedup.contains { $0.id == "cca-S9" })
check("同句但隔了一小时 → 画（是另一次说的）", outDedup.contains { $0.id == "cca-S10" })
check("不同的话 → 画（另一台设备打的）", outDedup.contains { $0.id == "cca-S11" && !$0.agent })
check("⭐ 本地有这个 clip 的语音 → 不画", !outDedup.contains { $0.id == "ccv-CLIP7" })
check("本地没有的语音 → 画成「🎤 文字」在右边",
      outDedup.first { $0.id == "ccv-CLIP8" }.map { $0.text == "🎤 关灯" && !$0.agent } == true)
let agentSame = Line(id: "ccm-1", date: t0, agent: true, text: "几点了")
check("bot 说过同一句不算「我」说过", R.lines(from: [rowsDedup[0]], local: [agentSame], clipIDs: []).count == 1)
let sameID = Line(id: "cca-S9", date: t0, agent: false, text: "几点了")
check("同 id（上次补拉过）照样给出去，交给 record 按 id 覆盖",
      R.lines(from: [rowsDedup[0]], local: [sameID], clipIDs: []).count == 1)
let edge = row("cca-E", side: "user", source: "app", text: "几点了", ts: t0.timeIntervalSince1970 + 2 + R.appEchoWindow)
check("窗口闭区间：恰好 10 分钟也算同一次", R.lines(from: [edge], local: [localTyped], clipIDs: []).isEmpty)
let edge2 = row("cca-E2", side: "user", source: "app", text: "几点了", ts: t0.timeIntervalSince1970 + 2.5 + R.appEchoWindow)
check("超过 10 分钟就不算", R.lines(from: [edge2], local: [localTyped], clipIDs: []).count == 1)
check("飞书同步来的 user 行（ccu-）不做文字去重",
      R.lines(from: [row("ccu-1", side: "user", source: "feishu", text: "几点了", ts: t0.timeIntervalSince1970)],
              local: [localTyped], clipIDs: []).count == 1)

// MARK: - ⑤ 画法

let drawn = R.lines(from: page!.rows + [row("cct-1", side: "tally", text: "用时 45 秒 · 12 步"),
                                       row("blank", text: "   "),
                                       row("u1", side: "user", source: "feishu", text: "  💬 飞书：喂  ")],
                    local: [], clipIDs: [])
let byID = Dictionary(uniqueKeysWithValues: drawn.map { ($0.id, $0) })
check("notice → 居中灰字（kind notice、不算回复）", byID["ccn-19b0a1"]?.isNotice == true && byID["ccn-19b0a1"]?.isTally == false)
check("bot → 左边普通行", byID["ccm-19b0a2"].map { $0.agent && $0.kind == nil } == true)
check("tally → tally", byID["cct-1"]?.isTally == true)
check("user → 右边、去空白", byID["u1"].map { !$0.agent && $0.text == "💬 飞书：喂" } == true)
check("空文字不出", byID["blank"] == nil)
check("⭐ 截短的末尾加省略号", byID["ccr-f9"]?.text == "长长长…")
check("时间用服务端 ts", byID["ccm-19b0a2"]?.date == Date(timeIntervalSince1970: 1_765_000_001.5))
check("未知 side 当 bot", R.lines(from: [row("w", side: "weird")], local: [], clipIDs: []).first?.agent == true)
check("出的顺序跟入的一样", drawn.map(\.id) == ["ccn-19b0a1", "ccm-19b0a2", "ccr-f9", "cct-1", "u1"])

// MARK: - 跟 CCChatHistory 的键一致（老数据能读、新键不撞）

check("notice 键名跟服务端 side 同名", Line.noticeKind == "notice")
check("notice 跟 tally 不撞", Line.noticeKind != Line.tallyKind)
let enc = try! JSONEncoder().encode([byID["ccn-19b0a1"]!])
let dec = try! JSONDecoder().decode([Line].self, from: enc)
check("notice 行存盘往返不丢 kind", dec.first?.isNotice == true)

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
