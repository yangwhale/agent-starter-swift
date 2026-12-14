import Foundation

// 文件卡片点开以后用哪个查看器、文本类文件怎么排成一页 HTML —— 2026-12-14。
//
// Chris 18:17：「你这个文件虽然能打开，但是你的文件浏览器搞得不对，你的 MD 文件就当纯文本打开了。」
// 系统 Quick Look 不认 Markdown（iOS / macOS 都只当纯文本），JSON 不缩进、代码会折行。
// 这几类改走 App 自己的查看页（`CCFileViewer`）：一个禁用了脚本、禁止外连的 WKWebView。
//
// 这里只放纯逻辑（只依赖 Foundation，Linux docker 里能测）：
//   ① 按扩展名 / mime / UTType 选查看器；
//   ② JSON 格式化（**保留键的原顺序、数字原样**，不走 JSONSerialization 回写）；
//   ③ 文本解码、按 UTF-8 字边界截断；
//   ④ 拼 HTML 页：样式（字号行高字色跟聊天正文一致、深色模式）＋ CSP（禁脚本禁外连）；
//   ⑤ 页面里的点击 / 跳转怎么处理（链接交给系统浏览器，其余一律拦下）。
//
// Markdown → HTML 本身交给打包进 App 的 marked（`CCMarkedJS`，MIT），在 JavaScriptCore 里跑，
// 产出的 HTML 再放进**禁用脚本**的网页视图 —— md 里夹带的 `<script>` / 外链图片都不会执行、不会发请求。

nonisolated enum CCFileViewerRules {
    // MARK: - ① 选查看器

    enum Kind: Equatable, Sendable {
        /// Markdown：marked 渲染成排版好的页，可切「源文件」。
        case markdown
        /// JSON：缩进格式化、等宽；可切「原文」。不是合法 JSON 就按原文显示。
        case json
        /// 代码 / 日志 / 纯文本：等宽。`wrap` 是默认是否自动折行（代码日志不折、可横向滚；txt 折行），页里能切。
        case text(wrap: Bool)
        /// HTML：渲染（禁脚本、禁一切外部加载），可切源码。
        case html
        /// CSV / TSV：表格（表头吸顶、数字列右对齐），可切原文。`tsv` 决定分隔符（csv 还会看第一行猜分号）。
        /// 2026-12-14 晚从 Quick Look 挪过来：iOS 的 Quick Look 只能弹全屏，嵌不进 sidebar 的文件 tab。
        case table(tsv: Bool)
        /// 交给系统 Quick Look（PDF、Office、图片、音视频……）。
        case quickLook
    }

    static let markdownUTI = "net.daringfireball.markdown"

    static let markdownExts: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]
    static let jsonExts: Set<String> = ["json", "geojson", "webmanifest"]
    static let htmlExts: Set<String> = ["html", "htm", "xhtml"]
    /// 表格。
    static let tableExts: Set<String> = ["csv", "tsv", "tab"]
    /// 折行显示的纯文本。
    static let proseExts: Set<String> = ["txt", "text"]
    /// 等宽、不折行（可横向滚）的代码 / 配置 / 日志。
    static let codeExts: Set<String> = [
        "log", "out", "err", "jsonl", "ndjson",
        "py", "pyi", "sh", "bash", "zsh", "fish", "ps1", "bat",
        "swift", "m", "mm", "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "cu", "cuh",
        "js", "mjs", "cjs", "ts", "tsx", "jsx", "go", "rs", "java", "kt", "kts", "scala",
        "rb", "php", "pl", "lua", "r", "jl", "dart", "sql", "proto", "graphql",
        "yaml", "yml", "toml", "ini", "cfg", "conf", "properties", "env",
        "xml", "plist", "css", "scss", "less", "diff", "patch",
        "gradle", "cmake", "mk", "dockerfile", "tf", "hcl", "nix",
    ]
    /// 没有扩展名、但一看名字就是代码的。
    static let codeNames: Set<String> = ["makefile", "dockerfile", "jenkinsfile", "gemfile", "rakefile", "procfile"]

    /// 选查看器。顺序：扩展名 → mime → UTType（`utis` 是这个文件的 UTType 标识符**连同全部父类型**，
    /// 由界面层用 `UTType(filenameExtension:)` 算好传进来；这里不 import UniformTypeIdentifiers，好在 Linux 上测）。
    static func kind(name: String, mime: String = "", utis: [String] = []) -> Kind {
        let ext = (name as NSString).pathExtension.lowercased()
        if markdownExts.contains(ext) { return .markdown }
        if jsonExts.contains(ext) { return .json }
        if htmlExts.contains(ext) { return .html }
        if tableExts.contains(ext) { return .table(tsv: ext != "csv") }
        if proseExts.contains(ext) { return .text(wrap: true) }
        if codeExts.contains(ext) { return .text(wrap: false) }
        if ext.isEmpty, codeNames.contains(name.lowercased()) { return .text(wrap: false) }

        let m = mime.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        switch m {
        case "text/markdown", "text/x-markdown": return .markdown
        case "application/json", "text/json": return .json
        case "text/html", "application/xhtml+xml": return .html
        case "text/csv": return .table(tsv: false)
        case "text/tab-separated-values": return .table(tsv: true)
        case "text/plain": return .text(wrap: true)
        default: break
        }
        if m.hasPrefix("text/") { return .text(wrap: false) }
        if m.hasSuffix("+json") { return .json }

        let u = Set(utis)
        if u.contains(markdownUTI) { return .markdown }
        if u.contains("public.json") { return .json }
        if u.contains("public.html") { return .html }
        if u.contains("public.tab-separated-values-text") { return .table(tsv: true) }
        if u.contains("public.comma-separated-values-text") || u.contains("public.delimited-values-text") { return .table(tsv: false) }
        if u.contains("public.source-code") || u.contains("public.script") || u.contains("public.log") { return .text(wrap: false) }
        if u.contains("public.plain-text") { return .text(wrap: true) }
        return .quickLook
    }

    // MARK: - ② JSON 格式化

    /// 合法 JSON → 两空格缩进的格式化文本；不合法 → nil（界面按原文显示）。
    ///
    /// 不用 `JSONSerialization` 回写：它会把对象的键打乱（字典无序）、把 `1.0` 写成 `1`、
    /// 大整数可能丢精度。这里只**重排空白**：字符串原样逐字节拷贝（含转义），其余 token 不动。
    /// 合法性先用 `JSONSerialization` 判（允许顶层是标量）。
    static func prettyJSON(_ s: String) -> String? {
        var src = s
        if src.hasPrefix("\u{FEFF}") { src.removeFirst() }
        guard (try? JSONSerialization.jsonObject(with: Data(src.utf8), options: [.fragmentsAllowed])) != nil else { return nil }
        let b = Array(src.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(b.count + b.count / 4)
        var depth = 0
        var i = 0
        let nl = UInt8(ascii: "\n"), sp = UInt8(ascii: " ")
        func newline() {
            out.append(nl)
            out.append(contentsOf: repeatElement(sp, count: depth * 2))
        }
        /// 下一个非空白字符（不移动 i）。
        func peek(_ from: Int) -> (UInt8, Int)? {
            var j = from
            while j < b.count {
                switch b[j] {
                case 0x20, 0x09, 0x0A, 0x0D: j += 1
                default: return (b[j], j)
                }
            }
            return nil
        }
        while i < b.count {
            let c = b[i]
            switch c {
            case 0x20, 0x09, 0x0A, 0x0D:
                i += 1
            case UInt8(ascii: "\""):
                var j = i + 1
                while j < b.count {
                    if b[j] == UInt8(ascii: "\\") { j += 2; continue }
                    if b[j] == UInt8(ascii: "\"") { break }
                    j += 1
                }
                out.append(contentsOf: b[i...min(j, b.count - 1)])
                i = j + 1
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                let close: UInt8 = c == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]")
                if let (n, k) = peek(i + 1), n == close {
                    out.append(c); out.append(close) // 空容器写成 {} / []
                    i = k + 1
                } else {
                    out.append(c)
                    depth += 1
                    newline()
                    i += 1
                }
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth = max(0, depth - 1)
                newline()
                out.append(c)
                i += 1
            case UInt8(ascii: ","):
                // 尾逗号（`[1,]`）：有的平台的 JSONSerialization 放行，这里按不合法处理（跟 Apple 平台一致）。
                if let (n, _) = peek(i + 1), n == UInt8(ascii: "}") || n == UInt8(ascii: "]") { return nil }
                out.append(c)
                newline()
                i += 1
            case UInt8(ascii: ":"):
                out.append(c)
                out.append(sp)
                i += 1
            default:
                out.append(c)
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: - ③ 解码 / 截断

    /// 页里最多放这么多字节（2 MB）。更大的日志放进网页视图也能滚，但打开要好几秒、吃几百 MB 内存；
    /// 超出的部分提示「分享 / 存储后用别的应用看」。
    static let maxBytes = 2_000_000

    /// 字节 → 文本：UTF-8（带不带 BOM）、UTF-16（有 BOM）；都不是就按 UTF-8 容错解（坏字节变 �，不整个失败）。
    static func decodeText(_ d: Data) -> String {
        let bytes = [UInt8](d)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: bytes.dropFirst(3), as: UTF8.self) }
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]),
           let s = String(data: d, encoding: .utf16) {
            return s
        }
        if let s = String(data: d, encoding: .utf8) { return s }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// 截到不超过 `limit` 字节，且不切在一个 UTF-8 字的中间（往前退到字的开头）。返回（截后的数据, 是否截了）。
    static func clip(_ d: Data, limit: Int = maxBytes) -> (Data, Bool) {
        guard d.count > limit, limit > 0 else { return (d, false) }
        let bytes = [UInt8](d)
        var end = limit
        // 0b10xxxxxx 是续字节：不能从它前面切（切了它就成了孤儿），往前退到一个字的首字节。
        while end > 0, bytes[end] & 0xC0 == 0x80 { end -= 1 }
        return (Data(bytes[0..<end]), true)
    }

    // MARK: - ④ 拼页

    /// 禁一切脚本与外部加载：只允许内联样式、`data:` 图片和字体。
    /// 网页视图本身还会关掉 JavaScript（双保险），跳转另由 `navigation` 拦。
    static let csp = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:"

    static var cspMeta: String { "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\">" }

    /// 排版参数。`bodySize` 必须是调用处按动态字体缩放过的字号（iOS 16 / Mac 14 为基准），
    /// `lineRatio` 是 `CCChatType.bodyLineRatio`（iOS 24/16、Mac 22/14）。
    struct Style: Equatable, Sendable {
        var bodySize: Double
        var lineRatio: Double
        var lineHeight: Double { (bodySize * lineRatio).rounded() }
        /// 代码比正文小 1 号（等宽字体同字号看着偏大）。
        var monoSize: Double { bodySize - 1 }
    }

    static func escapeHTML(_ s: String) -> String {
        var o = ""
        o.reserveCapacity(s.utf8.count + s.utf8.count / 16)
        for ch in s.unicodeScalars {
            switch ch {
            case "&": o += "&amp;"
            case "<": o += "&lt;"
            case ">": o += "&gt;"
            case "\"": o += "&quot;"
            case "'": o += "&#39;"
            default: o.unicodeScalars.append(ch)
            }
        }
        return o
    }

    private static func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v)
    }

    /// 共用样式。浅色照聊天正文（#1F2329，飞书「一级正文」）；深色用系统深灰底 ＋ 浅字。
    static func css(_ st: Style) -> String {
        let fs = fmt(st.bodySize), lh = fmt(st.lineHeight), ms = fmt(st.monoSize)
        return """
        :root{color-scheme:light dark}
        html{-webkit-text-size-adjust:100%}
        body{margin:0;padding:16px 20px 40px;font-family:-apple-system,"PingFang SC","Helvetica Neue",sans-serif;\
        font-size:\(fs)px;line-height:\(lh)px;color:#1F2329;background:#FFFFFF;overflow-wrap:break-word}
        .cc-note{font-size:13px;line-height:20px;color:#646A73;background:#F5F6F7;border-radius:6px;padding:8px 12px;margin:0 0 14px}
        h1,h2,h3,h4,h5,h6{font-weight:600;line-height:1.4;margin:1.3em 0 .5em}
        h1{font-size:1.6em}h2{font-size:1.35em}h3{font-size:1.15em}h4,h5,h6{font-size:1em}
        h1{padding-bottom:.25em;border-bottom:1px solid #DEE0E3}
        body>:first-child{margin-top:0}
        p,ul,ol,blockquote,pre,table{margin:0 0 .8em}
        ul,ol{padding-left:1.6em}
        li>ul,li>ol{margin:.2em 0}
        li+li{margin-top:.2em}
        li:has(>input[type=checkbox]){list-style:none;margin-left:-1.3em}
        li>input[type=checkbox]{margin:0 .4em 0 0}
        strong{font-weight:600}
        a{color:#3370FF;text-decoration:none}
        code,pre,kbd{font-family:ui-monospace,"SF Mono",Menlo,monospace;font-size:\(ms)px}
        code{background:#F2F3F5;border-radius:4px;padding:.1em .35em}
        pre{background:#F5F6F7;border-radius:6px;padding:10px 12px;overflow-x:auto;line-height:1.5}
        pre code{background:none;padding:0;border-radius:0;white-space:pre}
        blockquote{margin-left:0;padding:0 0 0 12px;border-left:3px solid #DEE0E3;color:#646A73}
        hr{border:0;border-top:1px solid #DEE0E3;margin:1.2em 0}
        table{border-collapse:collapse;display:block;overflow-x:auto;max-width:100%}
        th,td{border:1px solid #DEE0E3;padding:6px 10px;vertical-align:top}
        th:not([align]){text-align:left}
        th{background:#F5F6F7;font-weight:600}
        img{max-width:100%}
        body.src{padding:12px 14px 40px}
        body.src pre{background:none;border-radius:0;padding:0;margin:0;overflow:visible;white-space:pre;line-height:1.55}
        body.src.wrap pre{white-space:pre-wrap;word-break:break-word}
        \(syntaxCSS)
        @media (prefers-color-scheme:dark){
        body{color:#E6E8EB;background:#1C1C1E}
        .cc-note{color:#A6ABB3;background:#2A2B2F}
        h1{border-bottom-color:#3A3D42}
        a{color:#6EA8FE}
        code{background:#2C2D31}
        pre{background:#26272B}
        blockquote{border-left-color:#4A4E55;color:#A6ABB3}
        hr{border-top-color:#3A3D42}
        th,td{border-color:#3A3D42}
        th{background:#26272B}
        \(syntaxDarkCSS)
        }
        """
    }

    /// 代码配色（highlight.js 的 class）：浅色照 highlight.js 自带的 GitHub 主题、深色照 GitHub Dark（BSD-3，
    /// 颜色值从 `styles/github.css` / `github-dark.css` 抄来）。深色代码页的底色和正文字色用步骤页「终端」那块的
    /// （`CCTermLook.bg` 27,30,36 ／ `text` 220,223,227），日志的错 / 警告 / 信息色也用终端那套，两边看着是一家。
    /// 另外：行号（CSS 计数器，`::before` 里的字选不中、拷不走）、日志级别、表格、JSON 折叠树。
    static let syntaxCSS = """
    .hljs-doctag,.hljs-keyword,.hljs-meta .hljs-keyword,.hljs-template-tag,.hljs-template-variable,.hljs-type,\
    .hljs-variable.language_{color:#d73a49}
    .hljs-title,.hljs-title.class_,.hljs-title.class_.inherited__,.hljs-title.function_{color:#6f42c1}
    .hljs-attr,.hljs-attribute,.hljs-literal,.hljs-meta,.hljs-number,.hljs-operator,.hljs-selector-attr,\
    .hljs-selector-class,.hljs-selector-id,.hljs-variable{color:#005cc5}
    .hljs-meta .hljs-string,.hljs-regexp,.hljs-string{color:#032f62}
    .hljs-built_in,.hljs-symbol{color:#e36209}
    .hljs-code,.hljs-comment,.hljs-formula{color:#6a737d}
    .hljs-name,.hljs-quote,.hljs-selector-pseudo,.hljs-selector-tag{color:#22863a}
    .hljs-section{color:#005cc5;font-weight:700}
    .hljs-bullet{color:#735c0f}
    .hljs-emphasis{font-style:italic}
    .hljs-strong{font-weight:700}
    .hljs-literal .hljs-keyword{color:inherit}
    .hljs-addition{color:#22863a;background-color:#f0fff4}
    .hljs-deletion{color:#b31d28;background-color:#ffeef0}
    body.code pre{counter-reset:ln}
    body.code .l{display:block;min-height:1lh}
    body.code.nums .l{padding-left:calc(var(--gw) + 2ch)}
    body.code.nums .l::before{counter-increment:ln;content:counter(ln);display:inline-block;width:var(--gw);\
    margin-left:calc(-1 * (var(--gw) + 2ch));margin-right:2ch;text-align:right;color:#8C959F;-webkit-user-select:none;user-select:none}
    .lg-error{color:#CF222E}
    .lg-warn{color:#9A6700}
    .lg-debug{color:#8C959F}
    .lg-error .lg-k,.lg-warn .lg-k{font-weight:700}
    .lg-info .lg-k{color:#0969DA;font-weight:600}
    .cc-json{font-family:ui-monospace,"SF Mono",Menlo,monospace;line-height:1.55;padding-left:1.6ch}
    .cc-json .cc-r,.cc-json summary{white-space:pre-wrap;word-break:break-word}
    .cc-json .cc-in{padding-left:2ch}
    .cc-json summary{list-style:none;cursor:pointer;position:relative}
    .cc-json summary::-webkit-details-marker{display:none}
    .cc-json summary::before{content:"\\25BE";position:absolute;left:-1.6ch;color:#8C959F;-webkit-user-select:none;user-select:none}
    .cc-json details:not([open])>summary::before{content:"\\25B8"}
    .cc-json details[open]>summary .cc-f{display:none}
    .cc-json .cc-f{color:#8C959F}
    body.tbl{padding:0 0 40px}
    body.tbl .cc-note{margin:12px 14px}
    table.cc-t{display:table;overflow:visible;max-width:none;margin:0;border-collapse:separate;border-spacing:0;\
    font-variant-numeric:tabular-nums}
    .cc-t th,.cc-t td{border:0;border-right:1px solid #DEE0E3;border-bottom:1px solid #DEE0E3;padding:5px 10px;\
    white-space:nowrap;max-width:24em;overflow:hidden;text-overflow:ellipsis;text-align:left;background:#FFFFFF}
    body.tbl.wrap .cc-t td{white-space:normal;word-break:break-word}
    .cc-t th{position:sticky;top:0;z-index:2;background:#F5F6F7;font-weight:600}
    .cc-t .num{text-align:right}
    .cc-t .rn{position:sticky;left:0;z-index:1;text-align:right;color:#8C959F;background:#F5F6F7;font-weight:400;min-width:2ch}
    .cc-t th.rn{z-index:3}
    """

    static let syntaxDarkCSS = """
    body.src{color:#DCDFE3;background:#1B1E24}
    .hljs-doctag,.hljs-keyword,.hljs-meta .hljs-keyword,.hljs-template-tag,.hljs-template-variable,.hljs-type,\
    .hljs-variable.language_{color:#ff7b72}
    .hljs-title,.hljs-title.class_,.hljs-title.class_.inherited__,.hljs-title.function_{color:#d2a8ff}
    .hljs-attr,.hljs-attribute,.hljs-literal,.hljs-meta,.hljs-number,.hljs-operator,.hljs-selector-attr,\
    .hljs-selector-class,.hljs-selector-id,.hljs-variable{color:#79c0ff}
    .hljs-meta .hljs-string,.hljs-regexp,.hljs-string{color:#a5d6ff}
    .hljs-built_in,.hljs-symbol{color:#ffa657}
    .hljs-code,.hljs-comment,.hljs-formula{color:#8b949e}
    .hljs-name,.hljs-quote,.hljs-selector-pseudo,.hljs-selector-tag{color:#7ee787}
    .hljs-section{color:#1f6feb}
    .hljs-bullet{color:#f2cc60}
    .hljs-addition{color:#aff5b4;background-color:#033a16}
    .hljs-deletion{color:#ffdcd7;background-color:#67060c}
    body.code.nums .l::before{color:#6B7079}
    .lg-error{color:#F08C98}
    .lg-warn{color:#E8C27C}
    .lg-debug{color:#96989D}
    .lg-info .lg-k{color:#B5D4F0}
    .cc-json summary::before,.cc-json .cc-f{color:#96989D}
    .cc-t th,.cc-t td{border-color:#3A3D42;background:#1C1C1E}
    .cc-t th,.cc-t .rn{background:#26272B}
    """

    private static func noteHTML(_ note: String?) -> String {
        guard let note, !note.isEmpty else { return "" }
        return "<div class=\"cc-note\">\(escapeHTML(note))</div>"
    }

    /// 已经是 HTML 片段的正文（marked 的产出）→ 完整一页。
    static func page(body: String, style: Style, note: String? = nil) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">\(cspMeta)\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <style>\(css(style))</style></head><body>\(noteHTML(note))\(body)</body></html>
        """
    }

    /// 原文 / 代码 → 等宽一页（转义后放进 `<pre>`）。`wrap` 决定折不折行；不折行时整页横向滚。
    static func sourcePage(_ text: String, wrap: Bool, style: Style, note: String? = nil) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">\(cspMeta)\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <style>\(css(style))</style></head><body class="src\(wrap ? " wrap" : "")">\(noteHTML(note))\
        <pre>\(escapeHTML(text))</pre></body></html>
        """
    }

    /// bot 发来的 HTML 文件：插一条 CSP（浏览器把 `<html>` 之前的 `<meta>` 放进 `<head>`，照样生效）。
    /// 再加上网页视图关脚本、跳转拦截，文件里的脚本、外链图片 / 样式 / 字体 / iframe、表单提交一律不出去。
    ///
    /// **只插 CSP，不插我们的样式、不插 `color-scheme`**（12-14 22:20）：网页按它自己的样子显示，跟 Safari 打开本地文件一样。
    /// 有 `<!doctype>` 就插在它**后面**：doctype 前面有任何标签，浏览器会切到怪异模式（盒模型、表格字号都变）。
    static func sandboxHTML(_ html: String) -> String {
        var h = html
        if h.hasPrefix("\u{FEFF}") { h.removeFirst() }
        let inject = "<meta charset=\"utf-8\">" + cspMeta
        let lead = h.prefix { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }
        let rest = h.dropFirst(lead.count)
        if rest.prefix(9).lowercased() == "<!doctype", let close = rest.firstIndex(of: ">") {
            let after = rest.index(after: close)
            return String(lead) + String(rest[..<after]) + inject + String(rest[after...])
        }
        return inject + h
    }

    // MARK: - ⑥ 网页原样 vs 我们排的页（12-14 22:20）
    //
    // Chris：「这个网页显示它为啥这么糟糕呢？网页不应该用浏览器插件显示吗？」—— iPhone 深色模式下 HTML 文件的正文全看不见。
    // 根因：网页视图被设成透明（给我们自己排的页透出 App 底色用的），而大多数网页不给 body 设颜色，
    // 按浏览器默认是「透明底 ＋ 黑字」⇒ 黑字落在 App 的黑底上。
    // 分两类：我们排的页（md / 代码 / JSON / 表格 / 源文件页）用自己的深浅主题；bot 发来的 HTML 按网页原样（不透明、默认白底）。

    enum Look: Equatable, Sendable {
        /// 我们自己拼的页：样式里自带浅色 / 深色两套底色和字色，网页视图可以透明。
        case app
        /// 网页原样：不注入主题、不强制 color-scheme；网页视图不透明，没声明 color-scheme 的页就是白底黑字。
        case asIs
    }

    static func look(kind: Kind, showSource: Bool) -> Look {
        kind == .html && !showSource ? .asIs : .app
    }

    /// 网页视图要不要不透明（不透明 ＝ WebKit 自己画页面底色：默认白，页面声明了深色就按它的）。
    static func opaque(_ look: Look) -> Bool { look == .asIs }

    /// 网页原样那页顶上那一行很淡的提示（`openable`：这一端有「在浏览器中打开」可走）。
    static func sandboxBar(_ look: Look, openable: Bool) -> String? {
        guard look == .asIs else { return nil }
        return openable ? sandboxNotice + " · " + openInBrowser : sandboxNotice
    }

    static let sandboxNotice = "为安全起见已禁用脚本和外部资源"
    static let openInBrowser = "在浏览器中打开"
    static let openInBrowserConfirm = "这个网页会执行脚本、可能联网，确定打开吗？"

    // MARK: - ⑤ 跳转

    enum Nav: Equatable, Sendable {
        case allow
        /// 交给系统（浏览器 / 邮件 / 电话），页里不动。
        case openExternally
        case cancel
    }

    static let externalSchemes: Set<String> = ["http", "https", "mailto", "tel"]

    /// 页里的一次跳转怎么办。`about:`（`loadHTMLString` 的首次加载、页内 `#锚点`）放行；
    /// 用户**点了**链接且是 http(s) / mailto / tel → 交给系统打开；其余（自动跳转、meta refresh、
    /// 表单提交、file: / data: / javascript:）一律拦下。
    static func navigation(url: URL?, userClicked: Bool) -> Nav {
        guard let url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if scheme == "about" { return .allow }
        if userClicked, externalSchemes.contains(scheme) { return .openExternally }
        return .cancel
    }
}
