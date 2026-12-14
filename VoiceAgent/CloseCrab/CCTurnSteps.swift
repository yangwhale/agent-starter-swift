import Foundation

/// 步骤详情页的**纯逻辑**：一轮的步骤怎么攒、怎么跟服务端完整版对、怎么分层、回复对哪一轮。
/// **只依赖 Foundation，离线可测**（`Tests/CCTurnStepsTests.swift`）。
///
/// Chris 2026-12-14 批的设计稿「CloseCrab App · 步骤详情页设计」MVP：点「处理中」卡片（或回复下面的
/// 列表图标）→ iPhone 推进一页步骤详情、Mac / iPad 原生 inspector；顶上信息条，下面浅色分组的步骤列表（12-14 下午改，原来是深色代码面板）；
/// 主 agent 页在派活的位置放子 agent 卡片，点进去是子 agent 自己的页（§8 分层导航）。
///
/// ## 数据三路（服务端字段表在 CloseCrab `docs/bot-state-protocol.md`）
///
/// | | 走哪 | 这里怎么用 |
/// |---|---|---|
/// | 实时步骤 | 数据包 `cc.bot.step` `{log, n, sub, lines, spawn?}` | `Record.ingest`：按序号 `n` 接上，跳号记「丢了几行」 |
/// | 这一轮是谁 | 属性 `cc.bot.state.log` | 一轮开始时建 `Record` |
/// | 完整版 | RPC `cc.turn.steps {log, since}` | 一轮结束 / 进历史轮次时拉，`Record.replace` 换掉实时那份 |
///
/// ## 老服务端
///
/// 没有 `log` ⇒ 不建 `Record` ⇒ 卡片不可点、回复下面不挂入口 —— 跟原来一样，不报错。
/// 有 `log` 没有 `n`（不会出现，但解码照样宽松）⇒ 按到达顺序接。
nonisolated enum CCTurnSteps {
    /// RPC 名。逐字对齐 CloseCrab `core/turn_steps.py` 的 `STEPS_RPC`。
    static let rpcMethod = "cc.turn.steps"
    /// 一次最多翻几页（服务端每页 14 KB，最长的一轮也就几页）。
    static let maxPages = 20
    /// 每个 agent（主 / 每个子 agent）最多留多少行。设计稿：按 sub 分桶，每桶上限 500 行。
    static let bucketMax = 500
    /// 回复下面挂「N 步 ›」的最近几轮。
    static let recentTurns = 20
    /// 一轮结束后多久内出现的回复算这一轮的（回复要等 TTS 开播才发，会比一轮结束晚几秒到几十秒）。
    static let replyGrace: TimeInterval = 180

    static func request(log: String, since: Int) -> String {
        let obj: [String: Any] = ["log": log, "since": since]
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    // MARK: - 一行是什么

    enum Kind: Equatable, Sendable {
        /// 工具调用：图标（emoji）、工具名、后面那截（命令 / 路径 / 搜索词）。
        case tool(icon: String, name: String, body: String)
        /// `   ↳ 结果第一行`
        case result(String)
        /// `💬 中途说的话`
        case say(String)
        /// `⋯ 省略 N 行 ⋯`（服务端头 50 ＋ 尾 150 截掉的）
        case omitted(Int)
        /// 认不出的（照原样画）
        case other(String)
    }

    /// 服务端 `_format_step` 的格式 → 分类。规则：`   ↳ ` 开头是结果；`💬 ` 开头是说的话；
    /// `⋯ 省略 N 行 ⋯` 是省略行；`<图标> <名字>: <内容>` 或 `<图标> <名字>` 是工具。
    static func kind(_ line: String) -> Kind {
        if line.hasPrefix("   ↳") {
            return .result(String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces))
        }
        if line.hasPrefix("💬") {
            return .say(String(line.dropFirst(1)).trimmingCharacters(in: .whitespaces))
        }
        if let n = omittedCount(line) { return .omitted(n) }
        // 「图标 名字: 内容」—— 图标是第一个空格前那截，名字到第一个「: 」为止。
        guard let sp = line.firstIndex(of: " ") else { return .other(line) }
        let icon = String(line[..<sp])
        // 图标得是非 ASCII 的一小截（emoji 可能是多个标量，如 ✏️），否则不认
        guard !icon.isEmpty, icon.unicodeScalars.count <= 4,
              icon.unicodeScalars.allSatisfy({ !$0.isASCII }) else { return .other(line) }
        let rest = line[line.index(after: sp)...]
        if let colon = rest.range(of: ": ") {
            let name = String(rest[..<colon.lowerBound])
            guard !name.isEmpty, !name.contains(" ") else { return .other(line) }
            return .tool(icon: icon, name: name, body: String(rest[colon.upperBound...]))
        }
        let name = String(rest)
        guard !name.isEmpty, !name.contains(" ") else { return .other(line) }
        return .tool(icon: icon, name: name, body: "")
    }

    static func omittedCount(_ line: String) -> Int? {
        guard line.hasPrefix("⋯ 省略 "), line.hasSuffix(" 行 ⋯") else { return nil }
        let mid = line.dropFirst("⋯ 省略 ".count).dropLast(" 行 ⋯".count)
        return Int(mid)
    }

    /// 是不是一行工具调用（「N 步」只数这个，不数 ↳ 和 💬 —— 设计稿 §1）。
    static func isTool(_ line: String) -> Bool {
        if case .tool = kind(line) { return true }
        return false
    }

    /// 长按「复制命令 / 复制路径」取的那一截：反引号里的东西（Bash 的命令、Read / Edit 的路径）。
    static func quoted(_ body: String) -> String? {
        guard let a = body.firstIndex(of: "`") else { return nil }
        let after = body.index(after: a)
        guard let b = body[after...].firstIndex(of: "`"), b > after else { return nil }
        return String(body[after ..< b])
    }

    /// 工具那行后半截拆成「行内代码块」和后面的说明：`` `a.swift` (3→5 行) `` → ("a.swift", "(3→5 行)")。
    /// 详情页把前一截画成浅灰底等宽小字，后一截画次要字。不是反引号开头的（`/pat/ in p`、`query=x`）整截当代码。
    static func codeSplit(_ body: String) -> (code: String, rest: String) {
        guard body.hasPrefix("`"), let q = quoted(body) else { return (body, "") }
        let rest = body.dropFirst(q.count + 2).trimmingCharacters(in: .whitespaces)
        return (q, rest)
    }

    /// 默认折不折：说的话超过 3 行（或超长）、命令超过约 2 行宽就折，点一下展开（设计稿 §2）。
    static func foldable(_ line: String) -> Bool {
        switch kind(line) {
        case let .say(t): return t.split(separator: "\n", omittingEmptySubsequences: false).count > 3 || t.count > 180
        case let .tool(_, _, body): return body.count > 120
        case let .result(t): return t.count > 120
        default: return false
        }
    }

    // MARK: - 数据包 / 回包

    /// 派出的一个子 agent（`cc.bot.step.spawn[]` / `cc.turn.steps.spawns[]`）。
    struct Spawn: Codable, Equatable, Sendable {
        var sub: String
        var desc: String = ""
        var bg: Bool = false
        var kind: String = ""
        /// 派它的那个 agent 的短钥匙（主 agent 派的为空）
        var par: String = ""
        /// 派活那一行的位置：实时包里是序号 `n`，回包里是 `steps[]` 下标 `at`（可能为 null）。统一存这里。
        var at: Int?

        enum K: String, CodingKey { case sub, desc, bg, kind, par, n, at }

        init(sub: String, desc: String = "", bg: Bool = false, kind: String = "", par: String = "", at: Int? = nil) {
            self.sub = sub
            self.desc = desc
            self.bg = bg
            self.kind = kind
            self.par = par
            self.at = at
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            sub = try c.decode(String.self, forKey: .sub)
            desc = (try? c.decodeIfPresent(String.self, forKey: .desc)) ?? ""
            bg = (try? c.decodeIfPresent(Bool.self, forKey: .bg)) ?? false
            kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? ""
            par = (try? c.decodeIfPresent(String.self, forKey: .par)) ?? ""
            at = (try? c.decodeIfPresent(Int.self, forKey: .n)) ?? (try? c.decodeIfPresent(Int.self, forKey: .at))
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: K.self)
            try c.encode(sub, forKey: .sub)
            try c.encode(desc, forKey: .desc)
            try c.encode(bg, forKey: .bg)
            try c.encode(kind, forKey: .kind)
            try c.encode(par, forKey: .par)
            try c.encodeIfPresent(at, forKey: .at)
        }
    }

    /// `cc.bot.step` 数据包。老服务端只有 `v / sub / lines`，其余都可缺。
    struct Packet: Decodable, Equatable, Sendable {
        var log: String?
        var n: Int?
        var sub: String = ""
        var lines: [String] = []
        var spawn: [Spawn] = []

        enum K: String, CodingKey { case log, n, sub, lines, spawn }

        init(log: String? = nil, n: Int? = nil, sub: String = "", lines: [String] = [], spawn: [Spawn] = []) {
            self.log = log
            self.n = n
            self.sub = sub
            self.lines = lines
            self.spawn = spawn
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            let l = try? c.decodeIfPresent(String.self, forKey: .log)
            log = (l?.isEmpty == false) ? l : nil
            n = try? c.decodeIfPresent(Int.self, forKey: .n)
            sub = (try? c.decodeIfPresent(String.self, forKey: .sub)) ?? ""
            lines = (try? c.decodeIfPresent([String].self, forKey: .lines)) ?? []
            spawn = (try? c.decodeIfPresent([Spawn].self, forKey: .spawn)) ?? []
        }

        static func parse(_ data: Data) -> Packet? {
            try? JSONDecoder().decode(Packet.self, from: data)
        }
    }

    /// `cc.turn.steps` 的一页。键名逐字对齐 CloseCrab `TurnStepStore.page`。
    struct Page: Decodable, Equatable, Sendable {
        var ok = false
        var log = ""
        var src = ""
        var status = ""
        var total = 0
        var steps: [String] = []
        var subs: [String]?
        var spawns: [Spawn]?
        var more = false
        var next = 0
        var started: Double?
        var duration: Double?
        var ctxPct: Int?
        var turnNo: Int?
        var worker: String?
        var model: String?
        var task: String?
        /// 这一轮的概括式短标题（服务端 12-14 晚起；老服务端 / 还没生成好就不带）
        var title: String?
        var error: String?

        enum K: String, CodingKey {
            case ok, log, src, status, total, steps, subs, spawns, more, next, started, duration
            case worker, model, task, title, error
            case ctxPct = "ctx_pct"
            case turnNo = "turn_no"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: K.self)
            ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? false
            log = (try? c.decodeIfPresent(String.self, forKey: .log)) ?? ""
            src = (try? c.decodeIfPresent(String.self, forKey: .src)) ?? ""
            status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? ""
            total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? 0
            steps = (try? c.decodeIfPresent([String].self, forKey: .steps)) ?? []
            subs = try? c.decodeIfPresent([String].self, forKey: .subs)
            spawns = try? c.decodeIfPresent([Spawn].self, forKey: .spawns)
            more = (try? c.decodeIfPresent(Bool.self, forKey: .more)) ?? false
            next = (try? c.decodeIfPresent(Int.self, forKey: .next)) ?? 0
            started = try? c.decodeIfPresent(Double.self, forKey: .started)
            duration = try? c.decodeIfPresent(Double.self, forKey: .duration)
            ctxPct = Self.int(c, .ctxPct)
            turnNo = Self.int(c, .turnNo)
            worker = try? c.decodeIfPresent(String.self, forKey: .worker)
            model = try? c.decodeIfPresent(String.self, forKey: .model)
            task = try? c.decodeIfPresent(String.self, forKey: .task)
            title = try? c.decodeIfPresent(String.self, forKey: .title)
            error = try? c.decodeIfPresent(String.self, forKey: .error)
        }

        private static func int(_ c: KeyedDecodingContainer<K>, _ k: K) -> Int? {
            if let v = try? c.decodeIfPresent(Int.self, forKey: k) { return v }
            if let d = try? c.decodeIfPresent(Double.self, forKey: k), d.isFinite { return Int(d.rounded()) }
            return nil
        }

        static func parse(_ raw: String) -> Page? {
            guard let d = raw.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(Page.self, from: d)
        }
    }

    // MARK: - 一轮

    /// 一行，带它在这一轮里的位置和是谁的（`sub` 空＝主 agent）。
    struct Row: Equatable, Identifiable, Sendable {
        var idx: Int
        var text: String
        var sub: String
        var id: Int { idx }
    }

    /// 某一层页面里的一项：一行，或一张子 agent 卡片（代替原来那行「🤖 Agent: …」）。
    enum Item: Equatable, Identifiable, Sendable {
        case line(Row)
        case card(Spawn)
        var id: String {
            switch self {
            case let .line(r): "l\(r.idx)"
            case let .card(s): "c\(s.sub)"
            }
        }
    }

    struct Record: Equatable, Sendable {
        var log: String
        var rows: [Row] = []
        /// 按派出先后（同一个 sub 后到的覆盖前一个的字段，位置不变）
        var spawns: [Spawn] = []
        /// 下一行该是第几行（实时序号）
        var nextN = 0
        /// 实时那份丢了几行（序号跳过去的）。完整版替换后清零。
        var missing = 0
        /// 已经拿服务端完整版换过了
        var complete = false
        var startedAt: Date?
        var endedAt: Date?
        /// running / done / error / interrupted（服务端口径）
        var status = "running"
        var duration: Double?
        var ctxPct: Int?
        var turnNo: Int?
        var worker = ""
        var model = ""
        var task = ""
        /// 服务端给的概括式短标题（`cc.bot.state.title` / `cc.turn.steps.title`）。空＝还没有，标题用截断兜底。
        var title = ""

        init(log: String, startedAt: Date? = nil) {
            self.log = log
            self.startedAt = startedAt
        }

        /// 一轮开始建记录。`stateLog` / `stateTask`：手上那份 `cc.bot.state` 说的是哪一轮、任务是什么。
        ///
        /// ⚠️ **只有快照说的就是这一轮时才拿它的任务。** 一轮结束后服务端那份快照的 `task` 不清，
        /// 下一轮开始那一刻 App 手上还是上一轮的快照（新快照还没到、或者步骤包比属性先到）——
        /// 原来不看 log 直接抄，详情页「任务：」就挂上了上一句话（Chris 2026-12-14 11:34 截图：
        /// 这一轮是「启动两个 sub agent 试试」，显示的是 11:32 那句「多这一行有必要吗…」）。
        static func begin(log: String, startedAt: Date?, stateLog: String?, stateTask: String,
                          stateTitle: String? = nil) -> Record {
            var r = Record(log: log, startedAt: startedAt)
            if stateLog == log {
                r.task = CCTurnSteps.pureTask(stateTask)
                r.title = (stateTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return r
        }

        /// 收到一份 `cc.bot.state`：说的是这一轮、而且带了任务 ⇒ 以它为准（服务端一轮开始就定死，不会中途变）。
        /// 标题同理：说的是这一轮、带了非空 `title` 就记下（它比任务晚到 1 秒左右；空串不清掉已有的）。
        mutating func noteState(log stateLog: String?, task t: String, title tt: String? = nil) {
            guard stateLog == log else { return }
            let clean = CCTurnSteps.pureTask(t)
            if !clean.isEmpty { task = clean }
            let ct = (tt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !ct.isEmpty { title = ct }
        }

        /// 收一包实时步骤。返回这一包是不是带来了新行。
        @discardableResult
        mutating func ingest(_ p: Packet) -> Bool {
            var lines = p.lines
            if let n = p.n {
                if n > nextN { missing += n - nextN; nextN = n }
                if n < nextN {
                    // 跟已有的重叠（重发 / 乱序）：只要没见过的那截
                    let skip = nextN - n
                    if skip >= lines.count { mergeSpawns(p.spawn); return false }
                    lines.removeFirst(skip)
                }
            }
            for l in lines where !l.isEmpty {
                append(Row(idx: nextN, text: l, sub: p.sub))
                nextN += 1
            }
            mergeSpawns(p.spawn)
            return !lines.isEmpty
        }

        private mutating func append(_ r: Row) {
            rows.append(r)
            // 每个 agent 最多留 bucketMax 行：超了删它自己最旧的一行（别人的不动）
            var count = 0
            var firstIdx: Int?
            for (i, x) in rows.enumerated() where x.sub == r.sub {
                count += 1
                if firstIdx == nil { firstIdx = i }
            }
            if count > CCTurnSteps.bucketMax, let f = firstIdx { rows.remove(at: f) }
        }

        mutating func mergeSpawns(_ items: [Spawn]) {
            for s in items where !s.sub.isEmpty {
                if let i = spawns.firstIndex(where: { $0.sub == s.sub }) {
                    var merged = s
                    if merged.at == nil { merged.at = spawns[i].at }
                    if merged.desc.isEmpty { merged.desc = spawns[i].desc }
                    spawns[i] = merged
                } else {
                    spawns.append(s)
                }
            }
        }

        /// 拿服务端完整版（几页拼好的）换掉实时那份。
        ///
        /// - 完整版带 `subs`（内存那份）：整份换，子 agent 分层照旧；
        /// - 不带 `subs`（Firestore 那份是纯字符串）而实时那份**有**子 agent 的行：**保留实时那份**，
        ///   只更新信息条那几格 —— 换了就分不了层了；实时那份没有子 agent 的行就照换（主 agent 一层，换了更全）。
        mutating func replace(steps: [String], subs: [String]?, spawns newSpawns: [Spawn]?, meta: Page) {
            let liveHasSubs = rows.contains { !$0.sub.isEmpty }
            if subs != nil || !liveHasSubs {
                let ss = subs ?? []
                rows = steps.enumerated().map { i, t in Row(idx: i, text: t, sub: i < ss.count ? ss[i] : "") }
                nextN = steps.count
                missing = 0
                if let newSpawns {
                    // 回包里的 at 是新下标，整份换
                    spawns = newSpawns
                } else if subs != nil {
                    spawns = []
                }
            }
            complete = true
            if !meta.status.isEmpty { status = meta.status }
            if let d = meta.duration { duration = d }
            if let c = meta.ctxPct { ctxPct = c }
            if let t = meta.turnNo { turnNo = t }
            if let w = meta.worker, !w.isEmpty { worker = w }
            if let m = meta.model, !m.isEmpty { model = m }
            // 服务端那份是按日志 id 认的，最准：有就用它（不再只在本地为空时才填 —— 本地那份可能是错抄的上一轮）。
            if let t = meta.task {
                let clean = CCTurnSteps.pureTask(t)
                if !clean.isEmpty { task = clean }
            }
            if let t = meta.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { title = t }
            if startedAt == nil, let s = meta.started { startedAt = Date(timeIntervalSince1970: s) }
        }

        /// 这一层（`sub` 空＝主 agent）的项：自己的行，派活那一行换成子 agent 卡片。
        ///
        /// - 卡片的位置用 `Spawn.at`（派活那一行的序号 / 下标）；对不上任何一行的（位置丢了、那一行被省掉了）
        ///   按派出顺序补在最后。
        /// - 有步骤、但这一轮没派过它的子 agent（`spawns` 里没有）：**不画**，它的行也不混进主线。
        ///   原来（设计稿 §7）在主 agent 页补一张「不知道谁派的」卡片 —— 2026-12-14 16:13 Chris 截图：
        ///   16:11 那一轮只派了一个子助手，步骤页却多出 16:04 派的那个（bot 重启后服务端认不出它是谁的，
        ///   把它的步骤记进了正在跑的这一轮），角标只数 `spawns` 是 1，步骤页是 2。
        ///   归属以服务端记的 `spawns` 为准（派它的那一轮，或者 SendMessage 恢复它的那一轮），宁可不显示。
        func items(for sub: String) -> [Item] {
            let children = spawns.filter { $0.par == sub }
            var byAt: [Int: Spawn] = [:]
            for c in children { if let a = c.at { byAt[a] = c } }
            var placed = Set<String>()
            var out: [Item] = []
            for r in rows where r.sub == sub {
                if let c = byAt[r.idx], !placed.contains(c.sub) {
                    out.append(.card(c))
                    placed.insert(c.sub)
                } else {
                    out.append(.line(r))
                }
            }
            for c in children where !placed.contains(c.sub) {
                out.append(.card(c))
            }
            return out
        }

        /// 这一层的直接下级（卡片顺序）。顶部那排小胶囊用。
        func children(of sub: String) -> [Spawn] {
            items(for: sub).compactMap { (item: Item) -> Spawn? in
                if case let .card(s) = item { return s }
                return nil
            }
        }

        /// 某个 agent 自己调了几次工具（只数它自己的行）。
        func toolCount(sub: String) -> Int {
            rows.reduce(0) { $0 + ($1.sub == sub && CCTurnSteps.isTool($1.text) ? 1 : 0) }
        }

        /// 整轮调了几次工具（含子 agent）。回复下面「N 步」的口径。
        var totalTools: Int { rows.reduce(0) { $0 + (CCTurnSteps.isTool($1.text) ? 1 : 0) } }

        /// 某个 agent 的最新一行（卡片上那行灰字的兜底）。
        func lastLine(sub: String) -> String? {
            rows.last { $0.sub == sub && CCTurnSteps.isTool($0.text) }?.text
        }

        func spawn(_ sub: String) -> Spawn? { spawns.first { $0.sub == sub } }

        /// 「复制全部」：这一层的行原样拼起来（子 agent 的行不混进来）。
        func copyText(sub: String) -> String {
            rows.filter { $0.sub == sub }.map(\.text).joined(separator: "\n")
        }
    }

    // MARK: - 回复 ↔ 哪一轮（MVP 按先后顺序推断，设计稿 §10）

    /// 本地记的一轮（只为了给回复挂「N 步 ›」，最近 20 轮存 UserDefaults）。
    struct TurnRef: Codable, Equatable, Sendable {
        var log: String
        var start: Date
        var end: Date
        var tools: Int
        var duration: Double
    }

    /// 回复气泡 id → 它属于哪一轮。
    ///
    /// **服务端明说了的先用**（`explicit`：回复行 id → 日志 id，2026-12-14 起服务端每条 `ccr-<fid>` 回复都带
    /// `cc.reply.meta {fid, log}`；空串＝明说「不属于任何一轮」，例如后台子 agent 跑完的回报）：
    /// - 明说属于某一轮、本地记着那一轮且它调过工具 ⇒ 挂那一轮；记不着 ⇒ 不挂（不拿它去猜）；
    /// - 明说不属于任何一轮 ⇒ 不挂；
    /// - 被明说认领过的轮次，不再参与下面的猜测。
    ///
    /// 剩下的（老服务端、补拉来的老行）照老规则猜：每一轮（只看调过工具的）在「它开始 → 下一轮开始
    /// （没有下一轮就是它结束后 3 分钟）」这个窗里、而且不晚于「它结束后 3 分钟」，**最后一条** bot 回复算它的。
    ///
    /// ⚠️ 为什么光靠猜不行（Chris 12-14 15:35「后面执行的任务会把前面任务的显示弄没，连按钮都不见了」）：
    /// 回复文字以前要排到 TTS 开播才发，第一轮的回复比第二轮开始还晚到 ⇒ 落进第二轮的窗、第一轮的图标消失；
    /// 后台子 agent 跑完的短回报落在一轮结束后 3 分钟里 ⇒ 成了「最后一条」，把图标抢走。
    static func assign(turns: [TurnRef], replies: [(id: String, date: Date)],
                       explicit: [String: String] = [:]) -> [String: TurnRef] {
        var out: [String: TurnRef] = [:]
        var claimed = Set<String>()
        let byLog = Dictionary(turns.map { ($0.log, $0) }, uniquingKeysWith: { _, b in b })
        for r in replies {
            guard let log = explicit[r.id] else { continue }
            guard !log.isEmpty else { continue }
            claimed.insert(log)
            if let t = byLog[log], t.tools > 0 { out[r.id] = t }
        }
        let open = replies.filter { explicit[$0.id] == nil }
        let sorted = turns.sorted { $0.start < $1.start }
        for (i, t) in sorted.enumerated() where t.tools > 0 && !claimed.contains(t.log) {
            var upper = t.end.addingTimeInterval(replyGrace)
            if i + 1 < sorted.count { upper = min(upper, sorted[i + 1].start) }
            let hit = open.filter { $0.date >= t.start && $0.date <= upper }.max { $0.date < $1.date }
            if let hit, out[hit.id] == nil { out[hit.id] = t }
        }
        return out
    }

    /// 只留最近 `recentTurns` 轮（按开始时间），同一个 log 后到的覆盖。
    static func remember(_ refs: [TurnRef], adding r: TurnRef) -> [TurnRef] {
        var all = refs.filter { $0.log != r.log }
        all.append(r)
        all.sort { $0.start < $1.start }
        if all.count > recentTurns { all.removeFirst(all.count - recentTurns) }
        return all
    }

    // MARK: - 字

    /// 「任务」去掉通道标记：`[channel: voice]` `[当前时间: …]` `[from: 飞书私聊]` `[来自 …]`。
    /// 跟 CloseCrab `core/step_format.py` 的 `pure_user_text` 同一条规则。新服务端发来的已经去过了，
    /// 这里兜没重启的老服务端 —— 它从 Firestore 读历史轮次时给的是带标记的原文。
    static func pureTask(_ s: String) -> String {
        s.replacing(#/\[(?:channel|当前时间|from|来自)[^\]]*\]\s*/#, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 「💬 说的话」显示前去掉语音的语气标签（`[casually]` `[thinking]` `[friendly]`…）：
    /// 那是给 TTS 念的，详情页上看着像乱码。只认方括号里全是小写英文字母和空格的那种，别的方括号不动。
    static func sayText(_ s: String) -> String {
        s.replacing(#/\[[a-z][a-z ]{2,23}\]\s*/#, with: "")
    }

    /// 「41秒」「1分12秒」「1时05分」—— 入口小字和信息条共用。
    static func durationText(_ seconds: Double) -> String {
        let n = max(0, Int(seconds.rounded()))
        if n < 60 { return "\(n)秒" }
        if n < 3600 { return "\(n / 60)分" + String(format: "%02d秒", n % 60) }
        return "\(n / 3600)时" + String(format: "%02d分", (n % 3600) / 60)
    }

    /// 回复下面那个入口：「18 步 · 1分12秒 ›」。
    static func entryLabel(tools: Int, duration: Double) -> String {
        "\(tools) 步 · \(durationText(duration)) ›"
    }

    /// 信息条上的状态字。`live` 是这一轮还在跑时 `cc.bot.state` 那几样。
    static func statusText(status: String, on: Bool, wait: String, act: String) -> String {
        if on {
            if !wait.isEmpty { return "等你回话：" + wait }
            return act.isEmpty || act == "在想" ? "思考中" : act
        }
        switch status {
        case "done": return "已完成"
        case "error": return "出错"
        case "interrupted": return "被中断"
        case "running": return "进行中"
        default: return status.isEmpty ? "已结束" : status
        }
    }

    /// 子 agent 卡片的状态点和字（`tasks[].st`）。`turnOver`：派它那一轮已经结束了。
    static func taskBadge(st: String?, bg: Bool, turnOver: Bool) -> (symbol: String, text: String) {
        switch st ?? "" {
        case "running": return ("●", bg && turnOver ? "后台继续中" : "在跑")
        case "completed": return ("✓", "完成")
        case "failed": return ("✕", "失败")
        case "interrupted", "killed", "stopped": return ("⏸", "已中断")
        case "unknown": return bg ? ("●", "后台继续中") : ("?", "状态不明")
        default: return turnOver ? ("?", "状态不明") : ("●", "在跑")
        }
    }

    /// 面包屑：「聊天 › 本轮 › 子助手 3 › 孙助手 1」，层太深时中间折成「…」（最多显示 4 级）。
    /// 返回 (显示的字, 点它跳到第几级；-1 ＝ 聊天, 0 ＝ 本轮, …；nil ＝ 折起来的「…」不能点)。
    static func breadcrumb(_ titles: [String]) -> [(text: String, depth: Int?)] {
        var all: [(String, Int?)] = [("聊天", -1)]
        for (i, t) in titles.enumerated() { all.append((t, i)) }
        guard all.count > 4 else { return all }
        return [all[0], all[1], ("…", nil)] + all.suffix(2)
    }
}
