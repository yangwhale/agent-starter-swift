// 气泡正文怎么回答 SwiftUI 的尺寸提议（`CCTextFitRules`，Chris 12-16 17:03：iPhone 上长消息气泡只有屏宽四成）。
//
// 要钉住的：
//   ① 宽 0 / 负数 / 不到 1pt 是「探最窄」，不能当成不限宽（这就是那个 bug：原来 0 → 100000，最窄 ＝ 最宽、伸缩性 0）；
//   ② nil / ∞ / NaN 才是不限宽（理想尺寸）；
//   ③ 正常宽度报 min(用到的最宽一行, 提议宽)，短消息按内容收窄、长消息顶满提议宽；
//   ④ 探最窄时报真实用到的宽（可以比提议宽，同 SwiftUI `Text`），不被 1pt 截成 1；
//   ⑤ 缓存键：`.minimum` 和 `.width(1)` 排版宽相同但要分开缓存；
//   ⑥ 拿一个按词贪心折行的假排版器喂截图那条多段长消息：伸缩性 ＝ 最宽 − 最窄 必须远大于 0（原来的规则下是 0），
//      iPhone 一行能给的宽、Mac / iPad 封顶宽都能顶满，短消息仍然只有自己那么宽。
//
// 跑法：
//   mkdir -p /tmp/swtest-fit && cp VoiceAgent/CloseCrab/CCTextFitRules.swift VoiceAgent/CloseCrab/CCBubbleWidth.swift /tmp/swtest-fit/
//   cp Tests/CCTextFitRulesTests.swift /tmp/swtest-fit/main.swift
//   docker run --rm -v /tmp/swtest-fit:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCTextFitRules.swift CCBubbleWidth.swift main.swift -o t && ./t'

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

typealias R = CCTextFitRules

// ① 探最窄
check("0 → minimum", R.probe(0) == .minimum)
check("-5 → minimum", R.probe(-5) == .minimum)
check("0.5 → minimum", R.probe(0.5) == .minimum)
check("-∞ → natural（不是有限数）", R.probe(-.infinity) == .natural)
check("minimum 排版宽 1", R.layoutWidth(.minimum) == 1)

// ② 不限宽
check("nil → natural", R.probe(nil) == .natural)
check("∞ → natural", R.probe(.infinity) == .natural)
check("NaN → natural", R.probe(.nan) == .natural)
check("natural 排版宽 100000", R.layoutWidth(.natural) == 100_000)

// ③ 正常宽
check("1 → width(1)（左闭）", R.probe(1) == .width(1))
check("241 → width(241)", R.probe(241) == .width(241))
check("width 排版宽原样", R.layoutWidth(.width(241)) == 241)
check("短内容按内容收窄", R.reportedWidth(.width(241), used: 80.2) == 81)
check("长内容不超过提议宽", R.reportedWidth(.width(241), used: 240.6) == 241)
check("用到的比提议宽（单个长词）封到提议宽", R.reportedWidth(.width(100), used: 160) == 100)
check("负的用到宽当 0", R.reportedWidth(.width(100), used: -3) == 0)

// ④ 探最窄 / 不限宽报真实宽
check("minimum 报真实宽，不截成 1", R.reportedWidth(.minimum, used: 16.3) == 17)
check("natural 报真实宽", R.reportedWidth(.natural, used: 1234.2) == 1235)

// ⑤ 缓存键
check(".minimum ≠ .width(1)", R.Probe.minimum != R.Probe.width(1))
check("同宽同键", Set([R.Probe.width(241), .width(241), .natural, .minimum]).count == 3)

// ⑥ 假排版器：词贪心折行（放不下的长词单独一行、按字符硬折），返回用到的最宽一行。
// 宽度：汉字 16、ASCII 8.5（16pt 系统字的量级；只看相对关系）。空行是空段落、宽 0。
func charWidth(_ c: Character) -> Double { c.isASCII ? 8.5 : 16 }

/// 切成「不可拆单元」：连续 ASCII 非空格是一个词，汉字一个字一个单元，空格单独一个单元。
func units(_ line: String) -> [String] {
    var out: [String] = []
    var cur = ""
    for c in line {
        if c.isASCII && c != " " {
            cur.append(c)
        } else {
            if !cur.isEmpty { out.append(cur); cur = "" }
            out.append(String(c))
        }
    }
    if !cur.isEmpty { out.append(cur) }
    return out
}

func usedWidth(_ text: String, layoutWidth w: Double) -> Double {
    var widest = 0.0
    for para in text.components(separatedBy: "\n") {
        var x = 0.0
        for u in units(para) {
            let uw = u.reduce(0) { $0 + charWidth($1) }
            if x > 0, x + uw > w {
                widest = max(widest, x)
                x = 0
                if u == " " { continue }   // 行首空格吃掉
            }
            if uw > w {   // 一个单元比整行还宽：按字符硬折，每行至少一个字
                for c in u {
                    let cw = charWidth(c)
                    if x > 0, x + cw > w { widest = max(widest, x); x = 0 }
                    x += cw
                }
            } else {
                x += uw
            }
        }
        widest = max(widest, x)
    }
    return widest
}

/// 新规则下的 sizeThatFits 宽。
func fit(_ text: String, _ proposed: Double?) -> Double {
    let p = R.probe(proposed)
    return R.reportedWidth(p, used: usedWidth(text, layoutWidth: R.layoutWidth(p)))
}

/// 修之前的规则（照抄原 `CCTextMeasurer`）：不是有限正数一律按 100000 量。
func fitOld(_ text: String, _ proposed: Double?) -> Double {
    let width = proposed ?? .infinity
    let w = width.isFinite && width > 0 ? width : 100_000
    return min(usedWidth(text, layoutWidth: w), w).rounded(.up)
}

// 截图那条（Chris 12-16 17:02 自己发的），多段、有空行、中英混排
let long = """
4 个 MaxText 通用框架/MoE 优化与修复（所有 m3/NNX 模型通用）：

#7044：单遍梯度裁剪复用全局 L2 范数
#7045：vocabulary_tiling 去 one-hot 融合 CE + BF16 AG + 修复 untied 模型的死 token_embedder AG
#7046：sharding.py 堆叠 1D norm 误走 FSDP 的 bug 修复
#7047：m3/core/moe.py gmm_v2 tail_chunks + 反向 tgmm_v2 先于 gmm_v2 PDL 重排 + MoE remat 标签

4 个 Qwen3.8 专属 TPU Pallas 算子与计算图优化（加速主仓现有的纯 JAX 实现）：
#7048：QSA 块稀疏 Pallas FlashAttention
"""
let short = "好的，收到"

let minNew = fit(long, 0), maxNew = fit(long, .infinity)
let minOld = fitOld(long, 0), maxOld = fitOld(long, .infinity)
check("修之前：最窄 ＝ 最宽（伸缩性 0，就是那个 bug）", minOld == maxOld, "\(minOld) vs \(maxOld)")
check("现在：最窄只有一两个字宽", minNew <= 2 * 16, "\(minNew)")
check("现在：最宽 ＝ 最长那一行不折", maxNew == usedWidth(long, layoutWidth: 100_000).rounded(.up))
check("现在：伸缩性远大于 0", maxNew - minNew > 500, "\(maxNew - minNew)")
check("nil 和 ∞ 一样（理想尺寸）", fit(long, nil) == maxNew)

// iPhone 393：一行能分给气泡内容的宽 ≈ 393 − 24 边距 − 16 间距 − 36 头像 − 48 Spacer − 24 内边距 ＝ 245
let phone = 245.0
let phoneFit = fit(long, phone)
check("iPhone 长消息顶满一行可给的宽", phoneFit >= phone - 16 && phoneFit <= phone, "\(phoneFit)")
check("iPhone 短消息按内容收窄", fit(short, phone) == usedWidth(short, layoutWidth: 1000).rounded(.up), "\(fit(short, phone))")

// Mac / iPad 两栏：内容上限 min(聊天区 × 0.64, 730) − 24
for chat in [600.0, 900.0, 1149.0, 1278.0, 2000.0] {
    let cap = CCBubbleWidth.content(chatWidth: chat, wide: true, ratio: 0.64, cap: 730, padH: 12)
    let f = fit(long, cap)
    check("宽屏聊天区 \(Int(chat)) 长消息顶满上限 \(Int(cap))", f >= cap - 16 && f <= cap, "\(f)")
    check("宽屏聊天区 \(Int(chat)) 短消息收窄", fit(short, cap) < 100, "\(fit(short, cap))")
}

// 单调：提议越宽，报的宽不减（到最长那一行为止）
var prev = 0.0
var mono = true
for w in stride(from: 1.0, through: 1500.0, by: 7.0) {
    let f = fit(long, w)
    if f + 16 < prev { mono = false }   // 贪心折行允许小于一个字宽的回退
    prev = max(prev, f)
}
check("提议变宽，报的宽大体不减", mono)

print("CCTextFitRules: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
