// 耳机静音手势 ＝ 按住说话（`CCHeadsetMuteRules`，Chris 2026-12-22 17:42 / 17:46）。跑法见 Tests/README.md：
// 跑法：python3 tools/run-offline-tests.py CCHeadsetMuteRulesTests
// deps: CCHeadsetMuteRules.swift
import Foundation

var passed = 0, failed = 0
func check(_ l: String, _ c: Bool, _ d: String = "") {
    if c { passed += 1 } else { failed += 1; print("  ✗ \(l) \(d)") }
}
typealias R = CCHeadsetMuteRules
let t0 = Date(timeIntervalSince1970: 1000)

// 什么时候在模式里：16 种组合只有一种进
for m in 0 ..< 16 {
    let e = m & 1 != 0, b = m & 2 != 0, x = m & 4 != 0, o = m & 8 != 0
    check("模式 \(m)", R.shouldBeActive(exclusive: e, bluetoothInput: b, externalMic: x, micAlwaysOn: o) == (m == 3))
}

// Chris 的场景：进模式静音 → 捏一下说 → 再捏发送 → 再来一轮
do {
    var s = R.State()
    check("不在模式里：手势不管", s.changed(muted: true, held: false, at: t0).isEmpty)
    check("进模式先静音", s.enter() == [.setMuted(true)])
    check("重复进不动", s.enter().isEmpty)
    check("自己设静音的回声不管", s.changed(muted: true, held: false, at: t0).isEmpty)
    for i in 1 ... 3 {
        check("第 \(i) 轮：解除静音 → 按下", s.changed(muted: false, held: false, at: t0) == [.press])
        check("开录前不用再解除", s.recordingWillStart().isEmpty)
        check("第 \(i) 轮：静音 → 松开", s.changed(muted: true, held: true, at: t0) == [.release])
        check("录完不用再静", s.recordingDidEnd().isEmpty)
    }
}
// 按下没被接：静回去，下一捏仍是开始
do {
    var s = R.State(); _ = s.enter()
    _ = s.changed(muted: false, held: false, at: t0)
    check("没被接 → 静回去", s.pressRefused() == [.setMuted(true)])
    check("回声不管", s.changed(muted: true, held: false, at: t0).isEmpty)
    check("下一捏仍是开始说", s.changed(muted: false, held: false, at: t0) == [.press])
}
// 屏幕按钮按下：先解除静音（回声不能再触发一次按下），松手后回到静音
do {
    var s = R.State(); _ = s.enter()
    check("屏幕按下 → 解除静音", s.recordingWillStart() == [.setMuted(false)])
    check("回声不触发按下", s.changed(muted: false, held: true, at: t0).isEmpty)
    check("录完 → 静音", s.recordingDidEnd() == [.setMuted(true)])
    check("回声不触发松开", s.changed(muted: true, held: false, at: t0).isEmpty)
}
// 说到最长时长自动结束：回到静音，下一捏是开始不是结束
do {
    var s = R.State(); _ = s.enter()
    _ = s.changed(muted: false, held: false, at: t0)
    check("自动结束 → 静音", s.recordingDidEnd() == [.setMuted(true)])
    check("下一捏是开始", s.changed(muted: false, held: false, at: t0) == [.press])
}
// 出模式：一定解除静音；正在讲的发出去
do {
    var s = R.State(); _ = s.enter()
    check("闲着出：解除静音", s.exit(held: false) == [.setMuted(false)])
    check("出过不再动", s.exit(held: false).isEmpty)
    check("出模式后录音不碰静音", s.recordingWillStart().isEmpty && s.recordingDidEnd().isEmpty && s.pressRefused().isEmpty)
    _ = s.enter(); _ = s.changed(muted: false, held: false, at: t0)
    check("讲着出：先发出去再解除", s.exit(held: true) == [.release, .setMuted(false)])
}
// 进模式时设静音失败（系统其实没静音）：第一捏把两边对上，第二捏开始说，不会反着来
do {
    var s = R.State(); _ = s.enter(); s.sync(muted: false)
    check("第一捏变静音、没在录：不动", s.changed(muted: true, held: false, at: t0).isEmpty)
    check("第二捏：开始说", s.changed(muted: false, held: false, at: t0) == [.press])
}
// 同一下既来静音手势又来播放键
do {
    var s = R.State(); _ = s.enter()
    check("没手势：遥控照常", !s.swallowsRemoteSingle(at: t0))
    _ = s.changed(muted: false, held: false, at: t0)
    check("0.3 秒后的遥控是同一下", s.swallowsRemoteSingle(at: t0 + 0.3))
    check("0.9 秒后算新的一下", !s.swallowsRemoteSingle(at: t0 + 0.9))
    check("时钟倒退不吞", !s.swallowsRemoteSingle(at: t0 - 1))
}
// 进模式 0.6s 防回声窗：复现 12-27 11:34:55.420（+64ms）与 11:19:51.662（+72ms/+108ms）假「解除静音→静音」
do {
    var s = R.State()
    check("进模式设静音", s.enter(at: t0) == [.setMuted(true)])
    check("窗内 +64ms 假解除静音 → 忽略，不触发按下", s.changed(muted: false, held: false, at: t0 + 0.064).isEmpty)
    check("窗内 +64ms 后账本仍保持静音", s.muted == true)
    check("窗内 +64ms 紧随的静音通知 → 忽略，不触发松开", s.changed(muted: true, held: false, at: t0 + 0.064).isEmpty)
    check("窗内 +72ms/+108ms 同理全部忽略",
          s.changed(muted: false, held: false, at: t0 + 0.072).isEmpty
          && s.changed(muted: true, held: false, at: t0 + 0.108).isEmpty)
    check("窗内仍在 isInEnterEchoWindow", s.isInEnterEchoWindow(at: t0 + 0.59))
    check("出窗后不再处于防回声窗", !s.isInEnterEchoWindow(at: t0 + 0.60))
    check("出窗后 +0.65s 真实捏耳机 → 正常按下", s.changed(muted: false, held: false, at: t0 + 0.65) == [.press])
    check("再捏 → 正常松开发送", s.changed(muted: true, held: true, at: t0 + 2.0) == [.release])
    _ = s.exit(held: false)
    check("出模式后清掉 enteredAt", s.enteredAt == nil)
}
print("CCHeadsetMuteRules: \(passed) 通过, \(failed) 失败")
exit(failed == 0 ? 0 : 1)
