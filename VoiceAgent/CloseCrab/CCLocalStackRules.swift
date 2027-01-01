import Foundation

/// 本机一键版 CloseCrab 发现与密钥解析的纯规则（只依赖 Foundation，离线可测）。
/// 接口约定见 CloseCrab `docs/local-mac-stack.md`「给 App 的接口」。
nonisolated enum CCLocalStackRules {
    static let defaultInfoURL = "http://127.0.0.1:17880/api/local/info"
    static let probeTimeout: TimeInterval = 1.0
    static let roomsTimeout: TimeInterval = 2.0
    static let homeRelativeEntitlementPath = "/.closecrab-local/"

    struct Info: Equatable, Sendable {
        let version: Int
        let name: String
        let room: String
        let displayName: String
        let avatar: String?
        let registered: Bool
        let online: Bool?
        let ready: Bool?
        let wsUrl: String
        let tokenBaseUrl: String
        let secretFile: String
        let at: Int64?
    }

    enum SecretSource: Equatable, Sendable {
        case file(String)
        case manual
        case missing(String?)
    }

    private struct RawInfo: Decodable {
        let local: Bool?
        let version: Int?
        let name: String?
        let room: String?
        let displayName: String?
        let avatar: String?
        let registered: Bool?
        let online: Bool?
        let ready: Bool?
        let wsUrl: String?
        let tokenBaseUrl: String?
        let secretFile: String?
        let at: Int64?

        private enum CodingKeys: String, CodingKey {
            case local, version, name, room, avatar, registered, online, ready, wsUrl, tokenBaseUrl, secretFile, at
            case displayName = "display_name"
        }
    }

    static func parseInfo(_ data: Data) -> Info? {
        guard let raw = try? JSONDecoder().decode(RawInfo.self, from: data),
              raw.local == true,
              let name = trimmedNonEmpty(raw.name),
              let room = trimmedNonEmpty(raw.room),
              let wsUrl = trimmedNonEmpty(raw.wsUrl),
              let tokenBaseUrl = trimmedNonEmpty(raw.tokenBaseUrl),
              isLoopbackURL(tokenBaseUrl),
              isLoopbackURL(wsUrl)
        else { return nil }

        let displayName = trimmedNonEmpty(raw.displayName) ?? name
        let avatar = trimmedNonEmpty(raw.avatar)
        let secretFile = trimmedNonEmpty(raw.secretFile) ?? ""
        return Info(
            version: raw.version ?? 1,
            name: name,
            room: room,
            displayName: displayName,
            avatar: avatar,
            registered: raw.registered ?? false,
            online: raw.online,
            ready: raw.ready,
            wsUrl: wsUrl,
            tokenBaseUrl: tokenBaseUrl,
            secretFile: secretFile,
            at: raw.at
        )
    }

    static func isLoopbackHost(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return h == "127.0.0.1" || h == "localhost" || h == "::1"
    }

    static func isLoopbackURL(_ raw: String) -> Bool {
        guard let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss",
              let host = comps.host
        else { return false }
        return isLoopbackHost(host)
    }

    /// 用调用方提供的真实主目录（macOS 上来自 `getpwuid`，而非沙箱容器的 `NSHomeDirectory()`）展开 `~`。
    static func expandTilde(_ raw: String, home: String) -> String? {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        if path == "~" || path.hasPrefix("~/") {
            let trimmedHome = home.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHome.isEmpty else { return nil }
            let base = (trimmedHome.count > 1 && trimmedHome.hasSuffix("/"))
                ? String(trimmedHome.dropLast())
                : trimmedHome
            return path == "~" ? base : base + String(path.dropFirst(1))
        }
        return path.hasPrefix("/") ? path : nil
    }

    /// 优先使用 `secretFile` 里的密钥（套件重建后自动跟进）；读不到时退回设置页手动粘贴的兜底密钥。
    static func resolveSecret(
        fileContent: String?,
        filePath: String?,
        fileError: String?,
        manual: String?
    ) -> (secret: String, source: SecretSource) {
        if let file = trimmedNonEmpty(fileContent) {
            return (file, .file(filePath ?? ""))
        }
        if let fallback = trimmedNonEmpty(manual) {
            return (fallback, .manual)
        }
        return ("", .missing(trimmedNonEmpty(fileError)))
    }

    /// 本地房间名与线上房间名单撞名时不自动注入，避免覆盖线上会话与本地存储。
    static func activeRoomName(info: Info?, onlineRooms: Set<String>) -> (room: String?, collision: Bool) {
        guard let info else { return (nil, false) }
        if onlineRooms.contains(info.room) { return (nil, true) }
        return (info.room, false)
    }

    static func mergeWant(online: [String], localRoom: String?) -> [String] {
        guard let localRoom, !localRoom.isEmpty, !online.contains(localRoom) else { return online }
        return online + [localRoom]
    }

    private static func trimmedNonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
