// 按住说话时暂停播放、松手继续（`CCPTTAudioRules`）的测试。
//
// 要害（耗电案例第 8 项；Chris 12-20 09:20 取代按下压低，12-21 08:57 改成直接复用播放控制按钮）：
//   这个房间在放（服务端说在放，或本机正放着这个房间的段）⇒ 按下等于点「暂停」、松手等于点「播放」；没在放两头都不点；
//   唯一例外：按住期间手动点了暂停 / 停止 / 跳过，松手不点播放；远程音量 静音 × 时移 × 按住说话 叠加。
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

// MARK: - 松手要不要点播放（Chris 12-21 08:57：按下点过暂停 ⇒ 松手点播放，对称）

check("⭐ 按下点过暂停、没手动 ⇒ 松手点播放", R.shouldResume(paused: true, manualStop: false))
check("⭐ 按下没点暂停（没在放）⇒ 松手什么都不点", !R.shouldResume(paused: false, manualStop: false))
check("⭐ 按住期间手动点了暂停 / 停止 / 跳过 ⇒ 松手不点播放", !R.shouldResume(paused: true, manualStop: true))
check("没点暂停 ＋ 手动 ⇒ 不点", !R.shouldResume(paused: false, manualStop: true))
check("手动暂停挡播放", R.blocksResume(.pause))
check("⭐ 手动停止挡播放（停止后再点播放会从头重播）", R.blocksResume(.stop))
check("手动跳过挡播放", R.blocksResume(.skip))
check("继续 / 重播 / ±10 秒 / 一颗键不挡", !R.blocksResume(.other))

// 按下 → 松手，对称：按下在放 ⇒ 点暂停、松手点播放；按下没在放 ⇒ 两头都不点
func pressRelease(_ v: V, local: Bool) -> (pause: Bool, resume: Bool) {
    let p = R.shouldPause(v, localPlayingThisRoom: local)
    return (p, R.shouldResume(paused: p, manualStop: false))
}
check("⭐ 在放时按住说话 ⇒ 点暂停、松手点播放", pressRelease(V(st: .playing, fid: "A"), local: false) == (true, true))
check("⭐ 本机在放（服务端还没跟上）⇒ 点暂停、松手点播放", pressRelease(V(st: .idle, fid: "A"), local: true) == (true, true))
check("⭐ 没在放 ⇒ 两头都不点", pressRelease(V(st: .idle, fid: "A"), local: false) == (false, false))
check("⭐ 已经停着（用户自己停的）⇒ 两头都不点，不替他放起来", pressRelease(V(st: .paused, fid: "A"), local: false) == (false, false))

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

// MARK: - 本机放本地文件（接管 live 段 / 本地在放）时 bot 那张嘴必须是 0，重播 / 播放 / 按住说话前后都成立（12-21 13:28）

do {
    // 一串事件后各算一次目标：silenced ＝ 本机接管中（重播 / 播放本机有文件时）
    let speaker = { (silenced: Bool, ptt: Bool) in
        R.remoteVolume(muted: false, silenced: silenced, isSpeaker: true, pttSilenced: ptt)
    }
    check("⭐ 本机放本地文件 ⇒ bot 那张嘴 0", speaker(true, false) == 0)
    check("⭐ 本机放本地文件 ＋ 按住说话按下 ⇒ 0", speaker(true, true) == 0)
    check("⭐ 本机放本地文件 ＋ 按住说话松手（ptt 撤掉）⇒ 仍 0，不还成 1", speaker(true, false) == 0)
    check("⭐ 重播 / 播放（接管开着）⇒ 0", speaker(true, false) == 0)
    check("接管撤掉（放完 / 交还直播流）⇒ 回 1", speaker(false, false) == 1)
    check("别人的音轨不受接管影响",
          R.remoteVolume(muted: false, silenced: true, isSpeaker: false, pttSilenced: false) == 1)
    // 「最后一次赢」：同一条轨按事件顺序算出的最后一个目标就是该有的音量（执行层当场写，不在后台任务里乱序落地）
    let events: [(Bool, Bool)] = [(false, true), (false, false), (true, false)]   // 按下、松手、点重播接管
    check("⭐ 按下 → 松手 → 点重播接管：最后的目标是 0", events.map { speaker($0.0, $0.1) }.last == 0)
}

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
