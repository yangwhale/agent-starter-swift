import Observation
import Foundation
import SwiftUI

/// 一个房间（＝一个 bot）在目录里的样子。
///
/// `online` / `ready` 是**三态**：`nil` 表示服务端没查到 SFU，不是「不在线」。
/// 把「不知道」画成「离线」会让人以为 bot 挂了，实际只是管理接口抽风 ——
/// 这种误导比不显示状态更糟。
struct CCRoom: Identifiable, Equatable, Decodable {
    let name: String
    let online: Bool?
    let ready: Bool?
    let participants: Int?
    /// 名片（2026-12-20，见 `CCBotProfileRules`）：服务端注册的显示名，没有是 nil。
    let displayName: String?
    /// 服务端头像 emoji。**`.unknown` ＝ 这一项没有 `avatar` 键**（老签发服务），跟「服务端说没设」（`.none`）分开。
    let avatar: CCBotProfileRules.ServerAvatar
    /// 服务端 TTS 音色。**`.unknown` ＝ 这一项没有 `voice` 键**（老签发服务），不覆盖本机缓存。
    let voice: CCBotProfileRules.ServerVoice
    /// 服务端多媒体讲课模式开关。**`.unknown` ＝ 这一项没有 `lecture_media` 键**（老签发服务），不覆盖本机缓存。
    let lectureMedia: CCBotProfileRules.ServerLectureMedia

    var id: String { name }

    init(name: String, online: Bool? = nil, ready: Bool? = nil, participants: Int? = nil,
         displayName: String? = nil, avatar: CCBotProfileRules.ServerAvatar = .unknown,
         voice: CCBotProfileRules.ServerVoice = .unknown,
         lectureMedia: CCBotProfileRules.ServerLectureMedia = .unknown) {
        self.name = name
        self.online = online
        self.ready = ready
        self.participants = participants
        self.displayName = displayName
        self.avatar = avatar
        self.voice = voice
        self.lectureMedia = lectureMedia
    }

    private enum CodingKeys: String, CodingKey {
        case name, online, ready, participants
        case displayName = "display_name"
        case avatar, voice
        case lectureMedia = "lecture_media"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        online = try c.decodeIfPresent(Bool.self, forKey: .online)
        ready = try c.decodeIfPresent(Bool.self, forKey: .ready)
        participants = try c.decodeIfPresent(Int.self, forKey: .participants)
        displayName = try? c.decodeIfPresent(String.self, forKey: .displayName)
        if !c.contains(.avatar) {
            avatar = .unknown
        } else if let s = (try? c.decodeIfPresent(String.self, forKey: .avatar))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            avatar = .emoji(s)
        } else {
            avatar = .none
        }
        if !c.contains(.voice) {
            voice = .unknown
        } else if let s = (try? c.decodeIfPresent(String.self, forKey: .voice))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            voice = .name(s)
        } else {
            voice = .none
        }
        if !c.contains(.lectureMedia) {
            lectureMedia = .unknown
        } else if let b = try? c.decodeIfPresent(Bool.self, forKey: .lectureMedia) {
            lectureMedia = .value(b)
        } else {
            lectureMedia = .unset
        }
    }

    var profile: CCBotProfileRules.ServerRoom {
        .init(name: name, displayName: displayName, avatar: avatar, voice: voice, lectureMedia: lectureMedia)
    }
}

/// 房间列表从服务端来，不在每台设备上手写。
///
/// 以前列表是设置页里一串逗号分隔的文本 —— 加一个 bot 就得把六台设备挨个改一遍，
/// 而且改错了要到点连接那一刻才报 400。现在问 `/api/rooms`，那边跟 `/api/token`
/// 共用同一份 `ALLOWED_ROOMS`，所以「列得出来」和「换得到 token」不可能对不上。
///
/// 本地仍然留一份上次拿到的名单（存在 `CCStore.roomsCSV`），只当缓存用：
/// 冷启动、飞行模式下界面不至于空着。**它不是第二份真理** —— 每次拉取成功都整份覆盖。
@MainActor
@Observable
final class CCRoomDirectory {
    static let shared = CCRoomDirectory()

    private(set) var rooms: [CCRoom]
    private(set) var isRefreshing = false
    /// 上次拉取的错误。留着显示给人看，而不是默默退回缓存 ——
    /// 「列表是旧的」和「列表是新的」长得一模一样，不说没人知道。
    private(set) var lastError: String?
    private(set) var lastErrorRequiresRepairing = false

    /// 房间名 → 服务端注册的显示名（`CCBotName.display` 读它）。缓存在本机，冷启动 / 断网时照样显示中文名。
    /// 一次都没从新签发服务拿到过时是 `CCBotProfileRules.legacySeed`（过渡期垫底，别变回拼音）。
    private(set) var displayNames: [String: String]
    private static let namesKey = "cc.botDisplayNames"
    /// 房间名 → 当前 TTS 音色（来自 `/api/rooms` 的 `voice` 字段，或本机 `cc.profile.set` 成功回包）。
    private(set) var voices: [String: String]
    private static let voicesKey = "cc.botVoices"
    /// 房间名 → 多媒体讲课模式开关缓存（缺省 true，实时值优先读 LiveKit 参与者属性 `cc.lecture_media`）。
    private(set) var lectureMediaMap: [String: Bool]
    private static let lectureMediaKey = "cc.botLectureMedia"

    private init() {
        rooms = CCStore.rooms.map { CCRoom(name: $0) }
        displayNames = UserDefaults.standard.dictionary(forKey: Self.namesKey) as? [String: String]
            ?? CCBotProfileRules.legacySeed
        voices = UserDefaults.standard.dictionary(forKey: Self.voicesKey) as? [String: String] ?? [:]
        lectureMediaMap = UserDefaults.standard.dictionary(forKey: Self.lectureMediaKey) as? [String: Bool] ?? [:]
    }

    func lectureMedia(for room: String) -> Bool {
        lectureMediaMap[room] ?? true
    }

    func applyLectureMedia(_ enabled: Bool, for room: String) {
        guard lectureMediaMap[room] != enabled else { return }
        var next = lectureMediaMap
        next[room] = enabled
        lectureMediaMap = next
        UserDefaults.standard.set(next, forKey: Self.lectureMediaKey)
    }

    func applyVoice(_ voice: String, for room: String) {
        let trimmed = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (voices[room] ?? "") != trimmed else { return }
        var next = voices
        if trimmed.isEmpty { next.removeValue(forKey: room) } else { next[room] = trimmed }
        voices = next
        UserDefaults.standard.set(next, forKey: Self.voicesKey)
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        #if os(macOS)
            let localProbe = Task { await CCLocalStack.shared.probe() }
        #endif

        do {
            let url = try CCEndpoint.url(path: "/api/rooms")
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            req.cachePolicy = .reloadIgnoringLocalCacheData

            let (data, _) = try await CCEndpoint.sendOnlineSigned(req, scope: "rooms", what: "房间列表")

            let decoded = try JSONDecoder().decode(RoomsResponse.self, from: data)
            guard !decoded.rooms.isEmpty else {
                // 空名单多半是服务端 ALLOWED_ROOMS 没配好。照单全收会把界面清空，
                // 用户看到的是「一个房间都没有」，而不是「配置出问题了」。
                throw CCTokenError("服务端回了一份空名单，检查前端的 ALLOWED_ROOMS")
            }

            rooms = decoded.rooms
            lastError = nil
            lastErrorRequiresRepairing = false

            // 名片：显示名整份换成服务端的（老签发服务不认识名片时原样保留），头像交给 `CCBotProfileSync` 对齐。
            let profiles = decoded.rooms.map(\.profile)
            let names = CCBotProfileRules.mergeNames(cached: displayNames, from: profiles)
            if names != displayNames || UserDefaults.standard.object(forKey: Self.namesKey) == nil,
               CCBotProfileRules.serverKnowsProfiles(profiles) {
                displayNames = names
                UserDefaults.standard.set(names, forKey: Self.namesKey)
            }
            let mergedVoices = CCBotProfileRules.mergeVoices(cached: voices, from: profiles)
            if mergedVoices != voices {
                voices = mergedVoices
                UserDefaults.standard.set(mergedVoices, forKey: Self.voicesKey)
            }
            let mergedLecture = CCBotProfileRules.mergeLectureMedia(cached: lectureMediaMap, from: profiles)
            if mergedLecture != lectureMediaMap {
                lectureMediaMap = mergedLecture
                UserDefaults.standard.set(mergedLecture, forKey: Self.lectureMediaKey)
            }
            CCBotProfileSync.shared.didLoad(profiles)

            // 缓存整份覆盖，并顺手校一次当前选择：上次选的 bot 可能已经下架了，
            // 不校的话选择器显示空白、点连接才报「房间不允许」。
            CloseCrabConfig.shared.applyDirectory(names: decoded.rooms.map(\.name))
            #if os(macOS)
                CCLocalStack.shared.recheckCollision()
            #endif
        } catch {
            lastError = error.localizedDescription
            lastErrorRequiresRepairing = (error as? CCTokenError)?.requiresRepairing == true
        }
        #if os(macOS)
            await localProbe.value
        #endif
    }

    private struct RoomsResponse: Decodable {
        let rooms: [CCRoom]
    }
}
