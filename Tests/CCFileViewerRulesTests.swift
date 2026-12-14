// 文件查看页（`CCFileViewerRules`）—— 2026-12-14。
//
// Chris 18:17：「你的 MD 文件就当纯文本打开了。」要钉住的：
//   ① 选查看器：扩展名（大小写不敏感）→ mime（带参数也认）→ UTType（标识符连同父类型）；
//      md 不再落到 Quick Look；CSV / TSV 走自己的表格（12-14 晚）；PDF / 图片 / 认不出的仍走 Quick Look；
//   ② JSON 格式化：保留键顺序、数字原样（1.0 / 大整数 / 科学计数）、字符串里的括号逗号冒号和转义不动、
//      空容器紧凑、BOM、不合法 → nil、格式化后语义不变（JSONSerialization 解出来相等）；
//   ③ 解码（BOM / UTF-16 / 坏字节容错）、按 UTF-8 字边界截断（中文 / emoji 不切半个）；
//   ④ 拼页：CSP 在、禁脚本、字号行高跟传进来的走、深色模式块在、原文转义（不能注入标签）、
//      折行开关、HTML 文件的 CSP 插在最前面；
//   ⑤ 跳转：about: 放行、点了的 http(s)/mailto/tel 交给系统、没点的（自动跳转）和 file/data/javascript 一律拦。
//
// 跑法（见 Tests/README.md）：
//
//   mkdir -p /tmp/swtest && cd ~/agent-starter-swift
//   cp VoiceAgent/CloseCrab/CCFileViewerRules.swift /tmp/swtest/
//   cp Tests/CCFileViewerRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCFileViewerRules.swift main.swift -o t && ./t'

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

// MARK: - ① 选查看器

check("⭐ .md → markdown（不再当纯文本）", R.kind(name: "hk-quiz.md") == .markdown)
check("大写扩展名 .MD / .Markdown", R.kind(name: "A.MD") == .markdown && R.kind(name: "b.Markdown") == .markdown)
for e in ["mdown", "mkd", "mkdn", "mdwn"] { check("Markdown 别名 .\(e)", R.kind(name: "x.\(e)") == .markdown) }
check("⭐ 没扩展名、UTType 是 net.daringfireball.markdown → markdown",
      R.kind(name: "README", utis: ["net.daringfireball.markdown", "public.plain-text", "public.text"]) == .markdown)
check("mime text/markdown（带 charset 参数）", R.kind(name: "x", mime: "text/markdown; charset=utf-8") == .markdown)
check("mime text/x-markdown", R.kind(name: "x", mime: "TEXT/X-MARKDOWN") == .markdown)
check("扩展名优先于 mime（.md 但服务端给 text/plain）", R.kind(name: "a.md", mime: "text/plain") == .markdown)
check("扩展名优先于 UTType（.json 但父类型里有 plain-text）",
      R.kind(name: "a.json", utis: ["public.json", "public.text"]) == .json)

check("⭐ .json → json", R.kind(name: "cfg.json") == .json)
check("mime application/json", R.kind(name: "x", mime: "application/json") == .json)
check("mime xxx+json", R.kind(name: "x", mime: "application/geo+json") == .json)
check("UTType public.json", R.kind(name: "x.weird", utis: ["public.json"]) == .json)
check("JSON Lines 不是一个 JSON：等宽不折行", R.kind(name: "a.jsonl") == .text(wrap: false))

check("⭐ .html → html（渲染，禁脚本）", R.kind(name: "report.html") == .html && R.kind(name: "a.HTM") == .html)
check("mime text/html", R.kind(name: "x", mime: "text/html") == .html)

check("⭐ .csv / .tsv → 自己的表格（12-14 晚起不再走 Quick Look：iOS 上嵌不进 sidebar）",
      R.kind(name: "a.csv") == .table(tsv: false) && R.kind(name: "a.TSV") == .table(tsv: true))
check("⭐ .csv 但服务端给 text/plain：扩展名优先，仍是表格", R.kind(name: "a.csv", mime: "text/plain") == .table(tsv: false))
check("mime text/csv → 表格（不能被 text/ 前缀兜成等宽）", R.kind(name: "x", mime: "text/csv") == .table(tsv: false))
check("mime text/tab-separated-values → TSV 表格", R.kind(name: "x", mime: "text/tab-separated-values") == .table(tsv: true))
check("UTType 逗号分隔 → 表格", R.kind(name: "x.weird", utis: ["public.comma-separated-values-text"]) == .table(tsv: false))

for e in ["log", "py", "sh", "swift", "yaml", "toml", "go", "rs", "diff", "xml", "ts"] {
    check("代码 / 日志 .\(e) → 等宽不折行", R.kind(name: "f.\(e)") == .text(wrap: false))
}
check("⭐ .txt → 等宽、默认折行", R.kind(name: "notes.txt") == .text(wrap: true))
check("Makefile / Dockerfile（没扩展名）→ 代码", R.kind(name: "Makefile") == .text(wrap: false)
      && R.kind(name: "Dockerfile") == .text(wrap: false))
check("mime text/plain → 折行", R.kind(name: "x", mime: "text/plain") == .text(wrap: true))
check("mime text/x-python → 等宽不折行", R.kind(name: "x", mime: "text/x-python") == .text(wrap: false))
check("UTType public.source-code → 代码",
      R.kind(name: "x.zig", utis: ["public.zig-source", "public.source-code", "public.plain-text"]) == .text(wrap: false))
check("UTType 只有 public.plain-text → 折行", R.kind(name: "x.nfo", utis: ["public.plain-text", "public.text"]) == .text(wrap: true))

for n in ["a.pdf", "a.docx", "a.xlsx", "a.png", "a.mov", "a.zip", "a.key"] {
    check("\(n) → Quick Look", R.kind(name: n) == .quickLook)
}
check("认不出 → Quick Look", R.kind(name: "x.bin", mime: "application/octet-stream") == .quickLook)
check("什么都没有 → Quick Look", R.kind(name: "x") == .quickLook)
check("PDF 的 UTType 不会被误判成文本",
      R.kind(name: "x.pdf", utis: ["com.adobe.pdf", "public.data", "public.composite-content"]) == .quickLook)

// MARK: - ② JSON 格式化

/// 语义相等：都包进数组（顶层标量也能比），按排序键重新序列化后逐字节比。
func same(_ a: String, _ b: String) -> Bool {
    func canon(_ s: String) -> Data? {
        guard let x = try? JSONSerialization.jsonObject(with: Data("[\(s)]".utf8)) else { return nil }
        return try? JSONSerialization.data(withJSONObject: x, options: [.sortedKeys])
    }
    guard let x = canon(a), let y = canon(b) else { return false }
    return x == y
}

let j1 = #"{"z":1,"a":[1,2,{"b":null}],"m":{}}"#
let p1 = R.prettyJSON(j1)
check("⭐ 格式化结果逐字", p1 == """
{
  "z": 1,
  "a": [
    1,
    2,
    {
      "b": null
    }
  ],
  "m": {}
}
""", p1 ?? "nil")
let p1s: String = p1 ?? ""
let zAt: Int = p1s.range(of: "\"z\"").map { p1s.distance(from: p1s.startIndex, to: $0.lowerBound) } ?? Int.max
let aAt: Int = p1s.range(of: "\"a\"").map { p1s.distance(from: p1s.startIndex, to: $0.lowerBound) } ?? -1
check("⭐ 保留键的原顺序（z 在 a 前）", zAt < aAt)
check("格式化后语义不变", p1.map { same($0, j1) } ?? false)

let j2 = #"{"f":1.0,"big":12345678901234567890,"e":1e-7,"neg":-0.50}"#
let p2 = R.prettyJSON(j2) ?? ""
check("⭐ 数字原样：1.0 不变 1、大整数不丢位、1e-7、-0.50",
      p2.contains("\"f\": 1.0,") && p2.contains("12345678901234567890") && p2.contains("1e-7") && p2.contains("-0.50"), p2)

let j3 = #"{"s":"a,b:{c}[d] \"q\" \\ 中","t":"中文😀"}"#
let p3 = R.prettyJSON(j3) ?? ""
check("⭐ 字符串里的逗号冒号括号、转义引号、反斜杠、\\u 原样",
      p3.contains(#""s": "a,b:{c}[d] \"q\" \\ 中","#), p3)
check("非 ASCII 原样", p3.contains("\"t\": \"中文😀\""), p3)
check("字符串结尾是转义的反斜杠不吞后面的引号", R.prettyJSON(#"["a\\",1]"#) == "[\n  \"a\\\\\",\n  1\n]")

check("原来有的空白和换行全部重排", R.prettyJSON("{\n\n   \"a\" :\t[ 1 ,2 ]  }\r\n") == "{\n  \"a\": [\n    1,\n    2\n  ]\n}")
check("空对象 / 空数组紧凑（含中间有空白）", R.prettyJSON("{ \"a\": [ ], \"b\": {\n} }") == "{\n  \"a\": [],\n  \"b\": {}\n}")
check("顶层就是空数组", R.prettyJSON("[]") == "[]")
check("顶层标量", R.prettyJSON(" 42 ") == "42" && R.prettyJSON("\"x\"") == "\"x\"")
check("BOM 开头也认", R.prettyJSON("\u{FEFF}{\"a\":1}") == "{\n  \"a\": 1\n}")
check("⭐ 不合法 → nil（按原文显示）", R.prettyJSON("{a:1}") == nil && R.prettyJSON("{\"a\":1,}") == nil
      && R.prettyJSON("[1, ]") == nil
      && R.prettyJSON("") == nil && R.prettyJSON("{\"a\":1} trailing") == nil)
check("深嵌套缩进层数对", (R.prettyJSON("[[[[1]]]]") ?? "").contains("\n        1\n"))

// 随机结构往返：语义相等且键顺序与原文一致
var rng = SystemRandomNumberGenerator()
func randomJSON(_ depth: Int) -> String {
    let r = Int.random(in: 0..<(depth > 3 ? 4 : 7), using: &rng)
    switch r {
    case 0: return String(Int.random(in: -1000...1000, using: &rng))
    case 1:
        let leaves: [String] = ["\"x\"", "\"a,b\"", "\"{[:]}\"", "\"\\\"\"", "true", "false", "null", "1.50", "\"中\""]
        return leaves.randomElement(using: &rng)!
    case 2: return "\"s\(Int.random(in: 0...9, using: &rng))\""
    case 3: return "2.0e3"
    case 4, 5:
        let n = Int.random(in: 0...4, using: &rng)
        var items: [String] = []
        for k in 0..<n {
            let tag: Int = Int.random(in: 0...99, using: &rng)
            let v: String = randomJSON(depth + 1)
            items.append("\"k\(k)_\(tag)\" : " + v)
        }
        return "{" + items.joined(separator: " ,") + "}"
    default:
        let n = Int.random(in: 0...4, using: &rng)
        var items: [String] = []
        for _ in 0..<n { items.append(randomJSON(depth + 1)) }
        return "[ " + items.joined(separator: ",\n") + " ]"
    }
}
var roundOK = 0, roundN = 0
for _ in 0..<300 {
    let src = randomJSON(0)
    guard (try? JSONSerialization.jsonObject(with: Data(src.utf8), options: .fragmentsAllowed)) != nil else { continue }
    roundN += 1
    guard let p = R.prettyJSON(src) else { continue }
    // 去掉所有空白（字符串里没有空白）以后应当和原文去掉空白逐字相同 —— 证明只动了空白。
    let squash = { (s: String) in s.filter { !" \n\t\r".contains($0) } }
    if squash(p) == squash(src), same(p, src), R.prettyJSON(p) == p { roundOK += 1 }
}
check("⭐ 300 组随机 JSON：只动空白、语义不变、再格式化一次不变（幂等）", roundN > 200 && roundOK == roundN, "\(roundOK)/\(roundN)")

// MARK: - ③ 解码 / 截断

check("UTF-8", R.decodeText(Data("# 标题".utf8)) == "# 标题")
let bomBytes: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("# a".utf8)
check("UTF-8 BOM 去掉", R.decodeText(Data(bomBytes)) == "# a")
check("UTF-16 LE 带 BOM", R.decodeText("中文 md".data(using: .utf16LittleEndian).map { Data([0xFF, 0xFE]) + $0 }!) == "中文 md")
check("坏字节不整个失败，换成 �", R.decodeText(Data([0x61, 0xFF, 0x62])) == "a\u{FFFD}b")

let zh = Data("中文中文".utf8) // 每字 3 字节，共 12
let (c4, cut4) = R.clip(zh, limit: 4)
check("⭐ 截断不切半个汉字（4 字节退到 3）", c4.count == 3 && cut4 && R.decodeText(c4) == "中", "\(c4.count)")
check("恰好在字边界上不多退", R.clip(zh, limit: 6).0.count == 6)
check("没超不截", R.clip(zh, limit: 12) == (zh, false) && R.clip(zh, limit: 100).1 == false)
let emoji = Data("a😀b".utf8) // 1 + 4 + 1
var emojiOK = true
for lim in 1...4 where R.clip(emoji, limit: lim).0.count != 1 { emojiOK = false }
check("emoji（4 字节）不切半个", emojiOK && R.clip(emoji, limit: 5).0.count == 5)
check("默认上限 2 MB（2 000 000 字节）", R.maxBytes == 2_000_000)
var big = Data(repeating: UInt8(ascii: "a"), count: R.maxBytes - 1)
big.append(contentsOf: Array("中".utf8))
check("默认上限处切开的汉字也退回去", R.clip(big).0.count == R.maxBytes - 1 && R.clip(big).1)

// MARK: - ④ 拼页

let st = R.Style(bodySize: 16, lineRatio: 24.0 / 16.0)
let mac = R.Style(bodySize: 14, lineRatio: 22.0 / 14.0)
check("行高 = 字号 × 比例（iOS 24、Mac 22）", st.lineHeight == 24 && mac.lineHeight == 22)
check("动态字体放大后行高跟着长（20pt → 30）", R.Style(bodySize: 20, lineRatio: 1.5).lineHeight == 30)

let pg = R.page(body: "<h1>香港</h1><ol><li>a</li></ol>", style: mac)
check("⭐ 页里有 CSP，且禁脚本（default-src 'none'、没有 script-src）",
      pg.contains("Content-Security-Policy") && R.csp.contains("default-src 'none'") && !R.csp.contains("script-src"))
check("CSP 不放行任何网络来源（没有 http / https / *）",
      !R.csp.contains("http") && !R.csp.contains("*") && !R.csp.contains("'self'"))
check("⭐ 正文字色 #1F2329、Mac 14px / 22px", pg.contains("color:#1F2329") && pg.contains("font-size:14px;line-height:22px"))
check("iOS 16px / 24px", R.page(body: "", style: st).contains("font-size:16px;line-height:24px"))
check("代码等宽、小 1 号", pg.contains("ui-monospace") && pg.contains("font-size:13px"))
check("⭐ 深色模式块在", pg.contains("prefers-color-scheme:dark") && pg.contains("color-scheme:light dark"))
check("表格、引用、分隔线、代码块都有样式",
      ["th,td{", "blockquote{", "hr{", "pre{", "table{"].allSatisfy { pg.contains($0) })
check("正文片段原样嵌入", pg.contains("<h1>香港</h1><ol><li>a</li></ol>"))
check("CSP 在 <style> 和正文之前", pg.range(of: "Content-Security-Policy")!.lowerBound < pg.range(of: "<style>")!.lowerBound)
check("提示条转义", R.page(body: "", style: st, note: "<b>x</b>").contains("&lt;b&gt;x&lt;/b&gt;"))
check("没有提示不画提示条", !R.page(body: "", style: st).contains("class=\"cc-note\""))

let src = R.sourcePage("<script>alert(1)</script> & \"q\" 'x'", wrap: false, style: st)
check("⭐ 原文转义，不能注入标签", src.contains("&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;q&quot; &#39;x&#39;")
      && !src.contains("<script>"))
check("原文页：不折行时 body class 只有 src", src.contains("<body class=\"src\">"))
check("原文页：折行时 class 带 wrap", R.sourcePage("x", wrap: true, style: st).contains("<body class=\"src wrap\">"))
check("折行样式真的写了 pre-wrap", R.css(st).contains("body.src.wrap pre{white-space:pre-wrap"))

let sb = R.sandboxHTML("\u{FEFF}<html><head><script src=\"https://x\"></script></head><body>hi</body></html>")
check("⭐ HTML 文件：CSP 插在最前面", sb.hasPrefix("<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\""))
check("HTML 文件：原内容保留、BOM 去掉", sb.hasSuffix("<html><head><script src=\"https://x\"></script></head><body>hi</body></html>")
      && !sb.contains("\u{FEFF}"))

// 12-14 22:20：有 doctype 时 CSP 插在 doctype 后面（前面有标签会进怪异模式）；绝不注入我们的主题 / color-scheme
let demo = "<!doctype html><html><head><meta charset=\"utf-8\"><style>body{padding:24px}h1{color:#D77757}</style></head><body><h1>x</h1></body></html>"
let sbd = R.sandboxHTML(demo)
check("⭐ HTML 文件：doctype 仍在最前面（不进怪异模式）", sbd.hasPrefix("<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\""))
check("HTML 文件：doctype 大写 / 前导空白也认", R.sandboxHTML("\n  <!DOCTYPE HTML>\n<p>x</p>").hasPrefix("\n  <!DOCTYPE HTML><meta charset"))
check("HTML 文件：CSP 只插一次、原文一字不少", sbd.components(separatedBy: "Content-Security-Policy").count == 2
      && sbd.replacingOccurrences(of: "<meta charset=\"utf-8\">" + R.cspMeta, with: "") == demo)
check("⭐ HTML 文件：不注入 color-scheme / 我们的样式", !sbd.contains("color-scheme") && !sbd.contains("#1F2329")
      && !sbd.contains("prefers-color-scheme") && !sbd.contains("-apple-system,\"PingFang SC\""))
check("HTML 文件：页面自己声明的 color-scheme 原样保留",
      R.sandboxHTML("<!doctype html><meta name=\"color-scheme\" content=\"light dark\">").contains("content=\"light dark\""))
check("HTML 文件：没有 doctype 的（片段）照旧插最前", R.sandboxHTML("<p>hi</p>").hasPrefix("<meta charset=\"utf-8\">"))
check("我们排的页：仍有深浅两套主题", R.page(body: "x", style: st).contains("color-scheme:light dark")
      && R.page(body: "x", style: st).contains("prefers-color-scheme:dark"))

// MARK: - ⑥ 网页原样 vs 我们的主题

check("⭐ HTML 渲染页 → 网页原样", R.look(kind: .html, showSource: false) == .asIs)
check("HTML 源文件页 → 我们的主题", R.look(kind: .html, showSource: true) == .app)
for k: R.Kind in [.markdown, .json, .text(wrap: true), .text(wrap: false), .table(tsv: false), .table(tsv: true), .quickLook] {
    check("\(k) → 我们的主题（排版和源文件都是）", R.look(kind: k, showSource: false) == .app && R.look(kind: k, showSource: true) == .app)
}
check("⭐ 网页原样 → 不透明（白底由 WebKit 画）", R.opaque(.asIs))
check("我们的主题 → 透明", !R.opaque(.app))
check("提示条：网页原样且能打开", R.sandboxBar(.asIs, openable: true) == "为安全起见已禁用脚本和外部资源 · 在浏览器中打开")
check("提示条：网页原样但这端没浏览器 → 不写「在浏览器中打开」", R.sandboxBar(.asIs, openable: false) == "为安全起见已禁用脚本和外部资源")
check("提示条：我们的主题页没有", R.sandboxBar(.app, openable: true) == nil)
check("确认框文案", R.openInBrowserConfirm == "这个网页会执行脚本、可能联网，确定打开吗？")
check("CSP 仍禁脚本禁外连", R.csp.contains("default-src 'none'") && !R.csp.contains("script-src") && !R.csp.contains("http"))

// MARK: - ⑤ 跳转

func nav(_ s: String, _ click: Bool) -> R.Nav { R.navigation(url: URL(string: s), userClicked: click) }
check("⭐ 首次加载 about:blank 放行", nav("about:blank", false) == .allow)
check("页内锚点 about:blank#sec 放行", nav("about:blank#sec", true) == .allow)
check("⭐ 点了 https 链接 → 交给系统", nav("https://example.com/a", true) == .openExternally)
check("点了 http / mailto / tel → 交给系统", nav("http://a.b", true) == .openExternally
      && nav("mailto:a@b.c", true) == .openExternally && nav("tel:123", true) == .openExternally)
check("⭐ 没点（meta refresh / 自动跳转）的 https → 拦", nav("https://evil.example", false) == .cancel)
check("file: / data: / javascript: 点了也拦", nav("file:///etc/passwd", true) == .cancel
      && nav("data:text/html,hi", true) == .cancel && nav("javascript:alert(1)", true) == .cancel)
check("相对链接（解析不出 scheme）拦", nav("other.md", true) == .cancel)
check("nil → 拦", R.navigation(url: nil, userClicked: true) == .cancel)
check("scheme 大小写不敏感", nav("HTTPS://A.B", true) == .openExternally)

// MARK: - 编译期断言：整个类型 nonisolated（加载在后台线程调）

/// 如果 `CCFileViewerRules` 被默认隔离成 MainActor，这个 nonisolated 同步函数调它会编译不过。
nonisolated func offMainCheck() -> Bool {
    R.prettyJSON("[1]") != nil && R.kind(name: "a.md") == .markdown && R.clip(Data()).1 == false
        && R.navigation(url: nil, userClicked: false) == .cancel && !R.css(R.Style(bodySize: 14, lineRatio: 1.5)).isEmpty
}
check("后台线程可调用（nonisolated，编译期）", offMainCheck())

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
