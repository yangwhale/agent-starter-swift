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


// ⑦ 右侧 sidebar（2026-12-14 拍板：不限宽、聊天至少 360、窄窗先收会话列表再浮层、全屏盖整窗）
typealias M = CCMacColumns.SidebarMode
func sp(_ total: Double, list: Double = 250, open: Bool = true, full: Bool = false, sb: Double = 380,
        overlay: Bool = false, r: Double = 60) -> CCMacColumns.Split {
    C.split(total: total, rail: r, preferredList: list, open: open, fullScreen: full, preferredSidebar: sb, wasOverlay: overlay)
}
check("关着：跟三栏一样", sp(1100, open: false) == .init(single: false, list: 250, mode: .closed, sidebar: 0, chat: 790))
check("关着：窄窗单栏", sp(560, open: false).single && sp(560, open: false).mode == .closed)
let wide = sp(1600)
check("宽：照原宽并排", wide == .init(single: false, list: 250, mode: .inline, sidebar: 380, chat: 910), "\(wide)")
check("不限宽：拖到 1000 也照给", sp(1800, sb: 1000).sidebar == 1000 && sp(1800, sb: 1000).chat >= 360)
check("偏好宽太大：聊天保 360", sp(1100, sb: 5000).chat == 360 && sp(1100, sb: 5000).sidebar == 1100 - 60 - 250 - 360)
check("偏好比 320 小：按 320", sp(1600, sb: 100).sidebar == 320)
check("NaN 偏好回默认", C.clampSidebarPreference(.nan) == 380 && C.clampSidebarPreference(.infinity) == 380)
// 窄下来：先压 sidebar
let s1 = sp(1050)
check("中：先压 sidebar，列表不动", s1.list == 250 && s1.sidebar == 1050 - 60 - 250 - 360 && s1.chat == 360, "\(s1)")
// sidebar 压到底（≈320，并排时回差下沿 308）再压列表
let s2 = sp(950)
check("再窄：压列表", !s2.single && s2.list < 250 && s2.list >= 180 && s2.chat >= 360, "\(s2)")
// 列表压到 180 还不够 ⇒ 收列表
let s3 = sp(850)
check("再窄：收会话列表", s3.single && s3.list == 0 && s3.mode == .inline && s3.chat >= 360, "\(s3)")
// 收了列表还放不下 ⇒ 浮层
let s4 = sp(700)
check("再窄：浮层盖聊天页", s4.mode == .overlay && s4.single && s4.sidebar == 640 && s4.chat == 640, "\(s4)")
// 推算：默认 250 列表整窗约 1000 能并排（文档 §3.1），收起列表约 750
check("文档推算：60+250+692≈1000 并排不收列表", !sp(1002, sb: 320, overlay: true).single)
check("文档推算：收起列表约 752 并排", sp(752, overlay: true).mode == .inline && sp(751, overlay: true).mode == .overlay)
// 并排 ↔ 浮层回差
check("浮层时 691 不并排、692 并排", sp(60 + 691, overlay: true).mode == .overlay && sp(60 + 692, overlay: true).mode == .inline)
check("并排时 668 还并排、667 浮层", sp(60 + 668).mode == .inline && sp(60 + 667).mode == .overlay)
var ov = false, sflips = 0
for w in [740.0, 739, 741, 738, 742, 736, 744, 740] {
    let n = sp(w, overlay: ov).mode == .overlay
    if n != ov { sflips += 1 }
    ov = n
}
check("sidebar 边界附近来回拖不跳", sflips == 0)
// 从宽拖到窄：聊天并排时始终 ≥ 360，sidebar ≥ 308（回差下沿），列表单调不增，顺序：sidebar 先到底、列表后收
var invOK = true, listMono = true, lastList = 1e9, order = true
for w in stride(from: 2000.0, through: 430.0, by: -3) {
    let s = sp(w, sb: 700)
    if s.mode == .inline {
        if s.chat < 360 - 1e-9 || s.sidebar < 308 - 1e-9 { invOK = false }
        if abs(s.chat + s.sidebar + s.list + 60 - w) > 1e-6 { invOK = false }
        if !s.single && s.list < 250 && s.sidebar > 320 + 1e-9 { order = false }  // 压列表时 sidebar 必须已经压到底
    }
    let l = s.single ? 0 : s.list
    if l > lastList { listMono = false }
    lastList = l
}
check("拖窄：并排时聊天 ≥ 360、sidebar ≥ 308、宽度加起来等于窗口", invOK)
check("拖窄：列表单调不增", listMono)
check("拖窄：先压 sidebar 再压列表", order)
// 全屏
let fs = sp(1100, full: true)
check("全屏：sidebar 盖整窗（含图标栏）", fs.mode == .fullScreen && fs.sidebar == 1100)
check("全屏：底下照关着排（退出后原样）", fs.list == 250 && !fs.single && fs.chat == 790)
check("全屏：窄窗也是全屏", sp(500, full: true).mode == .fullScreen)
check("没开时全屏标记不起作用", sp(1100, open: false, full: true).mode == .closed)
check("没量到：保持并排 / 浮层不闪", sp(0).mode == .inline && sp(0, overlay: true).mode == .overlay && !sp(0).single)
check("iPad 图标栏 72 一样守 360", sp(1000, r: 72).chat >= 360 && sp(1000, r: 72).mode == .inline)
// 拖分隔条
check("拖：不到 320 停 320", C.clampSidebarDrag(100, page: 1000) == 320)
check("拖：聊天到 360 停住", C.clampSidebarDrag(900, page: 1000) == 640)
check("拖：中间照给", C.clampSidebarDrag(500, page: 1000) == 500)
check("拖：页太窄给 320", C.clampSidebarDrag(500, page: 600) == 320 && C.clampSidebarDrag(500, page: 0) == 320)
check("拖：NaN 不炸", C.clampSidebarDrag(.nan, page: 1000) == 380)

// ⑥
check("窗口最小宽", C.minWindowWidth(rail: 60) == 420 && C.minWindowWidth(rail: 72) == 432)

// nonisolated：编译期断言（布局在 View 里调，但纯函数不该绑主线程）
nonisolated func fromNonisolated() -> Bool { C.layout(total: 500, rail: 60, preferredList: 250).single }
check("从 nonisolated 上下文能调", fromNonisolated())

print("CCMacColumns: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
