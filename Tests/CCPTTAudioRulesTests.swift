// 按住说话时暂停播放、松手继续（`CCPTTAudioRules`）的测试。
//
// 要害（耗电案例第 8 项；Chris 12-20 09:19–09:20 取代原来的「按下压低」）：
//   这个房间在放（服务端说在放，或本机正放着这个房间的段）才暂停，没在放不动；
//   松手只在「是我们停的、而且停着的还是那样」时继续 —— 期间手动操作过、别的设备按了继续 / 重播 / 跳过 / 停止，都不自作主张；
//   暂停撞上换段（服务端记成「下一段先停住」）也认得出是我们停的。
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
typealias V = CCPTTAudioRules.View

// MARK: - 按下要不要停

let playingA = V(st: .playing, fid: "A", queue: ["B", "C"])
check("⭐ 服务端在放 ⇒ 暂停", R.shouldPause(playingA, localPlayingThisRoom: false))
check("服务端在放、本机也在放 ⇒ 暂停", R.shouldPause(playingA, localPlayingThisRoom: true))
check("⭐ 服务端说停着、本机也没放 ⇒ 不动", !R.shouldPause(V(st: .paused, fid: "A"), localPlayingThisRoom: false))
check("⭐ 空闲、本机没放 ⇒ 不动（没在放什么都不做）", !R.shouldPause(V(st: .idle, fid: "A"), localPlayingThisRoom: false))
check("空闲但两段之间先停住、本机没放 ⇒ 不动", !R.shouldPause(V(st: .idle, fid: "A", hold: true), localPlayingThisRoom: false))
check("⭐ 本机正放着这个房间的段（服务端还没跟上 / 老服务端）⇒ 暂停",
      R.shouldPause(V(st: .idle, fid: "A"), localPlayingThisRoom: true))
check("记下的那笔 ＝ 按下时的当前段 ＋ 排在后面的段", R.hold(for: playingA) == R.Hold(fid: "A", queue: ["B", "C"]))

// MARK: - 松手要不要继续

let h = R.hold(for: playingA)
check("⭐ 我们停的、还停在那段 ⇒ 继续", R.shouldResume(h, manual: false, now: V(st: .paused, fid: "A")))
check("⭐ 按下时没停（没在放）⇒ 不继续", !R.shouldResume(nil, manual: false, now: V(st: .paused, fid: "A")))
check("没停 ＋ 现在在放 ⇒ 不继续", !R.shouldResume(nil, manual: false, now: V(st: .playing, fid: "A")))
check("⭐ 期间本机手动按过 ⇒ 不继续（就算还停在那段）", !R.shouldResume(h, manual: true, now: V(st: .paused, fid: "A")))
check("期间手动按过 ＋ 两段之间先停住 ⇒ 不继续", !R.shouldResume(h, manual: true, now: V(st: .idle, fid: "A", hold: true)))
check("⭐ 已经在放（别的设备按了继续）⇒ 不继续", !R.shouldResume(h, manual: false, now: V(st: .playing, fid: "A")))
check("⭐ 在放别的段（别的设备跳过 / 重播）⇒ 不继续", !R.shouldResume(h, manual: false, now: V(st: .playing, fid: "B")))
check("⭐ 空闲（被停止 / 放完）⇒ 不继续", !R.shouldResume(h, manual: false, now: V(st: .idle, fid: "A")))
check("⭐ 暂停撞上换段：两段之间先停住 ⇒ 继续（取消先停住）",
      R.shouldResume(h, manual: false, now: V(st: .idle, fid: "A", hold: true)))
check("⭐ 暂停撞上换段：下一段装好停在 0 秒 ⇒ 继续", R.shouldResume(h, manual: false, now: V(st: .paused, fid: "B")))
check("排得更后的段停着 ⇒ 也是我们停的那串，继续", R.shouldResume(h, manual: false, now: V(st: .paused, fid: "C")))
check("⭐ 停在一段不相干的段上（别的设备重播了旧段再停）⇒ 不继续",
      !R.shouldResume(h, manual: false, now: V(st: .paused, fid: "Z")))
check("停着但 fid 空 ⇒ 不继续", !R.shouldResume(R.Hold(fid: "", queue: []), manual: false, now: V(st: .paused, fid: "")))
let localOnly = R.hold(for: V(st: .idle, fid: "A"))
check("本机在放、服务端空闲时停的：服务端停成「先停住」⇒ 继续",
      R.shouldResume(localOnly, manual: false, now: V(st: .idle, fid: "A", hold: true)))

// 全表：继续 ⇔ 没手动 且 （停在 A/B/C 之一 或 空闲且先停住）
for manual in [false, true] {
    for st in [R.Play.playing, .paused, .idle] {
        for fid in ["A", "B", "Z", ""] {
            for hold in [false, true] {
                let got = R.shouldResume(h, manual: manual, now: V(st: st, fid: fid, hold: hold))
                let want = !manual && ((st == .paused && ["A", "B", "C"].contains(fid)) || (st == .idle && hold))
                check("全表 manual=\(manual) \(st) \(fid) hold=\(hold)", got == want, "得 \(got) 应 \(want)")
            }
        }
    }
}

// MARK: - 按下当场静掉远程音轨：跟静音 / 时移压着叠加，松手按原设置还原（Chris 12-20 09:32）

for muted in [false, true] {
    for silenced in [false, true] {
        for isSpeaker in [false, true] {
            for ptt in [false, true] {
                let got = R.remoteVolume(muted: muted, silenced: silenced, isSpeaker: isSpeaker, pttSilenced: ptt)
                let want: Double = (muted || ptt || (silenced && isSpeaker)) ? 0 : 1
                check("远程音量 muted=\(muted) silenced=\(silenced) speaker=\(isSpeaker) ptt=\(ptt)", got == want, "得 \(got) 应 \(want)")
            }
        }
    }
}
check("⭐ 按住说话中 ⇒ 远程音轨 0（不等服务端停推流）",
      R.remoteVolume(muted: false, silenced: false, isSpeaker: true, pttSilenced: true) == 0)
check("⭐ 按住说话中 ⇒ 别人的音轨（非 speaker）也 0",
      R.remoteVolume(muted: false, silenced: false, isSpeaker: false, pttSilenced: true) == 0)
check("⭐ 松手还原：没静音的房间回 1", R.remoteVolume(muted: false, silenced: false, isSpeaker: true, pttSilenced: false) == 1)
check("⭐ 松手还原：静音的房间仍是 0", R.remoteVolume(muted: true, silenced: false, isSpeaker: true, pttSilenced: false) == 0)
check("松手还原：时移压着的 bot 那张嘴仍是 0", R.remoteVolume(muted: false, silenced: true, isSpeaker: true, pttSilenced: false) == 0)
check("⭐ 要继续 ⇒ 远程等继续回来再还原", R.restoreRemoteAfterResume(resuming: true))
check("⭐ 不继续 ⇒ 远程马上还原", !R.restoreRemoteAfterResume(resuming: false))

// MARK: - nonisolated 编译期断言：规则非主线程也能调（见 Tests/README.md「nonisolated」一节）

nonisolated func offMainCallsCompile() {
    _ = CCPTTAudioRules.shouldPause(V(st: .playing, fid: "A"), localPlayingThisRoom: false)
    _ = CCPTTAudioRules.hold(for: V(st: .playing, fid: "A"))
    _ = CCPTTAudioRules.shouldResume(nil, manual: false, now: V(st: .idle, fid: ""))
    _ = CCPTTAudioRules.remoteVolume(muted: false, silenced: false, isSpeaker: true, pttSilenced: true)   // 在 Task.detached 里调
}
offMainCallsCompile()

print("\(passed) 通过，\(failed) 失败")
exit(failed == 0 ? 0 : 1)
