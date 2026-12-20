// 按住说话气泡左边挂什么（`CCVoiceSendMark`，CCChatStore.swift）。Chris 12-21 00:07：发出去以后一直转圈，像没发出去。
//
// 跑法：
//   mkdir -p /tmp/swtest-vmark && cp VoiceAgent/CloseCrab/{CCChatHistory,CCReactionRules,CCChatStore}.swift /tmp/swtest-vmark/
//   cp Tests/CCVoiceSendMarkTests.swift /tmp/swtest-vmark/main.swift
//   docker run --rm -v /tmp/swtest-vmark:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor *.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond { passed += 1 } else { failed += 1; print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")") }
}

typealias M = CCVoiceSendMark
let allSends: [CCChatItem.Send] = [.none, .pending, .sent, .unconfirmed, .failed, .queued, .cancelled]

// ① 发出去了：等服务端核对 / 等转写（.pending / .unconfirmed）什么都不挂 —— 这就是原来转圈的那段
check("⭐ 发完、等转写（pending）不挂任何东西", M.mark(clipSent: true, resendingFor: nil, send: .pending) == .none)
check("⭐ 发完、未确认（unconfirmed）不挂任何东西", M.mark(clipSent: true, resendingFor: nil, send: .unconfirmed) == .none)
for s in allSends where s != .queued {
    check("发出去了、状态 \(s) ⇒ 什么都不挂", M.mark(clipSent: true, resendingFor: nil, send: s) == .none)
}
check("发出去了、在 bot 那边排队 ⇒ 排队小时钟", M.mark(clipSent: true, resendingFor: nil, send: .queued) == .queued)

// ② 没发出去（上传失败 / 判出没有送达）：重发键，跟仓库状态无关
for s in allSends {
    check("没发出去、状态 \(s) ⇒ 重发键", M.mark(clipSent: false, resendingFor: nil, send: s) == .retry)
}

// ③ 补发途中：头 1 秒什么都不挂（也不露重发键，防连点），满 1 秒才挂不动的小时钟
check("补发刚开始 ⇒ 不挂", M.mark(clipSent: false, resendingFor: 0, send: .failed) == .none)
check("补发 0.99 秒 ⇒ 不挂", M.mark(clipSent: false, resendingFor: 0.99, send: .failed) == .none)
check("补发 1 秒整 ⇒ 小时钟（边界闭）", M.mark(clipSent: false, resendingFor: 1, send: .failed) == .slow)
check("补发 5 秒 ⇒ 小时钟", M.mark(clipSent: false, resendingFor: 5, send: .failed) == .slow)
check("补发途中不露重发键", [0, 0.5, 1, 3].allSatisfy { M.mark(clipSent: false, resendingFor: $0, send: .none) != .retry })
check("补发中时钟倒退（负的秒数）⇒ 不挂", M.mark(clipSent: false, resendingFor: -3, send: .failed) == .none)
check("阈值就是 1 秒", M.slowAfter == 1)

// ④ 还要等多久亮小时钟
check("刚开始补发 ⇒ 再等 1 秒", M.slowDelay(elapsed: 0) == 1)
check("补发 0.4 秒 ⇒ 再等 0.6 秒", abs(M.slowDelay(elapsed: 0.4) - 0.6) < 1e-9)
check("补发 1 秒 ⇒ 现在就亮", M.slowDelay(elapsed: 1) == 0)
check("补发 9 秒 ⇒ 现在就亮（不出负数）", M.slowDelay(elapsed: 9) == 0)
check("时钟倒退 ⇒ 最多等 1 秒（不会等更久）", M.slowDelay(elapsed: -5) == 1)
check("slowDelay 为 0 ⇔ mark 给 .slow",
      [0, 0.3, 0.999, 1, 1.5, 10].allSatisfy { (M.slowDelay(elapsed: $0) == 0) == (M.mark(clipSent: false, resendingFor: $0, send: .none) == .slow) })

// ⑤ 整体不变量：没有任何一种组合给出「转圈」类的动态状态（Mark 里压根没有）；只有补发满 1 秒才会出时钟
var slowCount = 0
for sent in [true, false] { for s in allSends { for r: TimeInterval? in [nil, 0, 0.5, 1, 2] {
    if M.mark(clipSent: sent, resendingFor: r, send: s) == .slow { slowCount += 1
        check("出时钟的只有补发满 1 秒", (r ?? 0) >= 1)
    }
} } }
check("确实有组合会出时钟", slowCount > 0)

print("CCVoiceSendMark: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
