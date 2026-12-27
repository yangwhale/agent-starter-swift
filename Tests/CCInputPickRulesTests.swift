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
let outs: [R.Output?] = [.bluetooth, .bluetoothHFP, .speaker, .receiver, .headphones, .other, nil]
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

check("蓝牙 HFP 输出、独占、没外接麦：同蓝牙一样用耳机麦",
      R.want(output: .bluetoothHFP, current: .builtIn, available: [.builtIn, .bluetooth], shared: false) == .bluetooth)

// MARK: - 会话选哪套（12-21 17:35：外接麦模式不带 HFP，耳机只走 A2DP 出声）
check("独占 + 外接麦 → 不带 HFP 的那套", R.session(exclusive: true, externalMic: true) == .residentExternalMic)
check("独占、没外接麦 → 原常驻（带 HFP）", R.session(exclusive: true, externalMic: false) == .resident)
check("共享 + 外接麦 → 共享那套（本来就不带 HFP）", R.session(exclusive: false, externalMic: true) == .transient)
check("共享、没外接麦 → 共享那套", R.session(exclusive: false, externalMic: false) == .transient)

// MARK: - Guard：别跟用户抢输出（12-21 17:32）
let airpods = R.Port(.bluetooth, "AirPods-A2DP")
let airpodsHFP = R.Port(.bluetoothHFP, "AirPods-HFP")
let otherBuds = R.Port(.bluetooth, "Sony-A2DP")
let wired = R.Port(.headphones, "Wired")
let speaker = R.Port(.speaker, "Speaker")
let withExt: [R.Kind] = [.builtIn, .bluetooth, .external]
let noExt: [R.Kind] = [.builtIn, .bluetooth]

func isSet(_ d: R.Decision) -> Bool { if case .set(.external) = d { return true }; return false }
func isRetract(_ d: R.Decision) -> Bool { if case .retract = d { return true }; return false }
func isKeep(_ d: R.Decision) -> Bool { if case .keep = d { return true }; return false }

// ① 蓝牙耳机（A2DP）+ 外接麦：推外接麦，推成后输出还在耳机 ⇒ 安静
do {
    var g = R.Guard()
    check("① A2DP 耳机 + 外接麦：推外接麦", isSet(g.decide(now: 0, output: airpods, current: .builtIn, available: withExt, shared: false)))
    check("① 推的路由还没落定：不再推", g.decide(now: 0.2, output: airpods, current: .builtIn, available: withExt, shared: false) == .keep(nil))
    check("① 推成、输出还在耳机：不动", g.decide(now: 0.4, output: airpods, current: .external, available: withExt, shared: false) == .keep(nil))
    check("① 推成后 pending 清掉", g.pending == nil && g.blocked == nil)
    // 推成之后用户自己把输出改到扬声器（窗口内也一样：输入已是外接麦，不撤回）
    check("① 推成后用户改到扬声器：不撤回不抢", g.decide(now: 1, output: speaker, current: .external, available: withExt, shared: false) == .keep(nil))
}
// ② 有线耳机 + 外接麦：同样推，输出不动就安静
do {
    var g = R.Guard()
    check("② 有线耳机 + 外接麦：推外接麦", isSet(g.decide(now: 0, output: wired, current: .wiredHeadset, available: [.builtIn, .wiredHeadset, .external], shared: false)))
    check("② 推成不动", g.decide(now: 0.3, output: wired, current: .external, available: [.builtIn, .wiredHeadset, .external], shared: false) == .keep(nil))
}
// ③ 扬声器 + 外接麦：推；输出变了也不撤回（没有耳机要护）
do {
    var g = R.Guard()
    check("③ 扬声器 + 外接麦：推外接麦", isSet(g.decide(now: 0, output: speaker, current: .builtIn, available: [.builtIn, .external], shared: false)))
    check("③ 扬声器起步、输出变了：不撤回", !isRetract(g.decide(now: 0.3, output: R.Port(.receiver, "Receiver"), current: .builtIn, available: [.builtIn, .external], shared: false)))
}
// ④ ⭐ 推外接麦后输出被从耳机拽走 ⇒ 撤回，且不再推（直到拔插或换耳机）
do {
    var g = R.Guard()
    _ = g.decide(now: 0, output: airpods, current: .builtIn, available: withExt, shared: false)
    check("④ 输出被拽到扬声器：撤回", isRetract(g.decide(now: 0.5, output: speaker, current: .external, available: withExt, shared: false)))
    check("④ 记住了这副耳机", g.blocked == airpods && g.pending == nil)
    check("④ 撤回途中还在扬声器：不再推", isKeep(g.decide(now: 0.7, output: speaker, current: .builtIn, available: withExt, shared: false))
          && !isSet(g.decide(now: 0.7, output: speaker, current: .builtIn, available: withExt, shared: false)))
    check("④ 输出回到同一副耳机：不再推（不来回跳）", !isSet(g.decide(now: 1, output: airpods, current: .builtIn, available: withExt, shared: false)))
    check("④ 很久以后还是同一副：照样不推", !isSet(g.decide(now: 999, output: airpods, current: .builtIn, available: withExt, shared: false)))
    // 用户在控制中心反复点回耳机 —— 十次路由变化，一次都不推
    var pushes = 0
    for i in 0..<10 {
        if isSet(g.decide(now: 1000 + Double(i), output: i % 2 == 0 ? airpods : speaker, current: .builtIn, available: withExt, shared: false)) { pushes += 1 }
    }
    check("④ 用户来回点十次：一次都不推", pushes == 0)
    var gh = g
    _ = gh.decide(now: 1500, output: R.Port(.bluetoothHFP, "Jabra-HFP"), current: .bluetooth, available: withExt, shared: false)
    check("④ 换成另一副 HFP 耳机也算换耳机（解除记忆，但 HFP 上照样不推）", gh.blocked == nil)
    check("④ 换了一副耳机：可以再试", isSet(g.decide(now: 2000, output: otherBuds, current: .builtIn, available: withExt, shared: false)))
    check("④ 新耳机也被拽走：再撤回、改记新耳机", isRetract(g.decide(now: 2000.5, output: speaker, current: .external, available: withExt, shared: false)) && g.blocked == otherBuds)
}
// ④b 有线耳机被拽走同样撤回
do {
    var g = R.Guard()
    _ = g.decide(now: 0, output: wired, current: .wiredHeadset, available: [.builtIn, .wiredHeadset, .external], shared: false)
    check("④b 有线耳机被拽走：撤回", isRetract(g.decide(now: 1, output: speaker, current: .external, available: [.builtIn, .wiredHeadset, .external], shared: false)))
}
// ⑤ 拔掉外接麦 ⇒ 记的全清；再插上从头来
do {
    var g = R.Guard()
    _ = g.decide(now: 0, output: airpods, current: .builtIn, available: withExt, shared: false)
    _ = g.decide(now: 0.5, output: speaker, current: .external, available: withExt, shared: false)
    check("⑤ 拔掉：回原规则（独占、蓝牙耳机 → 用耳机麦）", g.decide(now: 5, output: airpods, current: .builtIn, available: noExt, shared: false) == .set(.bluetooth))
    check("⑤ 拔掉后记的全清", g.blocked == nil && g.pending == nil)
    check("⑤ 拔掉、共享：回机身麦", g.decide(now: 5, output: airpods, current: .bluetooth, available: noExt, shared: true) == .set(.builtIn))
    check("⑤ 再插上：从头来，可以推", isSet(g.decide(now: 6, output: airpods, current: .builtIn, available: withExt, shared: false)))
}
// ⑥ 窗口外的输出变化是用户干的，不撤回
do {
    var g = R.Guard()
    _ = g.decide(now: 0, output: airpods, current: .builtIn, available: withExt, shared: false)
    check("⑥ 3 秒窗口外输出变了：不撤回", !isRetract(g.decide(now: R.dragWindow + 0.5, output: speaker, current: .builtIn, available: withExt, shared: false)))
    var g2 = R.Guard()
    _ = g2.decide(now: 10, output: airpods, current: .builtIn, available: withExt, shared: false)
    check("⑥ 时钟倒退：当过期，不撤回", !isRetract(g2.decide(now: 5, output: speaker, current: .builtIn, available: withExt, shared: false)))
    var g3 = R.Guard()
    _ = g3.decide(now: 0, output: airpods, current: .builtIn, available: withExt, shared: false)
    check("⑥ 窗口边上（2.9 秒）还算", isRetract(g3.decide(now: 2.9, output: speaker, current: .builtIn, available: withExt, shared: false)))
}
// ⑦ 输出在 HFP 成对链路上：不推（推了会拆链路）
do {
    var g = R.Guard()
    let d = g.decide(now: 0, output: airpodsHFP, current: .bluetooth, available: withExt, shared: false)
    check("⑦ HFP 输出 + 外接麦：不推", isKeep(d) && d != .keep(nil))
    check("⑦ 不推就不记 pending", g.pending == nil)
    check("⑦ 共享模式同理", !isSet(g.decide(now: 0, output: airpodsHFP, current: .bluetooth, available: withExt, shared: true)))
}
// ⑧ 已经是外接麦：不动；读不到输出也照推、但不记 pending（没东西可护）
do {
    var g = R.Guard()
    check("⑧ 已经是外接麦：不动", g.decide(now: 0, output: airpods, current: .external, available: withExt, shared: false) == .keep(nil))
    check("⑧ 读不到输出：推", isSet(g.decide(now: 0, output: nil, current: .builtIn, available: withExt, shared: false)))
    check("⑧ 读不到输出：不记 pending", g.pending == nil)
}
// ⑨ 没外接麦时 Guard 跟 want 完全一致（原有独占 / 共享规则不变）
do {
    var same = true
    let ports: [R.Port?] = [airpods, airpodsHFP, wired, speaker, R.Port(.receiver, "R"), R.Port(.other, "O"), nil]
    for o in ports { for c in kinds { for sh in [true, false] {
        for av in [[R.Kind.builtIn, .bluetooth], [.builtIn, .wiredHeadset], [.builtIn]] {
            var g = R.Guard()
            let d = g.decide(now: 0, output: o, current: c, available: av, shared: sh)
            let w = R.want(output: o?.kind, current: c, available: av, shared: sh)
            if d != (w.map(R.Decision.set) ?? .keep(nil)) { same = false }
        }
    }}}
    check("⑨ 没外接麦：Guard ≡ want", same)
}

// ⑩ 手机界面按住按钮说话（Chris 12-27 16:15）：一律用机身麦，仅插了外接麦（USB / 有线）时用外接麦；
//    独占 / 无手模式一 / HFP 下会话暂切不带 HFP（耳机留 A2DP），松开后恢复原 HFP 规则。
do {
    // screenPressPreferredInput 优先级：external > wiredHeadset > builtIn；绝不选 bluetooth
    check("⑩ 界面按钮 + 仅蓝牙+机身：选机身麦",
          R.screenPressPreferredInput(available: [.builtIn, .bluetooth]) == .builtIn)
    check("⑩ 界面按钮 + USB外接麦+蓝牙+机身：选外接麦",
          R.screenPressPreferredInput(available: [.builtIn, .bluetooth, .external]) == .external)
    check("⑩ 界面按钮 + 有线耳机麦+蓝牙+机身：选有线麦",
          R.screenPressPreferredInput(available: [.builtIn, .bluetooth, .wiredHeadset]) == .wiredHeadset)
    check("⑩ 界面按钮 + USB外接麦+有线+机身：USB外接麦优先",
          R.screenPressPreferredInput(available: [.builtIn, .wiredHeadset, .external]) == .external)
    check("⑩ 界面按钮 + 只有蓝牙：绝不选蓝牙",
          R.screenPressPreferredInput(available: [.bluetooth]) == nil)

    // 会话配置：preferLocalMic=true 时独占模式也暂切 residentExternalMic（去 HFP、保 A2DP）
    check("⑩ 独占+界面按钮 → residentExternalMic（去 HFP 保 A2DP）",
          R.session(exclusive: true, externalMic: false, preferLocalMic: true) == .residentExternalMic)
    check("⑩ 独占+松开(preferLocalMic=false) → 恢复 resident（回 HFP）",
          R.session(exclusive: true, externalMic: false, preferLocalMic: false) == .resident)
    check("⑩ 默认共享+界面按钮 → 保持 transient",
          R.session(exclusive: false, externalMic: false, preferLocalMic: true) == .transient)

    // Guard 在 preferLocalMic=true 时覆盖全部模式（含 HFP 输出），松开后恢复蓝牙耳机麦
    var g = R.Guard()
    check("⑩ HFP 下按界面按钮（无外接麦）：切机身麦",
          g.decide(now: 10, output: airpodsHFP, current: .bluetooth, available: [.builtIn, .bluetooth], shared: false, preferLocalMic: true) == .set(.builtIn))
    check("⑩ A2DP 下按界面按钮（已是机身麦）：不动",
          g.decide(now: 10.2, output: airpods, current: .builtIn, available: [.builtIn, .bluetooth], shared: false, preferLocalMic: true) == .keep(nil))
    check("⑩ HFP 下按界面按钮（插着 USB 外接麦）：切外接麦",
          g.decide(now: 10.3, output: airpodsHFP, current: .bluetooth, available: [.builtIn, .bluetooth, .external], shared: false, preferLocalMic: true) == .set(.external))
    check("⑩ HFP 下按界面按钮（插着有线麦）：切有线麦",
          g.decide(now: 10.4, output: airpodsHFP, current: .bluetooth, available: [.builtIn, .bluetooth, .wiredHeadset], shared: false, preferLocalMic: true) == .set(.wiredHeadset))
    check("⑩ 界面按钮松开（preferLocalMic=false，独占+蓝牙）：恢复选蓝牙麦",
          g.decide(now: 12.0, output: airpods, current: .builtIn, available: [.builtIn, .bluetooth], shared: false, preferLocalMic: false) == .set(.bluetooth))
}

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
