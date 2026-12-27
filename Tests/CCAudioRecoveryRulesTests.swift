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

// 5. Bug 2 & 三档语音模式：挂断全部音频释放闸门 + 默认模式 / 语音常开 / 头部控制递进关系
do {
    check(CCVoiceMode.defaultMode.label == "默认模式" && !CCVoiceMode.defaultMode.keepsVoiceAlwaysOn && !CCVoiceMode.defaultMode.enablesHeadControl,
          "默认模式应不常开麦、不启头部控制")
    check(CCVoiceMode.voiceAlwaysOn.label == "语音常开" && CCVoiceMode.voiceAlwaysOn.keepsVoiceAlwaysOn && !CCVoiceMode.voiceAlwaysOn.enablesHeadControl,
          "语音常开应常开麦、不启头部控制")
    check(CCVoiceMode.headControl.label == "头部控制" && CCVoiceMode.headControl.keepsVoiceAlwaysOn && CCVoiceMode.headControl.enablesHeadControl,
          "头部控制应包含语音常开并启用头部控制")
    for m in CCVoiceMode.allCases {
        check(!m.shortNote.isEmpty && !m.shortNote.contains("HFP"), "档位短说明不应为空且不得含 HFP 限制说法：\(m.shortNote)")
    }

    // (a) 头部控制在线态 → 语音常开与头部控制全链路激活
    var gate = CCAudioRecoveryRules.SessionGate(voiceMode: .headControl, idleSuspended: false, disconnected: false)
    check(!gate.isSessionSuspended && gate.effectiveExclusive && gate.effectiveHeadControl
          && gate.allowsRecovery && gate.allowsHeadsetMute && gate.allowsSystemControls && gate.allowsBackgroundMic,
          "头部控制在线时应全链路激活")

    // (b) 语音常开在线态 → 持麦但不启头部控制
    let voiceOnlyGate = CCAudioRecoveryRules.SessionGate(voiceMode: .voiceAlwaysOn, idleSuspended: false, disconnected: false)
    check(voiceOnlyGate.effectiveExclusive && !voiceOnlyGate.effectiveHeadControl
          && voiceOnlyGate.allowsHeadsetMute && voiceOnlyGate.allowsSystemControls,
          "语音常开档应持麦但关闭头部控制")

    // (c) 默认模式在线态 → 不持麦、不启头部控制，但允许常规恢复
    let defaultGate = CCAudioRecoveryRules.SessionGate(voiceMode: .defaultMode, idleSuspended: false, disconnected: false)
    check(!defaultGate.effectiveExclusive && !defaultGate.effectiveHeadControl
          && defaultGate.allowsRecovery && !defaultGate.allowsHeadsetMute && !defaultGate.allowsSystemControls,
          "默认模式应不持麦、不启头部控制")

    // (d) 用户点「挂断全部」→ 保留三档模式配置，但所有音频占用/自愈/耳机模式/NowPlaying/后台挂麦/头部控制立即关闭
    gate.disconnected = true
    check(gate.voiceMode == .headControl, "挂断全部应保留用户原有三档配置")
    check(gate.isSessionSuspended, "挂断全部后应处于会话挂起释放态")
    check(!gate.effectiveExclusive && !gate.effectiveHeadControl, "挂断全部后生效常开与生效头控必须均为 false")
    check(!gate.allowsRecovery, "挂断全部后回前台 / 打断结束不得自愈抢回音频会话")
    check(!gate.allowsHeadsetMute, "挂断全部后必须退出耳机静音手势模式")
    check(!gate.allowsSystemControls, "挂断全部后必须撤掉 NowPlaying 与远程命令")
    check(!gate.allowsBackgroundMic, "挂断全部后后台挂麦不得再起")

    // (e) 用户点「重新连接」→ 取消 disconnected，按原模式自动恢复
    gate.disconnected = false
    check(!gate.isSessionSuspended && gate.effectiveExclusive && gate.effectiveHeadControl
          && gate.allowsRecovery && gate.allowsHeadsetMute && gate.allowsSystemControls && gate.allowsBackgroundMic,
          "重新连接后应按保存的三档模式自动恢复全部音频能力")
}

// 5b. 老用户一次性迁移矩阵与外接麦三档联动（Chris 12-27 17:08）
do {
    typealias M = CCAudioRecoveryRules.VoiceModeMigration
    check(M.defaultMode == .defaultMode && M.defaultGestureEnabled == true, "新用户默认进默认模式，四个手势默认全勾")

    // 新装用户（全部 nil）→ 默认模式 + 四个手势全勾
    let fresh = M.migrate(savedModeRaw: nil, legacyExclusive: nil, legacyHandsFree1: nil)
    check(fresh == M.Result(mode: .defaultMode, nodEnabled: true, shakeEnabled: true, wobbleEnabled: true, circleEnabled: true, didMigrate: true),
          "新用户迁移结果应为默认模式+四手势全勾，实际 \(fresh)")

    // 4 种老开关组合全覆盖（含从旧独占/无手模式一，或从 d47821c 升级）
    let cases: [(Bool, Bool, CCVoiceMode)] = [
        (false, false, .defaultMode),   // 两个都没开 → 默认模式
        (true,  false, .voiceAlwaysOn), // 只开了独占 → 语音常开
        (false, true,  .headControl),   // 开着无手模式一 → 头部控制（四手势全勾）
        (true,  true,  .headControl),   // 两个都开 → 头部控制（四手势全勾）
    ]
    for (oldExcl, oldHF1, expMode) in cases {
        let r = M.migrate(savedModeRaw: nil, legacyExclusive: oldExcl, legacyHandsFree1: oldHF1)
        check(r == M.Result(mode: expMode, nodEnabled: true, shakeEnabled: true, wobbleEnabled: true, circleEnabled: true, didMigrate: true),
              "迁移 (\(oldExcl),\(oldHF1)) 期望 \(expMode)+全勾，实际 \(r)")
    }

    // 幂等性：已存过三档后，不再被旧键覆盖，且四个手势各自独立持久化状态原样保留
    let existing = M.migrate(
        savedModeRaw: CCVoiceMode.headControl.rawValue,
        legacyExclusive: false,
        legacyHandsFree1: false,
        savedNod: true,
        savedShake: false,
        savedWobble: true,
        savedCircle: false
    )
    check(existing == M.Result(mode: .headControl, nodEnabled: true, shakeEnabled: false, wobbleEnabled: true, circleEnabled: false, didMigrate: false),
          "已迁移后应保留三档与独立手势勾选状态，实际 \(existing)")

    let existingDefault = M.migrate(
        savedModeRaw: CCVoiceMode.defaultMode.rawValue,
        legacyExclusive: true,
        legacyHandsFree1: true,
        savedNod: false,
        savedShake: true,
        savedWobble: false,
        savedCircle: true
    )
    check(existingDefault == M.Result(mode: .defaultMode, nodEnabled: false, shakeEnabled: true, wobbleEnabled: false, circleEnabled: true, didMigrate: false),
          "用户手动切回默认模式后下次启动不得被旧键拉回头部控制，实际 \(existingDefault)")

    // 外接麦插拔三档联动：
    // - 默认模式插外接麦 → 自动切「语音常开」，拔掉恢复「默认模式」
    // - 语音常开插外接麦 → 保持「语音常开」
    // - 头部控制插外接麦 → 保持「头部控制」不动
    check(M.applyExternalMicAuto(current: .defaultMode, setExclusive: true) == .voiceAlwaysOn,
          "默认模式插外接麦应自动切到语音常开")
    check(M.applyExternalMicAuto(current: .voiceAlwaysOn, setExclusive: true) == .voiceAlwaysOn,
          "语音常开插外接麦应保持语音常开")
    check(M.applyExternalMicAuto(current: .headControl, setExclusive: true) == .headControl,
          "头部控制插外接麦应保持头部控制不动")
    check(M.applyExternalMicAuto(current: .voiceAlwaysOn, setExclusive: false) == .defaultMode,
          "由默认模式自动切入语音常开后拔掉外接麦应恢复默认模式")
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
