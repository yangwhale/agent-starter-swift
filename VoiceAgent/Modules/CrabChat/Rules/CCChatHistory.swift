import Foundation

/// 聊天行上挂的一个附件（图片 / 文件）的**元数据和引用** —— 不含二进制（2026-12-14 附件第一期）。
///
/// 协议见 `docs/attachments-design.md` §2.2 / §3.3：影子行（`cc.history` 回包）和数据包 `cc.line.atts`
/// 里每一项都是 `{id, kind, name, mime, size, w?, h?, cap?}`。内容按 `id` 用 `cc.file.get` 取（`CCFileStore`）。
///
/// 放在这个文件（而不是 `CCAttachRules`）是为了让 `CCChatHistory.Line` 能带上它、又不让所有用到聊天记录的
/// 测试多编一个文件。整个类型 `nonisolated`：字节流 / 数据包回调在 SDK 的后台任务里解析它。
nonisolated struct CCAttachMeta: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// att id（`^[0-9a-zA-Z_-]{1,64}$`，同服务端 `REF_RE`）。
    let id: String
    /// `image` / `file`。认不出的值照存（新服务端可能加种类），显示时当文件。
    let kind: String
    let name: String
    let mime: String
    let size: Int
    var w: Int? = nil
    var h: Int? = nil
    /// 说明（bot `<send-file caption="…">`）。
    var cap: String? = nil

    var isImage: Bool { kind == "image" }

    /// 从 JSON 对象解一项。缺 `id` / id 不合法 → nil；其余缺了给默认值，不让整行作废。
    static func parse(_ d: [String: Any]) -> CCAttachMeta? {
        guard let id = d["id"] as? String, validID(id) else { return nil }
        func int(_ k: String) -> Int? {
            guard let n = d[k] as? NSNumber, !(d[k] is Bool) else { return nil }
            let v = n.intValue
            return v > 0 ? v : nil
        }
        let cap = (d["cap"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CCAttachMeta(id: id,
                            kind: d["kind"] as? String ?? "file",
                            name: (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id,
                            mime: d["mime"] as? String ?? "application/octet-stream",
                            size: int("size") ?? 0,
                            w: int("w"), h: int("h"),
                            cap: (cap?.isEmpty ?? true) ? nil : cap)
    }

    /// 一串（影子行的 `atts` / `cc.line.atts` 的 `atts`）。不是数组 / 一项都解不出 → nil（＝ 这行没有附件）。
    static func parseList(_ any: Any?) -> [CCAttachMeta]? {
        guard let arr = any as? [[String: Any]] else { return nil }
        let out = arr.compactMap(parse)
        return out.isEmpty ? nil : out
    }

    /// 字母数字下划线连字符、1–64 个字符（跟服务端 `app_audio.REF_RE` 同一条），顺带防路径穿越。
    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64
            && id.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "_" || $0 == "-" }
    }
}

/// 一条聊天引用了哪条消息（App「引用」第一期，2026-12-15，设计稿 `docs/quote-design.md`）。
///
/// 跟服务端逐字对齐：`cc.post` 的 `quote` 字段、`cc.voice` 的 attribute `cc.quote`、数据包 `cc.line.quote`、
/// 影子行的 `quote` 字段都是这个形状（CloseCrab `voice/app_quote.py`）：
///
///     {"v":1,"id":"ccr-1a27375d56c","from":"bot","name":"jarvis","kind":"text","part":false,"text":"方案 B …"}
///     {"v":1,"id":"ccf-…","from":"bot","name":"jarvis","kind":"file","att":{"id":"…","kind":"file","name":"report.md"}}
///
/// 放在这个文件（不放 `CCQuoteRules`）的理由同 `CCAttachMeta`：`CCChatHistory.Line` 要带上它，
/// 又不让所有编聊天记录的离线测试多编一个文件。规则（怎么生成、截断、显示、折进正文）在 `CCQuoteRules`。
nonisolated struct CCQuoteRef: Codable, Equatable, Hashable, Sendable {
    struct Att: Codable, Equatable, Hashable, Sendable {
        let id: String
        let kind: String
        let name: String
    }

    /// 被引用那行的段 id（`ccr-` / `cca-` / `ccv-` / `ccu-` / `ccm-` / `ccf-` / `ccn-`，或本机 UUID）。
    /// 从飞书引用前缀里认出来的（`CCQuoteRules.splitPrefixed`）没有 id，是空串。
    let id: String
    /// `bot` / `me` / `notice`。
    let from: String
    /// 显示名（bot 一侧用房间名，「我」一侧写「我」）。
    let name: String
    /// `text` / `voice` / `image` / `file`。
    let kind: String
    /// true ＝ 选中的一段。老数据 / 服务端没带 ⇒ nil ＝ 整条。
    var part: Bool? = nil
    /// 原文或选中的一段（文件 / 图片没有）。
    var text: String? = nil
    var att: Att? = nil

    var isPart: Bool { part == true }
    var body: String { text ?? "" }
    var isAttachment: Bool { kind == "image" || kind == "file" }

    /// 从 JSON 对象解（影子行 / `cc.line.quote`）。缺必填键 / 种类不认识 → nil。
    static func parse(_ any: Any?) -> CCQuoteRef? {
        guard let d = any as? [String: Any],
              let id = d["id"] as? String,
              let from = d["from"] as? String, ["bot", "me", "notice"].contains(from),
              let kind = d["kind"] as? String, ["text", "voice", "image", "file"].contains(kind)
        else { return nil }
        var att: Att?
        if let a = d["att"] as? [String: Any], let aid = a["id"] as? String, CCAttachMeta.validID(aid) {
            att = Att(id: aid, kind: a["kind"] as? String ?? kind, name: a["name"] as? String ?? "")
        }
        let text = (d["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if kind == "image" || kind == "file" { if att == nil { return nil } } else if text == nil { return nil }
        return CCQuoteRef(id: id, from: from, name: d["name"] as? String ?? "", kind: kind,
                          part: (d["part"] as? Bool) == true ? true : nil, text: text, att: att)
    }
}

/// 聊天框里的文字消息（bot 的回复、你打的字）**落一份到本地**，重启 / 重装后还在。
///
/// Chris 2026-12-07 23:27：一长串语音条后面没有 bot 的回复 —— 语音条存在手机上，
/// 回复却只在 LiveKit 那条会话的内存里，App 一重启就只剩一半。
///
/// - 一个房间一份 JSON：Application Support/chat-history/<房间>.json，只留最近 `keep` 条
/// - 只存文字，不存语音（语音在 `CCVoiceClips`）
/// - `ChatView` 每次消息数变了就 `record` 一次；当前会话里已有的（按 id）不重复存
@MainActor
final class CCChatHistory {
    static let shared = CCChatHistory()

    struct Line: Codable, Identifiable, Equatable {
        let id: String
        let date: Date
        /// true ＝ bot 一侧（左边）
        let agent: Bool
        let text: String
        /// 特殊行的种类。nil ＝ 普通消息（老数据没有这个键，解出来就是 nil，照样能读）。
        ///
        /// `"tally"`：bot 干完一轮后留下的「用时 45 秒 · 12 步」（Chris 12-09 08:2x，飞书那种干活卡片收起后
        /// 留的那行）。由 `CCBotStatus` 在忙 → 不忙时写入，id 是 `cct-<毫秒时间戳>`；聊天页画成居中小灰字，
        /// 不画头像气泡、不挂播放控制。
        var kind: String? = nil

        static let tallyKind = "tally"
        var isTally: Bool { kind == Self.tallyKind }

        /// `"notice"`：服务端发来的提示行（段 id `ccn-`，2026-12-10）—— 别的 bot 经 inbox 发来的指令、回执、
        /// 多阶段任务的进度 / 完成汇总。跟 tally 一样画成居中小灰字，不画头像气泡、不挂播放控制。
        static let noticeKind = "notice"
        var isNotice: Bool { kind == Self.noticeKind }

        /// 另一台设备上按住说话的那段的 clip id（影子行的 `voice_ref`，2026-12-10）。有它就画成语音气泡、
        /// 点了用 `cc.audio` 取音频（`CCHistoryAudio`）。nil ＝ 不是语音（老数据没有这个键，照样能读）。
        var voiceRef: String? = nil

        /// 这一行挂的附件（影子行 / `cc.line.atts` 的 `atts`，2026-12-14）。nil ＝ 没有（老数据没有这个键，照样能读）。
        /// 有它就画成图片气泡 / 文件卡片，`text` 只是给老 App 看的兜底字（`CCAttachRules.display`）。
        var atts: [CCAttachMeta]? = nil

        var hasAtts: Bool { !(atts?.isEmpty ?? true) }

        /// 这一行引用了哪条（App「引用」第一期，2026-12-15）。nil ＝ 没引用（老数据没有这个键，照样能读）。
        /// 来源：本机发送时记下的、影子行 `quote`（补拉）、数据包 `cc.line.quote`（`CCQuoteBook`）。
        var quote: CCQuoteRef? = nil

        /// bot 回复上点的表情，按点的先后（表情回应第一期，2026-12-16，`CCReactionRules`）。nil ＝ 不知道
        /// （实时那条 / 老数据），`[]` ＝ 明确没有。来源：本机点的、数据包 `cc.line.react`、影子行 `reactions`（补拉）。
        var reactions: [String]? = nil
    }

    private static let keep = 200
    private static let io = DispatchQueue(label: "cc.chat-history.io", qos: .utility)
    private var cache: [String: [Line]] = [:]

    private func url(_ room: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("chat-history", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(room).json")
    }

    func lines(room: String) -> [Line] {
        if let c = cache[room] { return c }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let out = (try? Data(contentsOf: url(room))).flatMap { try? dec.decode([Line].self, from: $0) } ?? []
        cache[room] = out
        return out
    }

    /// 改一行的表情（本机点了 / `cc.line.react` / RPC 回包）。本地没有这行 ⇒ false（补拉回来时影子行自带）。
    @discardableResult
    func setReactions(room: String, id: String, _ reactions: [String]) -> Bool {
        guard var l = lines(room: room).first(where: { $0.id == id }) else { return false }
        guard l.reactions != reactions else { return true }
        l.reactions = reactions
        record(room: room, [l])
        return true
    }

    /// 把这些消息并进本地记录，有变化才写盘。
    ///
    /// 按 id **覆盖**而不是「见过就跳过」：语音助手的转写是流式的，同一个 id 的文字会越长越全，
    /// 只留第一次见到的那版就是半句话。
    func record(room: String, _ new: [Line]) {
        var all = lines(room: room)
        var index = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        var changed = false
        for var l in new where !l.text.isEmpty || l.hasAtts {
            if let i = index[l.id] {
                // 新来的这版没带附件（实时那条 `lk.transcription` 没赶上 `cc.line.atts`）就沿用存下的那份，
                // 不让一张图退回成「[图片]」三个字。
                if l.atts == nil, let old = all[i].atts { l.atts = old }
                // 引用同理：实时那条（`lk.transcription`）不带引用，别把本机 / 补拉记下的那份冲掉。
                if l.quote == nil, let old = all[i].quote { l.quote = old }
                if l.reactions == nil, let old = all[i].reactions { l.reactions = old }
                // 文字变了覆盖；同一行后来知道了 clip id（实时那条和补拉那条）也覆盖，好画成语音气泡。
                // 附件元数据变了（后来才知道）同样覆盖。
                if all[i].text != l.text || (l.voiceRef != nil && all[i].voiceRef != l.voiceRef)
                    || all[i].atts != l.atts || all[i].quote != l.quote || all[i].reactions != l.reactions {
                    all[i] = l
                    changed = true
                }
            } else {
                index[l.id] = all.count
                all.append(l)
                changed = true
            }
        }
        guard changed else { return }
        all.sort { $0.date < $1.date }
        if all.count > Self.keep { all.removeFirst(all.count - Self.keep) }
        cache[room] = all
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        // 写盘挪到后台串行队列（不挡 UI；串行保证新的那份不会被旧的覆盖）。
        if let data = try? enc.encode(all) {
            let dest = url(room)
            Self.io.async { try? data.write(to: dest, options: .atomic) }
        }
    }
}
