// 「按住说话」录一段发 bot 的纯规则（`CCVoiceNoteRules`）—— 2026-12-07 起说话条的语义。
//
// 要钉住的：
//   ① 跟服务端逐字对齐的常量：topic `cc.voice`、bot identity `<房间>-speaker`、
//      最小 / 最大字节数（livekit_out._VOICE_MIN_BYTES / _VOICE_MAX_BYTES）；
//   ② 能不能开始：没连上 / 麦常开 / 正在准备、录、发 ⇒ 不录；结果提示期间能接下一次；
//   ③ 松手判：多短都发（不判太短、不判静音），只拦空文件和超大；
//   ④ 界面每一档的文案 / 图标 / 色调，含「松开发送」只出现在真在录时、
//      Mac 热键 / 手表按着开麦时显示「松开结束」不显示「按住说话」；
//   ⑤ 脸「在听」认准备中＋在录（跟原来按下即算一样），结果提示不算。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCVoiceNoteRules.swift /tmp/swtest/
//   cp Tests/CCVoiceNoteRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCVoiceNoteRules.swift main.swift -o t && ./t'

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

typealias R = CCVoiceNoteRules
typealias P = CCVoiceNotePhase

// MARK: - ① 跟服务端对齐的常量

check("⭐ topic 跟服务端 _VOICE_TOPIC 逐字一致", R.topic == "cc.voice")
check("不用 LiveKit 自家的 lk. 前缀", !R.topic.hasPrefix("lk."))
check("⭐ 发给 bot 本体 <房间>-speaker", R.speakerIdentity(room: "jarvis") == "jarvis-speaker")
check("最大字节 = 服务端 5 MB", R.maxBytes == 5 * 1024 * 1024)
check("mime 是 audio/mp4（服务端落 .m4a）", R.mimeType == "audio/mp4" && R.fileName.hasSuffix(".m4a"))
check("松手后多录 200 ms", R.releaseTail == 0.2)
check("48 kHz 单声道 64 kbps", R.sampleRate == 48000 && R.channels == 1 && R.bitRate == 64000)
check("⭐ 最长录音按实际码率也远在上限内", R.maxDuration * Double(R.bitRate) / 8 < Double(R.maxBytes) / 4)
check("本地留最近 20 条原声", R.keepClips == 20)
// 最长录满也远在服务端上限内：AAC 16 kHz 单声道就算按 64 kbps 算，120 秒 ≈ 0.96 MB
check("最长录音按 64 kbps 算也在上限内", R.maxDuration * 64000 / 8 < Double(R.maxBytes))
check("失败提示停得比成功久", R.flashFail > R.flashOK)

// MARK: - ② 能不能开始

let all: [P] = [.idle, .starting, .recording, .sending, .sent, .tooShort, .cancelled, .failed("x")]
for p in all {
    let expect = [P.idle, .sending, .sent, .tooShort, .cancelled, .failed("x")].contains(p)
    check("acceptsPress \(p)", p.acceptsPress == expect)
    check("麦没常开 \(p)", R.canBegin(phase: p, micAlwaysOn: false) == expect)
    check("⭐ 麦常开一律不录（否则一句话两边各答一次）\(p)",
          !R.canBegin(phase: p, micAlwaysOn: true))
}

// MARK: - ③ 松手判（见 ⑥）

// MARK: - ④ 界面

func look(_ p: P, on: Bool = false, held: Bool = false) -> R.Look {
    R.look(phase: p, micAlwaysOn: on, micHeld: held, botName: "jarvis")
}

check("待机：按住说话", look(.idle).label == "按住说话" && look(.idle).tone == .idle)
check("麦常开：说清楚这条此刻不起作用", look(.idle, on: true).label == "麦克风常开中" && look(.idle, on: true).tone == .micOn)
check("⭐ 手指一接触（准备中）就变绿：松开发送", look(.starting).tone == .live && look(.starting).label == "松开发送")
check("⭐ 在录：松开发送、绿", look(.recording).label == "松开发送" && look(.recording).tone == .live)
check("发送中", look(.sending).tone == .busy && look(.sending).label.hasPrefix("发送中"))
check("⭐ 已发：说出发给谁", look(.sent).label == "已发给 jarvis" && look(.sent).tone == .ok)
check("botName 空时不显示空名字", R.look(phase: .sent, micAlwaysOn: false, botName: "").label == "已发给 bot")
check("失败：带原因", look(.failed("jarvis 不在房间里")).label == "没发出去：jarvis 不在房间里")
check("失败原因太长截断带省略号",
      look(.failed(String(repeating: "长", count: 40))).label == "没发出去：" + String(repeating: "长", count: 17) + "…")
check("「发送」只在真在录时出现",
      all.filter { look($0).label.contains("发送") && !look($0).label.hasPrefix("发送中") } == [.starting, .recording])
check("⭐ 热键 / 手表按着开麦：显示松开结束，不显示按住说话",
      look(.idle, on: false, held: true).label == "松开结束" && look(.idle, held: true).tone == .live)
check("热键按着时自己的录音状态优先（不会同时发生，但别被盖掉）", look(.sending, held: true).tone == .busy)
check("每一档图标都不空", all.allSatisfy { !look($0).icon.isEmpty })
check("待机和在录图标不同", look(.idle).icon != look(.recording).icon)

check("clip 去空白", R.clip("  abc \n", 10) == "abc")
check("clip 恰好不截", R.clip("12345", 5) == "12345")
check("clip 多一个就截", R.clip("123456", 5) == "1234…")
check("clip n=0 不崩", R.clip("abc", 0) == "abc")

// MARK: - ⑤ 脸

check("⭐ 准备中＋在录算按着", P.starting.isHeld && P.recording.isHeld)
check("发送中、结果提示、待机不算按着",
      [P.idle, .sending, .sent, .tooShort, .cancelled, .failed("x")].allSatisfy { !$0.isHeld })

// MARK: - ⑥ 客户端不判静音、不判太短（Chris 16:29 / 17:03：录到多短都发，交给服务端 chirp_3）

check("不给时长（手表那段）：1 字节也发", R.verdict(bytes: 1) == .send)
check("⭐ 不到 1 秒丢掉（Chris 12-20 09:39，原 0.5 秒）", R.verdict(bytes: 5000, duration: 0.1) == .tooShort
      && R.verdict(bytes: 5000, duration: 0.5) == .tooShort && R.verdict(bytes: 5000, duration: 0.99) == .tooShort)
check("恰好 1 秒发", R.verdict(bytes: 5000, duration: 1.0) == .send && R.verdict(bytes: 5000, duration: 3) == .send)
check("空文件优先报坏（不报太短）", { if case .bad = R.verdict(bytes: 0, duration: 0.1) { true } else { false } }())
check("⭐ 正常文件发", R.verdict(bytes: 10000) == .send)
check("空文件 ⇒ bad", { if case .bad = R.verdict(bytes: 0) { true } else { false } }())
check("恰好上限 ⇒ 发", R.verdict(bytes: R.maxBytes) == .send)
check("超上限 ⇒ bad", { if case .bad = R.verdict(bytes: R.maxBytes + 1) { true } else { false } }())
check("空和超大的原因不一样", R.verdict(bytes: 0) != R.verdict(bytes: R.maxBytes + 1))
check("会话没起来就松手：提示松得太快", look(.tooShort).label == "松得太快，没录上" && look(.tooShort).tone == .warn)


// MARK: - ⑦ 上滑取消

let th = R.cancelDistancePhone
check("手机取消距离 60 pt", th == 60)
check("手表按 1/4 屏高", R.cancelFractionWatch == 0.25)
check("回差比例 0.8", R.cancelReleaseRatio == 0.8)
check("没动 ⇒ 不取消", !R.cancelArmed(current: false, dy: 0, threshold: th))
check("往下拖再多也不取消", !R.cancelArmed(current: false, dy: 500, threshold: th))
check("往上 59 ⇒ 还没到", !R.cancelArmed(current: false, dy: -59, threshold: th))
check("⭐ 往上恰好 60 ⇒ 进取消", R.cancelArmed(current: false, dy: -60, threshold: th))
check("⭐ 已取消、拖回到 50（> 48）⇒ 仍取消（回差）", R.cancelArmed(current: true, dy: -50, threshold: th))
check("已取消、拖回到恰好 48 ⇒ 仍取消", R.cancelArmed(current: true, dy: -48, threshold: th))
check("⭐ 已取消、拖回到 47 ⇒ 恢复松开发送", !R.cancelArmed(current: true, dy: -47, threshold: th))
check("没取消时 50 ⇒ 不进（回差只对已取消生效）", !R.cancelArmed(current: false, dy: -50, threshold: th))
check("阈值 0 / 负数 ⇒ 永不取消", !R.cancelArmed(current: false, dy: -1000, threshold: 0) && !R.cancelArmed(current: true, dy: -1000, threshold: -5))
// 一串拖动轨迹：上去、在阈值附近抖、回来
var armed = false
var trace: [Bool] = []
for dy in [-10.0, -40, -61, -58, -55, -49, -46, -30, -62, 0] {
    armed = R.cancelArmed(current: armed, dy: dy, threshold: th)
    trace.append(armed)
}
check("⭐ 轨迹：阈值附近抖动不来回闪", trace == [false, false, true, true, true, true, false, false, true, false], "\(trace)")

func lookC(_ p: P, armed: Bool) -> R.Look { R.look(phase: p, micAlwaysOn: false, cancelArmed: armed, botName: "jarvis") }
check("⭐ 在录 + 取消区 ⇒ 松开取消、红", lookC(.recording, armed: true).label == "松开取消" && lookC(.recording, armed: true).tone == .cancel)
check("准备中 + 取消区 ⇒ 也是松开取消", lookC(.starting, armed: true).tone == .cancel)
check("拖回来 ⇒ 松开发送", lookC(.recording, armed: false).label == "松开发送")
check("没按着时取消标记不起作用", [P.idle, .sending, .sent, .failed("x")].allSatisfy { lookC($0, armed: true).tone != .cancel })
check("已取消的样子", look(.cancelled).label == "已取消" && look(.cancelled).tone == .warn)
check("红色只给松开取消", all.allSatisfy { look($0).tone != .cancel })

// MARK: - ⑧ 转写回传（cc.voice.transcript）

func js(_ o: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: o) }
check("topic 跟服务端一致", R.transcriptTopic == "cc.voice.transcript")
check("⭐ ok 带文字", R.parseTranscript(js(["id": "A", "status": "ok", "text": " 你好 "])) == .init(id: "A", status: .ok, text: "你好"))
check("no_voice 文字清空", R.parseTranscript(js(["id": "A", "status": "no_voice", "text": "幻觉"]))?.text == "")
check("failed", R.parseTranscript(js(["id": "A", "status": "failed"]))?.status == .failed)
check("缺 id / 空 id / 认不出的状态 / 不是 JSON ⇒ nil",
      R.parseTranscript(js(["status": "ok"])) == nil && R.parseTranscript(js(["id": "", "status": "ok"])) == nil
      && R.parseTranscript(js(["id": "A", "status": "weird"])) == nil && R.parseTranscript(Data("x".utf8)) == nil)
check("气泡下：还没回来不显示", R.transcriptLine(nil) == nil)
check("⭐ 气泡下：ok 显示文字", R.transcriptLine(.init(id: "A", status: .ok, text: "你好")) == "你好")
check("⭐ 气泡下：没人声", R.transcriptLine(.init(id: "A", status: .noVoice, text: "")) == "没听到声音")
check("气泡下：ok 但空也算没听到", R.transcriptLine(.init(id: "A", status: .ok, text: "")) == "没听到声音")
check("气泡下：失败", R.transcriptLine(.init(id: "A", status: .failed, text: "")) == "没识别出来")

// MARK: - ⑨ 耳机手势（耳机控制开着时）

check("⭐ 捏一下、没在说 ⇒ 开始录", R.headsetAction(.single, talking: false) == .startTalking)
check("⭐ 捏一下、正在说 ⇒ 结束并发送", R.headsetAction(.single, talking: true) == .stopTalking)
check("⭐ 默认模式温和占位：捏一下 ⇒ 暂停/继续/重播", R.headsetAction(.single, talking: false, exclusive: false) == .togglePlayback && R.headsetAction(.single, talking: true, exclusive: false) == .togglePlayback)
check("⭐ 默认模式温和占位：捏两下 ⇒ 跳过，捏三下 ⇒ 重播", R.headsetAction(.double, talking: false, exclusive: false) == .skip && R.headsetAction(.triple, talking: false, exclusive: false) == .replay)
check("⭐ 捏两下（下一曲）⇒ 跳过本段（Chris 12-14 22:49，不管在不在说）", R.headsetAction(.double, talking: false) == .skip && R.headsetAction(.double, talking: true) == .skip)
check("捏三下 ⇒ 重播", R.headsetAction(.triple, talking: false) == .replay && R.headsetAction(.triple, talking: true) == .replay)

// MARK: - ⑩ 回前台不挡按下（Chris 19:44）

check("⭐ 发送中也能按下一句（上一段在后台发）", P.sending.acceptsPress)
check("准备中 / 在录不能再按", !P.starting.acceptsPress && !P.recording.acceptsPress)
check("等连上最多 15 秒、单次发送最多 15 秒", R.connectWait == 15 && R.sendTimeout == 15)

print("通过 \(passed) 条，失败 \(failed) 条")
exit(failed == 0 ? 0 : 1)
