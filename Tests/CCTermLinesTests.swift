// 步骤详情页「终端」那块的纯逻辑（`CCTermLines`，2026-12-14 晚）：服务端步骤行 → Claude Code TUI 的写法。
//
// 要钉住的：
//   ① 工具名和参数照 CLI 2.1.280 的 userFacingName：Edit→Update、Grep/Glob→Search(pattern: "x", path: "y")、
//      WebFetch→Fetch、WebSearch→Web Search、MCP→「服务器 - 工具 (MCP)」、Agent 按类型名；家目录换 ~；
//   ② 结果配工具：一个结果配最早那个还没结果的工具、并排两个工具两个结果按先后、卡片吃掉它那份结果不画、
//      省略行之后不再往前配、配不上的单独画；状态（没结果 / 成功 / 出错）；
//   ③ 出错认法：Exit code N、<tool_use_error> 壳去掉、普通输出不算错；
//   ④ 折叠照 CLI b()：留 3 行、只多 1 行不折、按宽度软折、中文两格；「… +N lines」单复数；
//   ⑤ 节拍：转圈 12 帧 120 ms、圆点 600 ms。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCTurnSteps.swift VoiceAgent/CloseCrab/CCTermLines.swift /tmp/swtest/
//   cp Tests/CCTermLinesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCTurnSteps.swift CCTermLines.swift main.swift -o t && ./t'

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

typealias L = CCTermLines
typealias T = CCTurnSteps

func d(_ line: String) -> (String, String, String) {
    guard case let .tool(_, name, body) = T.kind(line) else { return ("?", "?", "?") }
    let r = L.display(name: name, body: body)
    return (r.name, r.args, r.note)
}

// ① 名字和参数 —— 左边是服务端 format_step 的真实格式
check("Bash", d("⚡ Bash: `sleep 4; date`") == ("Bash", "sleep 4; date", ""))
check("Read 换 ~", d("📖 Read: `/home/chrisya/CloseCrab/bot.py`") == ("Read", "~/CloseCrab/bot.py", ""))
check("Write", d("✏️ Write: `/tmp/a.txt`") == ("Write", "/tmp/a.txt", ""))
check("Edit → Update，行数放括号后", d("✏️ Edit: `/Users/chris/a.swift` (3→5 行)") == ("Update", "~/a.swift", "(3→5 行)"))
check("Grep → Search", d("🔍 Grep: /NavigationStack/") == ("Search", "pattern: \"NavigationStack\"", ""))
check("Grep 带路径", d("🔍 Grep: /a/b/ in /home/u/repo") == ("Search", "pattern: \"a/b\", path: \"~/repo\"", ""),
      "\(d("🔍 Grep: /a/b/ in /home/u/repo"))")
check("Glob → Search", d("🔍 Glob: **/*.swift in /home/u/x") == ("Search", "pattern: \"**/*.swift\", path: \"~/x\"", "")
    && d("🔍 Glob: *.md") == ("Search", "pattern: \"*.md\"", ""))
check("Agent", d("🤖 Agent: 查导航结构") == ("Agent", "查导航结构", ""))
check("WebFetch / WebSearch", d("🌐 WebFetch: https://x.y") == ("Fetch", "https://x.y", "")
    && d("🌐 WebSearch: tpu v7") == ("Web Search", "tpu v7", ""))
check("MCP", d("🔧 mcp__wiki__wiki_query: query=x") == ("wiki - wiki_query (MCP)", "query=x", ""))
check("别的工具原样", d("🔧 TodoRead") == ("TodoRead", "", "") && d("🎯 Skill: skill=x") == ("Skill", "skill=x", ""))
check("Agent 类型名（CLI lln）", L.agentName(kind: "") == "Agent" && L.agentName(kind: "general-purpose") == "Agent"
    && L.agentName(kind: "worker") == "Agent" && L.agentName(kind: "Explore") == "Explore")
check("~ 只换家目录开头", L.tilde("/home/a") == "~" && L.tilde("/homework/a") == "/homework/a"
    && L.tilde("/x/home/a/b") == "/x/home/a/b" && L.tilde("/Users/c/d") == "~/d")

// ② 配对
func row(_ i: Int, _ t: String) -> T.Item { .line(T.Row(idx: i, text: t, sub: "")) }
let e1 = L.entries([row(0, "⚡ Bash: `ls`"), row(1, "   ↳ a.txt"), row(2, "💬 [casually] 好了")], spawned: [])
check("工具＋结果合成一项", e1.count == 2)
if case let .tool(_, n, a, _, st, res) = e1[0] {
    check("成功：绿点、结果挂上", n == "Bash" && a == "ls" && st == .ok && res?.text == "a.txt" && res?.idx == 1)
} else { check("第一项是工具", false) }
if case let .say(_, t) = e1[1] { check("说的话去语气标签", t == "好了", t) } else { check("第二项是说的话", false) }

let e2 = L.entries([row(0, "⚡ Bash: `a`"), row(1, "⚡ Bash: `b`"), row(2, "   ↳ A"), row(3, "   ↳ Exit code 1")], spawned: [])
if case let .tool(_, _, _, _, s0, r0) = e2[0], case let .tool(_, _, _, _, s1, r1) = e2[1] {
    check("并排两个按先后配", r0?.text == "A" && s0 == .ok && r1?.text == "Exit code 1" && s1 == .failed && e2.count == 2)
} else { check("并排两个工具", false) }

let e3 = L.entries([row(0, "⚡ Bash: `a`")], spawned: [])
if case let .tool(_, _, _, _, st, res) = e3[0] { check("没结果＝pending", st == .pending && res == nil) }

let spawn = T.Spawn(sub: "S1", desc: "查", at: 0)
let e4 = L.entries([.card(spawn), row(1, "⚡ Bash: `x`"), row(2, "   ↳ 子 agent 的总结"), row(3, "   ↳ x 的输出")], spawned: ["S1"])
check("卡片吃掉它那份结果", e4.count == 2)
if case let .tool(_, _, _, _, _, res) = e4[1] { check("后面的工具配到自己的结果", res?.text == "x 的输出") }
let e4b = L.entries([.card(T.Spawn(sub: "U", at: 5)), row(1, "⚡ Bash: `x`"), row(2, "   ↳ out")], spawned: [])
if case let .tool(_, _, _, _, _, res) = e4b[1] { check("补出来的卡片不排队", res?.text == "out") }

let e5 = L.entries([row(0, "⚡ Bash: `a`"), row(1, "⋯ 省略 9 行 ⋯"), row(2, "   ↳ 迟到的")], spawned: [])
check("省略行之后不往前配、单独画", e5.count == 3 && e5[2] == .orphan(L.Result(idx: 2, text: "迟到的", error: false)))
check("开头就是结果 → 单独画", L.entries([row(0, "   ↳ x")], spawned: []) == [.orphan(L.Result(idx: 0, text: "x", error: false))])
check("id 跟原来一样按行号（滚动 / 展开状态不丢）", e1[0].id == "l0" && e4[0].id == "cS1" && e5[1].id == "l1")

// ③ 出错
check("Exit code", L.isError("Exit code 1") && L.isError("Exit code 127 command not found") && L.isError("Exit code -1"))
check("tool_use_error", L.isError("<tool_use_error>File has not been read yet.</tool_use_error>")
    && L.resultText("<tool_use_error>File has not been read yet.</tool_use_error>") == "File has not been read yet.")
check("其它报错句", L.isError("File does not exist. Note: …") && L.isError("Error: boom") && L.isError("The user doesn't want to proceed"))
check("普通输出不算错", !L.isError("Mon Dec 14 04:10:23 UTC 2026") && !L.isError("exit code 1 in log")
    && !L.isError("Exit codes are fine") && !L.isError("ErrorBoundary.tsx"))

// ④ 折叠
check("3 行不折、4 行也不折（只多 1 行）", L.fold("a\nb\nc", columns: 80).hidden == 0 && L.fold("a\nb\nc\nd", columns: 80).hidden == 0)
let f5 = L.fold("a\nb\nc\nd\ne", columns: 80)
check("5 行留 3、藏 2", f5.shown == "a\nb\nc" && f5.hidden == 2)
let long = String(repeating: "x", count: 100)
let fl = L.fold(long, columns: 20)
check("按宽度软折：100 格 / 20 ＝ 5 行 → 留 3 藏 2", fl.hidden == 2 && fl.shown == Array(repeating: String(repeating: "x", count: 20), count: 3).joined(separator: "\n"))
check("中文两格", L.width("中文ab") == 6 && L.wrap("中文中文", columns: 5) == ["中文", "中文"])
check("不知道宽度只数换行", L.fold(long, columns: 0).hidden == 0)
check("say 用 6 行", L.fold("1\n2\n3\n4\n5\n6\n7\n8", columns: 80, keep: 6).hidden == 2)
check("… +N lines", L.moreLines(2) == "… +2 lines" && L.moreLines(1) == "… +1 line" && L.moreLines(0) == "")

// ⑤ 节拍
check("转圈 12 帧", L.spinnerFrames.count == 12 && L.spinnerFrames.first == "·" && L.spinnerFrames[5] == "✽" && L.spinnerFrames[6] == "✽")
check("120 ms 一帧", L.spinnerFrame(at: 0) == "·" && L.spinnerFrame(at: 0.13) == "✢" && L.spinnerFrame(at: 1.44) == "·")
check("600 ms 闪", L.dotLit(at: 0) && !L.dotLit(at: 0.61) && L.dotLit(at: 1.21))

nonisolated func fromNonisolated() -> Int { L.entries([], spawned: []).count }
check("从 nonisolated 上下文能用（编译过就算过）", fromNonisolated() == 0)

print("CCTermLines: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
