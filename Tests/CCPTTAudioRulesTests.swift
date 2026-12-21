// 按住说话时暂停播放、松手继续（`CCPTTAudioRules`）的测试。
//
// 要害（耗电案例第 8 项；Chris 12-20 09:19–09:20 取代原来的「按下压低」，12-21 08:20 简化松手）：
//   这个房间在放（服务端说在放，或本机正放着这个房间的段）才暂停，没在放不动；
//   按住期间发过暂停 ⇒ 松手就继续，唯一例外是按住期间本机用户手动点了暂停 / 停止 / 跳过；不看停在哪段（12-21 00:18 卡死的教训）；
//   连按由最后一次松手继续；远程音量 静音 × 时移 × 按住说话 叠加。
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

check("⭐ 服务端在放 ⇒ 暂停", R.shouldPause(V(st: .playing, fid: "A"), localPlayingThisRoom: false))
check("服务端在放、本机也在放 ⇒ 暂停", R.shouldPause(V(st: .playing, fid: "A"), localPlayingThisRoom: true))
check("⭐ 服务端说停着、本机也没放 ⇒ 不动", !R.shouldPause(V(st: .paused, fid: "A"), localPlayingThisRoom: false))
check("⭐ 空闲、本机没放 ⇒ 不动（没在放什么都不做）", !R.shouldPause(V(st: .idle, fid: "A"), localPlayingThisRoom: false))
check("⭐ 本机正放着这个房间的段（服务端还没跟上 / 老服务端）⇒ 暂停",
      R.shouldPause(V(st: .idle, fid: "A"), localPlayingThisRoom: true))
check("⭐ 刚点了重播、服务端那版还没回来（本机先放起来了）⇒ 暂停",
      R.shouldPause(V(st: .idle, fid: "old"), localPlayingThisRoom: true))

// MARK: - 松手要不要继续（Chris 12-21 08:20：按住期间发过暂停，松手就继续）

check("⭐ 发过暂停、没手动 ⇒ 继续", R.shouldResume(paused: true, manualStop: false))
check("⭐ 没发过暂停 ⇒ 不继续（本来就没在放）", !R.shouldResume(paused: false, manualStop: false))
check("⭐ 按住期间手动点了暂停 / 停止 / 跳过 ⇒ 不继续", !R.shouldResume(paused: true, manualStop: true))
check("没发过暂停 ＋ 手动 ⇒ 不继续", !R.shouldResume(paused: false, manualStop: true))
check("⭐ 手动暂停挡继续", R.blocksResume(.pause))
check("⭐ 手动停止挡继续", R.blocksResume(.stop))
check("⭐ 手动跳过挡继续", R.blocksResume(.skip))
check("⭐ 继续 / 重播 / ±10 秒 / 一颗键不挡", !R.blocksResume(.other))

// 12-21 00:18 的场景：按下时这段还没真正开始放 / 刚换段 / 停成了「下一段先停住」/ App 以为的状态是旧的 ——
// 规则只吃「发没发过暂停」和「手动挡没挡」两样，这些情况一律继续。
func releaseAfter(_ pressedState: V, local: Bool, manual: R.Manual?) -> Bool? {
    guard R.shouldPause(pressedState, localPlayingThisRoom: local) else { return nil }   // 没停 ⇒ 松手什么都不发
    return R.shouldResume(paused: true, manualStop: manual.map(R.blocksResume) ?? false)
}
check("⭐ 12-21 场景：刚重播的旧段在放时按下 ⇒ 停，松手继续",
      releaseAfter(V(st: .playing, fid: "1a295f04dc4"), local: false, manual: nil) == true)
check("⭐ 段还没真正开始（服务端还在空闲、本机先放了）⇒ 停，松手继续",
      releaseAfter(V(st: .idle, fid: "A"), local: true, manual: nil) == true)
check("⭐ 按住期间换了段（下一段装好停在 0 秒）⇒ 照样继续（规则不看段）",
      releaseAfter(V(st: .playing, fid: "A"), local: false, manual: nil) == true)
check("按住期间用户点了重播 ⇒ 照样继续", releaseAfter(V(st: .playing, fid: "A"), local: false, manual: .other) == true)
check("按住期间用户点了暂停 ⇒ 不继续", releaseAfter(V(st: .playing, fid: "A"), local: false, manual: .pause) == false)
check("没在放时按下 ⇒ 松手什么都不发", releaseAfter(V(st: .idle, fid: "A"), local: false, manual: nil) == nil)

// 连按：第一次按下发了暂停，第一次松手的收尾还没做完就又按下（不再发暂停），最后一次松手负责继续。
// 这里用一个最小模型复刻 `CCPTTPause` 的账：有一笔 ⇒ 松手继续；收尾时 pressID 变了 ⇒ 留给下一次松手。
struct Ledger {
    var held = false, manual = false, pressID = 0, resumes = 0
    mutating func press(playing: Bool) {
        pressID += 1
        if held { return }                       // 上一笔还挂着：不再发暂停
        if R.shouldPause(V(st: playing ? .playing : .paused, fid: "A"), localPlayingThisRoom: false) { held = true }
    }
    func releaseID() -> Int { pressID }
    mutating func finishRelease(_ id: Int) {
        guard held, id == pressID else { return }
        held = false
        if R.shouldResume(paused: true, manualStop: manual) { resumes += 1 }
        manual = false
    }
}
var l = Ledger()
l.press(playing: true)
let r1 = l.releaseID()
l.press(playing: false)                          // 状态已经是停着（我们停的），第二次按下
l.finishRelease(r1)                              // 第一次松手的收尾：又按下了 ⇒ 不继续
check("⭐ 连按：第一次松手不继续（又按下了）", l.resumes == 0 && l.held)
let r2 = l.releaseID()
l.finishRelease(r2)
check("⭐ 连按：最后一次松手继续，只发一次", l.resumes == 1 && !l.held)
var l2 = Ledger()
l2.press(playing: false)
l2.finishRelease(l2.releaseID())
check("没在放时按下松手 ⇒ 一次继续都不发", l2.resumes == 0)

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

// MARK: - nonisolated 编译期断言：规则非主线程也能调（见 Tests/README.md「nonisolated」一节）

nonisolated func offMainCallsCompile() {
    _ = CCPTTAudioRules.shouldPause(V(st: .playing, fid: "A"), localPlayingThisRoom: false)
    _ = CCPTTAudioRules.shouldResume(paused: true, manualStop: false)
    _ = CCPTTAudioRules.blocksResume(.pause)
    _ = CCPTTAudioRules.remoteVolume(muted: false, silenced: false, isSpeaker: true, pttSilenced: true)   // 在 Task.detached 里调
}
offMainCallsCompile()

print("\(passed) 通过，\(failed) 失败")
exit(failed == 0 ? 0 : 1)
