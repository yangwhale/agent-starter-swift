import Foundation

/// 回复语音「服务端统一维护播放状态，所有设备跟着它走」的**纯逻辑**（2026-12-15，Chris 11:07 / 11:10）。
/// **只依赖 Foundation，离线可测**（`Tests/CCPlaySyncTests.swift`）。接线在 `CCPlaySyncDriver`。
///
/// ## 起因
///
/// Chris 11:07：「原来播的是远程直播流，所以不管在 MacBook 上点还是在手机上点，都能同步操作播放：在 MacBook 上点个重播，
/// 手机上就能听见声音。这是常用场景：MacBook 上点重播，手机一直连着耳机在听。」预合成（12-14）以后每台 App 各自本地播，
/// Mac 上点重播只有 Mac 响。11:10 他否掉了「遥控器 / 出声设备」：**服务器端维护一个播放状态，任何一个设备的操作都去
/// 更改这个播放状态，其他设备都跟服务器端的播放状态保持一致。**
///
/// ## 三件事
///
/// 1. **读状态**：服务端每变一次发一包 `cc.playback.state`（reliable 数据包），也能用 RPC `cc.playback.state` 拉：
///
///        {"v":1,"ver":1765780000123,"now":1765780001000,"fid":"1a2b","seq":7,"st":"playing",
///         "pos":3.2,"at":1765780000900,"dur":31.5,"mode":"local","hold":false,"q":["1a2c"],"queued":1}
///
///    位置 ＝ `pos` ＋（服务端现在 − `at`）（在放时），停着 ＝ `pos`。只收版本号更大的。
/// 2. **校时**（`Clock`）：拉状态的 RPC 记下发出 / 收到的本机时刻，回包的 `now` 当成落在中点 ——
///    误差 ≤ 往返的一半；留最近 8 个样本里往返最短的那个。没拉过就拿推送包的 `now` 凑合（少算一程网络延迟）。
/// 3. **对齐**（`reconcile`）：`mode == local` 且没静音 ⇒ 本地播放器放这段、停在 / 从服务端位置；
///    否则（`live` 听服务端直播流、`idle`、静音）⇒ 本地不放。偏差超过 0.3 秒才拨一下（别一抖就跳）。
/// 4. **操作**（`command`）：任何一颗键都只发「改状态」的 RPC，不在本地先动 —— 本地跟着状态动，所有设备一个样。
///
/// ## 「文件到了不自动切」（12-09 的约定）
///
/// 一段用什么方式出声（local / live）由服务端在这段**开始放**时定，放的途中不换：直播途中文件到了也接着听流。
/// 所以这里只看 `mode`，不看「本地有没有文件」去自己切。理由见 CloseCrab `docs/voice-playback-state.md`「为什么途中不切」。
nonisolated enum CCPlaySync {
    static let topic = "cc.playback.state"
    /// RPC 方法名（`cc.playback.` 前缀由 `CCPlaybackRemote` 加）。
    static let rpcState = "state"
    /// 本地跟服务端位置差多少以内不管。各设备之间的目标偏差是几百毫秒。
    static let driftTolerance: Double = 0.3
    /// 服务端说放完了（idle），本地这段还剩不到这么多：让它自己放完，别把最后半个字切掉。
    static let tailGrace: Double = 1.0
    /// 校时留几个样本。
    static let clockSamples = 8
    /// 推送包当样本时假装的往返（毫秒）：只要拉过一次（往返一般 < 300 ms）就用拉的那个。
    static let pushSampleRTT: Double = 1000

    enum Status: String { case playing, paused, idle }

    struct State: Equatable {
        var ver: Int
        /// 服务端发这包时的时间（毫秒）。
        var now: Double
        var fid: String
        var seq: Int
        var st: Status
        var pos: Double
        /// `pos` 对应的服务端时间（毫秒）。
        var at: Double
        /// 总长；还在合成 nil。
        var dur: Double?
        /// local ＝ 每台各自本地放；live ＝ 服务端推直播流；空 ＝ 还没放过。
        var mode: String
        var hold: Bool
        var queue: [String]
        var queued: Int

        var isLocal: Bool { mode == "local" }
    }

    static func parse(_ data: Data) -> State? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parse(object: obj)
    }

    static func parse(object o: [String: Any]) -> State? {
        guard let ver = (o["ver"] as? NSNumber)?.intValue,
              let raw = o["st"] as? String, let st = Status(rawValue: raw) else { return nil }
        let num = { (k: String) -> Double? in (o[k] as? NSNumber)?.doubleValue }
        return State(ver: ver, now: num("now") ?? 0, fid: o["fid"] as? String ?? "",
                     seq: (o["seq"] as? NSNumber)?.intValue ?? 0, st: st, pos: num("pos") ?? 0,
                     at: num("at") ?? 0, dur: num("dur"), mode: o["mode"] as? String ?? "",
                     hold: (o["hold"] as? Bool) == true, queue: o["q"] as? [String] ?? [],
                     queued: (o["queued"] as? NSNumber)?.intValue ?? 0)
    }

    /// 只收新的：版本号更大才算（两台设备同时操作，以服务端收到的先后为准 —— 后改的版本号大）。
    static func accept(_ new: State, over old: State?) -> Bool {
        guard let old else { return true }
        return new.ver > old.ver
    }

    /// 服务端时间 `serverNow`（毫秒）时这段放到哪了（秒），夹在 0…总长。
    static func position(_ s: State, serverNow: Double) -> Double {
        var p = s.pos
        if s.st == .playing { p += max(0, serverNow - s.at) / 1000 }
        if let d = s.dur { p = min(p, d) }
        return max(0, p)
    }

    // MARK: - 校时

    struct Clock: Equatable {
        struct Sample: Equatable {
            /// 服务端 − 本机（毫秒）。
            let offset: Double
            let rtt: Double
        }

        private(set) var samples: [Sample] = []

        /// RPC 样本：本机 `t0` 发出、`t1` 收到，服务端回包时间 `server`（都是毫秒）。
        mutating func add(sent t0: Double, server: Double, received t1: Double) {
            guard t1 >= t0 else { return }
            push(Sample(offset: server - (t0 + t1) / 2, rtt: t1 - t0))
        }

        /// 推送包样本：只知道服务端发出时间，少算了一程网络延迟。
        mutating func addPush(server: Double, received t1: Double) {
            push(Sample(offset: server - t1, rtt: CCPlaySync.pushSampleRTT))
        }

        private mutating func push(_ s: Sample) {
            samples.append(s)
            if samples.count > CCPlaySync.clockSamples { samples.removeFirst(samples.count - CCPlaySync.clockSamples) }
        }

        /// 往返最短的那个样本的偏移（误差 ≤ 它往返的一半）。没有样本 nil。
        var offset: Double? { samples.min { $0.rtt < $1.rtt }?.offset }

        /// 本机时刻 `local`（毫秒）对应的服务端时间；没校过时当两边一样。
        func serverNow(local: Double) -> Double { local + (offset ?? 0) }
    }

    // MARK: - 对齐

    /// 本地播放器此刻的样子（只算这个房间的；装着别的房间 ＝ fid nil）。
    struct Local: Equatable {
        var fid: String?
        var playing = false
        var pos: Double = 0
    }

    enum Action: Equatable {
        case stopLocal
        /// 装这段、定到 `at` 秒；`paused` ＝ 先不出声。
        case load(String, at: Double, paused: Bool)
        case pauseLocal(at: Double)
        case resumeLocal(at: Double)
        case seekLocal(Double)
        /// 这段该本地放、本机却没文件：取回来（`cc.audio`），到了再对齐。
        case fetch(String)
    }

    /// 收到状态 / 文件到了 / 每秒一次：本地该做什么。
    /// - Parameters:
    ///   - hasFile: 本机有没有这段的完整音频。
    ///   - muted: 这个房间在本机静音（`cc.mutedRooms`）：只同步状态、不出声。
    ///   - lead: 本机出声比播放器位置晚多少秒（蓝牙耳机的输出延迟）；本地按「目标＋lead」放，耳朵里才对得上。
    static func reconcile(_ s: State, local l: Local, hasFile: Bool, muted: Bool,
                          serverNow: Double, lead: Double = 0) -> [Action] {
        let target = position(s, serverNow: serverNow) + max(0, lead)
        let wantLocal = s.isLocal && s.st != .idle && !s.fid.isEmpty && !muted
        guard wantLocal else {
            guard l.fid != nil else { return [] }
            // 服务端按钟判完了、本机这段只剩一点（起播稍晚）：让它放完。
            if s.st == .idle, l.fid == s.fid, l.playing, let d = s.dur, l.pos >= d - tailGrace { return [] }
            return [.stopLocal]
        }
        guard hasFile else { return l.fid != nil ? [.stopLocal, .fetch(s.fid)] : [.fetch(s.fid)] }
        if l.fid != s.fid {
            // 本地刚放完这段（播放器拆了）而服务端还没翻页：别从结尾再装一遍。
            if let d = s.dur, target >= d - 0.05 { return l.fid != nil ? [.stopLocal] : [] }
            return [.load(s.fid, at: target, paused: s.st == .paused)]
        }
        switch s.st {
        case .playing:
            if !l.playing {
                if let d = s.dur, target >= d - 0.05 { return [] }
                return [.resumeLocal(at: target)]
            }
            return abs(l.pos - target) > driftTolerance ? [.seekLocal(target)] : []
        case .paused:
            if l.playing { return [.pauseLocal(at: target)] }
            return abs(l.pos - target) > driftTolerance ? [.seekLocal(target)] : []
        case .idle:
            return []
        }
    }

    // MARK: - 操作 → 改服务端状态

    enum Command: Equatable {
        /// `cc.playback.pause {fid?}`：nil ＝ 两段之间（服务端记「下一段先停住」）。
        case pause(String?)
        case resume(String?)
        case skip(String?)
        case stop
        /// 从头放这段（任何一段，含旧段）：服务端状态换成它，所有设备一起放。
        case replay(String)
        /// 按秒挪（`cc.playback.seek {sec}`）。
        case seek(Double)
    }

    /// 用户对 `fid`（nil ＝ 一颗键不点名：耳机、锁屏、手表、实时活动）做了 `intent`：发哪个 RPC。没事可做 nil。
    static func command(_ intent: CCPlaybackRules.Intent, fid: String?, _ s: State) -> Command? {
        let cur = s.fid.isEmpty ? nil : s.fid
        switch intent {
        case .toggle:
            switch s.st {
            case .playing: return .pause(cur)
            case .paused: return .resume(cur)
            case .idle:
                if s.hold { return .resume(nil) }
                if let f = fid ?? cur { return .replay(f) }
                return nil
            }
        case .pause:
            return s.st == .playing ? .pause(cur) : (s.st == .paused ? nil : .pause(nil))
        case .resume:
            if let f = fid, f != s.fid || s.st == .idle { return .replay(f) }   // 点的是别的段（或放完了）：从头放它
            switch s.st {
            case .paused: return .resume(cur)
            case .playing: return nil
            case .idle:
                if s.hold { return .resume(nil) }
                return cur.map { .replay($0) }
            }
        case .replay:
            return (fid ?? cur).map { .replay($0) }
        case .skip:
            return .skip(fid ?? cur)
        case .stop:
            return .stop
        case let .seek(d):
            guard s.st != .idle, fid == nil || fid == s.fid else { return nil }
            return .seek(d)
        }
    }

    /// RPC 方法名（不带 `cc.playback.` 前缀）和入参。
    static func rpc(_ c: Command) -> (method: String, payload: [String: Any]) {
        switch c {
        case let .pause(f): ("pause", f.map { ["fid": $0] } ?? [:])
        case let .resume(f): ("resume", f.map { ["fid": $0] } ?? [:])
        case let .skip(f): ("skip", f.map { ["fid": $0] } ?? [:])
        case .stop: ("stop", [:])
        case let .replay(f): ("replay", ["fid": f])
        case let .seek(d): ("seek", ["sec": d])
        }
    }

    // MARK: - 界面

    /// 气泡 / 播放条 / 锁屏读的那套远程进度（`CCPlaybackRemote` 的字段），从状态算出来。
    struct RemoteView: Equatable {
        var active: Bool
        var paused: Bool
        var fid: String
        var played: Double
        var total: Double?
        var queued: Int
    }

    static func remoteView(_ s: State, serverNow: Double) -> RemoteView {
        RemoteView(active: s.st != .idle && !s.fid.isEmpty, paused: s.st == .paused, fid: s.fid,
                   played: position(s, serverNow: serverNow), total: s.dur, queued: s.queued)
    }

    /// 气泡那一行（播放 / 暂停图标、进度、±10 秒能不能按）。**跟服务端状态走时只从状态算**（2026-12-15 13:27）：
    /// 不看本地播放器、不看远程那路在本端压没压 —— 不管这一下是谁按的（本机、另一台、飞书），两台设备画出来一样。
    struct Bubble: Equatable {
        /// 这条就是服务端此刻在管的那段（在放或停着）。
        var current: Bool
        /// 在出声：画「暂停」；否则画「继续」（current）/「播放」。
        var audible: Bool
        var canSeek: Bool
        var played: Double
        var total: Double?
    }

    /// `fid` ＝ 这条气泡是哪段（nil ＝ 认不出的老记录，只有 `latest` 那条算当前段）。
    static func bubble(_ v: RemoteView, fid: String?, latest: Bool) -> Bubble {
        let current = v.active && (fid.map { $0 == v.fid } ?? latest)
        return Bubble(current: current, audible: current && !v.paused, canSeek: current,
                      played: current ? v.played : 0, total: current ? v.total : nil)
    }

    // MARK: - 收推送

    /// 这包数据是不是服务端播放状态：topic 对、而且是 bot 那张嘴（`<房间>-speaker`）发的。
    static func isStatePacket(topic: String, sender: String?, room: String) -> Bool {
        topic == Self.topic && sender == "\(room)-speaker"
    }

    // MARK: - 走哪条路（2026-12-15 13:27：手机上点了 Mac 不跟）

    /// 按键走哪条路。`state` ＝ 只发改服务端状态的 RPC，本机跟着状态走；`legacy` ＝ 12-14 的老路（本地 / 远程分开判，
    /// 本地有文件就只动本地播放器 —— 别的设备看不见）。
    enum Route: Equatable { case state, legacy }

    /// **只有服务端明确说过「没有 `cc.playback.state` 这个方法」（老服务端）才走老路。**
    /// 拉不到状态（超时、bot 正在重启、speaker 还没进房间）不算 —— 13:23:44 手机那次拉状态撞上 jarvis 重启，被当成
    /// 老服务端锁死在老路上，之后手机上每一下暂停 / 重播都只动了手机自己的播放器、一个 RPC 都没发。
    static func route(synced: Bool, legacy: Bool) -> Route {
        (synced || !legacy) ? .state : .legacy
    }

    /// 什么时候再试着拉状态。原来按「这次连接的 identity」锁死：判过一次老服务端，identity 不变就永不再试 ——
    /// 可 bot 重启时 App 不重连、identity 不变，于是新服务端起来以后这台也永远不知道。
    /// 现在：明确不支持才记一笔，**15 秒后再试**；bot 那张嘴（`<房间>-speaker`）重新进房间 ＝ 服务端换过进程，立刻作废。
    struct Probe: Equatable {
        /// 服务端明确回「没这个方法」的本机时刻（毫秒）。nil ＝ 没说过 / 已作废。
        private(set) var unsupportedAt: Double?
        static let retryMs: Double = 15000

        mutating func noteUnsupported(at t: Double) { unsupportedAt = t }
        mutating func noteSupported() { unsupportedAt = nil }
        mutating func speakerRejoined() { unsupportedAt = nil }

        /// 此刻按老服务端对待吗（明确说过不支持、还没过重试间隔）。
        func legacy(now: Double) -> Bool {
            guard let u = unsupportedAt else { return false }
            return now - u >= 0 && now - u < Self.retryMs
        }
    }

    /// 拉状态失败的报错文字是不是「服务端没这个方法」（LiveKit RpcError 1400「Method not supported at destination」）。
    /// 超时、连接断开、speaker 不在都不是。
    static func isUnsupportedError(_ err: String) -> Bool {
        let e = err.lowercased()
        return e.contains("not supported") || e.contains("unsupported") || e.contains("1400")
    }

    /// 还没拉到过状态（拉状态暂时失败）时按键用的状态：从最近一次远程进度凑一份，按同一套 `command` 换算成同一条 RPC ——
    /// 宁可按旧一拍的状态发 RPC，也不退回只动本机播放器的老路。
    static func fallbackState(_ v: RemoteView) -> State {
        let st: Status = v.active ? (v.paused ? .paused : .playing) : .idle
        return State(ver: 0, now: 0, fid: v.fid, seq: 0, st: st, pos: v.played, at: 0, dur: v.total, mode: "",
                     hold: false, queue: [], queued: v.queued)
    }

    // MARK: - 一个房间的收发账（`CCPlaySyncDriver` 每个房间一份，纯逻辑；两台设备的对称性测试直接用它）

    /// 收推送、拉状态、要不要再试、要不要报到 —— 原来散在 `CCPlaySyncDriver` 里，挪到这里才测得到（2026-12-15 13:27）。
    struct Link: Equatable {
        private(set) var state: State?
        var clock = Clock()
        private(set) var probe = Probe()
        /// 给哪个本机 identity 报过到。
        private(set) var announcedFor = ""

        /// 跟服务端状态走（这台收到 / 拉到过状态）。
        var synced: Bool { state != nil }

        enum Took: Equatable {
            /// 新的一版，收下了。
            case accepted(State)
            /// 版本号不比手里的大（拉回来的同一版、晚到的旧包）：只校一下位置。
            case stale
            /// 看不懂（不是状态包）。
            case garbage
        }

        /// 收到一包推送（`cc.playback.state` 数据包）。`t1` ＝ 本机收到的时刻（毫秒）。
        mutating func pushed(_ data: Data, receivedAt t1: Double) -> Took {
            guard let s = CCPlaySync.parse(data) else { return .garbage }
            clock.addPush(server: s.now, received: t1)
            probe.noteSupported()
            return take(s)
        }

        /// 拉状态（RPC `cc.playback.state`）回来了。`t0` / `t1` ＝ 发出 / 收到的本机时刻。
        mutating func pulled(_ json: [String: Any], sent t0: Double, received t1: Double) -> Took {
            guard json["ok"] as? Bool == true, let obj = json["state"] as? [String: Any],
                  let s = CCPlaySync.parse(object: obj) else { return .garbage }
            probe.noteSupported()
            clock.add(sent: t0, server: (json["now"] as? NSNumber)?.doubleValue ?? s.now, received: t1)
            return take(s)
        }

        /// 拉状态没回音。只有服务端明确说「没这个方法」才记成老服务端（返回 true ＝ 记了）。
        @discardableResult
        mutating func pullFailed(error: String?, reachable: Bool, now: Double) -> Bool {
            guard let error, reachable, CCPlaySync.isUnsupportedError(error) else { return false }
            probe.noteUnsupported(at: now)
            return true
        }

        /// bot 那张嘴（`<房间>-speaker`）重新进房间 ＝ 服务端换了进程：「不支持」作废、要重新报到。
        mutating func speakerJoined() {
            probe.speakerRejoined()
            announcedFor = ""
        }

        /// 现在该拉状态吗（不是明确的老服务端）。
        func shouldPull(now: Double) -> Bool { !probe.legacy(now: now) }

        /// 这次连接（`me` ＝ 本机 identity）还没报到：返回 true 并记下（调用方去报 `cc.reply.got {fids, sync}`）。
        mutating func claimAnnounce(me: String) -> Bool {
            guard announcedFor != me else { return false }
            announcedFor = me
            return true
        }

        /// 按键走哪条路（`CCPlaySync.route`）。
        func route(now: Double) -> Route { CCPlaySync.route(synced: synced, legacy: probe.legacy(now: now)) }

        /// 按键时拿哪份状态换算 RPC：收到过就用它，没有就用最近的远程进度凑一份（照样发 RPC）。
        func commandState(fallback v: RemoteView) -> State { state ?? CCPlaySync.fallbackState(v) }

        private mutating func take(_ s: State) -> Took {
            guard CCPlaySync.accept(s, over: state) else { return .stale }
            state = s
            return .accepted(s)
        }
    }

    /// 连上后报一遍本机有哪些段（`cc.reply.got {fids, sync}`）：identity 每次连接都换，不报的话服务端以为这台没文件。
    static func inventoryPayload(_ fids: [String]) -> String {
        let obj: [String: Any] = ["fids": Array(fids.sorted().prefix(100)), "sync": true]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
