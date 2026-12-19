// 「处理中」卡片标题：飞书同款冒汗螃蟹 ＋ 俏皮话（`CCWittyTipsRules` ＋ 生成的 `CCWittyTips`，Chris 12-19 21:40）。
//
// 要钉住的：
//   ① 数据跟 feishu.py 一致：4 帧、102 句、每 2 帧换一句；没有空串、没有重复句；
//   ② 节奏照飞书：5 秒一帧，帧号 0,1,2,3,0… 循环；每 2 帧（10 秒）换一句，段内不变；
//   ③ 同一时刻重算永远同一句（TimelineView 一秒重算一次不能乱跳）；不同种子起句不同；
//      段与段之间独立随机、长跑下来每句都会轮到；
//   ④ 标题 ＝ 「帧 空格 句」，跟飞书 `_make_header` 同样子；时钟往回拨 / 非有限值不崩、当 0。
//
// 跑法：
//   mkdir -p /tmp/swtest-witty && cp VoiceAgent/CloseCrab/CCWittyTips.swift VoiceAgent/CloseCrab/CCWittyTipsRules.swift /tmp/swtest-witty/
//   cp Tests/CCWittyTipsTests.swift /tmp/swtest-witty/main.swift
//   docker run --rm -v /tmp/swtest-witty:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCWittyTips.swift CCWittyTipsRules.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond { passed += 1 } else { failed += 1; print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")") }
}
typealias R = CCWittyTipsRules
typealias D = CCWittyTips

// ① 数据
check("4 帧", D.crabFrames == ["🦀💦", "💦🦀💨", "🦀🔥", "💨🦀💦"], "\(D.crabFrames)")
check("102 句", D.tips.count == 102, "\(D.tips.count)")
check("每 2 帧换一句", D.tipChangeEvery == 2)
check("没有空句", D.tips.allSatisfy { !$0.isEmpty })
check("没有重复句", Set(D.tips).count == D.tips.count)
check("第一句对得上 feishu.py", D.tips.first == "脑子正在高速运转...")
check("句子都是一行", D.tips.allSatisfy { !$0.contains("\n") })

// ② 节奏
check("帧间隔 5 秒（飞书默认 FEISHU_PROGRESS_INTERVAL）", R.frameInterval == 5)
for (t, want) in [(0.0, 0), (4.999, 0), (5.0, 1), (9.9, 1), (10, 2), (15, 3), (19.99, 3), (20, 0), (25, 1), (3600, 0)] {
    check("第 \(t) 秒画第 \(want) 帧", R.frameIndex(elapsed: t) == want, "\(R.frameIndex(elapsed: t))")
}
let seed: UInt64 = 0xC0FFEE
for seg in 0 ..< 50 {
    let a = R.tipIndex(seed: seed, elapsed: Double(seg) * 10)
    let b = R.tipIndex(seed: seed, elapsed: Double(seg) * 10 + 9.999)
    let mid = R.tipIndex(seed: seed, elapsed: Double(seg) * 10 + 5)
    check("第 \(seg) 段（10 秒）内同一句", a == b && a == mid)
}
// 段边界真的会换：200 个边界里大部分换了（独立随机 1/102 的概率重复，不该超过 10 个）
var same = 0
for seg in 0 ..< 200 where R.tipIndex(seed: seed, elapsed: Double(seg) * 10 + 9.9) == R.tipIndex(seed: seed, elapsed: Double(seg + 1) * 10) {
    same += 1
}
check("过了段边界会换句（偶尔重复可以）", same <= 10, "\(same)/200 次没换")
// 换句只在段边界：5 秒那一帧不换
var midChanges = 0
for seg in 0 ..< 200 where R.tipIndex(seed: seed, elapsed: Double(seg) * 10 + 4.9) != R.tipIndex(seed: seed, elapsed: Double(seg) * 10 + 5) {
    midChanges += 1
}
check("段中间换帧不换句", midChanges == 0, "\(midChanges)")

// ③ 确定性、种子、覆盖
check("同一时刻重算同一句", (0 ..< 20).allSatisfy { _ in R.tip(seed: 42, elapsed: 37) == R.tip(seed: 42, elapsed: 37) })
let starts = Set((0 ..< 200).map { R.tipIndex(seed: UInt64($0) &* 0x1234_5678_9ABC, elapsed: 0) })
check("不同种子起句散开", starts.count >= 60, "\(starts.count) 种")
let seen = Set((0 ..< 5000).map { R.tipIndex(seed: 7, elapsed: Double($0) * 10) })
check("长跑每句都轮得到", seen.count == D.tips.count, "\(seen.count)")
check("下标都在范围内", (0 ..< 1000).allSatisfy { (0 ..< D.tips.count).contains(R.tipIndex(seed: UInt64($0), elapsed: Double($0))) })
check("seed = UInt64.max 不溢出崩溃", (0 ..< D.tips.count).contains(R.tipIndex(seed: .max, elapsed: 1e9)))

// ④ 标题样子、异常时钟
let h = R.header(seed: 99, elapsed: 12)
check("标题 ＝ 帧 空格 句", h == "\(D.crabFrames[2]) \(R.tip(seed: 99, elapsed: 12))", h)
check("标题以螃蟹开头", D.crabFrames.contains(String(h.split(separator: " ", maxSplits: 1)[0])))
check("时钟往回拨当第 0 帧", R.frameIndex(elapsed: -30) == 0 && R.tick(elapsed: -30) == 0)
check("时钟往回拨用第 0 段的句", R.tipIndex(seed: 5, elapsed: -30) == R.tipIndex(seed: 5, elapsed: 0))
check("NaN / 无穷不崩、当 0", R.tick(elapsed: .nan) == 0 && R.tick(elapsed: .infinity) == 0)
check("空列表不崩", R.frameIndex(elapsed: 9, count: 0) == 0 && R.tipIndex(seed: 1, elapsed: 9, count: 0) == 0)

// nonisolated 编译期断言：从非主线程上下文能直接读（工程默认 MainActor 隔离）
nonisolated func offMain() -> String { R.header(seed: 1, elapsed: 1) + D.tips[0] }
check("nonisolated 可读", !offMain().isEmpty)

print("CCWittyTipsTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
