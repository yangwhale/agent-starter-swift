// 按住说话时压低播放（`CCPTTAudioRules`）的测试。
//
// 要害（耗电案例第 8 项；12-20 08:42 撤回「按下才切类别」后，Chris 要求压低留着）：
//   按住说话时所有播放压到 duckGain（真压低、但不是静音）；静音房间 / 被时移压住的 bot 那张嘴仍是 0；
//   松手回 1。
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

// MARK: - 压低播放

print("压低播放")
check("没按 ⇒ 播放器原音量 1", R.playerVolume(ducked: false) == 1)
check("按着 ⇒ 播放器压到 duckGain", R.playerVolume(ducked: true) == R.duckGain)
// 钉需求：真的压低了（至少 −12 dB，漏进麦克风的比说话小得多），但不是彻底静音（还能隐约听见）。
check("⭐ duckGain 至少压 12 dB（≤ 0.25）", R.duckGain <= 0.25, "\(R.duckGain)")
check("duckGain 不是 0（压低不是暂停/静音）", R.duckGain > 0, "\(R.duckGain)")
for muted in [false, true] {
    for silenced in [false, true] {
        for isSpeaker in [false, true] {
            for ducked in [false, true] {
                let v = R.remoteVolume(muted: muted, silenced: silenced, isSpeaker: isSpeaker, ducked: ducked)
                let want: Double = (muted || (silenced && isSpeaker)) ? 0 : (ducked ? Double(R.duckGain) : 1)
                check("远程 muted=\(muted) silenced=\(silenced) speaker=\(isSpeaker) ducked=\(ducked) ⇒ \(want)", v == want, "实际 \(v)")
            }
        }
    }
}
check("⭐ 静音房间按住说话也还是 0（压低不能把静音的放出声）",
      R.remoteVolume(muted: true, silenced: false, isSpeaker: false, ducked: true) == 0)
check("⭐ 被时移压住的 bot 那张嘴按着也还是 0",
      R.remoteVolume(muted: false, silenced: true, isSpeaker: true, ducked: true) == 0)
check("silenced 只管 bot 那张嘴，语音助手照常（按着时压低）",
      R.remoteVolume(muted: false, silenced: true, isSpeaker: false, ducked: true) == Double(R.duckGain))
check("⭐ 松手回原音量（1，不是 duckGain）",
      R.remoteVolume(muted: false, silenced: false, isSpeaker: true, ducked: false) == 1)

check("⭐ 外放时按下才压低", R.shouldDuck(outputIsSpeaker: true))
check("⭐ 戴耳机 / 听筒时按下不压低（Chris 12-20 09:02）", !R.shouldDuck(outputIsSpeaker: false))

// MARK: - nonisolated 编译期断言：远程音轨的音量在 Task.detached 里设

nonisolated func offMainCallsCompile() {
    _ = CCPTTAudioRules.remoteVolume(muted: false, silenced: false, isSpeaker: false, ducked: false)
    _ = CCPTTAudioRules.playerVolume(ducked: true)
    _ = CCPTTAudioRules.shouldDuck(outputIsSpeaker: true)
}
offMainCallsCompile()

print("\(passed) 通过，\(failed) 失败")
exit(failed == 0 ? 0 : 1)
