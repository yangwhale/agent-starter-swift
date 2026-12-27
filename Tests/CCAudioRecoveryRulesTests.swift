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

    // (c) 默认模式在线态 → 不持麦、不启头部控制，但只要有房间连着就占住 Now Playing；全部房间断开则释放 Now Playing
    let defaultGate = CCAudioRecoveryRules.SessionGate(voiceMode: .defaultMode, hasConnectedRooms: true, idleSuspended: false, disconnected: false)
    check(!defaultGate.effectiveExclusive && !defaultGate.effectiveHeadControl
          && defaultGate.allowsRecovery && !defaultGate.allowsHeadsetMute && defaultGate.allowsSystemControls,
          "默认模式有房间连着时应不持麦但占住 Now Playing")
    let defaultOfflineGate = CCAudioRecoveryRules.SessionGate(voiceMode: .defaultMode, hasConnectedRooms: false, idleSuspended: false, disconnected: false)
    check(!defaultOfflineGate.allowsSystemControls && !defaultOfflineGate.effectiveExclusive,
          "默认模式全部房间断开时必须释放 Now Playing")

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

// 7. 切档真实就绪状态机（默认 / 语音常开 / 头部控制：HFP、外接麦、外放、断开、超时失败、切换中途打断）
do {
    typealias T = CCAudioRecoveryRules.VoiceModeTransition
    typealias Snap = T.ReadinessSnapshot
    check(CCVoiceMode.defaultMode.rowTitle == "默认" && CCVoiceMode.voiceAlwaysOn.rowTitle == "语音常开" && CCVoiceMode.headControl.rowTitle == "头部控制",
          "竖排三档标题应为 默认 / 语音常开 / 头部控制")
    check(T.timeoutSec == 8.0 && T.settledBannerSec == 1.0, "超时上限 8s、就绪提示停留 1s")

    let t0 = Date(timeIntervalSince1970: 2_000_000)

    // (a) AirPods 场景：默认 → 头部控制，必须等 sessionApplied + 非混音 + CCHeadset + bgMic + HFP 全部就绪
    var st = T.State()
    let s1 = st.begin(from: .defaultMode, to: .headControl, externalMicPresent: false, bluetoothHeadsetPresent: true, now: t0)
    check(s1.label == "正在连接耳机…", "戴蓝牙耳机从默认升档应显示正在连接耳机…，实际 \(s1.label)")

    // 仅会话切完但 HFP / CCHeadset / bgMic 未起 → 不可提前报就绪
    let halfWay = Snap(
        sessionApplied: true, mixWithOthers: false, bluetoothHeadsetPresent: true,
        outputIsHFP: false, inputIsHFP: false, externalMicActive: false, inputIsExternalMic: false,
        headsetMuteActive: false, backgroundMicRunning: false, sessionSuspended: false
    )
    check(st.evaluate(token: s1.token, snapshot: halfWay, now: t0.addingTimeInterval(1.2)) == nil,
          "路由未切到 HFP 且 CCHeadset/引擎未就绪时不得假装完成")
    check(T.pendingReason(target: .headControl, snapshot: halfWay).contains("HFP"), "未就绪原因应指出 HFP")

    // HFP 就绪但引擎未起 → 仍不可就绪
    let hfpOnly = Snap(
        sessionApplied: true, mixWithOthers: false, bluetoothHeadsetPresent: true,
        outputIsHFP: true, inputIsHFP: true, externalMicActive: false, inputIsExternalMic: false,
        headsetMuteActive: true, backgroundMicRunning: false, sessionSuspended: false
    )
    check(st.evaluate(token: s1.token, snapshot: hfpOnly, now: t0.addingTimeInterval(2.0)) == nil,
          "常开引擎未跑时不得报就绪")

    // 全部就绪（2.85s）→ 已接通 ✓，1s 后回 idle
    let hfpReady = Snap(
        sessionApplied: true, mixWithOthers: false, bluetoothHeadsetPresent: true,
        outputIsHFP: true, inputIsHFP: true, externalMicActive: false, inputIsExternalMic: false,
        headsetMuteActive: true, backgroundMicRunning: true, sessionSuspended: false
    )
    let done1 = st.evaluate(token: s1.token, snapshot: hfpReady, now: t0.addingTimeInterval(2.85))
    check(done1?.durationMs == 2850 && done1?.label == "已接通 ✓", "全部就绪后应返回已接通 ✓ 与准确耗时，实际 \(String(describing: done1))")
    check(st.finishSuccessBanner(token: s1.token) && st.phase == .idle, "1s 后应切回普通高亮态")

    // (b) 外接麦场景：默认 → 语音常开，以 externalMicActive + bgMic + inputIsExternalMic 为准（不要求 HFP）
    let s2 = st.begin(from: .defaultMode, to: .voiceAlwaysOn, externalMicPresent: true, bluetoothHeadsetPresent: true, now: t0)
    check(s2.label == "正在切换外接麦…", "插外接麦时应提示正在切换外接麦…")
    let extReady = Snap(
        sessionApplied: true, mixWithOthers: false, bluetoothHeadsetPresent: true,
        outputIsHFP: false, inputIsHFP: false, externalMicActive: true, inputIsExternalMic: true,
        headsetMuteActive: false, backgroundMicRunning: true, sessionSuspended: false
    )
    let done2 = st.evaluate(token: s2.token, snapshot: extReady, now: t0.addingTimeInterval(1.1))
    check(done2?.durationMs == 1100 && done2?.label == "已接通 ✓", "外接麦就绪时即使输出为 A2DP 也应完成")

    // (c) 无耳机机身外放场景：默认 → 语音常开，会话非混音即就绪（不卡等 HFP）
    let s3 = st.begin(from: .defaultMode, to: .voiceAlwaysOn, externalMicPresent: false, bluetoothHeadsetPresent: false, now: t0)
    let speakerReady = Snap(
        sessionApplied: true, mixWithOthers: false, bluetoothHeadsetPresent: false,
        outputIsHFP: false, inputIsHFP: false, externalMicActive: false, inputIsExternalMic: false,
        headsetMuteActive: false, backgroundMicRunning: false, sessionSuspended: false
    )
    check(st.evaluate(token: s3.token, snapshot: speakerReady, now: t0.addingTimeInterval(0.2))?.label == "已接通 ✓",
          "无蓝牙耳机时会话切非混音即应就绪")

    // (d) 高档切回默认：显示正在断开…，必须等切到纯放音不混音（isPlaybackOnly）或混音态 + CCHeadset 退出 + 离开 HFP
    let s4 = st.begin(from: .headControl, to: .defaultMode, externalMicPresent: false, bluetoothHeadsetPresent: true, now: t0)
    check(s4.label == "正在断开…", "切回默认应显示正在断开…")
    let stillHFP = Snap(
        sessionApplied: true, mixWithOthers: false, bluetoothHeadsetPresent: true,
        outputIsHFP: true, inputIsHFP: false, externalMicActive: false, inputIsExternalMic: false,
        headsetMuteActive: false, backgroundMicRunning: false, sessionSuspended: false,
        isPlaybackOnly: false
    )
    check(st.evaluate(token: s4.token, snapshot: stillHFP, now: t0.addingTimeInterval(0.5)) == nil,
          "路由仍停在 HFP 时不得报断开完成")
    let disconnectedReady = Snap(
        sessionApplied: true, mixWithOthers: false, bluetoothHeadsetPresent: true,
        outputIsHFP: false, inputIsHFP: false, externalMicActive: false, inputIsExternalMic: false,
        headsetMuteActive: false, backgroundMicRunning: false, sessionSuspended: false,
        isPlaybackOnly: true
    )
    check(st.evaluate(token: s4.token, snapshot: disconnectedReady, now: t0.addingTimeInterval(1.4))?.label == "已断开 ✓",
          "切回默认进入纯放音不混音且离开 HFP 后应报已断开 ✓")

    // (e) 切换中途打断：以最后一次点击为准，旧 token 的就绪/失败/收尾回调必须被忽略
    let oldClick = st.begin(from: .defaultMode, to: .voiceAlwaysOn, externalMicPresent: false, bluetoothHeadsetPresent: true, now: t0)
    let newClick = st.begin(from: .voiceAlwaysOn, to: .defaultMode, externalMicPresent: false, bluetoothHeadsetPresent: true, now: t0.addingTimeInterval(0.5))
    check(st.evaluate(token: oldClick.token, snapshot: hfpReady, now: t0.addingTimeInterval(0.8)) == nil,
          "旧 token 就绪回调必须被忽略")
    check(st.fail(token: oldClick.token, reason: "超时", now: t0.addingTimeInterval(8.0)) == nil,
          "旧 token 失败回调必须被忽略")
    check(st.evaluate(token: newClick.token, snapshot: disconnectedReady, now: t0.addingTimeInterval(1.2))?.target == .defaultMode,
          "应以最后一次点击的默认档为准完成")
    check(!st.finishSuccessBanner(token: oldClick.token), "旧 token 不得清掉新 token 的成功提示")

    // (f) 8 秒超时失败：进入 failed 态，支持再次 begin 重试
    let sFail = st.begin(from: .defaultMode, to: .headControl, externalMicPresent: false, bluetoothHeadsetPresent: true, now: t0)
    let failRes = st.fail(token: sFail.token, reason: "路由未切到HFP", now: t0.addingTimeInterval(8.0))
    check(failRes?.durationMs == 8000 && st.phase.isFailed(for: .headControl), "超时后应进入 failed 态并记录 8000ms")
    let retry = st.begin(from: .headControl, to: .headControl, externalMicPresent: false, bluetoothHeadsetPresent: true, now: t0.addingTimeInterval(9.0))
    check(st.phase.isSwitching && st.phase.activeTarget == .headControl && retry.token > sFail.token, "失败后点此重试应立刻进入新一次 switching")

    // (g) 首次配置失败（如 39ms 撞 '!pri'）绝不得提前弹失败：界面保持 switching，退避 1s/2s/4s 重试，第二次成功最终显示已完成
    let sRetry = st.begin(from: .headControl, to: .defaultMode, externalMicPresent: false, bluetoothHeadsetPresent: true, now: t0)
    check(sRetry.label == "正在断开…", "切回默认开始应显示正在断开…")
    let err1 = st.recordAttemptFailure(token: sRetry.token, error: "NSOSStatusErrorDomain 561017449 (!pri)")
    check(err1?.attempt == 1 && err1?.retryDelay == 1.0, "第 1 次失败应记录 attempt=1 且退避 1s，实际 \(String(describing: err1))")
    check(st.phase.isSwitching && !st.phase.isFailed(for: .defaultMode),
          "第 1 次失败后界面必须保持 switching，不得提前显示切换失败")
    let err2 = st.recordAttemptFailure(token: sRetry.token, error: "NSOSStatusErrorDomain 561017449 (!pri)")
    check(err2?.attempt == 2 && err2?.retryDelay == 2.0, "第 2 次失败应退避 2s")
    check(st.phase.isSwitching && !st.phase.isFailed(for: .defaultMode),
          "第 2 次失败仍在 8s 窗口内时界面仍必须保持 switching")
    let recovered = st.evaluate(token: sRetry.token, snapshot: disconnectedReady, now: t0.addingTimeInterval(3.25))
    check(recovered?.durationMs == 3250 && recovered?.label == "已断开 ✓" && recovered?.retries == 2,
          "重试成功后应直接进已断开 ✓ 并记录总耗时与重试次数，实际 \(String(describing: recovered))")
    check(!st.phase.isFailed(for: .defaultMode), "成功后绝不能残留失败态")

    // (h) 即使超过 8s 先进入 failed，后续自愈恢复就绪后也要自动清掉失败提示并转为已完成 ✓
    let sLateRecover = st.begin(from: .headControl, to: .defaultMode, externalMicPresent: false, bluetoothHeadsetPresent: true, now: t0)
    _ = st.recordAttemptFailure(token: sLateRecover.token, error: "!pri")
    let timeoutFail = st.fail(token: sLateRecover.token, reason: "超时(8s)：会话未应用", now: t0.addingTimeInterval(8.0))
    check(timeoutFail?.retries == 1 && (timeoutFail?.fullReason.contains("!pri") ?? false),
          "超时失败原因应汇总重试次数与末次错误")
    check(st.phase.isFailed(for: .defaultMode), "8s 后应进入 failed 态")
    // 路由尚未离 HFP 时自愈不能误清
    check(st.recoverAfterFailure(target: .defaultMode, snapshot: stillHFP, now: t0.addingTimeInterval(9.0)) == nil,
          "自愈后硬件未满足目标快照不得误报恢复")
    // 自愈成功后满足快照 → 立刻清掉失败提示并转成已断开 ✓
    let lateDone = st.recoverAfterFailure(target: .defaultMode, snapshot: disconnectedReady, now: t0.addingTimeInterval(9.6))
    check(lateDone?.durationMs == 9600 && lateDone?.label == "已断开 ✓" && lateDone?.retries == 1,
          "自愈成功后应清掉失败提示并推进为已断开 ✓，实际 \(String(describing: lateDone))")
    check(!st.phase.isFailed(for: .defaultMode), "自愈恢复后 failed 态必须已清除")
    check(st.finishSuccessBanner(token: sLateRecover.token) && st.phase == .idle, "自愈成功提示 1s 后回普通高亮")

    // (i) 路由抖动防撞等稳（400ms 静默窗 + 1.5s 上限）
    check(T.routeSettleDelay(now: t0, lastRouteChangeAt: nil, waitStartedAt: t0) == 0,
          "无近期路由变化应 0 延迟立刻配置")
    check(T.routeSettleDelay(now: t0, lastRouteChangeAt: t0.addingTimeInterval(-0.6), waitStartedAt: t0) == 0,
          "距上次路由变化已超 400ms 应立刻配置")
    let d1 = T.routeSettleDelay(now: t0, lastRouteChangeAt: t0.addingTimeInterval(-0.1), waitStartedAt: t0)
    check(abs(d1 - 0.30) < 0.001, "距上次路由变化 100ms 时应等 300ms，实际 \(d1)")
    // 等待期间又抖了一次 → 顺延但受 1.5s 总上限保护
    let d2 = T.routeSettleDelay(now: t0.addingTimeInterval(1.3), lastRouteChangeAt: t0.addingTimeInterval(1.25), waitStartedAt: t0)
    check(abs(d2 - 0.20) < 0.001, "接近 1.5s 总上限时剩余等待应截断至 200ms，实际 \(d2)")
    check(T.routeSettleDelay(now: t0.addingTimeInterval(1.5), lastRouteChangeAt: t0.addingTimeInterval(1.45), waitStartedAt: t0) == 0,
          "达到 1.5s 总上限时必须放行不得饿死")
}

// MARK: - 5. 默认模式与其他 App（YouTube Music）音频共存（场景 A / B / C / D）
do {
    typealias Co = CCAudioRecoveryRules.DefaultAudioCoexistence
    var st = Co.State()

    // 场景 A：YouTube 在放，重连房间 / 回前台 / 自愈 → 让出、不激活、停 WebRTC playout、不占 Now Playing
    let a1 = st.decide(trigger: .connect, otherAudioPlaying: true, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(a1 == .yieldToOther(engineAvailable: false, allowNowPlaying: false, decision: "让出"), "场景A 连房不得抢占 YouTube，实际 \(a1)")
    let a2 = st.decide(trigger: .foreground, otherAudioPlaying: true, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(a2 == .yieldToOther(engineAvailable: false, allowNowPlaying: false, decision: "让出"), "场景A 回前台不得抢占 YouTube，实际 \(a2)")
    let a3 = st.decide(trigger: .recovery, otherAudioPlaying: true, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(a3 == .yieldToOther(engineAvailable: false, allowNowPlaying: false, decision: "让出"), "场景A 自愈不得抢占 YouTube，实际 \(a3)")

    // 场景 B：YouTube 在放，bot 开口 → 抢占并启用引擎；bot 说完 → 停引擎 + notifyOthers 归还让 YouTube 续播
    let b1 = st.decide(trigger: .botSpeechStart, otherAudioPlaying: true, botAudioActive: true, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(b1 == .activateBotPlayback(engineAvailable: true, allowNowPlaying: true, decision: "抢占"), "场景B bot 开口应抢占并启用 playout，实际 \(b1)")
    check(st.interruptedOtherAudio && !st.yieldedToOtherAudio, "场景B 应记录打断了其他 App")
    let b2 = st.decide(trigger: .botSpeechEnd, otherAudioPlaying: false, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(b2 == .release(notifyOthers: true, engineAvailable: false, allowNowPlaying: false, decision: "归还续播"), "场景B bot 说完必须停引擎并 notifyOthers 归还 YouTube 续播，实际 \(b2)")
    check(!st.interruptedOtherAudio && st.yieldedToOtherAudio, "场景B 归还后应进入让出态避免立刻抢回")

    // 场景 C：什么都没在放 → 连房 / bot 说完 → 待命保卡（停 WebRTC playout 零静音输出，但保住 Now Playing 不让捏耳机拉起 YouTube）
    var stC = Co.State()
    let c1 = stC.decide(trigger: .connect, otherAudioPlaying: false, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(c1 == .standbyNowPlaying(engineAvailable: false, allowNowPlaying: true, decision: "待命保卡"), "场景C 无其他音频连房应待命保卡且停 playout，实际 \(c1)")
    let c2 = stC.decide(trigger: .botSpeechStart, otherAudioPlaying: false, botAudioActive: true, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(c2 == .activateBotPlayback(engineAvailable: true, allowNowPlaying: true, decision: "bot出声"), "场景C bot 出声应启用 playout")
    let c3 = stC.decide(trigger: .botSpeechEnd, otherAudioPlaying: false, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(c3 == .standbyNowPlaying(engineAvailable: false, allowNowPlaying: true, decision: "待命保卡"), "场景C 未打断别人时 bot 说完应停 playout 并继续保卡，实际 \(c3)")

    // 场景 D：空载保卡期间用户手动切去放 YouTube（触发打断开始）→ 立刻让出 Now Playing；中断结束也不抢回，捏耳机归 YouTube
    let d1 = stC.decide(trigger: .interruptionBegan, otherAudioPlaying: true, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(d1 == .yieldToOther(engineAvailable: false, allowNowPlaying: false, decision: "让出(被打断)"), "场景D 被 YouTube 打断必须让出 Now Playing，实际 \(d1)")
    let d2 = stC.decide(trigger: .interruptionEnded, otherAudioPlaying: false, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: false, hasConnectedRooms: true, isSuspended: false)
    check(d2 == .yieldToOther(engineAvailable: false, allowNowPlaying: false, decision: "让出(中断结束)"), "场景D 中断结束且 bot 未出声时不得抢回 Now Playing，实际 \(d2)")

    // 语音常开 / 头部控制不受默认模式让出影响
    let ex = st.decide(trigger: .modeChanged, otherAudioPlaying: true, botAudioActive: false, voiceNote: false, isRecording: false, isExclusive: true, hasConnectedRooms: true, isSuspended: false)
    check(ex == .activateExclusive(engineAvailable: true, allowNowPlaying: true, decision: "语音常开"), "语音常开档应常驻独占与引擎")
}

print("CCAudioRecoveryRulesTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
