import Foundation

/// bot 的「名片」（显示名 ＋ 头像 emoji）存服务端、所有设备一致 —— 纯规则。**只依赖 Foundation，离线可测。**
///
/// Chris 2026-12-20 20:26：「正常这东西应该注册在 Firestore 里，一个叫 bot ID / 房间 ID，一个叫显示名。
/// App 去读它，有显示名就显示显示名，不显示 ID。」20:27 头像同理：「在一端选了，另一端都不变化，这不对。」
/// 20:30 简化：头像**只做 emoji**；**不做实时通知**，App 启动、回前台、刷新房间列表时拉一次就行。
///
/// ## 数据从哪来
///
/// 主库 `bots/{bot}.display_name / .avatar` → bot 登记时抄进 LiveKit 库 `rooms/{room}` →
/// 签发服务 `/api/rooms` 每项带 `display_name`（可缺）、`avatar`（**新签发服务总带这个键**，没设是 null）。
/// 服务端文档：CloseCrab `docs/livekit-cross-end-contract.md` §5f、`closecrab/voice/bot_profile.py`。
///
/// ## 改头像
///
/// 本机立刻显示新值，同时记一条「待推」，给这个房间 bot 的嘴发 RPC `cc.profile.set`；
/// 房间没连着 / 老 bot（1400 方法不存在）就留着下次再推。别的设备下次拉名单时更新。
///
/// ## 迁移（升级后一次）
///
/// 本机设过的 emoji 记成 `ifUnset` 的待推：服务端已有头像就不改（**先到先得**，几台设备不来回覆盖），
/// 之后以服务端为准，本机只做缓存。
nonisolated enum CCBotProfileRules {
    static let rpc = "cc.profile.set"

    // MARK: - 显示名

    /// 签发服务还没带显示名时（升级过渡期：名单服务没部署 / 一次都没拉成功过）垫底用，
    /// **服务端给过一次显示名之后就不再看它**（见 `mergeNames`）。等全部设备都拉到过一次就可以删。
    static let legacySeed: [String: String] = [
        "tianmaojingling": "天猫精灵",
        "xiaoaitongxue": "小爱同学",
        "tiemu": "铁木",
        "xiaodingdang": "小叮当",
    ]

    /// 没有显示名时的写法：首字母大写（bunny → Bunny）。
    /// 只动第一个字符，不用 `capitalized` —— 那个会把 `cc-tw` 变成 `Cc-Tw`。
    static func fallbackName(_ room: String) -> String {
        guard let first = room.first else { return room }
        return first.uppercased() + room.dropFirst()
    }

    /// 显示名：服务端给了就用，没有退回首字母大写。键按房间名原样匹配，再试一次小写。
    static func display(_ room: String, names: [String: String]) -> String {
        if let n = names[room] ?? names[room.lowercased()] {
            let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return fallbackName(room)
    }

    /// `/api/rooms` 里的一项（只取名片相关的）。
    struct ServerRoom: Equatable, Sendable {
        var name: String
        var displayName: String?
        /// `.unknown` ＝ 这一项**没有 `avatar` 键**（老签发服务），不能拿来判「服务端没设」。
        var avatar: ServerAvatar
        /// `.unknown` ＝ 这一项**没有 `voice` 键**（老签发服务），不能拿来清本机音色缓存。
        var voice: ServerVoice = .unknown
        /// `.unknown` ＝ 这一项**没有 `lecture_media` 键**（老签发服务），不能拿来覆盖本机缓存。
        var lectureMedia: ServerLectureMedia = .unknown
    }

    enum ServerAvatar: Equatable, Sendable {
        case unknown
        case none
        case emoji(String)
    }

    enum ServerVoice: Equatable, Sendable {
        case unknown
        case none
        case name(String)
    }

    enum ServerLectureMedia: Equatable, Sendable {
        case unknown
        case unset
        case value(Bool)
    }

    /// 签发服务是新版（认识名片）吗：任何一项带了 `avatar` 键就算。
    static func serverKnowsProfiles(_ rooms: [ServerRoom]) -> Bool {
        rooms.contains { $0.avatar != .unknown }
    }

    /// 拉到名单后显示名缓存怎么更新。
    /// - 老签发服务（不认识名片）：原样保留缓存（含垫底那份），**不能清成拼音**。
    /// - 新签发服务：以它为准整份替换（没有显示名的房间就不在表里 ⇒ 首字母大写）。
    static func mergeNames(cached: [String: String], from rooms: [ServerRoom]) -> [String: String] {
        guard serverKnowsProfiles(rooms) else { return cached }
        var out: [String: String] = [:]
        for r in rooms {
            if let n = r.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
                out[r.name] = n
            }
        }
        return out
    }

    // MARK: - 头像

    /// 等着推上去的一次修改。`emoji` 空串 ＝ 清掉（恢复首字母）。
    struct Pending: Codable, Equatable, Sendable {
        var emoji: String
        /// 迁移用：服务端已有就不改。
        var ifUnset: Bool
    }

    /// 本机缓存要做的动作。
    enum LocalAction: Equatable, Sendable {
        case keep
        case set(String)
        case clear
    }

    /// 拉到名单后，一个房间的本机头像怎么对齐服务端。返回 `(本机动作, 待推要不要丢掉)`。
    static func reconcile(local: String?, server: ServerAvatar, pending: Pending?) -> (LocalAction, dropPending: Bool) {
        let localNorm = (local ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch server {
        case .unknown:
            // 老签发服务：什么都不知道，本机照旧。
            return (.keep, false)
        case let .emoji(s):
            if let pending {
                // 迁移推送但服务端已经有了（别的设备先推上去 / 人工填过）：用服务端的，迁移作罢。
                if pending.ifUnset { return (localNorm == s ? .keep : .set(s), true) }
                // 用户主动改的还没推上去：本机保持用户选的。服务端已经是这个值了就算推过了。
                return (.keep, pending.emoji == s)
            }
            return (localNorm == s ? .keep : .set(s), false)
        case .none:
            if let pending {
                // 清掉的意图已经达成。
                if pending.emoji.isEmpty { return (localNorm.isEmpty ? .keep : .clear, true) }
                return (.keep, false)
            }
            // 没有待推、服务端没设：本机多出来的是别的设备清掉了（或者过时缓存），跟着清。
            return (localNorm.isEmpty ? .keep : .clear, false)
        }
    }

    /// 升级后第一次：本机设过 emoji 的房间各记一条 `ifUnset` 待推。
    /// 只认房间名的键 —— 成员牌子的键是 `"房间|角色"`，「我的头像」有自己的键，都不是 bot。
    static func migration(localIcons: [String: String], excluding: Set<String>) -> [String: Pending] {
        var out: [String: Pending] = [:]
        for (key, emoji) in localIcons {
            let e = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !e.isEmpty, !key.isEmpty, !key.contains("|"), !excluding.contains(key) else { continue }
            out[key] = Pending(emoji: e, ifUnset: true)
        }
        return out
    }

    /// 这个键是不是 bot 房间（要同步的那种）。
    static func isRoomKey(_ key: String, excluding: Set<String>) -> Bool {
        !key.isEmpty && !key.contains("|") && !excluding.contains(key)
    }

    /// RPC 载荷。
    static func payload(_ p: Pending) -> String {
        var body: [String: Any] = ["v": 1, "avatar": p.emoji]
        if p.ifUnset { body["if_unset"] = true }
        guard let d = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    /// RPC 回包。
    struct Reply: Equatable, Sendable {
        var ok: Bool
        var applied: Bool
        /// 回包里的头像（nil ＝ 服务端没设）。
        var avatar: String?
        var displayName: String?
        var voice: String? = nil
        var lectureMedia: Bool? = nil
        var error: String?
    }

    static func parseReply(_ raw: String) -> Reply? {
        guard let d = raw.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let ok = o["ok"] as? Bool else { return nil }
        let prof = o["profile"] as? [String: Any] ?? [:]
        let av = (prof["avatar"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dn = (prof["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let vo = (prof["voice"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lm = prof["lecture_media"] as? Bool
        return Reply(ok: ok, applied: o["applied"] as? Bool ?? false,
                     avatar: (av?.isEmpty ?? true) ? nil : av,
                     displayName: (dn?.isEmpty ?? true) ? nil : dn,
                     voice: (vo?.isEmpty ?? true) ? nil : vo,
                     lectureMedia: lm,
                     error: o["error"] as? String)
    }

    /// 回包来了：`(本机动作, 待推要不要丢掉)`。
    /// - ok：服务端现在的值就是真相（含 if_unset 没生效时别人先推的那个），待推完成。
    /// - bad_request：这条永远推不上去（比如太长），丢掉，本机保持。
    /// - not_ready / not_app / 别的：留着下次再推。
    static func afterReply(_ r: Reply, local: String?) -> (LocalAction, dropPending: Bool) {
        let localNorm = (local ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if r.ok {
            if let a = r.avatar { return (localNorm == a ? .keep : .set(a), true) }
            return (localNorm.isEmpty ? .keep : .clear, true)
        }
        return (.keep, r.error == "bad_request")
    }

    // MARK: - 声音（TTS 音色）

    static let capVoice = "voice"
    static let capLectureMode = "lecture_mode"
    static let capLiveStage = "live_stage"
    static let lectureMediaAttr = "cc.lecture_media"
    static let voiceUnsupportedMessage = "这个 bot 还不支持换声音"
    static let lectureModeUnsupportedMessage = "这个 bot 还不支持切换多媒体讲课模式"

    /// `cc.caps` JSON 数组属性里有没有指定能力名。没有 / 解不出来 ⇒ false。
    static func hasCap(_ cap: String, capsRaw: String?) -> Bool {
        guard let raw = capsRaw, let d = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] else { return false }
        return arr.contains { ($0 as? String) == cap }
    }

    /// `cc.caps` 属性原文里有没有 `voice`。没有 / 解不出来 ⇒ false（不显示「换声音」入口）。
    static func supportsVoice(capsRaw: String?) -> Bool {
        hasCap(capVoice, capsRaw: capsRaw)
    }

    static func supportsLectureMode(capsRaw: String?) -> Bool {
        hasCap(capLectureMode, capsRaw: capsRaw)
    }

    static func supportsLiveStage(capsRaw: String?) -> Bool {
        hasCap(capLiveStage, capsRaw: capsRaw)
    }

    /// LiveKit 参与者属性 `cc.lecture_media`（`"1"` / `"0"`）。缺失或空串返回 nil（走目录缓存，缺省 true）。
    static func parseLectureMediaAttr(_ raw: String?) -> Bool? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1": true
        case "0": false
        default: nil
        }
    }

    enum LectureMediaSetResult: Equatable, Sendable {
        case applied(Bool)
        case unsupported
    }

    /// 严格 bool JSON（服务端 `clean_lecture_media` 拒绝字符串/数字）。
    static func lectureMediaPayload(_ enabled: Bool) -> String {
        #"{"lecture_media":\#(enabled ? "true" : "false"),"v":1}"#
    }

    static func parseLectureMediaSetReply(_ raw: String, requested: Bool) -> LectureMediaSetResult {
        guard let r = parseReply(raw), r.ok, r.applied else { return .unsupported }
        return .applied(r.lectureMedia ?? requested)
    }

    static func mergeLectureMedia(cached: [String: Bool], from rooms: [ServerRoom]) -> [String: Bool] {
        var out = cached
        for r in rooms {
            switch r.lectureMedia {
            case .unknown: break
            case .unset: out.removeValue(forKey: r.name)
            case let .value(v): out[r.name] = v
            }
        }
        return out
    }

    struct VoiceOption: Codable, Equatable, Identifiable, Sendable {
        var name: String
        var trait: String
        var official: String
        var id: String { name }
    }

    struct VoiceCatalog: Codable, Equatable, Sendable {
        var model: String
        var text: String
        var female: [VoiceOption]
        var male: [VoiceOption]

        static let empty = VoiceCatalog(model: "", text: "", female: [], male: [])
    }

    enum VoiceSetResult: Equatable, Sendable {
        case applied(String)
        case unsupported
    }

    static func voicePayload(_ voice: String) -> String {
        let body: [String: Any] = ["v": 1, "voice": voice.trimmingCharacters(in: .whitespacesAndNewlines)]
        guard let d = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    /// 只有 `ok == true` 且 `applied == true` 算切换成功；老服务端忽略或报 `bad_request`（`applied` 不为 true）判 `.unsupported`。
    static func parseVoiceSetReply(_ raw: String, requested: String) -> VoiceSetResult {
        guard let r = parseReply(raw), r.ok, r.applied else { return .unsupported }
        return .applied(r.voice ?? requested.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func mergeVoices(cached: [String: String], from rooms: [ServerRoom]) -> [String: String] {
        var out = cached
        for r in rooms {
            switch r.voice {
            case .unknown: break
            case .none: out.removeValue(forKey: r.name)
            case let .name(v): out[r.name] = v
            }
        }
        return out
    }

    /// 声音名区分大小写（与服务端 `closecrab/voice/voices.py` 一致）。
    static func isSameVoice(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        let lhs = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let rhs = b.trimmingCharacters(in: .whitespacesAndNewlines)
        return !lhs.isEmpty && lhs == rhs
    }

    /// 当前声音不在 18 个可选名单里（例如 `Puck`）时返回该名字，供界面展示但不可选回。
    static func unlistedCurrentVoice(current: String?, in catalog: VoiceCatalog) -> String? {
        guard let trimmed = current?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let known = catalog.female.contains { $0.name == trimmed } || catalog.male.contains { $0.name == trimmed }
        return known ? nil : trimmed
    }
}
