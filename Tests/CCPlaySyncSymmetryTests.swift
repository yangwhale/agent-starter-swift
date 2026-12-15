// 两台设备 A、B 跟同一份服务端播放状态走：A 操作 → B 对齐，B 操作 → A 对齐（Chris 2026-12-15 13:27）。
//
// 起因（13:27）：「飞书控制手机可以。MacBook 那个 App 控制手机这个方向也 OK，但手机点了以后，MacBook 那边的 App 上
// 体现不出来。现在既然都做成了服务端统一状态、所有应用跟它同步，那就应该是对称的。」
//
// 查下来是两件事叠在一起（详见 `CCPlaySyncDriver` 类注释）：
//   ① 推送在每台设备上都收不到：委托方法的 `Room` 被一个嵌套的 `struct Room` 遮住，SDK 从不调它。Mac 靠聊天页每秒拉一次
//      状态才跟得上；手机锁屏 / 不在聊天页就没有轮询。 —— 这一层 Linux 上编不到，靠 `tools/check-room-delegates.py`；
//      这里钉住推送这条路本身（`isStatePacket` ＋ `Link.pushed`），iOS 配置**不轮询**，只能靠推送对齐。
//   ② 手机 13:23:44 拉状态撞上 jarvis 重启，被锁成「老服务端」，此后每一下都走老路只动本机、不发 RPC。
//      这里钉住：拉不到不等于老服务端；明确的老服务端 15 秒后重试；bot 重新进房间立刻重试并重新报到。
//
// 模拟：一个照 CloseCrab `playstate.PlayState` 写的小服务端（版本号、锚点＋时间戳、local / live、重启），
// 两台设备用的是 App 里真的那几块纯逻辑：`CCPlaySync.Link`（收推送 / 拉状态 / 要不要重试 / 报到）、`route`、`command`、
// `rpc`、`reconcile`（本地播放器）、`bubble`（气泡那一行）。按键的流程照 `CCLocalReplyPlayer.perform` → `CCPlaySyncDriver.perform`。
//
// 两种平台配置都跑：Mac（出声延迟 0、聊天页开着每秒拉一次）、iOS（蓝牙出声延迟 0.12 秒、不轮询 —— 只能靠推送），
// 两种出声方式都跑：local（每台都有文件、各自本地放）、live（有一台没文件，服务端推流，本地不放）。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCPlaySync.swift VoiceAgent/CloseCrab/CCPlaybackRules.swift /tmp/swtest/
//   cp Tests/CCPlaySyncSymmetryTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCPlaySync.swift CCPlaybackRules.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0

func check(_ label: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        let d = detail()
        print("  ✗ \(label)\(d.isEmpty ? "" : ": \(d)")")
    }
}

typealias S = CCPlaySync

/// 墙上的钟（服务端时间，毫秒）。各设备的本机时间 ＝ 它 ＋ 各自的偏差。
var wall: Double = 1_765_780_000_000

struct Platform {
    let name: String
    /// 蓝牙耳机等的出声延迟（秒）。
    let lead: Double
    /// 聊天页开着、每秒拉一次状态（Mac 常态）。iOS 锁屏 / 不在聊天页时没有。
    let polls: Bool
    /// 本机钟比服务端快多少（毫秒）。
    let skew: Double
}

let mac = Platform(name: "Mac", lead: 0, polls: true, skew: 51000)
let ios = Platform(name: "iOS", lead: 0.12, polls: false, skew: -3000)
let ipad = Platform(name: "iPad", lead: 0, polls: false, skew: 7000)

// MARK: - 服务端（照 closecrab/voice/playstate.py 的 PlayState ＋ choose_mode）

final class Server {
    var ver: Int
    var fid = ""
    var seq = 0
    var st = "idle"
    var pos = 0.0
    var at: Double
    var dur: Double?
    var mode = ""
    var hold = false
    var durations: [String: Double] = [:]
    /// 认服务端状态的 App（拉过状态 / 报到时带 sync）、各自报过有哪些文件。重启就没了。
    var sync: Set<String> = []
    var got: [String: Set<String>] = [:]
    /// 进程没起来 / 正在退出：拉状态回什么错。nil ＝ 正常。
    var failure: String?
    /// 老服务端：没有 `cc.playback.state`。
    var old = false
    var devices: [Device] = []
    /// (谁, 方法, 入参)
    var rpcs: [(String, String, [String: Any])] = []
    /// 广播先压着不发（模拟推送在路上）：`flush()` 才发出去。
    var deferPush = false
    var pending: [Data] = []

    func flush() {
        let ps = pending
        pending = []
        for data in ps { for d in devices { d.packet(topic: "cc.playback.state", sender: "jarvis-speaker", data) } }
    }

    init() {
        ver = Int(wall)
        at = wall
    }

    func position() -> Double {
        var p = pos
        if st == "playing" { p += max(0, wall - at) / 1000 }
        if let d = dur { p = min(p, d) }
        return max(0, p)
    }

    func snap() -> [String: Any] {
        ["v": 1, "ver": ver, "now": wall, "fid": fid, "seq": seq, "st": st, "pos": pos, "at": at,
         "dur": dur.map { $0 as Any } ?? NSNull(), "mode": mode, "hold": hold, "q": [String](), "queued": 0]
    }

    /// 状态变了：版本号涨、广播（`livekit_out.publish_play_state`：reliable 数据包，topic `cc.playback.state`，发的人是 `<房间>-speaker`）。
    func commit() {
        ver = max(ver + 1, Int(wall))
        let data = try! JSONSerialization.data(withJSONObject: snap())
        if deferPush { pending.append(data); return }
        for d in devices { d.packet(topic: "cc.playback.state", sender: "jarvis-speaker", data) }
    }

    func chooseMode(_ f: String) -> String {
        let apps = devices.map(\.name)
        guard !apps.isEmpty, apps.allSatisfy({ got[$0, default: []].contains(f) }) else { return "live" }
        return apps.count == 1 || apps.allSatisfy({ sync.contains($0) }) ? "local" : "live"
    }

    /// RPC `cc.playback.<method>`：**不看是谁发的**（`who` 只进记录）。
    @discardableResult
    func rpc(_ method: String, _ p: [String: Any], who: String) -> Bool {
        rpcs.append((who, method, p))
        switch method {
        case "replay":
            guard let f = p["fid"] as? String, let d = durations[f] else { return false }
            fid = f; seq += 1; st = "playing"; pos = 0; at = wall; dur = d; mode = chooseMode(f); hold = false
            commit()
            return true
        case "pause":
            if st == "playing" { pos = position(); at = wall; st = "paused"; commit() }
            else if st == "idle", !hold { hold = true; commit() }
            return true
        case "resume":
            if st == "paused" { at = wall; st = "playing"; commit() }
            else if st == "idle", hold { hold = false; commit() }
            return true
        case "seek":
            guard st != "idle", let sec = p["sec"] as? Double else { return false }
            let np = max(0, position() + sec)
            if let d = dur, np >= d { pos = d; at = wall; st = "idle" } else { pos = np; at = wall }
            commit()
            return true
        case "skip", "stop":
            guard st != "idle" else { return false }
            pos = position(); at = wall; st = "idle"
            commit()
            return true
        default:
            return false
        }
    }

    /// RPC `cc.playback.state`。返回 (回包, 报错)。
    func pullState(who: String) -> ([String: Any]?, String?) {
        if old { return (nil, "RpcError 1400: Method not supported at destination") }
        if let f = failure { return (nil, f) }
        sync.insert(who)
        return (["ok": true, "state": snap(), "now": wall], nil)
    }

    /// `cc.reply.got {fids, sync}`：报到。
    func announce(who: String, fids: Set<String>) {
        got[who, default: []].formUnion(fids)
        sync.insert(who)
    }

    /// 按服务端的钟放完一段。
    func tick() {
        if st == "playing", let d = dur, position() >= d { pos = d; at = wall; st = "idle"; commit() }
    }

    /// bot 重启：新进程（版本号从启动时刻起，比之前的都大）、谁认状态 / 谁有文件的账全没了；
    /// `<房间>-speaker` 重新进房间（App 不重连，identity 不变）。
    func restart(rejoin: Bool = true) {
        ver = max(ver + 1, Int(wall))
        fid = ""; st = "idle"; pos = 0; at = wall; dur = nil; mode = ""; hold = false
        sync = []; got = [:]
        failure = nil
        if rejoin { for d in devices { d.speakerJoined() } }
    }
}

// MARK: - 设备（App 里真的纯逻辑 ＋ 一个本地播放器的小模型）

final class Device {
    let name: String
    let plat: Platform
    unowned let server: Server
    var link = S.Link()
    var files: Set<String> = []
    var muted = false
    /// 委托接上没有（推送收不收得到）。
    var pushes = true
    /// 本地播放器：装着哪段、在不在出声、位置。
    var lfid: String?
    var lplaying = false
    var lpos = 0.0
    /// 走过老路（只动本机、不发 RPC）的按键。
    var legacyPresses: [String] = []

    init(_ name: String, _ plat: Platform, _ server: Server) {
        self.name = name
        self.plat = plat
        self.server = server
    }

    var localNow: Double { wall + plat.skew }
    var serverNow: Double { link.clock.serverNow(local: localNow) }

    // 收（`CCPlaySyncDriver.Delegate` → `ingestPush`）
    func packet(topic: String, sender: String?, _ data: Data) {
        guard pushes, S.isStatePacket(topic: topic, sender: sender, room: "jarvis") else { return }
        _ = link.pushed(data, receivedAt: localNow)
        if link.announcedFor != name { pull() }
        reconcile()
    }

    func speakerJoined() {
        link.speakerJoined()
        pull()
    }

    // 拉（`CCPlaySyncDriver.pull`）
    @discardableResult
    func pull() -> Bool {
        guard link.shouldPull(now: localNow) else { return false }
        let t0 = localNow
        let (json, err) = server.pullState(who: name)
        guard let json else {
            link.pullFailed(error: err, reachable: true, now: localNow)
            return false
        }
        guard link.pulled(json, sent: t0, received: localNow) != .garbage else { return false }
        if link.claimAnnounce(me: name) { server.announce(who: name, fids: files) }
        reconcile()
        return true
    }

    // 按键（`CCLocalReplyPlayer.perform` → `CCPlaySyncDriver.perform`）
    func press(_ intent: CCPlaybackRules.Intent, _ fid: String? = nil) {
        var synced = link.synced
        if !synced { synced = pull() }
        guard S.route(synced: synced, legacy: link.route(now: localNow) == .legacy) == .state else {
            legacyPresses.append("\(intent)")
            return
        }
        let s = link.commandState(fallback: remoteViewFromProgress())
        guard let cmd = S.command(intent, fid: fid, s) else { return }
        let (m, p) = S.rpc(cmd)
        let before = link.state?.ver
        server.rpc(m, p, who: name)
        if link.state?.ver == before { pull() }      // 推送没到：拉一次
    }

    /// 老服务端的 `progress`（没拉到过状态时 `CCPlaybackRemote` 那几个字段的来源）。
    func remoteViewFromProgress() -> S.RemoteView {
        S.RemoteView(active: server.st != "idle", paused: server.st == "paused", fid: server.fid,
                     played: server.position(), total: server.dur, queued: 0)
    }

    // 对齐（`CCPlaySyncDriver.reconcile`）
    func reconcile() {
        guard let s = link.state else { return }
        let l = S.Local(fid: lfid, playing: lplaying, pos: lpos)
        let acts = S.reconcile(s, local: l, hasFile: files.contains(s.fid), muted: muted,
                               serverNow: serverNow, lead: plat.lead)
        for a in acts {
            switch a {
            case .stopLocal: lfid = nil; lplaying = false; lpos = 0
            case let .load(f, at, paused): lfid = f; lpos = at; lplaying = !paused
            case let .pauseLocal(at): lplaying = false; lpos = at
            case let .resumeLocal(at): lpos = at; lplaying = true
            case let .seekLocal(t): lpos = t
            case let .fetch(f): files.insert(f); reconcile()
            }
        }
    }

    /// 本地播放器往前走 `dt` 秒（放到头 ＝ 拆掉）。
    func advance(_ dt: Double) {
        guard lplaying, let f = lfid else { return }
        lpos += dt
        if let d = server.durations[f], lpos >= d { lfid = nil; lplaying = false; lpos = 0 }
    }

    /// 气泡那一行（`ChatView.CCReplyControls`，跟状态走时）。
    func bubble(_ fid: String) -> S.Bubble {
        guard let s = link.state else { return S.Bubble(current: false, audible: false, canSeek: false, played: 0, total: nil) }
        return S.bubble(S.remoteView(s, serverNow: serverNow), fid: fid, latest: false)
    }
}

/// 过 `secs` 秒：服务端按钟放完、本地播放器往前走、每台每秒对齐一次（`startTicker`），轮询的那台每秒拉一次。
func pass(_ secs: Double, _ srv: Server) {
    var left = secs
    while left > 1e-9 {
        let dt = min(0.25, left)
        wall += dt * 1000
        left -= dt
        for d in srv.devices { d.advance(dt) }
        srv.tick()
        if Int(wall) % 1000 < 250 {
            for d in srv.devices {
                if d.plat.polls { d.pull() }
                d.reconcile()
            }
        }
    }
}

/// 两台都对齐到服务端：同一版状态、气泡画得一样、本地播放器（local 时）放同一段同一位置。
func expectAligned(_ label: String, _ srv: Server, _ fid: String) {
    let ds = srv.devices
    for d in ds {
        check("\(label)：\(d.name)(\(d.plat.name)) 收到这一版 v\(srv.ver)", d.link.state?.ver == srv.ver,
              "手里 v\(d.link.state.map { "\($0.ver)" } ?? "nil")")
    }
    let b0 = ds[0].bubble(fid)
    for d in ds.dropFirst() {
        let b1 = d.bubble(fid)
        check("\(label)：\(d.name) 气泡跟 \(ds[0].name) 一样（图标 / 能不能拖 / 总长）",
              b0.current == b1.current && b0.audible == b1.audible && b0.canSeek == b1.canSeek && b0.total == b1.total,
              "\(b0) vs \(b1)")
        check("\(label)：\(d.name) 进度差 < 0.3 秒", abs(b0.played - b1.played) < 0.3, "\(b0.played) vs \(b1.played)")
    }
    let want = srv.position()
    // 空闲时气泡不画进度（只剩「播放」）；在放 / 停着时进度就是服务端位置。
    let shown = (srv.st != "idle" && srv.fid == fid) ? want : 0
    check("\(label)：气泡进度＝服务端位置", abs(b0.played - shown) < 0.3, "\(b0.played) vs \(shown)")
    check("\(label)：气泡图标＝服务端在不在放", b0.audible == (srv.st == "playing" && srv.fid == fid),
          "audible=\(b0.audible) st=\(srv.st)")
    for d in ds {
        if srv.mode == "local", srv.st != "idle", !d.muted {
            check("\(label)：\(d.name) 本地装着 \(srv.fid)", d.lfid == srv.fid, "装着 \(d.lfid ?? "-")")
            check("\(label)：\(d.name) 本地在不在放＝服务端", d.lplaying == (srv.st == "playing"),
                  "本地 \(d.lplaying) 服务端 \(srv.st)")
            check("\(label)：\(d.name) 本地位置对得上（含出声延迟）", abs(d.lpos - (want + d.plat.lead)) < 0.35,
                  "本地 \(d.lpos) 目标 \(want + d.plat.lead)")
        } else if srv.mode == "live" {
            check("\(label)：\(d.name) live 不放本地", d.lfid == nil || !d.lplaying, "装着 \(d.lfid ?? "-") 在放 \(d.lplaying)")
        }
    }
}

/// 这一下是 `who` 发出去的 RPC（不是只动了本机）。
func expectSent(_ label: String, _ srv: Server, _ who: Device, from n: Int, _ method: String) {
    let mine = srv.rpcs[n...].filter { $0.0 == who.name }
    check("\(label)：\(who.name) 发了 cc.playback.\(method)", mine.contains { $0.1 == method },
          "发了 \(mine.map(\.1))")
    check("\(label)：\(who.name) 没走老路", who.legacyPresses.isEmpty, "\(who.legacyPresses)")
}

func rig(_ pa: Platform, _ pb: Platform, live: Bool) -> (Server, Device, Device) {
    let srv = Server()
    srv.durations = ["R0": 20, "R1": 30]
    let a = Device("A", pa, srv), b = Device("B", pb, srv)
    a.files = ["R0", "R1"]
    b.files = live ? ["R0"] : ["R0", "R1"]     // live：B 没有 R1 ⇒ 服务端推流
    srv.devices = [a, b]
    a.pull(); b.pull()                          // 连上：拉一次、报到
    return (srv, a, b)
}

// MARK: - ① 双向：A 操作 → B 对齐，B 操作 → A 对齐

for (pa, pb) in [(mac, ios), (ios, mac), (mac, mac), (ios, ios)] {
    for live in [false, true] {
        let tag = "[A=\(pa.name) B=\(pb.name) \(live ? "live" : "local")]"
        let (srv, a, b) = rig(pa, pb, live: live)
        var n = 0

        // 两个方向各走一遍同一串操作：先 A 操作 B 看，再 B 操作 A 看。
        for (actor, watcher) in [(a, b), (b, a)] {
            let dir = "\(tag) \(actor.name)→\(watcher.name)"
            n = srv.rpcs.count
            actor.press(.replay, "R1")
            expectSent("\(dir) 重播", srv, actor, from: n, "replay")
            check("\(dir) 重播：出声方式", srv.mode == (live ? "live" : "local"), srv.mode)
            pass(2.0, srv)
            expectAligned("\(dir) 重播后 2 秒", srv, "R1")

            n = srv.rpcs.count
            actor.press(.pause, "R1")
            expectSent("\(dir) 暂停", srv, actor, from: n, "pause")
            expectAligned("\(dir) 暂停", srv, "R1")
            pass(3.0, srv)
            expectAligned("\(dir) 停着 3 秒（钟不走）", srv, "R1")

            n = srv.rpcs.count
            actor.press(.seek(10), "R1")
            expectSent("\(dir) 前进 10 秒", srv, actor, from: n, "seek")
            expectAligned("\(dir) 停着前进 10 秒", srv, "R1")

            n = srv.rpcs.count
            actor.press(.resume, "R1")
            expectSent("\(dir) 继续", srv, actor, from: n, "resume")
            pass(1.5, srv)
            expectAligned("\(dir) 继续后 1.5 秒", srv, "R1")

            n = srv.rpcs.count
            actor.press(.seek(-10), "R1")
            expectSent("\(dir) 后退 10 秒", srv, actor, from: n, "seek")
            pass(0.5, srv)
            expectAligned("\(dir) 在放后退 10 秒", srv, "R1")

            n = srv.rpcs.count
            actor.press(.toggle)                     // 耳机 / 锁屏 / 手表：一颗键不点名
            expectSent("\(dir) 一颗键（在放 ＝ 停）", srv, actor, from: n, "pause")
            expectAligned("\(dir) 一颗键停住", srv, "R1")

            n = srv.rpcs.count
            actor.press(.replay, "R0")               // 重播一条旧回复：状态换成它
            expectSent("\(dir) 重播旧段", srv, actor, from: n, "replay")
            pass(1.0, srv)
            expectAligned("\(dir) 重播旧段", srv, "R0")
            check("\(dir) 旧段两台都有文件 ⇒ local", srv.mode == "local", srv.mode)

            n = srv.rpcs.count
            actor.press(.skip)
            expectSent("\(dir) 跳过本段", srv, actor, from: n, "skip")
            pass(0.5, srv)
            expectAligned("\(dir) 跳过以后空闲", srv, "R0")
            check("\(dir) 跳过以后两台本地都不放", !a.lplaying && !b.lplaying)

            // 放完：服务端按钟收尾，两台一起回到空闲
            actor.press(.replay, "R0")
            pass(21, srv)
            expectAligned("\(dir) 放完自然结束", srv, "R0")
            check("\(dir) 放完是空闲", srv.st == "idle", srv.st)
        }
        check("\(tag) 全程没有一下走老路", a.legacyPresses.isEmpty && b.legacyPresses.isEmpty,
              "\(a.legacyPresses) \(b.legacyPresses)")
    }
}

// MARK: - ② 不同设备发同一条：服务端状态一样（对称性落在服务端「不看是谁」）

do {
    func run(_ who: (Device, Device) -> Device) -> [String] {
        wall = 1_765_790_000_000
        let (srv, a, b) = rig(mac, ios, live: false)
        var trail: [String] = []
        for intent in [CCPlaybackRules.Intent.replay, .pause, .seek(10), .resume, .seek(-5), .skip] {
            who(a, b).press(intent, intent == .replay ? "R1" : nil)
            pass(1, srv)
            trail.append("\(srv.fid) \(srv.st) \(String(format: "%.2f", srv.position())) \(srv.mode)")
        }
        return trail
    }
    let byA = run { a, _ in a }, byB = run { _, b in b }
    check("同一串操作 Mac 按 和 iOS 按，服务端状态逐步一样", byA == byB, "\(byA) vs \(byB)")
}

// MARK: - ③ 只靠推送：iOS 不轮询，推送这条路一断就跟不上（`isStatePacket` ＋ `Link.pushed`）

do {
    let (srv, a, b) = rig(mac, ios, live: false)
    a.press(.replay, "R1")
    check("iOS 不轮询，单靠推送也拿到这一版", b.link.state?.ver == srv.ver)
    let v = srv.ver
    // 别的参与者（另一台 App）发了个同 topic 的包：不认
    var fake = srv.snap()
    fake["ver"] = v + 100
    fake["st"] = "idle"
    b.packet(topic: "cc.playback.state", sender: "voice_assistant_user_x", try! JSONSerialization.data(withJSONObject: fake))
    check("不是 <房间>-speaker 发的不认", b.link.state?.ver == v)
    b.packet(topic: "cc.reply.turn", sender: "jarvis-speaker", try! JSONSerialization.data(withJSONObject: fake))
    check("别的 topic 不认", b.link.state?.ver == v)
    // 晚到的旧包：不回退
    a.press(.pause, "R1")
    let v2 = srv.ver
    var old = srv.snap()
    old["ver"] = v
    old["st"] = "playing"
    b.packet(topic: "cc.playback.state", sender: "jarvis-speaker", try! JSONSerialization.data(withJSONObject: old))
    check("晚到的旧版本不回退", b.link.state?.ver == v2 && b.link.state?.st == .paused)
}

// MARK: - ④ 13:23 那次：手机拉状态撞上 bot 重启

do {
    // 4a. 拉状态超时（bot 正在重启）：不算老服务端，按键照样发 RPC（按最近的远程进度换算），不走老路
    let (srv, a, b) = rig(mac, ios, live: false)
    a.press(.replay, "R1")
    pass(1, srv)
    let phone = Device("P", ios, srv)
    phone.files = ["R0", "R1"]
    srv.devices.append(phone)
    srv.failure = "RPC timeout"
    for _ in 0 ..< 5 { phone.pull() }
    check("连着 5 次拉不到（超时）也不算老服务端", phone.link.route(now: phone.localNow) == .state)
    let n = srv.rpcs.count
    phone.press(.pause, "R1")
    check("拉不到状态时按暂停：照样发 RPC", srv.rpcs[n...].contains { $0.0 == "P" && $0.1 == "pause" })
    check("拉不到状态时按暂停：没走老路", phone.legacyPresses.isEmpty, "\(phone.legacyPresses)")
    check("Mac 跟上了手机的暂停", a.link.state?.st == .paused && a.link.state?.ver == srv.ver)
    _ = b
}

do {
    // 4b. 正在退出的进程回了「没这个方法」：记成老服务端，但 bot 重新进房间立刻作废、重拉、重新报到
    wall = 1_765_800_000_000
    let (srv, mac1, _) = rig(mac, ios, live: false)
    srv.devices.removeLast()
    let phone = Device("P", ios, srv)
    phone.files = ["R0", "R1"]
    srv.devices.append(phone)
    srv.old = true
    phone.pull()
    check("明确说没这个方法：此刻按老服务端", phone.link.route(now: phone.localNow) == .legacy)
    srv.old = false
    pass(2, srv)
    srv.restart()                                 // 新进程起来，jarvis-speaker 重新进房间
    check("bot 重新进房间：手机马上重拉，进了「跟状态走」", phone.link.synced)
    check("bot 重新进房间：手机重新报到（服务端知道它有哪些文件）", srv.got["P", default: []].contains("R1"))
    check("bot 重新进房间：Mac 也重新报到（App 没重连、identity 没变）", srv.got["A", default: []].contains("R1"))
    let n = srv.rpcs.count
    phone.press(.replay, "R1")
    check("重启后手机按重播：发 RPC", srv.rpcs[n...].contains { $0.0 == "P" && $0.1 == "replay" })
    check("重启后两台都报过到 ⇒ local（各自本地放）", srv.mode == "local", srv.mode)
    pass(2, srv)
    phone.press(.pause, "R1")
    expectAligned("重启后手机暂停 → Mac 对齐", srv, "R1")
    check("全程没走老路", phone.legacyPresses.isEmpty && mac1.legacyPresses.isEmpty, "\(phone.legacyPresses)")
}

do {
    // 4c. 「bot 重新进房间」那一下没收到：15 秒后自己再试
    wall = 1_765_810_000_000
    let (srv, _, _) = rig(mac, ios, live: false)
    srv.devices.removeLast()
    let phone = Device("P", ios, srv)
    phone.files = ["R0", "R1"]
    srv.devices.append(phone)
    srv.old = true
    phone.pull()
    srv.old = false
    srv.restart(rejoin: false)
    pass(5, srv)
    phone.press(.pause)
    check("没到 15 秒：还按老服务端", phone.legacyPresses.count == 1)
    pass(11, srv)
    let n = srv.rpcs.count
    phone.press(.replay, "R1")
    check("过了 15 秒：重拉成功、按键发 RPC", phone.link.synced && srv.rpcs[n...].contains { $0.0 == "P" && $0.1 == "replay" })
}

do {
    // 4d. 真的老服务端：只有这时走老路（每 15 秒再试一次）
    wall = 1_765_820_000_000
    let srv = Server()
    srv.old = true
    srv.durations = ["R1": 30]
    let d = Device("A", mac, srv)
    srv.devices = [d]
    d.press(.pause)
    check("老服务端：走老路", d.legacyPresses.count == 1 && srv.rpcs.isEmpty)
    check("老服务端：不进「跟状态走」", !d.link.synced)
}

// MARK: - ⑥ Chris 14:21：「手机上那几个控制键一点，就把播放抢到手机本地去了……缓存条一直在那儿跳」
//
// 四端（Mac ＋ iPhone ＋ iPad，加飞书走服务端）：iPhone 按暂停 / 重播 / ±10 秒，**本机不先动、不接管**（不装本地段、不切本地），
// 只发 RPC；推送在路上、拉也拉不到的那段时间里，iPhone 本地播放器原样不动。广播一到，三台一起按服务端状态变。
// 老路里那种「按下就 handoff 到本地文件、服务端直播流照推」（缓存条＝直播时移在攒还在推的流）在这里不可能出现：
// 统一状态模式下按键只有 `command` → RPC 这一条路。

for live in [false, true] {
    wall = 1_765_830_000_000 + (live ? 1_000_000 : 0)
    let tag = "[四端 \(live ? "live" : "local")]"
    let srv = Server()
    srv.durations = ["R0": 20, "R1": 30]
    let m = Device("Mac", mac, srv), ph = Device("iPhone", ios, srv), pad = Device("iPad", ipad, srv)
    m.files = ["R0", "R1"]
    ph.files = ["R0", "R1"]
    pad.files = live ? ["R0"] : ["R0", "R1"]
    srv.devices = [m, ph, pad]
    for d in srv.devices { d.pull() }
    m.press(.replay, "R1")
    pass(2, srv)
    expectAligned("\(tag) Mac 重播", srv, "R1")

    func phonePress(_ what: String, _ intent: CCPlaybackRules.Intent, _ fid: String?, method: String) {
        let before = (ph.lfid, ph.lplaying, ph.lpos)
        let n = srv.rpcs.count
        srv.deferPush = true
        srv.failure = "RPC timeout"           // 这段时间里拉也拉不到：只剩推送
        ph.press(intent, fid)
        check("\(tag) iPhone \(what)：发了 cc.playback.\(method)", srv.rpcs[n...].contains { $0.0 == "iPhone" && $0.1 == method },
              "\(srv.rpcs[n...].map(\.1))")
        check("\(tag) iPhone \(what)：按下以后本机不先动（广播没到之前本地播放器原样）",
              ph.lfid == before.0 && ph.lplaying == before.1 && abs(ph.lpos - before.2) < 1e-9,
              "前 \(before) 后 \((ph.lfid, ph.lplaying, ph.lpos))")
        check("\(tag) iPhone \(what)：没走老路（没有 handoff / 本地接管）", ph.legacyPresses.isEmpty, "\(ph.legacyPresses)")
        srv.failure = nil
        srv.deferPush = false
        srv.flush()
        pass(0.5, srv)
        expectAligned("\(tag) iPhone \(what) → 广播到了，三台一起变", srv, fid ?? srv.fid)
    }
    phonePress("暂停", .pause, "R1", method: "pause")
    phonePress("前进 10 秒", .seek(10), "R1", method: "seek")
    phonePress("继续", .resume, "R1", method: "resume")
    phonePress("后退 10 秒", .seek(-10), "R1", method: "seek")
    phonePress("重播旧段", .replay, "R0", method: "replay")
    phonePress("锁屏 / 耳机一颗键", .toggle, nil, method: "pause")
    check("\(tag) live 时 iPhone 一直不放本地文件（听服务端直播流）", !live || srv.mode == "local" || !ph.lplaying)
    check("\(tag) 三台都没走老路", srv.devices.allSatisfy { $0.legacyPresses.isEmpty })
}

// MARK: - ⑤ 纯函数小件

do {
    check("route：收到过状态 ⇒ state", S.route(synced: true, legacy: true) == .state)
    check("route：没收到、也没被明确拒绝 ⇒ state", S.route(synced: false, legacy: false) == .state)
    check("route：只有明确是老服务端 ⇒ legacy", S.route(synced: false, legacy: true) == .legacy)
    check("1400 是不支持", S.isUnsupportedError("RpcError 1400: Method not supported at destination"))
    check("超时不是不支持", !S.isUnsupportedError("The operation timed out"))
    check("连接断开不是不支持", !S.isUnsupportedError("Response timeout"))
    var p = S.Probe()
    p.noteUnsupported(at: 1000)
    check("Probe：刚说过不支持", p.legacy(now: 1000 + 14999))
    check("Probe：15 秒后再试", !p.legacy(now: 1000 + 15000))
    p.speakerRejoined()
    check("Probe：bot 重新进房间就作废", !p.legacy(now: 1001))
    check("isStatePacket：别的房间的嘴不认", !S.isStatePacket(topic: "cc.playback.state", sender: "tiemu-speaker", room: "jarvis"))
    let fb = S.fallbackState(S.RemoteView(active: true, paused: true, fid: "X", played: 3, total: 9, queued: 1))
    check("fallbackState：远程停着 ⇒ paused、同一段", fb.st == .paused && fb.fid == "X" && fb.pos == 3)
    check("fallbackState 换算出来跟真状态一样的 RPC", S.command(.toggle, fid: nil, fb) == .resume("X"))
    let v = S.RemoteView(active: true, paused: false, fid: "X", played: 3, total: 9, queued: 0)
    check("bubble：当前段在放 ⇒ 暂停图标、能拖", S.bubble(v, fid: "X", latest: false)
        == S.Bubble(current: true, audible: true, canSeek: true, played: 3, total: 9))
    check("bubble：别的段 ⇒ 播放图标、不能拖、没进度", S.bubble(v, fid: "Y", latest: true)
        == S.Bubble(current: false, audible: false, canSeek: false, played: 0, total: nil))
    check("bubble：认不出的老记录只看 latest", S.bubble(v, fid: nil, latest: true).current
        && !S.bubble(v, fid: nil, latest: false).current)
    check("bubble：空闲 ⇒ 不是当前", !S.bubble(S.RemoteView(active: false, paused: false, fid: "X", played: 9, total: 9,
                                                         queued: 0), fid: "X", latest: false).current)
    var l = S.Link()
    check("Link：没报到过 ⇒ 要报", l.claimAnnounce(me: "id1"))
    check("Link：同一次连接不重复报", !l.claimAnnounce(me: "id1"))
    l.speakerJoined()
    check("Link：bot 重新进房间 ⇒ 再报一次", l.claimAnnounce(me: "id1"))
}

print("CCPlaySyncSymmetry: \(passed) 通过, \(failed) 失败")
exit(failed == 0 ? 0 : 1)
