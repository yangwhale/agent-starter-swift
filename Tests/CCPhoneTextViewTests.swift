// 跑法：python3 tools/run-offline-tests.py CCPhoneTextViewTests
// deps: CCPhoneTextView.swift
import CoreGraphics
import Foundation

// 独立离线测试（和 CCPhoneTextView.swift 一起编）
// 覆盖：1–5 行自适应高度与超 5 行内滚判定、删字缩回、发送恢复单行、
// 宽度探测 0/极窄/NaN/∞ 免疫、队列按钮/键盘引起 bounds 变化时的 textContainer 宽同步、
// 输入法拼字与外接键盘换行判定。

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ msg: String, line: Int = #line) {
    if cond() {
        passed += 1
    } else {
        failed += 1
        print("FAIL [L\(line)]: \(msg)")
    }
}

// 1. 1–5 行随内容增长不滚，超 5 行封顶 5 行并开启框内滚动；删字缩回；清空恢复单行
do {
    let line: CGFloat = 20.3
    let r1 = CCPhoneInputLayout.clampHeight(measuredHeight: 0, lineHeight: line)
    check(r1.height == ceil(line) && !r1.needsScroll, "空文本应为单行且不滚动，实际 \(r1)")

    let r2 = CCPhoneInputLayout.clampHeight(measuredHeight: line * 2, lineHeight: line)
    check(r2.height == ceil(line * 2) && !r2.needsScroll, "2 行应长高到 2 行且不滚动，实际 \(r2)")

    let r3 = CCPhoneInputLayout.clampHeight(measuredHeight: line * 3, lineHeight: line)
    check(r3.height == ceil(line * 3) && !r3.needsScroll, "3 行应长高到 3 行且不滚动，实际 \(r3)")

    let r5 = CCPhoneInputLayout.clampHeight(measuredHeight: line * 5, lineHeight: line)
    check(r5.height == ceil(line * 5) && !r5.needsScroll, "5 行上限应刚好不滚动，实际 \(r5)")

    let r6 = CCPhoneInputLayout.clampHeight(measuredHeight: line * 6, lineHeight: line)
    check(r6.height == ceil(line * 5) && r6.needsScroll, "超过 5 行应封顶 5 行并开启框内滚动，实际 \(r6)")

    let r10 = CCPhoneInputLayout.clampHeight(measuredHeight: line * 10, lineHeight: line)
    check(r10.height == ceil(line * 5) && r10.needsScroll, "粘贴 10 行长文本应封顶 5 行并可滚动，实际 \(r10)")

    // 删字从 6 行缩回 2 行 → 关闭滚动并缩高
    let rShrink = CCPhoneInputLayout.clampHeight(measuredHeight: line * 2, lineHeight: line)
    check(rShrink.height == ceil(line * 2) && !rShrink.needsScroll, "删字后应缩回 2 行并关滚动，实际 \(rShrink)")

    // 发送后恢复单行
    let rReset = CCPhoneInputLayout.clampHeight(measuredHeight: line, lineHeight: line)
    check(rReset.height == ceil(line) && !rReset.needsScroll, "发送清空后应恢复单行，实际 \(rReset)")
}

// 2. SwiftUI HStack 探测宽度（0 / 负数 / NaN / ∞ / nil）绝不污染排版宽，优先用合法提议宽，否则回退真实 bounds 宽
do {
    check(CCPhoneInputLayout.effectiveWidth(proposed: 215, fallbackBoundsWidth: 180) == 215, "合法有限提议宽应直接使用")
    check(CCPhoneInputLayout.effectiveWidth(proposed: 0, fallbackBoundsWidth: 215) == 215, "提议宽 0 必须回退 bounds 宽")
    check(CCPhoneInputLayout.effectiveWidth(proposed: -10, fallbackBoundsWidth: 215) == 215, "负提议宽必须回退 bounds 宽")
    check(CCPhoneInputLayout.effectiveWidth(proposed: .infinity, fallbackBoundsWidth: 215) == 215, "∞ 提议宽必须回退 bounds 宽")
    check(CCPhoneInputLayout.effectiveWidth(proposed: .nan, fallbackBoundsWidth: 215) == 215, "NaN 提议宽必须回退 bounds 宽")
    check(CCPhoneInputLayout.effectiveWidth(proposed: nil, fallbackBoundsWidth: 215) == 215, "nil 提议宽必须回退 bounds 宽")
    check(CCPhoneInputLayout.effectiveWidth(proposed: 0, fallbackBoundsWidth: 0) == nil, "两者均无效时返回 nil 交给 fallbackWidth")
}

// 3. 容器宽同步：模拟初始 0 宽 / 单字宽（18pt）卡死、队列按钮出现/消失导致 bounds 宽度变化
do {
    // 初始 textContainer 退化为 0 或 18pt，而真实 bounds 为 205pt → 必须强制同步到 205pt
    check(CCPhoneInputLayout.syncedContainerWidth(boundsWidth: 205, horizontalInsets: 0, currentContainerWidth: 0) == 205,
          "容器宽为 0 时必须同步到真实 bounds 宽 205")
    check(CCPhoneInputLayout.syncedContainerWidth(boundsWidth: 205, horizontalInsets: 0, currentContainerWidth: 18) == 205,
          "容器宽卡在单字宽 18pt 时必须同步到真实 bounds 宽 205")
    // 宽度已对齐（偏差 <= 0.5pt）→ 无需重复失效布局
    check(CCPhoneInputLayout.syncedContainerWidth(boundsWidth: 205, horizontalInsets: 0, currentContainerWidth: 205.2) == nil,
          "容器宽已对齐时不应重复触发重排")
    // 右侧队列按钮出现/消失引起 bounds 宽 205 ↔ 243 变化 → 立即重算容器宽
    check(CCPhoneInputLayout.syncedContainerWidth(boundsWidth: 243, horizontalInsets: 0, currentContainerWidth: 205) == 243,
          "右侧按钮消失变宽后容器宽必须同步刷新")
    check(CCPhoneInputLayout.syncedContainerWidth(boundsWidth: 205, horizontalInsets: 0, currentContainerWidth: 243) == 205,
          "右侧按钮出现变窄后容器宽必须同步刷新")
    // bounds 尚未就绪（0pt）→ 绝不把有效容器宽覆写成 0
    check(CCPhoneInputLayout.syncedContainerWidth(boundsWidth: 0, horizontalInsets: 0, currentContainerWidth: 205) == nil,
          "bounds 为 0 时绝不能把已有有效容器宽刷成 0")
}

// 4. 回车与换行判定：输入法未上屏、粘贴多行文本、外接键盘 Shift/Option+回车都不误触发发送
do {
    check(CCPhoneInputLayout.shouldSubmitOnNewline(replacementText: "\n", hasMarkedText: false, isHardwareNewlineModifier: false) == true,
          "普通软键盘发送键 \\n 应触发发送")
    check(CCPhoneInputLayout.shouldSubmitOnNewline(replacementText: "\n", hasMarkedText: true, isHardwareNewlineModifier: false) == false,
          "中文输入法拼字中（markedTextRange != nil）回车应归输入法上屏，绝不发送")
    check(CCPhoneInputLayout.shouldSubmitOnNewline(replacementText: "\n", hasMarkedText: false, isHardwareNewlineModifier: true) == false,
          "外接键盘 Shift/Option+回车应插入换行，不触发发送")
    check(CCPhoneInputLayout.shouldSubmitOnNewline(replacementText: "第一行\n第二行", hasMarkedText: false, isHardwareNewlineModifier: false) == false,
          "粘贴含换行长文本应插入而非发送")
    check(CCPhoneInputLayout.shouldSubmitOnNewline(replacementText: "好", hasMarkedText: false, isHardwareNewlineModifier: false) == false,
          "普通字符输入不应发送")
}

print("CCPhoneTextViewTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
