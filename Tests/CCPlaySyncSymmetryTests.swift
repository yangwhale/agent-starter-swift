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
// 两种出声方式都跑：local（每台都有文件、各自本地放）、live（有一台没文件，服务端推流；2026-12-18 起有文件的设备接管后放本地、
// 直播流在本端拧到 0，没文件的听流）。⑦ 是 Chris 12-18「小方块出来以后所有控制都作用在本地文件上」的场景。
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
    var pauseBy = ""
    var shelved: [String: Double] = [:]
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
    /// RPC 在路上丢了（信号差）：服务端没收到，App 那边等到超时、没有回执。
    var dropRPC = false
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
         "dur": dur.map { $0 as Any } ?? NSNull(), "mode": mode, "hold": hold, "q": [String](), "queued": 0,
         "pause_by": st == "paused" || hold ? (pauseBy.isEmpty ? "manual" : pauseBy) : "", "shelved": shelved]
    }

    /// 来了新用户消息（`discord_voice_sidecar.user_returned`，2026-12-22）：手动停着 ⇒ 搁置让路；按住说话停着 ⇒ 不动。
    func userMessage() {
        guard st == "paused", pauseBy != "ptt" else { return }
        shelved[fid] = position()
        commit()
        at = wall; st = "idle"
        commit()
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

    /// RPC `cc.playback.<method>`：**不看是谁发的**（`who` 只进记录）。返回 nil ＝ 在路上丢了（`dropRPC`），没有回执。
    @discardableResult
    func rpc(_ method: String, _ p: [String: Any], who: String) -> Bool? {
        if dropRPC { return nil }
        rpcs.append((who, method, p))
        switch method {
        case "replay":
            guard let f = p["fid"] as? String, let d = durations[f] else { return false }
            if f == fid, st != "idle" {
                // 重播当前段（`request_replay` 的 fid == cur）：倒回 0 秒接着放，seq / mode 不变 —— 12-18 之前 live 段就一直是流
                pos = 0; at = wall; st = "playing"; hold = false
                commit()
                return true
            }
            shelved[f] = nil
            fid = f; seq += 1; st = "playing"; pos = 0; at = wall; dur = d; mode = chooseMode(f); hold = false
            commit()
            return true
        case "pause":
            let ptt = p["reason"] as? String == "ptt"
            let was = st == "paused" || hold ? (pauseBy.isEmpty ? "manual" : pauseBy) : ""
            if st == "playing" { pos = position(); at = wall; st = "paused"; pauseBy = ""; commit() }
            else if st == "idle", !hold { hold = true; pauseBy = ""; commit() }
            let by = ptt && was != "manual" ? "ptt" : "manual"
            if pauseBy != by { pauseBy = by; commit() }      // 服务端是停了以后才补记来源：两包
            return true
        case "resume":
            if p["reason"] as? String == "ptt", !(st == "paused" || hold) || pauseBy != "ptt" { return false }
            if let f = p["fid"] as? String, let at0 = shelved[f], f != fid || st == "idle" {
                guard let d = durations[f] else { return false }
                shelved[f] = nil
                fid = f; seq += 1; st = "playing"; pos = at0; at = wall; dur = d; mode = chooseMode(f); hold = false
                commit()
                return true
            }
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

    /// 轮到一段新回复（`_play_job`）：还在合成 ⇒ live、总长未知；合成完了才按 `chooseMode` 定。
    func startSegment(_ f: String, synthesizing: Bool) {
        fid = f; seq += 1; st = "playing"; pos = 0; at = wall; hold = false
        dur = synthesizing ? nil : durations[f]
        mode = synthesizing ? "live" : chooseMode(f)
        commit()
    }

    /// 直播段合成完：补总长（`set_dur`）。
    func setDur(_ f: String) {
        guard fid == f, dur == nil else { return }
        dur = durations[f]
        commit()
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
    /// 2026-12-18：本机接管哪段 live、本机先动还没落定的那一下、早动的那一截、直播流在本端拧没拧到 0（`CCPlaySyncDriver` 同名几样）。
    var takeover = S.Takeover()
    var pendingPress: S.Pending?
    var skewFid: String?
    var skewSec = 0.0
    var suppressed = false
    /// 本机先动过的按键次数（文件在本机时按的）。
    var earlyPresses = 0

    init(_ name: String, _ plat: Platform, _ server: Server) {
        self.name = name
        self.plat = plat
        self.server = server
    }

    var localNow: Double { wall + plat.skew }
    var serverNow: Double { link.clock.serverNow(local: localNow) }

    /// 本机此刻按哪份对齐（`CCPlaySyncDriver.effective`）。
    var effective: S.State? { pendingPress?.predicted ?? link.state }

    // 收（`CCPlaySyncDriver.Delegate` → `ingestPush`）
    func packet(topic: String, sender: String?, _ data: Data) {
        guard pushes, S.isStatePacket(topic: topic, sender: sender, room: "jarvis") else { return }
        let prev = link.state
        let tk = link.pushed(data, receivedAt: localNow)
        let explicitSeek = adopt(tk, prev: prev)
        if link.announcedFor != name { pull() }
        reconcile(explicitSeek: explicitSeek)
    }

    /// `CCPlaySyncDriver.adopt` 里 2026-12-18 加的那几步。返回是否触发显式跳转（2026-12-27）。
    @discardableResult
    func adopt(_ tk: S.Link.Took, prev: S.State?) -> Bool {
        guard case let .accepted(s) = tk else { return false }
        takeover.observe(prev: prev, new: s, hasFile: files.contains(s.fid), serverNow: serverNow)
        if skewFid != nil, skewFid != s.fid || (prev.map { S.isJump(from: $0, to: s, serverNow: serverNow) } ?? true) {
            skewFid = nil; skewSec = 0
        }
        settle(s)
        if let q = pendingPress?.predicted, q.st != .idle, files.contains(q.fid) { takeover.claim(q.fid) }
        return pendingPress == nil && S.isExplicitPlayingSeek(from: prev, to: s, serverNow: serverNow)
    }

    func settle(_ s: S.State) {
        guard let pd = pendingPress else { return }
        switch S.settle(pd, by: s, localNow: localNow, serverNow: serverNow) {
        case .keep: return
        case let .ours(k): pendingPress = nil; skewFid = s.fid; skewSec = k
        case .superseded: pendingPress = nil
        }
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
        let prev = link.state
        let tk = link.pulled(json, sent: t0, received: localNow)
        guard tk != .garbage else { return false }
        let explicitSeek = adopt(tk, prev: prev)
        if link.claimAnnounce(me: name) { server.announce(who: name, fids: files) }
        reconcile(explicitSeek: explicitSeek)
        return true
    }

    // 按键（`CCLocalReplyPlayer.perform` → `CCPlaySyncDriver.perform`）
    func press(_ intent: CCPlaybackRules.Intent, _ fid: String? = nil, ptt: Bool = false) {
        var synced = link.synced
        if !synced { synced = pull() }
        guard S.route(synced: synced, legacy: link.route(now: localNow) == .legacy) == .state else {
            legacyPresses.append("\(intent)")
            return
        }
        let s = effective ?? S.fallbackState(remoteViewFromProgress())
        guard let cmd = ptt ? S.pttCommand(intent, s) : S.command(intent, fid: fid, s) else { return }
        let (m, p) = S.rpc(cmd, ptt: ptt)
        var switching = false
        if case .replay = cmd { switching = true }
        if case let .resume(f?) = cmd, s.shelvedAt(f) != nil { switching = true }
        let before = link.state?.ver
        let base = before ?? 0
        let pressedAt = localNow
        var early = false
        if !ptt || S.pttMayActEarly(cmd, s), let t = S.target(cmd, s), !muted, files.contains(t), let q = S.predict(cmd, s, serverNow: serverNow) {
            if q.st != .idle { takeover.claim(t) }
            pendingPress = S.Pending(predicted: q, baseVer: base, pressedAt: pressedAt, pressedServerMs: serverNow)
            skewFid = nil; skewSec = 0
            early = true
            earlyPresses += 1
            reconcile(explicitSeek: q.op == "seek" || q.op == "start")
        }
        let r = server.rpc(m, p, who: name)
        if early, pendingPress?.pressedAt == pressedAt {
            if r == false, !switching {
                pendingPress = nil
                reconcile()
            } else {
                pendingPress?.rpcDone = true
                if let st = link.state, st.ver > base { settle(st); reconcile() }
            }
        }
        if link.state?.ver == before { pull() }      // 推送没到：拉一次
    }

    /// 老服务端的 `progress`（没拉到过状态时 `CCPlaybackRemote` 那几个字段的来源）。
    func remoteViewFromProgress() -> S.RemoteView {
        S.RemoteView(active: server.st != "idle", paused: server.st == "paused", fid: server.fid,
                     played: server.position(), total: server.dur, queued: 0)
    }

    // 对齐（`CCPlaySyncDriver.reconcile`）
    func reconcile(explicitSeek: Bool = false) {
        defer {
            if let s = effective {
                suppressed = S.suppressLive(s, takeover: takeover.active(s), hasFile: files.contains(s.fid), muted: muted,
                                            serverNow: serverNow)
            } else {
                suppressed = false
            }
        }
        guard let s = effective else { return }
        let l = S.Local(fid: lfid, playing: lplaying, pos: lpos)
        let tol = S.driftTolerance + (skewFid == s.fid ? skewSec : 0)
        let acts = S.reconcile(s, local: l, hasFile: files.contains(s.fid), muted: muted,
                               serverNow: serverNow, lead: plat.lead, takeover: takeover.active(s), tolerance: tol,
                               explicitSeek: explicitSeek)
        for a in acts {
            switch a {
            case .stopLocal: lfid = nil; lplaying = false; lpos = 0
            case let .load(f, at, paused):
                lfid = f; lpos = min(at, max((server.durations[f] ?? at) - 0.1, 0)); lplaying = !paused
                if pendingPress?.predicted.fid == f, pendingPress?.predicted.dur == nil { pendingPress?.predicted.dur = server.durations[f] }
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
        // 2026-12-18：live 段本机有文件（而且这一串里每一步都是开始放 / 有人按键 ⇒ 已接管）也放本地，跟 local 一样对齐；
        // 没文件的设备听流、本地不放。
        let localHere = srv.mode == "local" || (srv.mode == "live" && d.files.contains(srv.fid))
        if srv.mode == "live", srv.st != "idle" {
            check("\(label)：\(d.name) 直播流在本端拧到 0 ＝ 本机放本地文件", d.suppressed == (localHere && !d.muted),
                  "suppressed=\(d.suppressed) 有文件 \(d.files.contains(srv.fid))")
        }
        if localHere, srv.st != "idle", !d.muted {
            check("\(label)：\(d.name) 本地装着 \(srv.fid)", d.lfid == srv.fid, "装着 \(d.lfid ?? "-")")
            check("\(label)：\(d.name) 本地在不在放＝服务端", d.lplaying == (srv.st == "playing"),
                  "本地 \(d.lplaying) 服务端 \(srv.st)")
            check("\(label)：\(d.name) 本地位置对得上（含出声延迟）", abs(d.lpos - (want + d.plat.lead)) < 0.35,
                  "本地 \(d.lpos) 目标 \(want + d.plat.lead)")
        } else if srv.mode == "live" {
            check("\(label)：\(d.name) live 且本机没文件 ⇒ 不放本地（听流）", d.lfid == nil || !d.lplaying,
                  "装着 \(d.lfid ?? "-") 在放 \(d.lplaying)")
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

// MARK: - ⑥ 四端，iPhone 按键（Chris 12-15 14:21 ＋ 12-18）
//
// 12-15 14:21「手机上那几个控制键一点，就把播放抢到手机本地去了，远端的控制、同步全都失联……缓存条一直在那儿跳」：
// 那是老路 —— 只动手机、**不发 RPC**，duck 压住远程让直播时移攒积压。这条不变量照旧钉着：每一下都发 RPC、不走老路，
// 广播一到四台一起按服务端状态变。
//
// 12-18 Chris：「本地文件 ready 之后，点播放 / 暂停 / 重播都应该优先播本地文件……是一个本地操作」。所以改成：
// iPhone **有这段文件**时按下去本机立刻动（不等广播；推送在路上、拉也拉不到的那段时间里也一样），别的设备等广播再动；
// live 段有文件的设备都放本地，没文件的 iPad 听流。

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

    func phonePress(_ what: String, _ intent: CCPlaybackRules.Intent, _ fid: String?, method: String,
                    expect: (S.State) -> Bool) {
        let others = [m, pad].map { ($0.lfid, $0.lplaying, $0.lpos) }
        let n = srv.rpcs.count
        srv.deferPush = true
        srv.failure = "RPC timeout"           // 这段时间里拉也拉不到：只剩推送
        ph.press(intent, fid)
        check("\(tag) iPhone \(what)：发了 cc.playback.\(method)", srv.rpcs[n...].contains { $0.0 == "iPhone" && $0.1 == method },
              "\(srv.rpcs[n...].map(\.1))")
        check("\(tag) iPhone \(what)：没走老路", ph.legacyPresses.isEmpty, "\(ph.legacyPresses)")
        // 广播还没到：iPhone 本地已经照这一下动了（有文件），另外两台原样不动
        if let e = ph.effective {
            check("\(tag) iPhone \(what)：广播没到之前本机已经动了（\(e.st.rawValue) \(e.fid)）", expect(e)
                && (e.st == .idle ? ph.lfid == nil || !ph.lplaying : (ph.lfid == e.fid && ph.lplaying == (e.st == .playing))),
                  "本地 \(ph.lfid ?? "-") \(ph.lplaying) 推出来的 \(e.st) \(e.fid)")
        }
        check("\(tag) iPhone \(what)：另外两台等广播", [m, pad].map { ($0.lfid, $0.lplaying, $0.lpos) }.elementsEqual(others) {
            $0.0 == $1.0 && $0.1 == $1.1 && abs($0.2 - $1.2) < 1e-9 })
        srv.failure = nil
        srv.deferPush = false
        srv.flush()
        check("\(tag) iPhone \(what)：广播到了，本机先动的那一下落定", ph.pendingPress == nil)
        pass(0.5, srv)
        expectAligned("\(tag) iPhone \(what) → 广播到了，三台一起变", srv, fid ?? srv.fid)
    }
    phonePress("暂停", .pause, "R1", method: "pause") { $0.st == .paused && $0.fid == "R1" }
    phonePress("前进 10 秒", .seek(10), "R1", method: "seek") { $0.st == .paused && $0.pos > 10 }
    phonePress("继续", .resume, "R1", method: "resume") { $0.st == .playing && $0.fid == "R1" }
    phonePress("后退 10 秒", .seek(-10), "R1", method: "seek") { $0.st == .playing }
    phonePress("重播旧段", .replay, "R0", method: "replay") { $0.st == .playing && $0.fid == "R0" && $0.pos == 0 }
    phonePress("锁屏 / 耳机一颗键", .toggle, nil, method: "pause") { $0.st == .paused && $0.fid == "R0" }
    check("\(tag) iPhone 每一下都是本机先动（文件都在本机）", ph.earlyPresses == 6, "\(ph.earlyPresses)")
    check("\(tag) 三台都没走老路", srv.devices.allSatisfy { $0.legacyPresses.isEmpty })
}

// MARK: - ⑦ Chris 12-18：小方块出来以后，所有控制都作用在本地文件上
//
// 「自从做了多端同步，手机上再也没播过本地音频文件……信号一差就卡顿」。jarvis bot.log 12-18 一天几十段回复全是
// `TTS 轮到 … → live（合成中）`：开始放时都在合成 ⇒ live；12-15 起 App 只看 mode，于是整段都在听流，
// 文件到了（小方块）以后点暂停 / 继续 / 重播改的也只是服务端那条流（`request_replay` 当前段只倒回 0、mode 不变）。

do {
    wall = 1_765_900_000_000
    let srv = Server()
    srv.durations = ["R2": 30, "R3": 25]
    let ph = Device("iPhone", ios, srv), m = Device("Mac", mac, srv)
    srv.devices = [ph, m]
    ph.pull(); m.pull()
    srv.startSegment("R2", synthesizing: true)
    check("⑦ 开始放时在合成 ⇒ live", srv.mode == "live")
    check("⑦ 没文件：两台都听流、不拧", ph.lfid == nil && m.lfid == nil && !ph.suppressed && !m.suppressed)
    pass(3, srv)
    // 合成完：服务端补总长、整段推给两台（气泡上出小方块）
    ph.files.insert("R2"); m.files.insert("R2")
    srv.setDur("R2")
    ph.reconcile(); m.reconcile()
    check("⑦ 文件到了、没人按键：不自动切（12-09 08:16「绝对不要自动切」）", ph.lfid == nil && m.lfid == nil)
    check("⑦ 文件到了、没人按键：直播流照常出声", !ph.suppressed && !m.suppressed)
    pass(2, srv)

    // ① iPhone 按暂停，推送在路上：本机立刻停在本地文件上（不等网络），直播流在本端拧到 0；Mac 等广播
    srv.deferPush = true
    let posAtPress = srv.position()
    ph.press(.pause, "R2")
    check("⑦① iPhone 暂停：本机马上装上本地文件、停住", ph.lfid == "R2" && !ph.lplaying)
    check("⑦① iPhone 暂停：停在服务端此刻的位置（含出声延迟）", abs(ph.lpos - (posAtPress + ios.lead)) < 0.35,
          "\(ph.lpos) vs \(posAtPress)")
    check("⑦① iPhone 暂停：直播流在本端拧到 0", ph.suppressed)
    check("⑦① Mac 广播没到前不动", m.lfid == nil && !m.suppressed)
    srv.deferPush = false
    srv.flush()
    check("⑦① 广播到了：Mac 也接管（有人按了键 ＋ 有文件）—— 装上本地文件停在同一位置", m.lfid == "R2" && !m.lplaying
          && abs(m.lpos - ph.lpos + ios.lead) < 0.35, "Mac \(m.lfid ?? "-") \(m.lpos) iPhone \(ph.lpos)")
    check("⑦① 服务端停了", srv.st == "paused")
    pass(2, srv)

    // ② 信号差：iPhone 按继续，RPC 在路上丢了 —— 本机照样立刻从本地文件接着放，每秒的对齐不把它拉回去
    srv.dropRPC = true
    let p0 = ph.lpos
    ph.press(.resume, "R2")
    check("⑦② RPC 丢了：iPhone 本地照样接着放", ph.lplaying && ph.lfid == "R2")
    srv.dropRPC = false
    pass(1.25, srv)
    check("⑦② RPC 丢了 1.25 秒：本地一直在放、没被服务端「停着」拉回去", ph.lplaying && abs(ph.lpos - (p0 + 1.25)) < 0.05,
          "\(ph.lpos) vs \(p0 + 1.25)")
    check("⑦② Mac 还停着（服务端没收到）", !m.lplaying && srv.st == "paused")
    // 晚到：服务端这时候才收到那一下（回执丢了）
    let n = srv.rpcs.count
    let before = ph.lpos
    srv.rpc("resume", ["fid": "R2"], who: "iPhone")
    check("⑦② 服务端收到晚到的继续", srv.rpcs.count == n + 1 && srv.st == "playing")
    check("⑦② iPhone 本机先动的那一下落定", ph.pendingPress == nil)
    check("⑦② 落定那一下 iPhone 不往回拨（比服务端早动的 1.25 秒算进容忍）", abs(ph.lpos - before) < 1e-9,
          "\(ph.lpos) vs \(before)")
    pass(1, srv)
    check("⑦② 落定以后每秒对齐也不往回拨", abs(ph.lpos - (before + 1)) < 0.05, "\(ph.lpos) vs \(before + 1)")
    check("⑦② Mac 跟着服务端从本地文件接着放", m.lplaying && abs(m.lpos - srv.position()) < 0.35)

    // ③ Mac 点重播（当前段：服务端只倒回 0、mode 还是 live）：两台都从本地文件 0 秒放，iPhone 不再带着早动的那截
    m.press(.replay, "R2")
    check("⑦③ 重播当前段：服务端 mode 仍是 live", srv.mode == "live")
    pass(0.5, srv)
    check("⑦③ 重播：iPhone 从本地文件 0 秒起放", ph.lfid == "R2" && ph.lplaying && abs(ph.lpos - (0.5 + ios.lead)) < 0.35,
          "\(ph.lpos)")
    check("⑦③ 重播：Mac 从本地文件 0 秒起放", m.lfid == "R2" && m.lplaying && abs(m.lpos - 0.5) < 0.35, "\(m.lpos)")
    check("⑦③ 重播：两台的直播流都拧到 0", ph.suppressed && m.suppressed)

    // ④ 飞书 / 口令按 ±10 秒（服务端直接改状态）：两台照样作用在本地文件上
    srv.rpc("seek", ["sec": 10.0], who: "")
    check("⑦④ 飞书前进 10 秒：两台本地都挪到 10 秒附近", abs(ph.lpos - srv.position() - ios.lead) < 0.35
          && abs(m.lpos - srv.position()) < 0.35, "\(ph.lpos) \(m.lpos) \(srv.position())")

    // ⑤ 放完：服务端按钟收尾，两台停、直播流还回来；下一段还在合成 ⇒ 没文件就听流
    pass(30, srv)
    check("⑦⑤ 放完：服务端空闲、两台本地都拆了、直播流还回来", srv.st == "idle" && ph.lfid == nil && m.lfid == nil
          && !ph.suppressed && !m.suppressed)
    srv.startSegment("R3", synthesizing: true)
    check("⑦⑤ 下一段在合成：两台都没文件 ⇒ 听流、不拧", ph.lfid == nil && !ph.suppressed && !m.suppressed)
    let k = ph.earlyPresses
    ph.press(.toggle)
    check("⑦⑤ 没文件时按一颗键：本机不先动、照旧只发 RPC", ph.earlyPresses == k && srv.st == "paused" && ph.lfid == nil)

    // ⑥ 只有一台有文件（重播一段旧回复，Mac 那份被 20 段上限淘汰了）⇒ 服务端 live；iPhone 从头放本地，Mac 听流
    srv.durations["R4"] = 12
    ph.files.insert("R4")
    srv.got["iPhone", default: []].insert("R4")
    m.press(.replay, "R4")
    check("⑦⑥ 只有 iPhone 有文件 ⇒ live", srv.mode == "live")
    pass(1, srv)
    check("⑦⑥ iPhone：这段开始放时就有文件 ⇒ 从 0 秒放本地、拧掉流", ph.lfid == "R4" && ph.lplaying && ph.suppressed)
    check("⑦⑥ Mac：没文件 ⇒ 听流", m.lfid == nil && !m.suppressed)
    check("⑦ 全程没走老路", ph.legacyPresses.isEmpty && m.legacyPresses.isEmpty)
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

// 两种暂停分开（2026-12-22）：手动停着来新消息 → 旧段搁置、新回复放、点旧气泡从原位置继续；按住说话停着 → 不动。
for files in [true, false] {
    let tag = files ? "两台都有文件" : "只有 Mac 有文件"
    let srv = Server()
    srv.durations = ["A": 60, "D": 10]
    let a = Device("iPhone", ios, srv), b = Device("Mac", mac, srv)
    srv.devices = [a, b]
    b.files = ["A", "D"]
    if files { a.files = ["A", "D"] }
    a.pull(); b.pull()

    srv.startSegment("A", synthesizing: false)
    wall += 23000
    b.press(.pause, "A")
    check("\(tag)：手动暂停停在 23 秒", srv.st == "paused" && srv.pauseBy == "manual" && abs(srv.position() - 23) < 0.6)
    let stopped = srv.position()
    srv.userMessage()
    srv.startSegment("D", synthesizing: false)
    for d in [a, b] {
        check("\(tag)：\(d.name) 跟到新回复 D", d.effective?.fid == "D" && d.effective?.st == .playing)
        let v = S.bubble(S.remoteView(d.effective!, serverNow: d.serverNow), fid: "A", latest: false)
        check("\(tag)：\(d.name) A 的气泡写停在哪", abs((v.shelvedAt ?? -1) - stopped) < 0.01 && !v.current)
        check("\(tag)：\(d.name) 本地没再装着 A", d.lfid != "A")
    }
    wall += 11000
    srv.tick()
    check("\(tag)：D 放完不自动回到 A", srv.st == "idle" && srv.fid == "D")
    b.press(.resume, "A")
    for d in [a, b] {
        check("\(tag)：点 A 继续，\(d.name) 从原位置接着放", d.effective?.fid == "A" && d.effective?.st == .playing
            && abs(S.position(d.effective!, serverNow: d.serverNow) - stopped) < 0.6)
    }
    check("\(tag)：Mac 本地放 A、位置对", b.lfid == "A" && b.lplaying && abs(b.lpos - stopped) < 0.6, "\(b.lpos)")
    check("\(tag)：iPhone \(files ? "放本地" : "听流")", (a.lfid == "A") == files)
    check("\(tag)：不再搁置", srv.shelved.isEmpty)

    // 按住说话停着：新消息不动，松手接着放
    wall += 2000
    a.press(.pause, ptt: true)
    check("\(tag)：记成 ptt", srv.st == "paused" && srv.pauseBy == "ptt")
    srv.userMessage()
    check("\(tag)：按住说话停着来新消息不动", srv.st == "paused" && srv.fid == "A" && srv.shelved.isEmpty)
    a.press(.resume, ptt: true)
    check("\(tag)：松手接着放", srv.st == "playing" && srv.fid == "A")

    // iPhone 按住说话停着，Mac 按了暂停 ⇒ 松手不把它放起来
    a.press(.pause, ptt: true)
    b.press(.pause, "A")
    check("\(tag)：别的设备按暂停 → 改成手动", srv.pauseBy == "manual")
    a.press(.resume, ptt: true)
    check("\(tag)：松手不顶掉 Mac 的暂停", srv.st == "paused")
    for d in [a, b] { check("\(tag)：\(d.name) 还停着", d.effective?.st == .paused && !d.lplaying) }
}

print("CCPlaySyncSymmetry: \(passed) 通过, \(failed) 失败")
exit(failed == 0 ? 0 : 1)
