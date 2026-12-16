import Foundation
import Observation

/// bot 给「我」的消息点的表情（表情回应第二期，2026-12-16 Chris 16:02「你对我的话有什么看法，也可以适时给我的话加一个表情」）。
/// **按房间、按本机那一行的 id**。
///
/// 为什么不记在 `CCChatHistory.Line.reactions` 上：本机按住说话的语音气泡是 `CCVoiceClips` 画的，不走聊天记录那一行；
/// 本机打的字在聊天记录里是 SDK 的 UUID，服务端说的是 `cca-<流 id>`（`CCReactionRules.resolveMine` 按 hint 对上）。
/// 一个小本子统一记，聊天页画「我」的气泡时按 id 查（语音气泡查 `ccv-<clip id>`）。
///
/// 来源：数据包 `cc.line.react`（`by:"bot"`，`CCAttachSender` 收）、补拉影子 user 行的 `reactions`（`CCChatSync`）。
/// 存盘：Application Support/CCBotReactions/<房间>.json，只留最近 `keep` 条。可观察：数据包一到，气泡下面就长出胶囊。
@MainActor
@Observable
final class CCBotReactionBook {
    static let shared = CCBotReactionBook()
    static let keep = 400

    private(set) var byRoom: [String: [String: [String]]] = [:]
    @ObservationIgnored private var order: [String: [String]] = [:]
    @ObservationIgnored private var loaded: Set<String> = []

    func reactions(room: String, lineID: String) -> [String] {
        load(room)
        return byRoom[room]?[lineID] ?? []
    }

    /// 记一份（整份状态，服务端为准）。`id` 先按 `CCReactionRules.resolveMine` 对到本机那一行。
    func note(room: String, id: String, hint: String?, reactions: [String]) {
        load(room)
        let mine = CCChatHistory.shared.lines(room: room).filter { !$0.agent }.map { CCReactionRules.MineRow(id: $0.id, text: $0.text) }
        let key = CCReactionRules.resolveMine(id: id, hint: hint, rows: mine)
        if byRoom[room]?[key] == reactions { return }
        if byRoom[room]?[key] == nil { order[room, default: []].append(key) }
        byRoom[room, default: [:]][key] = reactions.isEmpty ? nil : reactions
        if reactions.isEmpty { order[room]?.removeAll { $0 == key } }
        if let o = order[room], o.count > Self.keep {
            for k in o.prefix(o.count - Self.keep) { byRoom[room]?[k] = nil }
            order[room] = Array(o.suffix(Self.keep))
        }
        save(room)
    }

    // MARK: - 存盘（同 `CCQuoteBook`）

    private struct Disk: Codable {
        var order: [String]
        var reactions: [String: [String]]
    }

    private static let io = DispatchQueue(label: "cc.bot-reaction-book.io", qos: .utility)

    private func url(_ room: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("CCBotReactions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(room).json")
    }

    private func load(_ room: String) {
        guard !loaded.contains(room) else { return }
        loaded.insert(room)
        guard let data = try? Data(contentsOf: url(room)),
              let d = try? JSONDecoder().decode(Disk.self, from: data) else { return }
        byRoom[room] = d.reactions
        order[room] = d.order
    }

    private func save(_ room: String) {
        let d = Disk(order: order[room] ?? [], reactions: byRoom[room] ?? [:])
        guard let data = try? JSONEncoder().encode(d) else { return }
        let dest = url(room)
        Self.io.async { try? data.write(to: dest, options: .atomic) }
    }
}
