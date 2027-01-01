// 回复语音「服务端统一维护播放状态，所有设备跟着它走」（`CCPlaySync`，Chris 2026-12-15 11:07 / 11:10）。
//
// 起因（11:07）：「原来播的是远程直播流……在 MacBook 上点个重播，手机上就能听见声音。这是常用场景：MacBook 上点重播，
// 手机一直连着耳机在听。」11:10：「应该在服务器端维护一个播放状态，任何一个设备的操作都去更改这个播放状态，
// 其他设备都跟服务器端的播放状态保持一致。」
//
// 要钉住的：
//   ① 解析：样本照服务端 `PlayState._snap` 的紧凑 JSON 抄；dur 为 null；缺 ver / st 不认
//   ② 版本号：只收更大的（两台同时操作，以服务端收到的先后为准）
//   ③ 位置：锚点＋时间戳往前推，停着不走，夹在总长
//   ④ 校时：往返最短的样本；推送样本只在没拉过时用；两台钟不一样、网络不一样，算出来的位置差 < 0.1 秒
//   ⑤ 对齐：Chris 的场景 —— Mac 点重播旧回复 → 状态换成这段 → 手机有文件就本地从服务端位置放、没文件（live）听流、
//      local 却没文件就去取；Mac 点暂停 → 手机停在同一位置；静音只同步不出声；偏差 0.3 秒内不拨；
//      服务端放完时本地剩一点让它放完；直播途中文件到了不自动切
//   ⑥ 操作：每颗键都只发改状态的 RPC（Mac 上点重播不在本地先放）
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCPlaySync.swift VoiceAgent/CloseCrab/CCPlaybackRules.swift /tmp/swtest/
//   cp Tests/CCPlaySyncTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCPlaySync.swift CCPlaybackRules.swift main.swift -o t && ./t'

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

typealias S = CCPlaySync

// 服务端 `PlayState._snap` 的样子（ensure_ascii=False, separators=(",",":")）
let sample = #"{"v":1,"ver":1765780000123,"now":1765780001000,"fid":"OLD","seq":7,"st":"playing","pos":0,"at":1765780000900,"dur":31.5,"mode":"local","hold":false,"q":["B"],"queued":1}"#

func state(_ fid: String = "OLD", st: S.Status = .playing, pos: Double = 0, at: Double = 1_000_000,
           dur: Double? = 30, mode: String = "local", ver: Int = 1, hold: Bool = false) -> S.State {
    S.State(ver: ver, now: at, fid: fid, seq: 1, st: st, pos: pos, at: at, dur: dur, mode: mode,
            hold: hold, queue: [], queued: 0)
}

// ① 解析
do {
    let s = S.parse(Data(sample.utf8))
    check("解析服务端样本", s != nil)
    check("字段", s?.fid == "OLD" && s?.st == .playing && s?.dur == 31.5 && s?.isLocal == true
        && s?.queue == ["B"] && s?.queued == 1 && s?.ver == 1_765_780_000_123, "\(String(describing: s))")
    let n = S.parse(Data(#"{"ver":2,"now":1,"fid":"A","st":"playing","pos":1,"at":1,"dur":null,"mode":"live"}"#.utf8))
    check("dur 为 null ＝ 总长未知", n != nil && n?.dur == nil)
    check("缺 ver 不认", S.parse(Data(#"{"st":"idle"}"#.utf8)) == nil)
    check("不认识的 st 不认", S.parse(Data(#"{"ver":1,"st":"rewinding"}"#.utf8)) == nil)
    check("不是 JSON 不认", S.parse(Data("x".utf8)) == nil)
}

// ② 版本号
do {
    let a = state(ver: 10), b = state(st: .paused, ver: 11)
    check("第一包收", S.accept(a, over: nil))
    check("更大的收", S.accept(b, over: a))
    check("旧的（晚到的）不收", !S.accept(a, over: b))
    check("同版本不重复收", !S.accept(b, over: b))
}

// ③ 位置
do {
    let s = state(pos: 2, at: 1_000_000)
    check("在放：pos ＋ 过去的时间", abs(S.position(s, serverNow: 1_002_500) - 4.5) < 1e-9)
    check("时间倒退不算负", abs(S.position(s, serverNow: 999_000) - 2) < 1e-9)
    check("夹在总长", S.position(s, serverNow: 9_000_000) == 30)
    let p = state(st: .paused, pos: 7)
    check("停着不走", S.position(p, serverNow: 5_000_000) == 7)
    check("总长未知不夹", S.position(state(dur: nil), serverNow: 1_100_000) == 100)
}

// ④ 校时
do {
    var c = S.Clock()
    check("没样本：当两边一样", c.offset == nil && c.serverNow(local: 123) == 123)
    c.addPush(server: 10_050, received: 10_000)           // 推送：少算一程
    check("只有推送样本时用它", c.offset == 50)
    c.add(sent: 20_000, server: 25_100, received: 20_200)  // 往返 200：偏移 5000
    c.add(sent: 30_000, server: 35_030, received: 30_060)  // 往返 60：偏移 5000
    c.add(sent: 40_000, server: 45_400, received: 40_600)  // 往返 600（慢）：偏移 5100
    check("取往返最短的样本", c.offset == 5000, "\(String(describing: c.offset))")
    c.add(sent: 2, server: 0, received: 1)
    check("收到早于发出的样本丢掉", c.samples.count == 4)
    for i in 0 ..< 20 { c.add(sent: Double(i) * 1000, server: Double(i) * 1000 + 7000, received: Double(i) * 1000 + 400) }
    check("只留最近 8 个", c.samples.count == S.clockSamples)

    // 两台设备：本机钟各差几秒，网络往返不同；服务端真实时间 T 时各自算的位置差 < 0.1 秒
    let truth = state(pos: 0, at: 5_000_000, dur: 60)
    func device(skew: Double, oneWay: Double) -> Double {
        var k = S.Clock()
        // 服务端时间 4_990_000 时拉一次：发出那一刻本机 = 服务端 − oneWay + skew
        let tServer = 4_990_000.0
        k.add(sent: tServer - oneWay + skew, server: tServer, received: tServer + oneWay + skew)
        let localAtT = 5_010_000 + skew        // 服务端 5_010_000 那一刻本机的钟
        return S.position(truth, serverNow: k.serverNow(local: localAtT))
    }
    let mac = device(skew: 3_217, oneWay: 15), phone = device(skew: -48_000, oneWay: 120)
    check("Mac 和手机算出的位置一致（钟差 51 秒、往返差 8 倍）", abs(mac - phone) < 0.1 && abs(mac - 10) < 0.1,
          "mac \(mac) phone \(phone)")
}

// ⑤ 对齐 —— Chris 的场景
let now = 1_000_000.0
do {
    // Mac 点重播旧回复 OLD：服务端状态换成 OLD 在放、local（每台都有文件）。手机此刻什么都没放。
    let s = state("OLD", pos: 0, at: now - 400)     // 包在路上走了 0.4 秒才处理到
    let acts = S.reconcile(s, local: S.Local(), hasFile: true, muted: false, serverNow: now)
    check("手机（有文件）：本地从服务端位置放 OLD（补上 0.4 秒）",
          acts == [.load("OLD", at: 0.4, paused: false)], "\(acts)")
    let withLead = S.reconcile(s, local: S.Local(), hasFile: true, muted: false, serverNow: now, lead: 0.2)
    var leadAt = -1.0
    if withLead.count == 1, case let .load("OLD", at, false) = withLead[0] { leadAt = at }
    check("蓝牙耳机输出延迟 0.2 秒：再往前放 0.2", abs(leadAt - 0.6) < 1e-9, "\(withLead)")

    // 手机没这段文件 → 服务端定的是 live（choose_mode），手机听直播流、本地什么都不做
    let live = state("OLD", mode: "live")
    check("手机（没文件、live）：本地不放，听服务端的流",
          S.reconcile(live, local: S.Local(), hasFile: false, muted: false, serverNow: now).isEmpty)
    check("live 时本地正放着别的段：停掉（不然两路一起响）",
          S.reconcile(live, local: S.Local(fid: "X", playing: true), hasFile: true, muted: false, serverNow: now)
            == [.stopLocal])
    check("服务端说 local、本机却没文件（被淘汰了）：去取",
          S.reconcile(s, local: S.Local(), hasFile: false, muted: false, serverNow: now) == [.fetch("OLD")])
    check("……本地还装着别的：先停再取",
          S.reconcile(s, local: S.Local(fid: "X", playing: true), hasFile: false, muted: false, serverNow: now)
            == [.stopLocal, .fetch("OLD")])

    // 手机正放着 OLD 到 3.0 秒。Mac 点暂停 → 状态 paused、pos 3.1 → 手机停在 3.1
    let paused = state("OLD", st: .paused, pos: 3.1, at: now - 50, ver: 2)
    check("Mac 点暂停 → 手机停在服务端那个位置",
          S.reconcile(paused, local: S.Local(fid: "OLD", playing: true, pos: 3.05), hasFile: true, muted: false,
                      serverNow: now) == [.pauseLocal(at: 3.1)])
    check("停着、位置对得上：不动",
          S.reconcile(paused, local: S.Local(fid: "OLD", playing: false, pos: 3.2), hasFile: true, muted: false,
                      serverNow: now).isEmpty)
    check("停着、有人点了 -10 秒（位置差 3 秒）：拨过去",
          S.reconcile(state("OLD", st: .paused, pos: 0), local: S.Local(fid: "OLD", playing: false, pos: 3.1),
                      hasFile: true, muted: false, serverNow: now) == [.seekLocal(0)])
    check("继续 → 手机从服务端位置接着放",
          S.reconcile(state("OLD", pos: 3.1, at: now - 100), local: S.Local(fid: "OLD", playing: false, pos: 3.1),
                      hasFile: true, muted: false, serverNow: now) == [.resumeLocal(at: 3.2)])
    check("刚进房间、状态是停着：装好先不出声",
          S.reconcile(paused, local: S.Local(), hasFile: true, muted: false, serverNow: now)
            == [.load("OLD", at: 3.1, paused: true)])

    // 偏差（2026-12-27：连续播放中不再按漂移硬拉，只有显式跳转才 seekLocal）
    let p = state("OLD", pos: 10, at: now)
    check("差 0.2 秒不拨", S.reconcile(p, local: S.Local(fid: "OLD", playing: true, pos: 10.2), hasFile: true,
                                      muted: false, serverNow: now).isEmpty)
    check("连续播放中差 0.5 秒（无显式跳转）：不拉回", S.reconcile(p, local: S.Local(fid: "OLD", playing: true, pos: 10.5),
                                              hasFile: true, muted: false, serverNow: now).isEmpty)
    check("显式跳转差 0.5 秒：拨过去", S.reconcile(p, local: S.Local(fid: "OLD", playing: true, pos: 10.5),
                                      hasFile: true, muted: false, serverNow: now, explicitSeek: true) == [.seekLocal(10)])

    // 静音
    check("静音的房间：只同步状态、不出声", S.reconcile(s, local: S.Local(), hasFile: true, muted: true, serverNow: now).isEmpty)
    check("静音时本地还放着：停", S.reconcile(s, local: S.Local(fid: "OLD", playing: true), hasFile: true, muted: true,
                                          serverNow: now) == [.stopLocal])

    // 放完
    let idle = state("OLD", st: .idle, pos: 30, ver: 3)
    check("服务端放完、本地这段还剩 0.4 秒：让它放完",
          S.reconcile(idle, local: S.Local(fid: "OLD", playing: true, pos: 29.6), hasFile: true, muted: false,
                      serverNow: now).isEmpty)
    check("服务端停了（停止 / 跳过）、本地放在中间：停",
          S.reconcile(state("OLD", st: .idle, pos: 12), local: S.Local(fid: "OLD", playing: true, pos: 12),
                      hasFile: true, muted: false, serverNow: now) == [.stopLocal])
    check("本地刚放完拆掉了、服务端钟还没翻页：别从结尾再装",
          S.reconcile(state("OLD", pos: 29.98, at: now), local: S.Local(), hasFile: true, muted: false, serverNow: now)
            .isEmpty)
    check("换段：本地装着上一段 → 装新段",
          S.reconcile(state("B", pos: 0, at: now), local: S.Local(fid: "OLD", playing: true, pos: 29.9),
                      hasFile: true, muted: false, serverNow: now) == [.load("B", at: 0, paused: false)])

    // 12-09 约定：直播途中文件到了不自动切
    check("直播段途中文件到了：接着听流，不切本地",
          S.reconcile(state("A", pos: 5, mode: "live"), local: S.Local(), hasFile: true, muted: false, serverNow: now)
            .isEmpty)
}

// ⑥ 操作 → 改服务端状态
do {
    let playing = state("A")
    check("Mac 在旧气泡 OLD 上点重播 → replay OLD（不在本地先放）",
          S.command(.replay, fid: "OLD", playing) == .replay("OLD"))
    check("在旧气泡上点「播放」→ 也是 replay", S.command(.resume, fid: "OLD", playing) == .replay("OLD"))
    check("当前段在放、点暂停 → pause 当前段", S.command(.pause, fid: "A", playing) == .pause("A"))
    check("在别的气泡上点暂停（按下那刻换段了）→ 停此刻在放的", S.command(.pause, fid: "Z", playing) == .pause("A"))
    check("两段之间点暂停 → 不点名（服务端记下一段先停住）", S.command(.pause, fid: nil, state("A", st: .idle)) == .pause(nil))
    let paused = state("A", st: .paused)
    check("停着点继续 → resume", S.command(.resume, fid: "A", paused) == .resume("A"))
    check("耳机一颗键：在放 → 暂停", S.command(.toggle, fid: nil, playing) == .pause("A"))
    check("耳机一颗键：停着 → 继续", S.command(.toggle, fid: nil, paused) == .resume("A"))
    check("耳机一颗键：放完了 → 重播", S.command(.toggle, fid: nil, state("A", st: .idle)) == .replay("A"))
    check("耳机一颗键：两段之间暂停着 → 取消先停住", S.command(.toggle, fid: nil, state("A", st: .idle, hold: true)) == .resume(nil))
    check("从没放过、一颗键：没事可做", S.command(.toggle, fid: nil, state("", st: .idle)) == nil)
    check("±10 秒 → 按秒挪", S.command(.seek(-10), fid: "A", playing) == .seek(-10))
    check("在没放的气泡上拖：不动", S.command(.seek(10), fid: "Z", playing) == nil)
    check("空闲时拖：不动", S.command(.seek(10), fid: nil, state("A", st: .idle)) == nil)
    check("跳过", S.command(.skip, fid: nil, playing) == .skip("A") && S.command(.skip, fid: "A", playing) == .skip("A"))
    check("停止", S.command(.stop, fid: nil, playing) == .stop)
    check("在放的段上点「播放」：不动", S.command(.resume, fid: "A", playing) == nil)
    check("刚放完的气泡上点「播放」、两段之间暂停着：放这段（不是只取消先停住）",
          S.command(.resume, fid: "A", state("A", st: .idle, hold: true)) == .replay("A"))

    let r = S.rpc(.seek(-10))
    check("seek 发秒数 sec", r.method == "seek" && (r.payload["sec"] as? Double) == -10)
    check("replay 带 fid", S.rpc(.replay("OLD")).method == "replay" && (S.rpc(.replay("OLD")).payload["fid"] as? String) == "OLD")
    check("不点名的 pause 不带 fid", S.rpc(.pause(nil)).payload.isEmpty)
}

// 端到端：Mac 点重播 → 服务端状态（这里手写服务端那一步）→ Mac 和手机各自对齐，都放 OLD 且位置一致
do {
    let mac = S.command(.replay, fid: "OLD", state("A"))
    check("Mac 发 replay", mac == .replay("OLD"))
    // 服务端收到后：STATE.start("OLD", local, dur 12) at 服务端 2_000_000，广播
    let st = state("OLD", pos: 0, at: 2_000_000, dur: 12, ver: 9)
    var macClock = S.Clock(), phoneClock = S.Clock()
    macClock.add(sent: 1_000_000 + 900, server: 1_000_000, received: 1_000_000 + 940)       // Mac 钟快 920ms
    phoneClock.add(sent: 1_000_000 - 30_100, server: 1_000_000, received: 1_000_000 - 29_900)  // 手机钟慢 30s
    // Mac 在服务端 2_000_050 收到，手机在 2_000_180 收到（4G 慢）
    let mAct = S.reconcile(st, local: S.Local(fid: "A", playing: true, pos: 4), hasFile: true, muted: false,
                           serverNow: macClock.serverNow(local: 2_000_050 + 920))
    let pAct = S.reconcile(st, local: S.Local(), hasFile: true, muted: false,
                           serverNow: phoneClock.serverNow(local: 2_000_180 - 30_000))
    var mAt = -1.0, pAt = -1.0
    if case let .load(f, at, false) = mAct.first, f == "OLD" { mAt = at }
    if case let .load(f, at, false) = pAct.first, f == "OLD" { pAt = at }
    check("Mac 装 OLD 从约 0.05 秒放", abs(mAt - 0.05) < 0.05, "\(mAct)")
    check("手机装 OLD 从约 0.18 秒放（补上它晚收到的那截）", abs(pAt - 0.18) < 0.05, "\(pAct)")
    // 两台各自起播后到服务端 2_003_000：Mac 放了 3-0.05、手机放了 3-0.18 → 都在 3 秒
    check("起播后两台位置一致", abs((mAt + (3 - 0.05)) - (pAt + (3 - 0.18))) < 0.1)
    // Mac 点暂停 → 服务端 paused pos 3.0 → 手机停在 3.0
    check("Mac 点暂停", S.command(.pause, fid: "OLD", st) == .pause("OLD"))
    let ps = state("OLD", st: .paused, pos: 3.0, at: 2_003_000, dur: 12, ver: 10)
    check("手机停在 3.0", S.reconcile(ps, local: S.Local(fid: "OLD", playing: true, pos: 3.02), hasFile: true,
                                     muted: false, serverNow: 2_003_100) == [.pauseLocal(at: 3.0)])
}

// 界面
do {
    let v = S.remoteView(state("A", st: .paused, pos: 5, dur: nil), serverNow: now + 9_000)
    check("远程视图：停着、总长未知如实 nil", v.active && v.paused && v.played == 5 && v.total == nil && v.fid == "A")
    let idle = S.remoteView(state("A", st: .idle, pos: 30), serverNow: now)
    check("放完：active 假、fid 保留（画重播）", !idle.active && idle.fid == "A")
    let inv = S.inventoryPayload(["b", "a"])
    check("清单带 sync", inv.contains("\"sync\":true") && inv.contains("\"fids\":[\"a\",\"b\"]"), inv)
}

// nonisolated 编译期断言：RoomDelegate 回调里要读 topic、解析
nonisolated func readFromNonisolated() -> Bool {
    S.parse(Data(sample.utf8)) != nil && S.topic == "cc.playback.state"
}
check("能从 nonisolated 上下文读（编译过就算过）", readFromNonisolated())

// ⑦ 本机有文件就放本机（2026-12-18，Chris：「小方块出现以后，播放 / 暂停 / 重播都应该优先播本地文件……
//    多端同步的控制也应该映射成对本地文件的播放 / 暂停」）
do {
    let now = 1_000_000.0
    let live = state("L", pos: 5, at: now, dur: 30, mode: "live")
    check("live 段、本机有文件、没接管：不放本地（文件到了不自动切）",
          S.reconcile(live, local: S.Local(), hasFile: true, muted: false, serverNow: now).isEmpty)
    check("live 段、本机有文件、接管了：从服务端位置放本地",
          S.reconcile(live, local: S.Local(), hasFile: true, muted: false, serverNow: now, takeover: true)
            == [.load("L", at: 5, paused: false)])
    check("live 段、接管了但本机没文件：听流，不去取（那是 local 段才取）",
          S.reconcile(live, local: S.Local(), hasFile: false, muted: false, serverNow: now, takeover: true).isEmpty)
    check("live 段、接管了、静音：不出声",
          S.reconcile(live, local: S.Local(), hasFile: true, muted: true, serverNow: now, takeover: true).isEmpty)
    check("容忍放宽：显式跳转差 1 秒、容忍 1.3 秒不拨",
          S.reconcile(live, local: S.Local(fid: "L", playing: true, pos: 6), hasFile: true, muted: false, serverNow: now,
                      takeover: true, tolerance: 1.3, explicitSeek: true).isEmpty)
    check("容忍默认 0.3：显式跳转差 1 秒拨回去",
          S.reconcile(live, local: S.Local(fid: "L", playing: true, pos: 6), hasFile: true, muted: false, serverNow: now,
                      takeover: true, explicitSeek: true) == [.seekLocal(5)])
    check("连续播放非显式跳转：差 1 秒也不拉回",
          S.reconcile(live, local: S.Local(fid: "L", playing: true, pos: 6), hasFile: true, muted: false, serverNow: now,
                      takeover: true).isEmpty)

    // 接管的账
    var t = S.Takeover()
    var a = state("L", pos: 0, at: now, dur: nil, mode: "live", ver: 1)
    a.seq = 4
    t.observe(prev: nil, new: a, hasFile: false, serverNow: now)
    check("开始放时没文件：不接管", !t.active(a))
    var b = a
    b.ver = 2
    b.dur = 30
    t.observe(prev: a, new: b, hasFile: true, serverNow: now + 3000)
    check("补总长（set_dur）那一版：文件到了也不接管", !t.active(b))
    var c = b
    c.ver = 3
    c.queue = ["N"]
    c.queued = 1
    t.observe(prev: b, new: c, hasFile: true, serverNow: now + 4000)
    check("队列变了那一版：不接管", !t.active(c))
    var d = c
    d.ver = 4
    d.st = .paused
    d.pos = 5
    d.at = now + 5000
    t.observe(prev: c, new: d, hasFile: true, serverNow: now + 5000)
    check("有人按了暂停（任何设备 / 飞书）＋ 本机有文件：接管", t.active(d))
    var e = d
    e.ver = 5
    e.fid = "N"
    e.seq = 5
    e.st = .playing
    e.pos = 0
    t.observe(prev: d, new: e, hasFile: false, serverNow: now + 6000)
    check("换段：作废", !t.active(e) && t.fid == nil)
    var f = e
    f.ver = 6
    f.pos = 12
    f.at = now + 7000
    t.observe(prev: e, new: f, hasFile: true, serverNow: now + 7000)
    check("±N 秒（位置跳了）＋ 本机有文件：接管", t.active(f))
    var t2 = S.Takeover()
    var g = state("G", pos: 0, at: now, dur: 20, mode: "live", ver: 9)
    g.seq = 8
    t2.observe(prev: f, new: g, hasFile: true, serverNow: now + 400)
    check("开始放时本机已有文件（锚在 0 秒，推送晚到 0.4 秒也算）：接管", t2.active(g))
    var t3 = S.Takeover()
    var h = g
    h.pos = 7
    t3.observe(prev: nil, new: h, hasFile: true, serverNow: now)
    check("连上时这段已经放到一半、没人按键：不接管（不自动切）", !t3.active(h))
    t3.claim("G")
    check("本机按键：接管", t3.active(h))
    t3.release()
    check("本地放不了：交还直播流", !t3.active(h))
    check("isJump：同段正常往前走不算", !S.isJump(from: state("X", pos: 1, at: now), to: state("X", pos: 2, at: now + 1000),
                                             serverNow: now + 1000))

    // 拧流
    let lp = state("L", pos: 5, at: now, dur: 30, mode: "live")
    check("拧流：live、接管、有文件", S.suppressLive(lp, takeover: true, hasFile: true, muted: false, serverNow: now))
    check("拧流：没接管不拧", !S.suppressLive(lp, takeover: false, hasFile: true, muted: false, serverNow: now))
    check("拧流：local 段服务端本来就不推，不拧",
          !S.suppressLive(state("L", mode: "local"), takeover: true, hasFile: true, muted: false, serverNow: now))
    check("拧流：空闲不拧", !S.suppressLive(state("L", st: .idle, mode: "live"), takeover: true, hasFile: true, muted: false,
                                     serverNow: now))
    check("拧流：按服务端的钟已经放完（＋0.3 秒）就还回来（「放完了」那包晚到也不压下一段）",
          !S.suppressLive(lp, takeover: true, hasFile: true, muted: false, serverNow: now + 25_400)
          && S.suppressLive(lp, takeover: true, hasFile: true, muted: false, serverNow: now + 25_200))

    // 本机先动 ＋ 落定
    let pl = state("L", pos: 5, at: now, dur: 30, mode: "live", ver: 10)
    let pp = S.predict(.pause("L"), pl, serverNow: now + 2000)
    check("predict 暂停：停在此刻位置", pp?.st == .paused && pp?.pos == 7 && pp?.at == now + 2000)
    check("predict 两段之间的暂停（不点名、空闲）：本机不先动", S.predict(.pause(nil), state("L", st: .idle), serverNow: now) == nil)
    check("predict 继续：从停的位置接着放", S.predict(.resume("L"), pp!, serverNow: now + 3000)?.st == .playing
          && S.predict(.resume("L"), pp!, serverNow: now + 3000)?.pos == 7)
    check("predict 重播当前段：0 秒、同一段", S.predict(.replay("L"), pl, serverNow: now)?.pos == 0
          && S.predict(.replay("L"), pl, serverNow: now)?.seq == pl.seq)
    let other = S.predict(.replay("O"), pl, serverNow: now)
    check("predict 重播别的段：换成它、总长未知、seq 待定", other?.fid == "O" && other?.dur == nil && other?.seq == -1
          && other?.st == .playing)
    check("predict ±10 秒：挪位置", S.predict(.seek(10), pl, serverNow: now)?.pos == 15)
    check("predict 拖过结尾：放完", S.predict(.seek(40), pl, serverNow: now)?.st == .idle)
    check("predict 跳过 / 停止：空闲", S.predict(.skip("L"), pl, serverNow: now)?.st == .idle
          && S.predict(.stop, pl, serverNow: now)?.st == .idle)
    check("target：点名的段 / 当前段", S.target(.replay("O"), pl) == "O" && S.target(.seek(1), pl) == "L"
          && S.target(.pause(nil), pl) == "L" && S.target(.stop, state("")) == nil)

    let pend = S.Pending(predicted: pp!, baseVer: 10, pressedAt: 5000)
    var srvPaused = pl
    srvPaused.ver = 11
    srvPaused.st = .paused
    srvPaused.pos = 7.4
    srvPaused.at = now + 2400
    check("落定：服务端停在晚 0.4 秒的位置（按键到收到 0.6 秒内）⇒ 是这一下，记早动 0.6 秒",
          S.settle(pend, by: srvPaused, localNow: 5600, serverNow: now + 2600) == .ours(skew: 0.6))
    var sameVer = srvPaused
    sameVer.ver = 10
    check("落定：版本号不比按键时新 ⇒ 不算", S.settle(pend, by: sameVer, localNow: 5600, serverNow: now + 2600) == .keep)
    var otherChange = pl
    otherChange.ver = 11
    otherChange.queued = 2
    check("落定：RPC 还在路上、服务端先来一包别的变化（队列）⇒ 接着按本机的走",
          S.settle(pend, by: otherChange, localNow: 5600, serverNow: now + 2600) == .keep)
    var done = pend
    done.rpcDone = true
    check("落定：RPC 回来了、服务端却是别的样子（别人同时按了继续）⇒ 以服务端为准",
          S.settle(done, by: otherChange, localNow: 5600, serverNow: now + 2600) == .superseded)
    var farOff = srvPaused
    farOff.pos = 20
    check("落定：同段同状态但位置差太远（不是这一下）⇒ 不算这一下",
          S.settle(pend, by: farOff, localNow: 5600, serverNow: now + 2600) == .keep)
    check("落定：早动的那一截最多算 3 秒",
          S.settle(S.Pending(predicted: pp!, baseVer: 10, pressedAt: 0), by: srvPaused, localNow: 9000,
                   serverNow: now + 2600) == .ours(skew: 3))
}

// ⑧ 两种暂停分开、搁置的段（2026-12-22，Chris 14:08–14:12）。字段照服务端 `PlayState._snap` 抄。
do {
    let raw = #"{"v":1,"ver":9,"now":1000,"fid":"D","seq":8,"st":"playing","pos":0,"at":1000,"dur":12.0,"mode":"live","hold":false,"q":[],"queued":0,"pause_by":"","shelved":{"A":23.4}}"#
    let d = S.parse(Data(raw.utf8))!
    check("解析 shelved / pause_by", d.shelved == ["A": 23.4] && d.pauseBy == "")
    let old = S.parse(Data(sample.utf8))!
    check("老服务端没有这两个键：空", old.shelved.isEmpty && old.pauseBy.isEmpty)

    check("搁置的气泡点播放 → 从原位置继续", S.command(.resume, fid: "A", d) == .resume("A"))
    check("搁置的气泡点重播 → 从头", S.command(.replay, fid: "A", d) == .replay("A"))
    check("别的旧气泡点播放 → 照旧从头", S.command(.resume, fid: "B", d) == .replay("B"))
    var idle = state("A", st: .idle)
    idle.shelved = ["A": 23.4]
    check("刚搁置、新回复还没到，一颗键 → 从原位置继续", S.command(.toggle, fid: nil, idle) == .resume("A"))
    check("同上，不点名的继续", S.command(.resume, fid: nil, idle) == .resume("A"))
    var doneD = d
    doneD.st = .idle
    check("新回复放完，一颗键 → 重播新回复，不回到搁置的段", S.command(.toggle, fid: nil, doneD) == .replay("D"))

    let q = S.predict(.resume("A"), d, serverNow: 5000)
    check("本机先动：换到 A、从 23.4 秒起、不再搁置", q?.fid == "A" && q?.st == .playing && q?.pos == 23.4
        && q?.shelved.isEmpty == true && q?.dur == nil)
    check("本机先动重播 A：从 0、不再搁置", S.predict(.replay("A"), d, serverNow: 5000)?.pos == 0
        && S.predict(.replay("A"), d, serverNow: 5000)?.shelved.isEmpty == true)
    var back = d
    back.fid = "A"; back.seq = 9; back.pos = 23.4; back.shelved = [:]
    check("从中间接着放也算这段开始（有文件的设备放本地）", S.isSegmentStart(from: d, to: back))
    check("不是搁置过来的、位置在中间：照旧不算开始", !S.isSegmentStart(from: old, to: back))

    let v = S.remoteView(d, serverNow: 1000)
    let b = S.bubble(v, fid: "A", latest: false)
    check("气泡：不是当前段、写停在哪", !b.current && !b.audible && b.shelvedAt == 23.4 && S.shelfLabel(23.4) == "停在 0:23")
    check("气泡：别的段没有", S.bubble(v, fid: "D", latest: true).shelvedAt == nil && S.bubble(v, fid: "B", latest: false).shelvedAt == nil)
    check("停在 12:05", S.shelfLabel(725.9) == "停在 12:05")

    var ptt = state("A", st: .paused)
    ptt.pauseBy = "ptt"
    check("按住说话停着时明确按暂停 → 发出去改成手动", S.command(.pause, fid: nil, ptt) == .pause("A"))
    ptt.pauseBy = "manual"
    check("已经手动停着再按暂停：不动", S.command(.pause, fid: nil, ptt) == nil)
    check("松手：看着像手动也照发，由服务端裁决", S.pttCommand(.resume, ptt) == .resume("A"))
    check("松手：看着像手动时本机不先动", !S.pttMayActEarly(.resume("A"), ptt))
    ptt.pauseBy = "ptt"
    check("松手：按住说话停的，本机先动", S.pttMayActEarly(.resume("A"), ptt))
    check("松手时已经放完 / 被停掉：不从头重播", S.pttCommand(.resume, state("A", st: .idle)) == nil)
    check("按下：跟按暂停一样", S.pttCommand(.pause, state("A")) == .pause("A"))
    let p1 = S.rpc(.pause("A"), ptt: true), p2 = S.rpc(.resume(nil), ptt: true)
    check("按住说话的暂停 / 继续带 reason=ptt", p1.payload["reason"] as? String == "ptt" && p1.payload["fid"] as? String == "A"
        && p2.payload["reason"] as? String == "ptt")
    check("手动的不带", S.rpc(.pause("A")).payload["reason"] == nil)
}

// ⑨ 方案 A：op 字段区分显式跳转与 reanchor、1.5s 尾音保护、弱网离线兜底（2026-12-27，Chris + Jarvis 对齐）
do {
    let now = 2_000_000.0
    let rawSeek = #"{"v":1,"ver":10,"now":2000000,"fid":"A","seq":1,"st":"playing","pos":15,"at":2000000,"dur":30,"mode":"local","hold":false,"q":[],"queued":0,"op":"seek"}"#
    let rawReanchor = #"{"v":1,"ver":11,"now":2001000,"fid":"A","seq":1,"st":"playing","pos":15.5,"at":2001000,"dur":30,"mode":"local","hold":false,"q":[],"queued":0,"op":"reanchor"}"#
    let sSeek = S.parse(Data(rawSeek.utf8))!
    let sReanchor = S.parse(Data(rawReanchor.utf8))!
    check("解析 op 字段", sSeek.op == "seek" && sReanchor.op == "reanchor" && sReanchor.isReanchor)
    check("老服务端无 op 字段：为空", S.parse(Data(sample.utf8))!.op.isEmpty)

    var sPrev = state("A", pos: 5, at: now, dur: 30, ver: 9)
    sPrev.op = "start"
    check("新服务端 op=seek：属于显式跳转", S.isExplicitPlayingSeek(from: sPrev, to: sSeek, serverNow: now))
    check("新服务端 op=reanchor：不算显式跳转（不拉回本地）", !S.isExplicitPlayingSeek(from: sSeek, to: sReanchor, serverNow: now + 1000))
    var sSameReplay = state("A", pos: 0, at: now + 2000, dur: 30, ver: 12)
    sSameReplay.op = "start"
    check("新服务端同段重播 op=start：属于显式跳转（拉回 0）", S.isExplicitPlayingSeek(from: sReanchor, to: sSameReplay, serverNow: now + 2000))
    var sQueue = state("A", pos: 6, at: now + 1000, dur: 30, ver: 13)
    sQueue.op = "queue"
    check("新服务端 op=queue：不算显式跳转", !S.isExplicitPlayingSeek(from: sPrev, to: sQueue, serverNow: now + 1000))
    check("reanchor 不算 isJump（不误触发 Takeover）", !S.isJump(from: sSeek, to: sReanchor, serverNow: now + 1000))

    // 老服务端兼容（无 op 字段）
    let oldA = state("A", pos: 10, at: now, dur: 30, ver: 1)
    let oldDrift = state("A", pos: 10.6, at: now + 1000, dur: 30, ver: 2)   // 服务端慢 0.4s reanchor
    let oldJump = state("A", pos: 20, at: now + 1000, dur: 30, ver: 3)      // +10s 显式跳转
    check("老服务端 0.4s reanchor 漂移：不算显式跳转", !S.isExplicitPlayingSeek(from: oldA, to: oldDrift, serverNow: now + 1000))
    check("老服务端 +10s 大跳：算显式跳转", S.isExplicitPlayingSeek(from: oldA, to: oldJump, serverNow: now + 1000))

    // 1.5s 尾音保护
    let idleEnd = state("A", st: .idle, pos: 30, dur: 30, ver: 20)
    check("服务端 idle、本地剩 1.2s（< 1.5s）：让本地自然播完",
          S.reconcile(idleEnd, local: S.Local(fid: "A", playing: true, pos: 28.8, dur: 30), hasFile: true, muted: false,
                      serverNow: now).isEmpty)
    check("服务端 idle、本地剩 5s（> 1.5s，显式跳过）：立刻停下",
          S.reconcile(idleEnd, local: S.Local(fid: "A", playing: true, pos: 25.0, dur: 30), hasFile: true, muted: false,
                      serverNow: now) == [.stopLocal])

    // 弱网/断网离线兜底：重连后旧快照不能打断，更新的 ver 才接管
    let pred = S.predict(.replay("A"), state("A", st: .idle, pos: 30, at: now, ver: 1000), serverNow: now)!
    let offlinePend = S.Pending(predicted: pred, baseVer: 1000, pressedAt: 5000, rpcDone: true,
                                pressedServerMs: 2_000_000, offlineFallback: true)
    let staleAfterReconnect = state("A", st: .idle, pos: 30, at: now - 5000, ver: 1_999_500)
    check("离线兜底：重连收到 ver ≤ pressedServerMs 的旧快照 → 保持本地播完",
          S.settle(offlinePend, by: staleAfterReconnect, localNow: 9000, serverNow: now + 4000) == .keep)
    var newerReanchor = state("A", st: .playing, pos: 5, at: now + 3000, ver: 2_003_000)
    newerReanchor.op = "reanchor"
    check("离线兜底：reanchor 不打断",
          S.settle(offlinePend, by: newerReanchor, localNow: 9000, serverNow: now + 4000) == .keep)
    var newerAction = state("B", st: .playing, pos: 0, at: now + 3000, ver: 2_003_000)
    newerAction.op = "start"
    check("离线兜底：重连收到 ver > pressedServerMs 的新操作 → 交还服务端",
          S.settle(offlinePend, by: newerAction, localNow: 9000, serverNow: now + 4000) == .superseded)
}

do {
    let skDef = S.rpc(.skip("f1"))
    check("skip 默认不带 scope", skDef.method == "skip" && skDef.payload["scope"] == nil && skDef.payload["fid"] as? String == "f1")
    let skSec = S.rpc(.skip("f1"), skipScope: "section")
    check("skip 带 scope=section", skSec.payload["scope"] as? String == "section")
    let skBad = S.rpc(.skip("f1"), skipScope: "bogus")
    check("skip 忽略非法 scope", skBad.payload["scope"] == nil)
    let rpQ = S.rpc(.replay("f1"), replayQueue: ["f1", " f2 ", "", "f3", "f2"])
    check("replay queue 去重/去空/去首项", (rpQ.payload["queue"] as? [String]) == ["f2", "f3"])
    let rpCap = S.sanitizeReplayQueue((1...25).map { "x\($0)" }, excluding: "head")
    check("replay queue 上限 16", rpCap.count == 16 && rpCap.first == "x1" && rpCap.last == "x16")
}

print("CCPlaySync: \(passed) 通过, \(failed) 失败")
if failed > 0 { exit(1) }
