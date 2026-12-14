// 发送反馈：哪种发送、哪一刻、前台与否 ⇒ 震不震、响不响「咻」（`CCSendFeedbackRules`）—— 2026-12-14。
//
// Chris 16:47：「点击选择的时候没有音效」「手表发的语音经手机发出去时没有咻」。
//
// 要钉住的：
//   ① 打字 / 点选项：按下轻震、不响；发出才响「咻」、不再震；失败震错误、不响；
//   ② 本机按住说话 / 重发：按下这里不管；发出「成功震 ＋ 咻」；失败震错误；
//   ③ 手表转发：手机**从不震**；发出时前台或戴耳机才响，后台外放不响；失败不出声（手表自己报）；
//   ④ 锁屏 / 通知按钮：什么都不给；
//   ⑤ 「咻」只在 sent 时出现 —— 点了没发出去绝不响；
//   ⑥ 除手表转发外，结果不看前台 / 耳机；nonisolated。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCSendFeedbackRules.swift /tmp/swtest/
//   cp Tests/CCSendFeedbackRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCSendFeedbackRules.swift main.swift -o t && ./t'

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

typealias R = CCSendFeedbackRules
typealias P = CCSendFeedbackRules.Plan

func plan(_ s: R.Source, _ m: R.Moment, active: Bool = true, ears: Bool = false) -> P {
    R.plan(s, m, appActive: active, privateOutput: ears)
}

let bools = [false, true]

// MARK: - ① 打字 / 点选项

for s in [R.Source.typed, .choice] {
    for a in bools { for e in bools {
        let tag = "\(s) active=\(a) ears=\(e)"
        check("⭐ \(tag) 按下轻震不响", plan(s, .tapped, active: a, ears: e) == P(haptic: .tap, sound: false))
        check("⭐ \(tag) 发出响咻不再震", plan(s, .sent, active: a, ears: e) == P(haptic: .none, sound: true))
        check("\(tag) 失败震错误不响", plan(s, .failed, active: a, ears: e) == P(haptic: .error, sound: false))
    } }
}

// MARK: - ② 本机按住说话 / 重发

for s in [R.Source.voiceNote, .resend] {
    for a in bools { for e in bools {
        let tag = "\(s) active=\(a) ears=\(e)"
        check("\(tag) 按下不管", plan(s, .tapped, active: a, ears: e) == .silent)
        check("⭐ \(tag) 发出成功震＋咻（同按住说话原来那样）",
              plan(s, .sent, active: a, ears: e) == P(haptic: .success, sound: true))
        check("\(tag) 失败震错误", plan(s, .failed, active: a, ears: e) == P(haptic: .error, sound: false))
    } }
}

// MARK: - ③ 手表转发

for s in [R.Source.watchVoice, .watchChoice] {
    check("⭐ \(s) 前台外放：响", plan(s, .sent, active: true, ears: false) == P(haptic: .none, sound: true))
    check("⭐ \(s) 后台戴耳机：响", plan(s, .sent, active: false, ears: true) == P(haptic: .none, sound: true))
    check("⭐ \(s) 后台外放：不响", plan(s, .sent, active: false, ears: false) == .silent)
    check("\(s) 前台戴耳机：响", plan(s, .sent, active: true, ears: true) == P(haptic: .none, sound: true))
    for a in bools { for e in bools {
        for m in R.Moment.allCases {
            check("⭐ \(s) \(m) active=\(a) ears=\(e) 手机不震",
                  plan(s, m, active: a, ears: e).haptic == .none)
        }
        check("\(s) 按下不出声", plan(s, .tapped, active: a, ears: e) == .silent)
        check("\(s) 失败不出声（手表自己报）", plan(s, .failed, active: a, ears: e) == .silent)
    } }
}

// MARK: - ④ 锁屏 / 通知

for m in R.Moment.allCases { for a in bools { for e in bools {
    check("systemUI \(m) active=\(a) ears=\(e) 全静", plan(.systemUI, m, active: a, ears: e) == .silent)
} } }

// MARK: - ⑤ 「咻」只在 sent

for s in R.Source.allCases { for m in [R.Moment.tapped, .failed] { for a in bools { for e in bools {
    check("⭐ \(s) \(m) 不响咻", !plan(s, m, active: a, ears: e).sound)
} } } }
// 反过来：除了锁屏和「手表转发后台外放」，sent 一律响。
var sentSilent: [String] = []
for s in R.Source.allCases { for a in bools { for e in bools where !plan(s, .sent, active: a, ears: e).sound {
    sentSilent.append("\(s)/\(a)/\(e)")
} } }
check("⭐ sent 不响的组合恰好是锁屏 4 种 ＋ 手表转发后台外放 2 种",
      Set(sentSilent) == ["systemUI/false/false", "systemUI/false/true", "systemUI/true/false", "systemUI/true/true",
                          "watchVoice/false/false", "watchChoice/false/false"],
      "\(sentSilent)")

// MARK: - ⑥ 杂项

for s in R.Source.allCases where s != .watchVoice && s != .watchChoice {
    for m in R.Moment.allCases {
        let all = Set(bools.flatMap { a in bools.map { e in plan(s, m, active: a, ears: e) } })
        check("\(s) \(m) 不看前台 / 耳机", all.count == 1)
    }
}
check("来源 7 种（加新来源要回来补表）", R.Source.allCases.count == 7)
check("rawValue 互异", Set(R.Source.allCases.map(\.rawValue)).count == R.Source.allCases.count)


// 编译期：从非隔离上下文能调（拿掉 nonisolated 这里会报隔离错误）。
nonisolated func offMain() -> Bool { R.plan(.typed, .sent, appActive: true, privateOutput: false).sound }
check("nonisolated 可调", offMain())

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
