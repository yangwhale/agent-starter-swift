// 步骤详情页顶上那排 tab 的纯逻辑（`CCStepsTabs`，2026-12-15）：子助手不再分层推页面，展平成一排 tab。
//
// 要钉住的：
//   ① 没有子 agent ⇒ 没有 tab（不画 tab 栏）；有 ⇒ 第一个永远是「主助手」；
//   ② 编号表示属于谁：主助手派的 1、2、3（按主页卡片顺序），孙助手 1.1、1.2，再往下 1.1.1；
//   ③ 排列按出现先后（派活那一行的序号）往后排：后派的孙助手排在已有的兄弟后面，不插到中间；
//   ④ 父亲对不上 / 成环的不丢，接着往后编号；同一把钥匙只出一次；
//   ⑤ 描述为空从快照 `what` 补，再空写「子助手」；
//   ⑥ 选中的 tab 没了回主助手；
//   ⑦ 状态点跟卡片同一套规则（后台跑完 ⇒ 完成）、主助手按结局；步数取快照和本地数的大者；
//   ⑧ 用 12-14 06:35 那一轮的真实形状（甲乙丙三个后台子助手）走一遍。
//   ⑩ 回复气泡上「步骤」图标的角标（12-15）：一轮结束后子助手还在跑才画蓝底数字，绝不误显示成在跑。
//   ⑪ 角标和步骤页同一套归属（12-14 16:13 / 16:24 真实数据）：这一轮没派过的子助手不出 tab、不进计数、不画卡片。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCTurnSteps.swift VoiceAgent/CloseCrab/CCTermLines.swift VoiceAgent/CloseCrab/CCStepsTabs.swift /tmp/swtest/
//   cp Tests/CCStepsTabsTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCTurnSteps.swift CCTermLines.swift CCStepsTabs.swift main.swift -o t && ./t'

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
typealias S = CCStepsTabs

/// 按顺序喂实时包，建一轮的记录。
func record(_ packets: [T.Packet]) -> T.Record {
    var r = T.Record(log: "L")
    var n = 0
    for var p in packets {
        p.log = "L"
        p.n = n
        n += p.lines.count
        r.ingest(p)
    }
    return r
}

func texts(_ tabs: [S.Tab]) -> [String] { tabs.map(\.text) }

// ── ① 没有子 agent 没有 tab ──
check("没有记录 ⇒ 没有 tab", S.tabs(nil).isEmpty)
let plain = record([T.Packet(lines: ["⚡ Bash: `ls`", "   ↳ a", "💬 好了"])])
check("一轮里没有子 agent ⇒ 没有 tab（不画 tab 栏）", S.tabs(plain).isEmpty)

// ── ② ③ 编号与排列 ──
// 主助手先派 A（序号 1）、B（序号 2）；A 在序号 4 派了 A1；主助手在序号 5 派了 C；A 在序号 7 又派了 A2。
let nested = record([
    T.Packet(lines: ["⚡ Bash: `date`"]),                                                    // 0
    T.Packet(lines: ["🤖 Agent: 甲：看系统状态"], spawn: [T.Spawn(sub: "A", desc: "甲：看系统状态", bg: true, at: 1)]), // 1
    T.Packet(lines: ["🤖 Agent: 乙：看代码仓库"], spawn: [T.Spawn(sub: "B", desc: "乙：看代码仓库", at: 2)]),            // 2
    T.Packet(sub: "A", lines: ["⚡ Bash: `uptime`"]),                                        // 3
    T.Packet(sub: "A", lines: ["🤖 Agent: 查日志"], spawn: [T.Spawn(sub: "A1", desc: "查日志", par: "A", at: 4)]),       // 4
    T.Packet(lines: ["🤖 Agent: 丙：数 bot"], spawn: [T.Spawn(sub: "C", desc: "丙：数 bot", at: 5)]),                    // 5
    T.Packet(sub: "A1", lines: ["⚡ Bash: `tail log`"]),                                     // 6
    T.Packet(sub: "A", lines: ["🤖 Agent: 查磁盘"], spawn: [T.Spawn(sub: "A2", desc: "查磁盘", par: "A", at: 7)]),       // 7
    T.Packet(sub: "A1", lines: ["🤖 Agent: 更深一层"], spawn: [T.Spawn(sub: "A11", desc: "更深一层", par: "A1", at: 8)]), // 8
])
let nt = S.tabs(nested)
check("第一个是主助手", nt.first?.sub == "" && nt.first?.text == "主助手" && nt.first?.depth == 0)
check("全部展平、按出现先后往后排", nt.map(\.sub) == ["", "A", "B", "A1", "C", "A2", "A11"], "\(nt.map(\.sub))")
check("编号表示属于谁", nt.map(\.label) == ["", "1", "2", "1.1", "3", "1.2", "1.1.1"], "\(nt.map(\.label))")
check("层级", nt.map(\.depth) == [0, 1, 1, 2, 1, 2, 3])
check("tab 上的字：编号＋描述", texts(nt)[1] == "1 甲：看系统状态" && texts(nt)[3] == "1.1 查日志")
check("id 唯一", Set(nt.map(\.id)).count == nt.count)

// 后来又派了一个：加在最后，前面的 tab 一个都不动（正看着的不会被挤走）
var grown = nested
grown.ingest(T.Packet(log: "L", n: 9, sub: "B", lines: ["🤖 Agent: 乙的帮手"],
                      spawn: [T.Spawn(sub: "B1", desc: "乙的帮手", par: "B", at: 9)]))
let gt = S.tabs(grown)
check("新派出的加在最后", gt.map(\.sub) == nt.map(\.sub) + ["B1"] && gt.last?.label == "2.1", "\(gt.map(\.label))")

// 实时包里的位置丢了（at 为 nil）：看它自己的第一行；都没有排最后、按派出先后
let noAt = record([
    T.Packet(lines: ["🤖 Agent: x", "🤖 Agent: y"], spawn: [T.Spawn(sub: "X", desc: "x"), T.Spawn(sub: "Y", desc: "y")]),
    T.Packet(sub: "Y", lines: ["⚡ Bash: `y`"]),
])
check("没有位置：有步骤的按第一行排、没步骤的排最后", S.tabs(noAt).map(\.sub) == ["", "Y", "X"], "\(S.tabs(noAt).map(\.sub))")
check("没有位置：编号仍按主页卡片顺序", S.tabs(noAt).map(\.label) == ["", "2", "1"], "\(S.tabs(noAt).map(\.label))")

// ── ④ 对不上的不丢 ──
var orphan = T.Record(log: "L")
orphan.mergeSpawns([T.Spawn(sub: "P", desc: "有父亲但父亲不在", par: "ZZZ", at: 3)])
orphan.ingest(T.Packet(log: "L", n: 0, sub: "Q", lines: ["⚡ Bash: `q`"]))   // 只有步骤、不知道谁派的
let ot = S.tabs(orphan)
check("父亲不在的当主助手派的、不丢", ot.contains { $0.sub == "P" && $0.depth == 1 })
check("只有步骤、这一轮没派过的不出 tab（12-14 16:13：宁可不显示，不挂到无关的轮次上）", !ot.contains { $0.sub == "Q" })
check("编号不撞", Set(ot.map(\.label)).count == ot.count, "\(ot.map(\.label))")

var cyc = T.Record(log: "L")
cyc.mergeSpawns([T.Spawn(sub: "a", desc: "a", par: "b", at: 1), T.Spawn(sub: "b", desc: "b", par: "a", at: 2)])
let ct = S.tabs(cyc)
check("成环的也补上、不死循环", Set(ct.map(\.sub)) == ["", "a", "b"] && ct.count == 3, "\(ct.map(\.sub))")

// ── ⑤ 描述兜底 ──
let blank = record([T.Packet(lines: ["🤖 Agent: "], spawn: [T.Spawn(sub: "K", at: 0)])])
check("描述空 ⇒ 从快照 what 补", S.tabs(blank, whatOf: { $0 == "K" ? "快照里的描述" : nil })[1].title == "快照里的描述")
check("都空 ⇒「子助手」", S.tabs(blank)[1].title == "子助手")

// ── ⑥ 选中的没了回主助手 ──
check("还在就保持", S.resolve("A1", in: nt) == "A1")
check("不在了回主助手", S.resolve("gone", in: nt) == "")
check("没有 tab 时就是主助手", S.resolve("A", in: []) == "")

// ── ⑦ 状态点 / 步数 ──
check("在跑", S.dot(st: "running", bg: false, turnOver: false) == .running)
check("后台继续中也算在跑", S.dot(st: "running", bg: true, turnOver: true) == .running)
check("后台跑完 ⇒ 完成", S.dot(st: "completed", bg: true, turnOver: true) == .done)
check("失败 ⇒ 出错", S.dot(st: "failed", bg: false, turnOver: true) == .failed)
check("被停 ⇒ 中断", S.dot(st: "killed", bg: true, turnOver: true) == .paused)
check("一轮结束还不知道 ⇒ 不明", S.dot(st: nil, bg: false, turnOver: true) == .unknown)
check("一轮还在跑、快照里还没它 ⇒ 在跑", S.dot(st: nil, bg: false, turnOver: false) == .running)
check("主助手：在跑", S.mainDot(status: "", live: true) == .running)
check("主助手：完成", S.mainDot(status: "done", live: false) == .done && S.mainDot(status: "", live: false) == .done)
check("主助手：出错", S.mainDot(status: "error", live: false) == .failed)
check("主助手：被打断", S.mainDot(status: "interrupted", live: false) == .paused)
check("步数：快照旧了信本地", S.steps(jobN: 1, counted: 4) == 4)
check("步数：本地漏收信快照", S.steps(jobN: 6, counted: 4) == 6)
check("步数：没快照用本地", S.steps(jobN: nil, counted: 3) == 3)
let tl = S.tally([.running, .done, .done, .failed, .unknown, .paused])
check("计数：每个桶", tl.running == 1 && tl.done == 2 && tl.failed == 1 && tl.unknown == 1 && tl.paused == 1)
check("计数：加起来等于总数", tl.total == 6)
check("计数文字：0 的出错/中断/不明不写", S.tallyText([.running, .running, .done]) == "3 个子助手 · 2 在跑 · 1 完成")
check("计数文字：在跑完成为 0 也写", S.tallyText([.failed]) == "1 个子助手 · 0 在跑 · 0 完成 · 1 出错")
check("计数文字：中断与不明单列", S.tallyText([.paused, .unknown]) == "2 个子助手 · 0 在跑 · 0 完成 · 1 中断 · 1 状态不明")
// 所有状态组合：桶加起来恒等于总数（`st` 取服务端可能发的全部值 × 后台 × 一轮结束没有）
let sts: [String?] = [nil, "running", "completed", "failed", "unknown", "killed", "stopped", "interrupted", "新状态"]
var allDots: [S.Dot] = []
for st in sts { for bg in [false, true] { for over in [false, true] { allDots.append(S.dot(st: st, bg: bg, turnOver: over)) } } }
check("全组合：桶加起来等于总数", S.tally(allDots).total == allDots.count && allDots.count == 36)
check("截断：短的不动", S.clip("甲：看系统状态") == "甲：看系统状态")
check("截断：长的按宽度截、带省略号", S.clip(String(repeating: "长", count: 30)) == String(repeating: "长", count: 11) + "…")
check("截断：结果不超宽", CCTermLines.width(S.clip(String(repeating: "ab长", count: 20))) <= 24)

// ── ⑧ 真实形状：12-14 06:35 那一轮（YwlqEB1b…），甲乙丙三个后台子助手 ──
// 主助手派完三个就结束了；三个子助手的步骤在那一轮结束后接着来（服务端记回那一轮）。
let real = record([
    T.Packet(lines: ["🤖 Agent: 甲：看系统状态"],
             spawn: [T.Spawn(sub: "EPEvgG6Tmbk2", desc: "甲：看系统状态", bg: true, kind: "general-purpose", at: 0)]),
    T.Packet(lines: ["🤖 Agent: 乙：看代码仓库"],
             spawn: [T.Spawn(sub: "woCuo2NFDvjx", desc: "乙：看代码仓库", bg: true, kind: "general-purpose", at: 1)]),
    T.Packet(lines: ["🤖 Agent: 丙：数 bot 日志"],
             spawn: [T.Spawn(sub: "38NWmUbbeRhA", desc: "丙：数 bot 日志", bg: true, kind: "general-purpose", at: 2)]),
    T.Packet(lines: ["💬 三个子助手已经派出去了，在后台跑，大概一分钟。"]),
    T.Packet(sub: "EPEvgG6Tmbk2", lines: ["⚡ Bash: `sleep 8; date`"]),
    T.Packet(sub: "woCuo2NFDvjx", lines: ["⚡ Bash: `sleep 5; wc -l ~/agent-starter-swift`"]),
    T.Packet(sub: "38NWmUbbeRhA", lines: ["⚡ Bash: `sleep 6; grep -c x bot.log`"]),
    T.Packet(sub: "EPEvgG6Tmbk2", lines: ["   ↳ Mon Dec 14", "⚡ Bash: `uptime`", "   ↳ up 3 days", "⚡ Bash: `false`", "   ↳ Exit code 1"]),
])
let rt = S.tabs(real)
check("真实形状：主助手＋甲乙丙", texts(rt) == ["主助手", "1 甲：看系统状态", "2 乙：看代码仓库", "3 丙：数 bot 日志"], "\(texts(rt))")
// 那张截图里的「后台继续中 · 1 步」：快照停在 n=1，本地已经数到 3
check("真实形状：甲的步数跟着本地涨（快照停在 1）",
      S.steps(jobN: 1, counted: real.toolCount(sub: "EPEvgG6Tmbk2")) == 3)
check("真实形状：服务端发了完成 ⇒ 点变完成",
      S.dot(st: "completed", bg: true, turnOver: true) == .done)

// ⑨ 计数回归（12-15 Chris 截图「3 个子助手 · 0 在跑 · 0 完成」，两个数从来不变）：
// 同一轮甲乙丙三个后台子助手，按服务端快照 `tasks[].st` / `tasks[].bg` 和「这一轮结束没有」算状态点再计数。
func realTally(_ st: [String?], over: Bool) -> String {
    S.tallyText(st.map { S.dot(st: $0, bg: true, turnOver: over) })
}
check("回归：一轮还在跑，三个都在跑", realTally(["running", "running", "running"], over: false) == "3 个子助手 · 3 在跑 · 0 完成")
check("回归：一轮结束，老服务端标 unknown ⇒ 后台继续中算在跑（原来 0 在跑 0 完成）",
      realTally(["unknown", "unknown", "unknown"], over: true) == "3 个子助手 · 3 在跑 · 0 完成")
check("回归：新服务端一轮结束后保持 running ⇒ 在跑", realTally(["running", "running", "running"], over: true) == "3 个子助手 · 3 在跑 · 0 完成")
check("回归：甲跑完（task_notification ⇒ completed），计数跟着变",
      realTally(["completed", "running", "running"], over: true) == "3 个子助手 · 2 在跑 · 1 完成")
check("回归：三个都跑完", realTally(["completed", "completed", "completed"], over: true) == "3 个子助手 · 0 在跑 · 3 完成")
check("回归：快照换轮后手上没它（nil）也进桶、不丢", S.tally([nil, nil, "completed"].map { S.dot(st: $0, bg: true, turnOver: true) }).total == 3)

// ⑩ 回复气泡上「步骤」图标的角标（12-15，Chris：「子助手在工作就等于主助手在工作」）。
// 一轮派了甲乙丙三个后台子助手（钥匙 a / b / c），丙又派了孙助手 c1。
let three = record([T.Packet(lines: ["⚡ Agent: 甲", "⚡ Agent: 乙", "⚡ Agent: 丙"],
                             spawn: [T.Spawn(sub: "a", desc: "甲", bg: true), T.Spawn(sub: "b", desc: "乙", bg: true),
                                     T.Spawn(sub: "c", desc: "丙", bg: true)])])
typealias ST = S.SnapTask
func st(_ m: [String: String]) -> (String) -> String? { { m[$0] } }
let allRun: [ST] = [ST(tu: "a", st: "running"), ST(tu: "b", st: "running"), ST(tu: "c", st: "running")]

let b1 = S.entryBadge(record: three, live: false, snapTasks: allRun, lastSt: st(["a": "running", "b": "running", "c": "running"]))
check("一轮结束、三个还在跑 ⇒ 角标 3", b1.busy && b1.running == 3 && b1.countText == "3" && !b1.redDot, "\(b1)")
check("读屏：「步骤，3 个子助手还在运行」", S.entryA11y(b1, idle: "x") == "步骤，3 个子助手还在运行")

let b2 = S.entryBadge(record: three, live: false,
                      snapTasks: [ST(tu: "a", st: "completed"), ST(tu: "b", st: "running"), ST(tu: "c", st: "running")],
                      lastSt: st(["a": "completed", "b": "running", "c": "running"]))
check("甲跑完 ⇒ 角标 2", b2.running == 2 && b2.countText == "2")

let doneAll: [ST] = [ST(tu: "a", st: "completed"), ST(tu: "b", st: "completed"), ST(tu: "c", st: "completed")]
let b3 = S.entryBadge(record: three, live: false, snapTasks: doneAll, lastSt: st(["a": "completed", "b": "completed", "c": "completed"]))
check("全部完成 ⇒ 不画角标、没红点、图标回灰", b3 == .none, "\(b3)")
check("全部完成读屏照旧", S.entryA11y(b3, idle: "查看这一轮的过程") == "查看这一轮的过程")

let b4 = S.entryBadge(record: three, live: false,
                      snapTasks: [ST(tu: "a", st: "failed"), ST(tu: "b", st: "completed"), ST(tu: "c", st: "interrupted")],
                      lastSt: st(["a": "failed", "b": "completed", "c": "interrupted"]))
check("有出错 / 中断、全部结束 ⇒ 静态红点、没数字", !b4.busy && b4.redDot && b4.failed == 2, "\(b4)")
check("红点读屏", S.entryA11y(b4, idle: "x") == "步骤，有子助手出错或中断")
check("看过之后红点灭", !S.entryBadge(record: three, live: false, snapTasks: doneAll,
                                  lastSt: st(["a": "failed", "b": "completed", "c": "interrupted"]), seenFailed: 2).redDot)
check("看过之后又新出一个错 ⇒ 红点再亮", S.entryBadge(record: three, live: false, snapTasks: doneAll,
                                  lastSt: st(["a": "failed", "b": "failed", "c": "interrupted"]), seenFailed: 2).redDot)
let b5 = S.entryBadge(record: three, live: false,
                      snapTasks: [ST(tu: "a", st: "failed"), ST(tu: "b", st: "running"), ST(tu: "c", st: "completed")],
                      lastSt: st(["a": "failed", "b": "running", "c": "completed"]))
check("有出错但还有一个在跑 ⇒ 蓝角标 1、不出红点", b5.running == 1 && !b5.redDot && b5.failed == 1, "\(b5)")

check("老一轮拿不到记录 ⇒ 不画", S.entryBadge(record: nil, live: false, snapTasks: allRun, lastSt: st([:])) == .none)
check("没派过子助手的一轮 ⇒ 不画（快照里别人在跑也不算）",
      S.entryBadge(record: plain, live: false, snapTasks: allRun, lastSt: st([:])) == .none)
check("主助手还在跑 ⇒ 不画（交给处理中卡片）",
      S.entryBadge(record: three, live: true, snapTasks: allRun, lastSt: st(["a": "running"])) == .none)
check("主助手还在跑、子助手出错 ⇒ 也不画红点",
      S.entryBadge(record: three, live: true, snapTasks: doneAll, lastSt: st(["a": "failed"])) == .none)

// 绝不误显示成「在跑」：只认此刻快照
check("没有快照（断线）⇒ 0 在跑，哪怕旧记录说 running",
      !S.entryBadge(record: three, live: false, snapTasks: nil, lastSt: st(["a": "running", "b": "running", "c": "running"])).busy)
check("快照里已经没有它们（bot 重启过）⇒ 不算在跑",
      !S.entryBadge(record: three, live: false, snapTasks: [], lastSt: st(["a": "running", "b": "running", "c": "running"])).busy)
check("老服务端一轮结束标 unknown（后台）⇒ 不算在跑、也不算出错",
      S.entryBadge(record: three, live: false,
                   snapTasks: [ST(tu: "a", st: "unknown"), ST(tu: "b", st: "unknown"), ST(tu: "c", st: "unknown")],
                   lastSt: st(["a": "unknown", "b": "unknown", "c": "unknown"])) == .none)
check("快照里在跑的是别的轮的子助手 ⇒ 不算到这一轮",
      S.entryBadge(record: three, live: false, snapTasks: [ST(tu: "zz", st: "running")], lastSt: st([:])) == .none)

// 孙助手：一轮结束后丙才派 c1，记录里还没有，快照里 par = c
let b6 = S.entryBadge(record: three, live: false,
                      snapTasks: doneAll.dropLast() + [ST(tu: "c", st: "completed"), ST(tu: "c1", st: "running", par: "c"),
                                                       ST(tu: "c11", st: "running", par: "c1")],
                      lastSt: st([:]))
check("孙助手、曾孙助手还在跑也算这一轮的（父亲跑完了也算）", b6.running == 2, "\(b6)")
check("后台命令（sub=false）挂在子助手下也不算子助手",
      S.entryBadge(record: three, live: false, snapTasks: doneAll + [ST(tu: "x", st: "running", sub: false, par: "a")],
                   lastSt: st([:])) == .none)
// 换轮：新一轮的快照把上一轮还在跑的后台子助手接过来（log 变了、tu 不变），上一轮的角标照样亮
let next = record([T.Packet(lines: ["⚡ Bash: `ls`"])])
let carried: [ST] = [ST(tu: "b", st: "running")]
check("换轮后上一轮的角标照样按 tu 认", S.entryBadge(record: three, live: false, snapTasks: carried, lastSt: st([:])).running == 1)
check("换轮后新一轮不把接过来的算成自己的", S.entryBadge(record: next, live: false, snapTasks: carried, lastSt: st([:])) == .none)

let many = record([T.Packet(lines: ["⚡ Agent"], spawn: (0..<12).map { T.Spawn(sub: "s\($0)", bg: true) })])
let b7 = S.entryBadge(record: many, live: false, snapTasks: (0..<12).map { ST(tu: "s\($0)", st: "running") }, lastSt: st([:]))
check("超过 9 个写「9+」", b7.running == 12 && b7.countText == "9+")

// 呼吸：周期 1.5 秒、幅度克制
let br0 = S.breath(at: 0), brHalf = S.breath(at: 0.75), br1 = S.breath(at: 1.5)
check("呼吸周期 1.5 秒（回到起点）", abs(br0.scale - br1.scale) < 1e-9 && abs(br0.opacity - br1.opacity) < 1e-9)
check("半周期最大", brHalf.scale > br0.scale + 0.3 && brHalf.opacity < br0.opacity)
var lo = 9.0, hi = 0.0, olo = 9.0, ohi = 0.0
for i in 0..<300 {
    let b = S.breath(at: Double(i) * 0.01 - 1)
    lo = min(lo, b.scale); hi = max(hi, b.scale); olo = min(olo, b.opacity); ohi = max(ohi, b.opacity)
}
check("缩放在 1.0–1.35 之间（克制）", lo >= 1.0 - 1e-9 && hi <= 1.35 + 1e-9, "\(lo)…\(hi)")
check("透明度在 0.1–0.35 之间、不全透明也不刺眼", olo >= 0.1 - 1e-9 && ohi <= 0.35 + 1e-9, "\(olo)…\(ohi)")

// ⑪ 角标和步骤页同一套归属（12-14 16:13 / 16:24 Chris 截图，真实数据）。
// 16:11 那一轮（aY8oDviY8BYHjMkRoNI4）只派了「用户消息支持选中复制」（NmXabtXrzsUA）；老服务端重启后认不出
// 16:04 派的那个（iqw9zBEMiiJT，16:06 被 SendMessage 恢复），把它的步骤记进了这一轮。快照里它的钥匙是
// SendMessage 那次调用的（kucmhFb46RQC）。原来：角标 1、步骤页「2 个子助手 · 2 在跑」、多一个 tab。
let r1611 = record([
    T.Packet(lines: ["💬 你说得对，自己发的消息也应该能选中、能复制。", "🤖 Agent: 用户消息支持选中复制"],
             spawn: [T.Spawn(sub: "NmXabtXrzsUA", desc: "用户消息支持选中复制", bg: true, kind: "general-purpose", at: 1)]),
    T.Packet(sub: "iqw9zBEMiiJT", lines: ["⚡ Bash: `cd ~/CloseCrab && sed -n 900,1120p closecrab/workers/claude_code.py`", "   ↳ async with self._lock:"]),
    T.Packet(sub: "NmXabtXrzsUA", lines: ["⚡ Bash: `cd ~/agent-starter-swift && git status --short`"]),
])
let snap1611: [ST] = [ST(tu: "kucmhFb46RQC", st: "running"), ST(tu: "NmXabtXrzsUA", st: "running")]
let tabs1611 = S.tabs(r1611, snapTasks: snap1611)
let badge1611 = S.entryBadge(record: r1611, live: false, snapTasks: snap1611, lastSt: st([:]))
let tally1611 = S.tallyText(tabs1611.dropFirst().map { t in
    S.dot(st: snap1611.first { $0.tu == t.sub }?.st, bg: r1611.spawn(t.sub)?.bg == true, turnOver: true) })
check("16:11：步骤页只有这一轮派的那一个", tabs1611.map(\.sub) == ["", "NmXabtXrzsUA"], "\(tabs1611.map(\.sub))")
check("16:11：计数「1 个子助手 · 1 在跑」", tally1611 == "1 个子助手 · 1 在跑 · 0 完成", tally1611)
check("16:11：角标跟步骤页同一个数", badge1611.running == 1 && S.members(r1611, snapTasks: snap1611) == ["NmXabtXrzsUA"])
check("16:11：别的轮的子助手的行不画进主助手页",
      !r1611.items(for: "").contains { if case let .card(c) = $0 { return c.sub == "iqw9zBEMiiJT" }; return false })

// 16:23 那一轮（jjb66F9dT6TOPPxdWDQu）只调了一次 SendMessage、没派子助手；老服务端把我（iqw9zBEMiiJT）的 Bash
// 和字体助手（NeAJeovMYJsP，16:15 派的那一轮被通知轮顶掉、服务端没记上）的 Write 记了进来。
// 原来：「2 个子助手 · 0 在跑 · 0 完成 · 2 状态不明」、两张「Agent(子助手)」。
let r1623 = record([
    T.Packet(lines: ["📨 SendMessage: ade650ce790b720ea", "   ↳ {\"success\":true}"]),
    T.Packet(sub: "iqw9zBEMiiJT", lines: ["⚡ Bash: `cd ~/.claude/closecrab/jarvis && grep -n Live bot.log`"]),
    T.Packet(sub: "NeAJeovMYJsP", lines: ["✏️ Write: `~/agent-starter-swift/VoiceAgent/CloseCrab/CCTypography.swift`"]),
    T.Packet(lines: ["💬 对，这个问题还没修好。"]),
])
check("16:23：没派子助手 ⇒ 没有 tab、不造「Agent(子助手)」", S.tabs(r1623, snapTasks: []).isEmpty)
check("16:23：角标也没有", S.entryBadge(record: r1623, live: false, snapTasks: [], lastSt: st([:])) == .none)
check("16:23：主助手页只有自己的行", r1623.items(for: "").count == 3, "\(r1623.items(for: ""))")

// 孙助手记录里还没有、快照里有（父亲是这一轮的）：步骤页和角标都算上，两边一样多
let snapG: [ST] = [ST(tu: "a", st: "completed"), ST(tu: "b", st: "completed"), ST(tu: "c", st: "running"),
                   ST(tu: "c1", st: "running", par: "c"), ST(tu: "x", st: "running", sub: false, par: "a")]
let tabsG = S.tabs(three, snapTasks: snapG)
let runG = tabsG.dropFirst().filter { t in snapG.first { $0.tu == t.sub }?.st == "running" }.count
check("快照里的孙助手进 tab（编号 3.1）、后台命令不进", tabsG.map(\.sub) == ["", "a", "b", "c", "c1"]
      && tabsG.last?.label == "3.1", "\(tabsG.map(\.sub)) \(tabsG.map(\.label))")
check("孙助手：步骤页在跑的个数 == 角标", runG == 2
      && S.entryBadge(record: three, live: false, snapTasks: snapG, lastSt: st([:])).running == runG)

nonisolated func badgeFromNonisolated() -> Int {
    S.entryBadge(record: nil, live: false, snapTasks: nil, lastSt: { _ in nil }).running + Int(S.breath(at: 0).scale)
}
check("角标从 nonisolated 上下文能用（编译过就算过）", badgeFromNonisolated() == 1)

nonisolated func fromNonisolated() -> Int {
    S.tabs(nil).count + (S.dot(st: nil, bg: false, turnOver: false) == .running ? 1 : 0) + S.resolve("", in: []).count
}
check("从 nonisolated 上下文能用（编译过就算过）", fromNonisolated() == 1)

// 重装过 App：那一轮从服务端拉回来不带 spawns，按快照补上才有它的 tab（2026-12-30）
var pulled = CCTurnSteps.Record(log: "S1")
_ = pulled.ingest(.init(log: "S1", n: 0, lines: ["🔧 Bash: `ls`"]))
check("补之前：没有它的 tab，选中退回主助手", S.resolve("gpu", in: S.tabs(pulled)) == "")
pulled.mergeSpawns([.init(sub: "gpu", desc: "gpu", bg: true)])
check("⭐ 补上以后能选中它", S.resolve("gpu", in: S.tabs(pulled)) == "gpu")

// 在等人点名（2026-12-30）
check("⭐ 在等的点", S.dot(st: "waiting", bg: true, turnOver: true) == .waiting)
check("⭐ 在等单独一桶，不进在跑也不进完成",
      S.tallyText([.running, .waiting, .waiting, .done]) == "4 个子助手 · 1 在跑 · 2 在等 · 1 完成")
check("没人在等：字跟原来一样", S.tallyText([.running, .done]) == "2 个子助手 · 1 在跑 · 1 完成")
check("⭐ 在等的不算进角标的在跑", S.runningNow([ST(tu: "w", st: "waiting"), ST(tu: "a", st: "running")]) == ["a"])

print("CCStepsTabs: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
