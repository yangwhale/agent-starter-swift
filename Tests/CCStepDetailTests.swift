// 步骤页「点一行展开」的纯逻辑（`CCStepDetail`，2026-12-15，Chris 07:26：「你看这个显示的是不是有截断？」）。
//
// 要钉住的：
//   ① 请求 JSON：键名对齐服务端（log / n / r / off），r 缺省不带、off 为 0 不带；
//   ② 回包解码：样本是**拿服务端 `TurnStepStore.detail_page` 真跑出来**的紧凑 JSON（三页那组 budget=330），
//      缺字段不作废、错误回包认 error；
//   ③ 分页拼接：三页拼回原文一字不差、第二页起只有 out_part；两截总长中途变了从 0 重拉一次、再变就放弃；
//      off 对不上（乱序）重拉；翻页没进展 / 翻太多页失败；服务端说没有 / 回包看不懂失败；
//      截断版（full=false）照拼并带 note；
//   ④ 展开状态每行单独记：第一次点要拉、拉到后收起再展开不重拉、两行互不影响、正在拉不重复拉、
//      失败后点一下是重试不是收起、pending 那份再展开要重拉、有结果了自动重拉（needsRefresh）、
//      缓存上限先丢收起着的；
//   ⑤ ANSI 剥离：CSI 颜色 / 光标、OSC 标题（BEL 和 ESC\ 两种结尾）、单字符 ESC、\r\n、退格等控制符，
//      中文 / emoji / tab 原样，结尾半截的 ESC 不崩；
//   ⑥ 小字：结果行数说明、失败原因。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCStepDetail.swift /tmp/swtest/
//   cp Tests/CCStepDetailTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCStepDetail.swift main.swift -o t && ./t'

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

typealias S = CCStepDetail

// ① 请求
check("请求：最简", S.request(log: "L", n: 3, r: nil, off: 0) == #"{"log":"L","n":3}"#, S.request(log: "L", n: 3, r: nil, off: 0))
check("请求：带 r 和 off", S.request(log: "L", n: 3, r: 4, off: 78) == #"{"log":"L","n":3,"off":78,"r":4}"#)
check("RPC 名", S.rpcMethod == "cc.turn.step.detail")

// ② 回包样本（服务端真跑出来的）
let p1 = #"{"ok":true,"log":"L","n":0,"line":"⚡ Bash: `grep -rn \"TODO\" src/ | head -40`","src":"mem","tool":"Bash","lines":6,"err":true,"has_out":true,"full":true,"cmd_len":31,"out_len":161,"off":0,"cmd_part":"grep -rn \"TODO\" src/ | head -40","out_part":"src/a0.py:0: # TODO 中文 \"q\"\nsrc/a1.py:1: # TODO ","next":78,"more":true}"#
let p2 = #"{"ok":true,"log":"L","n":0,"line":"⚡ Bash: `grep -rn \"TODO\" src/ | head -40`","src":"mem","tool":"Bash","lines":6,"err":true,"has_out":true,"full":true,"cmd_len":31,"out_len":161,"off":78,"cmd_part":"","out_part":"中文 \"q\"\nsrc/a2.py:2: # TODO 中文 \"q\"\nsrc/a3.py:3: # TODO 中文 \"q\"\nsrc/a","next":144,"more":true}"#
let p3 = #"{"ok":true,"log":"L","n":0,"line":"⚡ Bash: `grep -rn \"TODO\" src/ | head -40`","src":"mem","tool":"Bash","lines":6,"err":true,"has_out":true,"full":true,"cmd_len":31,"out_len":161,"off":144,"cmd_part":"","out_part":"4.py:4: # TODO 中文 \"q\"\nsrc/a5.py:5: # TODO 中文 \"q\"","next":192,"more":false}"#
let pDB = #"{"ok":true,"log":"DB","n":0,"line":"⚡ Bash: `echo hi`","src":"db","tool":"Bash","has_out":true,"full":false,"note":"完整内容已不可用（bot 重启过或已被淘汰），下面是截断版","cmd_len":7,"out_len":2,"off":0,"cmd_part":"echo hi","out_part":"hi","next":9,"more":false}"#
let pErr = #"{"ok":false,"log":"L","n":5,"error":"bad_index"}"#
let pPending = #"{"ok":true,"log":"L","n":0,"line":"⚡ Bash: `sleep 100`","src":"mem","tool":"Bash","has_out":false,"pending":true,"full":true,"cmd_len":9,"out_len":0,"off":0,"cmd_part":"sleep 100","out_part":"","next":9,"more":false}"#

if let a = S.Page.parse(p1) {
    check("解码：字段", a.ok && a.tool == "Bash" && a.lines == 6 && a.err && a.hasOut && a.full && a.cmdLen == 31
        && a.outLen == 161 && a.off == 0 && a.next == 78 && a.more && a.cmdPart == #"grep -rn "TODO" src/ | head -40"#)
} else { check("解码 p1", false) }
check("解码：错误回包", S.Page.parse(pErr)?.ok == false && S.Page.parse(pErr)?.error == "bad_index")
check("解码：看不懂", S.Page.parse("not json") == nil)
check("解码：缺字段不作废", S.Page.parse(#"{"ok":true}"#)?.ok == true)

// ③ 拼接
let wantOut = (0 ..< 6).map { "src/a\($0).py:\($0): # TODO 中文 \"q\"" }.joined(separator: "\n")
var asm = S.Assembler()
check("第 1 页 → 要第 2 页", asm.add(S.Page.parse(p1)) == .fetch(off: 78))
check("第 2 页 → 要第 3 页", asm.add(S.Page.parse(p2)) == .fetch(off: 144))
if case let .done(d) = asm.add(S.Page.parse(p3)) {
    check("三页拼回原文", d.cmd == #"grep -rn "TODO" src/ | head -40"# && d.out == wantOut, d.out)
    check("头页的元数据", d.tool == "Bash" && d.err && d.full && d.lines == 6 && d.hasOut && !d.pending)
    check("长度对得上", d.cmd.unicodeScalars.count == 31 && d.out.unicodeScalars.count == 161)
} else { check("三页拼完", false) }

var a2 = S.Assembler()
_ = a2.add(S.Page.parse(p1))
let grown = p2.replacingOccurrences(of: #""out_len":161"#, with: #""out_len":170"#)
check("总长中途变了 → 从 0 重拉", a2.add(S.Page.parse(grown)) == .fetch(off: 0))
check("重拉后第 1 页", a2.add(S.Page.parse(p1)) == .fetch(off: 78))
check("再变一次 → 放弃", a2.add(S.Page.parse(grown)) == .failed("unstable"))

var a3 = S.Assembler()
_ = a3.add(S.Page.parse(p1))
check("off 对不上（乱序，先来了第 3 页）→ 重拉", a3.add(S.Page.parse(p3)) == .fetch(off: 0))

var a4 = S.Assembler()
check("头一页 off 不是 0 → 从 0 要", a4.add(S.Page.parse(p2)) == .fetch(off: 0))

var a5 = S.Assembler()
let stuck = p1.replacingOccurrences(of: #""next":78"#, with: #""next":0"#)
check("翻页没进展 → 失败", a5.add(S.Page.parse(stuck)) == .failed("no_progress"))

var a6 = S.Assembler()
check("服务端说没有", a6.add(S.Page.parse(pErr)) == .failed("bad_index"))
var a7 = S.Assembler()
check("回包看不懂", a7.add(nil) == .failed("bad_reply"))

var a8 = S.Assembler()
var last: S.Assembler.Step = .fetch(off: 0)
var guardN = 0
while case let .fetch(off) = last, guardN < 100 {
    // 一个永远 more=true、每次前进 1 的服务端
    let fake = #"{"ok":true,"cmd_len":1000,"out_len":0,"off":\#(off),"cmd_part":"x","out_part":"","next":\#(off + 1),"more":true}"#
    last = a8.add(S.Page.parse(fake))
    guardN += 1
}
check("翻太多页 → 失败（不无限翻）", last == .failed("too_many_pages") && guardN <= 30, "\(guardN) \(last)")

var a9 = S.Assembler()
if case let .done(d) = a9.add(S.Page.parse(pDB)) {
    check("截断版：full=false 带 note", !d.full && d.note.hasPrefix("完整内容已不可用") && d.cmd == "echo hi" && d.out == "hi")
} else { check("截断版拼完", false) }
var a10 = S.Assembler()
if case let .done(d) = a10.add(S.Page.parse(pPending)) {
    check("还没结果：pending、没有 out", d.pending && !d.hasOut && d.out.isEmpty && d.cmd == "sleep 100")
} else { check("pending 拼完", false) }

var a11 = S.Assembler()
let ansiPage = #"{"ok":true,"cmd_len":2,"out_len":12,"off":0,"cmd_part":"ls","out_part":"\u001b[31mred\u001b[0m ok","next":14,"more":false,"has_out":true,"full":true}"#
if case let .done(d) = a11.add(S.Page.parse(ansiPage)) {
    check("拼完剥 ANSI", d.out == "red ok", d.out)
} else { check("ANSI 页拼完", false) }

// ④ 展开状态
let ok = S.Detail(tool: "Bash", cmd: "ls", out: "a", hasOut: true)
var book = S.Book()
check("第一次点：展开且要拉", book.toggle(log: "L", n: 0) && book.isOpen(log: "L", n: 0))
check("开始拉", book.begin(log: "L", n: 0) && book.isLoading(log: "L", n: 0))
check("正在拉不重复拉", !book.begin(log: "L", n: 0))
book.finish(log: "L", n: 0, ok)
check("拿到了", book.detail(log: "L", n: 0) == ok && !book.isLoading(log: "L", n: 0))
check("再点收起、不拉", !book.toggle(log: "L", n: 0) && !book.isOpen(log: "L", n: 0))
check("再展开：有缓存不重拉", !book.toggle(log: "L", n: 0) && book.isOpen(log: "L", n: 0))
check("别的行不受影响", !book.isOpen(log: "L", n: 1) && !book.isOpen(log: "M", n: 0) && book.detail(log: "M", n: 0) == nil)
check("另一行单独展开", book.toggle(log: "L", n: 1) && book.isOpen(log: "L", n: 1) && book.isOpen(log: "L", n: 0))
_ = book.begin(log: "L", n: 1)
book.fail(log: "L", n: 1, "rpc")
check("失败记原因", book.failure(log: "L", n: 1) == "rpc" && !book.isLoading(log: "L", n: 1))
check("失败后点一下＝重试（不收起）", book.toggle(log: "L", n: 1) && book.isOpen(log: "L", n: 1) && book.failure(log: "L", n: 1) == nil)

var pend = S.Book()
_ = pend.toggle(log: "L", n: 2)
_ = pend.begin(log: "L", n: 2)
pend.finish(log: "L", n: 2, S.Detail(tool: "Bash", cmd: "sleep", pending: true))
check("没结果时不自动重拉", !S.needsRefresh(pend, log: "L", n: 2, hasResult: false))
check("有结果了 → 重拉", S.needsRefresh(pend, log: "L", n: 2, hasResult: true))
_ = pend.toggle(log: "L", n: 2)
check("收起着不重拉", !S.needsRefresh(pend, log: "L", n: 2, hasResult: true))
check("pending 那份再展开要重拉", pend.toggle(log: "L", n: 2))
_ = pend.begin(log: "L", n: 2)
check("正在拉时不再触发", !S.needsRefresh(pend, log: "L", n: 2, hasResult: true))
pend.finish(log: "L", n: 2, ok)
check("拿到完整的就不再刷", !S.needsRefresh(pend, log: "L", n: 2, hasResult: true))

var lru = S.Book()
_ = lru.toggle(log: "L", n: 0)                          // 第 0 行展开着
for i in 0 ..< S.Book.maxCache + 5 {
    lru.finish(log: "L", n: i, ok)
}
check("缓存不超上限", (0 ..< S.Book.maxCache + 5).filter { lru.detail(log: "L", n: $0) != nil }.count == S.Book.maxCache)
check("展开着的最旧一条留着", lru.detail(log: "L", n: 0) != nil)
check("收起着的最旧几条先丢", lru.detail(log: "L", n: 1) == nil && lru.detail(log: "L", n: 5) == nil
    && lru.detail(log: "L", n: 6) != nil)

// ⑤ ANSI
check("CSI 颜色", S.stripANSI("\u{1B}[1;31mERR\u{1B}[0m x") == "ERR x")
check("CSI 光标 / 清行", S.stripANSI("a\u{1B}[2K\u{1B}[1Gb") == "ab")
check("OSC 标题 BEL 结尾", S.stripANSI("\u{1B}]0;title\u{07}ok") == "ok")
check("OSC ESC\\ 结尾", S.stripANSI("\u{1B}]8;;http://x\u{1B}\\link\u{1B}]8;;\u{1B}\\") == "link")
check("单字符 ESC", S.stripANSI("\u{1B}Mup") == "up")
check("\\r\\n 和 \\r", S.stripANSI("a\r\nb\rc") == "a\nb\nc")
check("退格 / NUL / DEL 去掉，tab 留", S.stripANSI("a\u{08}\u{00}b\u{7F}\tc") == "ab\tc")
check("中文 emoji 原样", S.stripANSI("中文 😀 \u{1B}[32mok\u{1B}[0m") == "中文 😀 ok")
check("结尾半截 ESC 不崩", S.stripANSI("x\u{1B}") == "x" && S.stripANSI("x\u{1B}[31") == "x")
check("没控制符原样返回", S.stripANSI("plain text") == "plain text")

// ⑥ 小字
check("行数说明", S.outSummary(S.Detail(lines: 230, omitted: 170)) == "共 230 行 · 中间省略 170 行"
    && S.outSummary(S.Detail(lines: 3)) == "共 3 行" && S.outSummary(S.Detail()) == "")
check("失败原因", S.failureText("not_found") == "服务端没有这一轮的记录" && S.failureText("offline").contains("不在线")
    && S.failureText("rpc").contains("重试"))

nonisolated func fromNonisolated() -> String { S.stripANSI("\u{1B}[0mx") + S.request(log: "a", n: 1, r: nil, off: 0) }
check("从 nonisolated 上下文能用（编译过就算过）", fromNonisolated().hasPrefix("x{"))

print("CCStepDetail: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
