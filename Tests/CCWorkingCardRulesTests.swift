// 「处理中」卡片纯逻辑（`CCWorkingCardRules`，Chris 12-19 21:35「你最多能显示几行，上来就给它放那么宽得了，别来回变」）。
//
// 要钉住的：
//   ① 固定行数跟此刻有几条流水无关（0 条、兜底 1/2 行、1…∞ 条都一样）；等于最多显示的条数；
//   ② 画出来的流水永远不超过固定行数（不会把卡片撑高）；
//   ③ 流水 id 按全局序号倒推、文字重复不撞；
//   ④ 兜底：没快照「…」、任务＋动作、都空「…」。
//
// 跑法：
//   mkdir -p /tmp/swtest-card && cp VoiceAgent/CloseCrab/CCWorkingCardRules.swift /tmp/swtest-card/
//   cp Tests/CCWorkingCardRulesTests.swift /tmp/swtest-card/main.swift
//   docker run --rm -v /tmp/swtest-card:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCWorkingCardRules.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond { passed += 1 } else { failed += 1; print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")") }
}
typealias R = CCWorkingCardRules

// ① 固定行数
check("固定行数 ＝ 最多显示的条数", R.reservedLines == R.maxStepLines)
check("最多显示 4 条", R.maxStepLines == 4)

// ② 任意条数下画出来的都不超过固定行数；满了以后恰好铺满
var steps: [String] = []
for n in 0 ... 12 {
    let rows = R.recentRows(steps: steps, stepSeq: n)
    check("\(n) 条流水画 ≤ 固定行数", rows.count <= R.reservedLines, "\(rows.count)")
    check("\(n) 条流水画 min(n, 4) 条", rows.count == min(n, R.maxStepLines), "\(rows.count)")
    steps.append("在跑 step\(n)")
}
for (hasSnap, task, act) in [(false, "", ""), (true, "", ""), (true, "任务", ""), (true, "", "动作"), (true, "任务", "动作")] {
    let f = R.fallbackLines(hasSnapshot: hasSnap, task: task, act: act)
    check("兜底 \(hasSnap)/\(task)/\(act) ≤ 固定行数", !f.isEmpty && f.count <= R.reservedLines)
}

// ③ id：本地只留最近 4 条但 stepSeq 记着一共来过几条
let tail = R.recentRows(steps: ["a", "b", "c", "d"], stepSeq: 10)
check("id 按全局序号倒推", tail.map(\.id) == [6, 7, 8, 9], "\(tail.map(\.id))")
check("文字按原顺序、最新在最后", tail.map(\.text) == ["a", "b", "c", "d"])
let more = R.recentRows(steps: ["a", "b", "c", "d", "e", "f"], stepSeq: 6)
check("超过 4 条只取最后 4 条", more.map(\.text) == ["c", "d", "e", "f"] && more.map(\.id) == [2, 3, 4, 5])
let dup = R.recentRows(steps: ["在跑 git status", "在跑 git status"], stepSeq: 2)
check("同一句重复出现 id 不撞", Set(dup.map(\.id)).count == 2)
check("空流水画空", R.recentRows(steps: [], stepSeq: 7).isEmpty)

// ④ 兜底
check("没快照 ⇒ …", R.fallbackLines(hasSnapshot: false, task: "任务", act: "动作") == ["…"])
check("任务＋动作两行", R.fallbackLines(hasSnapshot: true, task: "任务", act: "动作") == ["任务", "动作"])
check("只有动作", R.fallbackLines(hasSnapshot: true, task: "", act: "动作") == ["动作"])
check("都空 ⇒ …", R.fallbackLines(hasSnapshot: true, task: "", act: "") == ["…"])

print("CCWorkingCardRules: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
