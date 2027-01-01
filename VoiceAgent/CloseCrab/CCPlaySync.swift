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
/// ## 本机有文件就放本机（2026-12-18，Chris：「小方块出现以后，播放 / 暂停 / 重播都应该优先播本地文件」）
///
/// 服务端的 `mode` 是**房间级**的：只要有一台没文件（或者这段开始放时还在合成），就是 `live`。12-15 起 App 只看 `mode`，
/// 结果几乎每段回复（开始放时都在合成 ⇒ live）从头到尾都在听直播流 —— 文件到了、气泡上出了小方块，点暂停 / 继续 / ±10 / 重播
/// 改的也只是服务端那条流，信号一差就卡。12-09 那条「文件到了不自动切，**人点了才切**」后一半在 12-15 被丢了。
///
/// 现在按**每台设备**判（`reconcile` 的 `takeover`，账在 `Takeover`）：
/// - `mode == local`：照旧，每台放本地。
/// - `mode == live` 但**本机有这段的完整文件**，并且「接管」了这段：本机放本地文件、位置跟服务端状态走，
///   服务端推来的同一段直播流在本端拧到 0（`CCRoomSlot.liveSuppressed`）。没文件的设备照旧听流。
/// - 什么时候接管：**这段开始放时**本机已有文件；或者这段在放 / 停着时**有人按了键**（任何设备、飞书、口令 ——
///   状态出现跳变：暂停 ⇄ 继续、±N 秒、重播）而本机有文件；或者**本机按键**时有文件。
/// - 文件到了、没人按键：**不切**，接着听流（Chris 12-09 08:16「绝对不要自动切」—— 切点对不准会卡、回闪、跳一截）。
///
/// 本机按键（文件在本机时）**先动本地播放器**，再发 RPC（`predict` ＋ `Pending`）：多端同步只同步意图和位置，
/// 本机的暂停 / 继续不等网络。服务端那一版回来以后对上了就收下（`settle`），本机比服务端早动的那一截（最多 3 秒）不往回拨。
nonisolated enum CCPlaySync {
    static let topic = "cc.playback.state"
    /// RPC 方法名（`cc.playback.` 前缀由 `CCPlaybackRemote` 加）。
    static let rpcState = "state"
    /// 本地跟服务端位置差多少以内不管（仅用于显式跳转与暂停态对齐，连续播放中不再按漂移硬拉）。
    static let driftTolerance: Double = 0.3
    /// 服务端说放完了（idle），本地这段还剩不到这么多：让它自己放完，别把最后半个字切掉（2026-12-27 扩至 1.5s）。
    static let tailGrace: Double = 1.5
    /// 老服务端没带 `op` 字段时，同一段播放中至少跳这么多秒才算显式 seek / 同段重播（避开 0.5s 级的 reanchor 漂移）。
    static let legacyExplicitSeekThreshold: Double = 2.0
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
        /// 这次暂停是谁造成的：`ptt` ＝ 按住说话自动停的，`manual` ＝ 用户自己按的；没停着 / 老服务端是空（2026-12-22）。
        var pauseBy = ""
        /// 「搁置」的段 → 停在第几秒：手动暂停着又来了新消息，那段让路但不丢，点它的「继续」从原位置接着放（2026-12-22）。
        var shelved: [String: Double] = [:]
        /// 本版状态的操作来源（可选，2026-12-27 与服务端约定）：start / pause / resume / seek / end / queue / shelve / reanchor；老服务端为空。
        var op: String = ""

        var isLocal: Bool { mode == "local" }
        var isReanchor: Bool { op == "reanchor" }

        /// `f` 是搁置着的段（此刻不在放 / 停着）⇒ 停在第几秒。
        func shelvedAt(_ f: String?) -> Double? {
            guard let f, f != fid || st == .idle else { return nil }
            return shelved[f]
        }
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
                     queued: (o["queued"] as? NSNumber)?.intValue ?? 0,
                     pauseBy: o["pause_by"] as? String ?? "",
                     shelved: (o["shelved"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue },
                     op: o["op"] as? String ?? "")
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
        /// 本机加载文件的总长（秒，0 表示未知；服务端 idle 没带 dur 时用于 tailGrace 兜底）。
        var dur: Double = 0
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
    ///   - takeover: 这段本机已经接管（`Takeover.active`）：`live` 段本机有文件也放本地（2026-12-18，见类型注释）。
    ///   - tolerance: 跟服务端位置差多少以内不拨（仅用于显式跳转和暂停态对齐）。
    ///   - explicitSeek: 这次对齐是否来自显式跳转事件（±N 秒、同段重播）。为 false（每秒定时、服务端 reanchor、时钟漂移）时，
    ///     本地正在播同一段绝不触发 `seekLocal`，按本机 1.0x 独立顺滑播完（2026-12-27）。
    static func reconcile(_ s: State, local l: Local, hasFile: Bool, muted: Bool,
                          serverNow: Double, lead: Double = 0, takeover: Bool = false,
                          tolerance: Double = driftTolerance, explicitSeek: Bool = false) -> [Action] {
        let target = position(s, serverNow: serverNow) + max(0, lead)
        // local 段：每台放本地（没文件去取）。live 段：本机有文件、接管了这段 ⇒ 也放本地（没文件就听流，不取）。
        let localHere = s.isLocal || (takeover && hasFile)
        let wantLocal = localHere && s.st != .idle && !s.fid.isEmpty && !muted
        guard wantLocal else {
            guard l.fid != nil else { return [] }
            // 服务端按钟判完了、本机这段还剩不到 tailGrace（1.5s）：让它自然放完，别硬切尾巴。
            let effectiveDur = s.dur ?? (l.dur > 0 ? l.dur : nil)
            if s.st == .idle, l.fid == s.fid, l.playing, let d = effectiveDur, l.pos >= d - tailGrace { return [] }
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
            // 连续播放中不再因时钟漂移 / 服务端 reanchor 硬拉，只响应显式跳转（±N 秒、同段重播）。
            guard explicitSeek else { return [] }
            return abs(l.pos - target) > tolerance ? [.seekLocal(target)] : []
        case .paused:
            if l.playing { return [.pauseLocal(at: target)] }
            return abs(l.pos - target) > tolerance ? [.seekLocal(target)] : []
        case .idle:
            return []
        }
    }

    /// 这版新状态 `new`（从 `prev` 变来）是否属于应该拉动正在播放的本地播放头的显式跳转（±N 秒、同段重播）。
    static func isExplicitPlayingSeek(from prev: State?, to new: State, serverNow: Double) -> Bool {
        guard new.st == .playing else { return false }
        if !new.op.isEmpty {
            if new.op == "seek" { return true }
            if new.op == "start" { return prev?.fid == new.fid }
            return false
        }
        // 兼容老服务端（无 op 字段）：仅同一段播放中出现大幅跳变（≥ 2s，如 ±10s / 同段重播）才算显式跳转。
        guard let prev, prev.fid == new.fid, prev.st == .playing else { return false }
        return abs(position(prev, serverNow: serverNow) - position(new, serverNow: serverNow)) >= legacyExplicitSeekThreshold
    }

    // MARK: - 本机接管 live 段（2026-12-18）

    /// 两版状态之间是不是「有人按了键」：同一段（fid、seq 一样）里暂停 ⇄ 继续，或者位置跳了（±N 秒、重播当前段）。
    /// 正常往前走、补总长（`set_dur`）、队列变了（`set_queue`）、「下一段先停住」都不算。
    static let jumpThreshold: Double = 0.5

    static func isJump(from a: State, to b: State, serverNow: Double) -> Bool {
        guard a.fid == b.fid, a.seq == b.seq else { return false }
        if a.st != b.st { return true }
        if b.isReanchor { return false }
        return abs(position(a, serverNow: serverNow) - position(b, serverNow: serverNow)) > jumpThreshold
    }

    /// 这段开始放的那一版（`PlayState.start`：位置锚在 0；接着放搁置的段时锚在停的位置，2026-12-22）。
    static func isSegmentStart(from a: State?, to b: State) -> Bool {
        guard b.st != .idle, !b.fid.isEmpty else { return false }
        if let a, a.shelved[b.fid] != nil, b.shelved[b.fid] == nil { return true }
        guard b.pos <= 0.05 else { return false }
        guard let a else { return true }
        return a.fid != b.fid || a.seq != b.seq
    }

    /// 一个房间「本机接管了哪段 live」的账（`CCPlaySyncDriver` 每个房间一份）。按 fid 记：换段就作废。
    struct Takeover: Equatable {
        private(set) var fid: String?

        /// 收下新的一版（`prev` ＝ 之前手里那版，nil ＝ 这次连接第一版）。`hasFile` ＝ 本机有 `new.fid` 的完整文件。
        mutating func observe(prev: State?, new: State, hasFile: Bool, serverNow: Double) {
            if let f = fid, f != new.fid { fid = nil }
            guard hasFile, !new.fid.isEmpty, new.st != .idle, fid != new.fid else { return }
            // 开始放时本机就有文件：从 0 秒起就放本地，没有切换点。
            if isSegmentStart(from: prev, to: new) { fid = new.fid; return }
            // 在放 / 停着的这段有人按了键（任何设备、飞书、口令）：按键那一刻就是切换点 —— 12-09「人点了才切」。
            if let prev, isJump(from: prev, to: new, serverNow: serverNow) { fid = new.fid }
        }

        /// 本机按了这段的键、本机有文件。
        mutating func claim(_ f: String) { fid = f }

        /// 本机放不了（文件坏了 / 被删了）：交还直播流。
        mutating func release() { fid = nil }

        func active(_ s: State) -> Bool { fid != nil && fid == s.fid }
    }

    /// live 段本机接管着、服务端还在推同一段的流（给没文件的设备）：本端把 bot 那张嘴拧到 0，别两路一起响。
    /// 按服务端的钟这段已经放完（再多 `suppressTail` 秒，流比钟晚到的那一截也盖住）就还回来 ——
    /// 「放完了」那包推送在信号差时可能晚到，别把下一段直播的开头也压掉。
    static let suppressTail: Double = 0.3

    static func suppressLive(_ s: State, takeover: Bool, hasFile: Bool, muted: Bool, serverNow: Double) -> Bool {
        guard takeover, hasFile, !muted, !s.isLocal, s.st != .idle, !s.fid.isEmpty else { return false }
        if s.st == .playing, let d = s.dur, s.pos + max(0, serverNow - s.at) / 1000 >= d + suppressTail { return false }
        return true
    }

    // MARK: - 本机先动（2026-12-18）

    /// 按键时本机有文件：先按这一下的意思把状态往前推一步，本地播放器照它动，不等服务端回来（信号差也立刻响应）。
    /// 本机这一下动不了 / 不该先动（两段之间的暂停、取消「下一段先停住」）返回 nil —— 那就跟原来一样等服务端。
    static func predict(_ c: Command, _ s: State, serverNow: Double) -> State? {
        var p = s
        p.now = serverNow
        let cur = position(s, serverNow: serverNow)
        p.pos = cur
        p.at = serverNow
        switch c {
        case let .pause(f):
            guard s.st == .playing, f == nil || f == s.fid else { return nil }
            p.st = .paused
            p.op = "pause"
        case let .resume(f):
            if let f, let at = s.shelvedAt(f) {
                // 接着放搁置的段：跟重播别的段一样换过去，只是从停的位置起。
                if f != s.fid { p.dur = nil; p.mode = "" }
                p.fid = f
                p.seq = -1
                p.st = .playing
                p.pos = at
                p.hold = false
                p.shelved[f] = nil
                p.op = "start"
                return p
            }
            guard s.st == .paused, f == nil || f == s.fid else { return nil }
            p.st = .playing
            p.hold = false
            p.op = "resume"
        case let .seek(d):
            guard s.st != .idle else { return nil }
            var np = max(0, cur + d)
            if let du = s.dur, np >= du { np = du; p.st = .idle }
            p.pos = np
            p.op = p.st == .idle ? "end" : "seek"
        case let .replay(f):
            if f != s.fid || s.st == .idle {
                // 别的段（或放完了的这段）从头放：服务端会给新的 seq、重新定 mode；总长本机播放器装上后补（驱动里）。
                if f != s.fid { p.dur = nil; p.mode = "" }
                p.fid = f
                p.seq = -1
            }
            p.st = .playing
            p.pos = 0
            p.hold = false
            p.shelved[f] = nil
            p.op = "start"
        case let .skip(f):
            guard s.st != .idle, f == nil || f == s.fid else { return nil }
            p.st = .idle
            p.op = "end"
        case .stop:
            guard s.st != .idle else { return nil }
            p.st = .idle
            p.op = "end"
        }
        return p
    }

    /// 这条命令作用在哪段上（看本机有没有它的文件）。
    static func target(_ c: Command, _ s: State) -> String? {
        let f: String? = switch c {
        case let .pause(x), let .resume(x), let .skip(x): x ?? s.fid
        case let .replay(x): x
        case .seek, .stop: s.fid
        }
        return (f?.isEmpty ?? true) ? nil : f
    }

    /// 本机先动了、服务端那一版还没回来。
    struct Pending: Equatable {
        /// 本机按这一下推出来的状态（`predict`）。在它被服务端收下之前，本机按它对齐、界面按它画。
        var predicted: State
        /// 按键时手里服务端那版的版本号：只有比它新的才可能是这一下的结果。
        var baseVer: Int
        /// 按键的本机时刻（毫秒）。
        var pressedAt: Double
        /// RPC 回来了（成没成都算）。
        var rpcDone = false
        /// 按键时刻折算的服务端毫秒时间戳（用于离线兜底重连后过滤旧快照：只认 ver > pressedServerMs 的新操作）。
        var pressedServerMs: Double = 0
        /// 弱网/断网离线兜底：RPC 未发成时本机继续播完，不被旧快照回滚停播（2026-12-27）。
        var offlineFallback = false
    }

    /// 本机先动的那一截最多算几秒（信号再差也不让本机跟服务端差得更远）。
    static let maxSkew: Double = 3

    enum Settle: Equatable {
        /// 还没等到：接着按本机推的走。
        case keep
        /// 服务端那一版就是这一下（同段、同状态、位置差在按键到收到之间）：收下；本机早动的那 `skew` 秒以后不往回拨。
        case ours(skew: Double)
        /// RPC 已经回来、服务端却是别的样子（别人同时按了、服务端不认）：以服务端为准。
        case superseded
    }

    /// 收到服务端新的一版 `s`（本机时刻 `localNow`）时，本机先动的那一下算不算落定了。
    static func settle(_ p: Pending, by s: State, localNow: Double, serverNow: Double) -> Settle {
        if p.offlineFallback {
            // 弱网/断网离线兜底中：只采纳比本机操作更新（ver > baseVer 且 ver > pressedServerMs）的新操作，
            // 重连后补到的旧快照或服务端 reanchor 绝不把本地正在播的内容拉回去。
            guard s.ver > p.baseVer else { return .keep }
            if p.pressedServerMs > 0, Double(s.ver) <= p.pressedServerMs { return .keep }
            if s.isReanchor { return .keep }
            return .superseded
        }
        guard s.ver > p.baseVer else { return .keep }
        let elapsed = max(0, localNow - p.pressedAt) / 1000
        let q = p.predicted
        if s.fid == q.fid, s.st == q.st,
           abs(position(s, serverNow: serverNow) - position(q, serverNow: serverNow)) <= jumpThreshold + elapsed {
            return .ours(skew: min(elapsed, maxSkew))
        }
        return p.rpcDone ? .superseded : .keep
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

    /// 按住说话自动发的暂停 / 继续带的入参 `reason`（服务端 `playstate.PTT`，2026-12-22）。不带 ＝ 用户手动按的。
    static let reasonPTT = "ptt"

    /// 按住说话（`CCPTTPause`）的按下 / 松手换算成哪条命令。跟用户按键的差别：松手只负责把「停着的」放开，
    /// 按住期间已经停掉 / 放完了就什么都不做，不会变成从头重播。
    ///
    /// ⚠️ 状态里写着「手动停的」也照发：服务端先广播「停了」、紧接着才补记「按住说话停的」，中间那一包看着像手动 ——
    /// 本机据此不发的话松手就一直停着。该不该放由服务端裁决（手动停着它回 `ok:false`）。
    static func pttCommand(_ intent: CCPlaybackRules.Intent, _ s: State) -> Command? {
        guard case .resume = intent else { return command(intent, fid: nil, s) }
        switch s.st {
        case .paused: return .resume(s.fid.isEmpty ? nil : s.fid)
        case .playing: return nil
        case .idle: return s.hold ? .resume(nil) : nil
        }
    }

    /// 松手时本机要不要先动：状态写着手动停的（别的设备按了暂停）就等服务端裁决，免得先响一下又停。
    static func pttMayActEarly(_ c: Command, _ s: State) -> Bool {
        if case .resume = c { return s.pauseBy != "manual" }
        return true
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
                guard let f = fid ?? cur else { return nil }
                return s.shelvedAt(f) != nil ? .resume(f) : .replay(f)      // 搁置的段：从停的位置接着放
            }
        case .pause:
            switch s.st {
            case .playing: return .pause(cur)
            // 按住说话自动停着时用户明确按了暂停：发出去，服务端把这次暂停改记成手动（2026-12-22）
            case .paused: return s.pauseBy == reasonPTT ? .pause(cur) : nil
            case .idle: return .pause(nil)
            }
        case .resume:
            if let f = fid, s.shelvedAt(f) != nil { return .resume(f) }         // 搁置的段：从停的位置接着放（2026-12-22）
            if let f = fid, f != s.fid || s.st == .idle { return .replay(f) }   // 点的是别的段（或放完了）：从头放它
            switch s.st {
            case .paused: return .resume(cur)
            case .playing: return nil
            case .idle:
                if s.hold { return .resume(nil) }
                return cur.map { s.shelvedAt($0) != nil ? .resume($0) : .replay($0) }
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
    /// - `ptt`：按住说话自动发的，暂停 / 继续带 `reason:"ptt"`。
    /// - `skipScope`：可选 `"section"` 只跳过当前 1 节；默认 nil/空沿用服务端 `"turn"`（整轮跳过）。
    /// - `replayQueue`：可选后续连播 fid 列表（最多 16 个非空、去重、不含首项 fid）。
    static func rpc(_ c: Command, ptt: Bool = false, skipScope: String? = nil,
                    replayQueue: [String]? = nil) -> (method: String, payload: [String: Any]) {
        var r = plainRPC(c)
        if ptt, r.method == "pause" || r.method == "resume" { r.payload["reason"] = reasonPTT }
        if case .skip = c, let scope = skipScope, scope == "section" || scope == "turn" {
            r.payload["scope"] = scope
        }
        if case let .replay(head) = c {
            let clean = sanitizeReplayQueue(replayQueue, excluding: head)
            if !clean.isEmpty { r.payload["queue"] = clean }
        }
        return r
    }

    static let replayQueueMax = 16

    static func sanitizeReplayQueue(_ queue: [String]?, excluding head: String) -> [String] {
        guard let queue else { return [] }
        var seen: Set<String> = [head.trimmingCharacters(in: .whitespacesAndNewlines)]
        var out: [String] = []
        for raw in queue {
            let f = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !f.isEmpty, seen.insert(f).inserted else { continue }
            out.append(f)
            if out.count >= replayQueueMax { break }
        }
        return out
    }

    private static func plainRPC(_ c: Command) -> (method: String, payload: [String: Any]) {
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
        /// 搁置的段 → 停在第几秒（`State.shelved`）。
        var shelved: [String: Double] = [:]
    }

    static func remoteView(_ s: State, serverNow: Double) -> RemoteView {
        RemoteView(active: s.st != .idle && !s.fid.isEmpty, paused: s.st == .paused, fid: s.fid,
                   played: position(s, serverNow: serverNow), total: s.dur, queued: s.queued, shelved: s.shelved)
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
        /// 这条搁置着、停在第几秒：画「继续」＋「停在 0:23」。nil ＝ 没搁置。
        var shelvedAt: Double?
    }

    /// 「停在 0:23」（跟服务端 `playstate.shelf_label` 同一个写法）。
    static func shelfLabel(_ pos: Double) -> String {
        let t = max(0, Int(pos))
        return "停在 \(t / 60):" + (t % 60 < 10 ? "0" : "") + "\(t % 60)"
    }

    /// `fid` ＝ 这条气泡是哪段（nil ＝ 认不出的老记录，只有 `latest` 那条算当前段）。
    static func bubble(_ v: RemoteView, fid: String?, latest: Bool) -> Bubble {
        let current = v.active && (fid.map { $0 == v.fid } ?? latest)
        return Bubble(current: current, audible: current && !v.paused, canSeek: current,
                      played: current ? v.played : 0, total: current ? v.total : nil,
                      shelvedAt: current ? nil : fid.flatMap { v.shelved[$0] })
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
                     hold: false, queue: [], queued: v.queued, shelved: v.shelved)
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
