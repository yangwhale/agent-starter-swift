#if os(iOS)

import CoreMotion
import Foundation
import LiveKit
import Observation
import SwiftUI

/// 「运动采集模式」运行时（Chris 12-24 21:11）：
/// - 开启后以 50Hz 写入独立 JSONL 文件（`Library/Application Support/motion-capture/`）：
///   1) 耳机 `CMDeviceMotion`（attitude pitch/roll/yaw、rotationRate、userAcceleration、gravity），复用 `HeadGestureDetector` 的 50Hz 流；
///   2) 手机 `CMDeviceMotion`（userAcceleration + gravity），独立 50Hz `CMMotionManager`；
///   3) 手机 `CMMotionActivityManager` 与 iOS 18+ `CMHeadphoneActivityManager` 状态变化（含全部字段与置信度），复用 `HeadGestureDetector`；
///   4) 手机计步器 `CMPedometer` 步数/步频；
///   5) 标签时间点（App 顶部按钮点击或 LiveKit RPC `cc.label`）。
/// - 文件达 6 MiB 原始大小自动轮转并经 `cc.diag` 通道 gzip 压缩分段上传（name 带 `motion-` 前缀）；
/// - 关掉开关立即停掉手机 `CMMotionManager` 与 `CMPedometer` 省电，并自动压缩上传未传文件。
///
/// ⚠️ 线程隔离注意：工程启用 Swift 6 `-default-isolation=MainActor`，
///    所有交给 `captureQueue` / `ioQueue` / CoreMotion / LiveKit RPC 的闭包均在 `nonisolated` 方法内构造。
@MainActor
@Observable
final class CCMotionCapture {
    static let shared = CCMotionCapture()

    private(set) var isEnabled: Bool = false
    private(set) var currentLabel: String?
    private(set) var startedAt: Date?
    private(set) var sampleCount: Int = 0
    private(set) var uploadedCount: Int = 0
    private(set) var pendingUploadCount: Int = 0
    private(set) var lastStatus: String = ""
    private(set) var isUploading: Bool = false

    @ObservationIgnored private weak var rooms: CCRooms?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var registeredLabelRoomIDs: Set<ObjectIdentifier> = []
    @ObservationIgnored private var uiTimer: Timer?

    // ⬇︎ 以下由 `nonisolated` 采集内核独占管理，不碰 MainActor（供 HeadGestureDetector 在 motionQueue 直接写入）
    @ObservationIgnored private let core = CCMotionCaptureCore.shared

    private init() {}

    /// 启动（在 `VoiceAgentApp.init` 调用一次，幂等）：注册 `cc.label` RPC，若开关已开则起采集。
    func start(rooms: CCRooms) {
        self.rooms = rooms
        guard !started else { return }
        started = true
        for slot in rooms.slots {
            registerLabelRpcIfNeeded(slot: slot)
        }
        if CCStore.motionCaptureMode {
            setEnabled(true)
        } else {
            refreshPendingCount()
        }
    }

    /// 房间连上时确保挂上 `cc.label` RPC，若有待上传的采集文件且已关采集可按需触发上传。
    func roomConnectionChanged(slot: CCRoomSlot, connected: Bool) {
        guard started, connected else { return }
        registerLabelRpcIfNeeded(slot: slot)
    }

    /// 开关切换（设置页「运动采集模式」或顶部「停止」按钮）。
    func setEnabled(_ enabled: Bool) {
        if enabled == isEnabled { return }
        if CCStore.motionCaptureMode != enabled {
            CCStore.motionCaptureMode = enabled
        }
        if CloseCrabConfig.shared.motionCaptureMode != enabled {
            CloseCrabConfig.shared.motionCaptureMode = enabled
        }
        isEnabled = enabled
        if enabled {
            currentLabel = nil
            startedAt = Date()
            sampleCount = 0
            lastStatus = "采集中"
            let device = CCDiagBoot.deviceLabel
            core.start(deviceLabel: device, onSegmentClosed: Self.makeSegmentClosedHandler())
            startUITimer()
            log("开启运动采集模式（50Hz 耳机+手机+计步器+活动状态）")
        } else {
            stopUITimer()
            currentLabel = nil
            startedAt = nil
            lastStatus = "已停止，正在压缩上传…"
            core.stop(completion: Self.makeStopCompletionHandler())
            log("关闭运动采集模式（已停手机传感器与计步器）")
        }
    }

    /// 顶部按钮点击打标签。
    func stampLabelFromUI(_ label: String) {
        guard isEnabled else { return }
        CCHaptics.switchRoom()
        currentLabel = label
        lastStatus = "标签：\(label)"
        core.recordLabel(label: label, source: "ui", caller: nil)
        log("打标签[UI]：\(label)")
    }

    /// 手动点击顶部「上传」按钮：轮转当前段并立即上传全部待传文件（保持采集继续）。
    func flushAndUploadNow() {
        guard !isUploading else { return }
        lastStatus = "正在切段上传…"
        if isEnabled {
            core.rotateNow(completion: Self.makeRotateCompletionHandler())
        } else {
            uploadPendingFiles(reason: "手动上传")
        }
    }

    nonisolated private static func makeSegmentClosedHandler() -> @Sendable (URL) -> Void {
        { closedURL in
            Task { @MainActor in
                CCMotionCapture.shared.handleRotatedSegment(url: closedURL)
            }
        }
    }

    nonisolated private static func makeStopCompletionHandler() -> @Sendable (URL?) -> Void {
        { closedURL in
            Task { @MainActor in
                if let closedURL {
                    CCMotionCapture.shared.handleRotatedSegment(url: closedURL)
                } else {
                    CCMotionCapture.shared.uploadPendingFiles(reason: "停止采集")
                }
            }
        }
    }

    nonisolated private static func makeRotateCompletionHandler() -> @Sendable (URL?) -> Void {
        { closedURL in
            Task { @MainActor in
                if let closedURL {
                    CCMotionCapture.shared.handleRotatedSegment(url: closedURL)
                } else {
                    CCMotionCapture.shared.uploadPendingFiles(reason: "手动上传")
                }
            }
        }
    }

    // MARK: - LiveKit RPC: cc.label

    private func registerLabelRpcIfNeeded(slot: CCRoomSlot) {
        let room = slot.session.room
        let oid = ObjectIdentifier(room)
        guard !registeredLabelRoomIDs.contains(oid) else { return }
        registeredLabelRoomIDs.insert(oid)

        let roomName = slot.name
        let coreRef = core
        let handler = Self.makeLabelRpcHandler(roomName: roomName, core: coreRef)
        Task { [weak self] in
            do {
                try await room.registerRpcMethod(CCMotionCaptureRules.rpcLabelMethod, handler: handler)
                await MainActor.run {
                    self?.log("已注册 RPC \(CCMotionCaptureRules.rpcLabelMethod)（房间=\(roomName)）")
                }
            } catch {
                await MainActor.run {
                    self?.registeredLabelRoomIDs.remove(oid)
                    self?.log("⚠️ 注册 RPC \(CCMotionCaptureRules.rpcLabelMethod) 失败（房间=\(roomName)）：\(CCDiagLog.describe(error))")
                }
            }
        }
    }

    /// ⚠️ 必须 `nonisolated`：LiveKit 会在非主线程调用 RPC handler。
    nonisolated private static func makeLabelRpcHandler(roomName: String, core: CCMotionCaptureCore) -> RpcHandler {
        { data in
            let caller = data.callerIdentity.stringValue
            guard let label = CCMotionCaptureRules.parseLabelPayload(data.payload) else {
                CCDiagLog.log(CCMotionCaptureRules.logTag, "⚠️ RPC cc.label 参数非法（房间=\(roomName) caller=\(caller)）")
                return CCMotionCaptureRules.encodeLabelReply(ok: false, error: "invalid_label")
            }
            let active = core.isCapturing
            guard active else {
                CCDiagLog.log(CCMotionCaptureRules.logTag, "RPC cc.label 忽略（采集模式未开启）：label=\(label) caller=\(caller)")
                return CCMotionCaptureRules.encodeLabelReply(ok: false, label: label, capturing: false, error: "capture_not_enabled")
            }
            core.recordLabel(label: label, source: "rpc", caller: caller)
            CCDiagLog.log(CCMotionCaptureRules.logTag, "打标签[RPC]：label=\(label) 房间=\(roomName) caller=\(caller)")
            await MainActor.run {
                CCMotionCapture.shared.currentLabel = label
                CCMotionCapture.shared.lastStatus = "RPC 标签：\(label)"
            }
            return CCMotionCaptureRules.encodeLabelReply(ok: true, label: label, capturing: true)
        }
    }

    // MARK: - 压缩分段上传（复用 cc.diag 通道）

    private func handleRotatedSegment(url: URL) {
        log("采集段已封口：\(url.lastPathComponent)")
        uploadPendingFiles(reason: "分段上传")
    }

    private func refreshPendingCount() {
        let files = core.pendingFiles()
        pendingUploadCount = files.count
    }

    private func uploadPendingFiles(reason: String) {
        guard !isUploading else { return }
        let files = core.pendingFiles()
        pendingUploadCount = files.count
        guard !files.isEmpty else {
            if !isEnabled { lastStatus = "已停止（无待传数据）" }
            return
        }
        guard let targetSlot = pickUploadSlot() else {
            lastStatus = "待传 \(files.count) 段（无在线房间）"
            log("⚠️ 暂缓上传（\(reason)）：无在线房间，待传=\(files.count)")
            return
        }

        let roomName = targetSlot.name
        let room = targetSlot.session.room
        let dest = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
        let device = CCDiagBoot.deviceLabel

        isUploading = true
        Task { [weak self] in
            defer {
                Task { @MainActor in
                    self?.isUploading = false
                    self?.refreshPendingCount()
                }
            }
            var totalUploadedFiles = 0
            var totalCompressedBytes = 0
            var lastErr: String?

            for fileURL in files {
                let stem = fileURL.deletingPathExtension().lastPathComponent
                let segments: [CCMotionCaptureRules.CompressedSegment] = await Task.detached(priority: .utility) {
                    guard let raw = try? Data(contentsOf: fileURL), !raw.isEmpty else { return [] }
                    return CCMotionCaptureRules.makeCompressedSegments(rawData: raw, baseStem: stem)
                }.value

                if segments.isEmpty {
                    try? FileManager.default.removeItem(at: fileURL)
                    continue
                }

                var fileOK = true
                for seg in segments {
                    do {
                        try await CCDiagUploader.sendByteStream(
                            room: room,
                            destination: dest,
                            data: seg.data,
                            fileName: seg.fileName,
                            device: device,
                            mimeType: "application/gzip",
                            timeoutSec: 30
                        )
                        totalCompressedBytes += seg.data.count
                        CCDiagLog.log(
                            CCMotionCaptureRules.logTag,
                            "上传成功（\(reason)）：房间=\(roomName) name=\(seg.fileName) raw=\(seg.rawBytes)B gz=\(seg.data.count)B device=\(device)"
                        )
                    } catch {
                        fileOK = false
                        let desc = CCDiagLog.describe(error)
                        lastErr = desc
                        CCDiagLog.log(
                            CCMotionCaptureRules.logTag,
                            "⚠️ 上传失败（\(reason)）：房间=\(roomName) name=\(seg.fileName) gz=\(seg.data.count)B err=\(desc)"
                        )
                        break
                    }
                }
                if fileOK {
                    totalUploadedFiles += 1
                    try? FileManager.default.removeItem(at: fileURL)
                } else {
                    break
                }
            }

            let uploadedNow = totalUploadedFiles
            let bytesNow = totalCompressedBytes
            let errNow = lastErr
            await MainActor.run {
                guard let self else { return }
                self.uploadedCount += uploadedNow
                self.refreshPendingCount()
                if let errNow {
                    self.lastStatus = "上传失败：\(errNow)"
                } else if uploadedNow > 0 {
                    let kb = max(1, bytesNow / 1024)
                    self.lastStatus = self.isEnabled
                        ? "已上传 \(uploadedNow) 段（\(kb) KB）"
                        : "已停止，已上传 \(uploadedNow) 段（\(kb) KB）"
                }
            }
        }
    }

    private func pickUploadSlot() -> CCRoomSlot? {
        guard let rooms else { return nil }
        if let active = rooms.active, active.isConnected, active.botPresent {
            return active
        }
        return rooms.slots.first(where: { $0.isConnected && $0.botPresent })
    }

    // MARK: - 界面计数刷新（1Hz）

    private func startUITimer() {
        stopUITimer()
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sampleCount = self.core.readSampleCount()
                self.refreshPendingCount()
            }
        }
        t.tolerance = 0.2
        uiTimer = t
    }

    private func stopUITimer() {
        uiTimer?.invalidate()
        uiTimer = nil
    }

    nonisolated private func log(_ s: String) {
        CCDiagLog.log(CCMotionCaptureRules.logTag, s)
    }
}

// MARK: - nonisolated 传感器与落盘内核（彻底隔离于 MainActor，杜绝 Swift 6 隔离断言）

nonisolated final class CCMotionCaptureCore: @unchecked Sendable {
    static let shared = CCMotionCaptureCore()
    private init() {}

    private let stateLock = NSLock()
    private var capturing = false
    private var totalSamples = 0

    private let phoneMotion = CMMotionManager()
    private let pedometer = CMPedometer()
    private let sensorQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "cc.motion.capture.sensor"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    private let ioQueue = DispatchQueue(label: "cc.motion.capture.io", qos: .utility)

    // ⬇︎ 以下只在 `ioQueue` 上读写
    private var deviceLabel: String = "iPhone"
    private var sessionID: String = ""
    private var segmentIndex: Int = 0
    private var activeFileURL: URL?
    private var activeHandle: FileHandle?
    private var activeBytes: Int = 0
    private var buffer = Data()
    private var lastFlushWall: TimeInterval = 0
    private var onSegmentClosed: (@Sendable (URL) -> Void)?

    var isCapturing: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return capturing
    }

    func readSampleCount() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return totalSamples
    }

    private func setCapturing(_ v: Bool) {
        stateLock.lock()
        capturing = v
        if v { totalSamples = 0 }
        stateLock.unlock()
    }

    private func bumpSampleCount() {
        stateLock.lock()
        totalSamples += 1
        stateLock.unlock()
    }

    private func captureDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("motion-capture", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 返回目录中已封口待上传的 `.jsonl` 文件（不含当前仍在写的 `.active.jsonl`）。
    func pendingFiles() -> [URL] {
        let dir = captureDirectory()
        guard let list = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return list
            .filter { $0.lastPathComponent.hasPrefix(CCMotionCaptureRules.filePrefix)
                && $0.pathExtension == "jsonl"
                && !$0.lastPathComponent.hasSuffix(".active.jsonl") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func start(deviceLabel: String, onSegmentClosed: @escaping @Sendable (URL) -> Void) {
        setCapturing(true)
        let stamp = CCMotionCaptureRules.sessionStamp()
        let phAvail = phoneMotion.isDeviceMotionAvailable
        let pedAvail = CMPedometer.isStepCountingAvailable()
        let hpActAvail = CMHeadphoneActivityManager().isActivityAvailable
        let phActAvail = CMMotionActivityManager.isActivityAvailable()

        ioQueue.async { [weak self] in
            guard let self else { return }
            self.deviceLabel = deviceLabel
            self.sessionID = stamp
            self.segmentIndex = 0
            self.onSegmentClosed = onSegmentClosed
            self.openNewSegmentOnIO(
                hpAvail: true,
                phAvail: phAvail,
                pedAvail: pedAvail,
                hpActAvail: hpActAvail,
                phActAvail: phActAvail
            )
        }

        // 启动手机 50Hz CMDeviceMotion
        if phAvail {
            phoneMotion.deviceMotionUpdateInterval = CCMotionCaptureRules.targetIntervalSec
            phoneMotion.startDeviceMotionUpdates(to: sensorQueue) { [weak self] motion, error in
                guard let self, self.isCapturing else { return }
                if let error {
                    CCDiagLog.log(CCMotionCaptureRules.logTag, "⚠️ 手机运动采集报错：\(error.localizedDescription)")
                    return
                }
                guard let m = motion else { return }
                let now = Date().timeIntervalSince1970
                let line = CCMotionCaptureRules.formatPhoneLine(
                    ts: now,
                    mt: m.timestamp,
                    accX: m.userAcceleration.x,
                    accY: m.userAcceleration.y,
                    accZ: m.userAcceleration.z,
                    gravX: m.gravity.x,
                    gravY: m.gravity.y,
                    gravZ: m.gravity.z
                )
                self.bumpSampleCount()
                self.enqueueLine(line, flushImmediately: false)
            }
        } else {
            CCDiagLog.log(CCMotionCaptureRules.logTag, "手机 CMDeviceMotion 不可用")
        }

        // 启动手机计步器 CMPedometer
        if pedAvail {
            pedometer.startUpdates(from: Date()) { [weak self] data, error in
                guard let self, self.isCapturing else { return }
                if let error {
                    CCDiagLog.log(CCMotionCaptureRules.logTag, "⚠️ 计步器报错：\(error.localizedDescription)")
                    return
                }
                guard let d = data else { return }
                let now = Date().timeIntervalSince1970
                let line = CCMotionCaptureRules.formatPedometerLine(
                    ts: now,
                    steps: d.numberOfSteps.intValue,
                    cadence: d.currentCadence?.doubleValue,
                    pace: d.currentPace?.doubleValue,
                    distance: d.distance?.doubleValue
                )
                self.enqueueLine(line, flushImmediately: true)
            }
        } else {
            CCDiagLog.log(CCMotionCaptureRules.logTag, "手机 CMPedometer 不可用")
        }
    }

    func stop(completion: @escaping @Sendable (URL?) -> Void) {
        setCapturing(false)
        if phoneMotion.isDeviceMotionActive {
            phoneMotion.stopDeviceMotionUpdates()
        }
        pedometer.stopUpdates()

        ioQueue.async { [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            let closed = self.closeCurrentSegmentOnIO()
            self.onSegmentClosed = nil
            completion(closed)
        }
    }

    func rotateNow(completion: @escaping @Sendable (URL?) -> Void) {
        let phAvail = phoneMotion.isDeviceMotionAvailable
        let pedAvail = CMPedometer.isStepCountingAvailable()
        let hpActAvail = CMHeadphoneActivityManager().isActivityAvailable
        let phActAvail = CMMotionActivityManager.isActivityAvailable()
        ioQueue.async { [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            let closed = self.closeCurrentSegmentOnIO()
            if self.isCapturing {
                self.openNewSegmentOnIO(
                    hpAvail: true,
                    phAvail: phAvail,
                    pedAvail: pedAvail,
                    hpActAvail: hpActAvail,
                    phActAvail: phActAvail
                )
            }
            completion(closed)
        }
    }

    func recordHeadphoneMotion(_ m: CMDeviceMotion) {
        guard isCapturing else { return }
        let now = Date().timeIntervalSince1970
        let line = CCMotionCaptureRules.formatHeadphoneLine(
            ts: now,
            mt: m.timestamp,
            pitch: m.attitude.pitch,
            roll: m.attitude.roll,
            yaw: m.attitude.yaw,
            rotX: m.rotationRate.x,
            rotY: m.rotationRate.y,
            rotZ: m.rotationRate.z,
            accX: m.userAcceleration.x,
            accY: m.userAcceleration.y,
            accZ: m.userAcceleration.z,
            gravX: m.gravity.x,
            gravY: m.gravity.y,
            gravZ: m.gravity.z
        )
        bumpSampleCount()
        enqueueLine(line, flushImmediately: false)
    }

    func recordActivity(_ activity: CMMotionActivity, source: HeadGestureActivitySource) {
        guard isCapturing else { return }
        let now = Date().timeIntervalSince1970
        let src = source == .headphone ? "headphone" : "phone"
        let conf: String = switch activity.confidence {
        case .high: "high"
        case .medium: "med"
        case .low: "low"
        @unknown default: "unknown"
        }
        let line = CCMotionCaptureRules.formatActivityLine(
            ts: now,
            source: src,
            stationary: activity.stationary,
            walking: activity.walking,
            running: activity.running,
            cycling: activity.cycling,
            automotive: activity.automotive,
            unknown: activity.unknown,
            confidence: conf
        )
        enqueueLine(line, flushImmediately: true)
    }

    func recordLabel(label: String, source: String, caller: String?) {
        guard isCapturing else { return }
        let now = Date().timeIntervalSince1970
        let line = CCMotionCaptureRules.formatLabelLine(ts: now, label: label, source: source, caller: caller)
        enqueueLine(line, flushImmediately: true)
    }

    // MARK: - ioQueue 文件读写与自动分段

    private func enqueueLine(_ line: String, flushImmediately: Bool) {
        ioQueue.async { [weak self] in
            guard let self, self.activeHandle != nil else { return }
            self.buffer.append(contentsOf: line.utf8)
            let now = Date().timeIntervalSinceReferenceDate
            if flushImmediately || self.buffer.count >= 16 * 1024 || now - self.lastFlushWall >= 1.0 {
                self.flushBufferOnIO(wallNow: now)
            }
        }
    }

    private func openNewSegmentOnIO(
        hpAvail: Bool,
        phAvail: Bool,
        pedAvail: Bool,
        hpActAvail: Bool,
        phActAvail: Bool
    ) {
        segmentIndex += 1
        let dir = captureDirectory()
        let stem = String(format: "%@%@-s%02d", CCMotionCaptureRules.filePrefix, sessionID, segmentIndex)
        let activeURL = dir.appendingPathComponent("\(stem).active.jsonl")
        FileManager.default.createFile(atPath: activeURL.path, contents: nil)
        do {
            let handle = try FileHandle(forWritingTo: activeURL)
            activeFileURL = activeURL
            activeHandle = handle
            activeBytes = 0
            buffer.removeAll(keepingCapacity: true)
            lastFlushWall = Date().timeIntervalSinceReferenceDate
            let meta = CCMotionCaptureRules.formatMetaLine(
                ts: Date().timeIntervalSince1970,
                device: deviceLabel,
                sessionID: sessionID,
                segmentIndex: segmentIndex,
                hpAvail: hpAvail,
                phAvail: phAvail,
                pedAvail: pedAvail,
                hpActAvail: hpActAvail,
                phActAvail: phActAvail
            )
            buffer.append(contentsOf: meta.utf8)
            flushBufferOnIO(wallNow: lastFlushWall)
        } catch {
            CCDiagLog.log(CCMotionCaptureRules.logTag, "⚠️ 创建采集文件失败：\(error.localizedDescription)")
        }
    }

    private func flushBufferOnIO(wallNow: TimeInterval) {
        guard let handle = activeHandle, !buffer.isEmpty else { return }
        do {
            try handle.write(contentsOf: buffer)
            activeBytes += buffer.count
            buffer.removeAll(keepingCapacity: true)
            lastFlushWall = wallNow
        } catch {
            CCDiagLog.log(CCMotionCaptureRules.logTag, "⚠️ 写入采集文件失败：\(error.localizedDescription)")
        }

        if activeBytes >= CCMotionCaptureRules.segmentRotateRawBytes, isCapturing {
            let closed = closeCurrentSegmentOnIO()
            openNewSegmentOnIO(
                hpAvail: true,
                phAvail: phoneMotion.isDeviceMotionAvailable,
                pedAvail: CMPedometer.isStepCountingAvailable(),
                hpActAvail: CMHeadphoneActivityManager().isActivityAvailable,
                phActAvail: CMMotionActivityManager.isActivityAvailable()
            )
            if let closed, let cb = onSegmentClosed {
                cb(closed)
            }
        }
    }

    private func closeCurrentSegmentOnIO() -> URL? {
        guard let handle = activeHandle, let activeURL = activeFileURL else { return nil }
        if !buffer.isEmpty {
            try? handle.write(contentsOf: buffer)
            activeBytes += buffer.count
            buffer.removeAll(keepingCapacity: true)
        }
        try? handle.close()
        activeHandle = nil
        activeFileURL = nil
        let finalBytes = activeBytes
        activeBytes = 0

        guard finalBytes > 0 else {
            try? FileManager.default.removeItem(at: activeURL)
            return nil
        }
        // 去掉 `.active` 后缀标记为已封口待上传
        let name = activeURL.lastPathComponent
        let sealedName = name.replacingOccurrences(of: ".active.jsonl", with: ".jsonl")
        let sealedURL = activeURL.deletingLastPathComponent().appendingPathComponent(sealedName)
        do {
            if FileManager.default.fileExists(atPath: sealedURL.path) {
                try FileManager.default.removeItem(at: sealedURL)
            }
            try FileManager.default.moveItem(at: activeURL, to: sealedURL)
            return sealedURL
        } catch {
            CCDiagLog.log(CCMotionCaptureRules.logTag, "⚠️ 封口采集文件失败：\(error.localizedDescription)")
            return activeURL
        }
    }
}

// MARK: - 顶部标签栏视图（采集模式开启时展示在 App 顶部）

struct CCMotionCaptureBar: View {
    private var capture: CCMotionCapture { .shared }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                    Text(verbatim: "采集中")
                        .font(.caption.weight(.semibold))
                    if let lbl = capture.currentLabel {
                        Text(verbatim: "· \(lbl)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(verbatim: "\(capture.sampleCount)帧")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button {
                    capture.flushAndUploadNow()
                } label: {
                    Text(verbatim: capture.isUploading ? "上传中" : "上传")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                }
                .disabled(capture.isUploading)
                Button {
                    capture.setEnabled(false)
                } label: {
                    Text(verbatim: "停止")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.85), in: Capsule())
                }
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(CCMotionCaptureRules.presetLabels, id: \.self) { label in
                    let active = capture.currentLabel == label
                    Button {
                        capture.stampLabelFromUI(label)
                    } label: {
                        Text(verbatim: label)
                            .font(.caption.weight(active ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 4)
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .background(
                                active ? Color.accentColor : Color.secondary.opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            if !capture.lastStatus.isEmpty {
                HStack {
                    Text(verbatim: capture.lastStatus)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

#endif
