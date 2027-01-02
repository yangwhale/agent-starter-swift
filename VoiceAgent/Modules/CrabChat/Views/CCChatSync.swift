import Foundation
import LiveKit
import Observation
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// 断线回来补拉聊天记录：调服务端 `cc.history`，缺的行并进 `CCChatHistory`（Chris 2026-12-10）。
///
/// 规则（入参、回包解析、去重、seq 怎么走）全在 `CCChatSyncRules`，这里只管**什么时候调**和**调 RPC**：
///
/// - bot 那张嘴（`<房间>-speaker`）**出现在房间里的那一下**（刚连上、断线重连、服务端重启回来）——
///   `CCRoomSlot.refresh` 每轮调 `observe()`，只认「不在 → 在」的边沿；
/// - App **回到前台**（iOS `didBecomeActive` / Mac `NSApplication.didBecomeActive`）。
///
/// 本地见过的最大 seq 存 UserDefaults（每房间一个键）；本地记录是空的就要最近 200 条。
/// 一次最多翻 `CCChatSyncRules.maxPages` 页（服务端回包按 14 KB 截、`more` 为真接着要）。
/// 失败只打一行日志 —— 补拉是锦上添花，现场推的那条路（`lk.transcription`）不受影响。
///
/// **一个槽位一份**（挂在 `CCRoomSlot.chatSync`）：目标参与者、seq、本地记录都按房间分。
@MainActor
@Observable
final class CCChatSync {
    /// 每并进一批就加一 —— `ChatView` 读它，补出来的行才会立刻画出来
    /// （`CCChatHistory` 本身不是 Observable）。
    private(set) var revision = 0

    @ObservationIgnored private let room: Room
    @ObservationIgnored private let roomName: String
    @ObservationIgnored private let target: Participant.Identity
    @ObservationIgnored private let voiceNote: CCVoiceNote
    @ObservationIgnored private var running = false
    @ObservationIgnored private var speakerWasPresent = false
    // 观察者闭包只弱引用 self；槽位被拆掉后它留着也不会做任何事（deinit 是 nonisolated 的，碰不了这里）。
    @ObservationIgnored private var foregroundObserver: (any NSObjectProtocol)?
    /// 补拉来的回复行带着「属于哪一轮」（影子行 `log`）—— 交给 `CCBotStatus.noteReplyLogs`（`CCRooms` 接线）。
    @ObservationIgnored var onReplyLogs: (([(fid: String, log: String)]) -> Void)?
    /// 本机发过的附件消息的 cid（`CCAttachSender`）：补拉回来的 `cca-<cid>` 本机已经画了，跳过。
    @ObservationIgnored var ownCIDs: () -> Set<String> = { [] }

    private var seqKey: String { "cc.chatSync.seq.\(roomName)" }

    init(room: Room, roomName: String, voiceNote: CCVoiceNote) {
        self.room = room
        self.roomName = roomName
        self.voiceNote = voiceNote
        target = Participant.Identity(from: "\(roomName)-speaker")
        #if os(macOS)
            let name = NSApplication.didBecomeActiveNotification
        #else
            let name = UIApplication.didBecomeActiveNotification
        #endif
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: name, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.sync(reason: "回到前台") }
        }
    }

    /// `CCRoomSlot.refresh` 每轮调：bot 那张嘴刚出现在房间里就补拉一次。
    func observe() {
        let present = room.remoteParticipants[target] != nil
        defer { speakerWasPresent = present }
        if present && !speakerWasPresent { sync(reason: "bot 进房间") }
    }

    /// 补拉一次（已经在拉 / bot 不在房间就算了）。
    func sync(reason: String) {
        guard !running, room.remoteParticipants[target] != nil else { return }
        running = true
        Task { @MainActor in
            await run(reason: reason)
            running = false
        }
    }

    private func run(reason: String) async {
        let history = CCChatHistory.shared
        let defaults = UserDefaults.standard
        var stored = defaults.integer(forKey: seqKey)
        var since = CCChatSyncRules.startSeq(stored: stored, localEmpty: history.lines(room: roomName).isEmpty)
        var added = 0
        for _ in 0 ..< CCChatSyncRules.maxPages {
            let reply: String
            do {
                CCPowerCount.rpc(roomName, CCChatSyncRules.rpcMethod)
                reply = try await room.localParticipant.performRpc(
                    destinationIdentity: target,
                    method: CCChatSyncRules.rpcMethod,
                    payload: CCChatSyncRules.request(sinceSeq: since),
                    responseTimeout: 8
                )
            } catch {
                CCDiagLog.log("CCChatSync", "\(roomName) 补拉失败（\(reason)）：\(error.localizedDescription)")
                break
            }
            guard let page = CCChatSyncRules.parse(reply), page.ok else {
                CCDiagLog.log("CCChatSync", "\(roomName) 回包看不懂或服务端没有影子")
                break
            }
            // bot 给「我」的行点的表情（第二期）：按 id 记一份（不再按正文开头猜，G2）
            for r in page.rows where r.side == "user" {
                if let e = r.reactions, !e.isEmpty { CCBotReactionBook.shared.note(room: roomName, id: r.id, hint: nil, reactions: e) }
            }
            let logs = CCChatSyncRules.replyLogs(page.rows)
            if !logs.isEmpty { onReplyLogs?(logs) }
            let clipIDs = Set(voiceNote.clips.clips.map(\.id))
            let lines = CCChatSyncRules.lines(from: page.rows, local: history.lines(room: roomName),
                                              clipIDs: clipIDs, ownCIDs: ownCIDs())
            if !lines.isEmpty {
                history.record(room: roomName, lines)
                added += lines.count
                revision += 1
            }
            stored = CCChatSyncRules.advance(stored: stored, page: page)
            defaults.set(stored, forKey: seqKey)
            if !page.more || page.lastSeq <= since { break }
            since = page.lastSeq
        }
        if added > 0 { CCDiagLog.log("CCChatSync", "\(roomName) 补出 \(added) 行（\(reason)）") }
    }
}
