import Foundation

/// 历史聊天行的音频按需取回（`cc.audio`）的纯规则 —— 只依赖 Foundation，离线可测（`Tests/CCHistoryAudioRulesTests.swift`）。
///
/// Chris 2026-12-10：后上线的 App 用 `cc.history` 补出来的语音行只有文字，**音频也要能在新设备上播**。
/// 服务端（CloseCrab `voice/app_audio.py`）按编号把音频找出来：
///
/// - `kind = voice`：App 按住说话的原件，`ref` ＝ clip id（影子行的 `voice_ref`，也是段 id `ccv-<clip id>` 的后半）；
///   服务端存 30 天 / 2000 段 / 1 GiB。
/// - `kind = reply`：bot 念的回复，`ref` ＝ fid（段 id `ccr-<fid>` 的后半）；服务端从播放器重播缓存（7 天）现编。
///
/// 流程：点了播放、本地没有 → RPC `cc.audio {kind, ref}` → 服务端回 `ok`，然后用字节流（topic `cc.audio`，
/// attributes `kind` / `ref` / `mime`）把整段发过来 → 存本地 → 播。回 `ok: false, error: "expired"` ＝ 服务端也没了，
/// 气泡上写「音频已过期」。之后离线也能播（存在 Application Support）。
///
/// **没合成出来 ≠ 过期**（2026-12-16）：回复合成失败（Gemini 对太短的批回 0 字节、兜底也没救回来）时服务端不推半截、
/// 重播缓存删掉 —— 以前 `cc.audio` 也回 `expired`，气泡写「音频已过期」，误导。现在服务端回 `error: "not_synthesized"`，
/// 气泡写「语音没生成」，旁边给「重新生成」：调 `cc.audio.regen {kind: "reply", ref}` → 服务端回 `pending` →
/// 现合成一遍 → 用同一个字节流（topic `cc.audio`）发过来 → 跟取回一样落盘、播放。合成不全服务端什么都不发，
/// 等 `regenWait` 秒超时，回到「语音没生成」。（老 App 不认这个错误码，按 `failed` 处理。）
///
/// **本地只留最近 `keep` 段**（Chris 12-10 补充：「App 端本地缓存的音频不要多，只保留最近 20 条」），
/// 按**最后取回 / 播放时间**排，超出删最旧的（`evict`）。
///
/// 整个类型 `nonisolated`：字节流 handler 在 SDK 的后台任务里调 `validRef` / `fileName` / `evict`（工程默认 MainActor 隔离）。
nonisolated enum CCHistoryAudioRules {
    /// 服务端注册在 `<房间>-speaker` 上的 RPC 名（`app_audio.AUDIO_RPC`）。
    static let rpcMethod = "cc.audio"
    /// 服务端发音频用的字节流 topic（`app_audio.AUDIO_TOPIC`）。
    static let topic = "cc.audio"
    /// 本地最多留几段（按最后取回 / 播放时间）。
    static let keep = 20
    /// RPC 回执超时（服务端要读文件或现编 m4a，几百毫秒到一两秒）。
    static let rpcTimeout: TimeInterval = 10
    /// 「重新生成」的 RPC 名（服务端 `app_audio.REGEN_RPC`）。
    static let regenRpcMethod = "cc.audio.regen"
    /// 「重新生成」回 `pending` 之后最多等多久字节流：正常约 0.05 秒/字 ＋ 每批 0.6 秒，700 字约 40 秒；给 3 倍余量。
    static let regenWait: TimeInterval = 150

    enum Kind: String, Sendable {
        case voice
        case reply
    }

    /// 一段的取回状态。界面只对 `idle` 以外的有反应。
    enum Status: Equatable, Sendable {
        case idle
        case fetching
        /// 服务端说没了（`error: "expired"`）—— 再点也取不到，不自动重试。
        case expired
        /// 没取到（没连上、超时、发送失败）—— 点一下会再试。
        case failed
        /// 服务端说这段回复**从来没合成成功**（`error: "not_synthesized"`，2026-12-16）—— 可以点「重新生成」。
        case notSynthesized
        /// 点了「重新生成」，等服务端现合成、发过来。
        case regenerating
    }

    struct Reply: Equatable {
        let ok: Bool
        let kind: String
        let ref: String
        let mime: String
        let bytes: Int
        let error: String
        /// `cc.audio.regen` 回执：服务端收下了、正在合成（音频随后走字节流）。
        var pending: Bool = false
        /// `not_synthesized` 回执：服务端记着原文、能重新生成。
        var canRegen: Bool = false
    }

    /// RPC 入参。
    static func request(kind: Kind, ref: String) -> String {
        let obj: [String: String] = ["kind": kind.rawValue, "ref": ref]
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    /// 解 RPC 回执。看不懂返回 nil。
    static func parse(_ json: String) -> Reply? {
        guard let data = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return Reply(ok: o["ok"] as? Bool ?? false,
                     kind: o["kind"] as? String ?? "",
                     ref: o["ref"] as? String ?? "",
                     mime: o["mime"] as? String ?? "",
                     bytes: (o["bytes"] as? NSNumber)?.intValue ?? 0,
                     error: o["error"] as? String ?? "",
                     pending: o["pending"] as? Bool ?? false,
                     canRegen: o["can_regen"] as? Bool ?? false)
    }

    /// 回执 → 下一步状态：ok 就等字节流（`fetching`），服务端说过期就 `expired`、没合成过就 `notSynthesized`，
    /// 其余（看不懂、bad_request、以后新加的错误码）`failed`。
    static func status(after reply: Reply?) -> Status {
        guard let reply else { return .failed }
        if reply.ok { return .fetching }
        switch reply.error {
        case "expired": return .expired
        case "not_synthesized": return .notSynthesized
        default: return .failed
        }
    }

    /// `cc.audio.regen` 回执 → 下一步状态：ok ＋ pending ＝ 服务端在现合成（`regenerating`，等字节流最多 `regenWait`）；
    /// ok 不带 pending ＝ 服务端本来就有（`fetching`，跟取回一样等）；其余同 `status(after:)`。
    static func regenStatus(after reply: Reply?) -> Status {
        guard let reply, reply.ok else { return status(after: reply) }
        return reply.pending ? .regenerating : .fetching
    }

    /// 气泡上给不给「重新生成」。
    static func offersRegen(_ s: Status) -> Bool { s == .notSynthesized }

    /// 「重新生成」按钮上的字。
    static let regenTitle = "重新生成"

    /// 气泡上那一行小字。nil ＝ 不显示。
    static func label(_ s: Status) -> String? {
        switch s {
        case .idle: nil
        case .fetching: "正在取音频…"
        case .expired: "音频已过期"
        case .failed: "没取到音频，点播放再试"
        case .notSynthesized: "语音没生成"
        case .regenerating: "正在重新生成…"
        }
    }

    /// 等字节流最多等多久：回执里有字节数就按 100 KB/s 的保守速率算，夹在 15–90 秒。
    static func streamWait(bytes: Int) -> TimeInterval {
        min(90, max(15, Double(bytes) / 100_000 + 10))
    }

    /// clip id / fid 只许字母数字下划线连字符、1–64 个字符（跟服务端 `REF_RE` 同一条），顺带防路径穿越。
    static func validRef(_ ref: String) -> Bool {
        !ref.isEmpty && ref.count <= 64
            && ref.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "_" || $0 == "-" }
    }

    /// 从段 id 认出「另一台设备上按住说话」那段的 clip id：`ccv-<clip id>`。
    ///
    /// 老版服务端 / 老版 App（不带 clip id）发的 `ccv-` 后面是服务端自己编的号（`x-<十六进制>` 或一串数字），
    /// 不是 clip id —— 那种取不到音频，当普通文字行。
    static func voiceRef(lineID id: String) -> String? {
        guard id.hasPrefix("ccv-") else { return nil }
        let ref = String(id.dropFirst(4))
        guard validRef(ref), !ref.hasPrefix("x-"), !ref.allSatisfy(\.isNumber) else { return nil }
        return ref
    }

    /// 这一行画不画成「远端语音气泡」（播放键 ＋ 转写）：带 clip id、而且本机 `CCVoiceClips` 里没有这一段
    /// （有的话本机那个语音气泡已经画了）。
    static func isRemoteVoice(voiceRef: String?, localClipIDs: Set<String>) -> Bool {
        guard let voiceRef, !voiceRef.isEmpty else { return false }
        return !localClipIDs.contains(voiceRef)
    }

    /// 语音气泡里显示的转写：去掉存盘时带的「🎤 」前缀。
    static func transcript(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("🎤") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return t
    }

    /// 本地缓存文件名：`<ref><后缀>`，后缀按 mime（认不出当 `.m4a`，App 录的就是它）。
    static func fileName(ref: String, mime: String) -> String {
        let ext: String = switch mime.split(separator: ";").first.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) ?? "" {
        case "audio/wav", "audio/x-wav": ".wav"
        case "audio/ogg", "audio/opus": ".ogg"
        case "audio/mpeg": ".mp3"
        case "audio/flac": ".flac"
        case "audio/webm": ".webm"
        default: ".m4a"
        }
        return ref + ext
    }

    /// 只留最近 `keep` 段：按**最后取回 / 播放时间**（新的在前）留前 `keep` 个，返回要删的。
    /// 时间一样的按名字排，结果稳定（不会这次删 A、下次删 B）。
    static func evict(_ entries: [(name: String, lastUsed: Date)], keep: Int = keep) -> [String] {
        let sorted = entries.sorted { a, b in
            a.lastUsed != b.lastUsed ? a.lastUsed > b.lastUsed : a.name < b.name
        }
        return sorted.dropFirst(max(0, keep)).map(\.name)
    }
}
