#if os(iOS) || os(macOS)
    import Foundation
    import SwiftUI

    // 第 0 步原型（设计稿 CloseCrab docs/app-chat-pipeline-design.md §6 第 0 步）。
    // 只在启动参数 `-ccSpike YES` 时出现，不连 LiveKit、不碰正式数据；验完就删或并进正式实现。
    //
    // 这一份是原型用的「仓库」：数据（`CCSpikeStore.Row`）按 id 存，对外只发细粒度的变化（插入在哪、改了哪一行、
    // 改的东西会不会变高度），由列表控制器决定什么时候提交成显示状态（两层模型，§4.3）。

    enum CCSpike {
        /// `-ccSpike YES`（Xcode scheme 的 Arguments，或 `devicectl … process launch -- -ccSpike YES`）。
        static var enabled: Bool { UserDefaults.standard.bool(forKey: "ccSpike") }
    }

    @MainActor
    final class CCSpikeStore {
        struct Row: Equatable {
            let id: String
            var mine: Bool
            var text: String
            var trev: Int
            var reactions: [String]
            var sending: Bool
            var ts: Double
            /// 服务端不变序号（原型里自己发：追加的行 ＝ 最后一行 ＋ 1000，补拉插中间的取前后两行之间，跟真实 oseq 一样有序不连续）。
            var oseq: Int = 0
        }

        enum Change: Equatable {
            /// 新行插在显示顺序的 `index` 处。
            case insert(id: String, index: Int)
            /// 已有行变了；`height` ＝ 会不会改高度（正文、表情）。
            case update(id: String, height: Bool)
        }

        private(set) var ids: [String] = []
        private(set) var rows: [String: Row] = [:]
        /// 每一批变化交给列表控制器（控制器自己按主线程回合合并）。
        var onChange: (([Change]) -> Void)?
        private var serial = 0
        private var lastOseq = 0
        private func nextOseq() -> Int { lastOseq += 1000; return lastOseq }
        var latestOseq: Int { lastOseq }
        private var clock: Double = 1_765_000_000

        func row(_ id: String) -> Row? { rows[id] }

        private func newID(_ prefix: String) -> String {
            serial += 1
            return "\(prefix)-\(serial)-\(UUID().uuidString.prefix(8).lowercased())"
        }

        // MARK: - 夹具：真实长度分布的 200 条（jarvis 房间最近 200 条的字数，正文合成，不放聊天原文）

        static let lengths: [Int] = [465, 152, 364, 413, 30, 41, 75, 1001, 487, 1001, 569, 44, 334, 1247, 1661, 209, 17, 128,
                                     19, 649, 627, 52, 15, 2, 161, 409, 110, 1001, 364, 133, 210, 139, 158, 1001, 810, 505,
                                     90, 1394, 112, 244, 752, 78, 258, 483, 68, 53, 832, 429, 504, 87, 735, 238, 43, 227, 382,
                                     57, 981, 664, 668, 50, 1080, 428, 140, 401, 108, 368, 1143, 742, 272, 49, 78, 536, 128,
                                     367, 42, 381, 123, 740, 209, 44, 57, 384, 137, 128, 41, 569, 81, 204, 216, 16, 335, 366,
                                     228, 279, 1001, 644, 110, 509, 629, 7, 217, 347, 47, 165, 204, 395, 212, 25, 451, 107,
                                     1, 21, 214, 278, 318, 587, 274, 188, 761, 213, 113, 791, 35, 509, 1001, 798, 96, 296,
                                     47, 232, 510, 691, 225, 25, 345, 82, 340, 32, 265, 14, 1001, 747, 364, 529, 302, 655,
                                     351, 665, 28, 5, 64, 373, 37, 364, 80, 204, 487, 1308, 40, 63, 110, 472, 138, 172, 11,
                                     1001, 223, 112, 930, 1001, 674, 294, 323, 170, 191, 1246, 1001, 482, 64, 744, 150, 313,
                                     515, 25, 141, 107, 131, 310, 15, 228, 90, 450, 65, 190, 333, 983, 1332, 25, 30, 674]

        static func synthText(_ n: Int, seed: Int) -> String {
            let cjk = Array("的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经")
            let words = ["TPU", "MaxText", "gmm_v2", "PR", "#7044", "FP8", "all-gather", "HBM", "kernel", "ok"]
            var s = ""
            var i = 0
            var rng = UInt64(truncatingIfNeeded: seed &* 2_654_435_761 &+ 1)
            func next() -> Int {
                rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Int(rng >> 33)
            }
            while s.count < n {
                i += 1
                if i % 60 == 0 { s.append("\n"); continue }
                if next() % 100 < 64 { s.append(cjk[next() % cjk.count]) } else { s += words[next() % words.count] + " " }
            }
            return String(s.prefix(max(1, n)))
        }

        /// 灌进 `count` 条（不发变化：控制器进房间时整份读）。
        func loadFixture(count: Int = 200) {
            ids = []
            rows = [:]
            for i in 0 ..< count {
                let n = Self.lengths[i % Self.lengths.count]
                let mine = i % 3 == 0
                let id = newID(mine ? "cca" : "ccr")
                clock += Double(20 + (i * 37) % 400)
                rows[id] = Row(id: id, mine: mine, text: Self.synthText(mine ? min(n, 120) : n, seed: i),
                               trev: 1, reactions: [], sending: false, ts: clock, oseq: nextOseq())
                ids.append(id)
            }
        }

        // MARK: - 事件（假服务端 / 本机发送）

        /// 本机发送：同步插到最后（S10），状态「待发」。
        @discardableResult
        func sendMine(_ text: String) -> String {
            let id = newID("cca")
            clock += 3
            rows[id] = Row(id: id, mine: true, text: text, trev: 1, reactions: [], sending: true, ts: clock, oseq: nextOseq())
            ids.append(id)
            onChange?([.insert(id: id, index: ids.count - 1)])
            return id
        }

        /// 回执：只改状态，不改高度（S2）。
        func ack(_ id: String) {
            guard var r = rows[id], r.sending else { return }
            r.sending = false
            rows[id] = r
            onChange?([.update(id: id, height: false)])
        }

        @discardableResult
        func botReply(_ text: String) -> String {
            let id = newID("ccr")
            clock += 5
            rows[id] = Row(id: id, mine: false, text: text, trev: 1, reactions: [], sending: false, ts: clock, oseq: nextOseq())
            ids.append(id)
            onChange?([.insert(id: id, index: ids.count - 1)])
            return id
        }

        /// 校准用：插一条但不发变化（由调用方自己按旧写法提交）。
        @discardableResult
        func botReplySilently(_ text: String) -> String {
            let id = newID("ccr")
            clock += 5
            rows[id] = Row(id: id, mine: false, text: text, trev: 1, reactions: [], sending: false, ts: clock, oseq: nextOseq())
            ids.append(id)
            return id
        }

        /// 回复变长（`trev` ＋1，会改高度）。
        func grow(_ id: String, by extra: String) {
            guard var r = rows[id] else { return }
            r.text += extra
            r.trev += 1
            rows[id] = r
            onChange?([.update(id: id, height: true)])
        }

        /// 加 / 撤一个表情（胶囊出现 / 消失会改高度）。
        func toggleReaction(_ id: String, _ e: String = "👍") {
            guard var r = rows[id] else { return }
            if let i = r.reactions.firstIndex(of: e) { r.reactions.remove(at: i) } else { r.reactions.append(e) }
            rows[id] = r
            onChange?([.update(id: id, height: true)])
        }

        /// 断线补拉往中间插 `count` 条（插在 `beforeIndex` 前面），一批发出。
        func insertMiddle(count: Int, beforeIndex: Int) {
            var changes: [Change] = []
            var at = max(0, min(beforeIndex, ids.count))
            let baseTs = at > 0 ? (rows[ids[at - 1]]?.ts ?? clock) : clock - 10_000
            for k in 0 ..< count {
                let id = newID("ccr")
                let prevO = at > 0 ? (rows[ids[at - 1]]?.oseq ?? 0) : 0
                rows[id] = Row(id: id, mine: false, text: Self.synthText(80 + 37 * k, seed: 9000 + k), trev: 1,
                               reactions: [], sending: false, ts: baseTs + Double(k + 1), oseq: prevO + 1)
                ids.insert(id, at: at)
                changes.append(.insert(id: id, index: at))
                at += 1
            }
            onChange?(changes)
        }

        func index(of id: String) -> Int? { ids.firstIndex(of: id) }
    }
#endif
