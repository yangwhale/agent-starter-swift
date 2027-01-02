import Foundation

/// 步骤页「点一行工具调用、原地展开完整命令和结果」的**纯逻辑**（2026-12-15，Chris 07:26：「你看这个显示的是不是有截断？」）。
/// **只依赖 Foundation，离线可测**（`Tests/CCStepDetailTests.swift`）。画法在 `CCStepsView.swift` 的 `CCStepsTerminal`。
///
/// 步骤页每行是服务端 `format_step` 给的一行摘要（命令第一行、150 字；结果第一行、100 字）—— 跟 Claude Code CLI 默认一样
/// 是省略显示。CLI 按 ctrl+o 展开，这里是**点一下那一行**：
///
/// - 第一次点：标成展开，本地没有详情就调 RPC `cc.turn.step.detail {log, n, r?, off?}`（服务端 `core/turn_steps.py`），
///   拿到前显示「加载中…」；
/// - 回包按字分页（每页 ≤ 14 KB）：`cmd_part` / `out_part` 分别接起来，`more` 就拿 `next` 当 `off` 再调；
///   中途两截总长变了（结果刚到 / 服务端淘汰了）就从 0 重拉一次；
/// - `full: false`（bot 重启过、只剩 Firestore 的截断版）：照显示截断版 ＋ 服务端那句 `note`；
/// - 再点一次收起。展开状态每行单独记（按 `log` ＋ 行号），离开页面再回来还在；
/// - 结果里的 ANSI 转义剥掉（服务端也剥过，这里兜老服务端和摘要行）。
///
/// 协议逐字对齐 CloseCrab `docs/livekit-cross-end-contract.md` 的 `cc.turn.step.detail` 那一行。
nonisolated enum CCStepDetail {
    static let rpcMethod = "cc.turn.step.detail"
    /// 一次展开最多翻几页（命令 ≤ 16000 字 ＋ 结果 ≤ 8 KB，最坏几页；防服务端出错时无限翻）。
    static let maxPages = 12
    /// 两截总长对不上时最多重拉几次。
    static let maxRestarts = 1

    static func request(log: String, n: Int, r: Int?, off: Int) -> String {
        var obj: [String: Any] = ["log": log, "n": n]
        if let r { obj["r"] = r }
        if off > 0 { obj["off"] = off }
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    // MARK: - 回包

    /// 一页。键名逐字对齐服务端 `TurnStepStore.detail_page`。
    struct Page: Decodable, Equatable, Sendable {
        var ok = false
        var log = ""
        var n = 0
        var line = ""
        var src = ""
        var tool: String?
        var full = false
        var hasOut = false
        var pending = false
        var lines: Int?
        var omitted: Int?
        var err = false
        var note: String?
        var cmdLen = 0
        var outLen = 0
        var off = 0
        var next = 0
        var more = false
        var cmdPart = ""
        var outPart = ""
        var error: String?

        enum K: String, CodingKey {
            case ok, log, n, line, src, tool, full, pending, lines, omitted, err, note, off, next, more, error
            case hasOut = "has_out"
            case cmdLen = "cmd_len"
            case outLen = "out_len"
            case cmdPart = "cmd_part"
            case outPart = "out_part"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? false
            log = (try? c.decodeIfPresent(String.self, forKey: .log)) ?? ""
            n = (try? c.decodeIfPresent(Int.self, forKey: .n)) ?? 0
            line = (try? c.decodeIfPresent(String.self, forKey: .line)) ?? ""
            src = (try? c.decodeIfPresent(String.self, forKey: .src)) ?? ""
            tool = try? c.decodeIfPresent(String.self, forKey: .tool)
            full = (try? c.decodeIfPresent(Bool.self, forKey: .full)) ?? false
            hasOut = (try? c.decodeIfPresent(Bool.self, forKey: .hasOut)) ?? false
            pending = (try? c.decodeIfPresent(Bool.self, forKey: .pending)) ?? false
            lines = try? c.decodeIfPresent(Int.self, forKey: .lines)
            omitted = try? c.decodeIfPresent(Int.self, forKey: .omitted)
            err = (try? c.decodeIfPresent(Bool.self, forKey: .err)) ?? false
            note = try? c.decodeIfPresent(String.self, forKey: .note)
            cmdLen = (try? c.decodeIfPresent(Int.self, forKey: .cmdLen)) ?? 0
            outLen = (try? c.decodeIfPresent(Int.self, forKey: .outLen)) ?? 0
            off = (try? c.decodeIfPresent(Int.self, forKey: .off)) ?? 0
            next = (try? c.decodeIfPresent(Int.self, forKey: .next)) ?? 0
            more = (try? c.decodeIfPresent(Bool.self, forKey: .more)) ?? false
            cmdPart = (try? c.decodeIfPresent(String.self, forKey: .cmdPart)) ?? ""
            outPart = (try? c.decodeIfPresent(String.self, forKey: .outPart)) ?? ""
            error = try? c.decodeIfPresent(String.self, forKey: .error)
        }

        static func parse(_ raw: String) -> Page? {
            guard let d = raw.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(Page.self, from: d)
        }
    }

    /// 拼好的一行完整版。
    struct Detail: Equatable, Sendable {
        var tool = ""
        var cmd = ""
        var out = ""
        var hasOut = false
        /// 工具还没回结果
        var pending = false
        var err = false
        /// 结果原文一共几行 / 中间省掉了几行（服务端头 40 ＋ 尾 20）
        var lines: Int?
        var omitted: Int?
        /// false ＝ 只剩截断版（`note` 说明原因）
        var full = true
        var note = ""
    }

    // MARK: - 分页拼接

    /// 一次展开的翻页过程。`add(page)` 喂一页，返回下一步做什么。
    struct Assembler: Equatable, Sendable {
        enum Step: Equatable, Sendable {
            /// 拿这个 off 再调一次
            case fetch(off: Int)
            /// 拼完了
            case done(Detail)
            /// 拉不到（服务端说没有 / 回包看不懂 / 翻页没进展）
            case failed(String)
        }

        private var cmd = ""
        private var out = ""
        private var first: Page?
        private(set) var pages = 0
        private(set) var restarts = 0
        /// 下一页该从哪儿开始（收到的页 `off` 跟它对不上就当乱序丢掉、重拉）
        private(set) var expectOff = 0

        init() {}

        mutating func add(_ p: Page?) -> Step {
            guard let p else { return .failed("bad_reply") }
            guard p.ok else { return .failed(p.error ?? "not_found") }
            pages += 1
            if pages > CCStepDetail.maxPages + CCStepDetail.maxRestarts * CCStepDetail.maxPages {
                return .failed("too_many_pages")
            }
            if let f = first, f.cmdLen != p.cmdLen || f.outLen != p.outLen || p.off != expectOff {
                // 中途变了：结果刚到、被淘汰、或者回包乱序 —— 从头再拉一次
                guard restarts < CCStepDetail.maxRestarts else { return .failed("unstable") }
                restarts += 1
                reset()
                return .fetch(off: 0)
            }
            if first == nil {
                guard p.off == 0 else { reset(); return .fetch(off: 0) }
                first = p
            }
            cmd += p.cmdPart
            out += p.outPart
            if p.more {
                guard p.next > p.off else { return .failed("no_progress") }
                expectOff = p.next
                return .fetch(off: p.next)
            }
            let f = first ?? p
            var d = Detail()
            d.tool = f.tool ?? ""
            d.cmd = cmd
            d.out = CCStepDetail.stripANSI(out)
            d.hasOut = f.hasOut
            d.pending = f.pending
            d.err = f.err
            d.lines = f.lines
            d.omitted = f.omitted
            d.full = f.full
            d.note = f.note ?? ""
            return .done(d)
        }

        private mutating func reset() {
            cmd = ""
            out = ""
            first = nil
            expectOff = 0
        }
    }

    // MARK: - 展开状态（每行单独记）

    /// 一个房间里所有展开过的行：展开没展开、拿到的详情、正在拉的。键＝`log` ＋ 行号。
    struct Book: Equatable, Sendable {
        private(set) var open: Set<String> = []
        private(set) var cache: [String: Detail] = [:]
        private(set) var loading: Set<String> = []
        private(set) var failed: [String: String] = [:]
        /// 缓存先后（旧在前），超过上限丢最旧的（收起的先丢）。
        private var order: [String] = []
        static let maxCache = 60

        init() {}

        static func key(log: String, n: Int) -> String { "\(log)#\(n)" }

        func isOpen(log: String, n: Int) -> Bool { open.contains(Self.key(log: log, n: n)) }
        func detail(log: String, n: Int) -> Detail? { cache[Self.key(log: log, n: n)] }
        func isLoading(log: String, n: Int) -> Bool { loading.contains(Self.key(log: log, n: n)) }
        func failure(log: String, n: Int) -> String? { failed[Self.key(log: log, n: n)] }

        /// 点一下：展开 ⇄ 收起。返回 true ＝ 该去拉详情了（刚展开、本地没有、也没在拉）。
        ///
        /// - 上次拿到的是「工具还没结果」那份（`pending`）：再展开要重拉；
        /// - 展开着但上次拉失败了：这一下是**重试**，不收起。
        mutating func toggle(log: String, n: Int) -> Bool {
            let k = Self.key(log: log, n: n)
            if open.contains(k) {
                if failed[k] != nil, !loading.contains(k) {
                    failed[k] = nil
                    return true
                }
                open.remove(k)
                return false
            }
            open.insert(k)
            failed[k] = nil
            if loading.contains(k) { return false }
            if let d = cache[k], !d.pending { return false }
            return true
        }

        /// 开始拉（调用方调 RPC 之前）。已经在拉就返回 false。
        mutating func begin(log: String, n: Int) -> Bool {
            let k = Self.key(log: log, n: n)
            guard !loading.contains(k) else { return false }
            loading.insert(k)
            return true
        }

        mutating func finish(log: String, n: Int, _ d: Detail) {
            let k = Self.key(log: log, n: n)
            loading.remove(k)
            failed[k] = nil
            cache[k] = d
            order.removeAll { $0 == k }
            order.append(k)
            while order.count > Self.maxCache {
                // 先丢收起着的最旧那条；全都展开着就丢最旧的
                let i = order.firstIndex { !open.contains($0) } ?? 0
                cache[order.remove(at: i)] = nil
            }
        }

        mutating func fail(log: String, n: Int, _ why: String) {
            let k = Self.key(log: log, n: n)
            loading.remove(k)
            failed[k] = why
        }
    }

    // MARK: - 字

    /// 去掉 ANSI 转义（CSI 颜色 / 光标、OSC 标题、单字符 ESC 序列）和别的控制字符（留换行和 tab），`\r\n` → `\n`。
    /// 规则跟服务端 `step_detail.strip_ansi` 一样。
    static func stripANSI(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return s }
        var out = String.UnicodeScalarView()
        let u = Array(s.unicodeScalars)
        var i = 0
        func isFinal(_ v: UInt32) -> Bool { v >= 0x40 && v <= 0x7E }
        while i < u.count {
            let v = u[i].value
            if v == 0x1B {
                guard i + 1 < u.count else { i += 1; continue }
                let nx = u[i + 1].value
                if nx == 0x5B { // CSI: ESC [ 参数 中间 结尾
                    var j = i + 2
                    while j < u.count, (0x30 ... 0x3F).contains(u[j].value) { j += 1 }
                    while j < u.count, (0x20 ... 0x2F).contains(u[j].value) { j += 1 }
                    i = j < u.count && isFinal(u[j].value) ? j + 1 : j
                } else if nx == 0x5D { // OSC: ESC ] … BEL 或 ESC \
                    var j = i + 2
                    while j < u.count {
                        if u[j].value == 0x07 { j += 1; break }
                        if u[j].value == 0x1B, j + 1 < u.count, u[j + 1].value == 0x5C { j += 2; break }
                        j += 1
                    }
                    i = j
                } else if (0x40 ... 0x5F).contains(nx) {
                    i += 2
                } else {
                    i += 1
                }
                continue
            }
            if v == 0x0D { // \r\n → \n；单独的 \r → \n
                out.append("\n")
                i += (i + 1 < u.count && u[i + 1].value == 0x0A) ? 2 : 1
                continue
            }
            if v == 0x0A || v == 0x09 || (v >= 0x20 && v != 0x7F) {
                out.append(u[i])
            }
            i += 1
        }
        return String(out)
    }

    /// 结果头上那行小字：「共 230 行 · 中间省略 170 行」（服务端没给行数就空）。
    static func outSummary(_ d: Detail) -> String {
        guard let n = d.lines, n > 0 else { return "" }
        if let o = d.omitted, o > 0 { return "共 \(n) 行 · 中间省略 \(o) 行" }
        return "共 \(n) 行"
    }

    /// 展开着、手上那份是「还没结果」、而这一行现在有结果了 ⇒ 该重拉（工具跑完那一刻自动补上结果）。
    static func needsRefresh(_ book: Book, log: String, n: Int, hasResult: Bool) -> Bool {
        guard hasResult, book.isOpen(log: log, n: n), !book.isLoading(log: log, n: n),
              let d = book.detail(log: log, n: n) else { return false }
        return d.pending
    }

    /// 拉不到时显示的字。
    static func failureText(_ why: String) -> String {
        switch why {
        case "not_found": "服务端没有这一轮的记录"
        case "not_tool", "bad_index": "这一行没有详情"
        case "offline": "bot 不在线，拉不到详情"
        default: "拉详情失败（\(why)），再点一次重试"
        }
    }
}
