import Foundation
import LiveKit
import Observation

/// 「这一行引用了哪条」的本地账（App「引用」第一期，2026-12-15）。**按房间、按段 id**。
///
/// 两个来源：
/// - 数据包 `cc.line.quote`（另一台设备发了一条带引用的，服务端紧挨在那行 `lk.transcription` 之前发；
///   SDK 的 `session.messages` 读不到 `lk.transcription` 的 attributes，所以另发一包 —— 同 `cc.line.atts` / `CCFileStore.lineAtts`）；
/// - 本机按住说话带的引用（`ccv-<clip id>`）：本机语音气泡是 `CCVoiceClips` 画的，不走 `CCChatHistory.Line`，引用只能记这里；
///   没发出去点重发时也从这里取回同一条引用。
///
/// 存盘：Application Support/CCQuotes/<房间>.json，只留最近 `keep` 条。可观察：数据包晚到，聊天页照样补画上引用块。
@MainActor
@Observable
final class CCQuoteBook {
    static let shared = CCQuoteBook()
    static let keep = 400

    private(set) var byRoom: [String: [String: CCQuoteRef]] = [:]
    @ObservationIgnored private var order: [String: [String]] = [:]
    @ObservationIgnored private var loaded: Set<String> = []

    func quote(room: String, lineID: String) -> CCQuoteRef? {
        load(room)
        return byRoom[room]?[lineID]
    }

    func note(room: String, lineID: String, quote: CCQuoteRef) {
        load(room)
        if byRoom[room]?[lineID] == quote { return }
        if byRoom[room]?[lineID] == nil { order[room, default: []].append(lineID) }
        byRoom[room, default: [:]][lineID] = quote
        if let o = order[room], o.count > Self.keep {
            for id in o.prefix(o.count - Self.keep) { byRoom[room]?[id] = nil }
            order[room] = Array(o.suffix(Self.keep))
        }
        save(room)
    }

    // MARK: - 存盘

    private struct Disk: Codable {
        var order: [String]
        var quotes: [String: CCQuoteRef]
    }

    private static let io = DispatchQueue(label: "cc.quote-book.io", qos: .utility)

    private func url(_ room: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("CCQuotes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(room).json")
    }

    private func load(_ room: String) {
        guard !loaded.contains(room) else { return }
        loaded.insert(room)
        guard let data = try? Data(contentsOf: url(room)),
              let d = try? JSONDecoder().decode(Disk.self, from: data) else { return }
        byRoom[room] = d.quotes
        order[room] = d.order
    }

    private func save(_ room: String) {
        let d = Disk(order: order[room] ?? [], quotes: byRoom[room] ?? [:])
        guard let data = try? JSONEncoder().encode(d) else { return }
        let dest = url(room)
        Self.io.async { try? data.write(to: dest, options: .atomic) }
    }
}

// MARK: - 槽位上的引用：引用条、能力判断、发

extension CCRoomSlot {
    /// bot 那张嘴（`<房间>-speaker`）的 `cc.caps` 里有没有 `quote`。没有 ⇒ 老服务端会悄悄丢掉 `cc.post.quote`，
    /// 要把引用折进正文（R15）。每次发的时候现读，不缓存（服务端重启升级后立刻生效）。
    var serverSupportsQuote: Bool {
        let id = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        return CCQuoteRules.supportsQuote(capsRaw: session.room.remoteParticipants[id]?.attributes[CCQuoteRules.capsAttr])
    }

    /// 输入框挂着引用条时发一条打字消息（手机输入行、Mac 输入框共用）。返回 true ＝ 发了（调用方清输入框）。
    ///
    /// - 新服务端：整条走 `cc.post`（带 `quote`，跟托盘里的附件合成一条），有回执、四端 id 一致、失败能重发；
    /// - 老服务端：引用按飞书格式折进正文（`CCQuoteRules.fold`），有附件走 `cc.post`、没有走 `lk.chat`。
    /// 正文和附件都没有 ⇒ 不发（微信也要打了字才能发）。发出去引用条就收起；发不出去（还在压缩、太长）留着。
    func sendQuoted(text: String) -> Bool {
        guard let q = quote else { return false }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !attach.tray.isEmpty else { return false }
        if serverSupportsQuote {
            guard attach.send(text: t, quote: q) else { return false }
            quote = nil
            return true
        }
        guard let folded = CCQuoteRules.fold(q, body: t) else {
            attach.showNotice("消息太长（\(t.count) 字），最多 \(CCQuoteRules.bodyMax) 字")
            return false
        }
        print("[CCQuote] \(name) 服务端还不支持引用（没有 cc.caps），引用折进正文发")
        if !attach.tray.isEmpty {
            guard attach.send(text: folded) else { return false }
            quote = nil
            return true
        }
        quote = nil
        let s = session
        Task { await CCSendFeedback.send(.typed) { await s.send(text: folded) != nil } }
        return true
    }
}
