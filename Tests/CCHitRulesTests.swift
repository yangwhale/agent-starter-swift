// 小图标按钮的点击区（`CCHitRules`）—— 2026-12-15。
//
// Chris 12:48：「这三个小点点的点击范围太狭窄了，必须点到点点本体才行」。
//
// 要钉住的：
//   ① 下限：鼠标 28、触屏 44；外扩只补不够的那一边、对半分、永不为负；空隙对半分加起来正好等于空隙；
//   ② 标题栏（Mac ＋ iPad 共用）：布局 28，iPad 外扩到 44 且相邻两颗（间距 18）不重叠；
//   ③ Mac 输入栏：布局 ≥ 28，图标中心不挪（26＋16 ＝ 28＋14）；
//   ④ 回复气泡播放键 ＋ 步骤图标：两个平台每颗点击区都 ≥ 下限；**相邻既不重叠（不抢点）也不留缝（没有死区）**
//      —— 有没有「跳过本段」两种排法都验；外扩不越过上面的正文间距和气泡内边距；iPhone 整排总宽跟原来一样；
//   ⑤ 手机输入行：四颗圆圈点击区都 ≥ 44×44；「在跑的任务」「笑脸」和「＋」不重叠不留缝（原来重叠 4pt 抢点）；
//      不越过输入框、不越出输入行内边距；
//   ⑥ nonisolated 编译期断言。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCHitRules.swift /tmp/swtest/
//   cp Tests/CCHitRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCHitRules.swift main.swift -o t && ./t'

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

typealias H = CCHitRules
let both: [H.Pointer] = [.mouse, .touch]
func name(_ p: H.Pointer) -> String { p == .mouse ? "Mac" : "触屏" }

// MARK: - ① 下限与几何

check("⭐ 鼠标下限 28", H.minimum(.mouse) == 28)
check("⭐ 触屏下限 44（HIG）", H.minimum(.touch) == 44)
#if os(macOS)
    check("本平台是鼠标", H.current == .mouse)
#else
    check("非 Mac 一律按触屏（含 iPad、visionOS）", H.current == .touch)
#endif

let o1 = H.outset(CGSize(width: 20, height: 4), min: 28)
check("⭐ ellipsis 那种扁条：左右各补 4、上下各补 12", o1 == H.Insets(left: 4, right: 4, top: 12, bottom: 12), "\(o1)")
check("补完正好 28×28", o1.hitSize(CGSize(width: 20, height: 4)) == CGSize(width: 28, height: 28))
check("已经够大：一点不补", H.outset(CGSize(width: 40, height: 36), min: 28) == .zero)
check("只有一边不够：只补那一边", H.outset(CGSize(width: 40, height: 36), min: 44) == H.Insets(left: 2, right: 2, top: 4, bottom: 4))
var neverNegative = true
for w in stride(from: 0.0, through: 60.0, by: 2.5) {
    for h in stride(from: 0.0, through: 60.0, by: 2.5) {
        for m in [28.0, 44.0] {
            let i = H.outset(CGSize(width: w, height: h), min: m)
            let hs = i.hitSize(CGSize(width: w, height: h))
            if i.left < 0 || i.right < 0 || i.top < 0 || i.bottom < 0 || hs.width < m || hs.height < m
                || i.left != i.right || i.top != i.bottom { neverNegative = false }
        }
    }
}
check("⭐ 扫 0–60 × 0–60：永不为负、补完一定 ≥ 下限、两边对称", neverNegative)
for g in [0.0, 4, 10, 12, 18] {
    let s = H.splitGap(g)
    check("空隙 \(g) 对半分：加起来正好等于空隙", s.trailing + s.leading == g && s.trailing == s.leading)
}
check("负空隙按 0（不往回缩）", H.splitGap(-4) == (0, 0))

// seams 自己先验：这正是原来手机输入行的配置（圆圈 30、间距 10、各扩 7）—— 必须报出 4pt 重叠
let oldPhone = H.hitSpans(widths: [30, 30], spacing: 10, insets: [.uniform(7), .uniform(7)])
check("⭐ 尺子自检：原来「在跑的任务 ＋ ＋」重叠 4pt", H.seams(oldPhone).overlap == 4, "\(H.seams(oldPhone))")
let oldMacKeys = H.hitSpans(widths: [13, 10, 13], spacing: 12, insets: [.zero, .zero, .zero])
check("尺子自检：原来 Mac 播放键键间 12pt 死区", H.seams(oldMacKeys).gap == 12)

// MARK: - ② 标题栏

for p in both {
    let hs = H.Header.outset(p).hitSize(CGSize(width: H.Header.layout, height: H.Header.layout))
    check("⭐ 标题栏 \(name(p))：点击区 ≥ \(H.minimum(p))", hs.width >= H.minimum(p) && hs.height >= H.minimum(p), "\(hs)")
    let row = H.hitSpans(widths: [H.Header.layout, H.Header.layout, H.Header.layout],
                         spacing: H.Header.spacing, insets: Array(repeating: H.Header.outset(p), count: 3))
    check("标题栏 \(name(p))：相邻两颗不重叠", H.seams(row).overlap <= 0, "\(H.seams(row))")
    check("标题栏 \(name(p))：上下不越出标题栏（52）", hs.height <= 52)
}
check("Mac 标题栏不外扩（布局框本身就是 28）", H.Header.outset(.mouse) == .zero)
check("⭐ 跟 sidebar tab 栏按钮同大（Mac 28）", H.Header.layout == 28)

// MARK: - ③ Mac 输入栏

check("⭐ Mac 输入栏布局框 ≥ 28", H.Composer.layout >= H.minimum(.mouse))
check("图标中心不挪：原来 26＋16，现在 28＋14", H.Composer.layout + H.Composer.spacing == 26 + 16)
check("Mac 输入栏相邻不重叠", H.Composer.spacing >= 0)

// MARK: - ④ 回复气泡播放键

/// 一排：n 颗播放键 ＋ 步骤图标（中间隔 tailGap）。
func replyRow(_ p: H.Pointer, keys n: Int) -> [ClosedRange<CGFloat>] {
    let k = H.Reply.key(p)
    var spans = H.hitSpans(widths: Array(repeating: k.width, count: n), spacing: H.Reply.keySpacing,
                           insets: (0..<n).map { H.Reply.keyOutset(p, last: $0 == n - 1) })
    let rowEnd = CGFloat(n) * k.width + CGFloat(max(0, n - 1)) * H.Reply.keySpacing
    let e = H.Reply.entryOutset(p)
    let entryX = rowEnd + H.Reply.tailGap(p)
    spans.append((entryX - e.left)...(entryX + H.Reply.entry.width + e.right))
    return spans
}

for p in both {
    let m = H.minimum(p)
    let k = H.Reply.key(p)
    for last in [false, true] {
        let hs = H.Reply.keyOutset(p, last: last).hitSize(k)
        check("⭐ 播放键 \(name(p))\(last ? "（重播）" : "")：点击区 ≥ \(m)×\(m)", hs.width >= m && hs.height >= m, "\(hs)")
    }
    let es = H.Reply.entryOutset(p).hitSize(H.Reply.entry)
    check("⭐ 步骤图标 \(name(p))：点击区 ≥ \(m)×\(m)", es.width >= m && es.height >= m, "\(es)")
    for n in [4, 5] {
        let s = H.seams(replyRow(p, keys: n))
        check("⭐ \(name(p)) \(n) 颗播放键 ＋ 步骤：相邻不重叠（不抢点）", s.overlap <= 0, "\(s)")
        check("⭐ \(name(p)) \(n) 颗播放键 ＋ 步骤：相邻不留缝（没有死区）", s.gap <= 0, "\(s)")
    }
    // 上面隔着正文 8pt（VStack spacing 2 × grid），下面是气泡内边距 10：外扩不能盖到正文上（正文可选中文字）
    let ko = H.Reply.keyOutset(p, last: false)
    check("\(name(p)) 播放键往上外扩不盖到正文（≤ 8）", ko.top <= 8, "\(ko.top)")
    check("\(name(p)) 播放键往下外扩不越出气泡（≤ 10）", ko.bottom <= 10, "\(ko.bottom)")
    let eo = H.Reply.entryOutset(p)
    check("\(name(p)) 步骤图标上下外扩不盖正文、不出气泡", eo.top <= 8 && eo.bottom <= 10)
    check("\(name(p)) 步骤图标往左正好吃一半空隙", eo.left == H.Reply.tailGap(p) / 2)
    check("\(name(p)) 播放键之间间距 0（宽度＝点击区宽度）", H.Reply.keySpacing == 0 && ko.left == 0 && ko.right == 0)
}
check("Mac 播放键不把气泡顶高太多（布局高 ≤ 16）", H.Reply.key(.mouse).height <= 16)
check("手机播放键布局高不变（36）", H.Reply.key(.touch).height == 36)
// iPhone 气泡不封顶：整排总宽要跟原来一样（原来 5×40 ＋ 4×4 ＋ 12 ＋ 40 ＝ 268）
let newPhoneRow = 5 * H.Reply.key(.touch).width + 4 * H.Reply.keySpacing + H.Reply.tailGap(.touch) + H.Reply.entry.width
check("⭐ iPhone 整排总宽不变（268）", newPhoneRow == 268, "\(newPhoneRow)")

// MARK: - ⑤ 手机输入行

let c = CGSize(width: H.Phone.circle, height: H.Phone.circle)
for (n, i) in [("语音/键盘", H.Phone.mode), ("在跑的任务", H.Phone.activeTurns), ("＋", H.Phone.plus)] {
    let hs = i.hitSize(c)
    check("⭐ \(n)：点击区 ≥ 44×44", hs.width >= 44 && hs.height >= 44, "\(hs)")
    check("\(n)：上下不越出输入行内边距（8）", i.top <= H.Phone.verticalPadding && i.bottom <= H.Phone.verticalPadding)
}
let emojiHit = H.Phone.emoji.hitSize(CGSize(width: H.Phone.emojiWidth, height: H.Phone.circle))
check("笑脸：点击区 ≥ 44×44", emojiHit.width >= 44 && emojiHit.height >= 44)
// [语音] [输入框 200] [在跑的任务] [笑脸] [＋]
let phoneRow = H.hitSpans(widths: [30, 200, 30, H.Phone.emojiWidth, 30], spacing: H.Phone.spacing,
                          insets: [H.Phone.mode, .zero, H.Phone.activeTurns, H.Phone.emoji, H.Phone.plus])
let tail = H.seams(Array(phoneRow[2...4]))
check("⭐ 在跑的任务 ↔ 笑脸 ↔ ＋：不重叠（原来 4pt 抢点）", tail.overlap <= 0, "\(tail)")
check("⭐ 在跑的任务 ↔ 笑脸 ↔ ＋：不留缝", tail.gap <= 0, "\(tail)")
check("语音键不越过输入框", H.seams(Array(phoneRow[0...1])).overlap <= 0)
check("在跑的任务不越过输入框", H.seams(Array(phoneRow[1...2])).overlap <= 0)
check("＋ 不越出输入行右内边距（10）", H.Phone.plus.right <= 10)
check("语音键不越出输入行左内边距（10）", H.Phone.mode.left <= 10)

// MARK: - ⑥ nonisolated

nonisolated func useFromNonisolated() -> Bool {
    H.minimum(.mouse) == 28 && H.outset(.zero, min: 44).top == 22
        && H.Reply.keyOutset(.touch, last: true).right > 0 && H.Phone.plus.left > 0
}
check("nonisolated 上下文可用（编译期断言）", useFromNonisolated())

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
