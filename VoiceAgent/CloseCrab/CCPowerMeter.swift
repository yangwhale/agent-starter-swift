import Foundation
#if os(iOS)
    import AVFAudio
    import LiveKit
    import UIKit
#endif

/// 耗电对照测试的计数器（2026-12-19）：每个房间发出去的 RPC 数（按方法）。
///
/// 全平台编（RPC 调用点 Mac 上也编），但**只有 `-ccPowerTest YES` 时才记**，平时 `rpc()` 第一行就返回。
/// 只加计数、不改行为。挂了计数的是后台可能自己发起的那几处（探活、补拉、播放进度 / 状态、
/// 收到回复的确认、`cc.attention`、聊天页的 `cc.*`）；附件、表情、历史音频这些只有用户点了才发的没挂。
nonisolated enum CCPowerCount {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var rpcs: [String: [String: Int]] = [:]

    static func rpc(_ room: String, _ method: String) {
        guard CCPowerTest.current.enabled else { return }
        lock.lock()
        rpcs[room, default: [:]][method, default: 0] += 1
        lock.unlock()
    }

    /// 取走并清零（打点那一刻调）。
    static func drainRPCs() -> [String: [String: Int]] {
        lock.lock()
        defer { lock.unlock() }
        let out = rpcs
        rpcs = [:]
        return out
    }
}

#if os(iOS)

    /// 耗电对照测试的每分钟打点（`-ccPowerTest YES` 才启动；只记数，不改任何行为）。
    ///
    /// 每 60 秒往 `Documents/power-meter-<tag>.jsonl` 追加一行 JSON，`UITests/run-power-ab.sh` 跑完用
    /// `devicectl device copy from` 拉回去。每行是**上一行以来的增量**：
    ///
    /// | 字段 | 来源 | 说明 |
    /// |---|---|---|
    /// | `dt` | 墙上时钟 | 距上一行的秒数。App 被挂起时定时器不走，下一行的 `dt` 会远大于 60 —— 那段空档本身就是「被挂起了」的证据 |
    /// | `cpu_ms` | `getrusage(RUSAGE_SELF)` | 本进程用户态＋内核态 CPU 毫秒（全部线程，含 WebRTC） |
    /// | `wk_int` / `wk_idle` | `task_info(TASK_POWER_INFO)` | 本进程的中断唤醒数 / 「把 CPU 从空闲里叫醒」的唤醒数（后者最费电） |
    /// | `main_wake` | 主 runloop 观察者（`afterWaiting`） | 主线程从睡眠里醒来的次数 |
    /// | `if_*` | `getifaddrs` | **整机**网卡字节 / 包数增量（`en*` ＝ Wi-Fi，`pdp_ip*` ＝ 蜂窝），不是本 App 独占 |
    /// | `rooms[].data_n` / `data_b` | 每房间一个 `RoomDelegate` | 收到的数据包（`didReceiveData`，所有 topic）条数 / 字节 |
    /// | `rooms[].rpc` | `CCPowerCount` | 发出去的 RPC 数，按方法 |
    /// | `rooms[].state` / `remotes` | 打点那一刻 | 连接状态、远端参与者数 |
    ///
    /// ⚠️ 打点本身每分钟醒一次（一个 `Task.sleep` ＋ 一次小文件追加），这一次唤醒会算进 `main_wake` / `wk_idle`，
    /// 各场景一样，对比时抵掉。
    @MainActor
    final class CCPowerMeter {
        static let shared = CCPowerMeter()

        private weak var rooms: CCRooms?
        private var loop: Task<Void, Never>?
        private var delegates: [String: (id: ObjectIdentifier, d: DataCounter)] = [:]
        private var mainObserver: CFRunLoopObserver?
        private let mainWakes = Counter()
        private var last: Sample?
        private var file: URL?
        /// 仅在 `-ccPowerAudioOnly YES`（0 房间但音频引擎开着对照）下启用，平时恒为 nil。
        private var audioOnlyEngine: AVAudioEngine?
        private var audioOnlyPlayer: AVAudioPlayerNode?

        private init() {}

        // MARK: - 接线

        /// App 启动时调（`VoiceAgentApp.init`）。没开 `-ccPowerTest` 时什么都不做。
        func startIfEnabled(rooms: CCRooms) {
            let c = CCPowerTest.current
            guard c.enabled, loop == nil else { return }
            self.rooms = rooms
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            file = docs.appendingPathComponent("power-meter-\(c.tag).jsonl")
            installMainObserver()
            if c.audioOnly { startAudioOnlyEngine() }
            write(["event": "start", "tag": c.tag, "rooms_spec": c.rooms ?? "-", "idle_min": c.idleMinutes ?? -1,
                   "dual_pc": c.dualPC, "mute_spec": c.mute ?? "-",
                   "headset_override": c.headsetControl.map { $0 ? "on" : "off" } ?? "-",
                   "audio_only": c.audioOnly, "no_vp": c.noVP, "ptt_mode": CCPTTAudioRules.current.rawValue, "audio": audioSnapshot(),
                   "persisted": CCStore.persistedSnapshot()])
            last = Sample.now(mainWakes: mainWakes.value)
            loop = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    self?.tick()
                }
            }
            print("[CCPowerMeter] 耗电打点开始：\(file?.lastPathComponent ?? "-")")
        }

        /// 每个房间挂一次（`CCRoomSlot.init`）。槽位重建换了 Room 对象就挂到新的上。
        func register(room: Room, name: String) {
            guard CCPowerTest.current.enabled else { return }
            if delegates[name]?.id == ObjectIdentifier(room) { return }
            let d = DataCounter()
            delegates[name] = (ObjectIdentifier(room), d)
            room.add(delegate: d)
        }

        /// 场景切换等事件立刻记一行（不等整分钟）。
        func mark(_ event: String) {
            guard CCPowerTest.current.enabled else { return }
            write(["event": event])
        }

        // MARK: - 打点

        private func tick() {
            let now = Sample.now(mainWakes: mainWakes.value)
            guard let prev = last else { last = now; return }
            last = now
            var roomRows: [[String: Any]] = []
            let rpcs = CCPowerCount.drainRPCs()
            for slot in rooms?.slots ?? [] {
                let r = slot.session.room
                let (n, b) = delegates[slot.name]?.d.drain() ?? (0, 0)
                roomRows.append([
                    "name": slot.name,
                    "state": "\(r.connectionState)",
                    "remotes": r.remoteParticipants.count,
                    "data_n": n, "data_b": b,
                    "rpc": rpcs[slot.name] ?? [:],
                ])
            }
            var row: [String: Any] = [
                "event": "tick",
                "dt": Int(now.wall.timeIntervalSince(prev.wall).rounded()),
                "app": appState,
                "asleep": CCIdleSleep.shared.asleep,
                "cpu_ms": (now.cpuUs - prev.cpuUs) / 1000,
                "wk_int": now.wakeInt &- prev.wakeInt,
                "wk_idle": now.wakeIdle &- prev.wakeIdle,
                "main_wake": now.mainWakes &- prev.mainWakes,
                "connected": (rooms?.slots ?? []).filter { $0.session.isConnected }.count,
                "slots": rooms?.slots.count ?? 0,
                "muted": CCStore.mutedRooms.sorted(),
                "audio": audioSnapshot(),
                "rooms": roomRows,
            ]
            for (k, v) in now.ifaces {
                let p = prev.ifaces[k] ?? IfCount()
                row["if_\(k)"] = ["ib": v.ib &- p.ib, "ob": v.ob &- p.ob, "ip": v.ip &- p.ip, "op": v.op &- p.op]
            }
            // 别的房间（槽位已经没了）还有残留 RPC 计数也记下，不丢
            let orphan = rpcs.filter { k, _ in !(rooms?.slots ?? []).contains { $0.name == k } }
            if !orphan.isEmpty { row["rpc_other"] = orphan }
            write(row)
        }

        private func audioSnapshot() -> [String: Any] {
            let am = AudioManager.shared
            let sess = AVAudioSession.sharedInstance()
            let flags = CCAudioSessionPolicy.shared.engineFlags
            return [
                "engine_running": am.isEngineRunning,
                "playout": flags?.playout as Any? ?? NSNull(),
                "recording": flags?.recording as Any? ?? NSNull(),
                "vp_enabled": am.isVoiceProcessingEnabled,
                "vp_bypassed": am.isVoiceProcessingBypassed,
                "vp_state": "\(am.platformVoiceProcessingState)",
                "proc_state": "\(am.audioProcessingState)",
                "rec_prepared": am.isRecordingAlwaysPreparedMode,
                "avail": "\(am.engineAvailability)",
                "sess_cat": sess.category.rawValue,
                "sess_mode": sess.mode.rawValue,
                "sess_opts": sess.categoryOptions.rawValue,
                "other_audio": sess.isOtherAudioPlaying,
                "bg_mic_running": CCBackgroundMic.shared.isRunning,
                "bg_mic_armed": CCBackgroundMic.shared.isArmed,
                "headset_store": CCStore.headsetControl,
                "headset_policy": CCAudioSessionPolicy.shared.headsetControl,
                "policy_capturing": CCAudioSessionPolicy.shared.isCapturing,
                "policy_applied": CCAudioSessionPolicy.shared.lastApplied,
                "audio_only_running": audioOnlyEngine?.isRunning ?? false,
            ]
        }

        private func startAudioOnlyEngine() {
            let sess = AVAudioSession.sharedInstance()
            try? sess.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? sess.setActive(true)
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            engine.connect(player, to: engine.mainMixerNode, format: fmt)
            do {
                try engine.start()
                if let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 48_000) {
                    buf.frameLength = 48_000
                    player.scheduleBuffer(buf, at: nil, options: .loops)
                    player.play()
                }
                audioOnlyEngine = engine
                audioOnlyPlayer = player
            } catch {
                print("[CCPowerMeter] audioOnly 引擎启动失败：\(error.localizedDescription)")
            }
        }

        private var appState: String {
            switch UIApplication.shared.applicationState {
            case .active: "active"
            case .inactive: "inactive"
            case .background: "background"
            @unknown default: "unknown"
            }
        }

        private func write(_ obj: [String: Any]) {
            guard let file else { return }
            var o = obj
            o["ts"] = ISO8601DateFormatter().string(from: Date())
            guard JSONSerialization.isValidJSONObject(o),
                  var data = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
            else { return }
            data.append(0x0A)
            if let h = try? FileHandle(forWritingTo: file) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
            } else {
                try? data.write(to: file)
            }
        }

        private func installMainObserver() {
            let counter = mainWakes
            let obs = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.afterWaiting.rawValue,
                                                         true, 0) { _, _ in counter.add() }
            if let obs { CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes) }
            mainObserver = obs
        }

        // MARK: - 采样

        private struct IfCount { var ib: UInt64 = 0, ob: UInt64 = 0, ip: UInt64 = 0, op: UInt64 = 0 }

        private struct Sample {
            var wall: Date
            var cpuUs: Int64
            var wakeInt: UInt64
            var wakeIdle: UInt64
            var mainWakes: UInt64
            var ifaces: [String: IfCount]

            static func now(mainWakes: UInt64) -> Sample {
                var ru = rusage()
                getrusage(RUSAGE_SELF, &ru)
                let cpu = Int64(ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) * 1_000_000
                    + Int64(ru.ru_utime.tv_usec + ru.ru_stime.tv_usec)
                let wk = CCPowerMach.wakeups()   // task_info 单放在 CCPowerMach.swift（Swift 6 并发检查，见那边注释）
                return Sample(wall: Date(), cpuUs: cpu,
                              wakeInt: wk?.interrupt ?? 0,
                              wakeIdle: wk?.platformIdle ?? 0,
                              mainWakes: mainWakes, ifaces: interfaces())
            }

            /// 按前缀合并：`wifi` ＝ en*，`cell` ＝ pdp_ip*。if_data 的计数是 32 位，会回绕 —— 差分用 `&-`，一分钟内不至于绕一圈。
            static func interfaces() -> [String: IfCount] {
                var out: [String: IfCount] = [:]
                var head: UnsafeMutablePointer<ifaddrs>?
                guard getifaddrs(&head) == 0, let first = head else { return out }
                defer { freeifaddrs(head) }
                var p: UnsafeMutablePointer<ifaddrs>? = first
                while let cur = p {
                    defer { p = cur.pointee.ifa_next }
                    guard let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                          let raw = cur.pointee.ifa_data else { continue }
                    let name = String(cString: cur.pointee.ifa_name)
                    let key = name.hasPrefix("en") ? "wifi" : name.hasPrefix("pdp_ip") ? "cell" : nil
                    guard let key else { continue }
                    let d = raw.assumingMemoryBound(to: if_data.self).pointee
                    var c = out[key] ?? IfCount()
                    c.ib &+= UInt64(d.ifi_ibytes); c.ob &+= UInt64(d.ifi_obytes)
                    c.ip &+= UInt64(d.ifi_ipackets); c.op &+= UInt64(d.ifi_opackets)
                    out[key] = c
                }
                return out
            }
        }

        /// 线程安全的计数（runloop 观察者在主线程回调，打点也在主线程；留着锁是防以后有人挪地方）。
        nonisolated private final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var n: UInt64 = 0
            var value: UInt64 { lock.lock(); defer { lock.unlock() }; return n }
            func add() { lock.lock(); n &+= 1; lock.unlock() }
        }

        /// 每房间一个：只数收到的数据包，不看内容。
        /// ⚠️ 参数类型写全 `LiveKit.Room`（`tools/check-room-delegates.py`；RoomDelegate 方法全是可选的，类型对不上 SDK 不会调）。
        nonisolated private final class DataCounter: NSObject, RoomDelegate, @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            private var bytes = 0

            func drain() -> (Int, Int) {
                lock.lock()
                defer { lock.unlock() }
                let r = (n, bytes)
                n = 0
                bytes = 0
                return r
            }

            nonisolated func room(_ room: LiveKit.Room, participant: RemoteParticipant?,
                                  didReceiveData data: Data, forTopic topic: String,
                                  encryptionType: EncryptionType) {
                lock.lock()
                n += 1
                bytes += data.count
                lock.unlock()
            }
        }
    }

#endif
