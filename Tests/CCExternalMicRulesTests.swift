// 外接麦物理静音键 ＝ 按住说话（`CCExternalMicRules`）—— 2026-12-21 Chris 15:01 / 15:06。
// 连带：闲置休眠让路（`CCIdleSleepPolicy.Clock.setKeepAwake`）、按钮文案（`CCVoiceNoteRules.look` 的外接麦参数）。
//
// 跑法：
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/{CCExternalMicRules,CCInputPickRules,CCIdleSleepPolicy,CCVoiceNoteRules}.swift /tmp/swtest/
//   cp Tests/CCExternalMicRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCExternalMicRules.swift CCInputPickRules.swift CCIdleSleepPolicy.swift CCVoiceNoteRules.swift \
//                main.swift -o t && ./t'
//
// 可选：拿 Chris 12-21 14:58 那段真录音再跑一遍（48 kHz 16 位单声道 wav，0–4.5 开、4.5–8.7 关、8.7–12.7 开、之后关）：
//   cp ~/voice-regression/audio/app-20261221/041.wav /tmp/swtest/ && ... && CC_EXTMIC_WAV=041.wav ./t

import Foundation

var passed = 0
var failed = 0
func check(_ label: String, _ cond: Bool) {
    if cond { passed += 1 } else { failed += 1; print("  ✗ \(label)") }
}

typealias R = CCExternalMicRules
typealias M = R.Mode

// MARK: - 常量钉需求（不钉具体数字：改成 0.08 / 0.4 不该红，改成 0 / 3 秒该红）

check("开麦去抖 50–200 ms（防弹跳，又不吞开头的字）", R.openHold >= 0.05 && R.openHold <= 0.2)
check("关麦去抖 200–500 ms（防缓冲边界，又不拖太久）", R.closeHold >= 0.2 && R.closeHold <= 0.5)
check("关麦去抖长过开麦去抖", R.closeHold > R.openHold)
check("判零的小块远小于开麦去抖（至少 5 块才算开麦）", R.chunk * 5 <= R.openHold + 1e-12)
check("零容差 ≥ 2 个 int16 刻度（关麦是精确的 0，给舍入留余地）", R.zeroTolerance >= 2.0 / 32768)
check("零容差 < 5 个 int16 刻度（041.wav 开麦底噪每 10 ms 峰值最小 5）", R.zeroTolerance < 5.0 / 32768)
check("int16 容差就是 2", R.zeroToleranceInt16 == 2)

// MARK: - 插着没有

check("有外接麦 → 插着", R.externalPresent([.builtIn, .external]))
check("只有机身麦 / 蓝牙 / 有线耳机麦 → 没插", !R.externalPresent([.builtIn, .bluetooth, .wiredHeadset, .other]))
check("没有输入 → 没插", !R.externalPresent([]))
check("闲置休眠：模式开着不睡", R.blocksIdleSleep(modeActive: true))
check("闲置休眠：模式关着照常", !R.blocksIdleSleep(modeActive: false))

// 即时应答（Chris 12-22）：外接麦模式开着时 cc.voice 带 cc.extmic=1，服务端转写出文字就先念一句
check("⭐ 键名跟服务端 _VOICE_EXTMIC_ATTR 逐字一致", R.voiceAttr == "cc.extmic")
check("模式开着 ⇒ 带 cc.extmic=1", R.voiceAttributes(modeActive: true) == ["cc.extmic": "1"])
check("模式关着 ⇒ 什么都不多带（跟原来一样）", R.voiceAttributes(modeActive: false).isEmpty)

// MARK: - 模式：插 / 拔、记住并恢复独占设置

do {
    var m = M(managesExclusive: true)
    check("插上、独占原来关 → 打开独占 ＋ 开采集", m.route(externalPresent: true, exclusive: false) == [.setExclusive(true), .startCapture])
    check("  记住原来是关", m.priorExclusive == false && m.active)
    check("  再来一次路由变化（同样插着）什么都不做", m.route(externalPresent: true, exclusive: true) == [])
    check("拔掉 → 先停采集、再把独占恢复成关", m.route(externalPresent: false, exclusive: true) == [.stopCapture, .setExclusive(false)])
    check("  清掉记忆", m.priorExclusive == nil && !m.active)
    check("  再来一次（同样没插）什么都不做", m.route(externalPresent: false, exclusive: false) == [])
}
do {
    var m = M(managesExclusive: true)
    check("插上、独占原来开 → 只开采集", m.route(externalPresent: true, exclusive: true) == [.startCapture])
    check("  记住原来是开", m.priorExclusive == true)
    check("拔掉 → 只停采集（独占本来就开）", m.route(externalPresent: false, exclusive: true) == [.stopCapture])
}
do {
    var m = M(managesExclusive: true)
    _ = m.route(externalPresent: true, exclusive: false)
    m.userSetExclusive()
    check("模式里用户自己切过独占 → 忘掉原值", m.priorExclusive == nil)
    check("  拔掉时不再改回去", m.route(externalPresent: false, exclusive: false) == [.stopCapture])
}
do {
    var m = M(managesExclusive: true, savedPrior: false)
    m.userSetExclusive()
    check("不在模式里用户切开关不动存下来的原值", m.priorExclusive == false)
}
do {
    // 上次插着时 App 被杀（存着原值「关」、独占此刻是我们替他开的「开」），这次启动还插着
    var m = M(managesExclusive: true, savedPrior: false)
    check("开机就插着、上次存过原值 → 只开采集，不把此刻的「开」当原值",
          m.route(externalPresent: true, exclusive: true) == [.startCapture] && m.priorExclusive == false)
    check("  之后拔掉恢复成上次的原值（关）", m.route(externalPresent: false, exclusive: true) == [.stopCapture, .setExclusive(false)])
}
do {
    var m = M(managesExclusive: true, savedPrior: false)
    check("开机时已经拔了、存着原值「关」→ 恢复成关（不开采集）", m.route(externalPresent: false, exclusive: true) == [.setExclusive(false)])
    check("  清掉记忆", m.priorExclusive == nil && !m.active)
    var n = M(managesExclusive: true, savedPrior: true)
    check("开机时已经拔了、原值跟现在一样 → 什么都不做，只清记忆", n.route(externalPresent: false, exclusive: true) == [] && n.priorExclusive == nil)
}
do {
    var m = M(managesExclusive: true)
    check("开机就插着、没存过 → 跟插上一样", m.route(externalPresent: true, exclusive: false) == [.setExclusive(true), .startCapture])
}
do {
    var m = M(managesExclusive: false, savedPrior: false)
    check("不管独占的平台：不带存下来的原值", m.priorExclusive == nil)
    check("  插上只开采集", m.route(externalPresent: true, exclusive: false) == [.startCapture])
    check("  拔掉只停采集", m.route(externalPresent: false, exclusive: false) == [.stopCapture])
}
do {
    // 插拔来回十次：每次都恢复，不累积
    var m = M(managesExclusive: true)
    var ok = true
    var excl = false
    for _ in 0 ..< 10 {
        for a in m.route(externalPresent: true, exclusive: excl) { if case let .setExclusive(v) = a { excl = v } }
        ok = ok && excl
        for a in m.route(externalPresent: false, exclusive: excl) { if case let .setExclusive(v) = a { excl = v } }
        ok = ok && !excl && m.priorExclusive == nil
    }
    check("插拔来回十次，每次插上开、拔掉回关", ok)
}

// MARK: - 检测器：零 / 非零

/// 合成一段信号：开麦底噪（int16 峰值约 60–170，跟 041.wav 一样，永不为 0 附近）、关麦精确 0。
func noise(_ seconds: Double, rate: Double, peak: Int = 170, seed: inout UInt64) -> [Float] {
    let n = Int((seconds * rate).rounded())
    return (0 ..< n).map { _ in
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let r = Int((seed >> 33) % UInt64(2 * peak - 100)) - (peak - 50)
        let v = r >= 0 ? r + 50 : r - 50      // |v| ∈ [50, peak]，都远超容差
        return Float(v) / 32768
    }
}
func zeros(_ seconds: Double, rate: Double) -> [Float] { Array(repeating: 0, count: Int((seconds * rate).rounded())) }
func constant(_ int16: Int, _ seconds: Double, rate: Double) -> [Float] {
    Array(repeating: Float(int16) / 32768, count: Int((seconds * rate).rounded()))
}

/// 按 `block` 一块一块喂，记下每个事件和它出现时已经喂了多少秒（块尾）。
func run(_ s: [Float], rate: Double, block: Int, gate: inout R.Gate) -> [(R.Event, Double)] {
    var out: [(R.Event, Double)] = []
    var i = 0
    while i < s.count {
        let j = min(s.count, i + block)
        let evs = s[i ..< j].withUnsafeBufferPointer { gate.feed($0, sampleRate: rate) }
        for e in evs { out.append((e, Double(j) / rate)) }
        i = j
    }
    return out
}
func run(_ s: [Float], rate: Double, block: Int) -> [(R.Event, Double)] {
    var g = R.Gate()
    return run(s, rate: rate, block: block, gate: &g)
}

// 照 041.wav 的分段：开 4.42、关 4.24、开 3.92、关 4.15（开麦前那段不算按下：还没见过关麦）
var seed: UInt64 = 7
for rate in [16000.0, 44100, 48000] {
    var sd = seed
    var sig = noise(4.42, rate: rate, seed: &sd) + zeros(4.24, rate: rate) + noise(3.92, rate: rate, seed: &sd)
    sig += constant(700, 0.02, rate: rate)       // 关麦那下咔哒
    sig += zeros(4.15, rate: rate)
    let onset = 4.42 + 4.24, offset = 4.42 + 4.24 + 3.92 + 0.02
    for block in [1, 7, 256, 2048, 4800, Int(rate)] {
        let evs = run(sig, rate: rate, block: block)
        let slack = Double(block) / rate + R.chunk + 1e-6
        check("041 分段 \(Int(rate)) Hz 块 \(block)：只出一次按下一次松开", evs.map(\.0) == [.press, .release])
        if evs.count == 2 {
            check("  按下在开麦后 openHold 处（\(Int(rate)) Hz 块 \(block)）",
                  evs[0].1 >= onset + R.openHold - 1e-6 && evs[0].1 <= onset + R.openHold + slack)
            check("  松开在关麦后 closeHold 处（\(Int(rate)) Hz 块 \(block)）",
                  evs[1].1 >= offset + R.closeHold - 1e-6 && evs[1].1 <= offset + R.closeHold + slack)
        }
    }
}

// 进模式时麦已经开着：开多久都不算按下
do {
    var sd: UInt64 = 1
    check("麦一直开着（没见过关麦）十秒不按下", run(noise(10, rate: 48000, seed: &sd), rate: 48000, block: 2048).isEmpty)
    var g = R.Gate()
    check("刚开始：等信号", g.state == .waitingForSignal)
    _ = run(zeros(10, rate: 48000), rate: 48000, block: 480, gate: &g)
    check("⭐ 只有全零（发射器没开机）十秒：还在等信号，不进待命", g.state == .waitingForSignal)
    var sd2: UInt64 = 2
    _ = run(noise(0.09, rate: 48000, seed: &sd2), rate: 48000, block: 480, gate: &g)
    check("有声不到 openHold：还在等信号", g.state == .waitingForSignal)
    _ = run(noise(0.02, rate: 48000, seed: &sd2), rate: 48000, block: 480, gate: &g)
    check("有声够 openHold：算连上，等关麦", g.state == .waitingForClose)
    _ = run(zeros(R.armHold - 0.01, rate: 48000), rate: 48000, block: 480, gate: &g)
    check("关麦不到 armHold 还在等关麦", g.state == .waitingForClose)
    _ = run(zeros(0.02, rate: 48000), rate: 48000, block: 480, gate: &g)
    check("关麦够 armHold 就进待命", g.state == .armed)
}

// ⭐ 16:41 那次：接收器先插上、发射器关着（全零），开机那一下底噪进来 ⇒ 不能按下；之后关一次再开才按下
do {
    for off in [0.5, 3.0, 30.0] {
        var sd: UInt64 = 21
        let boot = zeros(off, rate: 48000) + noise(4, rate: 48000, seed: &sd)
        var g = R.Gate()
        check("⭐ 发射器关机 \(off) s 后开机：不按下", run(boot, rate: 48000, block: 2048, gate: &g).isEmpty)
        let talk = zeros(1.0, rate: 48000) + noise(2, rate: 48000, seed: &sd) + zeros(0.5, rate: 48000)
        check("  之后关 1 秒再开：按下、松开", run(talk, rate: 48000, block: 2048, gate: &g).map(\.0) == [.press, .release])
    }
}

// ⭐ 16:21 那次：麦开着插上，引擎起步先送几百毫秒假全零，紧接着真实底噪 ⇒ 不能按下
do {
    for fake in [0.1, 0.3, 0.5, 0.9] {
        var sd: UInt64 = 11
        let sig = zeros(fake, rate: 48000) + noise(5, rate: 48000, seed: &sd)
        check("⭐ 起步假全零 \(fake) s 再接底噪：不按下", run(sig, rate: 48000, block: 2048).isEmpty)
    }
    // 起步后真关麦够久：照常待命、开麦按下
    var sd: UInt64 = 12
    let sig = noise(2, rate: 48000, seed: &sd) + zeros(1.0, rate: 48000) + noise(0.5, rate: 48000, seed: &sd)
    check("开着插上 → 关 1 秒 → 开：按下一次", run(sig, rate: 48000, block: 2048).map(\.0) == [.press])
    // 起步阶段关麦不到 armHold（只关了 0.5 秒就开）：不按下，等下一次关够
    var sd2: UInt64 = 13
    let sig2 = noise(1.5, rate: 48000, seed: &sd2) + zeros(0.5, rate: 48000) + noise(1, rate: 48000, seed: &sd2)
    check("起步后只关 0.5 秒就开：不按下（还在等关麦）", run(sig2, rate: 48000, block: 2048).isEmpty)
    check("armHold 比 closeHold 长、warmup ≥ 0.5 秒", R.armHold > R.closeHold && R.warmup >= 0.5)
}

/// 进待命的检测器：先有声（连上，含起步不数那截），再关够 armHold。
func armed() -> R.Gate {
    var g = R.Gate()
    var sd: UInt64 = 99
    _ = run(noise(R.warmup + 0.3, rate: 48000, seed: &sd), rate: 48000, block: 480, gate: &g)
    _ = run(zeros(R.armHold + 0.2, rate: 48000), rate: 48000, block: 480, gate: &g)
    return g
}
let r48 = 48000.0
do {
    var sd: UInt64 = 3
    var g = armed()
    check("开麦 90 ms 不按下", run(noise(0.09, rate: r48, seed: &sd), rate: r48, block: 480, gate: &g).isEmpty)
    g = armed()
    let e = run(noise(0.1, rate: r48, seed: &sd), rate: r48, block: 480, gate: &g)
    check("开麦正好 100 ms 按下", e.map(\.0) == [.press] && g.state == .talking)
    check("关麦 290 ms 不松开", run(zeros(0.29, rate: r48), rate: r48, block: 480, gate: &g).isEmpty)
    var g2 = g
    check("  再 10 ms（共 300 ms）松开", run(zeros(0.01, rate: r48), rate: r48, block: 480, gate: &g2).map(\.0) == [.release])
    // 说话中途 290 ms 全零（不可能是真说话，但正好压线）然后又有声：不松开
    check("  全零没到 300 ms 又有声 → 不松开", run(noise(0.05, rate: r48, seed: &sd), rate: r48, block: 480, gate: &g).isEmpty && g.state == .talking)
}
do {
    // 按键弹跳：20 ms 有声 / 20 ms 全零来回一秒
    var sd: UInt64 = 5
    var g = armed()
    var sig: [Float] = []
    for _ in 0 ..< 25 { sig += noise(0.02, rate: r48, seed: &sd) + zeros(0.02, rate: r48) }
    check("弹跳一秒不按下", run(sig, rate: r48, block: 256, gate: &g).isEmpty && g.state == .armed)
    // 说话中弹跳：不松开
    _ = run(noise(0.2, rate: r48, seed: &sd), rate: r48, block: 256, gate: &g)
    check("说话中弹跳一秒不松开", run(sig, rate: r48, block: 256, gate: &g).isEmpty && g.state == .talking)
}
do {
    // 关麦后 200 ms 冒出一个非零采样：关麦计时从头来
    var sd: UInt64 = 9
    var g = armed()
    _ = run(noise(0.3, rate: r48, seed: &sd), rate: r48, block: 480, gate: &g)
    var sig = zeros(0.2, rate: r48)
    sig.append(100.0 / 32768)
    sig += zeros(0.35, rate: r48)
    let e = run(sig, rate: r48, block: 480, gate: &g)
    check("关麦中冒一个非零采样 → 松开往后推", e.count == 1 && e[0].1 > 0.2 + R.closeHold)
}
do {
    // 容差边界
    var g = armed()
    check("±2 刻度算零（不按下）", run(constant(2, 0.5, rate: r48) + constant(-2, 0.5, rate: r48), rate: r48, block: 480, gate: &g).isEmpty)
    g = armed()
    check("+3 刻度算有声（按下）", run(constant(3, 0.2, rate: r48), rate: r48, block: 480, gate: &g).map(\.0) == [.press])
    g = armed()
    check("−3 刻度算有声（负数也认）", run(constant(-3, 0.2, rate: r48), rate: r48, block: 480, gate: &g).map(\.0) == [.press])
    g = armed()
    check("开麦底噪峰值只有 5 也算有声", run(constant(5, 0.2, rate: r48), rate: r48, block: 480, gate: &g).map(\.0) == [.press])
    // 一块里只有一个采样超容差，整块算有声
    g = armed()
    var sig: [Float] = []
    for _ in 0 ..< 20 { var c = zeros(0.01, rate: r48); c[240] = 3.0 / 32768; sig += c }
    check("每 10 ms 只有一个采样非零也算一直有声", run(sig, rate: r48, block: 480, gate: &g).map(\.0) == [.press])
}
do {
    // 一大块里先开后关再开：按发生顺序都出来
    var sd: UInt64 = 11
    var g = armed()
    let sig = noise(0.5, rate: r48, seed: &sd) + zeros(0.5, rate: r48) + noise(0.5, rate: r48, seed: &sd)
    check("一块里开-关-开 → 按下、松开、按下", run(sig, rate: r48, block: sig.count, gate: &g).map(\.0) == [.press, .release, .press])
}
do {
    // 拔掉时正在讲 ⇒ 当松手发出去
    var sd: UInt64 = 13
    var g = armed()
    _ = run(noise(0.5, rate: r48, seed: &sd), rate: r48, block: 480, gate: &g)
    check("讲着停检测 → 松开（发出去，跟松手一致）", g.reset() == .release)
    check("  停完回到「等信号」", g.state == .waitingForSignal && g.openRun == 0 && g.closeRun == 0)
    check("  重新检测时麦还开着不按下", run(noise(1, rate: r48, seed: &sd), rate: r48, block: 480, gate: &g).isEmpty)
    var h = armed()
    check("待命时停检测 → 没事件", h.reset() == nil)
    var w = R.Gate()
    check("没开始过停检测 → 没事件", w.reset() == nil)
}
do {
    // 采样率中途变了（引擎重挂换设备）：没凑满的半块作废，状态和累计保留
    var sd: UInt64 = 17
    var g = armed()
    _ = run(noise(0.095, rate: r48, seed: &sd), rate: r48, block: 4800, gate: &g)   // 9 块 ＋ 半块
    check("换采样率前：9 块有声还没按下", g.state == .armed)
    let e = run(noise(0.01, rate: 16000, seed: &sd), rate: 16000, block: 160, gate: &g)
    check("换到 16 kHz 再来 10 ms → 凑满 100 ms 按下", e.map(\.0) == [.press])
    var z = R.Gate()
    check("采样率 0 不处理", [Float](repeating: 1, count: 100).withUnsafeBufferPointer { z.feed($0, sampleRate: 0) }.isEmpty)
    check("空块不处理", [Float]().withUnsafeBufferPointer { z.feed($0, sampleRate: r48) }.isEmpty)
}
do {
    // step 直接推（不同块长同样累计）
    var g = R.Gate()
    _ = g.step(open: true, seconds: R.warmup)
    check("step：起步那块不数", g.state == .waitingForSignal && g.openRun == 0)
    _ = g.step(open: true, seconds: R.openHold)
    check("step：有声够 openHold 算连上", g.state == .waitingForClose)
    _ = g.step(open: false, seconds: R.armHold)
    check("step：一块 armHold 全零进待命", g.state == .armed)
    check("step：一块 100 ms 有声按下", g.step(open: true, seconds: 0.1) == .press)
    check("step：有声复位关麦累计", g.closeRun == 0)
    check("step：一块 300 ms 全零松开", g.step(open: false, seconds: 0.3) == .release)
}
do {
    // 44.1 kHz 的 10 ms 不是整数个采样（441 正好整除，换 22050 / 11025 再看）—— 不论怎么凑，时长按真实采样数算
    for rate in [11025.0, 22050, 8000] {
        var sd: UInt64 = 19
        var g = R.Gate()
        let sig = noise(R.warmup + 0.3, rate: rate, seed: &sd) + zeros(R.armHold + 0.2, rate: rate)
            + noise(1, rate: rate, seed: &sd) + zeros(0.5, rate: rate)
        check("\(Int(rate)) Hz 照样一次按下一次松开", run(sig, rate: rate, block: 333, gate: &g).map(\.0) == [.press, .release])
    }
}

// 从 nonisolated 上下文用（tap 回调在音频线程，`CCExternalMic.Monitor` 是 nonisolated）。编译过就算过。
nonisolated func feedOffMain() -> Int {
    var g = CCExternalMicRules.Gate()
    let z = [Float](repeating: 0, count: 48000)
    let e = z.withUnsafeBufferPointer { g.feed($0, sampleRate: 48000) }
    return e.count + Int(CCExternalMicRules.closeHold * 0) + (g.reset() == nil ? 0 : 1)
        + (CCExternalMicRules.zeroTolerance > 0 ? 0 : 1)
}
check("检测器能从 nonisolated 上下文用（编译过就算过）", feedOffMain() == 0)

// MARK: - 闲置休眠让路

typealias P = CCIdleSleepPolicy
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
do {
    var c = P.Clock()
    c.enterBackground(now: t0)
    c.setKeepAwake(true, now: t0)
    var slept = false
    for m in stride(from: 1, through: 600, by: 1) {
        if c.check(now: t0.addingTimeInterval(Double(m) * 60), choice: .m30) == .sleep { slept = true }
    }
    check("外接麦模式开着：后台十小时不睡", !slept)
    let tOff = t0.addingTimeInterval(600 * 60)
    c.setKeepAwake(false, now: tOff)
    check("拔掉后 29 分钟不睡", c.check(now: tOff.addingTimeInterval(29 * 60), choice: .m30) != .sleep)
    check("拔掉后 30 分钟睡（从拔掉那一刻数，不是从十小时前）", c.check(now: tOff.addingTimeInterval(30 * 60), choice: .m30) == .sleep)
}
do {
    // 拔掉时没再看过一眼（定时器还挂在十小时前的起点上）：起点也得挪到拔掉那一刻
    var c = P.Clock()
    c.enterBackground(now: t0)
    c.setKeepAwake(true, now: t0)
    let tOff = t0.addingTimeInterval(5 * 3600)
    c.setKeepAwake(false, now: tOff)
    check("开着时没 check 过、拔掉后马上看不睡", c.check(now: tOff.addingTimeInterval(1), choice: .m30) != .sleep)
}
do {
    var c = P.Clock()
    c.setKeepAwake(true, now: t0)          // 前台时插上
    c.enterBackground(now: t0.addingTimeInterval(60))
    check("前台插上、之后进后台：两小时不睡", c.check(now: t0.addingTimeInterval(7200), choice: .m30) != .sleep)
    check("  永不档照样不计时", c.check(now: t0.addingTimeInterval(7200), choice: .never) == .idle)
}
do {
    var c = P.Clock()
    c.enterBackground(now: t0)
    check("没插：30 分钟照睡", c.check(now: t0.addingTimeInterval(1800), choice: .m30) == .sleep)
    c.setKeepAwake(true, now: t0.addingTimeInterval(1900))
    check("睡着后再插上叫不醒（只有回前台能叫醒）", c.asleep && c.check(now: t0.addingTimeInterval(2000), choice: .m30) == .idle)
    check("  回前台照常醒", c.enterForeground(now: t0.addingTimeInterval(2100)))
}
do {
    var c = P.Clock()
    c.enterBackground(now: t0)
    c.setKeepAwake(false, now: t0.addingTimeInterval(1700))   // 本来就没开：不算一次复位
    check("没开过就「关」不挪起点", c.check(now: t0.addingTimeInterval(1800), choice: .m30) == .sleep)
}

// MARK: - 按钮文案

typealias V = CCVoiceNoteRules
check("不在模式里没有外接麦文案", R.idleLabel(modeActive: false, gate: .armed) == nil)
let lWait = R.idleLabel(modeActive: true, gate: .waitingForClose)
let lSignal = R.idleLabel(modeActive: true, gate: .waitingForSignal)
check("等信号：提示等麦克风连上、跟另两档不同", lSignal?.contains("连上") == true && lSignal != lWait
      && lSignal != R.idleLabel(modeActive: true, gate: .armed))
let lArmed = R.idleLabel(modeActive: true, gate: .armed)
check("模式里待命：开麦即说", lArmed?.contains("开麦即说") == true && lArmed?.contains("外接麦") == true)
check("模式里没见过关麦：提示先关一下", lWait?.contains("先关麦") == true && lWait != lArmed)
check("讲着时（talking）待机文案同待命", R.idleLabel(modeActive: true, gate: .talking) == lArmed)
check("待机 ＋ 外接麦 → 写外接麦文案",
      V.look(phase: .idle, micAlwaysOn: false, botName: "j", externalIdle: lArmed).label == lArmed)
check("  图标跟普通待机不同（看得出处在外接麦模式）",
      V.look(phase: .idle, micAlwaysOn: false, botName: "j", externalIdle: lArmed).icon
          != V.look(phase: .idle, micAlwaysOn: false, botName: "j").icon)
check("麦克风常开压过外接麦文案",
      V.look(phase: .idle, micAlwaysOn: true, botName: "j", externalIdle: lArmed).label == "麦克风常开中")
check("开麦触发在录 → 关麦发送", V.look(phase: .recording, micAlwaysOn: false, botName: "j", externalHeld: true).label == "关麦发送")
check("开麦触发准备中 → 关麦发送", V.look(phase: .starting, micAlwaysOn: false, botName: "j", externalHeld: true).label == "关麦发送")
check("手指按着（不是开麦触发）照旧松开发送",
      V.look(phase: .recording, micAlwaysOn: false, botName: "j", externalIdle: lArmed).label == "松开发送")
check("外接麦参数不给时原文案不变", V.look(phase: .idle, micAlwaysOn: false, botName: "j").label == "按住说话")
check("发送中不受外接麦影响", V.look(phase: .sending, micAlwaysOn: false, botName: "j", externalIdle: lArmed, externalHeld: true).label == "发送中…")

// MARK: - 路由变化 / 引擎重挂稳定期防误触（Chris 2026-12-28 14:41 真实时序回归）

do {
    /// 逐 10ms 推进 `Gate`，同时推进单调时钟 `now`。
    func feedTimed(_ gate: inout R.Gate, open: Bool, duration: TimeInterval, startNow: TimeInterval) -> [R.Event] {
        var evs: [R.Event] = []
        let steps = Int((duration / R.chunk).rounded())
        for i in 0 ..< steps {
            let t = startNow + Double(i + 1) * R.chunk
            if let e = gate.step(open: open, seconds: R.chunk, now: t) { evs.append(e) }
        }
        return evs
    }

    // 真实时序 1/2/3（14:37:17 / 14:40:17 / 14:40:35）：
    // 插着猛玛 USB 外接麦已待命（armed）→ 戴上 AirPods 触发路由变化 newDeviceAvailable（t=100.000）→
    // +42ms 后缓冲出现有声（路由抖动/恢复），必须拦下，且 2s 稳定期结束若仍是有声，视为基线不触发按下！
    for label in ["14:37:17", "14:40:17", "14:40:35"] {
        var g = R.Gate()
        // 先跑过 warmup + 有声 + 关麦进 armed
        _ = feedTimed(&g, open: true, duration: 1.2, startNow: 0)
        _ = feedTimed(&g, open: false, duration: 0.9, startNow: 1.2)
        check("[\(label)] 初始已进待命 armed", g.state == .armed)

        // 戴上 AirPods：newDeviceAvailable 到达
        g.noteRouteChange(at: 100.0)
        // +40ms ~ +2.0s 内持续有声：不能触发 .press，且记下忽略日志
        let during = feedTimed(&g, open: true, duration: 1.95, startNow: 100.04)
        let logsDuring = g.drainIgnoredLogs()
        check("⭐ [\(label)] 路由变化后 2s 稳定期内有声绝不按下", during.isEmpty)
        check("⭐ [\(label)] 记录路由变化忽略日志",
              logsDuring.contains { $0.contains("外接麦开麦判定忽略") && $0.contains("路由变化后") })

        // 稳定期结束（102.0s 之后）仍是有声：把有声当基线（退回 waitingForClose），仍绝不触发 .press！
        let after = feedTimed(&g, open: true, duration: 0.5, startNow: 102.05)
        let logsAfter = g.drainIgnoredLogs()
        check("⭐ [\(label)] 稳定期结束仍是有声 ⇒ 视为基线不按下", after.isEmpty && g.state == .waitingForClose)
        check("[\(label)] 基线降级也记录日志", logsAfter.contains { $0.contains("基线") })

        // 之后用户真关麦 ≥0.8s 再开麦 ⇒ 照常灵敏触发按下！
        _ = feedTimed(&g, open: false, duration: 0.9, startNow: 103.0)
        check("[\(label)] 稳定期后真关麦回到 armed", g.state == .armed)
        let realPress = feedTimed(&g, open: true, duration: 0.15, startNow: 104.0)
        check("⭐ [\(label)] 猛玛静音键真关了再开 ⇒ 正常触发按下", realPress == [.press])
    }

    // 场景 B：麦本来就关着（armed），摘戴 AirPods 导致路由变化期间闪了一下 150ms 杂音，随后继续真实静音：
    // 2s 稳定期过后观察到 300ms 真实全零 ⇒ 保持 armed，之后真开麦 100ms 立即按下！
    do {
        var g = R.Gate()
        _ = feedTimed(&g, open: true, duration: 1.2, startNow: 0)
        _ = feedTimed(&g, open: false, duration: 0.9, startNow: 1.2)
        g.noteRouteChange(at: 200.0)
        let glitch = feedTimed(&g, open: true, duration: 0.15, startNow: 200.04)
        check("稳定期内 150ms 杂音不按下", glitch.isEmpty)
        // 接着静音度过稳定期并再静 0.35s（≥ stableCloseHold 300ms）
        _ = feedTimed(&g, open: false, duration: 2.2, startNow: 200.20)
        check("稳定期后看到 ≥300ms 真实全零：保持 armed", g.state == .armed && g.hasStableClose)
        // 现在真开麦：100ms 立即按下
        let press = feedTimed(&g, open: true, duration: 0.12, startNow: 202.50)
        check("⭐ 摘戴 AirPods 后麦仍静音，随后真按静音键开麦 ⇒ 100ms 立即按下", press == [.press])
    }

    // 场景 C：常开引擎重挂（reset + noteEngineStarted）引入的 1.5s 假全零不算关麦
    do {
        var g = R.Gate()
        _ = g.reset(at: 300.0, reason: .engineRestart)
        // 重挂稳定期内先喂 1.5s 假全零
        let ev1 = feedTimed(&g, open: false, duration: 1.5, startNow: 300.0)
        check("引擎重挂稳定期内的全零不算关麦（还在 waitingForSignal）", ev1.isEmpty && g.state == .waitingForSignal)
        // 稳定期过后恢复有声 ⇒ 只算基线（waitingForClose），不按下
        let ev2 = feedTimed(&g, open: true, duration: 0.5, startNow: 302.1)
        check("重挂后恢复有声视为基线不按下", ev2.isEmpty && g.state == .waitingForClose)
    }

    // 场景 D：正在说话（talking）中途遇路由变化，不误打断；真关麦仍正常松开发送
    do {
        var g = R.Gate()
        _ = feedTimed(&g, open: true, duration: 1.2, startNow: 0)
        _ = feedTimed(&g, open: false, duration: 0.9, startNow: 1.2)
        let p = feedTimed(&g, open: true, duration: 0.15, startNow: 2.2)
        check("进入 talking", p == [.press] && g.state == .talking)
        g.noteRouteChange(at: 3.0)
        let keepTalking = feedTimed(&g, open: true, duration: 0.5, startNow: 3.05)
        check("说话途中路由变化不误松手", keepTalking.isEmpty && g.state == .talking)
        let rel = feedTimed(&g, open: false, duration: 0.35, startNow: 3.6)
        check("说话途中真关麦照常松开发送", rel == [.release] && g.state == .armed)
    }
}

// MARK: - 可选：真录音

if let path = ProcessInfo.processInfo.environment["CC_EXTMIC_WAV"], let d = FileManager.default.contents(atPath: path) {
    // 只认 44 字节头的 16 位单声道 PCM（041.wav 就是）
    let rate = Double(d[24 ..< 28].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
    let pcm = d[44...].withUnsafeBytes { raw in Array(raw.bindMemory(to: Int16.self)) }
    let sig = pcm.map { Float($0) / 32768 }
    for block in [2048, 4800] {
        let evs = run(sig, rate: rate, block: block)
        print("  真录音 块 \(block)：\(evs.map { "\($0.0)@\(String(format: "%.2f", $0.1))s" })")
        check("真录音 块 \(block)：一次按下（8.7 s 后）一次松开（12.6 s 后）",
              evs.map(\.0) == [.press, .release] && evs[0].1 > 8.7 && evs[0].1 < 8.9 && evs[1].1 > 12.8 && evs[1].1 < 13.1)
    }
}

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
