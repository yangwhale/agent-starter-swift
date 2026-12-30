// 步骤详情页的纯逻辑（`CCTurnSteps`，服务端 `cc.bot.step` / `cc.bot.state.log` / RPC `cc.turn.steps`，2026-12-14）。
//
// 要钉住的：
//   ① 解析服务端原样发的 JSON（样本照 CloseCrab `core/turn_steps.py` 实际输出抄，键名逐字对齐）；
//      老服务端只有 `v / sub / lines` 的包照样解；`n` / `at` 两个位置字段统一进 `Spawn.at`；
//   ② 一行分类：工具（图标 / 名字 / 内容）、↳ 结果、💬 说的话、省略行；「N 步」只数工具行；
//   ③ 实时序号：连续接上、跳号记丢了几行、重叠只取没见过的、每个 agent 最多 500 行（只删自己的）；
//   ④ 完整版替换：带 subs 整份换；不带 subs 而实时那份有子 agent 行时保留实时那份、只更新信息条；
//   ⑤ 分层：派活那一行换成卡片；位置对不上的补在最后；这一轮没派过的子 agent 不画（12-14 16:13）；孙 agent 进子 agent 页；
//   ⑥ 回复 ↔ 哪一轮：取窗口里最后一条、没调工具的轮次不挂、下一轮开始就截止、3 分钟宽限；只留最近 20 轮；
//   ⑦ 字：入口「18 步 · 1分12秒 ›」、状态字、面包屑折叠。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCTurnSteps.swift /tmp/swtest/
//   cp Tests/CCTurnStepsTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCTurnSteps.swift main.swift -o t && ./t'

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

typealias T = CCTurnSteps

// ① 解析 —— 样本是服务端 TurnStepStore.page 的真实输出
let memPage = #"{"ok":true,"log":"rw00RGGuiuz0rkSuojBT","src":"mem","status":"done","total":4,"started":1765600000.5,"duration":41.2,"ctx_pct":74,"turn_no":40,"worker":"CC","model":"Opus 5.5","task":"app 里能点开看吗","spawns":[{"sub":"SGm3siYVuQ4p","desc":"查导航结构","bg":true,"kind":"general-purpose","par":"","at":2}],"steps":["⚡ Bash: `grep -n steps bot.py`","   ↳ 608: steps: list[str] = []","🤖 Agent: 查导航结构","🔍 Grep: /NavigationStack/"],"more":false,"next":4,"subs":["","","","SGm3siYVuQ4p"]}"#
let dbPage = #"{"ok":true,"log":"DB","src":"db","status":"interrupted","total":1,"duration":3.0,"steps":["📖 Read: `a`"],"more":false,"next":1}"#

let mp = T.Page.parse(memPage)
check("内存页：解得出", mp != nil)
check("内存页：字段", mp?.ok == true && mp?.log == "rw00RGGuiuz0rkSuojBT" && mp?.status == "done"
    && mp?.ctxPct == 74 && mp?.turnNo == 40 && mp?.worker == "CC" && mp?.model == "Opus 5.5"
    && mp?.duration == 41.2 && mp?.started == 1765600000.5 && mp?.task == "app 里能点开看吗"
    && mp?.more == false && mp?.next == 4 && mp?.steps.count == 4)
check("内存页：subs / spawns", mp?.subs == ["", "", "", "SGm3siYVuQ4p"]
    && mp?.spawns == [T.Spawn(sub: "SGm3siYVuQ4p", desc: "查导航结构", bg: true, kind: "general-purpose", par: "", at: 2)])
let dp = T.Page.parse(dbPage)
check("库页：没有 subs / spawns / ctx", dp?.subs == nil && dp?.spawns == nil && dp?.ctxPct == nil && dp?.status == "interrupted")
check("not_found", T.Page.parse(#"{"ok":false,"log":"X","error":"not_found"}"#)?.error == "not_found")
check("不是 JSON 对象 → nil", T.Page.parse("[1,2]") == nil && T.Page.parse("oops") == nil)
check("ctx 小数也认", T.Page.parse(#"{"ok":true,"ctx_pct":73.6}"#)?.ctxPct == 74)
check("spawn 的 at 为 null", T.Page.parse(#"{"ok":true,"spawns":[{"sub":"a","at":null}]}"#)?.spawns?.first?.at == nil)

let newPkt = #"{"v":1,"log":"L1","n":2,"sub":"","lines":["🤖 Agent: 查导航"],"spawn":[{"sub":"SGm3siYVuQ4p","desc":"查导航","bg":true,"kind":"","par":"","n":2}]}"#
let oldPkt = #"{"v":1,"sub":"toolu_vrtx_0","lines":["📖 Read: `x`"]}"#
let np = T.Packet.parse(Data(newPkt.utf8))
check("新包：log / n / spawn", np?.log == "L1" && np?.n == 2 && np?.spawn.first?.at == 2 && np?.spawn.first?.bg == true)
let op = T.Packet.parse(Data(oldPkt.utf8))
check("老包照样解", op?.log == nil && op?.n == nil && op?.lines == ["📖 Read: `x`"] && op?.spawn == [])
check("空 log 当没有", T.Packet.parse(Data(#"{"log":"","lines":[]}"#.utf8))?.log == nil)
check("请求体键名", T.request(log: "L1", since: 7) == #"{"log":"L1","since":7}"#)
check("RPC 名", T.rpcMethod == "cc.turn.steps")

// ② 一行分类
check("Bash", T.kind("⚡ Bash: `ls -la`") == .tool(icon: "⚡", name: "Bash", body: "`ls -la`"))
check("Edit（✏️ 两个标量）", T.kind("✏️ Edit: `/a/b.swift` (3→5 行)") == .tool(icon: "✏️", name: "Edit", body: "`/a/b.swift` (3→5 行)"))
check("无参数工具", T.kind("🔧 TodoRead") == .tool(icon: "🔧", name: "TodoRead", body: ""))
check("MCP 工具", T.kind("🔧 mcp__wiki__q: query=x") == .tool(icon: "🔧", name: "mcp__wiki__q", body: "query=x"))
check("结果", T.kind("   ↳ 608: steps") == .result("608: steps"))
check("说的话", T.kind("💬 好\n\n第二段") == .say("好\n\n第二段"))
check("省略行", T.kind("⋯ 省略 60 行 ⋯") == .omitted(60))
check("认不出", T.kind("hello world") == .other("hello world") && T.kind("") == .other(""))
check("「N 步」只数工具", T.isTool("⚡ Bash: `x`") && !T.isTool("   ↳ x") && !T.isTool("💬 x") && !T.isTool("⋯ 省略 3 行 ⋯"))
check("复制命令取反引号里", T.quoted("`grep -n x` in y") == "grep -n x" && T.quoted("/pat/ in p") == nil && T.quoted("``") == nil)
check("代码块拆分", T.codeSplit("`/a/b.swift` (3→5 行)") == ("/a/b.swift", "(3→5 行)")
    && T.codeSplit("`ls -la`") == ("ls -la", "") && T.codeSplit("/pat/ in p") == ("/pat/ in p", "")
    && T.codeSplit("query=x `y`") == ("query=x `y`", "") && T.codeSplit("`没收尾") == ("`没收尾", ""))
check("折叠：4 行的话折、3 行不折", T.foldable("💬 a\nb\nc\nd") && !T.foldable("💬 a\nb\nc"))
check("折叠：长命令折", T.foldable("⚡ Bash: `" + String(repeating: "x", count: 130) + "`") && !T.foldable("⚡ Bash: `ls`"))

// ③ 实时序号
var r = T.Record(log: "L1")
r.ingest(T.Packet(log: "L1", n: 0, lines: ["⚡ Bash: `a`", "   ↳ ok"]))
r.ingest(T.Packet(log: "L1", n: 2, lines: ["📖 Read: `b`"]))
check("连续接上", r.rows.map(\.idx) == [0, 1, 2] && r.nextN == 3 && r.missing == 0)
r.ingest(T.Packet(log: "L1", n: 5, lines: ["🔍 Grep: /x/"]))
check("跳号记丢了几行", r.missing == 2 && r.rows.last?.idx == 5 && r.nextN == 6)
let added = r.ingest(T.Packet(log: "L1", n: 4, lines: ["dup4", "dup5", "⚡ Bash: `c`"]))
check("重叠只取没见过的", added && r.rows.map(\.text).suffix(2) == ["🔍 Grep: /x/", "⚡ Bash: `c`"] && r.nextN == 7)
check("全是见过的不加", !r.ingest(T.Packet(log: "L1", n: 1, lines: ["x"])))
var r0 = T.Record(log: "L0")
r0.ingest(T.Packet(lines: ["a"]))
r0.ingest(T.Packet(lines: ["b"]))
check("没有序号按到达顺序", r0.rows.map(\.idx) == [0, 1])
var big = T.Record(log: "B")
for i in 0 ..< 520 { big.ingest(T.Packet(n: i, sub: i % 2 == 0 ? "" : "s", lines: ["⚡ Bash: `\(i)`"])) }
big.ingest(T.Packet(n: 520, sub: "s", lines: Array(repeating: "x", count: 300)))
let mainCount = big.rows.filter { $0.sub.isEmpty }.count
let subCount = big.rows.filter { $0.sub == "s" }.count
check("每个 agent 最多 500 行、只删自己的", mainCount == 260 && subCount == 500, "\(mainCount) \(subCount)")
check("删的是最旧的", big.rows.filter { $0.sub == "s" }.first?.idx != 1)

// ④ 完整版替换
var live = T.Record(log: "rw00RGGuiuz0rkSuojBT")
live.ingest(T.Packet(n: 0, lines: ["⚡ Bash: `grep -n steps bot.py`"]))
live.ingest(T.Packet(n: 3, sub: "SGm3siYVuQ4p", lines: ["🔍 Grep: /Navi…"]))
live.replace(steps: mp!.steps, subs: mp!.subs, spawns: mp!.spawns, meta: mp!)
check("带 subs 整份换", live.rows.count == 4 && live.rows[3].sub == "SGm3siYVuQ4p" && live.missing == 0 && live.complete)
check("信息条字段更新", live.status == "done" && live.ctxPct == 74 && live.turnNo == 40 && live.model == "Opus 5.5" && live.duration == 41.2)
var live2 = T.Record(log: "DB")
live2.ingest(T.Packet(n: 0, sub: "sA", lines: ["🔍 Grep: /x/"]))
live2.replace(steps: dp!.steps, subs: dp!.subs, spawns: dp!.spawns, meta: dp!)
check("不带 subs、实时有子 agent 行 → 保留实时那份", live2.rows.map(\.text) == ["🔍 Grep: /x/"] && live2.status == "interrupted")
var live3 = T.Record(log: "DB")
live3.ingest(T.Packet(n: 0, lines: ["⚡ Bash: `x`"]))
live3.replace(steps: dp!.steps, subs: nil, spawns: nil, meta: dp!)
check("不带 subs、实时只有主 agent → 照换", live3.rows.map(\.text) == ["📖 Read: `a`"])

// ④b 任务不串轮（2026-12-14 Chris 截图：11:34 那一轮显示的是 11:32 那句话）
// 上一轮结束后的快照：log = 上一轮、task = 上一句。新一轮的记录在新快照到之前建起来。
let prevSnapLog = "kAOuXa9Lj3FbGQRGdYdD"
let prevTask = "多这一行有必要吗，时间就放ctx前面就好吧"
let thisLog = "BRAFeLZOAZ8kI5YLgohc"
var nt = T.Record.begin(log: thisLog, startedAt: nil, stateLog: prevSnapLog, stateTask: prevTask)
check("新一轮不抄上一轮快照的任务", nt.task.isEmpty, nt.task)
nt.noteState(log: prevSnapLog, task: prevTask)
check("别的轮次的快照不改任务", nt.task.isEmpty)
nt.noteState(log: thisLog, task: "启动两个sub agent 试试")
check("这一轮的快照到了就用它", nt.task == "启动两个sub agent 试试")
nt.noteState(log: thisLog, task: "")
check("空任务不覆盖", nt.task == "启动两个sub agent 试试")
let same = T.Record.begin(log: thisLog, startedAt: nil, stateLog: thisLog, stateTask: "这一句")
check("快照就是这一轮时照抄", same.task == "这一句")
var stale = T.Record(log: thisLog)
stale.task = prevTask    // 老版本错抄进来的
let fixPage = T.Page.parse(#"{"ok":true,"log":"BRAFeLZOAZ8kI5YLgohc","status":"done","task":"启动两个sub agent 试试","steps":[]}"#)!
stale.replace(steps: [], subs: nil, spawns: nil, meta: fixPage)
check("完整版的任务压过本地那份", stale.task == "启动两个sub agent 试试", stale.task)
let rawPage = T.Page.parse(#"{"ok":true,"status":"done","task":"[channel: voice]\n[当前时间: 2026-12-14 11:34 HKT]\n[from: 飞书私聊]\n启动两个sub agent 试试","steps":[]}"#)!
var fromDB = T.Record(log: "X")
fromDB.replace(steps: [], subs: nil, spawns: nil, meta: rawPage)
check("老服务端带标记的任务也去掉", fromDB.task == "启动两个sub agent 试试", fromDB.task)
check("pureTask 两层标记", T.pureTask("[from: 飞书私聊]\n[channel: voice]\n[from: CloseCrab App · 按住说话]\nHello") == "Hello")
check("pureTask 别的方括号不动", T.pureTask("[Attached image: a.jpg]") == "[Attached image: a.jpg]")
check("说的话去掉语气标签", T.sayText("[casually] 两个子助手都跑完了。\n\n[friendly] 第一个") == "两个子助手都跑完了。\n\n第一个")
check("说的话：别的方括号不动", T.sayText("看 [Attached image: a] 和 [x] 和 [OK]") == "看 [Attached image: a] 和 [x] 和 [OK]")

// ⑤ 分层
let items = live.items(for: "")
check("派活那一行换成卡片", items.count == 3 && items[2] == .card(mp!.spawns![0]), "\(items)")
check("子 agent 页只有它自己的行", live.items(for: "SGm3siYVuQ4p").map(\.id) == ["l3"])
var lay = T.Record(log: "X")
lay.ingest(T.Packet(n: 0, lines: ["🤖 Agent: 甲", "🤖 Agent: 乙"], spawn: [T.Spawn(sub: "a", desc: "甲", at: 0), T.Spawn(sub: "b", desc: "乙")]))
lay.ingest(T.Packet(n: 2, sub: "a", lines: ["🤖 Agent: 孙"], spawn: [T.Spawn(sub: "g", desc: "孙", par: "a", at: 2)]))
lay.ingest(T.Packet(n: 3, sub: "zz", lines: ["⚡ Bash: `上一轮的后台子 agent`"]))
let top = lay.items(for: "")
// 12-14 16:13 起：这一轮没派过的子 agent（`zz`）不画卡片、它的行也不进主线（归属以服务端的 spawns 为准）
check("位置对不上的卡片补在最后、这一轮没派过的不画",
      top.map(\.id) == ["ca", "l1", "cb"], "\(top.map(\.id))")
check("孙 agent 进子 agent 页", lay.items(for: "a").map(\.id) == ["cg"])
check("顶部胶囊：直接下级（没派过的不算）", lay.children(of: "").map(\.sub) == ["a", "b"])
check("工具数按 agent 分", lay.toolCount(sub: "") == 2 && lay.toolCount(sub: "a") == 1 && lay.totalTools == 4)
check("复制全部只拼这一层", lay.copyText(sub: "a") == "🤖 Agent: 孙")
var merged = T.Record(log: "M")
merged.mergeSpawns([T.Spawn(sub: "a", desc: "甲", at: 4)])
merged.mergeSpawns([T.Spawn(sub: "a", desc: "", bg: true)])
check("同一个子 agent 后到的合并、不丢位置和描述", merged.spawns == [T.Spawn(sub: "a", desc: "甲", bg: true, at: 4)])

// ⑥ 回复 ↔ 哪一轮
let t0 = Date(timeIntervalSince1970: 1_000_000)
func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
let turnA = T.TurnRef(log: "A", start: at(0), end: at(40), tools: 5, duration: 40)
let turnB = T.TurnRef(log: "B", start: at(100), end: at(110), tools: 0, duration: 10)
let turnC = T.TurnRef(log: "C", start: at(200), end: at(260), tools: 3, duration: 60)
let replies: [(id: String, date: Date)] = [("open", at(5)), ("rA", at(45)), ("rB", at(111)), ("rC", at(262)), ("late", at(600))]
let m = T.assign(turns: [turnC, turnA, turnB], replies: replies)
// 12-16 晚删掉按时间窗猜（G4）：没明说属于哪一轮的回复一律不挂
check("没明说就不挂（不按时间窗猜）", m.isEmpty)
let mx = T.assign(turns: [turnC, turnA, turnB], replies: replies, explicit: ["rA": "A", "rB": "B", "rC": "C"])
check("明说的挂上；明说的那一轮没调工具不挂", mx["rA"]?.log == "A" && mx["rC"]?.log == "C" && mx["rB"] == nil)
let m2 = T.assign(turns: [turnA, T.TurnRef(log: "D", start: at(42), end: at(50), tools: 1, duration: 8)],
                  replies: [("rA", at(41)), ("rD", at(55))])
check("没明说就不挂（两轮挨着也一样）", m2.isEmpty)
var refs: [T.TurnRef] = []
for i in 0 ..< 25 { refs = T.remember(refs, adding: T.TurnRef(log: "L\(i)", start: at(Double(i)), end: at(Double(i) + 1), tools: 1, duration: 1)) }
check("只留最近 20 轮", refs.count == 20 && refs.first?.log == "L5" && refs.last?.log == "L24")
refs = T.remember(refs, adding: T.TurnRef(log: "L24", start: at(24), end: at(99), tools: 9, duration: 75))
check("同一个 log 覆盖", refs.count == 20 && refs.last?.tools == 9)

// ⑦ 字
check("入口小字", T.entryLabel(tools: 18, duration: 72) == "18 步 · 1分12秒 ›" && T.entryLabel(tools: 7, duration: 41) == "7 步 · 41秒 ›")
check("时长", T.durationText(3725) == "1时02分" && T.durationText(-3) == "0秒")
check("状态字", T.statusText(status: "", on: true, wait: "", act: "在想") == "思考中"
    && T.statusText(status: "", on: true, wait: "方案 A 还是 B？", act: "x") == "等你回话：方案 A 还是 B？"
    && T.statusText(status: "", on: true, wait: "", act: "在跑 ls") == "在跑 ls"
    && T.statusText(status: "interrupted", on: false, wait: "", act: "") == "被中断"
    && T.statusText(status: "done", on: false, wait: "", act: "") == "已完成")
check("卡片状态：后台子 agent 这一轮结束后", T.taskBadge(st: "running", bg: true, turnOver: true).text == "后台继续中"
    && T.taskBadge(st: "unknown", bg: false, turnOver: true).symbol == "?"
    && T.taskBadge(st: "completed", bg: false, turnOver: false).symbol == "✓"
    && T.taskBadge(st: nil, bg: false, turnOver: false).text == "在跑")
let bc = T.breadcrumb(["本轮", "子助手 3"])
check("面包屑", bc.map(\.text) == ["聊天", "本轮", "子助手 3"] && bc.map(\.depth) == [-1, 0, 1])
let deep = T.breadcrumb(["本轮", "子助手 3", "孙助手 1", "曾孙 2"])
check("太深折成 …", deep.map(\.text) == ["聊天", "本轮", "…", "孙助手 1", "曾孙 2"] && deep[2].depth == nil && deep[4].depth == 3)

// nonisolated：被 RoomDelegate 回调那条路（nonisolated）读到的解析函数，编译期断言
nonisolated func parseFromNonisolated() -> Int {
    T.Packet.parse(Data(newPkt.utf8))?.lines.count ?? -1
}
check("从 nonisolated 上下文能解包（编译过就算过）", parseFromNonisolated() == 1)

// 在等人点名的 swarm 成员（2026-12-30，服务端 st="waiting"）
for over in [false, true] {
    for bg in [false, true] {
        let b = T.taskBadge(st: "waiting", bg: bg, turnOver: over)
        check("⭐ 在等：不管后台、那一轮结没结束都是「在等」", b.symbol == "◌" && b.text == "在等", "\(b)")
    }
}
check("⭐ 在等的符号跟别的状态都不同", !["running", "completed", "failed", "stopped", "unknown"]
    .contains { T.taskBadge(st: $0, bg: false, turnOver: true).symbol == "◌" })

// 起点（2026-12-30：重连后重读旧快照，秒数倒退 10 秒）
let rs = Date(timeIntervalSince1970: 1_000_000)
check("没有已知起点：现在 − sec", T.roundStart(now: rs, sec: 54, known: [nil, nil]) == rs.addingTimeInterval(-54))
check("⭐ 旧快照重读：不往后挪", T.roundStart(now: rs, sec: 54, known: [rs.addingTimeInterval(-64), nil]) == rs.addingTimeInterval(-64))
check("新快照比记着的早：用新的", T.roundStart(now: rs, sec: 70, known: [rs.addingTimeInterval(-64)]) == rs.addingTimeInterval(-70))
check("负秒数当 0", T.roundStart(now: rs, sec: -5, known: []) == rs)

print("CCTurnSteps: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
