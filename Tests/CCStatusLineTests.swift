// 聊天页底部那行小灰字（`CCStatusLine`，服务端参与者属性 `cc.status`）。
//
// 要钉住的：
//   ① 解析服务端原样发的 JSON（样本照 CloseCrab `core/app_status.py` 的紧凑 JSON 抄，键名逐字对齐）；
//      缺字段 / 小数 / null 都不让整份作废，不是 JSON 对象才返回 nil；
//   ② 整行字跟飞书卡片底部那行同一个写法：忙时带「⏱ 45s」，不足 1 秒写「刚开始」，不忙不带耗时；
//      worker / 模型空串那段不写；
//   ③ 耗时 = 现在 − started_at，手机时钟慢了不出负数；不忙时就算带了 started_at 也不算耗时；
//   ④ 手机安全区够不够放：34pt 放、20pt（iPad 窄窗口）和 0（Home 键机型）不放。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCStatusLine.swift /tmp/swtest/
//   cp Tests/CCStatusLineTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCStatusLine.swift main.swift -o t && ./t'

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

// ① 解析
let busyRaw = #"{"busy":true,"ctx_pct":74,"model":"Opus 5.5","started_at":1765600000.25,"turns":40,"worker":"CC"}"#
let idleRaw = #"{"busy":false,"ctx_pct":12,"model":"G31P","started_at":null,"turns":3,"worker":"OC"}"#

let b = CCStatusLine.parse(busyRaw)
check("忙：解得出", b != nil)
check("忙：字段", b == CCStatusLine(busy: true, startedAt: 1765600000.25, ctxPct: 74, turns: 40,
                                   worker: "CC", model: "Opus 5.5"), "\(String(describing: b))")
let i = CCStatusLine.parse(idleRaw)
check("闲：started_at null → nil", i?.startedAt == nil && i?.busy == false)
check("闲：字段", i?.worker == "OC" && i?.model == "G31P" && i?.ctxPct == 12 && i?.turns == 3)

let partial = CCStatusLine.parse(#"{"ctx_pct":73.6,"turns":5.0}"#)
check("缺字段不作废、小数四舍五入", partial == CCStatusLine(ctxPct: 74, turns: 5), "\(String(describing: partial))")
check("多出来的键不碍事", CCStatusLine.parse(#"{"busy":false,"turns":1,"future":"x"}"#)?.turns == 1)
check("类型不对的字段给默认值", CCStatusLine.parse(#"{"busy":"yes","turns":"7","worker":3}"#) == CCStatusLine())
check("不是 JSON → nil", CCStatusLine.parse("not json") == nil)
check("JSON 数组 → nil", CCStatusLine.parse("[1,2]") == nil)
check("空串 → nil", CCStatusLine.parse("") == nil)
check("属性键逐字对齐服务端", CCStatusLine.attr == "cc.status")

// ② 整行字
let t0 = Date(timeIntervalSince1970: 1765600000.25)
check("忙 45 秒", b?.text(now: t0.addingTimeInterval(45)) == "⏱ 45s · 📊 ctx 74% · 🔄 T40 · 👷 CC · 🧠 Opus 5.5",
      b?.text(now: t0.addingTimeInterval(45)) ?? "nil")
check("忙不足 1 秒写「刚开始」", b?.text(now: t0.addingTimeInterval(0.4)).hasPrefix("⏱ 刚开始 · ") == true)
check("闲不带耗时", i?.text(now: t0) == "📊 ctx 12% · 🔄 T3 · 👷 OC · 🧠 G31P", i?.text(now: t0) ?? "nil")
check("worker / 模型空串不写那段", CCStatusLine(ctxPct: 1, turns: 2).text(now: t0) == "📊 ctx 1% · 🔄 T2")
check("耗时四舍五入", CCStatusLine.elapsedText(59.6) == "60s" && CCStatusLine.elapsedText(1.0) == "1s")
check("大数不换算（跟飞书一样写秒）", CCStatusLine.elapsedText(754) == "754s")

// ③ 耗时
check("手机时钟慢：不出负数", b?.elapsed(now: t0.addingTimeInterval(-3)) == 0)
check("手机时钟慢：显示「刚开始」", b?.text(now: t0.addingTimeInterval(-3)).hasPrefix("⏱ 刚开始") == true)
check("不忙带了 started_at 也不算耗时",
      CCStatusLine(busy: false, startedAt: 100, ctxPct: 1).elapsed(now: t0) == nil)
check("忙但没 started_at 不算耗时", CCStatusLine(busy: true, ctxPct: 1).elapsed(now: t0) == nil)

// ④ 安全区
check("全面屏 34pt 放", CCStatusLine.fitsInSafeArea(bottomInset: 34))
check("28pt 边界放（左闭）", CCStatusLine.fitsInSafeArea(bottomInset: 28))
check("iPad 窄窗口 20pt 不放", !CCStatusLine.fitsInSafeArea(bottomInset: 20))
check("Home 键机型 0 不放", !CCStatusLine.fitsInSafeArea(bottomInset: 0))

// nonisolated 编译期断言：delegate 回调里要读 attr、要 parse
nonisolated func fromDelegate(_ raw: String) -> CCStatusLine? {
    _ = CCStatusLine.attr
    return CCStatusLine.parse(raw)
}
check("nonisolated 上下文可用", fromDelegate(idleRaw) != nil)

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
