// Mac / iPad 宽屏三栏随窗口宽度怎么排（`CCMacColumns`，Chris 2026-12-14 下午：照微信 Mac 版能缩很小、布局动态切换）。
//
// 要钉住的：
//   ① 宽：列表照用户拖的宽度；拖的宽度先夹到 180–380；
//   ② 中：先保聊天区 ≥ 360，再压列表，压到 180 为止；
//   ③ 窄：放不下「图标栏 ＋ 180 ＋ 360」就单栏（Mac 阈值 600，iPad 图标栏 72 ⇒ 612），边界左闭；
//   ④ 还没量到宽度（0）按两栏原宽，不闪单栏；
//   ⑤ 步骤详情页：聊天页够 360 ＋ 320 才并排，带回差，边界附近来回拖不跳；
//   ⑥ 窗口最小宽 = 图标栏 ＋ 360。
//
// 跑法：
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCMacColumns.swift /tmp/swtest/
//   cp Tests/CCMacColumnsTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCMacColumns.swift main.swift -o t && ./t'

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

typealias C = CCMacColumns
let rail = 60.0

// ① 宽
check("宽：列表照原宽", C.layout(total: 1100, rail: rail, preferredList: 250) == .init(single: false, list: 250))
check("拖的宽度夹上限", C.layout(total: 1600, rail: rail, preferredList: 900).list == 380)
check("拖的宽度夹下限", C.layout(total: 1100, rail: rail, preferredList: 50).list == 180)
check("NaN 回默认", C.clampList(.nan) == 250 && C.clampList(.infinity) == 250)

// ② 中：聊天区保 360
let mid = C.layout(total: 620, rail: rail, preferredList: 250)
check("中：压列表保聊天", mid == .init(single: false, list: 200), "\(mid)")
check("中：聊天区正好 360", 620 - rail - mid.list == 360)
check("中：列表够宽时不动", C.layout(total: 670, rail: rail, preferredList: 250).list == 250)

// ③ 窄：单栏
check("阈值 600 左闭：600 两栏", C.layout(total: 600, rail: rail, preferredList: 250) == .init(single: false, list: 180))
check("599 单栏", C.layout(total: 599, rail: rail, preferredList: 250).single)
check("最窄窗口单栏", C.layout(total: C.minWindowWidth(rail: rail), rail: rail, preferredList: 250).single)
check("iPad 图标栏 72：611 单栏、612 两栏",
      C.layout(total: 611, rail: 72, preferredList: 250).single && !C.layout(total: 612, rail: 72, preferredList: 250).single)
// 从宽拖到窄，列表宽单调不增、聊天区永不小于 360
var prevList = 1e9
var mono = true
var chatOK = true
for w in stride(from: 1400.0, through: 420.0, by: -7) {
    let l = C.layout(total: w, rail: rail, preferredList: 300)
    if l.single { continue }
    if l.list > prevList { mono = false }
    prevList = l.list
    if w - rail - l.list < 360 { chatOK = false }
}
check("拖窄：列表单调变窄", mono)
check("拖窄：聊天区始终 ≥ 360", chatOK)

// ④ 没量到
check("宽度 0 按两栏原宽", C.layout(total: 0, rail: rail, preferredList: 260) == .init(single: false, list: 260))

// ⑤ inspector
check("并排边界：浮层时到 692 才并排", !C.inspectorInline(page: 691, wasInline: false)
    && C.inspectorInline(page: 692, wasInline: false) && C.inspectorInline(page: 900, wasInline: false))
check("回差：并排时到 668 才收", C.inspectorInline(page: 669, wasInline: true) && C.inspectorInline(page: 668, wasInline: true)
    && !C.inspectorInline(page: 667, wasInline: true))
var inl = true
var flips = 0
for w in [700.0, 679, 681, 678, 682, 676, 684, 680] {
    let n = C.inspectorInline(page: w, wasInline: inl)
    if n != inl { flips += 1 }
    inl = n
}
check("边界附近来回拖不跳", flips == 0)
check("没量到保持原状", C.inspectorInline(page: 0, wasInline: true) && !C.inspectorInline(page: 0, wasInline: false))

// ⑥
check("窗口最小宽", C.minWindowWidth(rail: 60) == 420 && C.minWindowWidth(rail: 72) == 432)

// nonisolated：编译期断言（布局在 View 里调，但纯函数不该绑主线程）
nonisolated func fromNonisolated() -> Bool { C.layout(total: 500, rail: 60, preferredList: 250).single }
check("从 nonisolated 上下文能调", fromNonisolated())

print("CCMacColumns: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
