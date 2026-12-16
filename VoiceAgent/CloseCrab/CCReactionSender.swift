import Foundation
import LiveKit

// 表情回应第一期的「发」（2026-12-16，设计见 docs/quote-design.md §13）。纯逻辑在 `CCReactionRules`。
//
// 点一下：本地先改（气泡下面的胶囊立刻出现 / 消失）→ RPC `cc.react` → 回包为准；失败退回点之前的样子、提示一行。
// 别的设备靠数据包 `cc.line.react`（`CCAttachSender` 收），不在线的靠 `cc.history` 补拉（影子行 `reactions`）。
extension CCRoomSlot {
    /// bot 那张嘴的 `cc.caps` 里有没有 `react`。没有 ⇒ 不出入口（老服务端没有 `cc.react`）。每次现读，同 `serverSupportsQuote`。
    var serverSupportsReact: Bool {
        let id = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        return CCMessageMenuRules.supportsReact(capsRaw: session.room.remoteParticipants[id]?.attributes[CCQuoteRules.capsAttr])
    }

    /// 这一行的「表情回应」动作；不能点（不是 bot 回复 / 服务端不支持）⇒ nil，入口整个不出现。
    func reactAction(_ l: CCChatHistory.Line) -> ((String) -> Void)? {
        guard CCReactionRules.canReact(lineID: l.id), serverSupportsReact else { return nil }
        return { [weak self] e in self?.toggleReaction(l.id, e) }
    }

    /// 点 / 撤回一个表情（菜单里点、点胶囊都走这里）。
    func toggleReaction(_ lineID: String, _ emoji: String) {
        guard let e = CCReactionRules.canonical(emoji) else { return }
        let before = CCChatHistory.shared.lines(room: name).first { $0.id == lineID }?.reactions ?? []
        let (after, on) = CCReactionRules.toggled(before, e)
        attach.applyReactions(id: lineID, after)
        CCHaptics.messageMenu()
        let room = session.room
        let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        Task { @MainActor [weak self] in
            let reply = try? await room.localParticipant.performRpc(
                destinationIdentity: target, method: CCReactionRules.rpcMethod,
                payload: CCReactionRules.request(id: lineID, emoji: e, on: on), responseTimeout: 8)
            guard let self else { return }
            if let r = reply.flatMap(CCReactionRules.parseReply) {
                self.attach.applyReactions(id: lineID, r)
            } else {
                print("[CCReaction] \(self.name) cc.react 失败：\(reply ?? "没有回包")")
                self.attach.applyReactions(id: lineID, before)
                self.attach.showNotice("表情没加上，稍后再试")
            }
        }
    }
}
