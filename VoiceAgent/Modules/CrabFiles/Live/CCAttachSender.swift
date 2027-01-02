import Foundation
import LiveKit
import Observation

/// 附件的**发**（附件第一期，2026-12-14）：托盘、上传、ack、`cc.post`、失败重试。**一个槽位一份**
/// （挂在 `CCRoomSlot.attach`）：发给谁由房间名决定，同 `CCVoiceNote`。
///
/// ## 流程（设计 §2.1 / §4.2）
///
/// 1. 选进托盘（相册 / 拍照 / 文件 / 粘贴 / 拖拽）→ 后台压图（`CCAttachImage`）→ 生成缩略图 →
///    **托盘一出现就开始上传**：`sendFile` 到 `cc.file.up`，流 id ＝ att id，只发给 `<房间>-speaker`。
/// 2. 服务端存好回 `cc.file.ack`（数据包）。等不到 ack 不算失败 —— `cc.post` 才是最终裁判。
/// 3. 点发送：托盘清空，聊天里立刻画出自己的气泡（记一行 `cca-<cid>` 进 `CCChatHistory`，带 atts），
///    状态「发送中」；等这几个上传都结束 → RPC `cc.post {cid, text?, atts}`（40 秒超时）。
///    回 `missing` 就把缺的重传一次再发；回 ok 变「已发出」、响「咻」（`CCSendFeedback`）；失败出红色感叹号，点了重试。
///
/// 进度：Swift SDK 2.17 的 `sendFile` 没有进度回调（2.20 才有），只显示「发送中」不显示百分比（拍板第 11 条）。
/// 托盘里删掉一个正在传的：传完就让服务端那份自然过期（设计 §4.2，不需要删除协议）。
///
/// ## 本机发的那条怎么不画两遍
///
/// 本机这行的段 id 就是服务端将来写进影子 / 推给其他设备的 `cca-<cid>`（`CCAttachRules.lineID`）。
/// 同 id 在 `CCChatHistory` 里按 id 合并，补拉回来的那份也会被 `CCChatSyncRules.lines(ownCIDs:)` 跳过。
@MainActor
@Observable
final class CCAttachSender {
    typealias UploadState = CCAttachRules.UploadState
    typealias SendState = CCAttachRules.SendState

    struct TrayItem: Identifiable, Equatable {
        let id: String
        var name: String
        var image: Bool
        var mime: String = ""
        var size: Int = 0
        var w: Int?
        var h: Int?
        var fileURL: URL?
        var state: UploadState = .preparing

        var meta: CCAttachMeta {
            CCAttachMeta(id: id, kind: image ? "image" : "file", name: name, mime: mime, size: size, w: w, h: h)
        }
    }

    /// 发出去的一条（为了重试要记住发了什么）。存盘：Application Support/CCOutbox/<房间>.json。
    struct Message: Codable, Equatable, Identifiable {
        let cid: String
        let date: Date
        var text: String
        var atts: [CCAttachMeta]
        var state: SendState
        var error: String?
        /// 带的引用（App 引用第一期，2026-12-15）。重发时照样带着。老发件箱没有这个键 ⇒ nil。
        var quote: CCQuoteRef? = nil
        var id: String { cid }
    }

    /// 输入框上方的托盘。
    private(set) var tray: [TrayItem] = []
    /// cid → 那一条的发送状态。
    private(set) var messages: [String: Message] = [:]
    /// 托盘上方那行提示（超限、读不出来）。几秒后自己消失。
    private(set) var notice: String?
    /// 文件 / 图片正拖在输入框上（输入框是 AppKit / UIKit 的文本框，自己接拖放，外面 SwiftUI 的 `.onDrop` 收不到）。
    /// 聊天区那层「松开添加」看它和自己的 `isTargeted` 两样（`CCAttachDropTarget`）。
    var dropHover = false
    /// 本机记了新的一行（发出去的那条）就加一 —— `ChatView` 读它重画（`CCChatHistory` 不可观察）。
    private(set) var revision = 0

    var canSend: Bool { CCAttachRules.canSend(states: tray.map(\.state)) }
    var ownCIDs: Set<String> { Set(messages.keys) }

    @ObservationIgnored private let session: Session
    @ObservationIgnored let roomName: String
    @ObservationIgnored private var uploads: [String: Task<String?, Never>] = [:]
    @ObservationIgnored private var acks: [String: CCAttachRules.Ack] = [:]
    @ObservationIgnored private var ackWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var delegate: PacketDelegate?
    @ObservationIgnored private var nameCounter = 0
    /// 新聊天页（`CCChatFeed`）：本机发出一条时同步记进仓库（行 id、兜底字、附件、引用）；发完 / 失败时通知。
    @ObservationIgnored var onLocalSend: ((String, String, [CCAttachMeta], CCQuoteRef?) -> Void)?
    @ObservationIgnored var onFinished: ((String, Bool, String?) -> Void)?

    init(session: Session, roomName: String) {
        self.session = session
        self.roomName = roomName
        loadOutbox()
        let room = roomName
        let d = PacketDelegate { [weak self] topic, data in
            if topic == CCAttachRules.ackTopic, let ack = CCAttachRules.parseAck(data) {
                Task { @MainActor in self?.receivedAck(ack) }
            } else if topic == CCAttachRules.lineAttsTopic, let la = CCAttachRules.parseLineAtts(data) {
                Task { @MainActor in CCFileStore.shared.noteLineAtts(room: room, lineID: la.id, atts: la.atts) }
            } else if topic == CCQuoteRules.lineTopic, let lq = CCQuoteRules.parseLine(data) {
                // 另一台设备发的带引用的一行（App 引用第一期）：紧挨在那行 lk.transcription 之前到，同 cc.line.atts
                Task { @MainActor in CCQuoteBook.shared.note(room: room, lineID: lq.id, quote: lq.quote) }
            } else if topic == CCReactionRules.lineTopic, let lr = CCReactionRules.parseLine(data) {
                if lr.byBot {
                    // bot 给「我」的一行点了表情（第二期 `<react/>`）：记进小本子，「我」的气泡下面画出来
                    Task { @MainActor in
                        CCBotReactionBook.shared.note(room: room, id: lr.id, hint: lr.hint, reactions: lr.reactions)
                    }
                } else {
                    // bot 回复上的表情变了（任何一台设备点的，整份状态，表情回应第一期）
                    Task { @MainActor in self?.applyReactions(id: lr.id, lr.reactions) }
                }
            }
        }
        delegate = d
        session.room.add(delegate: d)
    }

    private final class PacketDelegate: NSObject, RoomDelegate, @unchecked Sendable {
        private let onData: @Sendable (String, Data) -> Void
        init(onData: @escaping @Sendable (String, Data) -> Void) {
            self.onData = onData
            super.init()
        }

        nonisolated func room(_ room: Room, participant: RemoteParticipant?,
                              didReceiveData data: Data, forTopic topic: String,
                              encryptionType: EncryptionType) {
            guard topic == CCAttachRules.ackTopic || topic == CCAttachRules.lineAttsTopic
                || topic == CCQuoteRules.lineTopic || topic == CCReactionRules.lineTopic else { return }
            onData(topic, data)
        }
    }

    // MARK: - 进托盘

    /// 一批图片字节（相册 / 拍照 / 粘贴）。`prefix` 用来起名字（`IMG` / `Camera` / `Pasted`）。
    func addImages(_ datas: [Data], prefix: String = "IMG") {
        let take = admit(datas.count)
        for data in datas.prefix(take) {
            nameCounter += 1
            let name = CCAttachRules.generatedName(prefix: prefix, date: Date(), index: nameCounter)
            let item = TrayItem(id: Self.newID(), name: name, image: true)
            tray.append(item)
            prepare(item.id, .image(data, name: name))
        }
    }

    /// 一批本地文件（选文件 / 拖进来 / Finder 里拷的）。安全作用域在这里开关。
    func addFiles(_ urls: [URL]) {
        let take = admit(urls.count)
        for url in urls.prefix(take) {
            let item = TrayItem(id: Self.newID(), name: url.lastPathComponent,
                                image: CCAttachRules.route(fileName: url.lastPathComponent) != .file)
            tray.append(item)
            prepare(item.id, .file(url))
        }
    }

    func remove(_ id: String) {
        tray.removeAll { $0.id == id }
        // 正在传的让它传完（拿不到中途取消的句柄，2.17），服务端那份自然过期；本地发件箱的文件删掉。
        if uploads[id] == nil { try? FileManager.default.removeItem(at: outboxDir(id)) }
    }

    /// 一行的表情改成这份（数据包 / RPC 回包 / 本机先改），聊天页靠 `revision` 重画。
    func applyReactions(id: String, _ reactions: [String]) {
        if CCChatHistory.shared.setReactions(room: roomName, id: id, reactions) { revision += 1 }
    }

    func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    private func admit(_ n: Int) -> Int {
        let a = CCAttachRules.admitCount(existing: tray.count, incoming: n)
        if a.dropped > 0 { showNotice(CCAttachRules.message(.tooMany(dropped: a.dropped))) }
        return a.take
    }

    /// 后台要干的活。用值描述、不用闭包：在 MainActor 方法里写的闭包会被推断成 MainActor 隔离，
    /// 拿到后台线程去调有隔离断言崩溃的风险（同 `CCReplyAudioStore.makeHandler` 那条 ⚠️）。
    nonisolated private enum Job: Sendable {
        case image(Data, name: String)
        case file(URL)
    }

    nonisolated private static func run(_ job: Job, into dir: URL) throws -> CCAttachImage.Prepared {
        switch job {
        case let .image(data, name):
            return try CCAttachImage.prepareImage(data: data, name: name, into: dir)
        case let .file(url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try CCAttachImage.prepareFile(at: url, into: dir)
        }
    }

    /// 后台压图 / 拷文件，好了以后生成缩略图、开始上传。
    private func prepare(_ id: String, _ job: Job) {
        let dir = outboxDir(id)
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<CCAttachImage.Prepared, Error>
            do { result = .success(try Self.run(job, into: dir)) } catch { result = .failure(error) }
            var thumb: Data?
            if case let .success(p) = result, p.image { thumb = CCAttachImage.thumbnail(of: p.url) }
            let t = thumb
            await self?.prepared(id, result, thumb: t)
        }
    }

    private func prepared(_ id: String, _ result: Result<CCAttachImage.Prepared, Error>, thumb: Data?) {
        guard let i = tray.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: outboxDir(id))    // 压的时候已经被删了
            return
        }
        switch result {
        case let .failure(e):
            showNotice((e as? LocalizedError)?.errorDescription ?? CCAttachRules.message(.unreadable(name: tray[i].name)))
            tray.remove(at: i)
            try? FileManager.default.removeItem(at: outboxDir(id))
        case let .success(p):
            tray[i].name = p.name
            tray[i].image = p.image
            tray[i].mime = p.mime
            tray[i].size = p.size
            tray[i].w = p.w
            tray[i].h = p.h
            tray[i].fileURL = p.url
            if let thumb { CCFileStore.shared.adopt(room: roomName, id: id, thumb: thumb, original: nil, move: false) }
            startUpload(tray[i])
        }
    }

    // MARK: - 上传

    private func startUpload(_ item: TrayItem) {
        guard let url = item.fileURL else { return }
        setTrayState(item.id, .uploading)
        let meta = item.meta
        let task = Task { [weak self] () -> String? in
            guard let self else { return "已取消" }
            return await self.upload(url, meta: meta)
        }
        uploads[item.id] = task
        Task { [weak self] in
            let why = await task.value
            self?.setTrayState(item.id, why.map { .failed($0) } ?? .uploaded)
        }
    }

    private func setTrayState(_ id: String, _ s: UploadState) {
        guard let i = tray.firstIndex(where: { $0.id == id }) else { return }
        tray[i].state = s
    }

    /// 发一个附件：等房间连上 ＋ bot 在 → `sendFile`（套超时）→ 等 ack。成功 nil，失败原因。
    private func upload(_ url: URL, meta: CCAttachMeta) async -> String? {
        let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
        let deadline = Date().addingTimeInterval(CCVoiceNoteRules.connectWait)
        while !(session.room.connectionState == .connected && session.room.remoteParticipants[target] != nil) {
            if Date() > deadline {
                return session.room.connectionState == .connected ? "\(roomName) 不在房间里" : "\(roomName) 没连上"
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        acks[meta.id] = nil
        let options = StreamByteOptions(
            topic: CCAttachRules.upTopic,
            attributes: CCAttachRules.upAttributes(image: meta.isImage, w: meta.w, h: meta.h),
            destinationIdentities: [target],
            id: meta.id,
            mimeType: meta.mime.isEmpty ? nil : meta.mime,
            name: meta.name
        )
        do {
            try await withTimeout(CCAttachRules.uploadTimeout(bytes: meta.size)) { [session] in
                _ = try await session.room.localParticipant.sendFile(url, options: options)
            }
        } catch {
            // 落盘只记 id / 大小 / 类型，不记文件名（隐私）
            print("[CCAttachSender] \(roomName) 上传 \(meta.name) 失败：\(error.localizedDescription)")
            CCDiagLog.shared.write("CCAttachSender", "\(roomName) 上传 id=\(meta.id) \(meta.size)B \(meta.mime) 失败：\(CCDiagLog.describe(error))"
                + " \(CCDiagLog.roomState(session.room, bot: target.stringValue))")
            return error.localizedDescription
        }
        // 等 ack：服务端写完盘才回。等不到不算失败（老服务端 / 包丢了），交给 cc.post 裁判。
        if acks[meta.id] == nil { await waitAck(meta.id, seconds: CCAttachRules.ackWait) }
        if let ack = acks[meta.id], let why = CCAttachRules.ackFailure(ack.status) { return why }
        return nil
    }

    private func receivedAck(_ ack: CCAttachRules.Ack) {
        acks[ack.id] = ack
        for c in ackWaiters.removeValue(forKey: ack.id) ?? [] { c.resume() }
    }

    private func waitAck(_ id: String, seconds: TimeInterval) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            ackWaiters[id, default: []].append(c)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let self else { return }
                for w in self.ackWaiters.removeValue(forKey: id) ?? [] { w.resume() }
            }
        }
    }

    // MARK: - 发送

    /// 点发送：托盘整组 ＋ 说明作为一条发出去。托盘空 / 还在压缩 / 说明太长 → false（不清托盘）。
    ///
    /// `quote`（App 引用第一期，2026-12-15）：带引用的消息也走这里 —— 托盘空着也能发（只要有字），
    /// `cc.post` 多一个 `quote` 字段（R7）。调用方（`CCRoomSlot.sendQuoted`）已经看过服务端支不支持。
    @discardableResult
    func send(text: String, quote: CCQuoteRef? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let quotedTextOnly = quote != nil && tray.isEmpty && !trimmed.isEmpty
        guard canSend || quotedTextOnly else { return false }
        if let why = CCAttachRules.captionError(trimmed) {
            showNotice(why)
            return false
        }
        let items = tray
        tray = []
        let cid = Self.newID()
        let atts = items.map(\.meta)
        let msg = Message(cid: cid, date: Date(), text: trimmed,
                          atts: atts, state: .sending, error: nil, quote: quote)
        messages[cid] = msg
        saveOutbox()
        // 聊天里立刻出现自己的气泡（段 id 跟服务端那份一样，见类注释）。只有字（带引用）的就是一条普通的字。
        CCChatHistory.shared.record(room: roomName, [CCChatHistory.Line(
            id: CCAttachRules.lineID(cid: cid), date: msg.date, agent: false,
            text: atts.isEmpty ? msg.text : CCAttachRules.fallbackText(atts: atts, text: msg.text),
            atts: atts.isEmpty ? nil : atts, quote: quote)])
        revision += 1
        onLocalSend?(CCAttachRules.lineID(cid: cid),
                     atts.isEmpty ? msg.text : CCAttachRules.fallbackText(atts: atts, text: msg.text), atts, quote)
        CCSendFeedback.fire(.typed, .tapped)
        Task { await deliver(cid, source: .typed) }
        return true
    }

    /// 按住说话松手：托盘整组随语音那段走（`CCVoiceBundleRules`，Chris 12-21 13:08）。托盘清空、返回那几个的元数据；
    /// 托盘空 / 还有在压缩的 ⇒ nil（不动托盘）。不走 `cc.post`：服务端从 `cc.voice` 的 `cc.atts` 认出它们、等到齐。
    /// 这里只在后台把每个附件**确保传上去**（在传的等、失败过的重传），传完原件挪进缓存（同 `cc.post` 发出去以后）。
    func takeForVoice() -> [CCAttachMeta]? {
        guard canSend else { return nil }
        let items = tray
        tray = []
        let metas = items.map(\.meta)
        Task { await settleForVoice(metas) }
        return metas
    }

    private func settleForVoice(_ metas: [CCAttachMeta]) async {
        for m in metas {
            if let w = await ensureUploaded(m) {
                // 服务端等不到会照发语音、在聊天里说明缺了几个；这边也提示一行
                print("[CCAttachSender] \(roomName) 随语音的附件 \(m.name) 没传上去：\(w)")
                CCDiagLog.shared.write("CCAttachSender", "\(roomName) 随语音的附件 id=\(m.id) 没传上去：\(w)")
                showNotice("「\(m.name)」没传上去：\(w)")
                continue
            }
            uploads[m.id] = nil
            if let f = CCFileStore.firstFile(in: outboxDir(m.id)) {
                CCFileStore.shared.adopt(room: roomName, id: m.id, thumb: nil, original: f, move: true)
            }
            try? FileManager.default.removeItem(at: outboxDir(m.id))
        }
    }

    /// 气泡旁红色感叹号：整条重发（同一个 cid，服务端按 cid 去重 ⇒ 幂等）。
    func retry(_ cid: String) {
        guard var msg = messages[cid], msg.state == .failed else { return }
        msg.state = .sending
        msg.error = nil
        messages[cid] = msg
        Task { await deliver(cid, source: .resend) }
    }

    func state(cid: String) -> Message? { messages[cid] }

    /// 还在发件箱里的原件（没发完 / 发失败的那几个；发出去以后挪进 `CCFileStore` 的缓存）。
    func localFile(_ id: String) -> URL? {
        guard CCAttachMeta.validID(id) else { return nil }
        return CCFileStore.firstFile(in: outboxDir(id))
    }

    private func deliver(_ cid: String, source: CCSendFeedbackRules.Source) async {
        guard let msg = messages[cid] else { return }
        // ① 每个附件都要传完：已经在传 / 传完的沿用，没有的（重试、App 重启后）重新传。
        var why: String?
        for m in msg.atts {
            if let w = await ensureUploaded(m) { why = why ?? "「\(m.name)」\(w)" }
        }
        if let why { return finish(cid, .failed(why), source: source) }
        // ② cc.post；服务端说缺哪几个就重传它们，再发一次。
        var attempt = 0
        while true {
            let outcome = await post(msg, attempt: attempt)
            switch outcome {
            case .sent: return finish(cid, outcome, source: source)
            case .failed: return finish(cid, outcome, source: source)
            case let .reupload(ids):
                attempt += 1            // 只重传一次：第二次再 missing，`outcome(attempt: 1)` 直接给 failed
                for id in ids {
                    uploads[id] = nil
                    if let m = msg.atts.first(where: { $0.id == id }), let w = await ensureUploaded(m) {
                        return finish(cid, .failed("「\(m.name)」\(w)"), source: source)
                    }
                }
            }
        }
    }

    /// 这个附件传上去没有：在传就等，传过且成功就算，失败过 / 没传过就（重新）传。
    private func ensureUploaded(_ m: CCAttachMeta) async -> String? {
        if let t = uploads[m.id] {
            if await t.value == nil { return nil }      // 早先那次传成功了
            uploads[m.id] = nil                         // 早先那次失败了：重传
        }
        guard let url = CCFileStore.firstFile(in: outboxDir(m.id)) ?? CCFileStore.shared.fullURL(room: roomName, id: m.id) else {
            return "本地文件已经没了"
        }
        let t = Task { [weak self] () -> String? in
            guard let self else { return "已取消" }
            return await self.upload(url, meta: m)
        }
        uploads[m.id] = t
        let w = await t.value
        if w != nil { uploads[m.id] = nil }
        return w
    }

    private func post(_ msg: Message, attempt: Int) async -> CCAttachRules.PostOutcome {
        let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
        do {
            let raw = try await session.room.localParticipant.performRpc(
                destinationIdentity: target,
                method: CCAttachRules.postRPC,
                payload: CCAttachRules.postRequest(cid: msg.cid, text: msg.text, atts: msg.atts.map(\.id),
                                                   quote: msg.quote.map { CCQuoteRules.payload($0) }),
                responseTimeout: CCAttachRules.postTimeout
            )
            return CCAttachRules.outcome(CCAttachRules.parsePost(raw), attempt: attempt)
        } catch let e as RpcError {
            return .failed(CCAttachRules.rpcFailure(code: e.code, message: e.message))
        } catch {
            return .failed(CCAttachRules.rpcFailure(code: nil, message: error.localizedDescription))
        }
    }

    private func finish(_ cid: String, _ outcome: CCAttachRules.PostOutcome, source: CCSendFeedbackRules.Source) {
        guard var msg = messages[cid] else { return }
        switch outcome {
        case .sent:
            msg.state = .sent
            msg.error = nil
            // 发出去了：原件挪进缓存（之后 LRU 管），发件箱清掉。
            for m in msg.atts {
                uploads[m.id] = nil
                if let f = CCFileStore.firstFile(in: outboxDir(m.id)) {
                    CCFileStore.shared.adopt(room: roomName, id: m.id, thumb: nil, original: f, move: true)
                }
                try? FileManager.default.removeItem(at: outboxDir(m.id))
            }
            CCSendFeedback.fire(source, .sent)            // 「咻」
        case let .failed(why):
            msg.state = .failed
            msg.error = why
            CCDiagLog.log("CCAttachSender", "\(roomName) 发送失败：\(why)")
            CCSendFeedback.fire(source, .failed)
        case .reupload:
            return
        }
        messages[cid] = msg
        saveOutbox()
        onFinished?(CCAttachRules.lineID(cid: cid), msg.state == .sent, msg.error)
    }

    // MARK: - 超时

    private struct SendTimeout: LocalizedError {
        var errorDescription: String? { "发送超时" }
    }

    @MainActor private final class Once {
        private var done = false
        func take() -> Bool { if done { return false }; done = true; return true }
    }

    /// 谁先到算谁（同 `CCVoiceNote.withSendTimeout`）：SDK 的 sendFile 断网时可能一直挂着。
    private func withTimeout(_ seconds: TimeInterval, _ op: @escaping @MainActor () async throws -> Void) async throws {
        let once = Once()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            Task { @MainActor in
                do {
                    try await op()
                    if once.take() { cont.resume() }
                } catch {
                    if once.take() { cont.resume(throwing: error) }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if once.take() { cont.resume(throwing: SendTimeout()) }
            }
        }
    }

    // MARK: - 存盘

    static func newID() -> String { UUID().uuidString.lowercased() }

    private static var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    private func outboxDir(_ id: String) -> URL {
        Self.base.appendingPathComponent("CCOutbox/\(roomName)/\(id)", isDirectory: true)
    }

    private var outboxFile: URL {
        let d = Self.base.appendingPathComponent("CCOutbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("\(roomName).json")
    }

    /// 只留最近 200 条的状态（更老的已经发完，只剩「本机发过」这个事实，用不上了）。
    private func saveOutbox() {
        var list = messages.values.sorted { $0.date < $1.date }
        if list.count > 200 {
            for m in list.prefix(list.count - 200) { messages[m.cid] = nil }
            list = Array(list.suffix(200))
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(list) else { return }
        let dest = outboxFile
        Self.io.async { try? data.write(to: dest, options: .atomic) }
    }

    private static let io = DispatchQueue(label: "cc.attach-outbox.io", qos: .utility)

    /// App 被杀时还在「发送中」的，回来一律算失败（那个发送任务已经不在了），点了能重发。
    private func loadOutbox() {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: outboxFile),
              let list = try? dec.decode([Message].self, from: data) else { return }
        for var m in list {
            if m.state == .sending {
                m.state = .failed
                m.error = "App 重启，没发完"
            }
            messages[m.cid] = m
        }
    }
}

/// 输入框里那段字的读 / 清口子（字是界面的 `@State`，槽位拿不到）。界面出现时挂上、消失时摘掉。
struct CCDraftBridge {
    let get: () -> String
    let clear: () -> Void
}

// MARK: - 槽位上的「按住说话带上输入框」（12-21）

extension CCRoomSlot {
    /// bot 那张嘴的 `cc.caps` 里有没有 `voiceatts`。没有 ⇒ 老服务端不认 `cc.atts`，语音单独发、托盘留着。每次现读。
    var serverSupportsVoiceAtts: Bool {
        let id = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: name))
        return CCVoiceBundleRules.supports(capsRaw: session.room.remoteParticipants[id]?.attributes[CCQuoteRules.capsAttr])
    }

    /// 松手发语音时调（`CCVoiceNote.bundleSource`）：托盘有附件且服务端认 ⇒ 托盘整组拿走、输入框的字一起带走并清空，
    /// 返回要随语音带的那几样；否则 nil，跟原来一样（托盘和字都留在输入框里）。
    func takeVoiceBundle() -> CCVoiceBundleRules.Bundle? {
        let text = draft?.get() ?? ""
        switch CCVoiceBundleRules.decide(trayStates: attach.tray.map(\.state), text: text,
                                         serverSupports: serverSupportsVoiceAtts) {
        case .none:
            return nil
        case .oldServer:
            CCDiagLog.log("CCVoiceBundle", "\(name) 服务端还不认 voiceatts，语音单独发、附件留在输入框")
            return nil
        case .notReady:
            attach.showNotice("附件还在处理，这段语音先单独发了")
            return nil
        case let .bundle(includeText):
            guard let atts = attach.takeForVoice() else { return nil }
            if includeText { draft?.clear() }
            return CCVoiceBundleRules.Bundle(atts: atts, text: includeText ? CCVoiceBundleRules.trimmed(text) : "")
        }
    }
}
