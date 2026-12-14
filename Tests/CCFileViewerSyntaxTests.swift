// 文件查看页的配色 / 表格 / 折叠（`CCFileViewerSyntax.swift`）—— 2026-12-14 晚。
//
// Chris 21:40：「没有任何所谓的 language 识别（比如 JSON 的识别）和配色（比如 Python 等）。」要钉住的：
//   ① 文件名 / 扩展名 / mime → highlight.js 语言名；映射表里每个语言都真的打包进了 `CCHighlightJS`
//      （逐个在 JS 源码里找注册点）；txt 不配色、认不出的代码走自动检测、日志走日志规则；
//   ② 大小降级：512 KiB 左闭、自动检测 64 KiB 左闭、没打包的语言名不硬上；
//   ③ highlight.js 输出按行切：跨行 span 行尾补关下一行重开、每行标签配平、去掉标签后逐字等于原文、
//      末尾换行不多一行；
//   ④ 日志级别：glog 前缀、全大写取最左、小写只认标签样式、异常行、堆栈续行沿用、DEBUG 变暗；
//   ⑤ CSV：引号 / 引号里的逗号和换行 / "" 转义 / CRLF / BOM / 空行 / 截断 / 分号嗅探 / 数字列判定；
//   ⑥ JSON 树：键顺序与数字原样、空容器、收起时的「N 项」、逗号位置、太深退回、不合法 nil、
//      去掉标签后的 token 序列跟原文一致；
//   ⑦ 拼页：CSP 在、没有 <script>、行号用 CSS 计数器（不进正文）、表头吸顶。
//
// 跑法（见 Tests/README.md）：
//
//   mkdir -p /tmp/swtest && cd ~/agent-starter-swift
//   cp VoiceAgent/CloseCrab/CCFileViewerRules.swift VoiceAgent/CloseCrab/CCFileViewerSyntax.swift \
//      VoiceAgent/CloseCrab/CCHighlightJS.swift /tmp/swtest/
//   cp Tests/CCFileViewerSyntaxTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCFileViewerRules.swift CCFileViewerSyntax.swift CCHighlightJS.swift main.swift -o t && ./t'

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

typealias R = CCFileViewerRules

func syn(_ name: String, mime: String = "") -> R.Syntax {
    R.syntax(name: name, mime: mime, kind: R.kind(name: name, mime: mime))
}

// MARK: - ① 语言识别

for (f, l) in [("a.py", "python"), ("x.js", "javascript"), ("x.ts", "typescript"), ("x.tsx", "typescript"),
               ("App.swift", "swift"), ("main.go", "go"), ("lib.rs", "rust"), ("A.java", "java"), ("a.c", "c"),
               ("a.h", "c"), ("a.cpp", "cpp"), ("k.cu", "cpp"), ("run.sh", "bash"), ("c.yaml", "yaml"), ("c.yml", "yaml"),
               ("pyproject.toml", "ini"), ("q.sql", "sql"), ("s.css", "css"), ("Main.kt", "kotlin"), ("a.proto", "protobuf")] {
    check("⭐ \(f) → \(l)", syn(f) == .hljs(l), "\(syn(f))")
}
check("扩展名大小写不敏感", syn("RUN.PY") == .hljs("python") && syn("A.Swift") == .hljs("swift"))
check("Makefile / Dockerfile / CMakeLists.txt 认文件名", syn("Makefile") == .hljs("makefile")
      && syn("Dockerfile") == .hljs("dockerfile") && syn("CMakeLists.txt") == .hljs("cmake"))
check("⭐ CMakeLists.txt 不能被 .txt 规则吃成纯文本", syn("CMakeLists.txt") != .none)
check("⭐ .json → json（JSON 页的「原文」也配色）", syn("cfg.json") == .hljs("json"))
check(".jsonl 每行一个 JSON → json 配色", syn("a.jsonl") == .hljs("json"))
check("⭐ .md 的源文件页 → markdown", syn("README.md") == .hljs("markdown"))
check("⭐ .html 的源码页 → xml（highlight.js 里 HTML 归 xml）", syn("r.html") == .hljs("xml"))
check("⭐ .log → 日志规则", syn("bot.log") == .log)
check("轮转日志 bot.log.1 / app.log.2026-12-14 → 日志规则", syn("bot.log.1") == .log && syn("app.log.2026-12-14") == .log)
check(".out / .err → 日志规则", syn("job.out") == .log && syn("job.err") == .log)
check("⭐ .txt → 不配色（不自动检测，散文别被认成代码）", syn("notes.txt") == .none)
check("CSV / TSV → 不配色（表格页）", syn("a.csv") == .none && syn("a.tsv") == .none)
check("PDF（Quick Look）→ 不配色", syn("a.pdf") == .none)
check("⭐ 认不出语言的代码扩展名（.tf）→ 自动检测", syn("main.tf") == .auto)
check("UTType 说是源代码但扩展名认不出（.zig）→ 自动检测",
      R.syntax(name: "x.zig", kind: R.kind(name: "x.zig", utis: ["public.source-code"])) == .auto)
check("mime text/x-python（没扩展名）→ python", syn("script", mime: "text/x-python") == .hljs("python"))
check("扩展名优先于 mime", syn("a.go", mime: "text/x-python") == .hljs("go"))
check("mime text/plain 没扩展名 → 不配色", syn("README", mime: "text/plain") == .none)

/// 映射表里每个语言名都必须真的打包进了 CCHighlightJS：common 包里是 `grmr_<名>:`（- 换成 _），追加的是 `registerLanguage("<名>"`。
func bundled(_ l: String) -> Bool {
    CCHighlightJS.source.contains("grmr_\(l.replacingOccurrences(of: "-", with: "_")):")
        || CCHighlightJS.source.contains("registerLanguage(\"\(l)\"")
}
check("⭐ hljsLanguages 里 47 个名字逐个在打包的 JS 里找到注册点",
      R.hljsLanguages.count == 47 && R.hljsLanguages.allSatisfy(bundled),
      "\(R.hljsLanguages.filter { !bundled($0) })")
check("反向：JS 里没打包的语言（haskell）找不到注册点（上一条不是空过）", !bundled("haskell") && !bundled("toml"))
let targets = Set(R.extLanguage.values).union(R.nameLanguage.values).union(R.mimeLanguage.values).union(R.autoSubset)
check("⭐ 扩展名 / 文件名 / mime / 自动检测子集用到的语言全在 hljsLanguages 里",
      targets.isSubset(of: R.hljsLanguages), "\(targets.subtracting(R.hljsLanguages))")
let unmapped = R.codeExts.filter { R.extLanguage[$0] == nil && !R.logExts.contains($0) }.sorted()
check("等宽代码扩展名里只有这几个认不出语言（交给自动检测）", unmapped == ["hcl", "tf"], "\(unmapped)")
check("highlight.js 版本号写在源码头里", CCHighlightJS.source.contains("Highlight.js v\(CCHighlightJS.version)"))

// MARK: - ② 大小降级

let K = R.highlightMaxBytes
check("⭐ 512 KiB 整：配色（左闭）", R.plan(.hljs("python"), bytes: K) == .highlight("python"))
check("⭐ 多 1 字节：不配色，并说明为什么", R.plan(.hljs("python"), bytes: K + 1) == .plain(note: R.tooBigNote))
check("阈值是 512 KiB（不是 500 KB）", K == 524_288)
check("提示里写了 512 KB", R.tooBigNote.contains("512 KB"))
check("自动检测 64 KiB 左闭、超出不配色也不提示（本来就认不出语言）",
      R.plan(.auto, bytes: 65_536) == .auto && R.plan(.auto, bytes: 65_537) == .plain(note: nil))
check("日志规则不受 512 KiB 限制（页里最多 2 MB）", R.plan(.log, bytes: R.maxBytes) == .log)
check("不配色就是不配色", R.plan(.none, bytes: 10) == .plain(note: nil))
check("没打包的语言名不硬上（highlight.js 会抛异常）", R.plan(.hljs("haskell"), bytes: 10) == .plain(note: nil))
check("自动检测阈值比配色阈值小", R.autoDetectMaxBytes < R.highlightMaxBytes && R.autoMinRelevance > 0)

// MARK: - ③ 按行切

func stripTags(_ s: String) -> String { s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) }
func balanced(_ s: String) -> Bool {
    s.components(separatedBy: "<span").count == s.components(separatedBy: "</span>").count
}
let ml = "<span class=\"hljs-keyword\">def</span> f():\n    <span class=\"hljs-string\">&quot;&quot;&quot;a\nb\n<span class=\"hljs-subst\">x\ny</span>&quot;&quot;&quot;</span>\n"
let mlLines = R.splitHighlightedLines(ml)
check("⭐ 多行字符串：5 行（末尾换行不多一行）", mlLines.count == 5, "\(mlLines.count)")
check("⭐ 每行 span 配平", mlLines.allSatisfy(balanced), "\(mlLines)")
check("⭐ 第 3 行开头重开了字符串的 span", mlLines[2].hasPrefix("<span class=\"hljs-string\">"))
check("嵌套的跨行（subst 在 string 里）按原顺序重开两层",
      mlLines[3].hasPrefix("<span class=\"hljs-string\"><span class=\"hljs-subst\">"), mlLines[3])
check("去掉标签后逐行等于原文", mlLines.map(stripTags) == ["def f():", "    &quot;&quot;&quot;a", "b", "x", "y&quot;&quot;&quot;"],
      "\(mlLines.map(stripTags))")
let joined = mlLines.map(stripTags).joined(separator: "\n")
check("⭐ 去掉标签后拼回去 == 原文去标签（不丢字、不多字）", joined + "\n" == stripTags(ml), joined)
check("没有末尾换行：最后一行保留", R.splitHighlightedLines("a\nb") == ["a", "b"])
check("中间的空行保留", R.splitHighlightedLines("a\n\nb\n") == ["a", "", "b"])
check("空文件 → 一个空行（页面不是空白一片）", R.splitHighlightedLines("") == [""])
check("只有一个换行 → 一行", R.splitHighlightedLines("\n") == [""])
check("纯文本行转义：< > & 不会变成标签", R.plainLines("<script>\na&b").map(\.html) == ["&lt;script&gt;", "a&amp;b"])
// 随机：带跨行 span 的输入，切完每行配平、拼回去等于原文
var rng = SystemRandomNumberGenerator()
var randOK = true
for _ in 0 ..< 300 {
    var s = "", depth = 0
    for _ in 0 ..< Int.random(in: 1 ... 40, using: &rng) {
        switch Int.random(in: 0 ..< 5, using: &rng) {
        case 0: s += "<span class=\"hljs-x\">"; depth += 1
        case 1 where depth > 0: s += "</span>"; depth -= 1
        case 2: s += "\n"
        default: s += ["a", "&lt;", "中", " ", "é"].randomElement(using: &rng)!
        }
    }
    s += String(repeating: "</span>", count: depth)
    let ls = R.splitHighlightedLines(s)
    var expect = stripTags(s)
    if expect.hasSuffix("\n"), expect.count > 1 { expect.removeLast() }
    let got = ls.map(stripTags).joined(separator: "\n")
    // 输入以换行结尾时去掉一个；只有「\n」时得到 [""]
    if !ls.allSatisfy(balanced) || (got != expect && !(stripTags(s) == "\n" && got == "")) { randOK = false; print(s.debugDescription); break }
}
check("⭐ 300 组随机嵌套跨行 span：每行配平、内容不丢不多", randOK)

// MARK: - ④ 日志

func lv(_ s: String) -> R.LogLevel? { R.logLevel(Substring(s))?.level }
check("⭐ 2026-12-14 21:40:00 ERROR x → 错", lv("2026-12-14 21:40:00,123 ERROR closecrab.bot: boom") == .error)
check("⭐ WARN / WARNING → 警告", lv("12:00 WARN slow") == .warn && lv("[WARNING] disk") == .warn)
check("⭐ INFO → 信息", lv("2026-12-14 INFO started") == .info)
check("DEBUG / TRACE → 调试", lv("DEBUG x=1") == .debug && lv("TRACE enter") == .debug)
check("FATAL / CRITICAL / PANIC → 错", lv("FATAL oom") == .error && lv("CRITICAL x") == .error && lv("PANIC y") == .error)
check("⭐ 取最左边的级别词：INFO 行里正文提到 ERROR 仍是信息", lv("INFO retry after ERROR") == .info)
check("⭐ glog 前缀 E1214 / W1214 / I1214 / F1214", lv("E1214 21:40:00.123 123 x.cc:1] boom") == .error
      && lv("W1214 21:40:00.1 x") == .warn && lv("I1214 21:40:00.1 x") == .info && lv("F1214 21:40:00.1 x") == .error)
check("glog 前缀要 4 位数字＋空格（Error 开头的普通句子不算 glog）", lv("E12 x") == nil && lv("I1214x") == nil)
check("⭐ 小写像标签的认：[error] / error: / level=warn / <info>", lv("2026/12/14 [error] 12#0: x") == .error
      && lv("main.c:3: error: bad") == .error && lv("ts=1 level=warn msg=x") == .warn && lv("<info> hi") == .info)
check("Warning: 首字母大写带冒号 → 警告", lv("Warning: deprecated") == .warn)
check("⭐ 正文里的普通单词不算：no errors found / information / Errored", lv("no errors found") == nil
      && lv("an error occurred while") == nil && lv("information only") == nil && lv("Errored out") == nil)
check("⭐ Python 异常：Traceback 行、ValueError: 行、带包名的 requests.exceptions.ConnectionError:",
      lv("Traceback (most recent call last):") == .error && lv("ValueError: bad") == .error
      && lv("requests.exceptions.ConnectionError: refused") == .error && lv("    java.lang.IllegalStateException: x") == .error)
check("ERROR_CODE 这种标识符不算（整词才算）", lv("set ERROR_CODE=3") == nil)
check("什么都没有 → nil", lv("hello world") == nil && lv("") == nil)
check("级别词位置（UTF-16，中文在前也准）", R.logLevel(Substring("中文 ERROR x"))?.range == 3 ..< 8)

let logText = "INFO start\nERROR boom\n  File \"a.py\", line 1\n\tat x\nplain\n  indented after plain\nDEBUG d\n"
let ll = R.logLines(logText)
check("⭐ 行数 = 7（末尾换行不多一行）", ll.count == 7, "\(ll.count)")
check("⭐ 错误行整行 lg-error、级别词包 lg-k", ll[1].cls == "lg-error" && ll[1].html == "<span class=\"lg-k\">ERROR</span> boom")
check("⭐ 错误后面缩进的堆栈行沿用错误色", ll[2].cls == "lg-error" && ll[3].cls == "lg-error")
check("普通行打断沿用；它后面的缩进行不上色", ll[4].cls == nil && ll[5].cls == nil)
check("INFO 行 class lg-info（CSS 只给级别词上色）、DEBUG 行 lg-debug", ll[0].cls == "lg-info" && ll[6].cls == "lg-debug")
check("INFO 后面的缩进行不沿用（只有错 / 警告沿用）", R.logLines("INFO a\n  b").last?.cls == nil)
check("日志里的 < > 转义", R.logLines("ERROR <b>").first?.html.contains("&lt;b&gt;") == true)
check("日志行去标签 == 原文（转义前）", ll.map { stripTags($0.html) } == logText.split(separator: "\n").map(String.init).map(R.escapeHTML))

// MARK: - ⑤ CSV

func csv(_ s: String, _ sep: Unicode.Scalar = ",", max: Int = 2000) -> [[String]] { R.parseDelimited(s, separator: sep, maxRows: max).rows }
check("⭐ 普通", csv("a,b\n1,2\n") == [["a", "b"], ["1", "2"]])
check("⭐ 引号里的逗号", csv("name,note\nx,\"a, b\"\n") == [["name", "note"], ["x", "a, b"]])
check("⭐ 引号里的换行（一个格子跨两行）", csv("a,b\n\"l1\nl2\",z\n") == [["a", "b"], ["l1\nl2", "z"]])
check("⭐ \"\" 转义成一个引号", csv("q\n\"say \"\"hi\"\"\"\n") == [["q"], ["say \"hi\""]])
check("⭐ CRLF 行尾", csv("a,b\r\n1,2\r\n") == [["a", "b"], ["1", "2"]])
check("老 Mac 的 CR 行尾", csv("a\r1\r") == [["a"], ["1"]])
check("引号里的 CRLF 原样保留", csv("\"x\r\ny\"\n") == [["x\r\ny"]])
check("BOM 去掉", csv("\u{FEFF}a,b\n") == [["a", "b"]])
check("空行跳过", csv("a\n\n\nb\n") == [["a"], ["b"]])
check("空字段保留（,, 和行尾逗号）", csv("a,,c,\n") == [["a", "", "c", ""]])
check("只有一个空的引号字段的行不算空行", csv("\"\"\nx\n") == [[""], ["x"]])
check("没有末尾换行", csv("a,b\n1,2") == [["a", "b"], ["1", "2"]])
check("没闭合的引号吞到文件尾，不崩", csv("a\n\"open,x\ny") == [["a"], ["open,x\ny"]])
check("右引号后面跟字：宽松收进去", csv("\"a\"b,c\n") == [["ab", "c"]])
check("字段中间的引号当普通字符", csv("5\"3,x\n") == [["5\"3", "x"]])
check("TSV", csv("a\tb\n1,5\t2\n", "\t") == [["a", "b"], ["1,5", "2"]])
let big = (0 ..< 10).map { "r\($0)" }.joined(separator: "\n") + "\n"
let (cr, cc) = R.parseDelimited(big, separator: ",", maxRows: 4)
check("⭐ 截断：最多 maxRows 行并报 clipped", cr.count == 4 && cc)
let (er, ec) = R.parseDelimited("a\nb\nc\n\n\n", separator: ",", maxRows: 3)
check("刚好 maxRows 行、后面只剩空行：不算截了", er.count == 3 && !ec)
check("表格上限 2000 行", R.tableMaxRows == 2000)
check("⭐ 分号嗅探（欧洲 Excel）", R.sniffSeparator("a;b;c\n1;2;3", tsv: false) == ";")
check("平手 / 默认逗号", R.sniffSeparator("a,b;c\n", tsv: false) == "," && R.sniffSeparator("abc", tsv: false) == ",")
check("引号里的分号不算", R.sniffSeparator("\"a;b;c\",d\n", tsv: false) == ",")
check("只看第一行", R.sniffSeparator("a,b\n1;2;3;4;5", tsv: false) == ",")
check("tsv 一律制表符", R.sniffSeparator("a,b,c", tsv: true) == "\t")
for s in ["1", "-2", "+3", "3.14", "1e5", "-1.5E-3", "1,234", "12,345,678.9", "50%", " 42 "] {
    check("数字格 \(s.debugDescription)", R.isNumericCell(s))
}
for s in ["", "abc", "1.2.3", "1,23", "12,3456", ",123", "--1", "1-2", "e", "%", "2026-12-14", "0x1F", "NaN", "inf", "1 2"] {
    check("非数字格 \(s.debugDescription)", !R.isNumericCell(s))
}
let nc = R.numericColumns([["name", "qty", "price", "mix", "empty"], ["a", "1", "2.5", "3", ""], ["b", "20", "", "x", ""]])
check("⭐ 数字列：表头不参与、空格子不算反例、全空的列不算数字", nc == [false, true, true, false, false], "\(nc)")
check("参差不齐的行：列数按最长的", R.numericColumns([["a"], ["1", "2"]]).count == 2)
check("空表", R.numericColumns([]) == [])

// MARK: - ⑥ JSON 树

let J = "{\"b\": 1.0, \"a\": [1, 12345678901234567890, \"x,]\"], \"e\": {}, \"n\": null}"
let tree = R.jsonTreeHTML(J) ?? ""
check("⭐ 合法 JSON 建得出树", !tree.isEmpty)
check("⭐ 键顺序原样（b 在 a 前）", tree.range(of: "&quot;b&quot;")!.lowerBound < tree.range(of: "&quot;a&quot;")!.lowerBound)
check("⭐ 1.0 和大整数原样", tree.contains(">1.0<") && tree.contains(">12345678901234567890<"))
check("字符串里的 ,] 原样", tree.contains("&quot;x,]&quot;"))
check("⭐ 空对象写成 {}、不建折叠", tree.contains(">{}</span>") && tree.components(separatedBy: "<details").count - 1 == 2)
check("⭐ 收起时显示项数：根 4 项、数组 3 项", tree.contains(" … 4 项 }") && tree.contains(" … 3 项 ],"))
check("最后一个子项后面没有逗号", tree.contains(">null</span></div>"))
check("class 用 highlight.js 的名字（同一套主题）", tree.contains("hljs-attr") && tree.contains("hljs-number")
      && tree.contains("hljs-string") && tree.contains("hljs-literal"))
check("默认展开（details open）", tree.hasPrefix("<details open>"))
let tokens = { (s: String) -> String in
    stripTags(s.replacingOccurrences(of: "<span class=\"cc-f\">[^<]*</span>", with: "", options: .regularExpression))
        .replacingOccurrences(of: "&quot;", with: "\"").filter { !$0.isWhitespace }
}
check("⭐ 去掉标签和「N 项」后 token 序列跟原文一致", tokens(tree) == J.filter { !$0.isWhitespace }, tokens(tree))
check("顶层标量", R.jsonTreeHTML("42") == "<div class=\"cc-r\"><span class=\"hljs-number\">42</span></div>")
check("顶层空数组", R.jsonTreeHTML(" [ ] ") == "<div class=\"cc-r\"><span class=\"hljs-punctuation\">[]</span></div>")
check("不合法 → nil（含尾逗号，Linux 的 JSONSerialization 会放行，靠自己的解析拦）",
      R.jsonTreeHTML("{a:1}") == nil && R.jsonTreeHTML("[1,]") == nil && R.jsonTreeHTML("{\"a\":1,}") == nil)
check("BOM 去掉", R.jsonTreeHTML("\u{FEFF}[1]") != nil)
check("转义防注入：键和值里的 <script>", !(R.jsonTreeHTML("{\"<script>\":\"</div><b>\"}") ?? "<").contains("<script>")
      && !(R.jsonTreeHTML("{\"k\":\"</div><b>\"}") ?? "<b>").contains("<b>"))
check("字符串里的 \\\" 和 \\\\ 不打断", R.jsonTreeHTML("[\"a\\\"]b\", \"c\\\\\"]")?.contains(" … 2 项 ]") == true)
let deep = String(repeating: "[", count: R.jsonTreeMaxDepth + 2) + String(repeating: "]", count: R.jsonTreeMaxDepth + 2)
let ok = String(repeating: "[", count: 50) + "1" + String(repeating: "]", count: 50)
check("⭐ 嵌套太深 → nil（退回格式化文本，不爆栈）", R.jsonTreeHTML(deep) == nil)
check("50 层照样建", R.jsonTreeHTML(ok) != nil)
// 随机结构：去标签 token 一致
var jsonOK = true
func randJSON(_ d: Int) -> String {
    switch Int.random(in: 0 ..< (d > 3 ? 3 : 6)) {
    case 0: return String(Int.random(in: -999 ... 999))
    case 1: return ["\"s\"", "\"中,文\"", "\"q\\\"x\"", "true", "null", "1.50"].randomElement()!
    case 2: return "\"k\(Int.random(in: 0 ... 9))\""
    case 3: return "[" + (0 ..< Int.random(in: 0 ... 3)).map { _ in randJSON(d + 1) }.joined(separator: ",") + "]"
    default:
        return "{" + (0 ..< Int.random(in: 0 ... 3)).map { i in "\"f\(i)\": " + randJSON(d + 1) }.joined(separator: ", ") + "}"
    }
}
for _ in 0 ..< 300 {
    let j = randJSON(0)
    guard let t = R.jsonTreeHTML(j) else { jsonOK = false; print("nil for", j); break }
    if tokens(t) != j.replacingOccurrences(of: ": ", with: ":").replacingOccurrences(of: ", ", with: ",").filter({ !$0.isWhitespace }) {
        jsonOK = false; print(j, tokens(t)); break
    }
    if t.components(separatedBy: "<details").count != t.components(separatedBy: "</details>").count { jsonOK = false; break }
}
check("⭐ 300 组随机结构：token 一致、details 配平", jsonOK)

// MARK: - ⑦ 拼页

let st = R.Style(bodySize: 16, lineRatio: 1.5)
let cp = R.codePage([.init(html: "<span class=\"hljs-keyword\">def</span>"), .init(html: "x", cls: "lg-error")],
                    lineNumbers: true, wrap: false, style: st, note: "注意<b>")
check("⭐ 代码页带 CSP、没有 <script>", cp.contains(R.csp) && !cp.lowercased().contains("<script"))
check("⭐ 行号开：body 带 nums、行号是 CSS 计数器（不写进正文）", cp.contains("class=\"src code nums\"")
      && cp.contains("counter-increment:ln") && !cp.contains(">1<"))
check("行号关：没有 nums", !R.codePage([], lineNumbers: false, wrap: true, style: st).contains(" nums\""))
check("折行：wrap", R.codePage([], lineNumbers: false, wrap: true, style: st).contains("class=\"src code wrap\""))
check("行号栏宽按位数（2 行 → 至少 2ch；12345 行 → 5ch）", cp.contains("--gw:2ch")
      && R.codePage(Array(repeating: .init(html: ""), count: 12345), lineNumbers: true, wrap: false, style: st).contains("--gw:5ch"))
check("每行一个块、整行 class 带上", cp.contains("<span class=\"l\"><span class=\"hljs-keyword\">def</span></span><span class=\"l lg-error\">x</span>"))
check("提示条转义", cp.contains("注意&lt;b&gt;"))
check("⭐ 深浅两套主题都在：GitHub 浅色关键字 #d73a49、GitHub Dark #ff7b72 在深色块里",
      cp.contains("#d73a49") && cp.range(of: "prefers-color-scheme:dark")!.lowerBound < cp.range(of: "#ff7b72")!.lowerBound)
check("深色代码页底色跟终端一致（27,30,36 = #1B1E24）", R.syntaxDarkCSS.contains("#1B1E24"))
let tp = R.tablePage([["名", "数"], ["a", "1"], ["b"]], wrap: false, style: st, note: nil)
check("⭐ 表格：表头吸顶（sticky）", tp.contains("<thead>") && R.syntaxCSS.contains(".cc-t th{position:sticky;top:0"))
check("⭐ 数字列右对齐（th 和 td 都带 num）", tp.contains("<th class=\"num\">数</th>") && tp.contains("<td class=\"num\">1</td>"))
check("行号列从 1 起", tp.contains("<td class=\"rn\">1</td>") && tp.contains("<td class=\"rn\">2</td>"))
check("参差不齐的行补空格子", tp.contains("<td>b</td><td class=\"num\"></td>"))
check("表格页 CSP 在", tp.contains(R.csp) && !tp.lowercased().contains("<script"))
check("表格格子转义", R.tablePage([["<x>"]], wrap: false, style: st).contains("&lt;x&gt;"))
check("JSON 树页 CSP 在", R.jsonTreePage(tree, style: st).contains(R.csp))

// MARK: - 编译期断言

nonisolated func offMainCheck() -> Bool {
    R.syntax(name: "a.py", kind: .text(wrap: false)) == .hljs("python") && R.plan(.log, bytes: 1) == .log
        && !R.splitHighlightedLines("a").isEmpty && R.logLevel(Substring("ERROR")) != nil
        && !R.parseDelimited("a", separator: ",").rows.isEmpty && R.jsonTreeHTML("1") != nil
        && !CCHighlightJS.source.isEmpty
}
check("后台线程可调用（nonisolated，编译期）", offMainCheck())

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
