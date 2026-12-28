import Foundation

// 离线单元测试：cat VoiceAgent/CloseCrab/CCVoiceMeterRules.swift Tests/CCVoiceMeterRulesTests.swift | swift -

private var passed = 0
private var failed = 0

private func check(_ name: String, _ cond: @autoclosure () -> Bool, _ detail: @autoclosure () -> String = "") {
    if cond() {
        passed += 1
    } else {
        failed += 1
        let d = detail()
        print("FAIL: \(name)\(d.isEmpty ? "" : " — \(d)")")
    }
}

// 1. 线性值 → dBFS 换算
check("全零 RMS → -160 dB", CCVoiceMeterRules.dbfs(fromLinear: 0) == -160.0)
check("极小噪声 1e-8 → -160 dB", CCVoiceMeterRules.dbfs(fromLinear: 1e-8) == -160.0)
check("NaN → -160 dB", CCVoiceMeterRules.dbfs(fromLinear: .nan) == -160.0)
check("0.1 → 约 -20 dB", abs(CCVoiceMeterRules.dbfs(fromLinear: 0.1) - (-20.0)) < 0.05)
check("1.0 → 0 dB", abs(CCVoiceMeterRules.dbfs(fromLinear: 1.0)) < 0.01)
check("超幅 1.5 → 封顶 0 dB", CCVoiceMeterRules.dbfs(fromLinear: 1.5) == 0.0)

// 2. 视觉柱高映射（静音退成小点 0，人声随强弱单调升高）
check("严格全零 visualLevel == 0", CCVoiceMeterRules.visualLevel(averageDb: -160, peakDb: -160) == 0)
check("安静室内底噪 -52 dB → 0（退成小点）", CCVoiceMeterRules.visualLevel(averageDb: -52, peakDb: -49) == 0)
let soft = CCVoiceMeterRules.visualLevel(averageDb: -36, peakDb: -28)
let mid = CCVoiceMeterRules.visualLevel(averageDb: -22, peakDb: -14)
let loud = CCVoiceMeterRules.visualLevel(averageDb: -8, peakDb: -2)
check("轻声有明显柱高", soft > 0.25 && soft < 0.60, "soft=\(soft)")
check("正常说话 > 轻声", mid > soft && mid > 0.55, "mid=\(mid), soft=\(soft)")
check("大声接近满高且不超 1", loud > mid && loud <= 1.0, "loud=\(loud)")

// 3. 场景一：外接麦静音（猛玛关麦，严格全零）→ 1.2s 前不提示，满 1.2s 提示「没听到声音」
do {
    var st = CCVoiceMeterRules.State()
    // 29 帧 × 0.04s = 1.16s < 1.2s
    for _ in 0 ..< 29 {
        st.pushLinear(rms: 0, peak: 0)
    }
    check("外接麦全零 1.16s 不提示", !st.showNoVoiceHint)
    check("外接麦全零波形全为 0（一排小点）", st.samples.allSatisfy { $0 == 0 })

    // 第 30 帧 = 1.20s → 出现提示
    st.pushLinear(rms: 0, peak: 0)
    check("外接麦全零满 1.20s 出现没听到声音", st.showNoVoiceHint)

    // 之后开麦说话（rms=0.05 ≈ -26 dB，peak=0.15 ≈ -16 dB）→ 立刻自动消失
    st.pushLinear(rms: 0.05, peak: 0.15)
    check("外接麦开麦说话后提示立刻消失", !st.showNoVoiceHint && st.heardVoice)
    check("最新一帧柱高 > 0.4", (st.samples.last ?? 0) > 0.4)
}

// 4. 场景二：内置麦安静环境（持续 -50 ~ -46 dB 底噪、不出声）→ 满 1.2s 提示「没听到声音」
do {
    var st = CCVoiceMeterRules.State()
    for i in 0 ..< 32 {
        let avg = i % 2 == 0 ? -49.5 : -46.5
        let peak = i % 2 == 0 ? -42.0 : -39.0
        st.push(averageDb: avg, peakDb: peak)
    }
    check("内置麦安静底噪 1.28s 出现没听到声音", st.showNoVoiceHint && !st.heardVoice)

    // 突然冒出一帧极短按键咔哒声（-41 dB 仅 1 帧，不算强人声）→ 不应误消提示
    st.push(averageDb: -41.0, peakDb: -35.0)
    check("单帧轻微杂音不误消提示", st.showNoVoiceHint && !st.heardVoice)

    // 连续两帧轻声说话（-39 dB avg, -31 dB peak）→ 自动消失
    st.push(averageDb: -39.0, peakDb: -31.0)
    st.push(averageDb: -38.5, peakDb: -30.5)
    check("轻声说话持续 2 帧后提示自动消失", !st.showNoVoiceHint && st.heardVoice)
}

// 5. 场景三：外接麦未静音但没人说话（仅约 -52 ~ -45 dB 自身底噪）→ 1.2s 后也提示，开口即消
do {
    var st = CCVoiceMeterRules.State()
    // Hollyland 开麦底噪约 int16 55~170 => rms ≈ 0.002 ~ 0.004 (-54 ~ -48 dB)
    for _ in 0 ..< 31 {
        st.pushLinear(rms: 0.0025, peak: 0.005)
    }
    check("外接麦开着但没说话 1.24s 出现没听到声音", st.showNoVoiceHint)
    st.pushLinear(rms: 0.015, peak: 0.04)  // -36.5 dB / -28 dB
    st.pushLinear(rms: 0.018, peak: 0.05)  // -34.9 dB / -26 dB
    check("开口说话后提示消失", !st.showNoVoiceHint && st.heardVoice)
}

// 6. 场景四：一开始就说话，随后句间停顿 2 秒 → 不应中途误弹「没听到声音」
do {
    var st = CCVoiceMeterRules.State()
    st.push(averageDb: -24, peakDb: -15)
    check("一开始说话立刻确认 heardVoice", st.heardVoice && !st.showNoVoiceHint)
    for _ in 0 ..< 50 {
        st.push(averageDb: -55, peakDb: -50)
    }
    check("句间停顿 2 秒不再弹没听到声音", !st.showNoVoiceHint && st.heardVoice)
}

// 7. 环形缓冲上限 + 从右往左顺序（最新在数组尾部）+ reset 清空
do {
    var st = CCVoiceMeterRules.State()
    for i in 0 ..< (CCVoiceMeterRules.maxSamples + 20) {
        let db = -48.0 + Double(i % 30)
        st.push(averageDb: db, peakDb: db + 4)
    }
    check("缓冲不超过 maxSamples", st.samples.count == CCVoiceMeterRules.maxSamples)
    st.push(averageDb: -6.0, peakDb: -1.0)
    check("最新样本在数组尾部", (st.samples.last ?? 0) > 0.95)
    st.reset()
    check("reset 后状态归零", st.samples.isEmpty && st.elapsed == 0 && !st.heardVoice && !st.showNoVoiceHint)
}

print("通过 \(passed) 条，失败 \(failed) 条")
if failed > 0 { exit(1) }
