// 回复的附加信息（`CCReplyMeta`，服务端数据包 `cc.reply.meta`，2026-12-14）＋ 回复 ↔ 哪一轮按服务端明说的挂
// （`CCTurnSteps.assign(explicit:)`）＋ 补拉行带的 `log`（`CCChatSyncRules.replyLogs`）。
//
// 起因（Chris 12-14 15:35）：
//   「后面执行的任务会把前面任务的显示弄没，连按钮都不见了。」
//   「前面的子任务不跑完，后面那几个任务的回复也出不来 …… 声音归声音，文字归文字。」
//
// 要钉住的：
//   ① 解析：样本照服务端 `reply_meta_payload` 的紧凑 JSON 抄；`log` 缺 ≠ 空串；没 fid / 不是 JSON 不认
//   ② 账本：同 fid 覆盖不挪位、只留最近 400、只给 `ccr-` 行出明说的映射
//   ③ 回复 ↔ 哪一轮：明说的压过猜测；明说「不属于任何一轮」的不挂也不参与猜；被认领的轮次不再被猜走；
//      本地没那一轮就不挂；没明说的照老规矩猜；**12-14 15:30 真实时间线三条回复各挂各的**
//   ④ 待播：没说排着 / 本地有音频 / 正在放 / 后排的已经轮到过 / 排太久 / 时钟倒退 都不是待播
//   ⑤ 补拉行：解析 `log`、只取 `ccr-` 行
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/{CCReplyMeta,CCTurnSteps,CCChatSyncRules,CCChatHistory}.swift /tmp/swtest/
//   cp Tests/CCReplyMetaTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCReplyMeta.swift CCTurnSteps.swift CCChatSyncRules.swift CCChatHistory.swift main.swift -o t && ./t'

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

typealias M = CCReplyMeta
typealias T = CCTurnSteps

// ① 解析 —— 服务端 json.dumps(..., separators=(",", ":")) 原样
let full = M.parse(Data(#"{"v":1,"fid":"1a27375d56c","queued":true,"log":"ClQV3J91QRgkzPhNA3YD"}"#.utf8))
check("全字段", full == M.Packet(fid: "1a27375d56c", log: "ClQV3J91QRgkzPhNA3YD", queued: true))
let noLog = M.parse(Data(#"{"v":1,"fid":"f2","queued":false}"#.utf8))
check("没 log 键 ＝ nil（服务端不知道）", noLog == M.Packet(fid: "f2", log: nil, queued: false))
let emptyLog = M.parse(Data(#"{"v":1,"fid":"f3","queued":true,"log":""}"#.utf8))
check("log 空串 ＝ 明说不属于任何一轮（跟 nil 不一样）", emptyLog?.log == "" && emptyLog?.log != nil)
check("缺 queued 当 false", M.parse(Data(#"{"fid":"f4"}"#.utf8))?.queued == false)
check("没 fid / 空 fid / 不是 JSON 不认",
      M.parse(Data(#"{"log":"x"}"#.utf8)) == nil && M.parse(Data(#"{"fid":""}"#.utf8)) == nil
          && M.parse(Data("nope".utf8)) == nil && M.parse(Data("[1]".utf8)) == nil)
check("topic 逐字对齐服务端 REPLY_META_TOPIC", M.topic == "cc.reply.meta")
check("回复行 id → fid", M.fid(lineID: "ccr-abc") == "abc" && M.fid(lineID: "ccm-abc") == nil)

// ② 账本
var book = M.Book()
book.note(fid: "a", log: "L1")
book.note(fid: "b", log: "")
book.note(fid: "a", log: "L9")
check("同 fid 覆盖、不挪位置", book.logs == ["a": "L9", "b": ""] && book.order == ["a", "b"])
var big = M.Book()
for i in 0 ..< (M.keep + 5) { big.note(fid: "f\(i)", log: "L\(i)") }
check("只留最近 400", big.order.count == M.keep && big.logs.count == M.keep
          && big.logs["f0"] == nil && big.logs["f4"] == nil && big.logs["f5"] == "L5"
          && big.order.last == "f\(M.keep + 4)")
check("explicit 只给 ccr- 行、账本里有的", book.explicit(lineIDs: ["ccr-a", "ccr-b", "ccr-zz", "ccm-a"]) == ["ccr-a": "L9", "ccr-b": ""])
let bookRT = try? JSONDecoder().decode(M.Book.self, from: JSONEncoder().encode(book))
check("账本存盘往返不丢", bookRT == book)

// ③ 回复 ↔ 哪一轮
let t0 = Date(timeIntervalSince1970: 1_797_233_400)
func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

// 12-14 15:30（HKT）jarvis 真实时间线（bot.log 07:30 UTC）：
//   第一轮 ClQV… 15:30:18.5 起、31.3 完（9 步，派了三个后台子助手）
//   第二轮 EyIa… 15:30:31.3 起、35.5 完；第三轮 TrnR… 35.5 起、40.0 完（都调过工具）
//   第一轮的回复文字老服务端要等 TTS 开播（31.9）才发 —— 比第二轮开始晚 0.6 秒
//   15:30:44.9 后台子助手跑完的短回报（不属于任何一轮）
let r1 = T.TurnRef(log: "ClQV", start: at(18.5), end: at(31.3), tools: 9, duration: 12.8)
let r2 = T.TurnRef(log: "EyIa", start: at(31.3), end: at(35.5), tools: 1, duration: 4.2)
let r3 = T.TurnRef(log: "TrnR", start: at(35.5), end: at(40.0), tools: 2, duration: 4.5)
let live: [(id: String, date: Date)] = [("ccr-f1", at(31.9)), ("ccr-f2", at(35.6)), ("ccr-f3", at(40.1)),
                                        ("ccr-bg", at(44.9))]
let old = T.assign(turns: [r1, r2, r3], replies: live)
check("复现：只靠猜，第一轮的回复落进第二轮的窗、第一轮没图标", old["ccr-f1"]?.log == "EyIa"
          && !old.values.contains { $0.log == "ClQV" })
check("复现：只靠猜，后台短回报抢走第三轮的图标", old["ccr-bg"]?.log == "TrnR" && old["ccr-f3"] == nil)
let explicitLive = ["ccr-f1": "ClQV", "ccr-f2": "EyIa", "ccr-f3": "TrnR", "ccr-bg": ""]
let fixed = T.assign(turns: [r1, r2, r3], replies: live, explicit: explicitLive)
check("修好：三条回复各挂各的那一轮", fixed["ccr-f1"]?.log == "ClQV" && fixed["ccr-f2"]?.log == "EyIa"
          && fixed["ccr-f3"]?.log == "TrnR")
check("修好：后台短回报不挂", fixed["ccr-bg"] == nil)

// 明说的跟猜的混着（新服务端的新回复 ＋ 老服务端留下的老行）
let tA = T.TurnRef(log: "A", start: at(0), end: at(10), tools: 3, duration: 10)
let tB = T.TurnRef(log: "B", start: at(100), end: at(110), tools: 2, duration: 10)
let mix = T.assign(turns: [tA, tB], replies: [("old", at(12)), ("ccr-x", at(115)), ("ccr-y", at(116))],
                   explicit: ["ccr-x": "B"])
check("没明说的照老规矩猜", mix["old"]?.log == "A")
check("明说的挂上、被认领的轮次不再被猜走（ccr-y 不抢 B）", mix["ccr-x"]?.log == "B" && mix["ccr-y"] == nil)
let gone = T.assign(turns: [tA], replies: [("ccr-z", at(11))], explicit: ["ccr-z": "NOPE"])
check("明说的那一轮本地没记着 ⇒ 不挂，也不拿它去猜别的轮", gone["ccr-z"] == nil)
let claimedOnly = T.assign(turns: [tA], replies: [("ccr-p", at(500)), ("q", at(9))], explicit: ["ccr-p": "A"])
check("被认领的轮次窗里的其他回复不再被猜成它", claimedOnly["ccr-p"]?.log == "A" && claimedOnly["q"] == nil)
let noTools = T.TurnRef(log: "N", start: at(0), end: at(5), tools: 0, duration: 5)
check("明说属于没调工具的一轮 ⇒ 不挂（跟老规则一样，没过程可看）",
      T.assign(turns: [noTools], replies: [("ccr-n", at(6))], explicit: ["ccr-n": "N"]).isEmpty)
check("explicit 默认空 ＝ 老行为不变",
      T.assign(turns: [r1, r2, r3], replies: live) == T.assign(turns: [r1, r2, r3], replies: live, explicit: [:]))

// ④ 待播
let now = at(1000)
let q: [String: Date] = ["f1": at(990), "f2": at(995), "f3": at(999)]
func pend(_ fid: String, cur: String = "", local: Set<String> = [], queued: [String: Date] = q, now n: Date = now) -> Bool {
    M.isPending(fid: fid, queuedAt: queued, now: n, currentFid: cur, hasLocal: { local.contains($0) })
}
check("服务端说排着、还没轮到 ⇒ 待播", pend("f2", cur: "f1"))
check("没说排着（老服务端 / 补拉来的）⇒ 不是", !pend("zz"))
check("正在放的就是它 ⇒ 不是", !pend("f2", cur: "f2"))
check("本地已经有它的完整音频 ⇒ 不是", !pend("f2", local: ["f2"]))
check("后排的已经在放 ⇒ 它肯定轮过了", !pend("f1", cur: "f3"))
check("后排的已经有音频 ⇒ 它肯定轮过了", !pend("f1", local: ["f2"]))
check("前排的在放 / 有音频不影响后排的待播", pend("f3", cur: "f1", local: ["f1"]))
check("排了 10 分钟 ⇒ 当它被丢了（左闭）", pend("f1", now: at(990 + M.pendingMax - 1)) && !pend("f1", now: at(990 + M.pendingMax)))
check("时钟倒退不算排着", !pend("f1", now: at(900)))
check("什么都没在放、前面也没人 ⇒ 待播", pend("f1"))

// ⑤ 补拉行带的 log
let page = CCChatSyncRules.parse(#"{"ok":true,"lines":[{"id":"ccr-f1","ts":1797233431.9,"side":"bot","source":"voice","text":"又派了三个","voice_ref":"","seq":5,"log":"ClQV"},{"id":"ccr-bg","ts":1797233444.9,"side":"bot","source":"voice","text":"子助手一跑完了","voice_ref":"","seq":6,"log":""},{"id":"ccm-1","ts":1797233445,"side":"bot","source":"inbox","text":"好","voice_ref":"","seq":7,"log":"X"},{"id":"ccr-old","ts":1797233446,"side":"bot","source":"voice","text":"老行","voice_ref":"","seq":8}],"more":false,"last_seq":8,"head_seq":8}"#)
check("补拉行解析 log（缺就 nil）", page?.rows.map(\.log) == ["ClQV", "", "X", nil])
let pairs = CCChatSyncRules.replyLogs(page?.rows ?? [])
check("只取 ccr- 行、带 log 的", pairs.map(\.fid) == ["f1", "bg"] && pairs.map(\.log) == ["ClQV", ""])

// nonisolated：数据包在 RoomDelegate 回调（nonisolated）里分流，topic 和解析要能从那边读（编译期断言）
nonisolated func fromNonisolated() -> String {
    M.topic + (M.parse(Data(#"{"fid":"a"}"#.utf8))?.fid ?? "")
}
check("从 nonisolated 上下文能读 topic / 解析（编译过就算过）", fromNonisolated() == "cc.reply.metaa")

print("CCReplyMeta: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
