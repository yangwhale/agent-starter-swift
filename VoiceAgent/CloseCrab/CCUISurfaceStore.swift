import A2UICore
import BasicCatalog
import Combine
import Foundation
import LiveKit
import Observation
import OrderedJSON

/// 每个房间一份的 A2UI Surface 状态仓库（方案见 CloseCrab `docs/a2ui-proposal.md` §4.3 / §4.4）：
/// - 收 `cc.ui` 文本流（JSON 数组或单条 A2UI v1.0 消息），按 `cc.sid` / `cc.seq` 去重与补拉；
/// - 接官方 `MessageProcessor` 的 `outboundListener`，把用户操作经 `cc.ui.action` RPC 发回 `<房间名>-speaker`；
/// - 补拉走 `cc.ui.sync` RPC；在本地参与者上写 `cc.ui.caps` 属性告知支持的清单。
@MainActor
@Observable
final class CCUISurfaceStore {
    enum ActionStatus: Equatable {
        case submitting
        case submitted(String)
        case failed(String)
    }

    static let streamTopic = "cc.ui"
    static let actionRPCMethod = "cc.ui.action"
    static let syncRPCMethod = "cc.ui.sync"
    static let capsAttributeKey = "cc.ui.caps"
    static let linePrefix = "cck-"
    static let maxCachedSurfaces = 50

    /// 每次 surface 变化、新消息到达或动作状态更新递增，触发 SwiftUI 视图刷新。
    private(set) var revision = 0
    /// 本机演示用的 surface ID 列表（不落盘进聊天记录，仅内存展示）。
    private(set) var demoSurfaceIDs: [String] = []
    /// 每个 surface 的最近动作反馈（提交中 / 已提交 / 失败）。
    private(set) var actionStatus: [String: ActionStatus] = [:]
    /// 每个 surface 最近一次序列化出的 `cc.ui.action` RPC 请求体（便于诊断与验证）。
    private(set) var lastActionPayload: [String: String] = [:]

    @ObservationIgnored let roomName: String
    @ObservationIgnored let processor: MessageProcessor
    @ObservationIgnored private let room: Room
    @ObservationIgnored private let target: Participant.Identity
    @ObservationIgnored private let parser = MessageParser()
    @ObservationIgnored private var seqBySurface: [String: Int] = [:]
    @ObservationIgnored private var placeBySurface: [String: String] = [:]
    @ObservationIgnored private var insertionOrder: [String] = []
    @ObservationIgnored private var mockSurfaceIDs: Set<String> = []
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var capsPublished = false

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

    // MARK: - 能力声明（cc.ui.caps）

    /// 连接房间后把本端支持的 A2UI 清单写进本地参与者属性 `cc.ui.caps`。
    func publishCapabilitiesIfNeeded() {
        guard !capsPublished, room.connectionState == .connected else { return }
        capsPublished = true
        let capsObject: [String: Any] = [
            "1.0": [
                "supportedCatalogIds": [V10BasicCatalog.catalogURI]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: capsObject),
              let raw = String(data: data, encoding: .utf8) else { return }
        let r = room
        Task {
            do {
                try await r.localParticipant.set(attributes: [Self.capsAttributeKey: raw])
            } catch {
                await MainActor.run { [weak self] in self?.capsPublished = false }
                CCDiagLog.log("CCUISurfaceStore", "\(roomName) 写 \(Self.capsAttributeKey) 失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 入站流（cc.ui）与补拉（cc.ui.sync）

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
                CCUISurfaceStore.registry[roomName]?.ingestStreamPayload(raw, attributes: attrs)
            }
        }
    }

    func ingestStreamPayload(_ raw: String, attributes: [String: String]) {
        let sidAttr = attributes["cc.sid"]
        let seqAttr = attributes["cc.seq"].flatMap(Int.init)
        let placeAttr = attributes["cc.place"]

        if let sid = sidAttr, let seq = seqAttr {
            if let last = seqBySurface[sid] {
                if seq <= last { return }
                if seq > last + 1 {
                    Task { await sync(sids: [sid]) }
                }
            }
            seqBySurface[sid] = seq
        }
        if let sid = sidAttr, let place = placeAttr, !place.isEmpty {
            placeBySurface[sid] = place
        }

        let applied = ingestJSONString(raw, isMock: false)
        if applied > 0 {
            CCDiagLog.log("CCUISurfaceStore", "\(roomName) 收到 cc.ui：sid=\(sidAttr ?? "-") seq=\(seqAttr.map(String.init) ?? "-") msgs=\(applied)")
        }
    }

    @discardableResult
    func ingestJSONString(_ raw: String, isMock: Bool) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return 0 }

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

        var count = 0
        for s in messageStrings {
            do {
                let message = try parser.parse(jsonString: s)
                processor.process(message: message)
                if let sid = message.surfaceID, !sid.isEmpty {
                    recordSurface(sid, isMock: isMock)
                }
                count += 1
            } catch {
                CCDiagLog.log("CCUISurfaceStore", "\(roomName) 解析 A2UI 消息失败：\(error.localizedDescription)")
            }
        }
        if count > 0 {
            revision += 1
        }
        return count
    }

    func sync(sids: [String]? = nil) async {
        guard room.remoteParticipants[target] != nil else { return }
        var req: [String: Any] = [:]
        if let sids, !sids.isEmpty { req["sids"] = sids }
        if !seqBySurface.isEmpty { req["since_seq"] = seqBySurface }
        guard let data = try? JSONSerialization.data(withJSONObject: req),
              let payload = String(data: data, encoding: .utf8) else { return }
        do {
            _ = try await room.localParticipant.performRpc(
                destinationIdentity: target,
                method: Self.syncRPCMethod,
                payload: payload,
                responseTimeout: 10
            )
        } catch {
            CCDiagLog.log("CCUISurfaceStore", "\(roomName) cc.ui.sync 失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 出站动作（cc.ui.action RPC）

    private func handleOutbound(_ outbound: RendererToAgentMessage) {
        switch outbound {
        case .action(let action):
            dispatchAction(action)
        case .error(let err):
            CCDiagLog.log("CCUISurfaceStore", "\(roomName) A2UI 渲染错误：\(err)")
        case .callAgentFunction, .rendererFunctionResponse:
            break
        }
    }

    private func dispatchAction(_ action: RendererAction) {
        let sid = action.surfaceID
        if isSubmitting(sid) { return }

        guard let rpcPayload = encodeActionRPCPayload(action) else {
            actionStatus[sid] = .failed("动作编码失败")
            revision += 1
            return
        }
        lastActionPayload[sid] = rpcPayload
        CCDiagLog.log("CCUISurfaceStore", "\(roomName) cc.ui.action sid=\(sid) name=\(action.name) payload=\(rpcPayload)")

        let isMock = mockSurfaceIDs.contains(sid)
        let speakerPresent = room.remoteParticipants[target] != nil
        let speakerSupportsA2UI = serverSupportsA2UI

        if isMock && (!speakerPresent || !speakerSupportsA2UI) {
            actionStatus[sid] = .submitted(Self.summarizeAction(action))
            revision += 1
            return
        }

        guard speakerPresent else {
            actionStatus[sid] = .failed("未连接到 bot，稍后再试")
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
                    self.actionStatus[sid] = .submitted(Self.summarizeAction(action))
                } else {
                    let why = (resp["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "服务端拒绝"
                    self.actionStatus[sid] = .failed("没成功：\(why)")
                }
            } catch {
                guard let self else { return }
                self.actionStatus[sid] = .failed("没成功：\(error.localizedDescription)")
            }
            self?.revision += 1
        }
    }

    private var serverSupportsA2UI: Bool {
        guard let raw = room.remoteParticipants[target]?.attributes[CCQuoteRules.capsAttr] else { return false }
        return raw.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "a2ui" }
    }

    private func encodeActionRPCPayload(_ action: RendererAction) -> String? {
        let encoder = JSONEncoder()
        guard let actionData = try? encoder.encode(action),
              let actionObj = try? JSONSerialization.jsonObject(with: actionData) as? [String: Any] else {
            return nil
        }
        var envelope: [String: Any] = [
            "version": action.version.rawValue,
            "action": actionObj,
        ]
        if let dm = try? processor.getRendererDataModel(version: action.version),
           let dmData = try? encoder.encode(dm),
           let dmObj = try? JSONSerialization.jsonObject(with: dmData) {
            envelope["a2uiRendererDataModel"] = dmObj
        }
        if let ticket = action.context["ticket"]?.stringValue, !ticket.isEmpty {
            envelope["ticket"] = ticket
        }
        guard let data = try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]),
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        return raw
    }

    private static func summarizeAction(_ action: RendererAction) -> String {
        if let ticket = action.context["ticket"]?.stringValue {
            if action.name.contains("cancel") {
                return "已取消（\(ticket)）"
            }
            return "已确认提交（\(ticket)）"
        }
        if action.name.contains("cancel") {
            return "已跳过"
        }
        return "已提交（\(action.name)）"
    }

    // MARK: - 缓存与本机演示卡

    private func recordSurface(_ sid: String, isMock: Bool) {
        if isMock {
            mockSurfaceIDs.insert(sid)
            if !demoSurfaceIDs.contains(sid) {
                demoSurfaceIDs.append(sid)
            }
        }
        insertionOrder.removeAll { $0 == sid }
        insertionOrder.append(sid)
        while insertionOrder.count > Self.maxCachedSurfaces {
            let evicted = insertionOrder.removeFirst()
            if !mockSurfaceIDs.contains(evicted) {
                seqBySurface.removeValue(forKey: evicted)
                placeBySurface.removeValue(forKey: evicted)
                actionStatus.removeValue(forKey: evicted)
            }
        }
    }

    func loadDemoCards() {
        for payload in CCUIMockCards.allPayloads {
            _ = ingestJSONString(payload, isMock: true)
        }
        revision += 1
    }

    func clearDemoCards() {
        for sid in demoSurfaceIDs {
            let del = """
            {"version":"1.0","deleteSurface":{"surfaceId":"\(sid)"}}
            """
            _ = ingestJSONString(del, isMock: false)
            mockSurfaceIDs.remove(sid)
            actionStatus.removeValue(forKey: sid)
            lastActionPayload.removeValue(forKey: sid)
        }
        demoSurfaceIDs.removeAll()
        revision += 1
    }
}
