// 历史聊天行的音频按需取回（`cc.audio`）的纯规则（`CCHistoryAudioRules`）—— 2026-12-10。
//
// 要钉住的：
//   ① 跟服务端逐字对齐：RPC 名 / 字节流 topic `cc.audio`、入参键 `kind` / `ref`、回执字段、`expired`
//      （CloseCrab `voice/app_audio.py`）；ref 规则跟服务端 `REF_RE` 一样（防路径穿越）；
//   ② 回执 → 状态：ok 等字节流、expired 就是过期（不当失败）、not_synthesized 是没合成（「语音没生成」＋
//      「重新生成」，2026-12-16）、其余失败；气泡上的字；`cc.audio.regen` 的回执；
//   ③ 段 id → clip id：`ccv-<clip id>` 认，老版服务端编的号（`x-…`、纯数字）不认；本机有的 clip 不画远端气泡；
//   ④ **本地只留最近 20 段，按最后取回 / 播放时间**（Chris 12-10 补充），删最旧的、结果稳定；
//   ⑤ 补拉规则把 voice_ref 带进聊天记录、存盘往返不丢、老数据（没这个键）照样读。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCHistoryAudioRules.swift VoiceAgent/CloseCrab/CCChatSyncRules.swift \
//     VoiceAgent/CloseCrab/CCChatHistory.swift /tmp/swtest/
//   cp Tests/CCHistoryAudioRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCHistoryAudioRules.swift CCChatSyncRules.swift CCChatHistory.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0

func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")")
    }
}

typealias H = CCHistoryAudioRules

// MARK: - ① 跟服务端对齐

check("⭐ RPC 名跟服务端 AUDIO_RPC 一致", H.rpcMethod == "cc.audio")
check("⭐ 字节流 topic 跟服务端 AUDIO_TOPIC 一致", H.topic == "cc.audio")
check("kind 取值跟服务端 KINDS 一致", H.Kind.voice.rawValue == "voice" && H.Kind.reply.rawValue == "reply")
let req = H.request(kind: .voice, ref: "0F8FAD5B-D9CB-469F-A165-70867728950E")
let reqObj = (try? JSONSerialization.jsonObject(with: Data(req.utf8))) as? [String: String]
check("⭐ 入参键 kind / ref", reqObj == ["kind": "voice", "ref": "0F8FAD5B-D9CB-469F-A165-70867728950E"], req)
check("reply 入参", (try? JSONSerialization.jsonObject(with: Data(H.request(kind: .reply, ref: "f9").utf8)) as? [String: String])
    == ["kind": "reply", "ref": "f9"])

// 服务端真实回执（照 app_audio 的 _dumps 输出抄：紧凑）
let okReply = H.parse(#"{"ok":true,"kind":"voice","ref":"C1","mime":"audio/mp4","bytes":81234}"#)
check("⭐ 解出 ok 回执", okReply == H.Reply(ok: true, kind: "voice", ref: "C1", mime: "audio/mp4", bytes: 81234, error: ""))
let expired = H.parse(#"{"ok":false,"kind":"reply","ref":"f9","error":"expired"}"#)
check("⭐ 解出过期回执", expired?.ok == false && expired?.error == "expired")
check("看不懂 → nil", H.parse("not json") == nil && H.parse("[1]") == nil)
check("ok 缺省当 false", H.parse("{}")?.ok == false)

check("ref：UUID 合法", H.validRef("0F8FAD5B-D9CB-469F-A165-70867728950E"))
check("ref：fid（字母数字下划线）合法", H.validRef("a1_b2-C3"))
check("⭐ ref：路径穿越不认", !H.validRef("../etc") && !H.validRef("a/b") && !H.validRef("a.b"))
check("ref：空 / 超 64 不认", !H.validRef("") && !H.validRef(String(repeating: "x", count: 65)) && H.validRef(String(repeating: "x", count: 64)))
check("ref：非 ASCII 字母不认", !H.validRef("录音1"))

// MARK: - ② 回执 → 状态

check("⭐ ok → 等字节流", H.status(after: okReply) == .fetching)
check("⭐ expired → 过期（不是失败）", H.status(after: expired) == .expired)
check("bad_request → 失败", H.status(after: H.parse(#"{"ok":false,"error":"bad_request"}"#)) == .failed)
check("没回执（超时 / 没连上）→ 失败", H.status(after: nil) == .failed)
check("⭐ 过期写「音频已过期」", H.label(.expired) == "音频已过期")
check("空闲不写字", H.label(.idle) == nil)
check("取中 / 失败有字且互不相同", H.label(.fetching) != nil && H.label(.failed) != nil && H.label(.fetching) != H.label(.failed))
// 12-16：没合成出来 ≠ 过期；「重新生成」
let notSyn = H.parse(#"{"ok":false,"kind":"reply","ref":"f9","error":"not_synthesized","can_regen":true}"#)
check("⭐ 解出「没合成」回执（带 can_regen）", notSyn?.error == "not_synthesized" && notSyn?.canRegen == true)
check("⭐ not_synthesized → 没合成（不是过期）", H.status(after: notSyn) == .notSynthesized)
check("⭐ 没合成写「语音没生成」，不再写「音频已过期」", H.label(.notSynthesized) == "语音没生成")
check("⭐ 没合成才给「重新生成」", H.offersRegen(.notSynthesized) && !H.offersRegen(.expired)
    && !H.offersRegen(.failed) && !H.offersRegen(.idle) && !H.offersRegen(.regenerating) && !H.offersRegen(.fetching))
check("重新生成中有字、跟别的不同", H.label(.regenerating) != nil && H.label(.regenerating) != H.label(.fetching))
check("以后再加的错误码 → 失败（降级，不崩）", H.status(after: H.parse(#"{"ok":false,"error":"brand_new"}"#)) == .failed)
check("⭐ regen RPC 名跟服务端 REGEN_RPC 一致", H.regenRpcMethod == "cc.audio.regen")
let pend = H.parse(#"{"ok":true,"kind":"reply","ref":"f9","pending":true}"#)
check("⭐ regen 回 pending → 重新生成中", pend?.pending == true && H.regenStatus(after: pend) == .regenerating)
check("regen 回 ok 不带 pending（服务端本来就有）→ 等字节流", H.regenStatus(after: okReply) == .fetching)
check("regen 回 expired（服务端不知道原文）→ 过期",
      H.regenStatus(after: H.parse(#"{"ok":false,"kind":"reply","ref":"f9","error":"expired"}"#)) == .expired)
check("regen 没回执 → 失败", H.regenStatus(after: nil) == .failed)
check("老回执没 pending / can_regen 键 → false", okReply?.pending == false && okReply?.canRegen == false)
check("重新生成最多等 150 秒", H.regenWait == 150)

check("等字节流下限 15 秒", H.streamWait(bytes: 0) == 15)
check("等字节流上限 90 秒", H.streamWait(bytes: 500_000_000) == 90)
check("1 MB 等 20 秒", abs(H.streamWait(bytes: 1_000_000) - 20) < 0.001)

// MARK: - ③ 段 id → clip id

check("⭐ ccv-<UUID> 认出 clip id", H.voiceRef(lineID: "ccv-0F8FAD5B-D9CB-469F-A165-70867728950E") == "0F8FAD5B-D9CB-469F-A165-70867728950E")
check("⭐ 老版服务端编的 x- 号不认", H.voiceRef(lineID: "ccv-x-19b0a1c2d003") == nil)
check("老版回显的纯数字号不认", H.voiceRef(lineID: "ccv-140234567890") == nil)
check("别的前缀不认", H.voiceRef(lineID: "cca-ABC") == nil && H.voiceRef(lineID: "ccr-f9") == nil)
check("ccv- 后面空 / 非法不认", H.voiceRef(lineID: "ccv-") == nil && H.voiceRef(lineID: "ccv-../x") == nil)
check("⭐ 本机有这个 clip → 不画远端气泡", !H.isRemoteVoice(voiceRef: "C1", localClipIDs: ["C1"]))
check("本机没有 → 画远端气泡", H.isRemoteVoice(voiceRef: "C2", localClipIDs: ["C1"]))
check("没 clip id → 不是语音", !H.isRemoteVoice(voiceRef: nil, localClipIDs: []) && !H.isRemoteVoice(voiceRef: "", localClipIDs: []))
check("转写去掉「🎤 」前缀", H.transcript("🎤 打开灯") == "打开灯" && H.transcript("  🎤打开灯 ") == "打开灯")
check("没前缀原样（去空白）", H.transcript(" 关灯 ") == "关灯")
check("文件名按 mime 定后缀", H.fileName(ref: "C1", mime: "audio/mp4") == "C1.m4a"
    && H.fileName(ref: "C1", mime: "audio/wav") == "C1.wav" && H.fileName(ref: "C1", mime: "audio/ogg; codecs=opus") == "C1.ogg")
check("认不出的 mime 当 m4a", H.fileName(ref: "C1", mime: "") == "C1.m4a" && H.fileName(ref: "C1", mime: "x/y") == "C1.m4a")

// MARK: - ④ 只留最近 20 段（按最后取回 / 播放时间）

check("⭐ 上限是 20", H.keep == 20)
let base = Date(timeIntervalSince1970: 1_765_000_000)
let e25 = (0 ..< 25).map { (name: "c\($0).m4a", lastUsed: base.addingTimeInterval(Double($0))) }
let drop25 = H.evict(e25)
check("⭐ 25 段删最旧的 5 段", Set(drop25) == Set((0 ..< 5).map { "c\($0).m4a" }), "\(drop25)")
check("20 段以内一个不删", H.evict(Array(e25.prefix(20))).isEmpty && H.evict([]).isEmpty)
check("恰好 21 段删 1 段", H.evict(Array(e25.prefix(21))) == ["c0.m4a"])
// 最旧取回的那段刚被播放过：它的时间变新，删的就换成别的
var replayed = e25
replayed[0].lastUsed = base.addingTimeInterval(1000)
let dropReplayed = H.evict(replayed)
check("⭐ 刚播放过的老段不删（按最后播放时间）", !dropReplayed.contains("c0.m4a") && dropReplayed.contains("c5.m4a"), "\(dropReplayed)")
check("入参顺序不影响结果", Set(H.evict(e25.reversed())) == Set(drop25) && Set(H.evict(e25.shuffled())) == Set(drop25))
let ties = (0 ..< 22).map { (name: String(format: "t%02d.m4a", $0), lastUsed: base) }
check("时间一样按名字定、结果稳定", H.evict(ties) == ["t20.m4a", "t21.m4a"] && H.evict(ties.reversed()) == H.evict(ties))
check("keep 可调（给回复缓存共用）", H.evict(Array(e25.prefix(3)), keep: 1).count == 2 && H.evict(Array(e25.prefix(3)), keep: -1).count == 3)

// 从 nonisolated 上下文能用（字节流 handler 在 SDK 后台任务里调这几个）—— 编过就算过
nonisolated func useFromNonisolated() -> Bool {
    H.validRef("a") && H.fileName(ref: "a", mime: "") == "a.m4a" && H.evict([]).isEmpty && H.topic == "cc.audio"
        && H.Kind(rawValue: "voice") == .voice && H.keep == 20
}
check("nonisolated 上下文可用（编译期断言）", useFromNonisolated())

// MARK: - ⑤ 补拉规则带上 voice_ref

let rows = [
    CCChatSyncRules.Row(id: "ccv-C8", ts: 1_765_000_000, side: "user", source: "voice", text: "关灯",
                        voiceRef: "C8", seq: 1, cut: false),
    CCChatSyncRules.Row(id: "ccv-C7", ts: 1_765_000_001, side: "user", source: "voice", text: "开灯",
                        voiceRef: "C7", seq: 2, cut: false),
    CCChatSyncRules.Row(id: "cca-S1", ts: 1_765_000_002, side: "user", source: "app", text: "几点了",
                        voiceRef: "", seq: 3, cut: false),
]
let lines = CCChatSyncRules.lines(from: rows, local: [], clipIDs: ["C7"])
check("⭐ 本机没有的语音行带上 voiceRef", lines.first { $0.id == "ccv-C8" }?.voiceRef == "C8")
check("文字仍是「🎤 文字」（老界面照样读得懂）", lines.first { $0.id == "ccv-C8" }?.text == "🎤 关灯")
check("本机有的照旧不出", !lines.contains { $0.id == "ccv-C7" })
check("打字行没有 voiceRef", lines.first { $0.id == "cca-S1" }.map { $0.voiceRef == nil } == true)
let enc = try! JSONEncoder().encode(lines)
let dec = try! JSONDecoder().decode([CCChatHistory.Line].self, from: enc)
check("⭐ voiceRef 存盘往返不丢", dec.first { $0.id == "ccv-C8" }?.voiceRef == "C8")
let oldJSON = #"[{"id":"ccv-C9","date":1765000000,"agent":false,"text":"🎤 老数据"}]"#
let old = try? JSONDecoder().decode([CCChatHistory.Line].self, from: Data(oldJSON.utf8))
check("老数据（没 voiceRef 键）照样读，voiceRef 为 nil", old?.first?.voiceRef == nil && old?.first?.text == "🎤 老数据")

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
