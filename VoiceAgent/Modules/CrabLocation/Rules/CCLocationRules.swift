import Foundation

/// App 位置功能的纯逻辑规则（粗略位置上报 `cc.loc` ＋ 加号菜单「发送位置」文案）。
///
/// 零 UI / CoreLocation / LiveKit 依赖，可直接 `cat VoiceAgent/Modules/CrabLocation/Rules/CCLocationRules.swift Tests/CCLocationTests.swift | xcrun swift -` 离线单测。
enum CCLocationRules {
    /// 服务端注册的 RPC 方法名（CloseCrab 4dd31a5，跨端接口表 `cc.loc`）。
    static let rpcMethod = "cc.loc"
    /// 移动超过此距离（米）触发粗略位置上报。
    static let moveThresholdMeters: Double = 500
    /// 定期复报最小间隔（秒，30 分钟）；到期且位置有变化才报。
    static let periodicIntervalSec: TimeInterval = 30 * 60
    /// 定期复报判「位置有变化」的最小位移（米），避免静止 GPS/Wi-Fi 微漂移。
    static let periodicMoveToleranceMeters: Double = 10
    /// 粗略地名上限（字数，跟服务端 `_parse_loc` 对齐）。
    static let maxNameLength = 60
    /// RPC 失败最多重试次数（1 ＝ 首次失败后重试一次，不刷屏）。
    static let maxRetries = 1

    struct Coordinate: Equatable, Sendable {
        let lat: Double
        let lng: Double
    }

    /// 从 `CLPlacemark` 抽出来的纯文本字段，方便单测覆盖各地格式。
    struct PlacemarkParts: Equatable, Sendable {
        var administrativeArea: String?
        var subAdministrativeArea: String?
        var locality: String?
        var subLocality: String?
        var areasOfInterest: [String]
        var name: String?
        var thoroughfare: String?
        var subThoroughfare: String?

        init(administrativeArea: String? = nil,
             subAdministrativeArea: String? = nil,
             locality: String? = nil,
             subLocality: String? = nil,
             areasOfInterest: [String] = [],
             name: String? = nil,
             thoroughfare: String? = nil,
             subThoroughfare: String? = nil)
        {
            self.administrativeArea = administrativeArea
            self.subAdministrativeArea = subAdministrativeArea
            self.locality = locality
            self.subLocality = subLocality
            self.areasOfInterest = areasOfInterest
            self.name = name
            self.thoroughfare = thoroughfare
            self.subThoroughfare = subThoroughfare
        }
    }

    struct Snapshot: Equatable, Sendable {
        let coord: Coordinate
        let name: String
        let tz: String
    }

    enum ReportReason: String, Equatable, Sendable {
        case coldStart = "cold_start"
        case roomConnected = "room_connected"
        case moved = "moved"
        case periodic = "periodic"
        case timezoneChanged = "tz_changed"
    }

    struct ReportDecision: Equatable, Sendable {
        let shouldReport: Bool
        let reason: ReportReason?

        static let skip = ReportDecision(shouldReport: false, reason: nil)
    }

    struct RpcReply: Equatable, Sendable {
        let ok: Bool
        let error: String?
    }

    // MARK: - 距离（Haversine，纯 Foundation）

    /// 两点间球面距离（米）。
    static func distanceMeters(_ a: Coordinate, _ b: Coordinate) -> Double {
        let earthRadius = 6_371_000.0
        let dLat = (b.lat - a.lat) * .pi / 180.0
        let dLng = (b.lng - a.lng) * .pi / 180.0
        let lat1 = a.lat * .pi / 180.0
        let lat2 = b.lat * .pi / 180.0
        let sinLat = sin(dLat / 2.0)
        let sinLng = sin(dLng / 2.0)
        let h = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLng * sinLng
        let clamped = min(1.0, max(0.0, h))
        return 2.0 * earthRadius * asin(sqrt(clamped))
    }

    // MARK: - 地名格式化

    /// 粗略地名：取「区 + 地点名」级别（如「西贡 桥咀洲」），≤60 字，**不带门牌号**。
    static func formatCoarseName(_ parts: PlacemarkParts) -> String {
        let admin = clean(parts.administrativeArea)
        let subAdmin = clean(parts.subAdministrativeArea)
        let locality = clean(parts.locality)
        let subLocality = clean(parts.subLocality)
        let thoroughfare = clean(parts.thoroughfare)
        let subThoroughfare = clean(parts.subThoroughfare)

        // 1. 选区 / 城市作为主干
        let district = subLocality ?? subAdmin ?? locality ?? admin

        // 2. 选地标 / 地点名（排除门牌号、纯街道名）
        var place: String?
        for aoi in parts.areasOfInterest {
            guard let c = clean(aoi),
                  !looksLikeDoorAddress(c, thoroughfare: thoroughfare, subThoroughfare: subThoroughfare),
                  !isRedundant(c, against: district)
            else { continue }
            place = c
            break
        }
        if place == nil, let rawName = clean(parts.name) {
            let isStreetOnly = thoroughfare.map { rawName.caseInsensitiveCompare($0) == .orderedSame } ?? false
            if !isStreetOnly,
               !looksLikeDoorAddress(rawName, thoroughfare: thoroughfare, subThoroughfare: subThoroughfare),
               !isRedundant(rawName, against: district),
               !isRedundant(rawName, against: locality),
               !isRedundant(rawName, against: admin)
            {
                place = rawName
            }
        }

        // 3. 拼两段：有「区 + 地标」优先；没有地标时补上「市 + 区」
        var segments: [String] = []
        if let district, let place {
            segments = [district, place]
        } else if let subLocality {
            if let parent = locality ?? subAdmin ?? admin, !isRedundant(parent, against: subLocality) {
                segments = [parent, subLocality]
            } else {
                segments = [subLocality]
            }
        } else if let district {
            if let parent = admin, !isRedundant(parent, against: district) {
                segments = [parent, district]
            } else {
                segments = [district]
            }
        } else if let place {
            segments = [place]
        }

        return truncate(segments.joined(separator: " "), maxLength: maxNameLength)
    }

    /// 用户手动点「发送位置」确认框和消息里显示的地名（可更具体，失败回退粗略地名或「当前位置」）。
    static func formatShareName(_ parts: PlacemarkParts) -> String {
        let coarse = formatCoarseName(parts)
        let rawName = clean(parts.name)
        let district = clean(parts.subLocality) ?? clean(parts.locality) ?? clean(parts.administrativeArea)
        if let rawName, !rawName.isEmpty {
            if let district, !isRedundant(district, against: rawName), !isRedundant(rawName, against: district) {
                return truncate("\(district) \(rawName)", maxLength: 80)
            }
            return truncate(rawName, maxLength: 80)
        }
        if !coarse.isEmpty { return coarse }
        return "当前位置"
    }

    /// 构造「发送位置」聊天文字消息（两行：地名 + 5 位小数经纬度 + Google Maps 链接）。
    static func formatShareMessage(name: String, lat: Double, lng: Double) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmed.isEmpty ? "当前位置" : trimmed
        let posix = Locale(identifier: "en_US_POSIX")
        let latStr = String(format: "%.5f", locale: posix, lat)
        let lngStr = String(format: "%.5f", locale: posix, lng)
        return "📍 我在：\(display)（\(latStr), \(lngStr)）\nhttps://www.google.com/maps/search/?api=1&query=\(latStr),\(lngStr)"
    }

    // MARK: - RPC 编解码与重试

    private struct RpcPayload: Encodable {
        let name: String
        let tz: String
    }

    private struct RpcReplyBody: Decodable {
        let ok: Bool?
        let error: String?
    }

    /// 构造 `cc.loc` RPC JSON 入参：只含 `name` 和 `tz`，**不含坐标**。
    static func encodePayload(name: String, tz: String) -> String {
        let safeName = truncate(name.trimmingCharacters(in: .whitespacesAndNewlines), maxLength: maxNameLength)
        let safeTZ = tz.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(RpcPayload(name: safeName, tz: safeTZ)),
              let s = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return s
    }

    /// 解析 `cc.loc` 回包 `{ok:true}` / `{ok:false,error}`。
    static func parseReply(_ raw: String) -> RpcReply {
        guard let data = raw.data(using: .utf8),
              let body = try? JSONDecoder().decode(RpcReplyBody.self, from: data)
        else {
            return RpcReply(ok: false, error: "invalid_json")
        }
        return RpcReply(ok: body.ok == true, error: body.error)
    }

    /// 失败是否继续重试：`attempt` 从 0 开始；老服务端不支持方法（1400）不重试。
    static func shouldRetry(attempt: Int, isUnsupportedMethod: Bool) -> Bool {
        !isUnsupportedMethod && attempt < maxRetries
    }

    // MARK: - 反向地理编码节流

    /// 是否需要重新调 `CLGeocoder`（避免每次微小回调都请求苹果地理编码服务）。
    static func shouldGeocode(coord: Coordinate,
                              tz: String,
                              lastCoord: Coordinate?,
                              lastAt: Date?,
                              lastTZ: String?,
                              now: Date) -> Bool
    {
        guard let lastCoord, let lastAt else { return true }
        if lastTZ != tz { return true }
        let dist = distanceMeters(coord, lastCoord)
        if dist >= moveThresholdMeters { return true }
        if now.timeIntervalSince(lastAt) >= periodicIntervalSec, dist >= periodicMoveToleranceMeters {
            return true
        }
        return false
    }

    // MARK: - 上报触发器（按房间独立追踪）

    struct RoomReportState: Equatable, Sendable {
        let lastCoord: Coordinate
        let lastName: String
        let lastTZ: String
        let lastReportedAt: Date
    }

    struct ReportTracker: Sendable {
        private(set) var states: [String: RoomReportState] = [:]
        private var hasEverReported = false

        init() {}

        /// 判断当前是否需要向指定房间发 `cc.loc`。
        func evaluate(room: String, snapshot: Snapshot, now: Date) -> ReportDecision {
            // 既没有地名也没有时区时不发空包
            let hasContent = !snapshot.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !snapshot.tz.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasContent else { return .skip }

            guard let prev = states[room] else {
                return ReportDecision(shouldReport: true, reason: hasEverReported ? .roomConnected : .coldStart)
            }
            if snapshot.tz != prev.lastTZ {
                return ReportDecision(shouldReport: true, reason: .timezoneChanged)
            }
            let dist = CCLocationRules.distanceMeters(snapshot.coord, prev.lastCoord)
            if dist >= CCLocationRules.moveThresholdMeters {
                return ReportDecision(shouldReport: true, reason: .moved)
            }
            let elapsed = now.timeIntervalSince(prev.lastReportedAt)
            if elapsed >= CCLocationRules.periodicIntervalSec {
                let locationChanged = dist >= CCLocationRules.periodicMoveToleranceMeters
                    || (!snapshot.name.isEmpty && snapshot.name != prev.lastName)
                if locationChanged {
                    return ReportDecision(shouldReport: true, reason: .periodic)
                }
            }
            return .skip
        }

        /// 上报成功后登记该房间状态。
        mutating func recordReported(room: String, snapshot: Snapshot, now: Date) {
            hasEverReported = true
            states[room] = RoomReportState(lastCoord: snapshot.coord,
                                           lastName: snapshot.name,
                                           lastTZ: snapshot.tz,
                                           lastReportedAt: now)
        }

        /// 房间断开或 bot 离开后清掉状态，重连回来后补报一次。
        mutating func markRoomDisconnected(_ room: String) {
            states.removeValue(forKey: room)
        }
    }

    // MARK: - 内部字符串工具

    private static func clean(_ s: String?) -> String? {
        guard let s else { return nil }
        let collapsed = s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func truncate(_ s: String, maxLength: Int) -> String {
        guard s.count > maxLength else { return s }
        return String(s.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isRedundant(_ candidate: String, against existing: String?) -> Bool {
        guard let existing, !existing.isEmpty else { return false }
        let a = candidate.lowercased()
        let b = existing.lowercased()
        return a == b || b.contains(a) || a.contains(b)
    }

    /// 识别带门牌号的地址（中英文常见格式），粗略地名里一律剔除。
    static func looksLikeDoorAddress(_ s: String, thoroughfare: String?, subThoroughfare: String?) -> Bool {
        if let st = subThoroughfare, !st.isEmpty, s.localizedCaseInsensitiveContains(st) {
            return true
        }
        // 纯数字或邮编
        if s.range(of: #"^\d[\d\s-]*$"#, options: .regularExpression) != nil {
            return true
        }
        // 中文门牌号：数字 + 号/弄/栋/幢/座/室/楼/层/单元
        if s.range(of: #"\d+\s*[号號弄栋棟幢座室楼樓层層]"#, options: .regularExpression) != nil {
            return true
        }
        if s.range(of: #"\d+\s*单元"#, options: .regularExpression) != nil {
            return true
        }
        // 英文门牌号：开头数字（如 "123 Main St"、"45A Queen's Rd"）或 "#12"
        if s.range(of: #"^\d+[A-Za-z]?(-?\d+)?\s+"#, options: .regularExpression) != nil {
            return true
        }
        if s.range(of: #"#\s*\d+"#, options: .regularExpression) != nil {
            return true
        }
        // 含街道名且带数字
        if let th = thoroughfare, !th.isEmpty, s.localizedCaseInsensitiveContains(th),
           s.range(of: #"\d"#, options: .regularExpression) != nil
        {
            return true
        }
        return false
    }
}
