import CoreLocation
import Foundation
import LiveKit
import SwiftUI

#if os(iOS) || os(macOS)

// MARK: - 位置管理器（自动粗略上报 cc.loc ＋ 一次性高精度「发送位置」）

/// App 位置服务：
/// 1. 自动粗略位置上报（`cc.loc`）：用省电 `kCLLocationAccuracyKilometer`，移动 ≥500m、
///    ≥30 分钟且位置有变化、时区变更、或冷启动 / 房间连上后首次拿到位置时，发 `{"name","tz"}`（不传坐标）。
/// 2. 加号菜单「发送位置」：按需取一次高精度当前位置并反向地理编码，确认后作为普通文字消息发送。
///
/// 线程隔离注意：工程启用了 Swift 6 `-default-isolation=MainActor`，所有 `CLLocationManagerDelegate`
/// 回调均放在显式 `nonisolated` 代理类里并异步切回 `@MainActor`，避免非主线程触发隔离断言。
@MainActor
final class CCLocationManager {
    static let shared = CCLocationManager()

    struct ShareResult: Equatable, Sendable {
        let name: String
        let lat: Double
        let lng: Double
        let message: String
    }

    enum ShareError: LocalizedError {
        case permissionDenied
        case unavailable
        case timeout
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                "未开启定位权限，请在系统设置中允许 CloseCrab 使用定位"
            case .unavailable:
                "当前设备暂不可用定位服务"
            case .timeout:
                "获取位置超时，请稍后再试"
            case let .failed(msg):
                "获取位置失败：\(msg)"
            }
        }
    }

    private weak var rooms: CCRooms?
    private var started = false
    private var coarseManager: CLLocationManager?
    private var coarseDelegate: CoarseDelegateProxy?
    private var tzObserver: NSObjectProtocol?

    private var tracker = CCLocationRules.ReportTracker()
    private var cachedSnapshot: CCLocationRules.Snapshot?
    private var lastGeocodedCoord: CCLocationRules.Coordinate?
    private var lastGeocodedAt: Date?
    private var lastGeocodedTZ: String?
    private var geocoding = false
    private var inFlightRooms: Set<String> = []
    private var unsupportedRooms: Set<String> = []
    private var requestedAuthOnStart = false

    /// 一次性高精度请求持有（避免未完成前释放）。
    private var activeOneShot: OneShotFetcher?

    private init() {}

    /// 启动自动粗略位置上报（在 `VoiceAgentApp.init` 调一次）。
    func start(rooms: CCRooms) {
        self.rooms = rooms
        guard !started else { return }
        started = true

        let proxy = CoarseDelegateProxy()
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        // 250m 过滤：配合 kCLLocationAccuracyKilometer 省电（不启 GPS），既能及时触发 500m 移动，
        // 也能在 30 分钟后捕获小幅位置变化。
        manager.distanceFilter = 250
        #if os(iOS)
            manager.pausesLocationUpdatesAutomatically = true
        #endif
        manager.delegate = proxy

        coarseDelegate = proxy
        coarseManager = manager

        tzObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in CCLocationManager.shared.handleTimeZoneChanged() }
        }

        let status = manager.authorizationStatus
        CCDiagLog.shared.write("CCLoc", "启动自动粗定位 status=\(Self.statusLabel(status)) tz=\(TimeZone.current.identifier)")
        applyAuthorization(status, manager: manager)
    }

    /// 房间连接与 bot 在场状态变化（`CCRoomSlot.refresh` 调用）。
    func roomConnectionChanged(room: String, ready: Bool) {
        if !ready {
            tracker.markRoomDisconnected(room)
            unsupportedRooms.remove(room)
            return
        }
        guard started else { return }
        if let snapshot = cachedSnapshot {
            reportIfNeeded(roomName: room, snapshot: snapshot, now: Date())
        } else if let manager = coarseManager, Self.isAuthorized(manager.authorizationStatus) {
            manager.startUpdatingLocation()
        }
    }

    // MARK: - 权限与粗定位更新

    fileprivate func handleAuthChange(_ status: CLAuthorizationStatus) {
        guard let manager = coarseManager else { return }
        CCDiagLog.shared.write("CCLoc", "定位权限变更 status=\(Self.statusLabel(status))")
        applyAuthorization(status, manager: manager)
    }

    private func applyAuthorization(_ status: CLAuthorizationStatus, manager: CLLocationManager) {
        if Self.isAuthorized(status) {
            manager.startUpdatingLocation()
        } else if status == .notDetermined {
            if !requestedAuthOnStart {
                requestedAuthOnStart = true
                manager.requestWhenInUseAuthorization()
            }
        } else {
            // 用户关掉权限就不报，也不弹窗骚扰
            manager.stopUpdatingLocation()
            CCDiagLog.shared.write("CCLoc", "定位权限未开启（\(Self.statusLabel(status))），自动上报静默跳过")
        }
    }

    fileprivate func handleCoarseError(_ desc: String) {
        CCDiagLog.shared.write("CCLoc", "粗定位回调错误：\(desc)")
    }

    private func handleTimeZoneChanged() {
        let tz = TimeZone.current.identifier
        CCDiagLog.shared.write("CCLoc", "系统时区变更 tz=\(tz)")
        if let prev = cachedSnapshot {
            let updated = CCLocationRules.Snapshot(coord: prev.coord, name: prev.name, tz: tz)
            cachedSnapshot = updated
            reportAllEligibleRooms(snapshot: updated, now: Date())
        } else {
            let fallback = CCLocationRules.Snapshot(coord: .init(lat: 0, lng: 0), name: "", tz: tz)
            reportAllEligibleRooms(snapshot: fallback, now: Date())
        }
    }

    fileprivate func handleCoarseLocation(_ location: CLLocation) {
        let now = Date()
        let coord = CCLocationRules.Coordinate(lat: location.coordinate.latitude, lng: location.coordinate.longitude)
        let tz = TimeZone.current.identifier

        if !CCLocationRules.shouldGeocode(coord: coord,
                                          tz: tz,
                                          lastCoord: lastGeocodedCoord,
                                          lastAt: lastGeocodedAt,
                                          lastTZ: lastGeocodedTZ,
                                          now: now)
        {
            if let existing = cachedSnapshot {
                reportAllEligibleRooms(snapshot: existing, now: now)
            }
            return
        }

        guard !geocoding else { return }
        geocoding = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.geocoding = false }
            let parts = await Self.reverseGeocode(location)
            let name = parts.map { CCLocationRules.formatCoarseName($0) } ?? ""
            let snapshot: CCLocationRules.Snapshot
            if !name.isEmpty {
                self.lastGeocodedCoord = coord
                self.lastGeocodedAt = now
                self.lastGeocodedTZ = tz
                snapshot = CCLocationRules.Snapshot(coord: coord, name: name, tz: tz)
                self.cachedSnapshot = snapshot
                CCDiagLog.shared.write("CCLoc", "粗定位更新 name=\(name) tz=\(tz)")
            } else if let prev = self.cachedSnapshot, prev.tz != tz {
                snapshot = CCLocationRules.Snapshot(coord: coord, name: prev.name, tz: tz)
                self.cachedSnapshot = snapshot
                CCDiagLog.shared.write("CCLoc", "反向地理编码失败，沿用旧地名上报新时区 name=\(prev.name) tz=\(tz)")
            } else {
                // 编码失败时只报时区（不记录 lastGeocodedCoord，下一次定位重试编码）
                snapshot = CCLocationRules.Snapshot(coord: coord, name: "", tz: tz)
                CCDiagLog.shared.write("CCLoc", "反向地理编码失败，仅上报时区 tz=\(tz)")
            }
            self.reportAllEligibleRooms(snapshot: snapshot, now: Date())
        }
    }

    // MARK: - RPC cc.loc 上报

    private func reportAllEligibleRooms(snapshot: CCLocationRules.Snapshot, now: Date) {
        guard let rooms else { return }
        for slot in rooms.slots {
            reportIfNeeded(roomName: slot.name, snapshot: snapshot, now: now)
        }
    }

    private func reportIfNeeded(roomName: String, snapshot: CCLocationRules.Snapshot, now: Date) {
        guard !inFlightRooms.contains(roomName), !unsupportedRooms.contains(roomName) else { return }
        guard let slot = rooms?.slots.first(where: { $0.name == roomName }) else { return }
        let room = slot.session.room
        let target = Participant.Identity(from: CCVoiceNoteRules.speakerIdentity(room: roomName))
        guard room.connectionState == .connected, room.remoteParticipants[target] != nil else { return }

        let decision = tracker.evaluate(room: roomName, snapshot: snapshot, now: now)
        guard decision.shouldReport, let reason = decision.reason else { return }

        inFlightRooms.insert(roomName)
        sendReport(roomName: roomName, room: room, target: target, snapshot: snapshot, reason: reason, attempt: 0)
    }

    private func sendReport(roomName: String,
                            room: Room,
                            target: Participant.Identity,
                            snapshot: CCLocationRules.Snapshot,
                            reason: CCLocationRules.ReportReason,
                            attempt: Int)
    {
        let payload = CCLocationRules.encodePayload(name: snapshot.name, tz: snapshot.tz)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                CCPowerCount.rpc(roomName, CCLocationRules.rpcMethod)
                let raw = try await room.localParticipant.performRpc(
                    destinationIdentity: target,
                    method: CCLocationRules.rpcMethod,
                    payload: payload,
                    responseTimeout: 8
                )
                let reply = CCLocationRules.parseReply(raw)
                if reply.ok {
                    self.tracker.recordReported(room: roomName, snapshot: snapshot, now: Date())
                    self.inFlightRooms.remove(roomName)
                    CCDiagLog.shared.write("CCLoc", "\(roomName) 上报成功 reason=\(reason.rawValue) name=\(snapshot.name) tz=\(snapshot.tz)")
                    return
                }
                let errText = reply.error ?? "ok=false"
                CCDiagLog.shared.write("CCLoc", "\(roomName) 上报被拒 attempt=\(attempt + 1) err=\(errText) name=\(snapshot.name) tz=\(snapshot.tz)")
                self.scheduleRetryIfAllowed(roomName: roomName, room: room, target: target, snapshot: snapshot,
                                            reason: reason, attempt: attempt, unsupported: false)
            } catch {
                let unsupported = Self.isUnsupportedRpcMethod(error)
                if unsupported {
                    self.unsupportedRooms.insert(roomName)
                }
                CCDiagLog.shared.write("CCLoc", "\(roomName) 上报异常 attempt=\(attempt + 1)\(unsupported ? " (服务端不支持)" : "") err=\(CCDiagLog.describe(error)) name=\(snapshot.name) tz=\(snapshot.tz)")
                self.scheduleRetryIfAllowed(roomName: roomName, room: room, target: target, snapshot: snapshot,
                                            reason: reason, attempt: attempt, unsupported: unsupported)
            }
        }
    }

    private func scheduleRetryIfAllowed(roomName: String,
                                        room: Room,
                                        target: Participant.Identity,
                                        snapshot: CCLocationRules.Snapshot,
                                        reason: CCLocationRules.ReportReason,
                                        attempt: Int,
                                        unsupported: Bool)
    {
        guard CCLocationRules.shouldRetry(attempt: attempt, isUnsupportedMethod: unsupported) else {
            inFlightRooms.remove(roomName)
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            guard room.connectionState == .connected, room.remoteParticipants[target] != nil else {
                self.inFlightRooms.remove(roomName)
                return
            }
            self.sendReport(roomName: roomName, room: room, target: target, snapshot: snapshot,
                            reason: reason, attempt: attempt + 1)
        }
    }

    // MARK: - 一次性高精度定位（加号菜单「发送位置」）

    /// 取一次高精度当前位置并反向地理编码，供确认弹窗展示。
    func fetchCurrentLocationForShare() async throws -> ShareResult {
        activeOneShot?.cancel()
        let fetcher = OneShotFetcher()
        activeOneShot = fetcher
        defer {
            if activeOneShot === fetcher { activeOneShot = nil }
        }
        let location = try await fetcher.fetch(timeoutSeconds: 12)
        let parts = await Self.reverseGeocode(location)
        let shareName = parts.map { CCLocationRules.formatShareName($0) } ?? "当前位置"
        let lat = location.coordinate.latitude
        let lng = location.coordinate.longitude
        let message = CCLocationRules.formatShareMessage(name: shareName, lat: lat, lng: lng)
        CCDiagLog.shared.write("CCLoc", "手动获取位置完成 name=\(shareName) tz=\(TimeZone.current.identifier)")
        return ShareResult(name: shareName, lat: lat, lng: lng, message: message)
    }

    func cancelShareFetch() {
        activeOneShot?.cancel()
        activeOneShot = nil
    }

    // MARK: - 反向地理编码 & 辅助

    private static func reverseGeocode(_ location: CLLocation) async -> CCLocationRules.PlacemarkParts? {
        let geocoder = CLGeocoder()
        guard let placemark = try? await geocoder.reverseGeocodeLocation(location).first else {
            return nil
        }
        return CCLocationRules.PlacemarkParts(
            administrativeArea: placemark.administrativeArea,
            subAdministrativeArea: placemark.subAdministrativeArea,
            locality: placemark.locality,
            subLocality: placemark.subLocality,
            areasOfInterest: placemark.areasOfInterest ?? [],
            name: placemark.name,
            thoroughfare: placemark.thoroughfare,
            subThoroughfare: placemark.subThoroughfare
        )
    }

    private static func isUnsupportedRpcMethod(_ error: Error) -> Bool {
        if let rpcError = error as? RpcError {
            return rpcError.code == RpcError.BuiltInError.unsupportedMethod.code
        }
        return String(describing: error).contains("1400")
    }

    fileprivate nonisolated static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        #if os(iOS)
            return status == .authorizedWhenInUse || status == .authorizedAlways
        #elseif os(macOS)
            return status == .authorizedAlways || status == .authorized
        #else
            return false
        #endif
    }

    fileprivate nonisolated static func statusLabel(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorizedAlways: return "authorizedAlways"
        #if os(iOS)
            case .authorizedWhenInUse: return "authorizedWhenInUse"
        #endif
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }
}

// MARK: - 粗定位代理（显式 nonisolated，杜绝 Swift 6 主线程隔离陷阱）

private final class CoarseDelegateProxy: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    nonisolated override init() {
        super.init()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            CCLocationManager.shared.handleAuthChange(status)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            CCLocationManager.shared.handleCoarseLocation(loc)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let desc = error.localizedDescription
        Task { @MainActor in
            CCLocationManager.shared.handleCoarseError(desc)
        }
    }
}

// MARK: - 一次性高精度定位请求器（delegate 方法显式 nonisolated，状态全在 MainActor）

private final class OneShotFetcher: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<CLLocation, Error>?
    private var manager: CLLocationManager?
    private var timeoutTask: Task<Void, Never>?
    private var finished = false

    @MainActor
    func fetch(timeoutSeconds: Double) async throws -> CLLocation {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            finished = false

            let mgr = CLLocationManager()
            mgr.desiredAccuracy = kCLLocationAccuracyBest
            mgr.delegate = self
            manager = mgr

            let status = mgr.authorizationStatus
            if status == .denied || status == .restricted {
                finishOnMain(with: .failure(CCLocationManager.ShareError.permissionDenied))
                return
            }

            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                self?.finishOnMain(with: .failure(CCLocationManager.ShareError.timeout))
            }

            if CCLocationManager.isAuthorized(status) {
                mgr.requestLocation()
            } else {
                mgr.requestWhenInUseAuthorization()
            }
        }
    }

    @MainActor
    func cancel() {
        finishOnMain(with: .failure(CancellationError()))
    }

    @MainActor
    private func handleAuthOnMain(_ status: CLAuthorizationStatus) {
        guard !finished else { return }
        if status == .denied || status == .restricted {
            finishOnMain(with: .failure(CCLocationManager.ShareError.permissionDenied))
        } else if CCLocationManager.isAuthorized(status) {
            manager?.requestLocation()
        }
    }

    @MainActor
    private func finishOnMain(with result: Result<CLLocation, Error>) {
        guard !finished else { return }
        finished = true
        let cont = continuation
        continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        manager?.stopUpdatingLocation()
        manager?.delegate = nil
        manager = nil
        cont?.resume(with: result)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.handleAuthOnMain(status)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.finishOnMain(with: .success(loc))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let mapped: CCLocationManager.ShareError = if let clErr = error as? CLError, clErr.code == .denied {
            .permissionDenied
        } else {
            .failed(error.localizedDescription)
        }
        Task { @MainActor in
            self.finishOnMain(with: .failure(mapped))
        }
    }
}

// MARK: - 「发送位置」发送前确认弹窗（iOS + macOS 共用）

struct CCLocationShareSheet: View {
    let onSend: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case loading
        case ready(CCLocationManager.ShareResult)
        case failed(String)
    }

    @State private var phase: Phase = .loading

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "location.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(CCChatLook.brand)
                Text(verbatim: "发送当前位置")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.fg0)
                Spacer()
            }

            switch phase {
            case .loading:
                VStack(spacing: 12) {
                    ProgressView()
                    Text(verbatim: "正在获取当前位置…")
                        .font(.system(size: 14))
                        .foregroundStyle(.fg2)
                }
                .frame(maxWidth: .infinity, minHeight: 88)

                HStack {
                    Spacer()
                    Button("取消") {
                        CCLocationManager.shared.cancelShareFetch()
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                }

            case let .ready(result):
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: result.name)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.fg0)
                        .lineLimit(2)
                    Text(verbatim: String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), result.lat, result.lng))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.fg2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CCChatLook.theirs))

                HStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Text(verbatim: "取消")
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        onSend(result.message)
                        dismiss()
                    } label: {
                        Text(verbatim: "发送")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CCChatLook.brand))
                    }
                    .buttonStyle(.plain)
                }

            case let .failed(msg):
                Text(verbatim: msg)
                    .font(.system(size: 14))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)

                HStack(spacing: 12) {
                    Button("取消") { dismiss() }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("重试") { loadLocation() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        #if os(macOS)
            .frame(width: 340)
        #else
            .presentationDetents([.height(240)])
        #endif
            .onAppear { loadLocation() }
            .onDisappear { CCLocationManager.shared.cancelShareFetch() }
    }

    private func loadLocation() {
        phase = .loading
        Task { @MainActor in
            do {
                let res = try await CCLocationManager.shared.fetchCurrentLocationForShare()
                phase = .ready(res)
            } catch is CancellationError {
                // 用户取消关闭，不覆盖状态
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

#endif
