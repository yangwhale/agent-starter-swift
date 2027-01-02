import Foundation

/// 步骤详情页「终端」那块的**纯逻辑**：服务端的步骤行 → Claude Code TUI 那样的一行行（`⏺ Bash(ls)` / `  ⎿  结果`）。
/// **只依赖 Foundation，离线可测**（`Tests/CCTermLinesTests.swift`）。画法在 `CCStepsView.swift` 的 `CCStepsPage.stepsList`。
///
/// Chris 2026-12-14 晚：步骤列表要跟他平时在终端里看 Claude Code 的输出「看着一样」—— 符号、配色、写法都照 CLI。
/// 下面每一条都在本机装的 CLI 包里核过（`@anthropic-ai/claude-code` **2.1.280**，
/// `~/.npm-global/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe`，bun 打包的单文件，JS 原文嵌在里面，
/// 下文说的变量名是那份压缩后 JS 里的名字，换版本会变）：
///
/// | 这里 | CLI 原文 |
/// |---|---|
/// | 圆点 `⏺` | `var xr=O()==="macos"?"⏺":"●"` —— macOS 上 ⏺、别的系统 ●。Chris 看的是 Mac 终端，两端都用 ⏺ |
/// | 圆点颜色 | ToolUseLoader `Fo`：`color:l?void 0:m?"error":"success",dimColor:l`（l＝还没结果、m＝出错） |
/// | 圆点闪 | 同上，`Bf(f&&!h)` 每 `FS=600` ms 在 ⏺ 和空格之间切（还没结果时才闪） |
/// | 工具名粗体＋括号 | 工具行 `e(Hd,{bold:!0,…,children:Co})` 后面接 `["(",ba,")"]` |
/// | 结果行 `  ⎿  ` | MessageResponse `De`：`dimColor:!0,children:["  ","⎿ \xA0"]`（⎿ 后面是空格＋不换行空格） |
/// | 出错的结果红字 | `h?e(n,{color:"error",wrap:"wrap",children:l})` |
/// | `… +N lines` | `function yve(e,t="line"){…return`… +${e} ${P(e,t)}`}`；折叠规则 `b()`：留 `d=3` 行，只多 1 行就不折 |
/// | Read / Write / Update / Search | 各工具的 `userFacingName`：Read＝`Brt`→"Read"；Write＝`wZe`→"Write"；Edit＝`Tie`→"Update"；Grep / Glob 都是 "Search" |
/// | Search 的参数 | `function c8({pattern:e,path:n},…){let s=[`pattern: "${e}"`];if(n)s.push(`path: "${…Do(n)}"`);return s.join(", ")}` |
/// | Agent 的名字 | `function lln(n,…)`：没写 subagent_type / general-purpose / worker ⇒ "Agent"，别的 ⇒ subagent_type 本身 |
/// | WebFetch / WebSearch | `S9t="Fetch"`；`userFacingName(){return"Web Search"}` |
/// | MCP 工具 | `` `${e} - ${se} (MCP)` ``（服务器名 - 工具名） |
/// | 路径 | `function Do(e)`：在 cwd 下给相对路径，在家目录下给 `~/…`，否则原样 —— App 不知道 bot 的 cwd，统一用 `~/` 那支 |
/// | 底下的转圈 | `ut=["\xB7","✢","*","✶","✻","✽"]` 正反各走一遍（非 ghostty 终端），`Math.floor(o/120)` ⇒ 120 ms 一帧，颜色 "claude" |
///
/// **服务端给的料比 CLI 少**（`core/step_format.py` 的 `format_step`）：结果只有第一行、截 100 字；
/// 没有 `is_error`、没有 tool_use id。所以：
/// - 出错靠结果第一行认（`isError`，前缀表是从本机近 30 天会话里 is_error=true 的结果统计出来的）；
/// - 结果跟工具按先后配对（一个结果配最早那个还没结果的工具）—— 并行调用、完成顺序跟调用顺序不一样时会配错，
///   要根治得服务端在 `↳` 行带上 tool_use id 和 is_error（第二步）。
nonisolated enum CCTermLines {
    /// 一个工具调用的状态（圆点颜色）。
    enum State: Equatable, Sendable {
        /// 还没结果：暗色圆点（这一轮还在跑时一闪一闪）
        case pending
        /// 有结果：绿点
        case ok
        /// 结果是报错：红点、结果红字
        case failed
    }

    /// 配到某个工具底下的那行结果。
    struct Result: Equatable, Sendable {
        var idx: Int
        var text: String
        var error: Bool
    }

    /// 终端里的一项。
    enum Entry: Equatable, Identifiable, Sendable {
        /// `⏺ Name(args) note` ＋（有的话）`  ⎿  结果`
        case tool(row: CCTurnSteps.Row, name: String, args: String, note: String, state: State, result: Result?)
        /// `⏺ 中途说的话`
        case say(row: CCTurnSteps.Row, text: String)
        /// 子 agent：`⏺ Agent(描述)`，点进去看它自己的步骤
        case card(CCTurnSteps.Spawn)
        /// 配不上工具的结果（它的工具行被省掉了 / 漏收了）：单独一行 `  ⎿  …`
        case orphan(Result)
        /// 服务端头 50 ＋ 尾 150 截掉的
        case omitted(idx: Int, count: Int)
        case other(row: CCTurnSteps.Row)

        var id: String {
            switch self {
            case let .tool(row, _, _, _, _, _): "l\(row.idx)"
            case let .say(row, _): "l\(row.idx)"
            case let .card(s): "c\(s.sub)"
            case let .orphan(r): "l\(r.idx)"
            case let .omitted(idx, _): "l\(idx)"
            case let .other(row): "l\(row.idx)"
            }
        }
    }

    // MARK: - 一层的项 → 终端行

    /// `items`：`Record.items(for:)` 的结果；`spawned`：真有派活那一行的子 agent（`Record.spawns` 的 sub）——
    /// 它们的卡片顶替了一行工具调用，要排进「等结果」的队里；「不知道谁派的」那种补出来的卡片不排。
    static func entries(_ items: [CCTurnSteps.Item], spawned: Set<String>) -> [Entry] {
        var out: [Entry] = []
        /// 还没结果的工具在 `out` 里的位置（卡片记 -1：它的结果吃掉、不画 —— 卡片自己显示子 agent 的状态）
        var waiting: [Int] = []
        /// 最近那块说的话拼起来的原文（见 `sayRaw`）；只在 `out.last` 还是那块时才接着拼。
        var sayAcc: String?
        for item in items {
            if case let .line(r) = item, case .say = CCTurnSteps.kind(r.text) {
                // 相邻的几行说的话（中间没有工具调用 / 卡片 / 省略行）拼成一个 ⏺ 块：
                // 老服务端把流式 worker（agy / jetski / gemini）的每个碎片记成一行，
                // 一段汇报在页面上碎成几十个 ⏺、切口在词中间（Chris 2026-12-14 20:38 截图）。
                // 新服务端已经合并，这里兜老数据和超过 2000 字被切开的长段。按原文直接拼（碎片边上本来就没有分隔）。
                let raw = sayRaw(r.text)
                if let acc = sayAcc, case let .say(first, _) = out.last {
                    let joined = acc + raw
                    sayAcc = joined
                    out[out.count - 1] = .say(row: first, text: sayDisplay(joined))
                } else {
                    sayAcc = raw
                    out.append(.say(row: r, text: sayDisplay(raw)))
                }
                continue
            }
            // 别的项进来会接在 `out` 后面，下一行说的话就看不到前面的块了（`out.last` 不再是 .say）；
            // 结果挂到前面的工具上、不新起一项，所以不打断说的话（晚到的 ↳ 夹在两段碎片中间时照样拼）。
            switch item {
            case let .card(s):
                out.append(.card(s))
                if spawned.contains(s.sub) { waiting.append(-1) }
            case let .line(r):
                switch CCTurnSteps.kind(r.text) {
                case let .tool(_, name, body):
                    let d = display(name: name, body: body)
                    out.append(.tool(row: r, name: d.name, args: d.args, note: d.note, state: .pending, result: nil))
                    waiting.append(out.count - 1)
                case let .result(t):
                    let res = Result(idx: r.idx, text: resultText(t), error: isError(t))
                    guard !waiting.isEmpty else { out.append(.orphan(res)); continue }
                    let at = waiting.removeFirst()
                    guard at >= 0, case let .tool(row, name, args, note, _, _) = out[at] else { continue }
                    out[at] = .tool(row: row, name: name, args: args, note: note,
                                    state: res.error ? .failed : .ok, result: res)
                case .say:
                    break   // 上面已经处理
                case let .omitted(n):
                    out.append(.omitted(idx: r.idx, count: n))
                    // 省掉的那截里可能有工具的结果，前面那些等结果的再也等不到了，别让后面的结果配到它们头上
                    waiting.removeAll()
                case .other:
                    out.append(.other(row: r))
                }
            }
        }
        return out
    }

    /// 一行说的话的原文：去掉开头的「💬」和紧跟的**一个**空格，别的空白原样留着
    /// （服务端把超长的一段切成几行时切口原样保留，`kind` 那种去头尾空白会把切口的空格 / 换行吃掉）。
    static func sayRaw(_ line: String) -> String {
        var s = Substring(line)
        if s.hasPrefix("💬") { s = s.dropFirst() }
        if s.hasPrefix(" ") { s = s.dropFirst() }
        return String(s)
    }

    /// 拼好的原文 → 显示的字（去语气标签、去头尾空白）。
    static func sayDisplay(_ raw: String) -> String {
        CCTurnSteps.sayText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 工具名和参数（照 CLI 的 userFacingName / renderToolUseMessage）

    /// 服务端那行（`⚡ Bash: \`ls\``）的名字和后半截 → CLI 的写法：名字、括号里那截、括号后面的灰字。
    static func display(name: String, body: String) -> (name: String, args: String, note: String) {
        switch name {
        case "Bash":
            return ("Bash", CCTurnSteps.quoted(body) ?? body, "")
        case "Read", "Write", "Edit":
            let parts = CCTurnSteps.codeSplit(body)
            return (name == "Edit" ? "Update" : name, tilde(parts.code), parts.rest)
        case "Grep":
            // 服务端：`/pat/` 或 `/pat/ in path`
            var pat = body
            var path = ""
            if body.hasPrefix("/"), let r = body.range(of: "/ in ", options: .backwards), r.lowerBound > body.startIndex {
                pat = String(body[body.index(after: body.startIndex) ..< r.lowerBound])
                path = String(body[r.upperBound...])
            } else if body.count >= 2, body.hasPrefix("/"), body.hasSuffix("/") {
                pat = String(body.dropFirst().dropLast())
            }
            return ("Search", searchArgs(pat, path), "")
        case "Glob":
            // 服务端：`pat` 或 `pat in path`
            if let r = body.range(of: " in ", options: .backwards) {
                return ("Search", searchArgs(String(body[..<r.lowerBound]), String(body[r.upperBound...])), "")
            }
            return ("Search", searchArgs(body, ""), "")
        case "Agent", "Task":
            return ("Agent", body, "")
        case "WebFetch":
            return ("Fetch", body, "")
        case "WebSearch":
            return ("Web Search", body, "")
        default:
            if name.hasPrefix("mcp__") {
                let rest = name.dropFirst("mcp__".count)
                if let sep = rest.range(of: "__") {
                    return ("\(rest[..<sep.lowerBound]) - \(rest[sep.upperBound...]) (MCP)", body, "")
                }
            }
            return (name, body, "")
        }
    }

    /// 子 agent 那一行的名字：CLI `lln` —— 没写类型 / general-purpose / worker 叫 Agent，别的直接用类型名。
    static func agentName(kind: String) -> String {
        kind.isEmpty || kind == "general-purpose" || kind == "worker" ? "Agent" : kind
    }

    /// CLI `c8`：`pattern: "x", path: "y"`。
    static func searchArgs(_ pattern: String, _ path: String) -> String {
        var s = "pattern: \"\(pattern)\""
        if !path.isEmpty { s += ", path: \"\(tilde(path))\"" }
        return s
    }

    /// 家目录换成 `~`（CLI `Do` 的那一支）：`/home/chrisya/x` → `~/x`，`/Users/chris/x` 同理。
    static func tilde(_ path: String) -> String {
        path.replacing(#/^/(?:home|Users)/[^/\s]+(?=/|$)/#, with: "~")
    }

    // MARK: - 结果

    /// 结果第一行是不是报错。服务端不给 is_error，按前缀认；前缀表来自本机近 30 天 is_error=true 的结果
    /// （`Exit code N` 占九成多，其余是工具自己的报错句）。
    static func isError(_ t: String) -> Bool {
        let s = t.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("<tool_use_error>") { return true }
        if s.wholeMatch(of: #/Exit code -?\d+.*/#) != nil { return true }
        for p in errorPrefixes where s.hasPrefix(p) { return true }
        return false
    }

    static let errorPrefixes = [
        "Error:", "Error executing tool", "File does not exist", "File content (", "The user doesn't want",
        "EISDIR:", "ENOENT:", "MCP error", "The operation was aborted", "Cannot create agent", "This agent is isolated",
    ]

    /// 显示用的结果：去掉 `<tool_use_error>…</tool_use_error>` 那层壳。
    static func resultText(_ t: String) -> String {
        t.replacing("<tool_use_error>", with: "").replacing("</tool_use_error>", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - 折叠（CLI `b()` / `yve`）

    /// CLI 的折叠规则：按终端宽度把每一行软折成几行（中日韩字占两格），留前 `keep` 行，剩下的写成 `… +N lines`；
    /// 只多出 1 行时不折（整段放出来，比写「+1 lines」省一行）。`columns` ≤ 0 当不知道宽度：只按换行符数。
    /// 返回放出来的那截和藏了几行（0 ＝ 没折）。
    static func fold(_ text: String, columns: Int, keep: Int = 3) -> (shown: String, hidden: Int) {
        var visual: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            visual.append(contentsOf: wrap(String(line), columns: columns))
        }
        let extra = visual.count - keep
        if extra <= 1 { return (text, 0) }
        return (visual.prefix(keep).joined(separator: "\n"), extra)
    }

    /// 一行按 `columns` 格软折（不按词，跟终端一样按格切）。
    static func wrap(_ line: String, columns: Int) -> [String] {
        guard columns > 0, width(line) > columns else { return [line] }
        var out: [String] = []
        var cur = ""
        var w = 0
        for ch in line {
            let cw = width(ch)
            if w + cw > columns, !cur.isEmpty {
                out.append(cur)
                cur = ""
                w = 0
            }
            cur.append(ch)
            w += cw
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// 「… +N lines」那行字（CLI `yve`：`… +${e} ${P(e,"line")}`，P 是单复数）。
    static func moreLines(_ n: Int) -> String {
        n <= 0 ? "" : "… +\(n) \(n == 1 ? "line" : "lines")"
    }

    /// 占几格：东亚宽字符（中日韩、全角、emoji）两格，别的一格。
    static func width(_ s: String) -> Int { s.reduce(0) { $0 + width($1) } }

    static func width(_ ch: Character) -> Int {
        guard let v = ch.unicodeScalars.first?.value else { return 0 }
        switch v {
        case 0x1100 ... 0x115F, 0x2E80 ... 0x303E, 0x3041 ... 0x33FF, 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF,
             0xA000 ... 0xA4CF, 0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF, 0xFE30 ... 0xFE4F, 0xFF00 ... 0xFF60,
             0xFFE0 ... 0xFFE6, 0x1F300 ... 0x1F64F, 0x1F900 ... 0x1F9FF, 0x20000 ... 0x3FFFD:
            return 2
        default:
            return 1
        }
    }

    // MARK: - 行内标记（CLI 的 markdown 渲染）

    /// 一段字的样子：普通、`代码`（CLI 用 `permission` 色画、去掉反引号）、**粗体**（亮白、去掉星号）。
    enum SpanKind: Equatable, Sendable {
        case plain, code, bold
    }

    struct Span: Equatable, Sendable {
        var text: String
        var kind: SpanKind
    }

    /// 把说的话里的行内标记拆开（12-15，Chris：页面里还露着 `**服务端**` 的星号，Claude Code 里是粗体，代码是柔蓝）。
    /// 规则只认最常见的两种，配不上的照原样留着（不吞字）：
    /// - `` `x` ``：同一行里成对的反引号，中间非空；里面不再认粗体；
    /// - `**x**`：同一行里成对的双星号，中间非空；
    /// 空段不出。
    static func spans(_ s: String) -> [Span] {
        let cs = Array(s)
        var out: [Span] = []
        var plain = ""
        func push(_ t: String, _ k: SpanKind) {
            if !t.isEmpty { out.append(Span(text: t, kind: k)) }
        }
        /// 从 `from` 起找同一行里的 `marker`，返回它的起点。
        func find(_ marker: [Character], from: Int) -> Int? {
            var j = from
            while j + marker.count <= cs.count {
                if cs[j] == "\n" { return nil }
                if Array(cs[j ..< j + marker.count]) == marker { return j }
                j += 1
            }
            return nil
        }
        var i = 0
        while i < cs.count {
            if cs[i] == "`", let end = find(["`"], from: i + 1), end > i + 1 {
                push(plain, .plain)
                plain = ""
                push(String(cs[i + 1 ..< end]), .code)
                i = end + 1
            } else if cs[i] == "*", i + 1 < cs.count, cs[i + 1] == "*",
                      let end = find(["*", "*"], from: i + 2), end > i + 2 {
                push(plain, .plain)
                plain = ""
                push(String(cs[i + 2 ..< end]), .bold)
                i = end + 2
            } else {
                plain.append(cs[i])
                i += 1
            }
        }
        push(plain, .plain)
        return out
    }

    // MARK: - 动的东西（CLI 的节拍）

    /// 圆点闪：600 ms 切一次（CLI `FS=600`）。
    static let blinkInterval: TimeInterval = 0.6
    /// 底下转圈：120 ms 一帧（CLI `Math.floor(o/120)`）。
    static let spinnerInterval: TimeInterval = 0.12
    /// 转圈的字（CLI `ut`，非 ghostty 终端那套）正着走一遍再倒着走一遍。
    static let spinnerFrames: [String] = {
        let f = ["·", "✢", "*", "✶", "✻", "✽"]
        return f + f.reversed()
    }()

    /// 第 `t` 秒该显示哪一帧。
    static func spinnerFrame(at t: TimeInterval) -> String {
        let i = Int((max(0, t) / spinnerInterval).rounded(.down)) % spinnerFrames.count
        return spinnerFrames[i]
    }

    /// 第 `t` 秒圆点亮不亮（还没结果、这一轮还在跑时才闪）。
    static func dotLit(at t: TimeInterval) -> Bool {
        Int((max(0, t) / blinkInterval).rounded(.down)) % 2 == 0
    }
}
