import A2UICore
import BasicCatalog
import Combine
import Foundation
import LiveKit
import Observation
import OrderedJSON

/// 每个房间一份的 A2UI Surface 状态仓库（对接规范见 CloseCrab `docs/a2ui-app-handoff.md` 与 `livekit-cross-end-contract.md` §5g）：
/// - 实时入口：收文本流 `cc.ui`（正文为完整 A2UI v1.0 快照 `[deleteSurface, createSurface]`），按 `lk.segment_id` 与 `cc.trev` 去重，
///   同步写进 `CCChatFeed.store`（与普通消息共用 `oseq` 排序与持久化）；
/// - 历史入口：冷启动读盘与 `cc.history` 补拉回来的带 `ui` 字段行经 `reconcileFromHistory` 走同一套 `apply` 路径重建 Surface；
/// - 出站动作：官方 `MessageProcessor.outboundListener` 吐出的 `RendererToAgentMessage`（`.action` 与 `.error`）
///   原样编码为 `{"message": <msg>, "gesture"?}`，经 RPC `cc.ui.action` 发回 `<房间名>-speaker`。
@MainActor
@Observable
final class CCUISurfaceStore {
    enum ActionStatus: Equatable {
        case submitting
        case submitted(String)
        case failed(String)
    }

    struct ConfirmSheetItem: Identifiable, Equatable {
        let id: String      // line ID (cck-...)
        let surfaceID: String
    }

    static let streamTopic = "cc.ui"
    static let actionRPCMethod = "cc.ui.action"
    static let linePrefix = "cck-"
    static let maxCachedSurfaces = 50

    /// 每次 surface 变化、新快照到达或动作状态更新递增，触发 SwiftUI 视图刷新。
    private(set) var revision = 0
    /// 每个 surface 的动作反馈（提交中 / 失败原因 / 离线演示回执）。
    private(set) var actionStatus: [String: ActionStatus] = [:]
    /// 每个 surface 最近一次序列化出的 `cc.ui.action` RPC 请求体（便于排查）。
    private(set) var lastActionPayload: [String: String] = [:]
    /// 当前需要以 sheet 弹出的待确认卡（`kind == "confirm"` / `place == "sheet"` 且 `state == "pending"`）。
    var activeConfirmSheet: ConfirmSheetItem?

    /// 一张卡实时到达（历史补拉不算）。列表据此滚过去或提示「新图 ↓」。
    struct Arrival: Equatable {
        let line: String
        let surfaceID: String
        let isShow: Bool
        let token: Int
        let at: Date
        /// 讲课分段：卡片后面紧跟着就是讲它的那段文字（几乎同时到），这段时间里来的文字不把卡顶出屏幕。
        var isFresh: Bool { Date().timeIntervalSince(at) < 3 }
        var hint: String { isShow ? "新图" : "新卡片" }
    }

    private(set) var arrival: Arrival?
    @ObservationIgnored var onArrival: ((Arrival) -> Void)?
    /// 正在高亮的 surface（刚到达 / 从提示点过去），约 1.5 秒。
    private(set) var highlighted: String?
    @ObservationIgnored private var highlightTask: Task<Void, Never>?

    func highlight(_ surfaceID: String) {
        highlighted = surfaceID
        highlightTask?.cancel()
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.highlighted = nil
        }
    }

    @ObservationIgnored let roomName: String
    @ObservationIgnored let processor: MessageProcessor
    @ObservationIgnored weak var feed: CCChatFeed?
    @ObservationIgnored private let room: Room
    @ObservationIgnored private let target: Participant.Identity
    @ObservationIgnored private let parser = MessageParser()
    /// 每张卡（按影子行 id `cck-…`）见过的最新 `trev`。
    @ObservationIgnored private var trevByLine: [String: Int] = [:]
    /// surfaceID -> 影子行 id（`cck-…`）反查表，用于在动作回执和离线演示更新时定位行。
    @ObservationIgnored private var lineBySurface: [String: String] = [:]
    @ObservationIgnored private var kindBySurface: [String: String] = [:]
    @ObservationIgnored private var templateBySurface: [String: String] = [:]
    @ObservationIgnored private var stateBySurface: [String: String] = [:]
    @ObservationIgnored private var placeBySurface: [String: String] = [:]
    @ObservationIgnored private var insertionOrder: [String] = []
    @ObservationIgnored private var mockSurfaceIDs: Set<String> = []
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()

    private static var registry: [String: CCUISurfaceStore] = [:]

    init(room: Room, roomName: String) {
        self.room = room
        self.roomName = roomName
        self.target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
        self.processor = MessageProcessor(
            catalogs: BasicCatalog.allCatalogs,
            validationConfig: .relaxed
        )
        Self.registry[roomName] = self

        processor.surfaceGroupModel.$surfacesMap
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.revision += 1
            }
            .store(in: &cancellables)

        processor.outboundListener = { [weak self] outbound in
            Task { @MainActor [weak self] in
                self?.handleOutbound(outbound)
            }
        }

        let handler = Self.makeTextStreamHandler(roomName)
        Task {
            do {
                try await room.registerTextStreamHandler(for: Self.streamTopic, onNewStream: handler)
            } catch {
                CCDiagLog.log("CCUISurfaceStore", "\(roomName) 注册 \(Self.streamTopic) 失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 查询

    static func surfaceID(forLineID lineID: String) -> String? {
        guard lineID.hasPrefix(linePrefix) else { return nil }
        let sid = String(lineID.dropFirst(linePrefix.count))
        return sid.isEmpty ? nil : sid
    }

    func surface(for surfaceID: String) -> SurfaceViewModel? {
        processor.surfaceGroupModel.surfacesMap[surfaceID]
    }

    func isSubmitting(_ surfaceID: String) -> Bool {
        if case .submitting = actionStatus[surfaceID] { return true }
        return false
    }

    func place(for surfaceID: String) -> String {
        placeBySurface[surfaceID] ?? "inline"
    }

    func state(for surfaceID: String) -> String {
        stateBySurface[surfaceID] ?? ""
    }

    func template(for surfaceID: String) -> String {
        templateBySurface[surfaceID] ?? ""
    }

    func lineID(for surfaceID: String) -> String? {
        lineBySurface[surfaceID]
    }

    var serverSupportsA2UI: Bool {
        guard let raw = room.remoteParticipants[target]?.attributes[CCQuoteRules.capsAttr] else { return false }
        return raw.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "a2ui" }
    }

    // MARK: - 实时入口：文本流 cc.ui

    nonisolated private static func makeTextStreamHandler(_ roomName: String) -> TextStreamHandler {
        { reader, _ in
            let attrs = reader.info.attributes
            let raw: String
            do {
                raw = try await reader.readAll()
            } catch {
                return
            }
            await MainActor.run {
                CCUISurfaceStore.registry[roomName]?.ingestLiveStream(raw, attributes: attrs)
            }
        }
    }

    func ingestLiveStream(_ text: String, attributes a: [String: String]) {
        guard let line = a["lk.segment_id"], !line.isEmpty else { return }
        let trev = a["cc.trev"].flatMap(Int.init) ?? Int(Date().timeIntervalSince1970 * 1000)
        let oseq = a["cc.oseq"].flatMap(Int.init) ?? trev
        let ts = a["cc.ts"].flatMap(Double.init) ?? (Double(oseq) / 1000.0)
        let sid = a["cc.sid"] ?? ""
        let kind = a["cc.kind"] ?? ""
        let template = a["cc.template"] ?? ""
        let state = a["cc.state"] ?? ""
        let place = a["cc.place"] ?? "inline"
        let log = a["cc.log"] ?? ""
        let stageFid = a["cc.fid"] ?? ""
        let stageIdx = a["cc.stage_idx"].flatMap(Int.init)
        let stageTotal = a["cc.stage_total"].flatMap(Int.init)
        let liveStageJSON: String? = template == "show"
            ? CCLectureStageRules.stageJSONFromLive(msgsJSON: text, deck: log, fid: stageFid, idx: stageIdx, total: stageTotal)
            : nil

        // 第一次见到，或者历史补拉已经带来过、现在念到它了（同 trev 重推）；状态变化（trev 变大）不算到达
        let arrives = place != "sheet" && (trevByLine[line].map { $0 == trev } ?? true)
        defer {
            if arrives, let sid = feed?.store.item(line)?.effectiveUISid {
                let a = Arrival(line: line, surfaceID: sid, isShow: template == "show", token: (arrival?.token ?? 0) + 1, at: Date())
                arrival = a
                onArrival?(a)
            }
        }
        let ok = applySnapshot(
            line: line, oseq: oseq, trev: trev, ts: ts,
            sid: sid, kind: kind, template: template, state: state, place: place,
            log: log.isEmpty ? nil : log, uiStage: liveStageJSON,
            msgsJSON: text, isMock: false, isLivePush: true,
            upsertToChatStore: true
        )
        if template == "show", let sj = liveStageJSON,
           let meta = CCStageMeta.parse(sj), meta.kind == "table", meta.table == nil, !meta.tableCut {
            feed?.fetchLine(line)
        }
        if ok {
            CCDiagLog.log("CCUISurfaceStore", "\(roomName) 收到 cc.ui line=\(line) sid=\(sid) kind=\(kind) template=\(template) state=\(state) trev=\(trev)")
        }
    }

    // MARK: - 历史入口：冷启动恢复 & cc.history 补拉

    func reconcileFromHistory(_ items: [CCChatItem]) {
        for item in items {
            guard let sid = item.effectiveUISid else { continue }
            if item.uiTrimmed == true, surface(for: sid)?.rootNode != nil { continue }
            guard let payload = item.uiPayload, !payload.isEmpty else { continue }
            let oseq = item.oseq ?? item.key ?? Int(item.ts * 1000)
            let trev = item.trev > 0 ? item.trev : oseq
            let isMock = sid.hasPrefix("ccui_demo_") || sid.hasPrefix("demo-")
            _ = applySnapshot(
                line: item.id, oseq: oseq, trev: trev, ts: item.ts,
                sid: sid, kind: item.uiKind ?? "", template: item.uiTemplate ?? "", state: item.uiState ?? "",
                place: item.uiPlace ?? "inline",
                msgsJSON: payload, isMock: isMock, isLivePush: false,
                upsertToChatStore: false
            )
        }
    }

    // MARK: - 统一快照应用（[deleteSurface, createSurface]）

    @discardableResult
    private func applySnapshot(
        line: String, oseq: Int, trev: Int, ts: Double,
        sid: String, kind: String, template: String = "", state: String, place: String,
        log: String? = nil, uiStage: String? = nil,
        msgsJSON: String, isMock: Bool, isLivePush: Bool,
        upsertToChatStore: Bool
    ) -> Bool {
        let prevTrev = trevByLine[line]
        if let have = prevTrev, trev < have {
            return false
        }
        // 同 trev 且已有有效 Surface 时避免重复重建（但仍补写新到的 stage/log 元数据）
        if let have = prevTrev, trev == have,
           !sid.isEmpty, let existing = surface(for: sid), existing.rootNode != nil {
            if upsertToChatStore, let feed, (log != nil || uiStage != nil) {
                feed.store.apply(CCServerLine(id: line, log: log, trev: trev, uiSid: sid, uiStage: uiStage))
            }
            return false
        }

        // 投屏卡先到一份只有图的，录音合成好再来一份「图 ＋ 播放条」：在原来的 Surface 上改组件，不拆了重建，
        // 图不重新加载、动画不从头放、录音不断。
        let parsedSID = template == "show" && !sid.isEmpty && updateInPlace(sid, msgsJSON: msgsJSON)
            ? sid : ingestMessagesJSON(msgsJSON, isMock: isMock)
        let effectiveSID = !sid.isEmpty ? sid : (parsedSID ?? "")
        guard !effectiveSID.isEmpty else { return false }

        trevByLine[line] = trev
        lineBySurface[effectiveSID] = line
        if !kind.isEmpty { kindBySurface[effectiveSID] = kind }
        if !template.isEmpty { templateBySurface[effectiveSID] = template }
        if !state.isEmpty { stateBySurface[effectiveSID] = state }
        if !place.isEmpty { placeBySurface[effectiveSID] = place }

        // 新快照到达（trev 推进，包括 lesson 追问后仍为 open 的重推）或进入终态（answered / advanced / submitted / confirmed / cancelled / expired）时清掉提交态
        let trevAdvanced = prevTrev.map { trev > $0 } ?? false
        if trevAdvanced || (state != "open" && state != "pending" && !state.isEmpty) {
            actionStatus.removeValue(forKey: effectiveSID)
        }
        if state != "open" && state != "pending" && !state.isEmpty {
            if activeConfirmSheet?.id == line || activeConfirmSheet?.surfaceID == effectiveSID {
                activeConfirmSheet = nil
            }
        } else if isLivePush && (place == "sheet" || kind == "confirm") && state == "pending" {
            activeConfirmSheet = ConfirmSheetItem(id: line, surfaceID: effectiveSID)
        }

        if upsertToChatStore, let feed {
            let serverLine = CCServerLine(
                id: line,
                side: .bot,
                text: feed.store.item(line)?.text ?? "",
                log: log,
                oseq: oseq,
                trev: trev,
                ts: ts,
                uiSid: effectiveSID,
                uiKind: kind.isEmpty ? nil : kind,
                uiState: state.isEmpty ? nil : state,
                uiPlace: place.isEmpty ? nil : place,
                uiTemplate: template.isEmpty ? nil : template,
                uiPayload: msgsJSON,
                uiStage: uiStage
            )
            feed.store.apply(serverLine)
        }

        revision += 1
        return true
    }

    /// 快照固定是 `[deleteSurface, createSurface]`。这张卡已经画着、清单也没变，就把 `createSurface` 换成官方的
    /// `updateComponents`（＋ `updateDataModel`）交给渲染器。不满足 / 没改成 ⇒ false，调用方照常整张重建。
    private func updateInPlace(_ sid: String, msgsJSON: String) -> Bool {
        guard let vm = surface(for: sid), vm.rootNode != nil,
              let msgs = (try? JSONSerialization.jsonObject(with: Data(msgsJSON.utf8))) as? [[String: Any]],
              msgs.count == 2, msgs[0]["deleteSurface"] != nil,
              let create = msgs[1]["createSurface"] as? [String: Any], create["surfaceId"] as? String == sid,
              let components = create["components"] as? [[String: Any]], !components.isEmpty
        else { return false }
        let version = msgs[1]["version"] ?? "v1.0"
        var out: [[String: Any]] = [["version": version, "updateComponents": ["surfaceId": sid, "components": components]]]
        if let data = create["dataModel"] as? [String: Any], !data.isEmpty {
            out.append(["version": version, "updateDataModel": ["surfaceId": sid, "path": "/", "value": data]])
        }
        do {
            for m in out {
                let s = String(decoding: try JSONSerialization.data(withJSONObject: m), as: UTF8.self)
                processor.process(message: try parser.parse(jsonString: s))
            }
        } catch {
            CCDiagLog.log("CCUISurfaceStore", "\(roomName) 原地更新 \(sid) 失败，整张重建：\(error.localizedDescription)")
            return false
        }
        // 新快照里的组件都得在；少了就是渲染器没收下，退回整张重建
        let want = Set(components.compactMap { $0["id"] as? String })
        guard surface(for: sid) === vm, let root = vm.rootNode, want.isSubset(of: Self.nodeIDs(root)) else {
            CCDiagLog.log("CCUISurfaceStore", "\(roomName) 原地更新 \(sid) 没生效，整张重建")
            return false
        }
        return true
    }

    private static func nodeIDs(_ n: Node) -> Set<String> {
        n.allChildNodes.reduce(into: [n.id]) { $0.formUnion(nodeIDs($1)) }
    }

    @discardableResult
    private func ingestMessagesJSON(_ raw: String, isMock: Bool) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }

        var messageStrings: [String] = []
        if trimmed.hasPrefix("[") {
            if let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] {
                for item in array {
                    if let itemData = try? JSONSerialization.data(withJSONObject: item),
                       let s = String(data: itemData, encoding: .utf8) {
                        messageStrings.append(s)
                    }
                }
            }
        } else {
            messageStrings.append(trimmed)
        }

        var lastSID: String?
        for s in messageStrings {
            do {
                let message = try parser.parse(jsonString: s)
                processor.process(message: message)
                if let sid = message.surfaceID, !sid.isEmpty {
                    lastSID = sid
                    recordSurface(sid, isMock: isMock)
                }
            } catch {
                CCDiagLog.log("CCUISurfaceStore", "\(roomName) 解析 A2UI 消息失败：\(error.localizedDescription)")
            }
        }
        return lastSID
    }

    // MARK: - 出站消息：RPC cc.ui.action

    private func handleOutbound(_ outbound: RendererToAgentMessage) {
        switch outbound {
        case .action(let action):
            dispatchAction(outbound, action: action, gesture: nil)
        case .error(let err):
            CCDiagLog.log("CCUISurfaceStore", "\(roomName) A2UI 渲染错误：\(err)")
            reportErrorToServer(outbound)
        case .callAgentFunction, .rendererFunctionResponse:
            break
        }
    }

    private func reportErrorToServer(_ outbound: RendererToAgentMessage) {
        guard room.remoteParticipants[target] != nil, serverSupportsA2UI,
              let payload = encodeOutboundRPCPayload(outbound, gesture: nil) else { return }
        let r = room
        let dest = target
        Task {
            _ = try? await r.localParticipant.performRpc(
                destinationIdentity: dest,
                method: Self.actionRPCMethod,
                payload: payload,
                responseTimeout: 8
            )
        }
    }

    func dispatchAction(_ outbound: RendererToAgentMessage, action: RendererAction, gesture: String?) {
        let sid = action.surfaceID
        if isSubmitting(sid) { return }

        guard let rpcPayload = encodeOutboundRPCPayload(outbound, gesture: gesture) else {
            actionStatus[sid] = .failed("没成功：动作编码失败")
            revision += 1
            return
        }
        lastActionPayload[sid] = rpcPayload
        CCDiagLog.log("CCUISurfaceStore", "\(roomName) cc.ui.action sid=\(sid) name=\(action.name) payload=\(rpcPayload)")

        let isMock = mockSurfaceIDs.contains(sid)
        let speakerPresent = room.remoteParticipants[target] != nil

        // 本机演示卡：不发往真实服务端（避免未知 surfaceId 报错），就地模拟服务端把同一行替换为只读快照
        if isMock {
            handleMockAction(action)
            return
        }

        guard speakerPresent else {
            actionStatus[sid] = .failed("没成功：未连接到 bot，稍后再试")
            revision += 1
            return
        }

        actionStatus[sid] = .submitting
        revision += 1

        let r = room
        let dest = target
        Task { @MainActor [weak self] in
            do {
                let raw = try await r.localParticipant.performRpc(
                    destinationIdentity: dest,
                    method: Self.actionRPCMethod,
                    payload: rpcPayload,
                    responseTimeout: 10
                )
                guard let self else { return }
                let resp = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
                if resp["ok"] as? Bool == true {
                    if resp["result"] as? String == "ignored" {
                        let reason = resp["reason"] as? String ?? "ignored"
                        CCDiagLog.log("CCUISurfaceStore", "\(roomName) cc.ui.action 幂等忽略 sid=\(sid) reason=\(reason)")
                    }
                    self.actionStatus.removeValue(forKey: sid)
                    if self.activeConfirmSheet?.surfaceID == sid {
                        self.activeConfirmSheet = nil
                    }
                } else {
                    let detail = (resp["detail"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? (resp["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? "服务端拒绝"
                    self.actionStatus[sid] = .failed("没成功：\(detail)")
                }
            } catch {
                guard let self else { return }
                self.actionStatus[sid] = .failed("没成功：\(error.localizedDescription)")
            }
            self?.revision += 1
        }
    }

    private func handleMockAction(_ action: RendererAction) {
        let sid = action.surfaceID
        if sid == CCUIMockCards.multiSurfaceID, action.name == "ask_submit",
           let line = lineBySurface[sid], let feed {
            let now = Date().timeIntervalSince1970
            let nextTrev = max((trevByLine[line] ?? 0) + 1, Int(now * 1000))
            let oseq = feed.store.item(line)?.oseq ?? nextTrev
            _ = applySnapshot(
                line: line, oseq: oseq, trev: nextTrev, ts: feed.store.item(line)?.ts ?? now,
                sid: sid, kind: "ask_form", state: "answered", place: "inline",
                msgsJSON: CCUIMockCards.multiAnsweredJSON, isMock: true, isLivePush: true,
                upsertToChatStore: true
            )
            return
        }
        if activeConfirmSheet?.surfaceID == sid {
            activeConfirmSheet = nil
        }
        actionStatus[sid] = .submitted("本地演示已触发（\(action.name)）")
        revision += 1
    }

    /// 精确按契约 §4 打包：`{"message": <RendererToAgentMessage 原样编码>, "gesture"?: ...}`
    private func encodeOutboundRPCPayload(_ outbound: RendererToAgentMessage, gesture: String?) -> String? {
        let encoder = JSONEncoder()
        guard let msgData = try? encoder.encode(outbound),
              let msgObj = try? JSONSerialization.jsonObject(with: msgData) else {
            return nil
        }
        var envelope: [String: Any] = ["message": msgObj]
        if let gesture, !gesture.isEmpty {
            envelope["gesture"] = gesture
        }
        guard let data = try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]),
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        return raw
    }

    // MARK: - 缓存与本机演示卡

    private func recordSurface(_ sid: String, isMock: Bool) {
        if isMock { mockSurfaceIDs.insert(sid) }
        insertionOrder.removeAll { $0 == sid }
        insertionOrder.append(sid)
        while insertionOrder.count > Self.maxCachedSurfaces {
            let evicted = insertionOrder.removeFirst()
            if !mockSurfaceIDs.contains(evicted) {
                lineBySurface.removeValue(forKey: evicted)
                kindBySurface.removeValue(forKey: evicted)
                templateBySurface.removeValue(forKey: evicted)
                stateBySurface.removeValue(forKey: evicted)
                placeBySurface.removeValue(forKey: evicted)
                actionStatus.removeValue(forKey: evicted)
            }
        }
    }

    func hasDemoCards(in feed: CCChatFeed) -> Bool {
        CCUIMockCards.entries.contains { feed.store.item($0.lineID) != nil }
    }

    /// 把 §8 的服务端真实格式演示卡写入同一个 `CCChatStore`（带 `oseq`/`trev` 与持久化 `uiPayload`）。
    func loadDemoCards(into feed: CCChatFeed) {
        let base = Date().timeIntervalSince1970
        for (idx, entry) in CCUIMockCards.entries.enumerated() {
            let now = base + Double(idx) * 0.002
            feed.store.appendLocalCard(
                id: entry.lineID,
                uiSid: entry.surfaceID,
                kind: entry.kind,
                state: entry.state,
                place: entry.place,
                text: entry.fallbackText,
                uiPayload: entry.payload,
                now: now
            )
            let it = feed.store.item(entry.lineID)
            let oseq = it?.oseq ?? Int(now * 1000)
            let trev = it?.trev ?? oseq
            _ = applySnapshot(
                line: entry.lineID, oseq: oseq, trev: trev, ts: it?.ts ?? now,
                sid: entry.surfaceID, kind: entry.kind, state: entry.state, place: entry.place,
                msgsJSON: entry.payload, isMock: true, isLivePush: false,
                upsertToChatStore: false
            )
        }
        revision += 1
    }

    func clearDemoCards(from feed: CCChatFeed) {
        for entry in CCUIMockCards.entries {
            let sid = entry.surfaceID
            feed.store.removeLocalTransient(entry.lineID)
            trevByLine.removeValue(forKey: entry.lineID)
            lineBySurface.removeValue(forKey: sid)
            let del = """
            {"version":"1.0","deleteSurface":{"surfaceId":"\(sid)"}}
            """
            _ = ingestMessagesJSON(del, isMock: false)
            mockSurfaceIDs.remove(sid)
            actionStatus.removeValue(forKey: sid)
            lastActionPayload.removeValue(forKey: sid)
            if activeConfirmSheet?.id == entry.lineID { activeConfirmSheet = nil }
        }
        revision += 1
    }
}
