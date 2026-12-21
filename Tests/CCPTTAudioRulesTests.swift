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

// MARK: - 继续的可靠性：重试、按下取消、欠账与重连补发（Chris 12-21 08:45）

check("⭐ 重试间隔 0.5 / 1 / 2 秒", R.resumeRetryDelays == [0.5, 1, 2])
check("第一次就收到回执 ⇒ 停", R.nextResumeStep(attempt: 0, acked: true) == .done)
check("⭐ 第一次没回执 ⇒ 0.5 秒后重试", R.nextResumeStep(attempt: 0, acked: false) == .retry(after: 0.5))
check("第二次没回执 ⇒ 1 秒后重试", R.nextResumeStep(attempt: 1, acked: false) == .retry(after: 1))
check("第三次没回执 ⇒ 2 秒后重试", R.nextResumeStep(attempt: 2, acked: false) == .retry(after: 2))
check("⭐ 第四次还没回执 ⇒ 记欠账", R.nextResumeStep(attempt: 3, acked: false) == .owe)
check("第四次收到回执 ⇒ 停", R.nextResumeStep(attempt: 3, acked: true) == .done)
// 整条序列：一直失败 ⇒ 一共发 4 次、睡 0.5+1+2 秒、最后欠账
do {
    var attempt = 0, sends = 0, slept = 0.0
    var last = R.ResumeStep.done
    loop: while true {
        sends += 1
        last = R.nextResumeStep(attempt: attempt, acked: false)
        switch last {
        case let .retry(d): slept += d; attempt += 1
        default: break loop
        }
    }
    check("⭐ 一直失败：发 4 次、共等 3.5 秒、欠账", sends == 4 && slept == 3.5 && last == .owe, "\(sends) \(slept) \(last)")
}
check("⭐ 欠着、没按着、没在发 ⇒ 连上就补发", R.replayOwed(owed: true, holding: false, sending: false))
check("没欠 ⇒ 不补", !R.replayOwed(owed: false, holding: false, sending: false))
check("⭐ 正按着说话 ⇒ 不补（那次松手会发）", !R.replayOwed(owed: true, holding: true, sending: false))
check("正在发 ⇒ 不重复补", !R.replayOwed(owed: true, holding: false, sending: true))
check("⭐ 上次的继续还在重试 / 欠着时按下 ⇒ 照样停（松手由这次发继续）",
      R.shouldPause(V(st: .paused, fid: "A"), localPlayingThisRoom: false, resumePending: true))
check("没有欠的、停着时按下 ⇒ 不动", !R.shouldPause(V(st: .paused, fid: "A"), localPlayingThisRoom: false, resumePending: false))

// 最小模型复刻 `CCPTTPause` 的继续账：重试中按下取消、欠账、手动清欠、连上补发。
struct ResumeModel {
    var retrying = false, owed = false, holding = false, sentResumes = 0
    mutating func releaseSendsResume() { retrying = true; sentResumes += 1 }
    mutating func allAttemptsFailed() { retrying = false; owed = true }
    mutating func press(serverPaused: Bool) {
        let pending = retrying || owed
        retrying = false                      // 取消重试
        owed = false                          // 欠账交给这次松手
        holding = R.shouldPause(V(st: serverPaused ? .paused : .playing, fid: "A"), localPlayingThisRoom: false,
                                resumePending: pending)
    }
    mutating func release() { if holding { holding = false; releaseSendsResume() } }
    mutating func manual(_ m: R.Manual) { if R.blocksResume(m) { owed = false; retrying = false } }
    mutating func connectionUp() {
        if R.replayOwed(owed: owed, holding: holding, sending: retrying) { owed = false; releaseSendsResume() }
    }
}
do {
    var m = ResumeModel()
    m.releaseSendsResume()
    m.press(serverPaused: true)               // 重试途中又按下
    check("⭐ 重试途中按下 ⇒ 重试取消，这次照样停", !m.retrying && m.holding)
    m.release()
    check("⭐ 松手 ⇒ 由这次发继续", m.retrying && m.sentResumes == 2)
}
do {
    var m = ResumeModel()
    m.releaseSendsResume(); m.allAttemptsFailed()
    check("几次都失败 ⇒ 欠账", m.owed && !m.retrying)
    m.connectionUp()
    check("⭐ 重连 ⇒ 补发一次、欠账清掉", !m.owed && m.retrying && m.sentResumes == 2)
    m.connectionUp()
    check("补发中再连一次 ⇒ 不重复发", m.sentResumes == 2)
}
do {
    var m = ResumeModel()
    m.releaseSendsResume(); m.allAttemptsFailed()
    m.manual(.pause)
    check("⭐ 欠着时手动点了暂停 ⇒ 欠账清掉", !m.owed)
    m.connectionUp()
    check("⭐ 之后重连 ⇒ 不补发", m.sentResumes == 1)
    var n = ResumeModel()
    n.releaseSendsResume(); n.allAttemptsFailed(); n.manual(.other)
    check("欠着时点了重播 / ±10 秒 ⇒ 欠账还在", n.owed)
    var k = ResumeModel()
    k.releaseSendsResume(); k.manual(.stop)
    check("重试途中手动停止 ⇒ 重试停掉", !k.retrying)
}
do {
    var m = ResumeModel()
    m.releaseSendsResume(); m.allAttemptsFailed()
    m.press(serverPaused: true)               // 欠着时按下（服务端还卡在暂停）
    check("⭐ 欠着时按下 ⇒ 照样停、欠账交给这次", m.holding && !m.owed)
    m.connectionUp()
    check("按着时连上 ⇒ 不补", m.sentResumes == 1)
    m.release()
    check("⭐ 松手 ⇒ 发继续", m.sentResumes == 2)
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

// MARK: - nonisolated 编译期断言：规则非主线程也能调（见 Tests/README.md「nonisolated」一节）

nonisolated func offMainCallsCompile() {
    _ = CCPTTAudioRules.shouldPause(V(st: .playing, fid: "A"), localPlayingThisRoom: false)
    _ = CCPTTAudioRules.shouldResume(paused: true, manualStop: false)
    _ = CCPTTAudioRules.blocksResume(.pause)
    _ = CCPTTAudioRules.nextResumeStep(attempt: 0, acked: false)
    _ = CCPTTAudioRules.replayOwed(owed: true, holding: false, sending: false)
    _ = CCPTTAudioRules.remoteVolume(muted: false, silenced: false, isSpeaker: true, pttSilenced: true)   // 在 Task.detached 里调
}
offMainCallsCompile()

print("\(passed) 通过，\(failed) 失败")
exit(failed == 0 ? 0 : 1)
