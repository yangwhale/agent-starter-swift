import Foundation

/// App「引用」第一期的**纯逻辑**（2026-12-15，Chris 23:25「引用功能 6 点全按推荐，开工第一期」）。
/// **只依赖 Foundation，离线可测**（`Tests/CCQuoteRulesTests.swift`）。设计稿 `docs/quote-design.md`（R1–R16）。
///
/// 管这几件事，界面只调它：
///
/// - **生成**：从一行聊天 / 一个附件 / 本机一段语音 / 「选择文字」页的选区，生成 `CCQuoteRef`（R2：哪些能引）
/// - **发**：`cc.post` 的 `quote` 字段（截 1500 字）、`cc.voice` 的 attribute `cc.quote`、`cc.caps` 判服务端支不支持
/// - **降级**：老服务端（`cc.caps` 里没有 `quote`）把引用折进正文，用飞书那套 `[引用消息 · …]\n> …\n\n正文`（R15）
/// - **显示**：引用条 / 气泡下引用块那一行字（`谁：内容`），去掉 markdown 符号
/// - **认前缀**：飞书引用回复同步过来的、老服务端降级发的，正文开头的 `[引用消息…]` 块拆出来画成引用块（§5）
/// - **跳回**：点引用去找原消息（按 id；自己打的字 id 对不上就按开头 40 字找，§4.2）
///
/// 标题行和截断跟服务端（CloseCrab `voice/app_quote.py`）逐字一致，改一边要改另一边。
nonisolated enum CCQuoteRules {
    // MARK: - 协议常量（逐字对齐服务端）

    /// 数据包 bot → 其他 App：一行带的引用，紧挨在那行 `lk.transcription` 之前。
    static let lineTopic = "cc.line.quote"
    /// `<房间>-speaker` 的参与者属性：服务端能力（JSON 数组）。有 `quote` 才走结构化引用。
    static let capsAttr = "cc.caps"
    static let capQuote = "quote"
    /// `cc.voice` 字节流 attributes 里带引用的键。
    static let voiceAttr = "cc.quote"

    /// App 送给服务端的引用文字最多这么多字（RPC 请求 ≤ 15 KiB：正文 2000 ＋ 引用 1500，全中文约 10.5 KB）。
    static let sendMax = 1500
    /// 超过 `sendMax` 时留前这么多 ＋「…」＋ 后 `sendTail`（共 1500 字）。
    static let sendHead = 1099
    static let sendTail = 400
    /// 按住说话带的整条引用只送这么多字：服务端按 id 去影子取全文（设计 T4 的稳妥写法，字节流头别塞太大）。
    /// 选中的一段（`part`）照送 `sendMax`，服务端没别处可取。
    static let voiceWholeMax = 200
    /// 正文上限（同 `CCAttachRules.maxTextChars`、服务端 `_CHAT_MAX_CHARS`）。折进正文后整条也不能超。
    static let bodyMax = 2000
    /// 显示名最多几个字（服务端也截 40）。
    static let nameMax = 40
    /// 「跳回原消息」按开头多少字找自己打的那条（id 对不上时）。
    static let matchPrefix = 40

    // MARK: - 生成（R2：哪些能引）

    /// 一行聊天（整条引用）。不能引的（「用时 · 步数」、空的、只有附件没有说明的）→ nil。
    ///
    /// - bot 回复 → `from: bot`、名字用 `botName`；提示行（`ccn-`）→ `from: notice`、名字「提示」；
    /// - 自己的话 → `from: me`、名字「我」；另一台设备的语音（带 `voiceRef` / `ccv-`）→ `kind: voice`，文字去掉「🎤 」；
    /// - 带附件的行引的是**说明文字**（引单个附件走 `make(att:…)`）；说明是空的就不能引；
    /// - 带引用的行只引它自己的正文，不套娃（`text` 本来就只有正文；飞书 / 降级前缀先拆掉）。
    /// `@MainActor`：`CCChatHistory.Line` 的成员在工程默认隔离（MainActor）下，从 nonisolated 里读不到。
    @MainActor
    static func make(line: CCChatHistory.Line, botName: String, caption: String? = nil) -> CCQuoteRef? {
        if line.isTally { return nil }
        let raw = caption ?? line.text
        var text = splitPrefixed(raw)?.body ?? raw
        var kind = "text"
        if !line.agent, line.voiceRef != nil || line.id.hasPrefix("ccv-") {
            kind = "voice"
            if text.hasPrefix("🎤 ") { text = String(text.dropFirst(2)) }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let from = line.isNotice ? "notice" : (line.agent ? "bot" : "me")
        return CCQuoteRef(id: line.id, from: from, name: displayName(from: from, botName: botName),
                          kind: kind, part: nil, text: text, att: nil)
    }

    /// 本机按住说话的一段（`ccv-<clip id>`，服务端影子同一个 id）。转写没回来 / 是占位（没听到声音）→ nil：
    /// 菜单里就不出「引用」。
    static func make(clipID: String, transcript: String?) -> CCQuoteRef? {
        let t = (transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !clipID.isEmpty else { return nil }
        return CCQuoteRef(id: "ccv-\(clipID)", from: "me", name: "我", kind: "voice", part: nil, text: t, att: nil)
    }

    /// 一个附件（图片 / 文件，一个附件一个气泡，引单张）。`lineID` 是它所在那行的段 id。
    static func make(att: CCAttachMeta, lineID: String, agent: Bool, botName: String) -> CCQuoteRef {
        let from = agent ? "bot" : "me"
        let kind = att.isImage ? "image" : "file"
        return CCQuoteRef(id: lineID, from: from, name: displayName(from: from, botName: botName), kind: kind,
                          part: nil, text: nil, att: .init(id: att.id, kind: kind, name: att.name))
    }

    /// 「选择文字」页选了一段：选的就是全文（去首尾空白后一样）⇒ 整条；否则 `part: true`。选区空 ⇒ nil。
    static func selection(_ base: CCQuoteRef, selected: String) -> CCQuoteRef? {
        let s = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !base.isAttachment else { return nil }
        let whole = s == base.body.trimmingCharacters(in: .whitespacesAndNewlines)
        return CCQuoteRef(id: base.id, from: base.from, name: base.name, kind: base.kind,
                          part: whole ? nil : true, text: whole ? base.body : s, att: nil)
    }

    static func displayName(from: String, botName: String) -> String {
        switch from {
        case "me": "我"
        case "notice": "提示"
        default: String((botName.isEmpty ? "bot" : botName).prefix(nameMax))
        }
    }

    // MARK: - 发

    /// 超过 `limit` 字：留头 ＋「…」＋ 留尾，共 `limit` 字（尾巴固定 400，结论常在最后）。
    static func clip(_ text: String, limit: Int = sendMax) -> String {
        guard text.count > limit else { return text }
        let tail = min(sendTail, max(0, limit / 3))
        let head = max(0, limit - tail - 1)
        return String(text.prefix(head)) + "…" + String(text.suffix(tail))
    }

    /// 交给服务端的 JSON 对象（`cc.post.quote` / `cc.voice` 的 `cc.quote`）。`textLimit` 默认 1500。
    static func payload(_ q: CCQuoteRef, textLimit: Int = sendMax) -> [String: Any] {
        var o: [String: Any] = ["v": 1, "id": q.id, "from": q.from, "name": String(q.name.prefix(nameMax)),
                                "kind": q.kind, "part": q.isPart]
        if let t = q.text, !t.isEmpty { o["text"] = clip(t, limit: textLimit) }
        if let a = q.att { o["att"] = ["id": a.id, "kind": a.kind, "name": a.name] }
        return o
    }

    /// `cc.voice` 的 attribute 值（JSON 字符串）。整条引用只送 200 字（服务端按 id 取全文），选中的一段送 1500。
    static func voiceAttribute(_ q: CCQuoteRef) -> String {
        json(payload(q, textLimit: q.isPart ? sendMax : voiceWholeMax))
    }

    static func json(_ o: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    /// `cc.caps` 属性原文里有没有 `quote`。没有这个属性（老服务端）/ 解不出来 ⇒ false ⇒ 折进正文。
    static func supportsQuote(capsRaw: String?) -> Bool {
        guard let raw = capsRaw, let d = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] else { return false }
        return arr.contains { ($0 as? String) == capQuote }
    }

    // MARK: - 标题行（逐字对齐服务端 `app_quote.title`）

    static func title(_ q: CCQuoteRef) -> String {
        if q.isAttachment {
            let word = q.kind == "image" ? "图片" : "文件"
            let who = q.from == "bot" ? "你发的" : "我发的"
            return "[引用消息 · \(who)\(word)]"
        }
        switch q.from {
        case "notice": return "[引用消息 · 提示]"
        case "me": return q.kind == "voice" ? "[引用消息 · 我说的（语音转写）]" : "[引用消息 · 我说的]"
        default: return q.isPart ? "[引用消息 · 你的回复中的一段]" : "[引用消息 · 你的回复]"
        }
    }

    /// 每行前加 `> `，空行写 `>`。
    static func quoteLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
    }

    // MARK: - 降级：老服务端，把引用折进正文（R15）

    /// `[引用消息 · 你的回复]\n> …\n\n正文`，整条 ≤ 2000 字：**引用先截**，正文不动。
    /// 文件 / 图片：`[引用消息 · 你发的文件 report.md]`（老服务端拿不到路径，只能写名字）。
    /// 正文本身就超 2000 ⇒ 返回 nil（调用方照旧报「太长」）。
    static func fold(_ q: CCQuoteRef, body: String) -> String? {
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard b.count <= bodyMax else { return nil }
        let head: String
        if q.isAttachment {
            let t = title(q)
            head = String(t.dropLast()) + " " + (q.att?.name ?? "") + "]"
        } else {
            let t = title(q)
            // 标题 ＋ 换行 ＋ 引用块 ＋ 空行 ＋ 正文 ≤ 2000。每行多 2 个字的「> 」，按行数预留。
            let room = bodyMax - b.count - t.count - 1 - (b.isEmpty ? 0 : 2)
            var text = q.body
            for _ in 0 ..< 3 {   // 截了以后行数可能变少，多算两遍收敛
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
                let fit = room - 2 * lines
                if text.count <= fit { break }
                text = fit > 1 ? clip(q.body, limit: fit) : ""
            }
            head = text.isEmpty ? t : t + "\n" + quoteLines(text)
        }
        let out = b.isEmpty ? head : head + "\n\n" + b
        // 正文快满、连标题行都放不下：只发正文（引用丢了只是 bot 少一点上下文，正文一个字都不能少）
        return out.count <= bodyMax ? out : b
    }

    // MARK: - 认前缀：飞书引用回复 / 降级消息 → 引用块 ＋ 正文（§5）

    /// 正文开头的 `[引用消息…]\n> …\n\n正文` 拆开。前面可以有一段来源标签（「💬 飞书：」），留在正文前面。
    /// 认不出 ⇒ nil，照原样画。拆出来的引用没有 id（点了只弹「原消息不在本机」那页）。
    static func splitPrefixed(_ raw: String) -> (quote: CCQuoteRef, body: String)? {
        guard let r = raw.range(of: "[引用消息") else { return nil }
        let lead = String(raw[..<r.lowerBound])
        // 标签只认短短一截、以冒号收尾（「💬 飞书：」「📱 CloseCrab：」），别把正文中间提到的当前缀
        if !lead.isEmpty, !(lead.count <= 16 && (lead.hasSuffix("：") || lead.hasSuffix(": ")) && !lead.contains("\n")) {
            return nil
        }
        let rest = raw[r.lowerBound...]
        guard let close = rest.firstIndex(of: "]") else { return nil }
        let titleLine = String(rest[...close])
        guard !titleLine.contains("\n") else { return nil }
        var after = String(rest[rest.index(after: close)...])
        // 文件 / 图片（降级写法）：标题行后面直接空行或正文
        var quoted: [String] = []
        if after.hasPrefix("\n") { after.removeFirst() }
        var lines = after.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let first = lines.first, first == ">" || first.hasPrefix("> ") {
            quoted.append(first == ">" ? "" : String(first.dropFirst(2)))
            lines.removeFirst()
        }
        if let first = lines.first, first.isEmpty { lines.removeFirst() }
        let body = lead + lines.joined(separator: "\n")
        let (from, kind, part, attName) = parseTitle(titleLine)
        let text = quoted.joined(separator: "\n")
        if kind == "text" || kind == "voice" {
            guard !text.isEmpty else { return nil }
            return (CCQuoteRef(id: "", from: from, name: from == "bot" ? "" : displayName(from: from, botName: ""),
                               kind: kind, part: part ? true : nil, text: text, att: nil), body)
        }
        return (CCQuoteRef(id: "", from: from, name: from == "bot" ? "" : "我", kind: kind, part: nil, text: nil,
                           att: .init(id: "", kind: kind, name: attName)), body)
    }

    /// 标题行 → (from, kind, part, 附件名)。飞书原生的 `[引用消息]` 不写是谁的 ⇒ 当 bot 的文字。
    static func parseTitle(_ t: String) -> (from: String, kind: String, part: Bool, attName: String) {
        let inner = t.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard let dot = inner.range(of: " · ") else { return ("bot", "text", false, "") }
        let what = String(inner[dot.upperBound...])
        for (word, kind) in [("文件", "file"), ("图片", "image")] {
            for (who, from) in [("你发的", "bot"), ("我发的", "me")] where what.hasPrefix(who + word) {
                let name = what.dropFirst((who + word).count).trimmingCharacters(in: .whitespaces)
                return (from, kind, false, name)
            }
        }
        if what.hasPrefix("提示") { return ("notice", "text", false, "") }
        if what.hasPrefix("我说的（语音转写）") { return ("me", "voice", false, "") }
        if what.hasPrefix("我说的") { return ("me", "text", false, "") }
        if what.hasPrefix("你的回复中的一段") { return ("bot", "text", true, "") }
        return ("bot", "text", false, "")
    }

    // MARK: - 显示

    /// 引用条 / 气泡下引用块那一行：「jarvis：方案 B 的显存…」「我：[语音] 这个…」「jarvis：📄 report.md」「我：[图片]」。
    /// 文字去掉 markdown 符号、换行换空格（显示两行截断由界面做）。没名字（飞书前缀拆出来的 bot 回复）写「引用」。
    ///
    /// 12-16 返工：先截到 `previewMax` 字再交给界面 —— 界面只画一两行，不必把几千字的回复整段交给排版。
    static func preview(_ q: CCQuoteRef, limit: Int = previewMax) -> String {
        let who = q.name.isEmpty ? "引用" : q.name
        let s: String
        switch q.kind {
        case "file": s = "\(who)：📄 \(q.att?.name ?? "文件")"
        case "image": s = "\(who)：[图片]"
        case "voice": s = "\(who)：[语音] \(plain(String(q.body.prefix(limit * 2))))"
        default: s = "\(who)：\(plain(String(q.body.prefix(limit * 2))))"
        }
        return snip(s, limit: limit)
    }

    /// 引用条 / 引用块那行字最多交给界面这么多字（一两行足够，多了也是被省略号截掉）。
    static let previewMax = 120

    /// 长按（iOS）菜单上方的消息预览最多这么多字（12-16 返工：长回复截短，照 iMessage / 微信只看个开头）。
    static let menuPreviewMax = 300

    /// 超过 `limit` 字就留前 `limit - 1` 字 ＋「…」；去掉首尾空白。
    static func snip(_ s: String, limit: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, t.count > limit else { return t }
        return String(t.prefix(max(0, limit - 1))).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// 长按预览里的那段字：保留换行（预览照气泡的样子画，markdown 照常解析），太长截到 `menuPreviewMax` 字加「…」。
    /// 截断点落在一对 `**` / `` ` `` 中间时把没配对的那个去掉，免得预览里露出半截记号。
    static func menuPreview(_ text: String, limit: Int = menuPreviewMax) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return t }
        var head = String(t.prefix(max(0, limit - 1)))
        for mark in ["**", "`"] where head.components(separatedBy: mark).count % 2 == 0 {
            if let r = head.range(of: mark, options: .backwards) { head.removeSubrange(r) }
        }
        return head.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// 去掉 markdown 符号（粗体、行内代码、标题井号、列表符、引用符、链接只留字），换行收成一个空格。
    static func plain(_ s: String) -> String {
        var t = s
        for mark in ["**", "__", "~~", "`"] { t = t.replacingOccurrences(of: mark, with: "") }
        // [字](链接) → 字
        if let re = try? NSRegularExpression(pattern: #"\[([^\]\n]+)\]\([^)\n]*\)"#) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$1")
        }
        let lines = t.split(separator: "\n", omittingEmptySubsequences: true).map { line -> String in
            var l = line.trimmingCharacters(in: .whitespaces)
            while l.hasPrefix("#") { l.removeFirst() }
            for p in ["- ", "* ", "> ", "• "] where l.hasPrefix(p) { l.removeFirst(p.count) }
            return l.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        return lines.joined(separator: " ")
    }

    // MARK: - 数据包 `cc.line.quote`

    static func parseLine(_ data: Data) -> (id: String, quote: CCQuoteRef)? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = o["id"] as? String, !id.isEmpty,
              let q = CCQuoteRef.parse(o["quote"]) else { return nil }
        return (id, q)
    }

    // MARK: - 跳回原消息（§4.2）

    /// 聊天页里能跳的一行：`rowID` 是列表里的 id，`lineID` 是段 id（本机语音是 `ccv-<clip id>`）。
    struct Candidate: Equatable {
        let rowID: String
        let lineID: String
        let mine: Bool
        let text: String
    }

    /// 先按 id 找；找不到、而且引的是自己打的字（`lk.chat` 那种本机 UUID 和服务端 `cca-<流 id>` 对不上），
    /// 在自己那一侧找**正文包含引用开头 40 字**的那一行（从新往旧找）。都找不到 ⇒ nil（弹「原消息不在本机」）。
    static func target(_ q: CCQuoteRef, in rows: [Candidate]) -> String? {
        if !q.id.isEmpty, let r = rows.last(where: { $0.lineID == q.id }) { return r.rowID }
        guard q.from == "me", q.kind == "text" else { return nil }
        let key = String(q.body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(matchPrefix))
        guard !key.isEmpty else { return nil }
        return rows.last(where: { $0.mine && $0.text.contains(key) })?.rowID
    }
}
