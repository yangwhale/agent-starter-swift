// 离线单元测试：音频激活失败指数退避重试、中断/恢复模拟、后台挂麦短重试、挂断全部释放与重连恢复闸门。
// 运行：cat VoiceAgent/CloseCrab/CCAudioRecoveryRules.swift Tests/CCAudioRecoveryRulesTests.swift | xcrun swift -

import Foundation

var passed = 0
var failed = 0

func check(_ cond: Bool, _ msg: String, line: Int = #line) {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("FAIL [L\(line)]: \(msg)")
    }
}

// 1. 指数退避序列：1s / 2s / 4s / 8s / 15s / 30s（上限 30s，不停止）
do {
    let expected: [TimeInterval] = [1, 2, 4, 8, 15, 30, 30, 30]
    for (idx, exp) in expected.enumerated() {
        let got = CCAudioRecoveryRules.Backoff.delay(attempt: idx)
        check(got == exp, "attempt=\(idx) 退避应为 \(exp)s，实际 \(got)s")
    }
    check(CCAudioRecoveryRules.Backoff.delay(attempt: -1) == 1, "负 attempt 应安全钳位到 1s")
}

// 2. 模拟音频被打断 → 中断结束激活连续报 560557684 → 指数退避自动重试 → 亮可见提示条 → 最终恢复清空提示条
do {
    var st = CCAudioRecoveryRules.Backoff.State()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    check(!st.isFailing && !st.shouldShowBanner && st.bannerTitle == nil, "初始状态无失败、不亮条")

    // 第 1 次失败（11:18:07 中断结束瞬间 560557684）：退避 1s，暂不闪条
    let d1 = st.recordFailure(reason: "中断结束", error: "NSOSStatusErrorDomain Code=560557684 Session activation failed", now: t0)
    check(d1 == 1, "第 1 次失败应 1s 后重试，实际 \(d1)")
    check(st.failures == 1 && st.isFailing, "第 1 次失败应记 failures=1")
    check(!st.shouldShowBanner && st.bannerTitle == nil, "第 1 次瞬态失败先静默 1s 重试、不闪条")
    check(st.nextRetryAt == t0.addingTimeInterval(1), "nextRetryAt 应精确加 1s")

    // 第 2 次失败（1s 后自动重试仍失败）：退避 2s，立刻亮顶部可见提示条
    let d2 = st.recordFailure(reason: "自动重试#1", error: "560557684 Session activation failed", now: t0.addingTimeInterval(1))
    check(d2 == 2, "第 2 次失败应 2s 后重试，实际 \(d2)")
    check(st.failures == 2 && st.shouldShowBanner, "第 2 次仍失败应亮可见提示条")
    check(st.bannerTitle?.contains("2 次") == true, "提示条标题应含重试次数，实际 \(String(describing: st.bannerTitle))")
    check(st.bannerDetail?.contains("560557684") == true, "提示条详情应含错误摘要，实际 \(String(describing: st.bannerDetail))")

    // 第 3 次失败（回前台补试仍失败）：退避 4s，提示条更新到 3 次
    let d3 = st.recordFailure(reason: "回前台自检", error: "Session activation failed", now: t0.addingTimeInterval(3))
    check(d3 == 4 && st.failures == 3 && st.bannerTitle?.contains("3 次") == true, "第 3 次失败应退避 4s 并更新提示条")

    // 第 4 次重试成功：清空全部失败态与提示条，返回此前累计失败次数
    let prev = st.recordSuccess()
    check(prev == 3, "恢复成功应返回此前失败 3 次，实际 \(prev)")
    check(!st.isFailing && !st.shouldShowBanner && st.bannerTitle == nil && st.nextRetryAt == nil,
          "恢复成功后应彻底清空失败状态与提示条")

    // 恢复后再来一次打断失败，退避重新从 1s 起步
    let dAgain = st.recordFailure(reason: "中断结束", error: "560557684", now: t0.addingTimeInterval(60))
    check(dAgain == 1 && st.failures == 1, "恢复后再次失败应重新从 1s 起步")

    // 中途挂断全部或再次打断取消重试
    st.cancel()
    check(!st.isFailing && !st.shouldShowBanner && st.bannerTitle == nil, "cancel 应清零状态")
}

// 3. 错误文本截断：超长 NSError 描述不超过 49 字符且保留前段关键信息
do {
    let longErr = "Error Domain=NSOSStatusErrorDomain Code=560557684 \"Session activation failed\" UserInfo={NSLocalizedDescription=Session activation failed}"
    let short = CCAudioRecoveryRules.Backoff.shortError(longErr)
    check(short.count <= 49 && short.hasSuffix("…"), "长错误文案应截断，实际 len=\(short.count) \(short)")
    check(CCAudioRecoveryRules.Backoff.shortError("   ") == "Session activation failed", "空错误文案应有默认兜底")
}

// 4. AirPods 蓝牙重连后后台挂麦短退避重试（0.8s / 2.0s / 4.0s，有上限防死循环）
do {
    check(CCAudioRecoveryRules.BackgroundMicRetry.delay(attempt: 0) == 0.8, "第 1 次补起应 0.8s")
    check(CCAudioRecoveryRules.BackgroundMicRetry.delay(attempt: 1) == 2.0, "第 2 次补起应 2.0s")
    check(CCAudioRecoveryRules.BackgroundMicRetry.delay(attempt: 2) == 4.0, "第 3 次补起应 4.0s")
    check(CCAudioRecoveryRules.BackgroundMicRetry.delay(attempt: 3) == nil, "超过 3 次应停止补起")
}

// 5. Bug 2：挂断全部音频释放闸门（保留用户开关配置，挂断时撤掉全部占用，重连按原开关恢复）
do {
    // (a) 仅开「无手模式一」（独占开关关）→ 正常在线态
    var gate = CCAudioRecoveryRules.SessionGate(headsetControl: false, handsFreeMode1: true, idleSuspended: false, disconnected: false)
    check(!gate.isSessionSuspended && gate.effectiveExclusive && gate.allowsRecovery && gate.allowsHeadsetMute && gate.allowsSystemControls && gate.allowsBackgroundMic,
          "无手模式一在线时应全链路独占激活")

    // (b) 用户点「挂断全部」→ 保留 handsFreeMode1=true，但所有音频占用/自愈/耳机模式/NowPlaying/后台挂麦立即关闭
    gate.disconnected = true
    check(gate.handsFreeMode1 == true && gate.headsetControl == false, "挂断全部应保留用户原有开关配置")
    check(gate.isSessionSuspended, "挂断全部后应处于会话挂起释放态")
    check(!gate.effectiveExclusive, "挂断全部后生效独占必须为 false")
    check(!gate.allowsRecovery, "挂断全部后回前台 / 打断结束不得自愈抢回音频会话")
    check(!gate.allowsHeadsetMute, "挂断全部后必须退出耳机静音手势模式")
    check(!gate.allowsSystemControls, "挂断全部后必须撤掉 NowPlaying 与远程命令")
    check(!gate.allowsBackgroundMic, "挂断全部后后台挂麦不得再起")

    // (c) 挂断期间即使把独占开关也拨开，也不得在挂断态抢回会话
    gate.headsetControl = true
    check(!gate.effectiveExclusive && !gate.allowsRecovery, "挂断期间修改开关不应提前抢回音频会话")

    // (d) 用户点「重新连接」→ 取消 disconnected，按开关状态自动恢复
    gate.disconnected = false
    check(!gate.isSessionSuspended && gate.effectiveExclusive && gate.allowsRecovery && gate.allowsHeadsetMute && gate.allowsSystemControls && gate.allowsBackgroundMic,
          "重新连接后应按保存的开关状态自动恢复全部音频能力")

    // (e) 用户两个开关都关时重连 → 允许常规非独占恢复，但仍不占独占/耳机模式/NowPlaying
    gate.headsetControl = false
    gate.handsFreeMode1 = false
    check(!gate.isSessionSuspended && gate.allowsRecovery && !gate.effectiveExclusive && !gate.allowsHeadsetMute && !gate.allowsSystemControls,
          "双开关均关重连后应保持共享模式、不启独占")
}

// 6. 挂断全部执行顺序核对：先撤外围占用（停播/退耳机/停挂麦/撤NowPlaying），再断房停引擎，最后交还会话
do {
    let steps = CCAudioRecoveryRules.disconnectSteps
    let idxHeadset = steps.firstIndex(of: .exitExclusiveAndHeadset)!
    let idxMic = steps.firstIndex(of: .stopBackgroundMic)!
    let idxNP = steps.firstIndex(of: .clearNowPlaying)!
    let idxRooms = steps.firstIndex(of: .disconnectRooms)!
    let idxRelease = steps.firstIndex(of: .releaseAudioSession)!
    check(idxHeadset < idxRooms && idxMic < idxRooms && idxNP < idxRooms,
          "必须先撤独占/耳机模式/后台挂麦/NowPlaying，再断开房间")
    check(idxRooms < idxRelease, "必须先断房停掉 WebRTC 引擎，最后再 setActive(false) 交还音频会话")
    check(CCAudioRecoveryRules.disconnectReleaseFallbackDelays == [1.5, 3.0], "断房交还应保留 1.5s / 3.0s 兜底重试")
}

print("CCAudioRecoveryRulesTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
