// 长按 / 右键消息浮层的纯逻辑（`CCMessageMenuRules`），2026-12-16 二次返工（照飞书锚定浮层，docs/quote-design.md §11）。
//
// 要钉住的：
//   ① 先放下面；下面放不下翻到上面；两边都放不下压在气泡上、夹进边距
//   ② 长回复只看可见的那一截（上半截滚出屏幕时卡片贴着看得见的部分）
//   ③ 横向：左边气泡贴前沿、右边气泡贴后沿；出界换另一条边；还出界夹进边距；卡片比容器宽时贴左
//   ④ 鼠标点（宽 0）：从点往右展开，右边放不下往左；往下放不下往上
//   ⑤ 卡片宽度封顶 / 保底
//   ⑥ cc.caps 里有没有 react
//
// 跑法（同 Tests/README.md）：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCMessageMenuRules.swift /tmp/swtest/
//   cp Tests/CCMessageMenuRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCMessageMenuRules.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0

func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("FAIL \(label) \(detail)")
    }
}

typealias R = CCMessageMenuRules
let screen = CGSize(width: 800, height: 1000)
let card = CGSize(width: 300, height: 200)

// ① 竖直
do {
    // 气泡在上半屏：放下面，紧贴 gap
    let p = R.place(anchor: CGRect(x: 60, y: 100, width: 400, height: 80), card: card, container: screen)
    check("下面放得下 → below", p.edge == .below, "\(p)")
    check("below 的 y = 气泡底 + 8", p.origin.y == 188, "\(p.origin.y)")

    // 气泡贴底：翻上去
    let q = R.place(anchor: CGRect(x: 60, y: 850, width: 400, height: 80), card: card, container: screen)
    check("下面放不下 → above", q.edge == .above, "\(q)")
    check("above 的 y = 气泡顶 − 8 − 卡高", q.origin.y == 850 - 8 - 200, "\(q.origin.y)")

    // 下面刚好放得下（边界：maxY + gap + h == H − margin）
    let edge = R.place(anchor: CGRect(x: 60, y: 500, width: 100, height: 284), card: card, container: screen)
    check("下面刚好放得下仍算 below（≤ 闭区间）", edge.edge == .below, "\(edge)")
    let edge1 = R.place(anchor: CGRect(x: 60, y: 500, width: 100, height: 285), card: card, container: screen)
    check("差 1pt 就翻上去", edge1.edge == .above, "\(edge1)")

    // 上面刚好放得下（minY − gap − h == margin）
    let top = R.place(anchor: CGRect(x: 60, y: 216, width: 100, height: 700), card: card, container: screen)
    check("上面刚好放得下 → above", top.edge == .above && top.origin.y == 8, "\(top)")

    // 两边都放不下：压在气泡上，居中夹进边距
    let o = R.place(anchor: CGRect(x: 60, y: 150, width: 400, height: 700), card: card, container: screen)
    check("两边都放不下 → overlap", o.edge == .overlap, "\(o)")
    check("overlap 居中于气泡", o.origin.y == 500 - 100, "\(o.origin.y)")
}

// ② 长回复只看可见那一截
do {
    // 气泡从 −2000 到 900：可见 0…900，下面剩 100 放不下、上面也没有 ⇒ overlap，居中于可见段（450）
    let p = R.place(anchor: CGRect(x: 60, y: -2000, width: 400, height: 2900), card: card, container: screen)
    check("长回复：只看可见段", p.edge == .overlap && p.origin.y == 450 - 100, "\(p)")
    // 气泡从 −2000 到 300：可见 0…300，下面放得下 ⇒ below 且贴着 300
    let q = R.place(anchor: CGRect(x: 60, y: -2000, width: 400, height: 2300), card: card, container: screen)
    check("长回复上半截滚出：贴可见段底", q.edge == .below && q.origin.y == 308, "\(q)")
    // 气泡下半截在屏幕外（900 到 3000）：可见 900…1000，翻上去贴 900
    let r = R.place(anchor: CGRect(x: 60, y: 900, width: 400, height: 2100), card: card, container: screen)
    check("长回复下半截在屏外：贴可见段顶", r.edge == .above && r.origin.y == 900 - 8 - 200, "\(r)")
    // 整个在可见区外：不崩、夹回屏内
    let s = R.place(anchor: CGRect(x: 60, y: 1200, width: 400, height: 50), card: card, container: screen)
    check("整个在屏外：卡片仍在屏内", s.origin.y >= 8 && s.origin.y + 200 <= 992, "\(s)")
}

// ③ 横向
do {
    let l = R.place(anchor: CGRect(x: 60, y: 100, width: 200, height: 40), card: card, container: screen)
    check("左边气泡贴前沿", l.origin.x == 60, "\(l.origin.x)")
    let r = R.place(anchor: CGRect(x: 500, y: 100, width: 240, height: 40), card: card, container: screen)
    check("右边气泡贴后沿", r.origin.x == 740 - 300, "\(r.origin.x)")
    // 右边的短气泡：后沿对齐会让卡片左边出界？740−300=440 不出界；造一个窄屏的
    let narrow = CGSize(width: 400, height: 1000)
    let rn = R.place(anchor: CGRect(x: 300, y: 100, width: 60, height: 40), card: card, container: narrow)
    check("窄屏右边短气泡：后沿对齐", rn.origin.x == 360 - 300, "\(rn.origin.x)")
    // 左边气泡太靠右，前沿对齐出界 ⇒ 换后沿
    let ln = R.place(anchor: CGRect(x: 150, y: 100, width: 60, height: 40), card: card, container: narrow, trailing: false)
    check("前沿出界换后沿（还出界就夹）", ln.origin.x == 92, "\(ln.origin.x)")   // 后沿 210−300=−90 也出界 ⇒ 夹到 400−8−300
    let ln2 = R.place(anchor: CGRect(x: 200, y: 100, width: 150, height: 40), card: card, container: narrow, trailing: false)
    check("前沿出界、后沿放得下 ⇒ 后沿", ln2.origin.x == 350 - 300, "\(ln2.origin.x)")
    // 两条边都放得下时，按气泡在哪半边选（不能靠「出界换边」碰巧对上）
    let lw = R.place(anchor: CGRect(x: 100, y: 100, width: 400, height: 40), card: card, container: screen)
    check("左半边宽气泡：两边都行时贴前沿", lw.origin.x == 100, "\(lw.origin.x)")
    let rw = R.place(anchor: CGRect(x: 300, y: 100, width: 400, height: 40), card: card, container: screen)
    check("右半边宽气泡：两边都行时贴后沿", rw.origin.x == 400, "\(rw.origin.x)")
    // 显式 trailing 覆盖自动判断
    let forced = R.place(anchor: CGRect(x: 60, y: 100, width: 400, height: 40), card: card, container: screen, trailing: true)
    check("显式 trailing", forced.origin.x == 460 - 300, "\(forced.origin.x)")
    // 卡片比容器还宽：贴左边距
    let tiny = R.place(anchor: CGRect(x: 20, y: 100, width: 100, height: 40), card: card, container: CGSize(width: 250, height: 1000))
    check("卡片比容器宽：贴左", tiny.origin.x == 8, "\(tiny.origin.x)")
    // 卡片比容器还高：贴顶
    let short = R.place(anchor: CGRect(x: 20, y: 50, width: 100, height: 40), card: card, container: CGSize(width: 800, height: 150))
    check("卡片比容器高：贴顶", short.origin.y == 8 && short.edge == .overlap, "\(short)")
}

// ④ 鼠标点
do {
    let p = R.place(anchor: CGRect(x: 100, y: 100, width: 0, height: 0), card: card, container: screen, gap: 2)
    check("鼠标：往右下展开", p.origin == CGPoint(x: 100, y: 102) && p.edge == .below, "\(p)")
    let q = R.place(anchor: CGRect(x: 700, y: 900, width: 0, height: 0), card: card, container: screen, gap: 2)
    check("鼠标靠右下：往左上展开", q.origin == CGPoint(x: 400, y: 698) && q.edge == .above, "\(q)")
    // 鼠标在右半边也从点往右（不按气泡左右判断）
    let r = R.place(anchor: CGRect(x: 450, y: 100, width: 0, height: 0), card: card, container: screen, gap: 2)
    check("鼠标在右半边仍往右展开", r.origin.x == 450, "\(r.origin.x)")
}

// ⑦ 表情浮条 preferAbove（§13.6）：先上后下；上面放不下翻下面；都放不下压在上面；默认参数不变
do {
    let bar = CGSize(width: 304, height: 52)
    let mid = CGRect(x: 60, y: 400, width: 400, height: 80)
    let p = R.place(anchor: mid, card: bar, container: screen, preferAbove: true)
    check("浮条：两边都放得下 ⇒ 上面", p.edge == .above && p.origin.y == 400 - 8 - 52, "\(p)")
    check("卡片默认仍先下", R.place(anchor: mid, card: bar, container: screen).edge == .below)
    // 上面刚好放得下：minY − gap − h == margin
    let tight = R.place(anchor: CGRect(x: 60, y: 68, width: 400, height: 80), card: bar, container: screen, preferAbove: true)
    check("浮条：上面刚好放下（闭区间）", tight.edge == .above && tight.origin.y == 8, "\(tight)")
    let flip = R.place(anchor: CGRect(x: 60, y: 67, width: 400, height: 80), card: bar, container: screen, preferAbove: true)
    check("浮条：上面差 1pt ⇒ 翻到下面", flip.edge == .below && flip.origin.y == 67 + 80 + 8, "\(flip)")
    let big = R.place(anchor: CGRect(x: 60, y: 30, width: 400, height: 960), card: bar, container: screen, preferAbove: true)
    check("浮条：都放不下 ⇒ 压在上面", big.edge == .overlap, "\(big)")
    let right = R.place(anchor: CGRect(x: 500, y: 400, width: 290, height: 80), card: bar, container: screen, preferAbove: true)
    check("浮条：右边气泡贴后沿、出界夹进边距", right.origin.x + 304 <= 800 - 8 && right.origin.x >= 8, "\(right)")
}

// ⑤ 宽度
check("宽屏封顶 300", R.cardWidth(container: 1200) == 300)
check("手机竖屏 375 → 300", R.cardWidth(container: 375) == 300)
check("窄 260 → 244", R.cardWidth(container: 260) == 244)
check("很窄保底 220", R.cardWidth(container: 150) == 220)

// ⑥ caps
check("caps 有 react", R.supportsReact(capsRaw: #"["quote","react"]"#))
check("caps 没 react", !R.supportsReact(capsRaw: #"["quote"]"#))
check("caps 缺失", !R.supportsReact(capsRaw: nil))
check("caps 坏 JSON", !R.supportsReact(capsRaw: "react"))
check("caps 不是字符串", !R.supportsReact(capsRaw: #"[1,{"react":true}]"#))
check("表情 7 个且不重复（第二期加 ✅）", R.reactions.count == 7 && Set(R.reactions).count == 7)
check("长按 0.35 s", R.pressDuration == 0.35)

print("CCMessageMenuRules: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
