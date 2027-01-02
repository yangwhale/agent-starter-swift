// bot 名片（显示名 ＋ 头像 emoji）同步规则回归（Chris 2026-12-20 20:26 / 20:30）。**在 Linux 上真编真跑。**
//
// 跑法：python3 tools/run-offline-tests.py CCBotProfileRulesTests
// deps: CCBotProfileRules.swift
import Foundation

var pass = 0, fail = 0
@MainActor func check(_ name: String, _ got: some Equatable, _ want: some Equatable) {
    if "\(got)" == "\(want)" { pass += 1; print("✅ \(name)") }
    else { fail += 1; print("❌ \(name)\n     得到 \(got)\n     期望 \(want)") }
}

typealias R = CCBotProfileRules

// ── 显示名 ──────────────────────────────────────────────────────────────

check("有显示名用显示名", R.display("tiemu", names: ["tiemu": "铁木"]), "铁木")
check("没有退回首字母大写", R.display("bunny", names: [:]), "Bunny")
check("首字母大写不动后面（cc-tw 不变 Cc-Tw）", R.display("cc-tw", names: [:]), "Cc-tw")
check("显示名全空白当没有", R.display("hulk", names: ["hulk": "  "]), "Hulk")
check("显示名去两端空白", R.display("hulk", names: ["hulk": " 绿巨人 "]), "绿巨人")
check("房间名大小写不同也认（小写键）", R.display("Tiemu", names: ["tiemu": "铁木"]), "铁木")
check("空房间名原样", R.display("", names: [:]), "")
check("垫底表覆盖四个中文名", R.legacySeed.count, 4)
check("垫底表：小叮当", R.display("xiaodingdang", names: R.legacySeed), "小叮当")

let oldServer = [R.ServerRoom(name: "tiemu", displayName: nil, avatar: .unknown)]
let newServer = [R.ServerRoom(name: "tiemu", displayName: "铁木", avatar: .none),
                 R.ServerRoom(name: "jarvis", displayName: "Jarvis", avatar: .emoji("🤖")),
                 R.ServerRoom(name: "hulk", displayName: nil, avatar: .none)]
check("老签发服务：不认识名片", R.serverKnowsProfiles(oldServer), false)
check("新签发服务：认识名片", R.serverKnowsProfiles(newServer), true)
check("老签发服务：缓存（含垫底）原样保留，不变拼音",
      R.mergeNames(cached: R.legacySeed, from: oldServer) == R.legacySeed, true)
check("新签发服务：整份替换", R.mergeNames(cached: R.legacySeed, from: newServer) == ["tiemu": "铁木", "jarvis": "Jarvis"], true)
check("新签发服务：没显示名的房间不在表里（→首字母）",
      R.display("hulk", names: R.mergeNames(cached: ["hulk": "旧名"], from: newServer)), "Hulk")
check("空名单不算新签发服务（保留缓存）", R.mergeNames(cached: ["a": "甲"], from: []) == ["a": "甲"], true)

// ── 头像对齐 ────────────────────────────────────────────────────────────

func rec(_ local: String?, _ server: R.ServerAvatar, _ pending: R.Pending?) -> String {
    let (a, drop) = R.reconcile(local: local, server: server, pending: pending)
    return "\(a)|\(drop)"
}
let mig = R.Pending(emoji: "🐰", ifUnset: true)
let user = R.Pending(emoji: "🐶", ifUnset: false)
let userClear = R.Pending(emoji: "", ifUnset: false)

// 老签发服务：一律不动
check("老签发服务：本机有 emoji 不动", rec("🐰", .unknown, nil), "keep|false")
check("老签发服务：有待推也不丢", rec("🐰", .unknown, mig), "keep|false")

// 没有待推：服务端为准
check("服务端有 → 本机跟上", rec(nil, .emoji("🤖"), nil), "set(\"🤖\")|false")
check("服务端有且相同 → 不动", rec("🤖", .emoji("🤖"), nil), "keep|false")
check("服务端没设 → 本机清掉（别的设备清了）", rec("🐰", .none, nil), "clear|false")
check("服务端没设、本机也没 → 不动", rec(nil, .none, nil), "keep|false")
check("本机空白串当没有", rec("  ", .none, nil), "keep|false")

// 迁移待推
check("迁移：服务端已有（别人先推）→ 用服务端的，迁移作罢", rec("🐰", .emoji("🐶"), mig), "set(\"🐶\")|true")
check("迁移：服务端已有且相同 → 作罢", rec("🐰", .emoji("🐰"), mig), "keep|true")
check("迁移：服务端没设 → 本机保留，等推", rec("🐰", .none, mig), "keep|false")

// 用户主动改的待推
check("用户改了还没推上去：服务端旧值不覆盖本机", rec("🐶", .emoji("🤖"), user), "keep|false")
check("用户改的值服务端已经是了 → 待推完成", rec("🐶", .emoji("🐶"), user), "keep|true")
check("用户改了、服务端没设：本机保留，等推", rec("🐶", .none, user), "keep|false")
check("用户清掉、服务端还有：本机保持清掉", rec(nil, .emoji("🤖"), userClear), "keep|false")
check("用户清掉、服务端也没了 → 待推完成", rec(nil, .none, userClear), "keep|true")

// ── 迁移挑哪些键 ────────────────────────────────────────────────────────

let m = R.migration(localIcons: ["tiemu": "🪵", "jarvis|coder": "🧑‍💻", "cc.me": "😀", "hulk": " ", "bunny": "🐰"],
                    excluding: ["cc.me"])
check("迁移：只挑房间键、跳过成员牌子 / 我的头像 / 空值", m.keys.sorted(), ["bunny", "tiemu"])
check("迁移：都是 ifUnset", m.values.allSatisfy { $0.ifUnset }, true)
check("迁移：值去空白", R.migration(localIcons: ["a": " 🐰 "], excluding: []) == ["a": R.Pending(emoji: "🐰", ifUnset: true)], true)
check("房间键判断：成员牌子不是", R.isRoomKey("jarvis|coder", excluding: []), false)
check("房间键判断：我的头像不是", R.isRoomKey("cc.me", excluding: ["cc.me"]), false)
check("房间键判断：普通房间是", R.isRoomKey("tiemu", excluding: ["cc.me"]), true)

// ── RPC 载荷 / 回包 ─────────────────────────────────────────────────────

check("载荷：迁移带 if_unset", R.payload(mig), #"{"avatar":"🐰","if_unset":true,"v":1}"#)
check("载荷：用户改不带 if_unset", R.payload(user), #"{"avatar":"🐶","v":1}"#)
check("载荷：清掉是空串", R.payload(userClear), #"{"avatar":"","v":1}"#)

let ok1 = R.parseReply(#"{"ok":true,"applied":true,"profile":{"rev":5,"avatar":"🐰","display_name":"铁木"}}"#)
check("回包：解析", ok1 == R.Reply(ok: true, applied: true, avatar: "🐰", displayName: "铁木", error: nil), true)
func after(_ r: R.Reply, _ local: String?) -> String {
    let (a, drop) = R.afterReply(r, local: local)
    return "\(a)|\(drop)"
}
let ok2 = R.parseReply(#"{"ok":true,"applied":false,"profile":{"rev":5,"avatar":"🐶"}}"#)!
check("回包 applied=false（别人先推）→ 用服务端的、待推完成", after(ok2, "🐰"), "set(\"🐶\")|true")
let ok3 = R.parseReply(#"{"ok":true,"applied":true,"profile":{"rev":6}}"#)!
check("回包：服务端没设 → 本机清掉", after(ok3, "🐰"), "clear|true")
check("回包：空串头像当没设", R.parseReply(#"{"ok":true,"profile":{"avatar":""}}"#)?.avatar == nil, true)
let bad = R.parseReply(#"{"ok":false,"error":"bad_request"}"#)!
check("回包 bad_request → 丢掉待推、本机不动", after(bad, "🐰"), "keep|true")
let nr = R.parseReply(#"{"ok":false,"error":"not_ready"}"#)!
check("回包 not_ready → 留着下次推", after(nr, "🐰"), "keep|false")
check("回包 ok 且本机已是同值 → 不动、待推完成", after(ok2, "🐶"), "keep|true")
check("回包：不是 JSON → nil", R.parseReply("1400 method not found") == nil, true)
check("回包：没有 ok → nil", R.parseReply(#"{"profile":{}}"#) == nil, true)

// ── 声音（TTS 音色）─────────────────────────────────────────────────────

check("声音载荷", R.voicePayload("Orus"), #"{"v":1,"voice":"Orus"}"#)
check("声音载荷去空白", R.voicePayload("  Kore  "), #"{"v":1,"voice":"Kore"}"#)
check("回包解析 voice", R.parseReply(#"{"ok":true,"applied":true,"profile":{"voice":"Alnilam"}}"#)?.voice == "Alnilam", true)
check("回包空串 voice 当 nil", R.parseReply(#"{"ok":true,"applied":true,"profile":{"voice":" "}}"#)?.voice == nil, true)
check("改声音成功取回包 voice", R.parseVoiceSetReply(#"{"ok":true,"applied":true,"profile":{"voice":"Orus"}}"#, requested: "orus") == .applied("Orus"), true)
check("改声音成功但未回显 voice → 用请求值", R.parseVoiceSetReply(#"{"ok":true,"applied":true,"profile":{}}"#, requested: "Orus") == .applied("Orus"), true)
check("改声音 applied=false → unsupported", R.parseVoiceSetReply(#"{"ok":true,"applied":false,"profile":{"voice":"Alnilam"}}"#, requested: "Orus") == .unsupported, true)
check("改声音缺 applied → unsupported", R.parseVoiceSetReply(#"{"ok":true,"profile":{}}"#, requested: "Orus") == .unsupported, true)
check("改声音 bad_request（老服务端）→ unsupported", R.parseVoiceSetReply(#"{"ok":false,"error":"bad_request"}"#, requested: "Orus") == .unsupported, true)
check("改声音非 JSON → unsupported", R.parseVoiceSetReply("1400", requested: "Orus") == .unsupported, true)
check("不支持提示文案", R.voiceUnsupportedMessage, "这个 bot 还不支持换声音")

let voiceRooms = [
    R.ServerRoom(name: "tommy", displayName: nil, avatar: .unknown, voice: .name("Orus")),
    R.ServerRoom(name: "hulk", displayName: nil, avatar: .unknown, voice: .unknown),
    R.ServerRoom(name: "bunny", displayName: nil, avatar: .unknown, voice: .none),
]
check("合并音色：new 写入、unknown 保留、none 清除",
      R.mergeVoices(cached: ["hulk": "Alnilam", "bunny": "Kore"], from: voiceRooms) == ["tommy": "Orus", "hulk": "Alnilam"], true)
check("音色比较区分大小写并去空白", R.isSameVoice(" Orus ", "Orus") && !R.isSameVoice("orus", "Orus") && !R.isSameVoice(nil, "Orus") && !R.isSameVoice("", "Orus") && !R.isSameVoice("Kore", "Orus"), true)

check("cc.caps 含 voice → true", R.supportsVoice(capsRaw: #"["quote","react","voice"]"#), true)
check("cc.caps 缺 voice / 大小写错 / nil / 非法 JSON / 非数组 → false",
      !R.supportsVoice(capsRaw: #"["quote","react"]"#)
      && !R.supportsVoice(capsRaw: #"["Voice"]"#)
      && !R.supportsVoice(capsRaw: nil)
      && !R.supportsVoice(capsRaw: "not json")
      && !R.supportsVoice(capsRaw: #"{"voice":true}"#), true)

let sampleCatalog = #"{"model":"gemini-3.1-flash-tts-preview","text":"你好","female":[{"name":"Aoede","trait":"轻快","official":"Breezy"}],"male":[{"name":"Orus","trait":"坚定","official":"Firm"}]}"#
let decodedCatalog = try! JSONDecoder().decode(R.VoiceCatalog.self, from: Data(sampleCatalog.utf8))
check("声音目录 JSON 解码", decodedCatalog.female.first?.name == "Aoede" && decodedCatalog.male.first?.trait == "坚定", true)
check("名单外当前声音（如 Puck）返回原名", R.unlistedCurrentVoice(current: " Puck ", in: decodedCatalog) == "Puck", true)
check("大小写不符视为名单外", R.unlistedCurrentVoice(current: "orus", in: decodedCatalog) == "orus", true)
check("名单内或空返回 nil",
      R.unlistedCurrentVoice(current: "Orus", in: decodedCatalog) == nil
      && R.unlistedCurrentVoice(current: "Aoede", in: decodedCatalog) == nil
      && R.unlistedCurrentVoice(current: nil, in: decodedCatalog) == nil
      && R.unlistedCurrentVoice(current: "  ", in: decodedCatalog) == nil, true)

// ── 多媒体讲课模式（lecture_media / caps）──────────────────────────────────

check("cc.caps 含 lecture_mode / live_stage",
      R.supportsLectureMode(capsRaw: #"["voice","lecture_mode","live_stage"]"#)
      && R.supportsLiveStage(capsRaw: #"["voice","lecture_mode","live_stage"]"#), true)
check("cc.caps 缺 lecture_mode / 非法 JSON → false",
      !R.supportsLectureMode(capsRaw: #"["voice"]"#) && !R.supportsLiveStage(capsRaw: nil) && !R.supportsLectureMode(capsRaw: "{"), true)
check("cc.lecture_media 属性解析",
      R.parseLectureMediaAttr("1") == true
      && R.parseLectureMediaAttr("0") == false
      && R.parseLectureMediaAttr("") == nil
      && R.parseLectureMediaAttr(nil) == nil
      && R.parseLectureMediaAttr("true") == nil, true)
check("lectureMediaPayload 为严格 JSON bool",
      R.lectureMediaPayload(true) == #"{"lecture_media":true,"v":1}"#
      && R.lectureMediaPayload(false) == #"{"lecture_media":false,"v":1}"#, true)
check("parseLectureMediaSetReply 成功取回包值",
      R.parseLectureMediaSetReply(#"{"ok":true,"applied":true,"profile":{"lecture_media":false}}"#, requested: true) == .applied(false), true)
check("parseLectureMediaSetReply applied=false 或 ok=false → unsupported",
      R.parseLectureMediaSetReply(#"{"ok":true,"applied":false}"#, requested: true) == .unsupported
      && R.parseLectureMediaSetReply(#"{"ok":false,"error":"bad_request"}"#, requested: true) == .unsupported, true)
let lmRooms = [
    R.ServerRoom(name: "tommy", displayName: nil, avatar: .unknown, lectureMedia: .value(false)),
    R.ServerRoom(name: "hulk", displayName: nil, avatar: .unknown, lectureMedia: .unknown),
    R.ServerRoom(name: "bunny", displayName: nil, avatar: .unknown, lectureMedia: .unset),
]
check("mergeLectureMedia：value 写入、unknown 保留、unset 清除",
      R.mergeLectureMedia(cached: ["hulk": false, "bunny": false], from: lmRooms) == ["tommy": false, "hulk": false], true)

print("\n\(pass) 通过，\(fail) 失败")
exit(fail == 0 ? 0 : 1)
