// 按住说话的会话选择与 A / B 两档（`CCPTTAudioRules`）的测试。
//
// 要害（耗电案例第 8 项，Chris 12-20 08:01「都按你的建议来，还有那个省电的」）：
//   ① 共享模式（独占音频关）平时只放音 `.playback`，按住说话时才可录；
//   ② 独占音频开着时照旧常驻可录（后台挂麦、锁屏捏 AirPods 开录都靠它）—— 不许变；
//   ③ 引擎在录（语音常开）时照旧用通话配置 —— 不许变；
//   ④ 耗电测试参数 -ccPowerNoVP 沿用原语义：不在按住说话时一律 `.playback`；
//   ⑤ 按下要不要切会话：共享模式平时要切，松手后 linger 内再按不切，独占不切；
//   ⑥ 两档（Chris 12-20 08:15）：A 省电档（默认）平时 .playback 按下切；B 最快档始终可录、按下不切、关语音处理；
//      启动参数 -ccPTTSessionMode 解析；按下不碰播放（这里没有任何压低 / 暂停的规则）。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCPTTAudioRules.swift /tmp/swtest/
//   cp Tests/CCPTTAudioRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCPTTAudioRules.swift main.swift -o t && ./t'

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

typealias R = CCPTTAudioRules
typealias K = CCPTTAudioRules.SessionKind

// MARK: - ① ② ③ ④ 会话真值表（2×2×2×2 全举）

print("会话选择")
for recording in [false, true] {
    for voiceNote in [false, true] {
        for headset in [false, true] {
            for force in [false, true] {
                for mode in [R.Mode.saver, .fastest] {
                    let k = R.sessionKind(recording: recording, voiceNote: voiceNote, headsetControl: headset,
                                          mode: mode, forcePlayback: force)
                    let want: K
                    if recording { want = .call }                       // ③ 语音常开压过一切
                    else if force && !voiceNote { want = .playback }    // ④ 测试参数
                    else if headset { want = .resident }                // ② 独占常驻
                    else if voiceNote { want = .recordTransient }       // ① 按住说话才可录
                    else if mode == .fastest { want = .recordTransient } // ⑥ B 档常驻可录
                    else { want = .playback }                           // ① A 档平时只放音
                    check("rec=\(recording) vn=\(voiceNote) hs=\(headset) force=\(force) mode=\(mode.rawValue) ⇒ \(want)", k == want, "实际 \(k)")
                }
            }
        }
    }
}
// 逐条钉需求（不靠上面那份「抄一遍实现」的表）：
check("⭐ 共享模式平时 ＝ 只放音（这次改的那一格）",
      R.sessionKind(recording: false, voiceNote: false, headsetControl: false) == .playback)
check("⭐ 共享模式按住说话 ＝ 可录",
      R.sessionKind(recording: false, voiceNote: true, headsetControl: false).canRecord)
check("⭐ 独占音频平时也常驻可录（后台挂麦靠它，不许变）",
      R.sessionKind(recording: false, voiceNote: false, headsetControl: true) == .resident)
check("⭐ 语音常开 ＝ 通话配置，独占开关不影响",
      R.sessionKind(recording: true, voiceNote: false, headsetControl: false) == .call
          && R.sessionKind(recording: true, voiceNote: false, headsetControl: true) == .call)
check("语音常开时按住说话也不降级成临时可录",
      R.sessionKind(recording: true, voiceNote: true, headsetControl: false) == .call)
check("测试参数不影响按住说话可录",
      R.sessionKind(recording: false, voiceNote: true, headsetControl: false, forcePlayback: true).canRecord
          && R.sessionKind(recording: false, voiceNote: true, headsetControl: true, forcePlayback: true).canRecord)
check("forcePlayback 默认是 false（产品路径不受测试参数影响）",
      R.sessionKind(recording: false, voiceNote: false, headsetControl: true) == .resident)
check("只有 .playback 不能录", !K.playback.canRecord && K.call.canRecord && K.resident.canRecord && K.recordTransient.canRecord)
check("四种会话的日志名互不相同", Set([K.call, .resident, .recordTransient, .playback].map(\.description)).count == 4)

// MARK: - ⑤ 按下要不要切会话

print("按下切不切")
check("⭐ 共享模式、平时 ⇒ 按下要切", R.pressNeedsSwitch(recording: false, lingering: false, headsetControl: false))
check("⭐ 共享模式、松手后 linger 内再按 ⇒ 不切", !R.pressNeedsSwitch(recording: false, lingering: true, headsetControl: false))
check("独占音频 ⇒ 按下不切（零等待不变）", !R.pressNeedsSwitch(recording: false, lingering: false, headsetControl: true))
check("语音常开 ⇒ 按下不切", !R.pressNeedsSwitch(recording: true, lingering: false, headsetControl: false))
check("测试参数 + 独占 ⇒ 按下要切（平时被压成 .playback）",
      R.pressNeedsSwitch(recording: false, lingering: false, headsetControl: true, forcePlayback: true))
// linger 区间：钉需求不钉数字 —— 够「松手后想起来补一句」（≥1 秒），又不能把会话长时间留在可录（≤10 秒）。
check("linger ≥ 1 秒（连着补一句不用再切）", R.releaseLinger >= 1, "\(R.releaseLinger)")
check("linger ≤ 10 秒（省电的是挂一整天那部分，别留太久）", R.releaseLinger <= 10, "\(R.releaseLinger)")

// MARK: - ⑥ A / B 两档

print("两档")
check("⭐ 默认 A 省电档（Chris 08:15「默认先用 A」）", R.defaultMode == .saver)
check("⭐ A 档共享平时 ＝ 只放音", R.sessionKind(recording: false, voiceNote: false, headsetControl: false, mode: .saver) == .playback)
check("⭐ B 档共享平时 ＝ 可录（PlayAndRecord 常驻）", R.sessionKind(recording: false, voiceNote: false, headsetControl: false, mode: .fastest).canRecord)
check("⭐ B 档按下不切类别", !R.pressNeedsSwitch(recording: false, lingering: false, headsetControl: false, mode: .fastest))
check("⭐ A 档按下要切", R.pressNeedsSwitch(recording: false, lingering: false, headsetControl: false, mode: .saver))
check("B 档按下前后同一套（不改选项，连 setCategory 都不该触发）",
      R.sessionKind(recording: false, voiceNote: false, headsetControl: false, mode: .fastest)
          == R.sessionKind(recording: false, voiceNote: true, headsetControl: false, mode: .fastest))
check("两档在独占音频下一样（常驻）",
      R.sessionKind(recording: false, voiceNote: false, headsetControl: true, mode: .saver)
          == R.sessionKind(recording: false, voiceNote: false, headsetControl: true, mode: .fastest))
check("两档在语音常开下一样（通话）",
      R.sessionKind(recording: true, voiceNote: false, headsetControl: false, mode: .saver)
          == R.sessionKind(recording: true, voiceNote: false, headsetControl: false, mode: .fastest))
check("只有 B 档关平台语音处理", R.disablesPlatformVoiceProcessing(.fastest) && !R.disablesPlatformVoiceProcessing(.saver))
check("启动参数 B ⇒ B", R.mode(launchValue: "B") == .fastest)
check("启动参数 A ⇒ A", R.mode(launchValue: "A") == .saver)
check("小写 / 带空白也认", R.mode(launchValue: " b ") == .fastest && R.mode(launchValue: "a") == .saver)
check("没给 ⇒ 默认", R.mode(launchValue: nil) == R.defaultMode && R.mode(launchValue: "") == R.defaultMode)
check("乱给 ⇒ 默认（不因为打错字进 B 档）", R.mode(launchValue: "fast") == R.defaultMode && R.mode(launchValue: "C") == R.defaultMode)
check("档位日志名就是 A / B", R.Mode.saver.rawValue == "A" && R.Mode.fastest.rawValue == "B")

// MARK: - 「按下 → 真正录到声音」

print("延迟打点")
check("轮询间隔 ≤ 10 ms（量得出几十毫秒的差别）", R.firstAudioPoll <= 0.01)
check("超时 ≥ 1 秒（切会话慢的时候也能量到真实值，不被截断）", R.firstAudioTimeout >= 1)
let line = R.latencyLine(firstAudioMs: 312, sessionMs: 250, switched: true, mode: .saver)
check("日志行可 grep：PTT_LATENCY 前缀", line.hasPrefix("PTT_LATENCY "), line)
check("日志行字段齐", line.contains("mode=A") && line.contains("first_audio_ms=312") && line.contains("session_ms=250") && line.contains("switched=1"), line)
check("超时写 timeout", R.latencyLine(firstAudioMs: nil, sessionMs: 0, switched: false, mode: .fastest).contains("first_audio_ms=timeout"))
check("没切写 switched=0", R.latencyLine(firstAudioMs: 40, sessionMs: 1, switched: false, mode: .fastest).contains("switched=0"))

// MARK: - nonisolated 编译期断言：观察者在音频线程 / 后台队列上调这些

nonisolated func offMainCallsCompile() {
    _ = CCPTTAudioRules.sessionKind(recording: false, voiceNote: false, headsetControl: false)
    _ = CCPTTAudioRules.pressNeedsSwitch(recording: false, lingering: false, headsetControl: false)
    _ = CCPTTAudioRules.current
    _ = CCPTTAudioRules.mode(launchValue: "B")
    _ = CCPTTAudioRules.SessionKind.playback.description
}
offMainCallsCompile()

print("\(passed) 通过，\(failed) 失败")
exit(failed == 0 ? 0 : 1)
