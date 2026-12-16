import Foundation

/// 聊天记录补拉（`cc.history`）的纯规则 —— 只依赖 Foundation，离线可测（`Tests/CCChatSyncRulesTests.swift`）。
///
/// Chris 2026-12-10：App 断开（锁屏、切后台、没网）那段时间里 bot 回的话、别的 bot 发来的 inbox，
/// 回来以后聊天框里没有 —— 那些行是 `lk.transcription` 文本流推的，不在场就收不到。
/// 服务端把每一行「要显示到 App」的东西都记了一份影子（CloseCrab `voice/app_chat_shadow.py`，
/// Firestore `bots/<bot>/app_chat/<房间>/lines`），App 连上 / 回到前台时带本地见过的最大 seq
/// 调 `cc.history` 要缺的行，并进 `CCChatHistory`（按 id 覆盖合并，收两遍也不重）。
/// 手机和 Mac 同一套。跨端接口见 CloseCrab `docs/livekit-cross-end-contract.md`。
///
/// 影子一行的字段：`id`（跟 `lk.segment_id` 同一个）、`ts`（unix 秒）、`side`（user / bot / notice / tally）、
/// `source`（app / voice / feishu / inbox）、`text`、`voice_ref`（语音的 clip id）、`seq`（单调递增）、
/// 可选 `cut`（单行太长、为塞进 RPC 回包被截短了）。
enum CCChatSyncRules {
    /// 服务端注册在 `<房间>-speaker` 上的 RPC 名（`app_chat_shadow.HISTORY_RPC`）。
    static let rpcMethod = "cc.history"
    /// 每页要多少条（服务端默认 200、上限 500）。
    static let pageLimit = 200
    /// 一次补拉最多翻几页（回包按 14 KB 截，一页常常装不满 200 条；15 页够补两千条的量级）。
    static let maxPages = 15
    /// App 自己打的字：本地那条是 SDK 起的 UUID，影子里是 `cca-<字节流 id>`，id 对不上 ——
    /// 本地在这个时间窗里有同一句「我」说的话就当已经有了。
    static let appEchoWindow: TimeInterval = 600

    struct Row: Equatable {
        let id: String
        let ts: Double
        let side: String
        let source: String
        let text: String
        let voiceRef: String
        let seq: Int
        let cut: Bool
        /// bot 回复行（`ccr-<fid>`）属于哪一轮（服务端影子行的 `log`，2026-12-14）。nil ＝ 没带（老行 / 别的行）。
        var log: String? = nil
        /// 这一行挂的附件（影子行 `atts`，附件第一期 2026-12-14）。nil ＝ 没有 / 老服务端。
        var atts: [CCAttachMeta]? = nil
        /// 这一行引用了哪条（影子行 `quote`，App 引用第一期 2026-12-15）。nil ＝ 没有 / 老服务端。
        var quote: CCQuoteRef? = nil
        /// bot 行上的表情（影子行 `reactions`，表情回应第一期 2026-12-16）。bot 行缺这个键 ＝ `[]`（影子是最新版，没有就是没有）。
        var reactions: [String]? = nil
    }

    struct Page: Equatable {
        let ok: Bool
        let rows: [Row]
        let more: Bool
        let lastSeq: Int
    }

    /// RPC 入参。`sinceSeq` ≤ 0 ＝ 要最近 `limit` 条（本地空 / 新装）。
    static func request(sinceSeq: Int, limit: Int = pageLimit) -> String {
        "{\"since_seq\":\(max(0, sinceSeq)),\"limit\":\(max(1, limit))}"
    }

    /// 解回包。看不懂返回 nil；缺字段的行跳过，不让整页作废。
    static func parse(_ json: String) -> Page? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let rows = (obj["lines"] as? [[String: Any]] ?? []).compactMap { d -> Row? in
            guard let id = d["id"] as? String, !id.isEmpty,
                  let text = d["text"] as? String,
                  let seq = (d["seq"] as? NSNumber)?.intValue
            else { return nil }
            return Row(id: id,
                       ts: (d["ts"] as? NSNumber)?.doubleValue ?? 0,
                       side: d["side"] as? String ?? "bot",
                       source: d["source"] as? String ?? "",
                       text: text,
                       voiceRef: d["voice_ref"] as? String ?? "",
                       seq: seq,
                       cut: d["cut"] as? Bool ?? false,
                       log: d["log"] as? String,
                       atts: CCAttachMeta.parseList(d["atts"]),
                       quote: CCQuoteRef.parse(d["quote"]),
                       reactions: CCReactionRules.parse(d["reactions"]) ?? ((d["side"] as? String ?? "bot") == "bot" ? [] : nil))
        }
        return Page(ok: obj["ok"] as? Bool ?? false,
                    rows: rows,
                    more: obj["more"] as? Bool ?? false,
                    lastSeq: (obj["last_seq"] as? NSNumber)?.intValue ?? 0)
    }

    /// 这次从哪个 seq 往后要。本地一条都没有（新装 / 记录被清）就从 0 起 —— 要最近 200 条，
    /// 不信存下的 seq（它说「见过」，但那批行已经不在本地了）。
    /// 补拉来的行里「回复属于哪一轮」的那几条：(fid, log)。交给 `CCBotStatus.noteReplyLogs`。
    static func replyLogs(_ rows: [Row]) -> [(fid: String, log: String)] {
        rows.compactMap { r in
            guard let log = r.log, r.id.hasPrefix("ccr-") else { return nil }
            return (String(r.id.dropFirst(4)), log)
        }
    }

    /// 补拉回来的 user 行上 bot 点的表情（表情回应第二期，`<react/>`）：`(段 id, 正文开头当 hint, 表情)`。没有表情的不出。
    /// 这些行常被下面 `lines(from:)` 当成「本机已经有了」跳过，表情另记进 `CCBotReactionBook`（按 hint 找本机那行）。
    static func botReactionsOnMine(_ rows: [Row]) -> [(id: String, hint: String, reactions: [String])] {
        rows.compactMap { r in
            guard r.side == "user", let e = r.reactions, !e.isEmpty else { return nil }
            return (r.id, String(r.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)), e)
        }
    }

    static func startSeq(stored: Int, localEmpty: Bool) -> Int {
        localEmpty ? 0 : max(0, stored)
    }

    /// 拉完一页之后存哪个 seq：只往前走。
    static func advance(stored: Int, page: Page) -> Int {
        max(stored, page.lastSeq)
    }

    /// 影子行 → 聊天记录行。跳过本地已经有的「我」说的话：
    /// - 语音（`source == voice` 且带 `voice_ref`）：本地有这个 clip 就跳过 —— 语音气泡里已经写着转写了；
    ///   没有（另一台设备录的、重装前录的）就记成「🎤 文字」并带上 `voiceRef`，聊天页画成语音气泡、点了去服务端取音频；
    /// - App 打字（`source == app` 的 user 行）：本地 `appEchoWindow` 内有同一句「我」说的话（id 不同）就跳过。
    /// 其余按 side 画：bot 左边、user 右边、notice / tally 居中灰字。截短过的行末尾加省略号。
    ///
    /// 带附件的行（`atts`）：原样带上元数据，聊天页画成图片 / 文件气泡；**本机自己发的那条**（段 id `cca-<cid>`，
    /// cid 在 `ownCIDs` 里）跳过 —— 本机发送时已经记了一行同 id 的（`CCAttachSender`）。
    static func lines(from rows: [Row], local: [CCChatHistory.Line],
                      clipIDs: Set<String>, ownCIDs: Set<String> = []) -> [CCChatHistory.Line] {
        var out: [CCChatHistory.Line] = []
        for r in rows {
            var text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let atts = r.atts
            if text.isEmpty && atts == nil { continue }
            // 本机 `cc.post` 发的那条（带附件 / 带引用，段 id `cca-<cid>`）：发送时已经记了一行同 id 的，跳过。
            if r.id.hasPrefix("cca-"), ownCIDs.contains(String(r.id.dropFirst(4))) { continue }
            if let atts {
                if r.cut { text += "…" }
                out.append(.init(id: r.id, date: Date(timeIntervalSince1970: r.ts),
                                 agent: r.side != "user", text: text, atts: atts, quote: r.quote,
                                 reactions: r.reactions))
                continue
            }
            if r.cut { text += "…" }
            let date = Date(timeIntervalSince1970: r.ts)
            switch r.side {
            case "user":
                if r.source == "voice" && !r.voiceRef.isEmpty {
                    if clipIDs.contains(r.voiceRef) { continue }
                    // 带上 clip id：聊天页画成语音气泡（播放键 ＋ 转写），点了才用 `cc.audio` 取音频（`CCHistoryAudio`）。
                    out.append(.init(id: r.id, date: date, agent: false, text: "🎤 " + text, voiceRef: r.voiceRef,
                                     quote: r.quote))
                    continue
                }
                if r.source == "app" && local.contains(where: { l in
                    !l.agent && l.id != r.id && l.text == text
                        && abs(l.date.timeIntervalSince(date)) <= appEchoWindow
                }) { continue }
                out.append(.init(id: r.id, date: date, agent: false, text: text, quote: r.quote))
            case "notice":
                out.append(.init(id: r.id, date: date, agent: true, text: text,
                                 kind: CCChatHistory.Line.noticeKind))
            case "tally":
                out.append(.init(id: r.id, date: date, agent: true, text: text,
                                 kind: CCChatHistory.Line.tallyKind))
            default:
                out.append(.init(id: r.id, date: date, agent: true, text: text, reactions: r.reactions))
            }
        }
        return out
    }
}
