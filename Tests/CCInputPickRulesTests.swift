// 按住说话选哪个麦克风（`CCInputPickRules`）—— 2026-12-21 Chris：插了外接麦就优先用它，拔掉回手机麦。
//
// 跑法：
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCInputPickRules.swift /tmp/swtest/
//   cp Tests/CCInputPickRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCInputPickRules.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0
func check(_ label: String, _ cond: Bool) {
    if cond { passed += 1 } else { failed += 1; print("  ✗ \(label)") }
}

typealias R = CCInputPickRules
let outs: [R.Output?] = [.bluetooth, .speaker, .receiver, .headphones, .other, nil]
let kinds: [R.Kind?] = [.builtIn, .wiredHeadset, .external, .bluetooth, .other, nil]

// ⭐ 插着外接麦：任何输出、独占 / 共享、当前是什么都选外接麦（已经是就不动）
for o in outs { for c in kinds { for s in [true, false] {
    let w = R.want(output: o, current: c, available: [.builtIn, .bluetooth, .external], shared: s)
    check("外接麦优先 out=\(String(describing: o)) cur=\(String(describing: c)) shared=\(s)",
          c == .external ? w == nil : w == .external)
}}}
check("⭐ 共享模式插外接麦不再被拉回机身麦",
      R.want(output: .bluetooth, current: .external, available: [.builtIn, .external], shared: true) == nil)
check("⭐ 外放时插外接麦不再被拉回机身麦",
      R.want(output: .speaker, current: .external, available: [.builtIn, .external], shared: false) == nil)

// 拔掉以后回到原规则
check("拔掉、共享：回机身麦",
      R.want(output: .bluetooth, current: .bluetooth, available: [.builtIn, .bluetooth], shared: true) == .builtIn)
check("拔掉、外放：回机身麦",
      R.want(output: .speaker, current: .other, available: [.builtIn], shared: false) == .builtIn)
check("独占、蓝牙耳机：用耳机麦",
      R.want(output: .bluetooth, current: .builtIn, available: [.builtIn, .bluetooth], shared: false) == .bluetooth)
check("独占、有线耳机：用耳机麦",
      R.want(output: .headphones, current: .builtIn, available: [.builtIn, .wiredHeadset], shared: false) == .wiredHeadset)
check("已经对了不动",
      R.want(output: .speaker, current: .builtIn, available: [.builtIn], shared: false) == nil)
check("想要的不在列表里不动",
      R.want(output: .bluetooth, current: .builtIn, available: [.builtIn], shared: false) == nil)
check("输出不认识不动",
      R.want(output: .other, current: .builtIn, available: [.builtIn, .bluetooth], shared: false) == nil)

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
