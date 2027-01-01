import Foundation
import LiveKit
import Observation
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// 新聊天页的开关（设计稿 CloseCrab docs/app-chat-pipeline-design.md）。默认开；出事时回老界面：
/// 启动参数 `-cc.chatPipelineOff YES`，或 `defaults write <bundle id> cc.chatPipelineOff -bool YES`。
/// 读一次、整个进程不变（Session 建的时候要定用不用 SDK 默认接收器）。
enum CCChatPipeline {
    static let enabled: Bool = !UserDefaults.standard.bool(forKey: "cc.chatPipelineOff")
}

/// 仓库（`CCChatStore`）和 LiveKit 之间的那一层：**所有入口都写进仓库，界面只读仓库**（§1）。
///
/// - 实时：自己注册 `lk.transcription` 的处理器（Session 建时传 `receivers: []`，不用 SDK 默认接收器，R16），
///   读完整流 ＋ 属性 `cc.oseq` / `cc.trev` / …（S7）；
/// - 补拉：第一次 `cc.history {mode:"latest"}` 拉最近 200 条（拉全才算可用，R11），之后从 `head_seq` 起增量；
///   重复的触发合并成「跑完再补跑一次」（G9）；
/// - 旁路数据包：`cc.line.react` / `cc.line.atts` / `cc.line.quote` 按 id 写进仓库，行没到进待挂；
/// - 发送：本机起 cid、同步上屏一行 `cca-<cid>`，再调 `cc.post`；回执带 oseq（S2）；超时 / 断线 ⇒ 未确认，
///   连上后 `cc.line.get` 核对，服务端没有就用同一个 cid 重发（服务端按 cid 幂等）。
@MainActor
@Observable
final class CCChatFeed {
    /// 每变一次加一（Mac 的 SwiftUI 列表、会话列表预览读它）。
    private(set) var revision = 0
    /// Mac 列表：跳回原消息的目标（`CCChatPage` 写、`CCChatListMac` 读完清掉）。
    var macJump: String?

    @ObservationIgnored let store = CCChatStore()
    @ObservationIgnored let roomName: String
    @ObservationIgnored private let room: Room
    @ObservationIgnored private let target: Participant.Identity
    @ObservationIgnored private var listeners: [UUID: ([CCChatStore.Change]) -> Void] = [:]
    @ObservationIgnored private var packetDelegate: PacketDelegate?
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var speakerWasPresent = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var inflight: Set<String> = []
    /// 按住说话那一行正在跟服务端核对（一行只开一个核对循环）／发完（补发完）的时刻
    @ObservationIgnored private var voiceWatching: Set<String> = []
    @ObservationIgnored private var voiceSentAt: [String: TimeInterval] = [:]
    /// 本机那段录音的转写情况（`CCRoomSlot` 接到 `CCVoiceClips`）：nil ＝ 本机没有这段
    @ObservationIgnored var voiceEcho: ((String) -> (echoed: Bool, rejected: Bool)?)?
    /// 核对结论：clip id → 没有送达（亮重发键）／ 送达了（灭重发键）
    @ObservationIgnored var onVoiceUndelivered: ((String) -> Void)?
    @ObservationIgnored var onVoiceDelivered: ((String) -> Void)?
    @ObservationIgnored private var foregroundObserver: (any NSObjectProtocol)?
    /// 回复属于哪一轮（给 `CCBotStatus`，它据此去拉那一轮的步骤，回复气泡上的步骤入口才挂得上）。
    @ObservationIgnored var onReplyLogs: (([(fid: String, log: String)]) -> Void)?
    /// 聊天仓库里出现或更新了带 A2UI 元数据的行（冷启动恢复、`cc.history` 补拉、实时 `cck-` 行）→ 交给 `CCUISurfaceStore` 重建 Surface。
    @ObservationIgnored var onUILines: (([CCChatItem]) -> Void)?

    /// 实时处理器在后台线程里拿到一行，按房间名找回这一份（处理器必须 nonisolated 构造，不能捕获 MainActor 对象）。
    private static var registry: [String: CCChatFeed] = [:]

    /// 按房间名找仓库（侧栏「这个会话的文件」等只知道房间名的地方用）。
    static func store(room: String) -> CCChatStore? { registry[room]?.store }

    init(room: Room, roomName: String) {
        self.room = room
        self.roomName = roomName
        target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
        load()
        store.onChange = { [weak self] changes in self?.changed(changes) }
        Self.registry[roomName] = self
        guard CCChatPipeline.enabled else { return }
        let handler = Self.makeHandler(roomName)
        Task {
            do {
                try await room.registerTextStreamHandler(for: "lk.transcription", onNewStream: handler)
            } catch {
                CCDiagLog.log("CCChatFeed", "\(roomName) 挂 lk.transcription 失败：\(error.localizedDescription)")
            }
        }
        let d = PacketDelegate(roomName: roomName)
        packetDelegate = d
        room.add(delegate: d)
        #if os(macOS)
            let name = NSApplication.didBecomeActiveNotification
        #else
            let name = UIApplication.didBecomeActiveNotification
        #endif
        foregroundObserver = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sync(reason: "回到前台") }
        }
    }

    // MARK: - 订阅（列表控制器）

    @discardableResult
    func listen(_ f: @escaping ([CCChatStore.Change]) -> Void) -> UUID {
        let id = UUID()
        listeners[id] = f
        return id
    }

    func unlisten(_ id: UUID) { listeners[id] = nil }

    private func changed(_ changes: [CCChatStore.Change]) {
        revision += 1
        for f in listeners.values { f(changes) }
        scheduleSave()
    }

    // MARK: - 实时

    nonisolated private static func makeHandler(_ roomName: String) -> TextStreamHandler {
        { reader, _ in
            let attrs = reader.info.attributes
            let text: String
            do { text = try await reader.readAll() } catch { return }   // 流中途断了：丢掉，等补拉
            guard let id = attrs["lk.segment_id"], !id.isEmpty else { return }
            await MainActor.run { CCChatFeed.registry[roomName]?.receivedLive(id: id, text: text, attributes: attrs) }
        }
    }

    private func receivedLive(id: String, text: String, attributes: [String: String]) {
        let line = CCServerLine.live(id: id, text: text, attributes: attributes)
        guard !(line.text ?? "").isEmpty || line.uiSid != nil else { return }
        store.apply(line)
        noteLogs([line])
        notifyUILines(ids: [line.id])
    }

    private func notifyUILines(ids: [String]) {
        guard let onUILines else { return }
        let items = ids.compactMap { id -> CCChatItem? in
            guard let it = store.item(id), it.effectiveUISid != nil else { return nil }
            return it
        }
        if !items.isEmpty { onUILines(items) }
    }

    /// 启动挂好 `onUILines` 后调一次：把从本地磁盘恢复出来的历史卡片行交给 `CCUISurfaceStore` 重建 Surface。
    func replayPersistedUILines() {
        let items = store.uiItems()
        if !items.isEmpty { onUILines?(items) }
    }

    private func noteLogs(_ lines: [CCServerLine]) {
        let pairs = lines.compactMap { l -> (fid: String, log: String)? in
            guard l.id.hasPrefix("ccr-"), let g = l.log, !g.isEmpty else { return nil }
            return (String(l.id.dropFirst(4)), g)
        }
        if !pairs.isEmpty { onReplyLogs?(pairs) }
    }

    private final class PacketDelegate: NSObject, RoomDelegate, @unchecked Sendable {
        let roomName: String
        init(roomName: String) { self.roomName = roomName }

        nonisolated func room(_ room: Room, participant: RemoteParticipant?,
                              didReceiveData data: Data, forTopic topic: String,
                              encryptionType: EncryptionType) {
            let name = roomName
            if topic == CCReactionRules.lineTopic, let lr = CCReactionRules.parseLine(data) {
                Task { @MainActor in CCChatFeed.registry[name]?.store.applyReactions(id: lr.id, lr.reactions) }
            } else if topic == CCAttachRules.lineAttsTopic, let la = CCAttachRules.parseLineAtts(data) {
                Task { @MainActor in CCChatFeed.registry[name]?.store.applyAtts(id: la.id, la.atts) }
            } else if topic == CCQuoteRules.lineTopic, let lq = CCQuoteRules.parseLine(data) {
                Task { @MainActor in CCChatFeed.registry[name]?.store.applyQuote(id: lq.id, lq.quote) }
            } else if topic == "cc.line.state",
                      let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let id = o["id"] as? String, let st = o["state"] as? String {
                // 一行的状态变了（排队中 / 已交给 bot / 已取消，服务端 `core/app_queue`）
                let trev = (o["trev"] as? NSNumber)?.intValue
                Task { @MainActor in
                    guard let f = CCChatFeed.registry[name] else { return }
                    f.store.apply(CCServerLine(id: id, state: st, trev: trev))
                    // 自己那段语音还没拿到服务端那一行：状态到了说明那一行已经有了，马上去拿（不等下一次轮询）
                    if id.hasPrefix("ccv-"), f.store.item(id)?.key == nil { f.nudgeVoice(id) }
                }
            }
        }
    }

    // MARK: - 补拉

    /// `CCRoomSlot.refresh` 每轮调：bot 那张嘴刚出现在房间里就补拉一次。
    func observe() {
        let present = room.remoteParticipants[target] != nil
        defer { speakerWasPresent = present }
        if present && !speakerWasPresent { sync(reason: "bot 进房间") }
    }

    /// 单行按需拉取（例如实时 `show` 表格卡补拿完整 `stage.table`）；失败静默，已有完整卡片不被 `ui_trimmed` 覆盖。
    func fetchLine(_ id: String) {
        guard CCChatPipeline.enabled, !id.isEmpty, room.remoteParticipants[target] != nil else { return }
        Task { @MainActor [weak self] in
            guard let self, let d = try? await self.rpc("cc.line.get", ["id": id]),
                  d["status"] as? String == "line",
                  let row = d["line"] as? [String: Any],
                  let line = CCServerLine.parse(row) else { return }
            self.store.apply(line)
            self.noteLogs([line])
            self.notifyUILines(ids: [line.id])
        }
    }

    /// 补拉一次。正在拉 ⇒ 记下来，跑完再补跑一次（不丢触发，G9）。
    func sync(reason: String) {
        guard CCChatPipeline.enabled, room.remoteParticipants[target] != nil else { return }
        if syncing { syncAgain = true; return }
        syncing = true
        Task { @MainActor in
            await run(reason: reason)
            syncing = false
            if syncAgain {
                syncAgain = false
                sync(reason: "补跑")
            }
        }
    }

    private func rpc(_ method: String, _ payload: [String: Any], timeout: TimeInterval = 8) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: payload)
        CCPowerCount.rpc(roomName, method)
        let started = Date()
        let raw: String
        do {
            raw = try await room.localParticipant.performRpc(destinationIdentity: target, method: method,
                                                             payload: String(decoding: data, as: UTF8.self),
                                                             responseTimeout: timeout)
        } catch {
            // 诊断日志（12-21）：RPC 失败一律留一行 —— 方法、用时、错误码、此刻房间状态（「判定连着但 RPC 超时」就是这一行）
            CCDiagLog.shared.write("CCChatFeed", "\(roomName) RPC \(method) 失败 \(Int(Date().timeIntervalSince(started) * 1000))ms"
                + "（\(CCDiagLog.describe(error))）\(CCDiagLog.roomState(room, bot: target.stringValue))")
            throw error
        }
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
    }

    private func applyPage(_ d: [String: Any]) -> Int {
        let lines = (d["lines"] as? [[String: Any]] ?? []).compactMap(CCServerLine.parse)
        store.apply(lines)
        noteLogs(lines)
        notifyUILines(ids: lines.map(\.id))
        return lines.count
    }

    private func run(reason: String) async {
        do {
            if !store.ready {
                // 第一次：按 oseq 从新往旧翻，拉够 200 条或翻到头（S9 / R11）
                var got = 0
                var before: [String: Any] = [:]
                var head = 0
                for page in 0 ..< 15 {
                    var req: [String: Any] = ["mode": "latest", "limit": 200]
                    req.merge(before) { _, b in b }
                    let d = try await rpc("cc.history", req)
                    guard d["ok"] as? Bool == true else { break }
                    if page == 0 { head = (d["head_seq"] as? NSNumber)?.intValue ?? 0 }
                    got += applyPage(d)
                    guard d["more"] as? Bool == true, got < 200,
                          let o = (d["oldest_oseq"] as? NSNumber)?.intValue else { break }
                    before = ["before_oseq": o]
                    if let i = d["oldest_id"] as? String { before["before_id"] = i }
                }
                store.headSeq = max(store.headSeq, head)
                store.ready = true
                CCDiagLog.log("CCChatFeed", "\(roomName) 第一次拉全 \(got) 行（\(reason)）head=\(head)")
            } else {
                var since = store.headSeq
                var got = 0
                for _ in 0 ..< 15 {
                    let d = try await rpc("cc.history", ["since_seq": since, "limit": 200])
                    guard d["ok"] as? Bool == true else { break }
                    got += applyPage(d)
                    let last = (d["last_seq"] as? NSNumber)?.intValue ?? since
                    store.headSeq = max(store.headSeq, last)
                    if d["more"] as? Bool != true || last <= since { break }
                    since = last
                }
                if got > 0 { CCDiagLog.log("CCChatFeed", "\(roomName) 补拉 \(got) 行（\(reason)）") }
            }
            scheduleSave()
            dumpIfAsked(reason)
        } catch {
            CCDiagLog.log("CCChatFeed", "\(roomName) 补拉失败（\(reason)）：\(error.localizedDescription)")
            dumpIfAsked("补拉失败：\(error.localizedDescription)")
        }
        await checkUnconfirmed()
    }

    // MARK: - 发送

    /// 本机插一条可引用的 DEBUG / 系统提示气泡（不发往服务端，仅留在本地聊天窗口供引用反馈）。
    @discardableResult
    func appendLocalNotice(_ text: String) -> String {
        let id = store.appendLocalNotice(text: text)
        scheduleSave()
        return id
    }

    /// 打字发送（回车 / 发送键里**同步**调，S10）：本机起 cid、上屏、再调 `cc.post`。空 / 太长 ⇒ false。
    @discardableResult
    func send(text: String, quote: CCQuoteRef?) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 2000 else { return false }
        let cid = UUID().uuidString.lowercased()
        let id = CCAttachRules.lineID(cid: cid)
        store.sendLocal(id: id, text: t, quote: quote)
        CCDiagLog.shared.write("CCChatFeed", "\(roomName) 打字发送 \(CCDiagLogRules.messageMeta(id: id, text: t, kind: "typed"))"
            + "\(quote != nil ? " 带引用" : "") \(CCDiagLog.roomState(room, bot: target.stringValue))")
        CCSendFeedback.fire(.typed, .tapped)
        Task { await post(id: id, source: .typed) }
        return true
    }

    /// 头部手势回答：完全复用本机插行（`cca-<cid>` + `store.sendLocal`）与服务端核对落位流程，
    /// 仅在传输层走 `lk.chat` 文本流附带 `cc.gesture` / `cc.optl` 属性（供服务端念确认句并写同 id 影子）。
    @discardableResult
    func sendGesture(text: String, gesture: String, label: String) async -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 2000 else { return false }
        let cid = UUID().uuidString.lowercased()
        let id = CCAttachRules.lineID(cid: cid)
        store.sendLocal(id: id, text: t, quote: nil)
        CCDiagLog.shared.write("CCChatFeed", "\(roomName) 手势回答发送 \(CCDiagLogRules.messageMeta(id: id, text: t, kind: "gesture"))"
            + " gesture=\(gesture) label=\(label) \(CCDiagLog.roomState(room, bot: target.stringValue))")

        var attrs: [String: String] = [HeadGestureConfig.gestureAttr: gesture]
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanLabel.isEmpty {
            attrs[HeadGestureConfig.labelAttr] = cleanLabel
        }
        let options = StreamTextOptions(
            topic: HeadGestureConfig.chatTopic,
            attributes: attrs,
            id: cid
        )
        do {
            let sentInfo = try await room.localParticipant.sendText(t, options: options)
            let attrSummary = sentInfo.attributes
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ",")
            CCDiagLog.shared.write(
                "CCQuickReply",
                "手势回答发出 topic=\(sentInfo.topic) id=\(sentInfo.id) attrs=[\(attrSummary)] len=\(t.count)"
            )
            // 立刻向服务端核对影子行，拿回真实 oseq / state 并按服务端序号落位（不留在待发尾段）
            confirmGesture(id)
            return true
        } catch {
            store.setSend(id, .failed, error: "没发出去（\(error.localizedDescription)）")
            CCDiagLog.shared.write("CCQuickReply", "手势快捷回复没发出去 gesture=\(gesture) len=\(t.count)（\(CCDiagLog.describe(error))）")
            return false
        }
    }

    /// 手势回答经 `lk.chat` 发出后，立刻用 `cc.line.get` 核对影子行以拿到服务端 `oseq` 与排队状态。
    /// `lk.chat` 服务端写影子是异步的，短退避重试（0.15 / 0.35 / 0.8 / 2.0s）避免首查抢在写影子之前误判 gone。
    private func confirmGesture(_ id: String) {
        Task { @MainActor [weak self] in
            let delays: [Double] = [0.15, 0.35, 0.8, 2.0]
            for (idx, delay) in delays.enumerated() {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.store.item(id)?.key == nil else { return }
                do {
                    let d = try await self.rpc("cc.line.get", ["id": id])
                    if d["status"] as? String == "line",
                       let row = d["line"] as? [String: Any],
                       let l = CCServerLine.parse(row)
                    {
                        self.store.apply(l)
                        if self.store.item(id)?.send == .pending { self.store.setSend(id, .sent) }
                        if self.store.realignToServerOrder() > 0 { self.scheduleSave() }
                        CCDiagLog.shared.write("CCChatFeed", "\(self.roomName) 手势回答已核对落位 id=\(id) oseq=\(l.oseq ?? -1) state=\(l.state ?? "?") attempt=\(idx + 1)")
                        return
                    }
                } catch {
                    if String(describing: error).contains("1400") {
                        self.store.settleLocal(id)
                        return
                    }
                }
            }
            guard let self, self.store.item(id)?.key == nil else { return }
            self.store.setSend(id, .unconfirmed)
            CCDiagLog.shared.write("CCChatFeed", "\(self.roomName) 手势回答暂未拿到服务端影子 id=\(id)，转未确认待重连核对")
        }
    }

    /// 发送失败的那条点了重发：同一个 cid 再发（服务端按 cid 幂等）。
    func retry(_ id: String) {
        guard let it = store.item(id), it.send == .failed || it.send == .unconfirmed else { return }
        CCDiagLog.shared.write("CCChatFeed", "\(roomName) 点了重发 id=\(id)（原状态 \(it.send)）")
        store.setSend(id, .pending)
        Task { await post(id: id, source: .resend) }
    }

    private func post(id: String, source: CCSendFeedbackRules.Source) async {
        guard id.hasPrefix("cca-"), !inflight.contains(id), let it = store.item(id) else { return }
        inflight.insert(id)
        defer { inflight.remove(id) }
        let cid = String(id.dropFirst(4))
        let payload = CCAttachRules.postRequest(cid: cid, text: it.text, atts: (it.atts ?? []).map(\.id),
                                                quote: it.quote.map { CCQuoteRules.payload($0) })
        let started = Date()
        func ms() -> Int { Int(Date().timeIntervalSince(started) * 1000) }
        do {
            let raw = try await room.localParticipant.performRpc(destinationIdentity: target, method: CCAttachRules.postRPC,
                                                                 payload: payload, responseTimeout: 20)
            let d = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
            if d["ok"] as? Bool == true {
                CCDiagLog.shared.write("CCChatFeed", "\(roomName) cc.post 送达 id=\(id) \(ms())ms oseq=\((d["oseq"] as? NSNumber)?.intValue ?? -1)"
                    + " state=\(d["state"] as? String ?? "?")（\(source.rawValue)）")
                let oseq = (d["oseq"] as? NSNumber)?.intValue ?? Int(Date().timeIntervalSince1970 * 1000)
                store.apply(CCServerLine(id: id, state: d["state"] as? String ?? "received", oseq: oseq,
                                         trev: (d["trev"] as? NSNumber)?.intValue,
                                         ts: (d["ts"] as? NSNumber)?.doubleValue))
                store.setSend(id, .sent)
                CCSendFeedback.fire(source, .sent)
            } else {
                let err = d["error"] as? String ?? "看不懂的回包"
                CCDiagLog.shared.write("CCChatFeed", "\(roomName) cc.post 被拒 id=\(id) \(ms())ms error=\(err)（\(source.rawValue)）")
                store.setSend(id, .failed, error: err == "not_ready" ? "bot 还没就绪，点一下重发" : "没发出去（\(err)）")
                CCSendFeedback.fire(source, .failed)
            }
        } catch {
            // 超时 / 断线：可能到了、只是没等到回执 ⇒ 未确认，连上后核对（§4.7）
            store.setSend(id, .unconfirmed)
            CCDiagLog.log("CCChatFeed", "\(roomName) cc.post 没等到回执：\(error.localizedDescription)"
                + "（id=\(id) \(ms())ms \(CCDiagLog.describe(error)) \(CCDiagLog.roomState(room, bot: target.stringValue))）")
        }
    }

    /// 待发 / 未确认的本机打字：问服务端这一行在不在（S5）。在 ⇒ 按服务端的；没有 ⇒ 同一个 cid 重发；处理中 / 不知道 ⇒ 留着。
    /// 本机语音行（`ccv-`）一直没落定的（旧版本留下的、转写回来时没核对上的）也在这里补核对：
    /// 服务端有 ⇒ 按服务端的；超过 10 分钟服务端还说不认识 ⇒ 这是「没听到声音」那类老行，直接从本机清掉
    /// （Chris 12-17 07:45：底部那几条一直卡着）；不到 10 分钟 ⇒ 按本机时间落定。
    private func checkUnconfirmed() async {
        // 按住说话的行：没拿到服务端那一行的都重新核对一遍（断线重连 / 回前台 / 重启后，12-17）
        for id in store.ids where id.hasPrefix("ccv-") {
            guard store.item(id)?.key == nil, !voiceWatching.contains(id) else { continue }
            if !(await checkVoice(id)) { confirmVoice(id, fresh: false) }
        }
        let ids = store.ids.filter { id in
            guard id.hasPrefix("cca-"), !inflight.contains(id), let it = store.item(id) else { return false }
            return it.send == .unconfirmed || ((it.send == .pending || it.send == .sent) && it.key == nil)
        }
        if !ids.isEmpty { CCDiagLog.shared.write("CCChatFeed", "\(roomName) 核对 \(ids.count) 条待发 / 未确认的打字") }
        for id in ids {
            guard let d = try? await rpc("cc.line.get", ["id": id]) else { continue }
            CCDiagLog.shared.write("CCChatFeed", "\(roomName) 核对 id=\(id) → \(d["status"] as? String ?? "?")")
            switch d["status"] as? String {
            case "line":
                if let row = d["line"] as? [String: Any], let l = CCServerLine.parse(row) {
                    store.apply(l)
                    if store.item(id)?.send != .failed { store.setSend(id, .sent) }
                }
            case "gone":
                // 仅未确认/待发走 cc.post 重发；已标 sent 却没序号的历史行直接按本机时间落定，不重复投递
                if store.item(id)?.send == .sent {
                    store.settleLocal(id)
                } else {
                    await post(id: id, source: .resend)
                }
            default:
                break
            }
        }
        let realigned = store.realignToServerOrder()
        if realigned > 0 {
            CCDiagLog.log("CCChatFeed", "\(roomName) 核对后按服务端 oseq 归位 \(realigned) 条错位气泡")
            scheduleSave()
        }
    }

    // MARK: - 按住说话送达判定（Chris 12-17 13:54）

    var serverSupportsVoiceAck: Bool {
        guard let raw = room.remoteParticipants[target]?.attributes[CCQuoteRules.capsAttr],
              let arr = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [Any] else { return false }
        return arr.contains { ($0 as? String) == "voiceack" }
    }

    /// 按住说话那段发完 / 补发完 / 转写回来了：每 3 秒问一次服务端，直到有结论
    /// （拿到那一行 ⇒ 送达；`CCVoiceDelivery.decide` 说没有送达 / 落定 / 清掉）。`fresh` ＝ 从现在起重新计时。
    func confirmVoice(_ id: String, fresh: Bool = true) {
        if fresh { voiceSentAt[id] = Date().timeIntervalSince1970 }
        guard !voiceWatching.contains(id) else { return }
        voiceWatching.insert(id)
        Task { @MainActor in
            defer { voiceWatching.remove(id) }
            while !(await checkVoice(id)) {
                try? await Task.sleep(for: .seconds(CCVoiceDelivery.pollEvery))
            }
        }
    }

    /// 收到这一行的状态推送、它又还没拿到服务端那一行：马上问一次。
    func nudgeVoice(_ id: String) {
        Task { @MainActor in _ = await checkVoice(id) }
    }

    /// 问一次。返回 true ＝ 有结论了（不用再问）。
    private func checkVoice(_ id: String) async -> Bool {
        guard let it = store.item(id), it.key == nil else { return true }
        let clipID = String(id.dropFirst(4))
        let d = try? await rpc("cc.line.get", ["id": id])
        if d?["status"] as? String == "line", let row = d?["line"] as? [String: Any], let l = CCServerLine.parse(row) {
            store.apply(l)
            if store.item(id)?.send == .pending { store.setSend(id, .sent) }
            voiceSentAt[id] = nil
            if store.item(id)?.send != .failed { onVoiceDelivered?(clipID) }
            return true
        }
        guard store.item(id)?.key == nil else { return true }
        let echo = voiceEcho?(clipID)
        let age = Date().timeIntervalSince1970 - (voiceSentAt[id] ?? it.ts)
        let action = CCVoiceDelivery.decide(CCVoiceDelivery.status(d?["status"] as? String), age: age,
                                            serverAcks: serverSupportsVoiceAck,
                                            echoed: echo?.echoed ?? false, rejected: echo?.rejected ?? false)
        switch action {
        case .waitAgain:
            return false
        case .undelivered:
            CCDiagLog.log("CCChatFeed", "\(roomName) \(id) 没有送达（服务端 \(d?["status"] as? String ?? "没回")，已过 \(Int(age)) 秒）")
            store.setSend(id, .failed, error: CCVoiceDelivery.undeliveredError)
            onVoiceUndelivered?(clipID)
        case .settle:
            store.settleLocal(id)
        case .remove:
            store.removeLocal(id)
        case .pauseAsking:
            // 不下结论（界面上本来就不转圈，`CCVoiceSendMark`）；断线重连 / 回前台补拉时（checkUnconfirmed）再问
            CCDiagLog.log("CCChatFeed", "\(roomName) \(id) 服务端一直 \(d?["status"] as? String ?? "没回")，先不问了")
            return true
        }
        voiceSentAt[id] = nil
        return true
    }

    /// 本机附件消息 / 按住说话那段发完了：拿回服务端那一行（oseq、状态）。
    /// 服务端没有这一行（没人声的语音老服务端不记、老服务端没有 `cc.line.get`、gone）：按本机时间落定，
    /// 不让它一直留在待发尾段钉在最底下（`CCChatStore.settleLocal`）。处理中 / 不知道 ⇒ 过一会再问一次。
    func confirm(_ id: String, attempt: Int = 0) {
        Task { @MainActor in
            let d = try? await rpc("cc.line.get", ["id": id])
            switch d?["status"] as? String {
            case "line":
                if let row = d?["line"] as? [String: Any], let l = CCServerLine.parse(row) {
                    store.apply(l)
                    if store.item(id)?.send == .pending { store.setSend(id, .sent) }
                } else {
                    store.settleLocal(id)
                }
            case "pending", "unknown":
                if attempt < 3 {
                    try? await Task.sleep(for: .seconds(3))
                    confirm(id, attempt: attempt + 1)
                } else {
                    store.settleLocal(id)
                }
            default:   // gone / 没有这个 RPC（老服务端）/ 网络错
                store.settleLocal(id)
            }
        }
    }

    // MARK: - 停止这一轮（长按「处理中」卡片，Chris 12-17 00:58）

    enum StopResult: Equatable { case stopped, idle, failed(String) }

    /// bot 那张嘴的 `cc.caps` 里有没有 `stop`（有 `cc.turn.stop`）。没有 ⇒ 不出入口（老服务端）。
    var serverSupportsStop: Bool {
        guard let raw = room.remoteParticipants[target]?.attributes[CCQuoteRules.capsAttr],
              let arr = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [Any] else { return false }
        return arr.contains { ($0 as? String) == "stop" }
    }

    /// RPC `cc.turn.stop`：只停当前前台这一轮（后台任务不动，服务端 `interrupt_worker` 的软中断）。
    func stopTurn() async -> StopResult {
        do {
            let d = try await rpc("cc.turn.stop", [:], timeout: 12)
            guard d["ok"] as? Bool == true else { return .failed(d["error"] as? String ?? "看不懂的回包") }
            return (d["stopped"] as? Bool ?? false) ? .stopped : .idle
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// 这一行下面那行小字「… · 删除」写什么；nil ＝ 不出删除入口。
    /// **只认明确的失败**（Chris 12-17 14:55）：没送达（核对判定 / 没发出去）、服务端说没听到声音 / 没识别出来。
    /// 原来「没序号又不在发送中」「超过 1 分钟没序号」也出，转写期间状态推送一到就冒出来 —— 删掉。
    /// 已取消的另有一行（已取消 · 重发 · 删除，`CCCancelledLine`）。
    func localDeleteLabel(_ it: CCChatItem) -> String? {
        CCChatItem.localDeleteLabel(it)
    }

    // MARK: - 取消排队中的消息（Chris 12-17 01:00）

    enum CancelResult: Equatable { case cancelled, running, done, unknown, failed(String) }

    var serverSupportsCancel: Bool {
        guard let raw = room.remoteParticipants[target]?.attributes[CCQuoteRules.capsAttr],
              let arr = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [Any] else { return false }
        return arr.contains { ($0 as? String) == "cancel" }
    }

    /// RPC `cc.line.cancel {id}`：还在排队 ⇒ 服务端摘掉、不交给 bot；在跑 / 已完成照实回。
    func cancelLine(_ id: String) async -> CancelResult {
        do {
            let d = try await rpc("cc.line.cancel", ["id": id])
            guard d["ok"] as? Bool == true else { return .failed(d["error"] as? String ?? "看不懂的回包") }
            switch d["status"] as? String {
            case "cancelled":
                store.setSend(id, .cancelled)
                return .cancelled
            case "running": return .running
            case "done": return .done
            default: return .unknown
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - 已取消的重发（Chris 12-17 14:55）

    var serverSupportsResubmit: Bool {
        guard let raw = room.remoteParticipants[target]?.attributes[CCQuoteRules.capsAttr],
              let arr = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [Any] else { return false }
        return arr.contains { ($0 as? String) == "resubmit" }
    }

    /// RPC `cc.line.resubmit {id}`：已取消的那条按**同一个编号**重新交给 bot（服务端存着原样的消息）。
    /// 成功返回 nil（行状态改回发送中，之后跟服务端推送走：排队中 / 已交给 bot）；不行返回给人看的一句话。
    func resubmitLine(_ id: String) async -> String? {
        do {
            let d = try await rpc("cc.line.resubmit", ["id": id])
            guard d["ok"] as? Bool == true else { return "重发失败：\(d["error"] as? String ?? "看不懂的回包")" }
            switch d["status"] as? String {
            case "resubmitted":
                store.setSend(id, .sent)
                return nil
            case "running", "queued": return "这条已经在处理了"
            case "done": return "这条已经处理完了"
            default: return "服务端重启过，这条找不到了，请重新发一遍"
            }
        } catch {
            return "重发失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 表情（我点 bot 回复）

    func toggleReaction(_ id: String, _ emoji: String) {
        guard let e = CCReactionRules.canonical(emoji) else { return }
        let before = store.item(id)?.reactions ?? []
        let (after, on) = CCReactionRules.toggled(before, e)
        store.setReactionsLocally(id: id, after)
        CCHaptics.messageMenu()
        Task { @MainActor in
            let reply = try? await room.localParticipant.performRpc(
                destinationIdentity: target, method: CCReactionRules.rpcMethod,
                payload: CCReactionRules.request(id: id, emoji: e, on: on), responseTimeout: 8)
            if let r = reply.flatMap(CCReactionRules.parseReply) {
                store.setReactionsLocally(id: id, r)
            } else {
                store.setReactionsLocally(id: id, before)
            }
        }
    }

    /// 验证用（启动参数 `-ccDumpChat YES`）：补拉完把仓库里的行写一份到 Documents/chat-dump-<房间>.json，
    /// 不靠截屏也能核「历史出来没有、每行一个 id、顺序对不对」（Mac 上截屏要录屏权限，r2 / r3 都没截到）。
    private func dumpIfAsked(_ reason: String) {
        guard UserDefaults.standard.bool(forKey: "ccDumpChat"),
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let rows: [[String: Any]] = store.ids.compactMap { id in
            guard let it = store.item(id) else { return nil }
            return ["id": id, "side": it.side.rawValue, "oseq": it.oseq ?? -1, "send": it.send.rawValue,
                    "text": String(it.text.prefix(40))]
        }
        let obj: [String: Any] = ["room": roomName, "reason": reason, "at": Date().timeIntervalSince1970,
                                  "ready": store.ready, "headSeq": store.headSeq, "count": rows.count, "rows": rows]
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
            try? d.write(to: dir.appendingPathComponent("chat-dump-\(roomName).json"))
        }
    }

    // MARK: - 持久化（新文件 chat-v2/<房间>.json，老的 chat-history 一个字节不动，R11 / R18）

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("chat-v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(roomName).json")
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let s = try? JSONDecoder().decode(CCChatStore.Snapshot.self, from: data) else { return }
        store.restore(s)
        let realigned = store.realignToServerOrder()
        if realigned > 0 {
            CCDiagLog.log("CCChatFeed", "\(roomName) 启动加载时按服务端 oseq 归位 \(realigned) 条错位气泡")
            scheduleSave()
        }
    }

    /// 至多每秒落盘一次（§0.3 第 4 条）。
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.saveNow()
        }
    }

    func saveNow() {
        saveTask = nil
        if store.ids.count > CCChatStore.keep + 50 { store.trim() }
        guard let data = try? JSONEncoder().encode(store.snapshot()) else { return }
        let url = fileURL
        DispatchQueue.global(qos: .utility).async { try? data.write(to: url, options: .atomic) }
    }
}
