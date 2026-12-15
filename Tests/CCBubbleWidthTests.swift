// 聊天气泡最大宽度（`CCBubbleWidth`，Chris 2026-12-15 11:19：左右气泡宽度不一致，照微信 / 飞书两边一样宽）。
//
// 要钉住的（比例 0.64、上限 730 是 `CCChatType` 里的数，量自飞书截图；这里按字面写，改了那边要回来改这里）：
//   ① 宽屏：min(聊天区 × 0.64, 730)；飞书截图那个窗口（聊天区 1149pt）给出 ≈ 730，跟截图里两条满宽气泡 728 / 737 对得上；
//   ② 我们截图那个窗口（聊天区 1278pt）原来绿 1115 / 灰 584，现在都是 730；
//   ③ 手机不封顶（.infinity）—— iPhone 不能比原来窄；
//   ④ 宽度还没量到（0 / NaN / 无穷）用上限，不出现 0 宽气泡；
//   ⑤ 内容上限＝气泡上限 − 2 × 12，不为负；窄屏 .infinity 透传；
//   ⑥ 随窗口变宽单调不减、永不超过 730；
//   ⑦ Mac 最窄聊天区 360 时不比原来「行里剩的空间」窄（360 − 40 边距 − 36 头像 − 14 间距 − 48 Spacer ＝ 222）。
//
// 跑法：
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCBubbleWidth.swift /tmp/swtest/
//   cp Tests/CCBubbleWidthTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCBubbleWidth.swift main.swift -o t && ./t'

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

typealias B = CCBubbleWidth
let ratio = 0.64
let cap = 730.0
let pad = 12.0
func wideBubble(_ w: Double) -> Double { B.bubble(chatWidth: w, wide: true, ratio: ratio, cap: cap) }

// ① 飞书截图那个窗口
let feishu = wideBubble(1149)
check("飞书窗口 ≈ 730（截图 728 / 737）", abs(feishu - 730) <= 10, "\(feishu)")
check("比例在截图量出的 0.634–0.641 之间", ratio >= 0.634 && ratio <= 0.641)
check("上限在截图两条满宽气泡之间", cap >= 728 && cap <= 737)

// ② 我们截图那个窗口
check("聊天区 1278 → 730", wideBubble(1278) == 730)
check("左右同一个数（原来 1115 对 584）", wideBubble(1278) < 1115 && wideBubble(1278) > 584)

// ③ 手机
check("手机不封顶", B.bubble(chatWidth: 393, wide: false, ratio: ratio, cap: cap) == .infinity)
check("手机宽度未知也不封", B.bubble(chatWidth: 0, wide: false, ratio: ratio, cap: cap) == .infinity)
check("手机内容上限透传 .infinity",
      B.content(chatWidth: 393, wide: false, ratio: ratio, cap: cap, padH: pad) == .infinity)

// ④ 没量到
check("宽度 0 用上限", wideBubble(0) == cap)
check("宽度负数用上限", wideBubble(-5) == cap)
check("NaN 用上限", wideBubble(.nan) == cap)
check("无穷用上限", wideBubble(.infinity) == cap)

// ⑤ 内容上限
check("内容＝气泡 − 24", B.content(chatWidth: 1278, wide: true, ratio: ratio, cap: cap, padH: pad) == 706)
check("窄到离谱也不为负", B.content(chatWidth: 10, wide: true, ratio: ratio, cap: cap, padH: pad) == 0)
check("中等宽度按比例", abs(B.content(chatWidth: 800, wide: true, ratio: ratio, cap: cap, padH: pad) - (512 - 24)) < 1e-9)

// ⑥ 单调、封顶
var prev = -1.0
var mono = true
var capped = true
for w in stride(from: 200.0, through: 3000.0, by: 13) {
    let b = wideBubble(w)
    if b < prev { mono = false }
    if b > cap { capped = false }
    prev = b
}
check("随宽度单调不减", mono)
check("永不超过上限", capped)
check("上限从 1140.6pt 起生效", wideBubble(1140) < cap && wideBubble(1141) == cap)

// ⑦ Mac 最窄聊天区
check("Mac 聊天区 360：不比原来行里剩的 222 窄", wideBubble(360) >= 222, "\(wideBubble(360))")

// nonisolated：编译期断言（View 里调，但纯函数不该绑主线程）
nonisolated func fromNonisolated() -> Double { B.bubble(chatWidth: 1000, wide: true, ratio: 0.5, cap: 900) }
check("从 nonisolated 上下文能调", fromNonisolated() == 500)

print("CCBubbleWidth: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
