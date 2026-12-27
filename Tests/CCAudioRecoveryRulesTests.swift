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

// 5. Bug 2 & 合并开关：挂断全部音频释放闸门 + 「语音常开」/「点头说话」依赖关系
do {
    // (a) 「语音常开」开 + 「点头说话」开 → 正常在线态
    var gate = CCAudioRecoveryRules.SessionGate(headsetControl: true, handsFreeMode1: true, idleSuspended: false, disconnected: false)
    check(!gate.isSessionSuspended && gate.effectiveExclusive && gate.effectiveNodToTalk
          && gate.allowsRecovery && gate.allowsHeadsetMute && gate.allowsSystemControls && gate.allowsBackgroundMic,
          "语音常开+点头说话在线时应全链路激活")

    // (b) 仅保存了「点头说话=开」但「语音常开=关」（界面置灰态）→ 不得持麦也不得生效点头说话
    let offGate = CCAudioRecoveryRules.SessionGate(headsetControl: false, handsFreeMode1: true, idleSuspended: false, disconnected: false)
    check(!offGate.effectiveExclusive && !offGate.effectiveNodToTalk && !offGate.allowsHeadsetMute && !offGate.allowsSystemControls,
          "语音常开关着时，即使点头说话已存为开也不得生效")

    // (c) 「语音常开=开」且「点头说话=关」→ 持麦但不启用点头说话
    let voiceOnlyGate = CCAudioRecoveryRules.SessionGate(headsetControl: true, handsFreeMode1: false, idleSuspended: false, disconnected: false)
    check(voiceOnlyGate.effectiveExclusive && !voiceOnlyGate.effectiveNodToTalk && voiceOnlyGate.allowsHeadsetMute && voiceOnlyGate.allowsSystemControls,
          "仅开语音常开时应持麦但关闭点头说话")

    // (d) 用户点「挂断全部」→ 保留两个开关配置，但所有音频占用/自愈/耳机模式/NowPlaying/后台挂麦/点头说话立即关闭
    gate.disconnected = true
    check(gate.headsetControl == true && gate.handsFreeMode1 == true, "挂断全部应保留用户原有开关配置")
    check(gate.isSessionSuspended, "挂断全部后应处于会话挂起释放态")
    check(!gate.effectiveExclusive && !gate.effectiveNodToTalk, "挂断全部后生效常开与点头说话必须均为 false")
    check(!gate.allowsRecovery, "挂断全部后回前台 / 打断结束不得自愈抢回音频会话")
    check(!gate.allowsHeadsetMute, "挂断全部后必须退出耳机静音手势模式")
    check(!gate.allowsSystemControls, "挂断全部后必须撤掉 NowPlaying 与远程命令")
    check(!gate.allowsBackgroundMic, "挂断全部后后台挂麦不得再起")

    // (e) 用户点「重新连接」→ 取消 disconnected，按开关状态自动恢复
    gate.disconnected = false
    check(!gate.isSessionSuspended && gate.effectiveExclusive && gate.effectiveNodToTalk
          && gate.allowsRecovery && gate.allowsHeadsetMute && gate.allowsSystemControls && gate.allowsBackgroundMic,
          "重新连接后应按保存的开关状态自动恢复全部音频能力")

    // (f) 用户双开关都关时重连 → 允许常规非独占恢复，但仍不启语音常开/耳机模式/NowPlaying/点头说话
    gate.headsetControl = false
    gate.handsFreeMode1 = false
    check(!gate.isSessionSuspended && gate.allowsRecovery && !gate.effectiveExclusive && !gate.effectiveNodToTalk
          && !gate.allowsHeadsetMute && !gate.allowsSystemControls,
          "双开关均关重连后应保持共享模式")
}

// 5b. 老用户一次性迁移矩阵（「独占音频」+「无手模式一」→「语音常开」+「点头说话」）
do {
    typealias M = CCAudioRecoveryRules.VoiceAlwaysOnMigration
    check(M.defaultVoiceAlwaysOn == false && M.defaultNodToTalk == false, "新用户默认值：语音常开关、点头说话关")

    // 新装用户（双 nil）
    let fresh = M.migrate(alreadyMigrated: false, legacyExclusive: nil, legacyHandsFree1: nil)
    check(fresh == M.Result(voiceAlwaysOn: false, nodToTalk: false, didMigrate: true), "新用户迁移结果应为双关")

    // 4 种老用户组合全覆盖
    let cases: [(Bool, Bool, Bool, Bool)] = [
        (false, false, false, false), // 都没开 → 双关
        (true,  false, true,  false), // 原仅开独占 → 语音常开开、点头说话关
        (false, true,  true,  true),  // 原仅开无手模式一（Chris 现场）→ 语音常开开、点头说话开
        (true,  true,  true,  true),  // 原双开 → 语音常开开、点头说话开
    ]
    for (oldExcl, oldHF1, expVoice, expNod) in cases {
        let r = M.migrate(alreadyMigrated: false, legacyExclusive: oldExcl, legacyHandsFree1: oldHF1)
        check(r == M.Result(voiceAlwaysOn: expVoice, nodToTalk: expNod, didMigrate: true),
              "迁移 (\(oldExcl),\(oldHF1)) 期望 (\(expVoice),\(expNod))，实际 \(r)")
    }

    // 幂等性：迁移完成后用户手动关掉「语音常开」（保留「点头说话=开」），下次启动不得再把「语音常开」拉回开
    let afterManualOff = M.migrate(alreadyMigrated: true, legacyExclusive: false, legacyHandsFree1: true)
    check(afterManualOff == M.Result(voiceAlwaysOn: false, nodToTalk: true, didMigrate: false),
          "已迁移后用户手动关语音常开不应被再次拉回，实际 \(afterManualOff)")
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
