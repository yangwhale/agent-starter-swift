// 输入栏右下角「在跑的任务」的纯逻辑（`CCActiveTurns`，2026-12-14 22:28 HKT）。
//
// 要钉住的：
//   ① 分组：主助手在跑 / 有子助手在跑 ⇒「在跑」；真结束了、没在跑 ⇒「最近完成」；状态不明的两组都不进；
//   ② 排序：在跑按开始时刻倒序，最近完成按结束时刻倒序（结束时刻优先用 TurnRef 记的）；
//   ③「在跑」不设上限，「最近完成」最多 5 条；在跑超过 5 条时最近完成默认收起；
//   ④ 时间字：今天「21:51」、昨天「昨天 21:51」、更早「12-13 21:51」；已跑多久、完成于几点；
//   ⑤ 每行的「N 个子助手在跑」＝ 那一轮回复下面的角标（entryBadge）；全部子助手的并集 ＋ 不知归属的
//      ＝ sidebar 后台任务 tab 的「子助手 · N 在跑」（taskGroups 那条判据在这里照抄一份对照）；
//   ⑥ 拿不到状态的不算在跑：没有快照、快照里 unknown / completed、重开 App 后内存里没有记录；
//   ⑦ 读屏「在跑的任务，3 个」、角标 9+。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/{CCActiveTurns,CCStepsTabs,CCTurnSteps,CCTurnTitle,CCTermLines,CCChatText}.swift /tmp/swtest/
//   cp Tests/CCActiveTurnsTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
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

typealias A = CCActiveTurns
typealias T = CCTurnSteps
typealias S = CCStepsTabs
typealias ST = S.SnapTask

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
func at(_ d: Int, _ h: Int, _ m: Int) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))!
}
let now = at(14, 22, 30)

/// 一轮记录：派了哪些子助手、调了几个工具、开始 / 结束、标题。
func rec(_ log: String, subs: [String] = [], tools: Int = 1, start: Date?, end: Date? = nil,
         title: String = "", task: String = "", status: String = "done", par: [String: String] = [:]) -> T.Record {
    var r = T.Record(log: log, startedAt: start)
    r.rows = (0 ..< tools).map { T.Row(idx: $0, text: "⚡ Bash: `ls`", sub: "") }
    r.spawns = subs.map { T.Spawn(sub: $0, desc: "活 \($0)", bg: true, par: par[$0] ?? "") }
    r.endedAt = end
    r.title = title
    r.task = task
    r.status = end == nil ? "running" : status
    return r
}
func ref(_ log: String, start: Date, end: Date, tools: Int = 3) -> T.TurnRef {
    T.TurnRef(log: log, start: start, end: end, tools: tools, duration: end.timeIntervalSince(start))
}
func run(_ tus: String...) -> [ST] { tus.map { ST(tu: $0, st: "running") } }

// ── ① 分组 ──
let r1 = rec("L1", subs: ["a", "b"], start: at(14, 21, 0), end: at(14, 21, 5), title: "装 App")
let r2 = rec("L2", subs: ["c"], start: at(14, 21, 30), end: at(14, 21, 40), title: "看日志")
let r3 = rec("L3", start: at(14, 22, 0), title: "现在这轮")              // 主助手在跑
let r4 = rec("L4", start: at(14, 20, 0), end: at(14, 20, 10), title: "早先")
let snap1 = run("a", "c") + [ST(tu: "b", st: "completed")]
let g1 = A.activeTurns(records: [r1, r2, r3, r4], refs: [], liveLog: "L3", snapTasks: snap1)
check("在跑：主助手在跑的一轮 ＋ 有子助手在跑的两轮", Set(g1.running.map(\.log)) == ["L1", "L2", "L3"], "\(g1.running.map(\.log))")
check("最近完成：没在跑、真结束了的", g1.recent.map(\.log) == ["L4"], "\(g1.recent.map(\.log))")
check("按钮数字＝在跑的子助手数（12-30 前是轮次数 3）", g1.badge == 2)
check("L1 只算还在跑的 a（b 完成了）", g1.running.first { $0.log == "L1" }?.subsRunning == 1)
check("主助手在跑那一轮 live、没子助手", g1.running.first { $0.log == "L3" }.map { $0.live && $0.subsRunning == 0 } == true)
check("在跑的状态点都是蓝（running）", g1.running.allSatisfy { $0.dot == .running })

let stale = rec("L5", subs: ["z"], start: at(14, 19, 0))   // 没结束、主助手不在跑、子助手不在快照里：断线时那一轮
check("没真结束、也不在跑 ⇒ 两组都不进",
      !A.activeTurns(records: [stale], refs: [], liveLog: nil, snapTasks: []).running.contains { $0.log == "L5" }
      && A.activeTurns(records: [stale], refs: [], liveLog: nil, snapTasks: []).recent.isEmpty)
let chat = rec("L6", tools: 0, start: at(14, 18, 0), end: at(14, 18, 1))
check("没调工具没派子助手的一轮不进最近完成", A.activeTurns(records: [chat], refs: [], liveLog: nil, snapTasks: []).recent.isEmpty)
check("两组都空 ⇒ isEmpty", A.activeTurns(records: [], refs: [], liveLog: nil, snapTasks: nil).isEmpty)

// ── ② 排序 ──
check("在跑按开始时刻倒序", g1.running.map(\.log) == ["L3", "L2", "L1"], "\(g1.running.map(\.log))")
let ra = rec("RA", start: at(14, 10, 0), end: at(14, 12, 0))
let rb = rec("RB", start: at(14, 11, 0), end: at(14, 11, 30))
let rc = rec("RC", start: at(14, 9, 0), end: at(14, 13, 0))
check("最近完成按结束时刻倒序（不是开始时刻）",
      A.activeTurns(records: [ra, rb, rc], refs: [], liveLog: nil, snapTasks: []).recent.map(\.log) == ["RC", "RA", "RB"])
// 拉回来的记录 endedAt 是拉到的时刻（晚），TurnRef 记的是真结束时刻：以 TurnRef 为准。
var fetched = rec("RF", start: at(14, 8, 0), end: now)
let gF = A.activeTurns(records: [fetched, ra], refs: [ref("RF", start: at(14, 8, 0), end: at(14, 8, 30))],
                       liveLog: nil, snapTasks: [])
check("结束时刻以 TurnRef 为准", gF.recent.map(\.log) == ["RA", "RF"] && gF.recent.last?.end == at(14, 8, 30),
      "\(gF.recent.map(\.log))")
fetched.status = "error"
check("出错的一轮红点", A.activeTurns(records: [fetched], refs: [], liveLog: nil, snapTasks: []).recent.first?.dot == .failed)
check("完成的一轮绿点", A.activeTurns(records: [ra], refs: [], liveLog: nil, snapTasks: []).recent.first?.dot == .done)

// ── ③ 上限 ──
var many: [T.Record] = []
var manySnap: [ST] = []
for i in 0 ..< 8 {
    many.append(rec("R\(i)", subs: ["s\(i)"], start: at(14, 10 + i, 0), end: at(14, 10 + i, 5)))
    manySnap.append(ST(tu: "s\(i)", st: "running"))
}
for i in 0 ..< 9 { many.append(rec("D\(i)", start: at(13, 10 + i, 0), end: at(13, 10 + i, 5))) }
let gM = A.activeTurns(records: many, refs: [], liveLog: nil, snapTasks: manySnap)
check("在跑不设上限（8 条全列）", gM.running.count == 8)
check("最近完成最多 5 条、留最新的", gM.recent.map(\.log) == ["D8", "D7", "D6", "D5", "D4"], "\(gM.recent.map(\.log))")
check("在跑超过 5 条 ⇒ 最近完成默认收起", A.recentCollapsed(running: 6) && !A.recentCollapsed(running: 5))
let refsOnly = (0 ..< 7).map { ref("F\($0)", start: at(14, $0, 0), end: at(14, $0, 10)) }
let gR = A.activeTurns(records: [], refs: refsOnly, liveLog: nil, snapTasks: nil)
check("重开 App 后只剩 TurnRef：最近完成照样留 5 条", gR.recent.count == 5 && gR.running.isEmpty)
check("只有 TurnRef 的标题是占位，不写成「后台汇报」", gR.recent.allSatisfy { $0.title == CCTurnTitle.placeholder },
      "\(gR.recent.map(\.title))")

// ── ④ 时间字 ──
let rowToday = A.Row(log: "x", title: "t", start: at(14, 21, 51), end: nil, live: false, subsRunning: 2, dot: .running)
check("今天：21:51 开始 · 已跑 38分40秒…", A.timeText(rowToday, now: at(14, 22, 30), calendar: cal) == "21:51 开始 · 已跑 39分00秒",
      A.timeText(rowToday, now: at(14, 22, 30), calendar: cal))
let rowY = A.Row(log: "y", title: "t", start: at(13, 23, 50), end: at(14, 0, 20), live: false, subsRunning: 0, dot: .done)
check("跨天：昨天 23:50 开始 · 完成于 00:20", A.timeText(rowY, now: now, calendar: cal) == "昨天 23:50 开始 · 完成于 00:20",
      A.timeText(rowY, now: now, calendar: cal))
let rowOld = A.Row(log: "z", title: "t", start: at(10, 9, 5), end: nil, live: true, subsRunning: 0, dot: .running)
check("更早：12-10 09:05", A.timeText(rowOld, now: now, calendar: cal).hasPrefix("12-10 09:05 开始 · 已跑 "),
      A.timeText(rowOld, now: now, calendar: cal))
check("状态字：主助手在跑 · N 个子助手在跑",
      A.statusText(A.Row(log: "", title: "", start: nil, end: nil, live: true, subsRunning: 2, dot: .running)) == "主助手在跑 · 2 个子助手在跑")
check("状态字：N 个子助手在跑", A.statusText(rowToday) == "2 个子助手在跑")
check("状态字：主助手在跑", A.statusText(rowOld) == "主助手在跑")

// ── ⑤ 跟角标、后台任务 tab 对得上 ──
for r in [r1, r2, r4] {
    let badge = S.entryBadge(record: r, live: false, snapTasks: snap1, lastSt: { _ in nil }).running
    let row = (g1.running + g1.recent).first { $0.log == r.log }?.subsRunning ?? 0
    check("\(r.log)：行上的数 == 角标", badge == row, "badge \(badge) row \(row)")
}
// 孙助手：a 派了 a1（只在快照里），步骤页 / 角标都算它
let snapG = run("a") + [ST(tu: "a1", st: "running", par: "a")]
let gG = A.activeTurns(records: [r1], refs: [], liveLog: nil, snapTasks: snapG)
check("孙助手按快照 par 算进去，跟角标一样",
      gG.running.first?.subsRunning == 2
      && S.entryBadge(record: r1, live: false, snapTasks: snapG, lastSt: { _ in nil }).running == 2)
// 后台任务 tab：只认快照 st == running，子助手一组（照抄 `CCSidebarRules.taskGroups` 的判据）
func sidebarSubsRunning(_ snap: [ST]?) -> Int { Set((snap ?? []).filter { $0.sub && $0.st == "running" && !$0.tu.isEmpty }.map(\.tu)).count }
let snapMix = run("a", "c", "orphan") + [ST(tu: "bgcmd", st: "running", sub: false), ST(tu: "b", st: "unknown")]
let gX = A.activeTurns(records: [r1, r2, r3, r4], refs: [], liveLog: "L3", snapTasks: snapMix)
let claimedRunning = Set(["a", "c"])
check("并集 ＋ 不知归属 == 后台任务 tab 的子助手在跑", claimedRunning.count + gX.unattributed == sidebarSubsRunning(snapMix)
      && gX.subsRunningTotal == sidebarSubsRunning(snapMix), "unattr \(gX.unattributed) total \(gX.subsRunningTotal)")
check("没有记录的那个子助手落进「不知归属」、不编进某一轮", gX.unattributed == 1)
check("后台命令不算子助手", gX.subsRunningTotal == 3)
check("不知归属的字", A.unattributedText(1) == "另有 1 个子助手在跑，本机没有派它的那一轮的记录" && A.unattributedText(0) == nil)
// 同一个子助手被两轮认领（SendMessage 恢复它的那一轮也记着它）：两行各算、跟两个角标一样，不知归属不多算
let rResume = rec("L7", subs: ["a"], start: at(14, 21, 20), end: at(14, 21, 25))
let gD = A.activeTurns(records: [r1, rResume], refs: [], liveLog: nil, snapTasks: run("a"))
check("被两轮认领：两行都在跑、不知归属 0", gD.running.count == 2 && gD.unattributed == 0)

// ── ⑥ 拿不到状态不算在跑 ──
check("没有快照 ⇒ 一个都不在跑", A.activeTurns(records: [r1, r2], refs: [], liveLog: nil, snapTasks: nil).running.isEmpty)
check("快照里 unknown（老服务端后台继续中）不算在跑",
      A.activeTurns(records: [r1], refs: [], liveLog: nil, snapTasks: [ST(tu: "a", st: "unknown")]).running.isEmpty)
check("快照里没了（bot 重启）不算在跑", A.activeTurns(records: [r1], refs: [], liveLog: nil, snapTasks: []).running.isEmpty)
check("重开 App（内存没记录、只有 TurnRef），快照里子助手在跑 ⇒ 那一轮不显示在跑、子助手进不知归属",
      { let g = A.activeTurns(records: [], refs: [ref("L1", start: at(14, 21, 0), end: at(14, 21, 5))], liveLog: nil,
                              snapTasks: run("a")); return g.running.isEmpty && g.unattributed == 1 }())
check("别的轮的子助手在跑不算这一轮", A.activeTurns(records: [r2], refs: [], liveLog: nil, snapTasks: run("a")).running.isEmpty)
check("主助手在跑但记录还没建：也算在跑、标题用快照的",
      { let g = A.activeTurns(records: [], refs: [], liveLog: "LX", liveTitle: "新活", snapTasks: []);
        return g.running.map(\.log) == ["LX"] && g.running.first?.title == "新活" }())

// ── 标题 ──
check("服务端标题优先", g1.running.first { $0.log == "L1" }?.title == "装 App")
let noTitle = rec("NT", subs: ["q"], start: at(14, 21, 0), end: at(14, 21, 1), task: "帮我看一下集群的状态。然后再说")
check("没服务端标题按截断规则兜底", A.activeTurns(records: [noTitle], refs: [], liveLog: nil, snapTasks: run("q")).running.first?.title
      == "帮我看一下集群的状态")

// ── ⑦ 读屏、角标 ──
check("读屏：在跑的任务，3 个", A.buttonA11y(3) == "在跑的任务，3 个")
check("读屏：没有在跑的", A.buttonA11y(0) == "在跑的任务，没有")
check("角标超过 9 写 9+", A.countText(10) == "9+" && A.countText(12) == "9+" && A.countText(9) == "9")
check("行读屏", A.rowA11y(rowToday, now: at(14, 22, 30), calendar: cal) == "t，2 个子助手在跑，21:51 开始 · 已跑 39分00秒")

nonisolated func fromNonisolated() -> Int {
    A.activeTurns(records: [], refs: [], liveLog: nil, snapTasks: nil).badge + A.buttonA11y(0).count * 0
}
check("从 nonisolated 上下文能用（编译过就算过）", fromNonisolated() == 0)

// 按钮角标 ＝ 在跑的子助手数（2026-12-30：hulk 3 个 swarm 成员在跑、2 个在等，本机没有派它们的那一轮，角标不出来）
let swarm = ["gpu", "infer", "train"].map { ST(tu: $0, st: "running") } + ["checker", "reader"].map { ST(tu: $0, st: "waiting") }
let gSw = A.activeTurns(records: [], refs: [], liveLog: nil, snapTasks: swarm)
check("⭐ 没有派它的那一轮的记录，角标照样是 3", gSw.badge == 3 && gSw.busy && gSw.running.isEmpty, "\(gSw.badge)")
check("⭐ 跟右上角同一个数", gSw.badge == sidebarSubsRunning(swarm))
let gOnlyWait = A.activeTurns(records: [], refs: [], liveLog: nil, snapTasks: [ST(tu: "w", st: "waiting")])
check("⭐ 只有在等的：不挂角标、图标不蓝", gOnlyWait.badge == 0 && !gOnlyWait.busy)
let gLive = A.activeTurns(records: [], refs: [], liveLog: "LX", snapTasks: [])
check("只有主助手在跑：没有数字，图标蓝", gLive.badge == 0 && gLive.busy)

print("CCActiveTurns: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
