import Foundation

/// 每条 bot 回复的附加信息（服务端数据包 `cc.reply.meta`，2026-12-14）的**纯逻辑**。
/// **只依赖 Foundation，离线可测**（`Tests/CCReplyMetaTests.swift`）。
///
/// ## 为什么要这一包
///
/// Chris 12-14 15:35 两条：
/// 1.「前面的子任务不跑完，后面那几个任务的回复也出不来 …… 声音归声音，文字归文字」——
///    服务端原来要等这段 TTS 开播才发回复文字，前面一段 TTS 卡了 258 秒，后面五条回复跟着压住。
///    现在服务端在播放器**收下**这段的那一刻就发文字，声音照旧排队；这一包的 `queued` 告诉 App
///    这段声音还在排队，气泡上的播放控制先画成「待播」。
/// 2.「后面执行的任务会把前面任务的显示弄没，连按钮都不见了」—— 回复属于哪一轮原来全靠到达先后猜
///    （`CCTurnSteps.assign`），回复一晚到就落进下一轮的窗。这一包的 `log` 明说这条回复属于哪一轮。
///
/// App 读不到 `lk.transcription` 的 attributes（SDK 的 `session.messages` 只有 id / 时间 / 文字），
/// 所以服务端另发这一包（reliable），先于文字发出；两路先后到都行，这里按 fid 存。
///
/// ## 格式（逐字对齐 CloseCrab `voice/livekit_out.py` 的 `reply_meta_payload`）
///
///     {"v":1,"fid":"1a27375d56c","queued":true,"log":"ClQV3J91QRgkzPhNA3YD"}
///
/// - `log` 缺 ＝ 服务端不知道（老调用方）⇒ 照老规则猜；`""` ＝ 明说不属于任何一轮（后台子 agent 的回报）。
/// - 断线回来补拉的行（`cc.history`）也带 `log`（影子行里存着），走同一个账本。
nonisolated enum CCReplyMeta {
    static let topic = "cc.reply.meta"
    /// 账本最多记多少条（fid → log）。聊天页一次最多几百条回复，留 400 足够。
    static let keep = 400
    /// 「待播」最多挂多久：服务端排着的那段要是被丢了（打断、合成失败），别一直挂着。
    static let pendingMax: TimeInterval = 600

    struct Packet: Equatable {
        let fid: String
        /// nil ＝ 服务端没说；"" ＝ 明说不属于任何一轮。
        let log: String?
        let queued: Bool
    }

    static func parse(_ data: Data) -> Packet? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fid = obj["fid"] as? String, !fid.isEmpty
        else { return nil }
        return Packet(fid: fid, log: obj["log"] as? String, queued: obj["queued"] as? Bool ?? false)
    }

    /// 回复行 id（`ccr-<fid>`）→ fid；别的前缀 nil。跟 `ChatView.fid(of:)` 同一条规则。
    static func fid(lineID: String) -> String? {
        lineID.hasPrefix("ccr-") ? String(lineID.dropFirst(4)) : nil
    }

    /// fid → log 的账本：按先后只留最近 `keep` 条，同一个 fid 后到的覆盖（不挪位置）。
    struct Book: Codable, Equatable {
        var logs: [String: String] = [:]
        var order: [String] = []

        mutating func note(fid: String, log: String) {
            if logs[fid] == nil { order.append(fid) }
            logs[fid] = log
            if order.count > CCReplyMeta.keep {
                for f in order.prefix(order.count - CCReplyMeta.keep) { logs[f] = nil }
                order.removeFirst(order.count - CCReplyMeta.keep)
            }
        }

        /// 给 `CCTurnSteps.assign(explicit:)` 用：回复行 id → 日志 id（只给账本里有的）。
        func explicit(lineIDs: [String]) -> [String: String] {
            var out: [String: String] = [:]
            for id in lineIDs {
                if let f = CCReplyMeta.fid(lineID: id), let log = logs[f] { out[id] = log }
            }
            return out
        }
    }

    /// 这条回复的声音是不是还在排队（播放控制画「待播」）。
    ///
    /// - 服务端没说它排着（`queuedAt` 里没有）⇒ 不是；
    /// - 本地已经有它的完整音频（`cc.reply-audio` 到了 ＝ 合成完了）⇒ 不是；
    /// - 服务端此刻在放的就是它 ⇒ 不是；
    /// - 比它**后**排进去的某一段已经在放 / 已经有音频了 ⇒ 它肯定轮过了（服务端严格按先后念）⇒ 不是；
    /// - 排了超过 `pendingMax` ⇒ 当它被丢了，不是（时钟倒退也不算排着）。
    static func isPending(fid: String, queuedAt: [String: Date], now: Date, currentFid: String,
                          hasLocal: (String) -> Bool) -> Bool {
        guard let at = queuedAt[fid] else { return false }
        let age = now.timeIntervalSince(at)
        guard age >= 0, age < pendingMax else { return false }
        if hasLocal(fid) || fid == currentFid { return false }
        for (other, t) in queuedAt where other != fid && t > at {
            if other == currentFid || hasLocal(other) { return false }
        }
        return true
    }
}
