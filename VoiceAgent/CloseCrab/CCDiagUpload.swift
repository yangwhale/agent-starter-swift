import Foundation
import LiveKit
#if os(iOS)
    import UIKit
#endif

#if os(iOS) || os(macOS)

/// App 诊断日志远程上传（Chris 12-24 19:20，iPhone + Mac 共用）：
/// 1. 在每个在线房间注册 LiveKit RPC `cc.diag.upload`（入参 `{"minutes": N}`），
///    收到后把 `CCDiagLog` 最近 N 分钟日志经字节流 topic `cc.diag` 发给请求方（bot 本体），
///    attributes 带 `cc.device`，stream name 为文件名，单次 ≤30 MiB；回 `{"ok":true,"bytes":N}` 或 `{"ok":false,"error":"..."}`。
/// 2. 每 30 分钟在前台或持麦后台时主动增量上传新增日志段（失败不重试刷屏）。
///
/// ⚠️ 线程隔离注意：工程启用 Swift 6 `-default-isolation=MainActor`，
///    `registerRpcMethod` 回调在 `nonisolated` 静态方法内构造，避免 LiveKit 在非主线程调用时触发隔离断言。
@MainActor
final class CCDiagUploader {
    static let shared = CCDiagUploader()

    private weak var rooms: CCRooms?
    private var started = false
    private var registeredRoomIDs: Set<ObjectIdentifier> = []
    private var periodicTimer: Timer?
    private var watermark: CCDiagUploadRules.Watermark?
    private var periodicInFlight = false

    private init() {}

    /// 启动（在 `VoiceAgentApp.init` 调用一次，幂等）。
    func start(rooms: CCRooms) {
        self.rooms = rooms
        guard !started else { return }
        started = true
        log("启动诊断日志远程上传：device=\(CCDiagBoot.deviceLabel) 定时周期=\(Int(CCDiagUploadRules.periodicIntervalSec / 60))m 上限=\(CCDiagUploadRules.maxUploadBytes / (1024 * 1024))MiB")

        for slot in rooms.slots {
            registerIfNeeded(slot: slot)
        }

        let t = Timer.scheduledTimer(withTimeInterval: CCDiagUploadRules.periodicIntervalSec, repeats: true) { _ in
            Task { @MainActor in
                CCDiagUploader.shared.triggerPeriodicUpload()
            }
        }
        t.tolerance = 30
        periodicTimer = t
    }

    /// 房间连接 / bot 状态变化时调用（`CCRoomSlot.refresh`）：确保新房间对象挂上 `cc.diag.upload` RPC。
    func roomConnectionChanged(slot: CCRoomSlot, connected: Bool) {
        guard started else { return }
        if connected {
            registerIfNeeded(slot: slot)
        }
    }

    private func registerIfNeeded(slot: CCRoomSlot) {
        let room = slot.session.room
        let oid = ObjectIdentifier(room)
        guard !registeredRoomIDs.contains(oid) else { return }
        registeredRoomIDs.insert(oid)

        let roomName = slot.name
        let handler = Self.makeRpcHandler(roomName: roomName, room: room)
        Task { [weak self] in
            do {
                try await room.registerRpcMethod(CCDiagUploadRules.rpcMethod, handler: handler)
                await MainActor.run {
                    self?.log("已注册 RPC \(CCDiagUploadRules.rpcMethod)（房间=\(roomName)）")
                }
            } catch {
                await MainActor.run {
                    self?.registeredRoomIDs.remove(oid)
                    self?.log("⚠️ 注册 RPC \(CCDiagUploadRules.rpcMethod) 失败（房间=\(roomName)）：\(CCDiagLog.describe(error))")
                }
            }
        }
    }

    /// ⚠️ 必须 `nonisolated`：LiveKit 会在非主线程执行 RPC handler，
    /// 若在 `@MainActor` 方法里直接写闭包，Swift 6 会隐式插入主线程隔离断言导致崩溃。
    nonisolated private static func makeRpcHandler(roomName: String, room: Room) -> RpcHandler {
        { data in
            let minutes = CCDiagUploadRules.parseRequestMinutes(data.payload)
            let caller = data.callerIdentity
            CCDiagLog.log(
                CCDiagUploadRules.logTag,
                "收到 RPC 请求：房间=\(roomName) caller=\(caller.stringValue) minutes=\(minutes)"
            )
            let device = await MainActor.run { CCDiagBoot.deviceLabel }
            let fileName = CCDiagUploadRules.uploadFileName(tag: "\(minutes)m")

            let payloadData: Data = await Task.detached(priority: .utility) {
                let files = CCDiagLog.shared.files()
                return CCDiagUploadRules.collectRecent(files: files, minutes: minutes, now: Date())
            }.value

            guard !payloadData.isEmpty else {
                CCDiagLog.log(
                    CCDiagUploadRules.logTag,
                    "RPC 跳过：房间=\(roomName) 最近 \(minutes) 分钟无日志"
                )
                return CCDiagUploadRules.encodeReply(ok: false, error: "no_logs")
            }

            do {
                try await sendByteStream(
                    room: room,
                    destination: caller,
                    data: payloadData,
                    fileName: fileName,
                    device: device,
                    timeoutSec: 12
                )
                CCDiagLog.log(
                    CCDiagUploadRules.logTag,
                    "上传成功：房间=\(roomName) mode=rpc bytes=\(payloadData.count) name=\(fileName) device=\(device)"
                )
                return CCDiagUploadRules.encodeReply(ok: true, bytes: payloadData.count)
            } catch {
                let errDesc = CCDiagLog.describe(error)
                CCDiagLog.log(
                    CCDiagUploadRules.logTag,
                    "⚠️ 上传失败：房间=\(roomName) mode=rpc bytes=\(payloadData.count) err=\(errDesc)"
                )
                return CCDiagUploadRules.encodeReply(ok: false, error: errDesc)
            }
        }
    }

    // MARK: - 定时 30 分钟主动增量上传

    private func triggerPeriodicUpload() {
        guard started, !periodicInFlight else { return }
        let inBg: Bool
        let holdingMic: Bool
        #if os(iOS)
            inBg = UIApplication.shared.applicationState == .background
            holdingMic = CCBackgroundMic.shared.isRunning || CCAudioSessionPolicy.shared.isExclusiveActive
        #else
            inBg = false
            holdingMic = true
        #endif
        guard CCDiagUploadRules.shouldRunPeriodicUpload(inBackground: inBg, holdingMicInBackground: holdingMic) else {
            return
        }
        guard let targetSlot = pickPeriodicSlot() else { return }

        let roomName = targetSlot.name
        let room = targetSlot.session.room
        let dest = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
        let device = CCDiagBoot.deviceLabel
        let currentMark = watermark

        periodicInFlight = true
        Task { [weak self] in
            defer { Task { @MainActor in self?.periodicInFlight = false } }
            let result: CCDiagUploadRules.IncrementalResult = await Task.detached(priority: .utility) {
                let files = CCDiagLog.shared.files()
                return CCDiagUploadRules.collectIncremental(files: files, watermark: currentMark, now: Date())
            }.value

            guard !result.data.isEmpty else {
                await MainActor.run {
                    if let next = result.nextWatermark { self?.watermark = next }
                }
                return
            }

            let fileName = CCDiagUploadRules.uploadFileName(tag: "auto")
            do {
                try await Self.sendByteStream(
                    room: room,
                    destination: dest,
                    data: result.data,
                    fileName: fileName,
                    device: device,
                    timeoutSec: 20
                )
                await MainActor.run {
                    if let next = result.nextWatermark { self?.watermark = next }
                    self?.log("上传成功：房间=\(roomName) mode=auto bytes=\(result.data.count) name=\(fileName) device=\(device)")
                }
            } catch {
                let errDesc = CCDiagLog.describe(error)
                await MainActor.run {
                    // 失败不重试刷屏，留到下一个 30 分钟周期再试
                    self?.log("⚠️ 上传失败：房间=\(roomName) mode=auto bytes=\(result.data.count) err=\(errDesc)")
                }
            }
        }
    }

    private func pickPeriodicSlot() -> CCRoomSlot? {
        guard let rooms else { return nil }
        if let active = rooms.active, active.isConnected, active.botPresent {
            return active
        }
        return rooms.slots.first(where: { $0.isConnected && $0.botPresent })
    }

    // MARK: - 字节流发送（topic: cc.diag）

    nonisolated static func sendByteStream(
        room: Room,
        destination: Participant.Identity,
        data: Data,
        fileName: String,
        device: String,
        mimeType: String = "text/plain",
        timeoutSec: TimeInterval
    ) async throws {
        let options = StreamByteOptions(
            topic: CCDiagUploadRules.byteTopic,
            attributes: [CCDiagUploadRules.deviceAttr: device],
            destinationIdentities: [destination],
            mimeType: mimeType,
            name: fileName,
            totalSize: data.count
        )
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                let writer = try await room.localParticipant.streamBytes(options: options)
                var offset = data.startIndex
                let step = CCDiagUploadRules.streamChunkBytes
                while offset < data.endIndex {
                    let end = data.index(offset, offsetBy: step, limitedBy: data.endIndex) ?? data.endIndex
                    try await writer.write(Data(data[offset ..< end]))
                    offset = end
                }
                try await writer.close()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSec))
                throw TimeoutError(seconds: timeoutSec)
            }
            _ = try await group.next()
            group.cancelAll()
        }
    }

    private nonisolated struct TimeoutError: LocalizedError {
        let seconds: TimeInterval
        var errorDescription: String? { "diag stream upload timeout (\(Int(seconds))s)" }
    }

    nonisolated private func log(_ text: String) {
        CCDiagLog.log(CCDiagUploadRules.logTag, text)
    }
}

#endif
