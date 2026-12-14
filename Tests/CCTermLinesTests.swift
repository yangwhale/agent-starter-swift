// 步骤详情页「终端」那块的纯逻辑（`CCTermLines`，2026-12-14 晚）：服务端步骤行 → Claude Code TUI 的写法。
//
// 要钉住的：
//   ① 工具名和参数照 CLI 2.1.280 的 userFacingName：Edit→Update、Grep/Glob→Search(pattern: "x", path: "y")、
//      WebFetch→Fetch、WebSearch→Web Search、MCP→「服务器 - 工具 (MCP)」、Agent 按类型名；家目录换 ~；
//   ② 结果配工具：一个结果配最早那个还没结果的工具、并排两个工具两个结果按先后、卡片吃掉它那份结果不画、
//      省略行之后不再往前配、配不上的单独画；状态（没结果 / 成功 / 出错）；
//   ③ 出错认法：Exit code N、<tool_use_error> 壳去掉、普通输出不算错；
//   ④ 折叠照 CLI b()：留 3 行、只多 1 行不折、按宽度软折、中文两格；「… +N lines」单复数；
//   ⑤ 节拍：转圈 12 帧 120 ms、圆点 600 ms；
//   ⑥ 行内标记（12-15）：`代码` / **粗体** 拆段、去标记，配不上的原样留；
//   ⑦ 相邻几行说的话拼成一个 ⏺ 块（12-14 晚，tommy 真实样本 61 行碎片 → 1 块），工具 / 卡片 / 省略行隔开。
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

// ⑥ 真实样本（2026-12-14 13:53 Chris：「手机和 Mac 都不再显示每一个 Agent 的详细步骤」）。
//   查下来终端这层没毛病（手机那时还是上一版 deb124c，照样「不显示」）；真正缺的是服务端：
//   后台子 agent 在派它的那一轮结束后的步骤一行都没记。服务端改成记回派它的那一轮、包里 `log` 指那一轮。
//   这里钉两件事：12:10 那一轮（两个前台子助手）原样喂进来每层都画得出来；
//   一轮结束、拿完整版换过之后，再来的后台子 agent 包照样接在那个子 agent 页里。
let A = "aaaaaaaaaaaa", B = "bbbbbbbbbbbb"
// jarvis 日志 nB23ViozVBIskwZsfQjp 的 steps 原样（12:10 HKT），subs 按服务端内存那份的归属
let realSteps: [(String, String)] = [
    ("🤖 Agent: 测试子助手甲：看 bot 日志", ""), ("⚡ Bash: `sleep 4; date`", A),
    ("🤖 Agent: 测试子助手乙：看队列和读数", ""), ("⚡ Bash: `sleep 4; date`", B),
    ("   ↳ Mon Dec 14 04:10:23 UTC 2026", A), ("⚡ Bash: `sleep 4; ls ~/.claude/closecrab/`", A),
    ("   ↳ Mon Dec 14 04:10:26 UTC 2026", B), ("⚡ Bash: `sleep 4; wc -l ~/my-private/hy4-flash/perf/runs/hf-readouts.tsv`", B),
    ("   ↳ ab0", A), ("⚡ Bash: `sleep 4; wc -l ~/.claude/closecrab/jarvis/bot.log`", A),
    ("   ↳ 518 /home/chrisya/my-private/hy4-flash/perf/runs/hf-readouts.tsv", B),
    ("⚡ Bash: `sleep 4; tail -3 ~/my-private/hy4-flash/perf/runs/hf-readouts.tsv | cut -f1,4,5`", B),
    ("   ↳ 116388 /home/chrisya/.claude/closecrab/jarvis/bot.log", A),
    ("⚡ Bash: `sleep 4; tail -3 ~/.claude/closecrab/jarvis/bot.log | cut -c1-120`", A),
    ("   ↳ hy4f-ix-g2kle4-hb1-l120b\t6.144\t-", B),
    ("⚡ Bash: `sleep 4; grep -c '^#' ~/my-private/hy4-flash/perf/jobs/rq1211.q`", B),
    ("   ↳ 2026-12-14 04:10:40,017 [jarvis] [INFO] closecrab.workers.claude_code: Skipping non-reply assistant ", A),
    ("⚡ Bash: `sleep 4; df -h ~ | tail -1`", A), ("   ↳ 58", B),
    ("⚡ Bash: `sleep 4; ls ~/my-private/hy4-flash/perf/runs | wc -l`", B),
    ("   ↳ /dev/root       7.6T  4.9T  2.8T  65% /", A), ("   ↳ 3435", B),
    ("💬 [casually] 两个子助手都跑完了。这次故意放慢了，每一步之间停 4 秒。", ""),
]
let pageJSON: String = {
    let obj: [String: Any] = [
        "ok": true, "log": "nB23", "src": "mem", "status": "done", "total": realSteps.count,
        "steps": realSteps.map(\.0), "subs": realSteps.map(\.1), "more": false, "next": realSteps.count,
        "spawns": [["sub": A, "desc": "测试子助手甲：看 bot 日志", "bg": false, "kind": "general-purpose", "par": "", "at": 0],
                   ["sub": B, "desc": "测试子助手乙：看队列和读数", "bg": false, "kind": "general-purpose", "par": "", "at": 2]],
    ]
    return String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
}()
var real = T.Record(log: "nB23")
if let pg = T.Page.parse(pageJSON) {
    real.replace(steps: pg.steps, subs: pg.subs, spawns: pg.spawns, meta: pg)
}
let realSpawned = Set(real.spawns.map(\.sub))
let mainE = L.entries(real.items(for: ""), spawned: realSpawned)
check("真实样本：主 agent 页两张子助手卡片＋一句话", mainE.count == 3 && mainE.filter { if case .card = $0 { true } else { false } }.count == 2,
      "\(mainE.count)")
for (sub, n) in [(A, 5), (B, 5)] {
    let es = L.entries(real.items(for: sub), spawned: realSpawned)
    let oks = es.filter { if case let .tool(_, "Bash", _, _, .ok, r) = $0 { r != nil } else { false } }
    check("真实样本：子助手 \(sub.prefix(1)) 页 \(n) 个 Bash 都配上了结果、没有漏画", es.count == n && oks.count == n, "\(es)")
    let ids = es.map(\.id)
    check("真实样本：子助手 \(sub.prefix(1)) 页 id 不重（ForEach 要求）", Set(ids).count == ids.count)
}
// 一轮结束、完整版换过（complete）之后，后台子 agent 接着发的包：log 是那一轮、n 接着往下数
var late = real
let lateOK = late.ingest(T.Packet(log: "nB23", n: realSteps.count, sub: A,
                                  lines: ["📖 Read: `/home/chrisya/x/CCTurnSteps.swift`", "   ↳ 1\timport Foundation"]))
let lateE = L.entries(late.items(for: A), spawned: realSpawned)
check("一轮结束后的后台子 agent 包接在它自己的页里", lateOK && late.missing == 0 && lateE.count == 6
    && lateE.last.map { if case let .tool(_, "Read", "~/x/CCTurnSteps.swift", _, .ok, _) = $0 { true } else { false } } == true,
      "\(lateE.last.map { "\($0)" } ?? "-")")
check("主 agent 页不受影响", L.entries(late.items(for: ""), spawned: realSpawned).count == 3)

// ⑥ 行内标记（12-15）：`代码` 柔蓝、**粗体** 亮白，标记本身不画；配不上的原样留着
func sp(_ s: String) -> [String] {
    L.spans(s).map { ($0.kind == .code ? "C:" : $0.kind == .bold ? "B:" : "P:") + $0.text }
}
check("纯文本一段", sp("就一句话") == ["P:就一句话"])
check("空串没有段", L.spans("").isEmpty)
check("代码去反引号", sp("读 `assistant` 字段") == ["P:读 ", "C:assistant", "P: 字段"], "\(sp("读 `assistant` 字段"))")
check("粗体去星号", sp("问题在**服务端**，不是") == ["P:问题在", "B:服务端", "P:，不是"])
check("代码里不认粗体", sp("`a**b**c`") == ["C:a**b**c"])
check("开头结尾都能是标记", sp("**27 轮**用到 `x`") == ["B:27 轮", "P:用到 ", "C:x"])
check("单个反引号原样留", sp("it`s ok") == ["P:it`s ok"])
check("空反引号原样留", sp("a `` b") == ["P:a `` b"], "\(sp("a `` b"))")
check("没配上的双星号原样留", sp("2**10 很大") == ["P:2**10 很大"])
check("空粗体原样留", sp("a **** b") == ["P:a **** b"], "\(sp("a **** b"))")
check("单星号不当粗体", sp("a *b* c") == ["P:a *b* c"])
check("标记不跨行", sp("`a\nb`") == ["P:`a\nb`"] && sp("**a\nb**") == ["P:**a\nb**"])
check("两段代码分开", sp("`a` 和 `b`") == ["C:a", "P: 和 ", "C:b"])
check("拼回去不丢字（去掉标记后）", L.spans("x `y` **z** w").map(\.text).joined() == "x y z w")

// ⑦ 相邻几行说的话拼成一个 ⏺ 块（12-14 晚，Chris 20:38：「为啥感觉这个日志都是半截的呢？」）
// 老服务端把流式 worker（agy / jetski / gemini）的每个碎片记成一行，一段汇报碎成几十个 ⏺、切口在词中间。
// 样本：CloseCrab Firestore bots/tommy/logs/XzJcnBigBWzmTf2Yu8lu 的 steps 原样（89 行，其中 61 行碎片；设备序列号 / 哈希 / 用户名按等长替换脱敏，切口不变）。
let tommySteps: [String] = [
    "🔧 Run update_steps",
    "⚡ Bash: `set -e`",
    "   ↳ Duration: 16s",
    "🔧 Run update_steps",
    "⚡ Bash: `cd ~/agent-starter-swift`",
    "⚡ Bash: `cd ~/agent-starter-swift`",
    "   ↳ Duration: 18s",
    "📖 Read: `File ../../../.gemini/antigravity/brain/00000000-0000-0000-0000-000000000000/.system_generated/tasks/task-1286.log`",
    "   ↳ Showing lines 1-57 of 57",
    "   ↳ Duration: 18s",
    "🔧 Run manage_task",
    "⚡ Bash: `set -e`",
    "   ↳ Duration: 18s",
    "🔧 Run update_steps",
    "⚡ Bash: `set -euo pipefail`",
    "   ↳ Duration: 21s",
    "🔧 Run manage_task",
    "⚡ Bash: `echo \"=== Find WebKit / SwiftUI WebPage swiftinterface ===\"`",
    "🔧 Run manage_task",
    "⚡ Bash: `cat <<'SWIFT' > /tmp/t3_webpage_probe.swift`",
    "   ↳ The tool's output was truncated due to being too long. You can find the full output in a file at fil",
    "   ↳ The tool's output was truncated due to being too long. You can find the full output in a file at fil",
    "🔧 Run manage_task",
    "⚡ Bash: `SDK=$(xcrun --show-sdk-path --sdk macosx)`",
    "   ↳ Command exited with code 0.",
    "⚡ Bash: `OUT=/Users/example/.gemini/antigravity/brain/00000000-0000-0000-0000-000000000000/.system_generated/steps/1305/output.txt`",
    "   ↳ The tool's output was truncated due to being too long. You can find the full output in a file at fil",
    "🔧 Run update_steps",
    "💬 两件任务合并结果（2026-",
    "💬 12-14 20:36 HKT）：\n\n一、CloseCrab App 装机（",
    "💬 仓库 `~/agent-starter-swift` 已拉到 `083f3b8`，含 `76298eb",
    "💬 ` 修复，Mac 和 iOS 均一次性编译通过，0 error）\n- Mac：Debug ad-hoc 编译",
    "💬 通过，主壳 SHA-256 保持已放行的 `0123456789abcde",
    "💬 f0123456789abcdef0123456789abcdef",
    "💬 0123456789abcdef`（Santa `Allowed by rule`，无需重新放",
    "💬 行）。已替换 `/Applications/CloseCrab.app`（build `1.0 / 1`）并",
    "💬 重启成功，进程 PID `42594` 运行中。\n- iPhone（`000",
    "💬 00000-0000000000000000`）：企业开发证书签名",
    "💬 17 项全部 `codesign -v` 通过，20:35 HKT 已安装成功。因设备锁屏",
    "💬 ，拉起报 `CoreDeviceError 10002 / RequestDenied`，已挂后台每 30",
    "💬 秒重试拉起（PID `43530`，已替换旧重试），解锁后自动拉起或直接手动点开即可",
    "💬 。\n- iPad（`00000000-0000000000",
    "💬 000000`）：当前离线（`unavailable`），已替换旧重试为 `083f",
    "💬 3b8` 后台每 30 秒重试安装拉起（PID `43203",
    "💬 `）。\n\n二、验收清单（1–16）与 T1–T4 实测结果\n- 验收清单 1–1",
    "💬 6：本机命令行无辅助功能与录屏权限、iPhone 锁屏、iPad 离线，GUI 交互",
    "💬 项暂未自动化实测，需 Chris 在已装好的 Mac / iPhone 及上线后的 iPad 上验证",
    "💬 。\n- T1（iPad 分隔条 20pt 热区）：iPad 当前离线，待上线装机后手",
    "💬 测。\n- T2（Mac 禁 JS 网页调 `evaluateJavaScript` 读写 `window.scrollY`）：**已",
    "💬 实测，能读、能写、零报错（`err=nil`）**。用独立 Swift 进程",
    "💬 按 `CCFileViewer.swift:368-370` 同配置（`cfg.defaultWeb",
    "💬 pagePreferences.allowsContentJavaScript = false`）加载 3000px HTML：页面内 `<script>` 确认",
    "💬 被阻止，但 App 侧在默认 `.page` world 下读 `window.scrollY` 返回 `0`，执行 `window.scroll",
    "💬 To(0, 420); window.scrollY` 返回 `420`；在 `.defaultClient` world",
    "💬 写 `680` 返回 `680`；`callAsyncJavaScript` 同样返回 `6",
    "💬 80`。\n- T3（SwiftUI 原生 `WebView` / `WebPage`，基于本机 Xcode 27.0 /",
    "💬 macOS 27.0 SDK 符号实查＋Mac 运行时实测；iPad 未测）：\n  - 保存恢复",
    "💬 `interactionState`：**不支持**（`WebPage` 无 `interactionState` 接口，`backForwardList` 只读且",
    "💬 `Item` 不可序列化）。\n  - 网页进程被杀回调：**无独立回调**；仅 `WebPage.navigations",
    "💬 ` 异步序列可抛出 `WebPage.NavigationError.webContentProcessTerminated`。\n  - `takeSnapshot`",
    "💬 截图：**支持**，接口为 `WebPage.exported(as: WebPage.ExportedContentConfiguration.image(region:allowTransparentBackground",
    "💬 :snapshotWidth:afterScreenUpdates:))` 返回 `Data`。\n  - 同一 `WebPage`",
    "💬 换父视图：**有崩溃坑**。实测在同一个 SwiftUI 事务里直接 `if/else`",
    "💬 切父视图挂载同一个 `WebPage`，`_WebKit_SwiftUI` 在 `PlatformViewRepresentableAdaptor.",
    "💬 makeViewProvider` 直接 **SIGTRAP（exit 133）崩溃**；若分两步先卸载旧",
    "💬 视图、隔帧再挂到新父视图，则**不崩也不重载**（实测 `window.__id`、",
    "💬 `window.__loads == 1`、`window.scrollY == 350` 切换前后完全保留）。\n- T4（Xcode",
    "💬 Memory Gauge）：未测（无 GUI 操控权限且 iPad 离线）。\n\n三、手表连不上诊断（任务",
    "💬 2/2 第 2 题）\n- (a) 连接方式：手表不直连 LiveKit",
    "💬 ，完全经 **WatchConnectivity (`WCSession`) 由 iPhone 端 `CCWatchLink` 转发**（`CloseCrabWatchApp.",
    "💬 swift` + `CCWatchLink.swift`）。\n- (b) `devicectl` 读出的",
    "💬 手表版本：`00000000-000000000000000",
    "💬 0` 已装 `com.higcp.closecrab.voice.watchkitapp`，Version `1.0",
    "💬 `、Bundle Version `1`（安装于 17:12 HKT 的 `fe00ce2`，",
    "💬 12-09 后手表代码未改）。\n- (c) iPhone 上 CloseCrab 运行状态：在跑（2",
    "💬 0:34 装 `083f3b8` 前查到 `VoiceAgent` 主进程 PID `4",
    "💬 4345` 运行正常；20:35 刚覆盖装完 `083f3b8",
    "💬 `，当前因锁屏待解锁拉起）。\n- 结论与建议：结合此前从 iPhone 统一日志 `/tmp/",
    "💬 iphone-watch-diag.logarchive` 查到的实锤，17:26 手表连不上不是版本不一致或 App",
    "💬 没跑，而是 **17:12:44 装机时 `wcd` 触发",
    "💬 了 40ms 进程切换竞态**：装完后系统后台先起 PID `4352",
    "💬 5` 连上 `wcd`，0.4 秒后 `--terminate-existing` 杀掉 `43",
    "💬 525` 起新进程 `43527`；`43527` 在 `4",
    "💬 4.786` 连上 `wcd`，29ms 后（`44.826",
    "💬 `）`wcd` 才处理到旧进程 `43525` 的 `BKSApplicationState",
    "💬 Terminated`，按 bundleID 把活着的 `43527` 从 `clients` 字典清掉了，导致之后手表发来的",
    "💬 22KB/17KB 语音全部 `client: (null)` 无法投递。建议：遇",
    "💬 此症状在 iPhone 划掉重开 CloseCrab 即可恢复；装机脚本在 `install` 后 `sleep 2",
    "💬 ` 再 `launch`（本次已加）以避开同秒双进程撞车。"
]
let tommyE = L.entries(tommySteps.enumerated().map { row($0.offset, $0.element) }, spawned: [])
let tommySays = tommyE.compactMap { e -> String? in if case let .say(_, t) = e { t } else { nil } }
check("真实样本：61 行碎片拼成 1 块", tommySays.count == 1, "\(tommySays.count)")
check("真实样本：拼回去一字不差（「PID `4」接「4345」）", tommySays.first == "两件任务合并结果（2026-12-14 20:36 HKT）：\n\n一、CloseCrab App 装机（仓库 `~/agent-starter-swift` 已拉到 `083f3b8`，含 `76298eb` 修复，Mac 和 iOS 均一次性编译通过，0 error）\n- Mac：Debug ad-hoc 编译通过，主壳 SHA-256 保持已放行的 `0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef`（Santa `Allowed by rule`，无需重新放行）。已替换 `/Applications/CloseCrab.app`（build `1.0 / 1`）并重启成功，进程 PID `42594` 运行中。\n- iPhone（`00000000-0000000000000000`）：企业开发证书签名17 项全部 `codesign -v` 通过，20:35 HKT 已安装成功。因设备锁屏，拉起报 `CoreDeviceError 10002 / RequestDenied`，已挂后台每 30秒重试拉起（PID `43530`，已替换旧重试），解锁后自动拉起或直接手动点开即可。\n- iPad（`00000000-0000000000000000`）：当前离线（`unavailable`），已替换旧重试为 `083f3b8` 后台每 30 秒重试安装拉起（PID `43203`）。\n\n二、验收清单（1–16）与 T1–T4 实测结果\n- 验收清单 1–16：本机命令行无辅助功能与录屏权限、iPhone 锁屏、iPad 离线，GUI 交互项暂未自动化实测，需 Chris 在已装好的 Mac / iPhone 及上线后的 iPad 上验证。\n- T1（iPad 分隔条 20pt 热区）：iPad 当前离线，待上线装机后手测。\n- T2（Mac 禁 JS 网页调 `evaluateJavaScript` 读写 `window.scrollY`）：**已实测，能读、能写、零报错（`err=nil`）**。用独立 Swift 进程按 `CCFileViewer.swift:368-370` 同配置（`cfg.defaultWebpagePreferences.allowsContentJavaScript = false`）加载 3000px HTML：页面内 `<script>` 确认被阻止，但 App 侧在默认 `.page` world 下读 `window.scrollY` 返回 `0`，执行 `window.scrollTo(0, 420); window.scrollY` 返回 `420`；在 `.defaultClient` world写 `680` 返回 `680`；`callAsyncJavaScript` 同样返回 `680`。\n- T3（SwiftUI 原生 `WebView` / `WebPage`，基于本机 Xcode 27.0 /macOS 27.0 SDK 符号实查＋Mac 运行时实测；iPad 未测）：\n  - 保存恢复`interactionState`：**不支持**（`WebPage` 无 `interactionState` 接口，`backForwardList` 只读且`Item` 不可序列化）。\n  - 网页进程被杀回调：**无独立回调**；仅 `WebPage.navigations` 异步序列可抛出 `WebPage.NavigationError.webContentProcessTerminated`。\n  - `takeSnapshot`截图：**支持**，接口为 `WebPage.exported(as: WebPage.ExportedContentConfiguration.image(region:allowTransparentBackground:snapshotWidth:afterScreenUpdates:))` 返回 `Data`。\n  - 同一 `WebPage`换父视图：**有崩溃坑**。实测在同一个 SwiftUI 事务里直接 `if/else`切父视图挂载同一个 `WebPage`，`_WebKit_SwiftUI` 在 `PlatformViewRepresentableAdaptor.makeViewProvider` 直接 **SIGTRAP（exit 133）崩溃**；若分两步先卸载旧视图、隔帧再挂到新父视图，则**不崩也不重载**（实测 `window.__id`、`window.__loads == 1`、`window.scrollY == 350` 切换前后完全保留）。\n- T4（XcodeMemory Gauge）：未测（无 GUI 操控权限且 iPad 离线）。\n\n三、手表连不上诊断（任务2/2 第 2 题）\n- (a) 连接方式：手表不直连 LiveKit，完全经 **WatchConnectivity (`WCSession`) 由 iPhone 端 `CCWatchLink` 转发**（`CloseCrabWatchApp.swift` + `CCWatchLink.swift`）。\n- (b) `devicectl` 读出的手表版本：`00000000-0000000000000000` 已装 `com.higcp.closecrab.voice.watchkitapp`，Version `1.0`、Bundle Version `1`（安装于 17:12 HKT 的 `fe00ce2`，12-09 后手表代码未改）。\n- (c) iPhone 上 CloseCrab 运行状态：在跑（20:34 装 `083f3b8` 前查到 `VoiceAgent` 主进程 PID `44345` 运行正常；20:35 刚覆盖装完 `083f3b8`，当前因锁屏待解锁拉起）。\n- 结论与建议：结合此前从 iPhone 统一日志 `/tmp/iphone-watch-diag.logarchive` 查到的实锤，17:26 手表连不上不是版本不一致或 App没跑，而是 **17:12:44 装机时 `wcd` 触发了 40ms 进程切换竞态**：装完后系统后台先起 PID `43525` 连上 `wcd`，0.4 秒后 `--terminate-existing` 杀掉 `43525` 起新进程 `43527`；`43527` 在 `44.786` 连上 `wcd`，29ms 后（`44.826`）`wcd` 才处理到旧进程 `43525` 的 `BKSApplicationStateTerminated`，按 bundleID 把活着的 `43527` 从 `clients` 字典清掉了，导致之后手表发来的22KB/17KB 语音全部 `client: (null)` 无法投递。建议：遇此症状在 iPhone 划掉重开 CloseCrab 即可恢复；装机脚本在 `install` 后 `sleep 2` 再 `launch`（本次已加）以避开同秒双进程撞车。"
    && tommySays.first?.contains("PID `44345`") == true)
if case let .say(r, _) = tommyE.last { check("块的 id 用第一行", r.idx == 28, "\(r.idx)") } else { check("最后一项是说的话", false) }
check("工具项一个不少", tommyE.filter { if case .tool = $0 { true } else { false } }.count
      == tommySteps.filter { T.isTool($0) }.count)

let mix = L.entries([row(0, "💬 先看下 "), row(1, "💬 BUILD"), row(2, "⚡ Bash: `ls`"), row(3, "   ↳ a"),
                     row(4, "💬 结论："), row(5, "💬 没问题")], spawned: [])
check("工具调用把话隔成两块", mix.count == 3, "\(mix)")
if case let .say(_, t) = mix[0] { check("块内按原文拼，切口的空格留着", t == "先看下 BUILD", t) }
if case let .say(_, t) = mix[2] { check("后一块", t == "结论：没问题", t) }

let split = L.entries([row(0, "💬 第一段\n"), row(1, "💬 \n第二段 "), row(2, "💬 末尾")], spawned: [])
if case let .say(_, t) = split.first {
    check("新服务端切开的长段拼回去：换行 / 空格原样", split.count == 1 && t == "第一段\n\n第二段 末尾", t)
} else { check("长段", false) }

let withCard = L.entries([row(0, "💬 派一个"), .card(T.Spawn(sub: "s1", desc: "查", at: 9)), row(1, "💬 回来了")],
                         spawned: ["s1"])
check("卡片也隔开", withCard.count == 3)
let withOmit = L.entries([row(0, "💬 前"), row(1, "⋯ 省略 3 行 ⋯"), row(2, "💬 后")], spawned: [])
check("省略行也隔开", withOmit.count == 3)
let tagged = L.entries([row(0, "💬 [casually] 好"), row(1, "💬 了")], spawned: [])
if case let .say(_, t) = tagged.first { check("拼完再去语气标签", tagged.count == 1 && t == "好了", t) }
let lateRes = L.entries([row(0, "⚡ Bash: `a`"), row(1, "💬 跑着"), row(2, "   ↳ ok"), row(3, "💬 呢")], spawned: [])
check("晚到的结果挂回工具、不打断说的话", lateRes.count == 2
    && { if case let .say(_, t) = lateRes[1] { t == "跑着呢" } else { false } }()
    && { if case .tool(_, _, _, _, .ok, _) = lateRes[0] { true } else { false } }(), "\(lateRes)")
let blank = L.entries([row(0, "💬 "), row(1, "⚡ Bash: `x`")], spawned: [])
check("空的话不吞工具", blank.count == 2)

nonisolated func fromNonisolated() -> Int { L.entries([], spawned: []).count + L.spans("`a`").count }
check("从 nonisolated 上下文能用（编译过就算过）", fromNonisolated() == 1)

print("CCTermLines: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
