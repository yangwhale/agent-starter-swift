import Foundation

/// 回复语音「本地按序播放」的**纯逻辑**（服务端 `cc.reply.turn` / `cc.reply.stop`，2026-12-14）。
/// **只依赖 Foundation，离线可测**（`Tests/CCReplyQueueRulesTests.swift`）。界面 / 播放器那一半在 `CCReplyQueue`。
///
/// ## 为什么要这一套
///
/// Chris 12-14 17:22：「后面排着的那些，语音生成好了就可以把离线音频推过来，这样往后播放就全是本地流量。
/// 万一信号不好，也全都能规避。」17:26：「当前要播的这一段，用直播流以最快速度发出去，这一点毫无疑问。」
///
/// 服务端（CloseCrab `discord_voice_sidecar._play_job`）现在每段一合成完就把完整音频推过来（`cc.reply-audio`，
/// 带 `pre=1`），App 写完盘回 RPC `cc.reply.got`。服务端仍然**串行**决定顺序，轮到一段时发 `cc.reply.turn`：
///
///     {"v":1,"fid":"1a27375d56c","seq":1765700000123,"mode":"local"}
///
/// - `local`：房间里每台 App 都回过 got —— 服务端这一路不推流，**App 播本地文件**，播完回 RPC `cc.reply.done`。
/// - `live`：还在合成 / 有老 App —— 照旧听直播流，App 什么都不用做。
/// - `none`：这段合成失败、没有语音，跳过。
/// - `skip`（2026-12-14 22:49）：这段不播了 —— 用户跳过，或者暂停着发了新消息、旧的排队段作废。整段音频照样在本地，
///   气泡上点播放能听；「待播」撤掉。
/// - 带 `"paused": true`：用户暂停着（两段之间按的暂停），这段装好先停在 0 秒，等继续 / 跳过。
///
/// 打断（新一轮输入 / 「停」）服务端发 `cc.reply.stop {"v":1,"seq":…}`：App 停掉本地播放、丢掉排着的段。
///
/// ## 这里的规则
///
/// - 按 `seq` 排（服务端的序号从启动时的毫秒时间起跳，重启后也只增不减），同 fid 不重复排。
/// - 一次只放一段；本地播放器正在出声（用户自己点的重播也算）就等它停。
/// - 轮到的那段**本地还没有文件就等**（服务端只在收到 got 后才说 local，所以正常不会发生；
///   App 被杀重装之类的极端情况兜个底），等满 `fileWait` 还没有就放弃这段、回 done 让服务端接着轮。
/// - 排了太久（`maxAge`，比如断线回来才收到的旧指令）没开始放的，丢掉、回 done。
/// - 打断：全部丢掉；正在放的由调用方停掉播放器。
nonisolated enum CCReplyQueueRules {
    static let turnTopic = "cc.reply.turn"
    static let stopTopic = "cc.reply.stop"
    static let rpcGot = "cc.reply.got"
    static let rpcDone = "cc.reply.done"
    /// 轮到了、本地却还没有文件：最多等这么久。
    static let fileWait: TimeInterval = 10
    /// 收到指令后这么久还没开始放：当它过期了。
    static let maxAge: TimeInterval = 120

    enum Mode: String { case local, live, none, skip }

    struct Turn: Equatable {
        let fid: String
        let seq: Int
        let mode: Mode
        /// 装好先停住（服务端说用户暂停着）。
        var paused = false
    }

    static func parseTurn(_ data: Data) -> Turn? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fid = obj["fid"] as? String, !fid.isEmpty,
              let raw = obj["mode"] as? String, let mode = Mode(rawValue: raw)
        else { return nil }
        let seq = (obj["seq"] as? NSNumber)?.intValue ?? 0
        return Turn(fid: fid, seq: seq, mode: mode, paused: (obj["paused"] as? Bool) == true)
    }

    /// `cc.reply.stop` 认得出来就返回它带的 seq（缺省 0）；不是 JSON 对象 nil。
    static func parseStop(_ data: Data) -> Int? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (obj["seq"] as? NSNumber)?.intValue ?? 0
    }

    /// RPC 入参：`{"fid":"…"}`。
    static func rpcPayload(fid: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["fid": fid])) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    enum Action: Equatable {
        /// 本地开始放这段（`CCLocalReplyPlayer.play`）。
        case play(String)
        /// 回服务端 `cc.reply.done`（播完 / 放弃）。
        case done(String)
        /// 停掉本地播放器（打断时正在放的那段）。
        case stopPlayer(String)
    }

    struct Item: Equatable {
        let fid: String
        let seq: Int
        let at: Date
    }

    struct Queue: Equatable {
        /// 排着、还没开始放的（按 seq 升序）。
        private(set) var pending: [Item] = []
        /// 正在放（含暂停）的那段。
        private(set) var current: Item?

        /// 收到一条 `cc.reply.turn`。只有 `local` 进队；`none` / `live` 要是排着同一个 fid 就撤掉（服务端改主意了）。
        mutating func receive(_ t: Turn, now: Date) {
            if t.mode != .local {
                pending.removeAll { $0.fid == t.fid }
                return
            }
            guard current?.fid != t.fid, !pending.contains(where: { $0.fid == t.fid }) else { return }
            let item = Item(fid: t.fid, seq: t.seq, at: now)
            let i = pending.firstIndex(where: { $0.seq > t.seq }) ?? pending.endIndex
            pending.insert(item, at: i)
        }

        /// 推进一步。
        /// - Parameters:
        ///   - playerBusy: 本地播放器此刻正在出声（不管放的是不是我们这段）。
        ///   - loaded: 本地播放器此刻装着的 fid（暂停中也算）；没装 nil。
        ///   - hasFile: 这段的完整音频本地有没有。
        mutating func step(now: Date, playerBusy: Bool, loaded: String?, hasFile: (String) -> Bool) -> [Action] {
            var out: [Action] = []
            // 正在放的那段已经不在播放器里了（播完 / 用户停掉 / 用户换去放别的）⇒ 这段结束。
            if let c = current {
                if loaded == c.fid { return out }          // 还在放或者暂停着：等（暂停 ＝ 整个队列停）
                current = nil
                out.append(.done(c.fid))
            }
            // 过期的、等文件等太久的，丢掉。
            while let head = pending.first {
                let age = now.timeIntervalSince(head.at)
                if age >= CCReplyQueueRules.maxAge {
                    pending.removeFirst()
                    out.append(.done(head.fid))
                    continue
                }
                if !hasFile(head.fid) {
                    if age >= CCReplyQueueRules.fileWait {
                        pending.removeFirst()
                        out.append(.done(head.fid))
                        continue
                    }
                    return out                              // 缺段：停在这儿等，不跳过
                }
                break
            }
            guard let head = pending.first, !playerBusy else { return out }
            pending.removeFirst()
            current = head
            out.append(.play(head.fid))
            return out
        }

        /// 服务端说这段不播了（`cc.reply.turn skip`，2026-12-14 22:49）：正在放（含停着）的就是它 ⇒ 停播放器、结束；
        /// 排着的同 fid 撤掉（`receive` 里做）。别的段不动。
        mutating func skip(_ fid: String) -> [Action] {
            pending.removeAll { $0.fid == fid }
            guard current?.fid == fid else { return [] }
            current = nil
            return [.stopPlayer(fid), .done(fid)]
        }

        /// 本地播放器没起来（文件坏了之类）：这段算结束。
        mutating func playFailed(_ fid: String) -> [Action] {
            guard current?.fid == fid else { return [] }
            current = nil
            return [.done(fid)]
        }

        /// 打断：全部丢掉。正在放的那段要停播放器。
        mutating func stop() -> [Action] {
            var out: [Action] = []
            if let c = current { out.append(.stopPlayer(c.fid)) }
            current = nil
            pending.removeAll()
            return out
        }

        var isEmpty: Bool { current == nil && pending.isEmpty }
    }
}
