// 「音量加键当按住说话」纯规则单测：
// 开关默认关、1.0 顶格压低到 <0.95、单次按键 65ms 确认触发与拨回原值、自恢复回声不误触发、
// AirPods 0–50ms 密集滑动（含 Δ=0 重复值）整串取消、路由切换保护窗、单步跳变过大过滤、
// 音量减保持正常、300ms 去抖、AVCaptureEventInteraction secondary 与 KVO 跨路去重、恢复核验容差。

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

typealias V = CCVolumePTTRules

// MARK: - 1. 开关关闭与开启压低 1.0 → 0.90

do {
    var e = V.Engine()
    check("默认关闭", !e.enabled)
    let offRes = e.onVolumeChange(old: 0.5, new: 0.55, now: 10.0)
    if case let .filtered(reason, _, _) = offRes {
        check("开关关时过滤", reason == "开关关闭", reason)
    } else {
        check("开关关时过滤", false, "\(offRes)")
    }

    let clamp1 = e.setEnabled(true, currentVolume: 1.0, now: 11.0)
    check("音量 1.0 开启时压低到 0.90", clamp1 == 0.90, "\(String(describing: clamp1))")
    let clamp2 = e.setEnabled(true, currentVolume: 0.95, now: 12.0)
    check("音量 0.95 开启时也压低到 0.90", clamp2 == 0.90, "\(String(describing: clamp2))")
    let noClamp = e.setEnabled(true, currentVolume: 0.60, now: 13.0)
    check("音量 0.60 开启时不压低", noClamp == nil)
}

// MARK: - 2. 单次大疆/机身音量+ 触发、自恢复回声过滤、第二次再触发（开始→发送）

do {
    var e = V.Engine()
    _ = e.setEnabled(true, currentVolume: 0.55, now: 100.0)

    let d1 = e.onVolumeChange(old: 0.55, new: 0.60, now: 101.0)
    if case let .holdPending(tok1, restoreTo, step, _) = d1 {
        check("第一次 Vol+ 进 65ms 确认窗且恢复目标=0.55", abs(restoreTo - 0.55) < 0.001 && abs(step - 0.05) < 0.001)
        let c1 = e.confirmPending(token: tok1, now: 101.070)
        if case let .trigger(src, r, _, _) = c1 {
            check("65ms 到期触发 KVO", src == .volumeKVO && abs((r ?? 0) - 0.55) < 0.001)
        } else {
            check("65ms 到期触发 KVO", false, "\(c1)")
        }
    } else {
        check("第一次 Vol+ 进确认窗", false, "\(d1)")
    }

    // 我们把音量拨回 0.55：产生的 KVO 回声必须被识别为「自恢复回声」且不影响下一次按键。
    e.noteSelfSetVolume(target: 0.55, now: 101.075)
    let echo = e.onVolumeChange(old: 0.60, new: 0.55, now: 101.110)
    if case let .filtered(reason, _, _) = echo {
        check("自恢复回声被识别过滤", reason == "自恢复回声", reason)
    } else {
        check("自恢复回声被识别过滤", false, "\(echo)")
    }

    // 500ms 后第二次按 Vol+（结束并发送）必须通过。
    let d2 = e.onVolumeChange(old: 0.55, new: 0.60, now: 101.600)
    if case let .holdPending(tok2, _, _, _) = d2 {
        let c2 = e.confirmPending(token: tok2, now: 101.670)
        if case let .trigger(src, _, _, _) = c2 {
            check("第二次 Vol+ 正常触发（发送）", src == .volumeKVO)
        } else {
            check("第二次 Vol+ 正常触发（发送）", false, "\(c2)")
        }
    } else {
        check("第二次 Vol+ 进确认窗", false, "\(d2)")
    }
}

// MARK: - 3. AirPods 0–50ms 密集滑动（含 Δ=0 重复值）整串被取消

do {
    var e = V.Engine()
    _ = e.setEnabled(true, currentVolume: 0.50, now: 200.0)

    // 模拟真实 11:57 日志：0ms 升 0.05，1ms 重复值，32ms 重复值，33ms 再升 0.05
    let first = e.onVolumeChange(old: 0.50, new: 0.55, now: 201.000)
    guard case let .holdPending(tok, _, _, _) = first else {
        check("AirPods 首条先暂挂", false, "\(first)")
        exit(1)
    }
    let dup = e.onVolumeChange(old: 0.55, new: 0.55, now: 201.005)
    if case let .filtered(reason, _, _) = dup {
        check("5ms 后重复值取消待定（判 AirPods 密集滑动）", reason.contains("AirPods密集滑动"), reason)
    } else {
        check("5ms 后重复值取消待定", false, "\(dup)")
    }
    let burst2 = e.onVolumeChange(old: 0.55, new: 0.60, now: 201.037)
    if case let .filtered(reason, _, _) = burst2 {
        check("32ms 后后续升高继续被压制", reason.contains("AirPods密集滑动"), reason)
    } else {
        check("32ms 后后续升高继续被压制", false, "\(burst2)")
    }
    // 65ms 定时器到期时，token 已被取消，不能触发！
    let expired = e.confirmPending(token: tok, now: 201.070)
    if case let .filtered(reason, _, _) = expired {
        check("原定时器到期不会误触发", reason == "待定已取消", reason)
    } else {
        check("原定时器到期不会误触发", false, "\(expired)")
    }

    // 静默超过 150ms 后，一次干净的按键重新可用。
    let clean = e.onVolumeChange(old: 0.60, new: 0.65, now: 201.500)
    if case let .holdPending(tok2, _, _, _) = clean {
        let c = e.confirmPending(token: tok2, now: 201.570)
        if case .trigger = c { check("AirPods 滑动结束后单次按键恢复可用", true) }
        else { check("AirPods 滑动结束后单次按键恢复可用", false, "\(c)") }
    } else {
        check("AirPods 滑动结束后单次按键恢复可用", false, "\(clean)")
    }
}

// MARK: - 4. 音量减、路由切换保护、大跳变、300ms 去抖

do {
    var e = V.Engine()
    _ = e.setEnabled(true, currentVolume: 0.60, now: 300.0)

    let dn = e.onVolumeChange(old: 0.60, new: 0.55, now: 301.0)
    if case let .filtered(reason, _, _) = dn {
        check("音量减保持正常调低不触发", reason.contains("音量减"), reason)
    } else {
        check("音量减保持正常调低不触发", false, "\(dn)")
    }

    // 路由切换后 600ms 内过滤
    e.noteRouteChanged(currentVolume: 0.55, now: 302.0)
    let afterRoute = e.onVolumeChange(old: 0.55, new: 0.60, now: 302.3)
    if case let .filtered(reason, _, _) = afterRoute {
        check("路由切换保护窗内过滤", reason == "路由切换保护窗", reason)
    } else {
        check("路由切换保护窗内过滤", false, "\(afterRoute)")
    }

    // 单步跳变过大（如蓝牙切换 +0.30）过滤
    let bigJump = e.onVolumeChange(old: 0.30, new: 0.60, now: 304.0)
    if case let .filtered(reason, _, _) = bigJump {
        check("单步大跳变 +0.30 过滤", reason == "单步跳变过大", reason)
    } else {
        check("单步大跳变 +0.30 过滤", false, "\(bigJump)")
    }

    // 300ms 去抖：刚触发完 150ms 内再来一次被挡
    if case let .holdPending(t1, _, _, _) = e.onVolumeChange(old: 0.60, new: 0.65, now: 306.0) {
        _ = e.confirmPending(token: t1, now: 306.065)
    }
    let tooSoon = e.onVolumeChange(old: 0.65, new: 0.70, now: 306.200)
    if case let .filtered(reason, _, _) = tooSoon {
        check("300ms 去抖挡住连按", reason == "300ms去抖忽略", reason)
    } else {
        check("300ms 去抖挡住连按", false, "\(tooSoon)")
    }
}

// MARK: - 5. AVCaptureEventInteraction secondary 触发与 KVO 双路去重

do {
    var e = V.Engine()
    _ = e.setEnabled(true, currentVolume: 0.50, now: 400.0)

    // primary 与 ended 忽略
    let prim = e.onCaptureEvent(button: .primary, phaseBegan: true, now: 401.0)
    if case .filtered = prim { check("快门 primary 忽略", true) } else { check("快门 primary 忽略", false) }
    let ended = e.onCaptureEvent(button: .secondary, phaseBegan: false, now: 401.1)
    if case .filtered = ended { check("快门 ended 忽略", true) } else { check("快门 ended 忽略", false) }

    // secondary began 立即触发；紧接着 20ms 后 KVO 也到了 ⇒ 必须去重
    let cap = e.onCaptureEvent(button: .secondary, phaseBegan: true, now: 402.0)
    if case let .trigger(src, r, _, _) = cap {
        check("快门 secondary 立即触发且无需拨回音量", src == .captureSecondary && r == nil)
    } else {
        check("快门 secondary 立即触发", false, "\(cap)")
    }
    let kvoDup = e.onVolumeChange(old: 0.50, new: 0.55, now: 402.020)
    if case let .filtered(reason, _, _) = kvoDup {
        check("快门先到时 KVO 300ms 内去重", reason.contains("去重"), reason)
    } else {
        check("快门先到时 KVO 300ms 内去重", false, "\(kvoDup)")
    }

    // 反过来：KVO 先挂起 65ms，第 10ms 快门到了 ⇒ 快门抢先触发并取消待定 KVO，不双触！
    guard case let .holdPending(tok, _, _, _) = e.onVolumeChange(old: 0.55, new: 0.60, now: 403.000) else {
        check("KVO 先挂起", false)
        exit(1)
    }
    let capWins = e.onCaptureEvent(button: .secondary, phaseBegan: true, now: 403.010)
    if case let .trigger(src, _, _, _) = capWins {
        check("KVO 挂起期间快门到达立即触发", src == .captureSecondary)
    } else {
        check("KVO 挂起期间快门到达立即触发", false, "\(capWins)")
    }
    let kvoCanceled = e.confirmPending(token: tok, now: 403.070)
    if case .filtered = kvoCanceled {
        check("原 KVO 待定已被取消绝不双触", true)
    } else {
        check("原 KVO 待定已被取消绝不双触", false, "\(kvoCanceled)")
    }
}

// MARK: - 6. 恢复核验与日志格式

do {
    check("恢复成功在容差内", V.verifyRestore(target: 0.55, actual: 0.55) && V.verifyRestore(target: 0.55, actual: 0.56))
    check("后台未生效（实际仍在 0.60）如实判失败", !V.verifyRestore(target: 0.55, actual: 0.60))
    let line = V.logLine(source: "KVO", appState: .locked, step: 0.05, gapMs: 1120,
                         route: "入=USBAudio 出=AirPods", outcome: "触发→开始说话")
    check("日志含来源/状态/步长/间隔/路由/结果",
          line.contains("来源=KVO") && line.contains("状态=锁屏") && line.contains("步长=+0.05000")
          && line.contains("间隔=1120ms") && line.contains("路由=[入=USBAudio 出=AirPods]"), line)
}

print(failed == 0 ? "✓ \(passed) 条全过" : "✗ \(failed) 条失败 / \(passed) 条通过")
exit(failed == 0 ? 0 : 1)
