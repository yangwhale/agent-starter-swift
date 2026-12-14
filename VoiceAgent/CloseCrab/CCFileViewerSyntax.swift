import Foundation

// 文件查看页的配色 / 表格 / 折叠 —— 2026-12-14 晚。
//
// Chris 21:40：「你的这个浏览器比较粗糙，没有任何所谓的 language 识别（比如 JSON 的识别）和配色（比如 Python 等）。」
// 调研后选 highlight.js（`CCHighlightJS`，BSD-3）：跟 marked 走同一条 JavaScriptCore 管线，产出带 class 的 HTML，
// 网页视图仍然**关脚本、禁外连**，只负责显示 ＋ CSS。选型理由见提交说明。
//
// 这里只放纯逻辑（只依赖 Foundation，Linux docker 里能测）：
//   ① 文件名 / mime → 用哪种语言配色（`syntax`），以及按大小降级（`plan`）；
//   ② highlight.js 的输出按行切开（跨行的 `<span>` 在行尾补关、下一行重开）→ 行号、折行都按行做；
//   ③ 日志按级别上色（自己写的规则：highlight.js 没有通用日志语法，accesslog 只认 Apache 访问日志）；
//   ④ CSV / TSV 解析（引号、引号里的分隔符和换行、"" 转义）→ 表格页（表头 / 行号列固定，数字列右对齐）；
//   ⑤ JSON 可折叠树：`<details>` / `<summary>` 是浏览器原生的折叠，**不需要脚本**；键顺序、数字原样。

nonisolated extension CCFileViewerRules {
    // MARK: - ① 语言识别

    enum Syntax: Equatable, Sendable {
        /// 用 highlight.js 的这个语言配色（名字必须在 `hljsLanguages` 里）。
        case hljs(String)
        /// 是代码但认不出语言：让 highlight.js 在常用语言里自动检测（限大小、限把握）。
        case auto
        /// 日志：按 ERROR / WARN / INFO / DEBUG 上色。
        case log
        /// 不配色（txt、表格原文）。
        case none
    }

    /// `CCHighlightJS` 里注册了的语言（common 包 36 种 ＋ 追加的 11 种）。测试拿 node 跑过一遍核对，升级时要同步。
    static let hljsLanguages: Set<String> = [
        "bash", "c", "cpp", "csharp", "css", "diff", "go", "graphql", "ini", "java", "javascript", "json", "kotlin",
        "less", "lua", "makefile", "markdown", "objectivec", "perl", "php", "php-template", "plaintext", "python",
        "python-repl", "r", "ruby", "rust", "scss", "shell", "sql", "swift", "typescript", "vbnet", "wasm", "xml",
        "yaml", "dockerfile", "cmake", "protobuf", "scala", "dart", "julia", "powershell", "nix", "gradle", "nginx",
        "dos",
    ]

    /// 扩展名 → highlight.js 语言名。
    static let extLanguage: [String: String] = [
        "py": "python", "pyi": "python", "pyw": "python",
        "sh": "bash", "bash": "bash", "zsh": "bash", "fish": "bash", "ksh": "bash",
        "ps1": "powershell", "psm1": "powershell", "bat": "dos", "cmd": "dos",
        "swift": "swift", "m": "objectivec", "mm": "objectivec",
        "c": "c", "h": "c",
        "cc": "cpp", "cpp": "cpp", "cxx": "cpp", "hh": "cpp", "hpp": "cpp", "hxx": "cpp", "cu": "cpp", "cuh": "cpp",
        "js": "javascript", "mjs": "javascript", "cjs": "javascript", "jsx": "javascript",
        "ts": "typescript", "tsx": "typescript", "mts": "typescript", "cts": "typescript",
        "go": "go", "rs": "rust", "java": "java", "kt": "kotlin", "kts": "kotlin", "scala": "scala", "sc": "scala",
        "rb": "ruby", "php": "php", "pl": "perl", "pm": "perl", "lua": "lua", "r": "r", "jl": "julia", "dart": "dart",
        "cs": "csharp", "vb": "vbnet",
        "sql": "sql", "proto": "protobuf", "graphql": "graphql", "gql": "graphql",
        "yaml": "yaml", "yml": "yaml",
        "toml": "ini", "ini": "ini", "cfg": "ini", "conf": "ini", "properties": "ini", "env": "ini",
        "xml": "xml", "plist": "xml", "svg": "xml", "xsd": "xml", "xsl": "xml",
        "html": "xml", "htm": "xml", "xhtml": "xml", "vue": "xml",
        "css": "css", "scss": "scss", "less": "less",
        "diff": "diff", "patch": "diff",
        "gradle": "gradle", "cmake": "cmake", "mk": "makefile", "dockerfile": "dockerfile", "nix": "nix",
        "json": "json", "jsonl": "json", "ndjson": "json", "geojson": "json", "webmanifest": "json",
        "md": "markdown", "markdown": "markdown", "mdown": "markdown", "mkd": "markdown",
        "wat": "wasm",
    ]

    /// 没扩展名、或文件名本身就说明了语言的（小写比较）。
    static let nameLanguage: [String: String] = [
        "makefile": "makefile", "gnumakefile": "makefile", "dockerfile": "dockerfile", "containerfile": "dockerfile",
        "cmakelists.txt": "cmake", "gemfile": "ruby", "rakefile": "ruby", "podfile": "ruby", "fastfile": "ruby",
        ".bashrc": "bash", ".zshrc": "bash", ".profile": "bash", ".bash_profile": "bash",
        ".gitconfig": "ini", ".editorconfig": "ini", "nginx.conf": "nginx",
    ]

    static let mimeLanguage: [String: String] = [
        "text/x-python": "python", "text/x-script.python": "python", "application/x-python-code": "python",
        "application/x-sh": "bash", "text/x-sh": "bash", "text/x-shellscript": "bash",
        "application/javascript": "javascript", "text/javascript": "javascript",
        "application/typescript": "typescript", "text/x-typescript": "typescript",
        "application/x-yaml": "yaml", "application/yaml": "yaml", "text/yaml": "yaml", "text/x-yaml": "yaml",
        "application/toml": "ini", "text/x-c": "c", "text/x-c++src": "cpp", "text/x-java-source": "java",
        "text/x-java": "java", "text/x-swift": "swift", "text/x-go": "go", "text/x-rust": "rust",
        "text/css": "css", "application/xml": "xml", "text/xml": "xml", "application/sql": "sql",
        "text/x-diff": "diff", "text/x-patch": "diff",
    ]

    static let logExts: Set<String> = ["log", "out", "err"]

    /// 自动检测只在这些常用语言里挑（全量 47 种挨个试太慢，冷门语言还会抢走把握）。
    static let autoSubset: [String] = [
        "python", "bash", "javascript", "typescript", "json", "yaml", "ini", "xml", "css", "c", "cpp", "go", "rust",
        "java", "kotlin", "swift", "sql", "ruby", "php", "perl", "lua", "markdown", "diff", "makefile", "dockerfile",
    ]

    /// 用什么配色。顺序：文件名 → 日志 → 扩展名 → 查看器类型 → mime → 等宽代码页自动检测 / 其余不配色。
    static func syntax(name: String, mime: String = "", kind: Kind) -> Syntax {
        let lname = name.lowercased()
        if let l = nameLanguage[lname] { return .hljs(l) }
        let ext = (lname as NSString).pathExtension
        // bot.log、bot.log.1、app.log.2026-12-14（轮转出来的日志）
        if logExts.contains(ext) || lname.contains(".log.") { return .log }
        if let l = extLanguage[ext] { return .hljs(l) }
        switch kind {
        case .json: return .hljs("json")
        case .markdown: return .hljs("markdown")
        case .html: return .hljs("xml")
        case .table, .quickLook: return .none
        case .text: break
        }
        let m = mime.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if let l = mimeLanguage[m] { return .hljs(l) }
        if case .text(wrap: false) = kind { return .auto }
        return .none
    }

    // MARK: - 大小降级

    /// 超过这么大就不配色 / 不建折叠树（512 KiB）。highlight.js 在 App 的 JavaScriptCore 里没有 JIT，
    /// node --jitless 实测 500 KB Python 约 0.3 s，手机上留几倍余量；网页里几万个 `<span>` 也开始拖慢滚动。
    static let highlightMaxBytes = 512 * 1024
    /// 自动检测要把每个候选语言都跑一遍：只对 64 KiB 以内的做。
    static let autoDetectMaxBytes = 64 * 1024
    /// 自动检测的把握（highlight.js 的 relevance）低于这个就当认不出，按纯文本显示 —— 宁可不配色也别配错。
    static let autoMinRelevance = 5

    enum Plan: Equatable, Sendable {
        case highlight(String)
        case auto
        case log
        /// 不配色。`note` 非空时页顶说明为什么（文件太大）。
        case plain(note: String?)
    }

    static let tooBigNote = "文件超过 512 KB，为了不卡没有配色。"

    static func plan(_ syntax: Syntax, bytes: Int) -> Plan {
        switch syntax {
        case .none: return .plain(note: nil)
        case .log: return .log // 规则是逐行扫一遍，2 MB 以内都快（页面本身就只放 2 MB）
        case let .hljs(l):
            guard hljsLanguages.contains(l) else { return .plain(note: nil) }
            return bytes <= highlightMaxBytes ? .highlight(l) : .plain(note: tooBigNote)
        case .auto:
            return bytes <= autoDetectMaxBytes ? .auto : .plain(note: nil)
        }
    }

    // MARK: - ② 按行切

    /// 一行：已转义 / 已着色的 HTML 片段 ＋ 整行的 class（日志级别）。
    struct CodeLine: Equatable, Sendable {
        var html: String
        var cls: String? = nil
    }

    /// highlight.js 的输出（只有 `<span …>`、`</span>`、转义过的文字和换行）按行切开。
    /// 多行字符串 / 注释的 `<span>` 会跨行：行尾把还开着的全部关掉、下一行开头按原顺序重开，
    /// 这样每行都是自己闭合的片段，可以单独套一层（行号、整行底色）。
    /// 文件以换行结尾时不多出一个空行（跟编辑器的行数一致）。`\r\n` 由调用方先换成 `\n`。
    static func splitHighlightedLines(_ html: String) -> [String] {
        var lines: [String] = []
        var open: [Substring] = []
        var cur = ""
        var curHasText = false
        var i = html.startIndex
        while i < html.endIndex {
            let c = html[i]
            if c == "<", let close = html[i...].firstIndex(of: ">") {
                let tag = html[i...close]
                if tag.hasPrefix("</") {
                    if !open.isEmpty { open.removeLast() }
                } else if !tag.hasSuffix("/>") {
                    open.append(tag)
                }
                cur += tag
                i = html.index(after: close)
                continue
            }
            if c == "\n" {
                cur += String(repeating: "</span>", count: open.count)
                lines.append(cur)
                cur = open.joined()
                curHasText = false
            } else {
                cur.append(c)
                curHasText = true
            }
            i = html.index(after: i)
        }
        if curHasText || lines.isEmpty {
            cur += String(repeating: "</span>", count: open.count)
            lines.append(cur)
        }
        return lines
    }

    /// 不配色：转义后按行切。
    static func plainLines(_ text: String) -> [CodeLine] {
        splitHighlightedLines(escapeHTML(text)).map { CodeLine(html: $0) }
    }

    // MARK: - ③ 日志

    enum LogLevel: String, Equatable, Sendable, CaseIterable {
        case error, warn, info, debug
    }

    static let logWords: [String: LogLevel] = [
        "FATAL": .error, "CRITICAL": .error, "CRIT": .error, "ERROR": .error, "ERR": .error, "PANIC": .error,
        "SEVERE": .error, "EMERG": .error, "ALERT": .error,
        "WARN": .warn, "WARNING": .warn,
        "INFO": .info, "NOTICE": .info,
        "DEBUG": .debug, "TRACE": .debug, "VERBOSE": .debug,
    ]

    /// 一行日志是什么级别、级别词在哪（UTF-16 偏移，用来单独加粗）。认法：
    /// - glog / absl 前缀 `E1214 21:40:00.123`（E/F 错、W 警告、I 信息）；
    /// - 全大写的级别词（`ERROR`、`[WARN]`、`level=INFO`）—— **取最左边那个**，消息正文里后出现的不算；
    /// - 小写 / 首字母大写的只在像标签时认：`[error]`、`error:`、`Warning:`、`level=debug`、`<info>`；
    /// - `Traceback (most recent call last)`、`ValueError: …` / `xxxException: …`（Python / Java 的异常行）算错。
    /// 都不是 → nil（不上色）。
    static func logLevel(_ line: Substring) -> (level: LogLevel, range: Range<Int>)? {
        let u = Array(line.utf16)
        // glog：首字符 EWIF ＋ 4 位数字（月日）＋ 空格
        if u.count >= 6, let f = Unicode.Scalar(u[0]), "EWIF".unicodeScalars.contains(f),
           u[1 ... 4].allSatisfy({ $0 >= 48 && $0 <= 57 }), u[5] == 32 {
            let lv: LogLevel = f == "W" ? .warn : f == "I" ? .info : .error
            return (lv, 0 ..< 1)
        }
        if line.hasPrefix("Traceback (most recent call last)") { return (.error, 0 ..< 9) }
        func isLetter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        var j = 0
        while j < u.count {
            guard isLetter(u[j]) else { j += 1; continue }
            let s = j
            while j < u.count, isLetter(u[j]) || (u[j] >= 48 && u[j] <= 57) || u[j] == 95 { j += 1 }
            let word = String(decoding: u[s ..< j], as: UTF16.self)
            let prev: UInt16 = s > 0 ? u[s - 1] : 0
            let next: UInt16 = j < u.count ? u[j] : 0
            let upper = word.uppercased()
            if let lv = logWords[upper] {
                if word == upper, word.count >= 3 { return (lv, s ..< j) }
                // 像标签：[error] <warn> level=info error:
                let tagLike = prev == 91 || prev == 60 || prev == 61 || next == 93 || next == 62 || next == 58
                if tagLike { return (lv, s ..< j) }
            }
            // 异常行：行首（可带缩进、可带点号包名）的 FooError: / pkg.FooException:
            if next == 58, word.count > 5, word.hasSuffix("Error") || word.hasSuffix("Exception"),
               u[0 ..< s].drop(while: { $0 == 32 || $0 == 9 })
               .allSatisfy({ isLetter($0) || ($0 >= 48 && $0 <= 57) || $0 == 95 || $0 == 46 }) {
                return (.error, s ..< j)
            }
        }
        return nil
    }

    /// 日志 → 行。错误 / 警告整行上色、级别词加粗；INFO 只给级别词上色；DEBUG 整行变暗。
    /// 紧跟在错误 / 警告行后面、以空白开头的行（堆栈）沿用上一行的颜色。
    static func logLines(_ text: String) -> [CodeLine] {
        var out: [CodeLine] = []
        var carry: LogLevel?
        let raw = text.split(separator: "\n", omittingEmptySubsequences: false)
        let n = text.hasSuffix("\n") && raw.count > 1 ? raw.count - 1 : raw.count
        for k in 0 ..< n {
            let line = raw[k]
            if let (lv, r) = logLevel(line) {
                let u = Array(line.utf16)
                let a = String(decoding: u[0 ..< r.lowerBound], as: UTF16.self)
                let w = String(decoding: u[r], as: UTF16.self)
                let b = String(decoding: u[r.upperBound...], as: UTF16.self)
                out.append(CodeLine(html: escapeHTML(a) + "<span class=\"lg-k\">\(escapeHTML(w))</span>" + escapeHTML(b),
                                    cls: "lg-\(lv.rawValue)"))
                carry = (lv == .error || lv == .warn) ? lv : nil
            } else if let c = carry, let f = line.first, f == " " || f == "\t" {
                out.append(CodeLine(html: escapeHTML(String(line)), cls: "lg-\(c.rawValue)"))
            } else {
                out.append(CodeLine(html: escapeHTML(String(line))))
                carry = nil
            }
        }
        return out
    }

    // MARK: - 等宽代码页

    /// 代码 / 日志 / 原文的页：每行一个块（拷贝时块与块之间就是换行），行号用 CSS 计数器画在 `::before` 里 ——
    /// **选中拷贝时不会把行号带进去**。`wrap` 折行时续行对齐到正文起点，不钻到行号底下。
    static func codePage(_ lines: [CodeLine], lineNumbers: Bool, wrap: Bool, style: Style, note: String? = nil) -> String {
        let gw = max(2, String(lines.count).count)
        var body = ""
        body.reserveCapacity(lines.reduce(0) { $0 + $1.html.utf8.count + 24 })
        for l in lines {
            body += l.cls.map { "<span class=\"l \($0)\">" } ?? "<span class=\"l\">"
            body += l.html
            body += "</span>"
        }
        let cls = "src code" + (wrap ? " wrap" : "") + (lineNumbers ? " nums" : "")
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">\(cspMeta)\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <style>\(css(style))</style></head><body class="\(cls)">\(noteBlock(note))\
        <pre class="hljs" style="--gw:\(gw)ch">\(body)</pre></body></html>
        """
    }

    static func noteBlock(_ note: String?) -> String {
        guard let note, !note.isEmpty else { return "" }
        return "<div class=\"cc-note\">\(escapeHTML(note))</div>"
    }

    // MARK: - ④ CSV / TSV

    /// 表格最多画这么多行（含表头）。再多手机上排版要好几秒，后面的提示「存储 / 分享」看全文。
    static let tableMaxRows = 2000

    /// 分隔符：tsv 一律制表符；csv 看第一行（引号外）逗号、分号、制表符谁多（欧洲 Excel 导出的是分号），平手用逗号。
    static func sniffSeparator(_ text: String, tsv: Bool) -> Unicode.Scalar {
        if tsv { return "\t" }
        var counts: [Unicode.Scalar: Int] = [",": 0, ";": 0, "\t": 0]
        var quoted = false
        for c in text.unicodeScalars {
            if c == "\"" { quoted.toggle(); continue }
            if !quoted, c == "\n" || c == "\r" { break }
            if !quoted, counts[c] != nil { counts[c]! += 1 }
        }
        let best = [",", ";", "\t"].max { counts[$0]! < counts[$1]! }!
        return counts[best]! > counts[","]! ? best : ","
    }

    /// RFC 4180 风格解析：引号包起来的字段里可以有分隔符和换行，`""` 是一个引号；`\r\n` / `\n` / `\r` 都算换行。
    /// 宽松：右引号后面跟着的字照样收进字段（不报错），没闭合的引号吞到文件尾。
    /// 末尾的空行不算一行。最多 `maxRows` 行，超出时 `clipped` 为真。
    static func parseDelimited(_ text: String, separator: Unicode.Scalar, maxRows: Int = tableMaxRows)
        -> (rows: [[String]], clipped: Bool)
    {
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        var fieldStarted = false // 当前行有没有任何内容（区分「空行」和「只有一个空字段」）
        var it = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar?
        func next() -> Unicode.Scalar? {
            if let p = pending { pending = nil; return p }
            return it.next()
        }
        func endRow() -> Bool {
            row.append(String(field))
            field = String.UnicodeScalarView()
            rows.append(row)
            row = []
            fieldStarted = false
            return rows.count < maxRows
        }
        var first = true
        while let c = next() {
            if first { first = false; if c == "\u{FEFF}" { continue } }
            if quoted {
                if c == "\"" {
                    if let n = next() {
                        if n == "\"" { field.append("\"") } else { quoted = false; pending = n }
                    } else { quoted = false }
                } else {
                    field.append(c)
                }
                continue
            }
            switch c {
            case "\"" where field.isEmpty:
                quoted = true
                fieldStarted = true
            case separator:
                row.append(String(field))
                field = String.UnicodeScalarView()
                fieldStarted = true
            case "\r", "\n":
                if c == "\r", let n = next(), n != "\n" { pending = n }
                if !fieldStarted, field.isEmpty, row.isEmpty { continue } // 空行
                if !endRow() {
                    // 到上限：后面还有非空内容才算截了
                    while let r = next() {
                        if r != "\n" && r != "\r" { return (rows, true) }
                    }
                    return (rows, false)
                }
            default:
                field.append(c)
                fieldStarted = true
            }
        }
        if fieldStarted || !field.isEmpty || !row.isEmpty { _ = endRow() }
        return (rows, false)
    }

    /// 像数字的格子：可带正负号、千分位逗号、小数、科学计数、结尾 %。空的不算。
    static func isNumericCell(_ s: String) -> Bool {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("%") { t.removeLast() }
        guard !t.isEmpty, t.unicodeScalars.allSatisfy({ "0123456789+-.,eE".unicodeScalars.contains($0) }) else { return false }
        guard t.unicodeScalars.contains(where: { $0.properties.numericType != nil }) else { return false }
        if t.contains(",") {
            // 千分位：逗号之间恰好三位
            let intPart = t.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)[0]
            let groups = intPart.split(separator: ",", omittingEmptySubsequences: false)
            guard groups.count > 1, groups.dropFirst().allSatisfy({ $0.count == 3 }),
                  let g0 = groups.first, !g0.isEmpty, g0.count <= 4 else { return false }
            t.removeAll { $0 == "," }
        }
        return Double(t) != nil
    }

    /// 第几列是数字列（右对齐）：表头以外**有内容的格子全是数字**、且至少一个。
    static func numericColumns(_ rows: [[String]]) -> [Bool] {
        let cols = rows.map(\.count).max() ?? 0
        guard cols > 0 else { return [] }
        var any = Array(repeating: false, count: cols)
        var all = Array(repeating: true, count: cols)
        for r in rows.dropFirst() {
            for (k, cell) in r.enumerated() where !cell.trimmingCharacters(in: .whitespaces).isEmpty {
                if isNumericCell(cell) { any[k] = true } else { all[k] = false }
            }
        }
        return (0 ..< cols).map { any[$0] && all[$0] }
    }

    /// 表格页：第一行当表头，表头吸顶、行号列吸左（CSS `position: sticky`，不用脚本），横竖都能滚。
    /// 参差不齐的行补空格子。`wrap` 时格子里折行，否则一行到底、超宽的截断加省略号（点进原文看全）。
    static func tablePage(_ rows: [[String]], wrap: Bool, style: Style, note: String? = nil) -> String {
        let cols = rows.map(\.count).max() ?? 0
        let num = numericColumns(rows)
        var h = "<table class=\"cc-t\">"
        if let head = rows.first {
            h += "<thead><tr><th class=\"rn\"></th>"
            for k in 0 ..< cols {
                let c = k < head.count ? head[k] : ""
                h += num[k] ? "<th class=\"num\">" : "<th>"
                h += escapeHTML(c) + "</th>"
            }
            h += "</tr></thead>"
        }
        h += "<tbody>"
        for (i, r) in rows.dropFirst().enumerated() {
            h += "<tr><td class=\"rn\">\(i + 1)</td>"
            for k in 0 ..< cols {
                let c = k < r.count ? r[k] : ""
                h += num[k] ? "<td class=\"num\">" : "<td>"
                h += escapeHTML(c) + "</td>"
            }
            h += "</tr>"
        }
        h += "</tbody></table>"
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">\(cspMeta)\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <style>\(css(style))</style></head><body class="tbl\(wrap ? " wrap" : "")">\(noteBlock(note))\(h)</body></html>
        """
    }

    // MARK: - ⑤ JSON 可折叠树

    /// 嵌套超过这么深就不建树（递归下去的栈也有限），退回格式化文本。
    static let jsonTreeMaxDepth = 200

    /// 合法 JSON → 可折叠的树（HTML 片段，放进 `<div class="cc-json">`）；不合法 / 太深 → nil。
    /// 每个非空的对象 / 数组是一个 `<details open>`：点 `<summary>` 那行就收起，收起时显示「{ … N 项 }」。
    /// 跟 `prettyJSON` 一样**只看原文 token**：键的顺序、`1.0`、大整数、字符串里的转义都原样。
    /// class 用 highlight.js 的名字（hljs-attr / hljs-string / hljs-number / hljs-literal），配色跟代码页同一套主题。
    static func jsonTreeHTML(_ s: String) -> String? {
        var src = s
        if src.hasPrefix("\u{FEFF}") { src.removeFirst() }
        guard (try? JSONSerialization.jsonObject(with: Data(src.utf8), options: [.fragmentsAllowed])) != nil else { return nil }
        let b = Array(src.utf8)
        var i = 0
        var out = ""
        out.reserveCapacity(b.count * 3)

        func skipWS() { while i < b.count, b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D { i += 1 } }
        /// 读一个字符串 token（含两边引号），返回原文。
        func readString() -> String {
            let s0 = i
            i += 1
            while i < b.count {
                if b[i] == UInt8(ascii: "\\") { i += 2; continue }
                if b[i] == UInt8(ascii: "\"") { i += 1; break }
                i += 1
            }
            return String(decoding: b[s0 ..< min(i, b.count)], as: UTF8.self)
        }
        /// 标量（数字 / true / false / null）原文。
        func readScalar() -> String {
            let s0 = i
            while i < b.count, !",]} \t\r\n".utf8.contains(b[i]) { i += 1 }
            return String(decoding: b[s0 ..< i], as: UTF8.self)
        }
        func countChildren(_ from: Int) -> Int {
            // 数这个容器的直接子项（只在需要显示「N 项」时扫一遍，跳过字符串和更深的层）
            var j = from + 1, depth = 0, n = 0, any = false
            while j < b.count {
                let c = b[j]
                if c == UInt8(ascii: "\"") {
                    j += 1
                    while j < b.count, b[j] != UInt8(ascii: "\"") { j += b[j] == UInt8(ascii: "\\") ? 2 : 1 }
                    if depth == 0 { any = true }
                } else if c == UInt8(ascii: "{") || c == UInt8(ascii: "[") {
                    if depth == 0 { any = true }
                    depth += 1
                } else if c == UInt8(ascii: "}") || c == UInt8(ascii: "]") {
                    if depth == 0 { return any ? n + 1 : 0 }
                    depth -= 1
                } else if c == UInt8(ascii: ","), depth == 0 {
                    n += 1
                } else if depth == 0, c > 0x20 {
                    any = true
                }
                j += 1
            }
            return n
        }

        /// 写一个值。`prefix` 是这一行前面的键（已转义、已上色），`comma` 是后面要不要逗号。
        func value(prefix: String, comma: Bool, depth: Int) -> Bool {
            guard depth <= jsonTreeMaxDepth else { return false }
            skipWS()
            guard i < b.count else { return false }
            let c = b[i]
            let tail = comma ? "<span class=\"hljs-punctuation\">,</span>" : ""
            if c == UInt8(ascii: "{") || c == UInt8(ascii: "[") {
                let isObj = c == UInt8(ascii: "{")
                let open = isObj ? "{" : "[", close = isObj ? "}" : "]"
                let closeByte = isObj ? UInt8(ascii: "}") : UInt8(ascii: "]")
                let n = countChildren(i)
                i += 1
                skipWS()
                if n == 0 || (i < b.count && b[i] == closeByte) {
                    i += 1
                    out += "<div class=\"cc-r\">\(prefix)<span class=\"hljs-punctuation\">\(open)\(close)</span>\(tail)</div>"
                    return true
                }
                out += "<details open><summary>\(prefix)<span class=\"hljs-punctuation\">\(open)</span>"
                out += "<span class=\"cc-f\"> … \(n) 项 \(close)\(comma ? "," : "")</span></summary><div class=\"cc-in\">"
                var k = 0
                while true {
                    skipWS()
                    var p = ""
                    if isObj {
                        guard i < b.count, b[i] == UInt8(ascii: "\"") else { return false }
                        p = "<span class=\"hljs-attr\">\(escapeHTML(readString()))</span><span class=\"hljs-punctuation\">:</span> "
                        skipWS()
                        guard i < b.count, b[i] == UInt8(ascii: ":") else { return false }
                        i += 1
                    }
                    k += 1
                    guard value(prefix: p, comma: k < n, depth: depth + 1) else { return false }
                    skipWS()
                    guard i < b.count else { return false }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == closeByte { i += 1; break }
                    return false
                }
                out += "</div><span class=\"hljs-punctuation\">\(close)</span>\(tail)</details>"
                return true
            }
            let v: String, cls: String
            if c == UInt8(ascii: "\"") {
                v = readString(); cls = "hljs-string"
            } else {
                v = readScalar()
                guard !v.isEmpty else { return false } // `[1,]` 这种尾逗号（有的平台的 JSONSerialization 放行）
                cls = (v == "true" || v == "false" || v == "null") ? "hljs-literal" : "hljs-number"
            }
            out += "<div class=\"cc-r\">\(prefix)<span class=\"\(cls)\">\(escapeHTML(v))</span>\(tail)</div>"
            return true
        }
        guard value(prefix: "", comma: false, depth: 0) else { return nil }
        return out
    }

    /// JSON 树 → 一整页。
    static func jsonTreePage(_ tree: String, style: Style, note: String? = nil) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">\(cspMeta)\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <style>\(css(style))</style></head><body class="src code">\(noteBlock(note))\
        <div class="hljs cc-json">\(tree)</div></body></html>
        """
    }
}
