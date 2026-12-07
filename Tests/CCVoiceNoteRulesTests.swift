// 「按住说话」录一段发 bot 的纯规则（`CCVoiceNoteRules`）—— 2026-12-07 起说话条的语义。
//
// 要钉住的：
//   ① 跟服务端逐字对齐的常量：topic `cc.voice`、bot identity `<房间>-speaker`、
//      最小 / 最大字节数（livekit_out._VOICE_MIN_BYTES / _VOICE_MAX_BYTES）；
//   ② 能不能开始：没连上 / 麦常开 / 正在准备、录、发 ⇒ 不录；结果提示期间能接下一次；
//   ③ 松手判：< 0.5 秒是误触（左闭右开）、空文件、超大，各自分开；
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
check("最小字节 = 服务端 512", R.minBytes == 512)
check("最大字节 = 服务端 5 MB", R.maxBytes == 5 * 1024 * 1024)
check("mime 是 audio/mp4（服务端落 .m4a）", R.mimeType == "audio/mp4" && R.fileName.hasSuffix(".m4a"))
check("16 kHz 单声道", R.sampleRate == 16000 && R.channels == 1)
// 最长录满也远在服务端上限内：AAC 16 kHz 单声道就算按 64 kbps 算，120 秒 ≈ 0.96 MB
check("最长录音按 64 kbps 算也在上限内", R.maxDuration * 64000 / 8 < Double(R.maxBytes))
check("失败提示停得比成功久", R.flashFail > R.flashOK)

// MARK: - ② 能不能开始

let all: [P] = [.idle, .starting, .recording, .sending, .sent, .tooShort, .silent, .cancelled, .failed("x")]
for p in all {
    let expect = [P.idle, .sent, .tooShort, .silent, .cancelled, .failed("x")].contains(p)
    check("acceptsPress \(p)", p.acceptsPress == expect)
    check("连着、麦没常开 \(p)", R.canBegin(phase: p, isConnected: true, micAlwaysOn: false) == expect)
    check("没连上一律不录 \(p)", !R.canBegin(phase: p, isConnected: false, micAlwaysOn: false))
    check("⭐ 麦常开一律不录（否则一句话两边各答一次）\(p)",
          !R.canBegin(phase: p, isConnected: true, micAlwaysOn: true))
}

// MARK: - ③ 松手判

check("0 秒 ⇒ 太短", R.verdict(duration: 0, bytes: 10000) == .tooShort)
check("0.499 ⇒ 太短", R.verdict(duration: 0.499, bytes: 10000) == .tooShort)
check("⭐ 恰好 0.5 ⇒ 发（左闭）", R.verdict(duration: 0.5, bytes: 10000) == .send)
check("太短优先于空文件（误触不报错）", R.verdict(duration: 0.1, bytes: 0) == .tooShort)
check("够长但空 ⇒ bad", { if case .bad = R.verdict(duration: 3, bytes: 511) { true } else { false } }())
check("恰好 512 ⇒ 发", R.verdict(duration: 3, bytes: 512) == .send)
check("恰好上限 ⇒ 发", R.verdict(duration: 3, bytes: R.maxBytes) == .send)
check("超上限 ⇒ bad", { if case .bad = R.verdict(duration: 3, bytes: R.maxBytes + 1) { true } else { false } }())
check("空和超大的原因不一样",
      R.verdict(duration: 3, bytes: 0) != R.verdict(duration: 3, bytes: R.maxBytes + 1))

// MARK: - ④ 界面

func look(_ p: P, on: Bool = false, held: Bool = false) -> R.Look {
    R.look(phase: p, micAlwaysOn: on, micHeld: held, botName: "jarvis")
}

check("待机：按住说话", look(.idle).label == "按住说话" && look(.idle).tone == .idle)
check("麦常开：说清楚这条此刻不起作用", look(.idle, on: true).label == "麦克风常开中" && look(.idle, on: true).tone == .micOn)
check("准备中：黄、先别说", look(.starting).tone == .warming && look(.starting).label.contains("先别说"))
check("⭐ 在录：松开发送、绿", look(.recording).label == "松开发送" && look(.recording).tone == .live)
check("发送中", look(.sending).tone == .busy && look(.sending).label.hasPrefix("发送中"))
check("⭐ 已发：说出发给谁", look(.sent).label == "已发给 jarvis" && look(.sent).tone == .ok)
check("botName 空时不显示空名字", R.look(phase: .sent, micAlwaysOn: false, botName: "").label == "已发给 bot")
check("太短：提示再按", look(.tooShort).tone == .warn && look(.tooShort).label.contains("太短"))
check("失败：带原因", look(.failed("jarvis 不在房间里")).label == "没发出去：jarvis 不在房间里")
check("失败原因太长截断带省略号",
      look(.failed(String(repeating: "长", count: 40))).label == "没发出去：" + String(repeating: "长", count: 17) + "…")
check("「发送」只在真在录时出现",
      all.filter { look($0).label.contains("发送") && !look($0).label.hasPrefix("发送中") } == [.recording])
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
      [P.idle, .sending, .sent, .tooShort, .silent, .cancelled, .failed("x")].allSatisfy { !$0.isHeld })

// MARK: - ⑥ 整段静音不发（2026-12-07：静音被服务端大模型 STT 编成一段话）

check("绝对阈值放宽到 -70 dBFS（只拦近乎数字静音）", R.silencePeakDBFS == -70)
check("电平采样间隔 100 ms", R.meterInterval == 0.1)
check("⭐ 峰值 -75（麦克风没出声）⇒ 不发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -75) == .silent)
check("⭐ 峰值 -55、没测到底子（开着自动增益的小声）⇒ 发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -55) == .send)
check("峰值 -70.01 ⇒ 不发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -70.01) == .silent)
check("⭐ 恰好 -70 ⇒ 发（偏向放过）", R.verdict(duration: 3, bytes: 10000, peakDBFS: -70) == .send)
check("正常说话 -12 ⇒ 发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -12) == .send)
check("⭐ 没测到电平（nil）⇒ 不拦", R.verdict(duration: 3, bytes: 10000, peakDBFS: nil) == .send)
check("太短优先于静音（误触不说没听到）", R.verdict(duration: 0.2, bytes: 10000, peakDBFS: -90) == .tooShort)
check("静音优先于空文件", R.verdict(duration: 3, bytes: 0, peakDBFS: -90) == .silent)
check("相对判据阈值 10 dB", R.silenceMinDynamicDB == 10)
check("⭐ AGC 放大的底噪：峰值 -30、底 -36（只差 6）⇒ 不发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -30, floorDBFS: -36) == .silent)
check("差 9.9 ⇒ 不发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -30, floorDBFS: -39.9) == .silent)
check("⭐ 恰好差 10 ⇒ 发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -30, floorDBFS: -40) == .send)
check("正常说话：峰值 -10、底 -50 ⇒ 发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -10, floorDBFS: -50) == .send)
check("没测到底子 ⇒ 只看绝对电平", R.verdict(duration: 3, bytes: 10000, peakDBFS: -30, floorDBFS: nil) == .send)
check("没测到峰值 ⇒ 底子单独不拦", R.verdict(duration: 3, bytes: 10000, peakDBFS: nil, floorDBFS: -30) == .send)
check("绝对电平太低时不管起伏都不发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -80, floorDBFS: -110) == .silent)
check("⭐ 小声说话 峰值 -50、底 -70（起伏 20）⇒ 发", R.verdict(duration: 3, bytes: 10000, peakDBFS: -50, floorDBFS: -70) == .send)
check("没听到声音的样子", look(.silent).label == "没听到声音" && look(.silent).tone == .warn)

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

print("通过 \(passed) 条，失败 \(failed) 条")
exit(failed == 0 ? 0 : 1)
