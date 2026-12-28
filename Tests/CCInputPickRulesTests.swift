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

// MARK: - ⑩ 蓝牙 HFP 多设备优先 AirPods（Chris 2026-12-28 13:45）

do {
    typealias BT = R.BluetoothHFP
    let dji = BT.Candidate(uid: "4C:43:F6:74:F5:73-tsco", name: "DJI Mic Mini 2-74F573")
    let ap = BT.Candidate(uid: "08:E6:4B:A7:15:A0-tsco", name: "Chris的AirPods 5")
    let sony = BT.Candidate(uid: "11:22:33:44:55:66-tsco", name: "WH-1000XM5")
    let apA2DP = "08:E6:4B:A7:15:A0-tacl"
    let sonyA2DP = "11:22:33:44:55:66-tacl"

    check("⑩ 识别大疆无喇叭麦", BT.isMicOnlyName(dji.name) && BT.isMicOnlyName("DJI Mic 2") && !BT.isMicOnlyName(ap.name))
    check("⑩ A2DP 与 HFP 同设备 MAC 前缀匹配", BT.sameBluetoothDevice(ap.uid, apA2DP) && !BT.sameBluetoothDevice(dji.uid, apA2DP))

    // 两个都连着蓝牙（大疆排在前面），进语音常开 ⇒ 选 AirPods
    let p1 = BT.pickPreferred(candidates: [dji, ap], currentInput: nil, currentOutputUID: apA2DP)
    check("⑩ 双连进语音常开（大疆排前）：选 AirPods", p1.chosen == ap && !p1.isMicOnlySolo)

    // 两个都连着蓝牙，当前输出已经被大疆抢走 ⇒ 仍选 AirPods
    let p2 = BT.pickPreferred(candidates: [dji, ap], currentInput: dji, currentOutputUID: dji.uid)
    check("⑩ 大疆已抢占输出：仍优先 AirPods", p2.chosen == ap && !p2.isMicOnlySolo)

    // 两副有喇叭耳机 + 大疆：优先当前出声的那副（Sony）
    let p3 = BT.pickPreferred(candidates: [dji, ap, sony], currentInput: nil, currentOutputUID: sonyA2DP)
    check("⑩ Sony 正在出声时优先 Sony 而非大疆", p3.chosen == sony)

    // 只有大疆、没有其他耳机 ⇒ 照常选大疆并标 isMicOnlySolo
    let p4 = BT.pickPreferred(candidates: [dji], currentInput: dji, currentOutputUID: dji.uid)
    check("⑩ 只有大疆：照常用且标 solo", p4.chosen == dji && p4.isMicOnlySolo)

    // 状态机：大疆中途连上并抢占 ⇒ 切回 AirPods
    var g = BT.Guard()
    let o1 = g.evaluate(now: 10, candidates: [ap, dji], currentInput: ap, preferredInputUID: nil, currentOutputUID: ap.uid, wantBluetoothInput: false)
    if case let .setPreferred(target, _) = o1.action {
        check("⑩ AirPods 在用且大疆加入：锁定首选入到 AirPods", target == ap && o1.notice == .none)
    } else {
        check("⑩ AirPods 在用且大疆加入：锁定首选入到 AirPods", false)
    }

    // 假定系统还是把当前输入抢到了大疆 ⇒ 立刻切回 AirPods
    let o2 = g.evaluate(now: 12, candidates: [ap, dji], currentInput: dji, preferredInputUID: nil, currentOutputUID: dji.uid, wantBluetoothInput: false)
    if case let .setPreferred(target, reason) = o2.action {
        check("⑩ 大疆抢占后切回 AirPods", target == ap && reason.contains("抢占"))
    } else {
        check("⑩ 大疆抢占后切回 AirPods", false)
    }

    // 去抖：0.5s 后又来一条路由抖动，不重复 setPreferredInput
    let o3 = g.evaluate(now: 12.5, candidates: [ap, dji], currentInput: dji, preferredInputUID: ap.uid, currentOutputUID: dji.uid, wantBluetoothInput: false)
    if case .keep = o3.action {
        check("⑩ 1.5s 去抖窗内不重复切换", true)
    } else {
        check("⑩ 1.5s 去抖窗内不重复切换", false)
    }

    // 切回上限：15s 内连续尝试 3 次后停手，防死循环
    _ = g.evaluate(now: 14.5, candidates: [ap, dji], currentInput: dji, preferredInputUID: ap.uid, currentOutputUID: dji.uid, wantBluetoothInput: false)
    _ = g.evaluate(now: 16.5, candidates: [ap, dji], currentInput: dji, preferredInputUID: ap.uid, currentOutputUID: dji.uid, wantBluetoothInput: false)
    let oCap = g.evaluate(now: 18.5, candidates: [ap, dji], currentInput: dji, preferredInputUID: ap.uid, currentOutputUID: dji.uid, wantBluetoothInput: false)
    if case let .keep(r) = oCap.action {
        check("⑩ 连续切回达 3 次上限后停手防抖动", r.contains("上限") || r.contains("3"))
    } else {
        check("⑩ 连续切回达 3 次上限后停手防抖动", false)
    }

    // 大疆关掉再打开一次 ⇒ 清除上限记忆，再次抢占时仍能切回 AirPods
    _ = g.evaluate(now: 20, candidates: [ap], currentInput: ap, preferredInputUID: ap.uid, currentOutputUID: ap.uid, wantBluetoothInput: false)
    let oRe = g.evaluate(now: 25, candidates: [ap, dji], currentInput: dji, preferredInputUID: ap.uid, currentOutputUID: dji.uid, wantBluetoothInput: false)
    if case let .setPreferred(target, _) = oRe.action {
        check("⑩ 大疆关掉重开后声音不跑（重新切回 AirPods）", target == ap)
    } else {
        check("⑩ 大疆关掉重开后声音不跑（重新切回 AirPods）", false)
    }

    // 只有大疆时：同一次连接只提示一次，断开重连才再提示；AirPods 连上后自动收起提示
    var gSolo = BT.Guard()
    let s1 = gSolo.evaluate(now: 100, candidates: [dji], currentInput: dji, preferredInputUID: nil, currentOutputUID: dji.uid, wantBluetoothInput: false)
    check("⑩ 只有大疆首次连接弹轻提示", s1.notice == .show(BT.soloMicOnlyNotice))
    let s2 = gSolo.evaluate(now: 105, candidates: [dji], currentInput: dji, preferredInputUID: nil, currentOutputUID: dji.uid, wantBluetoothInput: false)
    check("⑩ 只有大疆同一次连接不重复提示", s2.notice == .none)
    let s3 = gSolo.evaluate(now: 110, candidates: [dji, ap], currentInput: dji, preferredInputUID: nil, currentOutputUID: dji.uid, wantBluetoothInput: false)
    if case let .setPreferred(target, _) = s3.action {
        check("⑩ 之后连上 AirPods 自动切过去并收起提示", target == ap && s3.notice == .dismiss)
    } else {
        check("⑩ 之后连上 AirPods 自动切过去并收起提示", false)
    }
    // 断开再单独连回大疆 ⇒ 重新提示一次
    _ = gSolo.evaluate(now: 120, candidates: [], currentInput: nil, preferredInputUID: nil, currentOutputUID: nil, wantBluetoothInput: false)
    let s4 = gSolo.evaluate(now: 125, candidates: [dji], currentInput: dji, preferredInputUID: nil, currentOutputUID: dji.uid, wantBluetoothInput: false)
    check("⑩ 断开重连大疆后再次提示一次", s4.notice == .show(BT.soloMicOnlyNotice))
}

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
