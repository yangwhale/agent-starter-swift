#if os(macOS)
import Darwin
import Foundation
import Observation
import os

/// macOS 本机一键版 CloseCrab 发现与鉴权管理。
///
/// 探测 `http://127.0.0.1:17880/api/local/info`（超时 1 秒），连不上即视为本机未运行；
/// 发现后读 `secretFile`（`~` 用 `getpwuid` 展开真实主目录），读不到时退回设置页手动粘贴的兜底密钥。
/// 与线上 `CCRoomDirectory` / `CCStore.roomsCSV` / `CCStore.sharedSecret` 完全隔离。
@MainActor
@Observable
final class CCLocalStack {
    static let shared = CCLocalStack()

    nonisolated struct EndpointSnapshot: Sendable {
        let baseURL: String
        let secret: String
        let error: String?
    }

    private nonisolated struct SharedState: Sendable {
        var info: CCLocalStackRules.Info?
        var manualSecret: String = ""
        var collision: Bool = false
    }

    private nonisolated static let stateLock = OSAllocatedUnfairLock(initialState: SharedState())

    private nonisolated static let probeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = CCLocalStackRules.probeTimeout
        cfg.timeoutIntervalForResource = CCLocalStackRules.probeTimeout
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    private nonisolated static let roomsSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = CCLocalStackRules.roomsTimeout
        cfg.timeoutIntervalForResource = CCLocalStackRules.roomsTimeout
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    private(set) var info: CCLocalStackRules.Info?
    private(set) var roomEntry: CCRoom?
    private(set) var secretSource: CCLocalStackRules.SecretSource = .missing(nil)
    private(set) var isProbing = false
    private(set) var lastError: String?
    private(set) var nameCollision = false

    var manualSecret: String {
        didSet {
            let trimmed = manualSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != manualSecret {
                manualSecret = trimmed
                return
            }
            CCStore.localSecret = trimmed
            Self.stateLock.withLock { $0.manualSecret = trimmed }
            refreshSecretState()
            onSecretChanged?()
            if info != nil {
                Task { await probe() }
            }
        }
    }

    var onChanged: (() -> Void)?
    var onSecretChanged: (() -> Void)?

    @ObservationIgnored private var probeTask: Task<Void, Never>?

    private init() {
        let saved = CCStore.hasLocalSecret ? CCStore.localSecret : ""
        manualSecret = saved
        Self.stateLock.withLock { $0.manualSecret = saved }
        if !saved.isEmpty {
            secretSource = .manual
        }
    }

    // MARK: - 供 nonisolated token source 读取

    nonisolated static func realHomeDirectory() -> String {
        guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return "" }
        return String(cString: dir)
    }

    nonisolated static func readSecretFile(_ rawPath: String) -> (content: String?, expanded: String?, error: String?) {
        guard !rawPath.isEmpty else {
            return (nil, nil, "服务端未返回 secretFile")
        }
        guard let expanded = CCLocalStackRules.expandTilde(rawPath, home: realHomeDirectory()) else {
            return (nil, nil, "无法展开密钥路径：\(rawPath)")
        }
        do {
            let content = try String(contentsOfFile: expanded, encoding: .utf8)
            return (content, expanded, nil)
        } catch {
            return (nil, expanded, error.localizedDescription)
        }
    }

    /// 取票时现读密钥文件，保证套件重建后新密钥立即生效、无需重启 App。
    nonisolated static func currentEndpoint(for room: String) -> EndpointSnapshot? {
        let snap = stateLock.withLock { $0 }
        guard let info = snap.info, info.room == room, !snap.collision else { return nil }
        let file = readSecretFile(info.secretFile)
        let resolved = CCLocalStackRules.resolveSecret(
            fileContent: file.content,
            filePath: file.expanded ?? info.secretFile,
            fileError: file.error,
            manual: snap.manualSecret
        )
        let err: String?
        if resolved.secret.isEmpty {
            if case let .missing(reason?) = resolved.source {
                err = "未读取到本机密钥（\(reason)），请在设置 → 连接 → 本机服务粘贴"
            } else {
                err = "未读取到本机密钥，请在设置 → 连接 → 本机服务粘贴"
            }
        } else {
            err = nil
        }
        return EndpointSnapshot(baseURL: info.tokenBaseUrl, secret: resolved.secret, error: err)
    }

    // MARK: - 探测与状态

    func probe() async {
        if let existing = probeTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            await self.runProbe()
        }
        probeTask = task
        await task.value
        probeTask = nil
    }

    func displayName(for room: String) -> String? {
        guard let info, info.room == room, !nameCollision else { return nil }
        if let dn = roomEntry?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !dn.isEmpty {
            return dn
        }
        return info.displayName
    }

    func activeRoomName(excluding onlineRooms: Set<String>) -> String? {
        let result = CCLocalStackRules.activeRoomName(info: info, onlineRooms: onlineRooms)
        if result.collision != nameCollision {
            nameCollision = result.collision
            Self.stateLock.withLock { $0.collision = result.collision }
        }
        return result.room
    }

    func recheckCollision() {
        let onlineAll = Set(CCStore.rooms + CCRoomDirectory.shared.rooms.map(\.name))
        let prev = nameCollision
        _ = activeRoomName(excluding: onlineAll)
        if prev != nameCollision {
            onChanged?()
        }
    }

    func isRunning(room: String) -> Bool {
        info?.room == room && !nameCollision
    }

    var statusRoom: CCRoom? {
        if let roomEntry { return roomEntry }
        guard let info else { return nil }
        let av: CCBotProfileRules.ServerAvatar = info.avatar.map { .emoji($0) } ?? .unknown
        return CCRoom(
            name: info.room,
            online: info.online,
            ready: info.ready,
            participants: nil,
            displayName: info.displayName,
            avatar: av
        )
    }

    private func refreshSecretState() {
        guard let info else {
            secretSource = manualSecret.isEmpty ? .missing(nil) : .manual
            return
        }
        let file = Self.readSecretFile(info.secretFile)
        secretSource = CCLocalStackRules.resolveSecret(
            fileContent: file.content,
            filePath: file.expanded ?? info.secretFile,
            fileError: file.error,
            manual: manualSecret
        ).source
    }

    private func runProbe() async {
        isProbing = true
        defer { isProbing = false }

        let prevRoom = info?.room
        let prevCollision = nameCollision

        guard let url = URL(string: CCLocalStackRules.defaultInfoURL) else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = CCLocalStackRules.probeTimeout
        req.cachePolicy = .reloadIgnoringLocalCacheData

        let discovered: CCLocalStackRules.Info?
        do {
            let (data, response) = try await Self.probeSession.data(for: req)
            if let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) {
                discovered = CCLocalStackRules.parseInfo(data)
            } else {
                discovered = nil
            }
        } catch {
            discovered = nil
        }

        guard let discovered else {
            info = nil
            roomEntry = nil
            lastError = nil
            nameCollision = false
            secretSource = manualSecret.isEmpty ? .missing(nil) : .manual
            Self.stateLock.withLock {
                $0.info = nil
                $0.collision = false
            }
            if let prevRoom {
                CCDiagLog.shared.write("CCLocal", "本机服务已离线（原房间 \(prevRoom)）")
                onChanged?()
            }
            return
        }

        let onlineAll = Set(CCStore.rooms + CCRoomDirectory.shared.rooms.map(\.name))
        let collision = CCLocalStackRules.activeRoomName(info: discovered, onlineRooms: onlineAll).collision
        let file = Self.readSecretFile(discovered.secretFile)
        let resolved = CCLocalStackRules.resolveSecret(
            fileContent: file.content,
            filePath: file.expanded ?? discovered.secretFile,
            fileError: file.error,
            manual: manualSecret
        )

        info = discovered
        nameCollision = collision
        secretSource = resolved.source
        Self.stateLock.withLock {
            $0.info = discovered
            $0.collision = collision
        }

        if resolved.secret.isEmpty {
            roomEntry = nil
            if case let .missing(reason?) = resolved.source {
                lastError = "读不到密钥文件（\(reason)），请在设置里粘贴 scripts/local-stack.sh secret 的输出"
            } else {
                lastError = "未读取到本机密钥，请在设置里粘贴 scripts/local-stack.sh secret 的输出"
            }
            if !collision, let av = discovered.avatar {
                CCRoomIcons.shared.applyServer(av, for: discovered.room)
            }
        } else {
            do {
                let roomsURL = try CCEndpoint.url(base: discovered.tokenBaseUrl, path: "/api/rooms")
                var rreq = URLRequest(url: roomsURL)
                rreq.timeoutInterval = CCLocalStackRules.roomsTimeout
                rreq.cachePolicy = .reloadIgnoringLocalCacheData
                for (k, v) in CCEndpoint.signedHeaders(scope: "rooms", secret: resolved.secret) {
                    rreq.setValue(v, forHTTPHeaderField: k)
                }
                let (rdata, rresp) = try await Self.roomsSession.data(for: rreq)
                try CCEndpoint.checkStatus(rresp, body: rdata, what: "本机房间列表")
                let decoded = try JSONDecoder().decode(RoomsResponse.self, from: rdata)
                let entry = decoded.rooms.first(where: { $0.name == discovered.room }) ?? decoded.rooms.first
                roomEntry = entry
                lastError = nil
                if !collision, let entry {
                    CCBotProfileSync.shared.didLoad([entry.profile])
                    if case let .name(v) = entry.voice {
                        CCRoomDirectory.shared.applyVoice(v, for: entry.name)
                    }
                    if case let .value(b) = entry.lectureMedia {
                        CCRoomDirectory.shared.applyLectureMedia(b, for: entry.name)
                    }
                } else if !collision, let av = discovered.avatar {
                    CCRoomIcons.shared.applyServer(av, for: discovered.room)
                }
            } catch {
                roomEntry = nil
                lastError = error.localizedDescription
                if !collision, let av = discovered.avatar {
                    CCRoomIcons.shared.applyServer(av, for: discovered.room)
                }
            }
        }

        if prevRoom != discovered.room || prevCollision != collision {
            CCDiagLog.shared.write("CCLocal", "发现本机服务：room=\(discovered.room) display=\(discovered.displayName) base=\(discovered.tokenBaseUrl) secret=\(secretSourceLabel(resolved.source)) collision=\(collision)")
            onChanged?()
        }
    }

    private func secretSourceLabel(_ source: CCLocalStackRules.SecretSource) -> String {
        switch source {
        case .file: "file"
        case .manual: "manual"
        case .missing: "missing"
        }
    }

    private struct RoomsResponse: Decodable {
        let rooms: [CCRoom]
    }
}
#endif
