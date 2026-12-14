// 回复语音本地按序播放（`CCReplyQueueRules`，服务端 `cc.reply.turn` / `cc.reply.stop`，2026-12-14）。
//
// 起因（Chris 12-14 17:22）：「后面排着的那些，语音生成好了就可以把离线音频推过来，这样往后播放就全是本地流量。」
// 17:26：「当前要播的这一段，用直播流以最快速度发出去。」—— 服务端串行定顺序，轮到的段本地有完整音频就说 local。
//
// 要钉住的：
//   ① 解析：样本照服务端 `reply_turn_payload` 的紧凑 JSON 抄；三种 mode；缺字段 / 不认识的 mode 不认
//   ② 按序号排队：乱序到达按 seq 放、同 fid 不重复、只有 local 进队、none / live 撤掉排着的同 fid
//   ③ 一次一段：播放器在出声就等；正在放的那段暂停着也等；不在播放器里了 ＝ 结束、回 done
//   ④ 缺段时等待：本地还没文件就停在那儿（不跳过、后面的也不先放），文件到了接着放；等满 10 秒放弃、回 done
//   ⑤ 失败跳过：mode none 不放；播放器起不来回 done 接着下一段
//   ⑥ 打断后清空：排着的全丢、正在放的停播放器
//   ⑦ 过期：排了 120 秒没开始的丢掉
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCReplyQueueRules.swift /tmp/swtest/
//   cp Tests/CCReplyQueueRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCReplyQueueRules.swift main.swift -o t && ./t'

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

typealias R = CCReplyQueueRules
let t0 = Date(timeIntervalSince1970: 1_765_700_000)
func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
func turn(_ fid: String, _ seq: Int, _ mode: R.Mode = .local) -> R.Turn { R.Turn(fid: fid, seq: seq, mode: mode) }

// ① 解析
do {
    // 照 CloseCrab `json.dumps(reply_turn_payload(...), separators=(",", ":"))` 抄
    let s = #"{"v":1,"fid":"1a27375d56c","seq":1765700000123,"mode":"local"}"#
    check("解析 local", R.parseTurn(Data(s.utf8)) == R.Turn(fid: "1a27375d56c", seq: 1765700000123, mode: .local))
    check("解析 live", R.parseTurn(Data(#"{"v":1,"fid":"a","seq":2,"mode":"live"}"#.utf8))?.mode == .live)
    check("解析 none", R.parseTurn(Data(#"{"v":1,"fid":"a","seq":2,"mode":"none"}"#.utf8))?.mode == R.Mode.none)
    check("解析 skip（12-14 22:49）", R.parseTurn(Data(#"{"v":1,"fid":"a","seq":2,"mode":"skip"}"#.utf8))?.mode == .skip)
    check("解析 paused", R.parseTurn(Data(#"{"v":1,"fid":"a","seq":2,"mode":"local","paused":true}"#.utf8))?.paused == true)
    check("不带 paused ＝ 不停", R.parseTurn(Data(#"{"v":1,"fid":"a","seq":2,"mode":"local"}"#.utf8))?.paused == false)
    check("不认识的 mode 不认", R.parseTurn(Data(#"{"v":1,"fid":"a","seq":2,"mode":"later"}"#.utf8)) == nil)
    check("没 fid 不认", R.parseTurn(Data(#"{"v":1,"seq":2,"mode":"local"}"#.utf8)) == nil)
    check("空 fid 不认", R.parseTurn(Data(#"{"v":1,"fid":"","seq":2,"mode":"local"}"#.utf8)) == nil)
    check("不是 JSON 不认", R.parseTurn(Data("x".utf8)) == nil)
    check("缺 seq 当 0", R.parseTurn(Data(#"{"fid":"a","mode":"local"}"#.utf8))?.seq == 0)
    check("stop 带 seq", R.parseStop(Data(#"{"v":1,"seq":1765700000999}"#.utf8)) == 1765700000999)
    check("stop 缺 seq 也认", R.parseStop(Data(#"{"v":1}"#.utf8)) == 0)
    check("stop 不是 JSON 不认", R.parseStop(Data("[1]".utf8)) == nil)
    check("topic / RPC 名跟服务端逐字对齐",
          R.turnTopic == "cc.reply.turn" && R.stopTopic == "cc.reply.stop"
            && R.rpcGot == "cc.reply.got" && R.rpcDone == "cc.reply.done")
    let p = R.rpcPayload(fid: "f1")
    check("RPC 入参 {fid}", (try? JSONSerialization.jsonObject(with: Data(p.utf8)) as? [String: String]) == ["fid": "f1"], p)
}

// ② 按序号排队
do {
    var q = R.Queue()
    q.receive(turn("c", 3), now: at(0))
    q.receive(turn("a", 1), now: at(0))
    q.receive(turn("b", 2), now: at(0))
    q.receive(turn("a", 1), now: at(0))
    check("乱序到达按 seq 排、同 fid 不重复", q.pending.map(\.fid) == ["a", "b", "c"], "\(q.pending.map(\.fid))")
    q.receive(turn("d", 4, .live), now: at(0))
    q.receive(turn("e", 5, .none), now: at(0))
    check("live / none 不进队", q.pending.map(\.fid) == ["a", "b", "c"])
    q.receive(turn("b", 2, .none), now: at(0))
    check("none 撤掉排着的同 fid", q.pending.map(\.fid) == ["a", "c"])
}

// ③ 一次一段、播完才下一段
do {
    var q = R.Queue()
    let all: (String) -> Bool = { _ in true }
    q.receive(turn("a", 1), now: at(0))
    q.receive(turn("b", 2), now: at(0))
    check("空闲 → 放第一段", q.step(now: at(0), playerBusy: false, loaded: nil, hasFile: all) == [.play("a")])
    check("第一段在放 → 不放第二段", q.step(now: at(1), playerBusy: true, loaded: "a", hasFile: all) == [])
    check("第一段暂停着 → 也等（暂停就是整个队列停）",
          q.step(now: at(2), playerBusy: false, loaded: "a", hasFile: all) == [])
    check("第一段放完（不在播放器里了）→ 回 done 并放第二段",
          q.step(now: at(3), playerBusy: false, loaded: nil, hasFile: all) == [.done("a"), .play("b")])
    check("第二段放完 → 回 done，队列空",
          q.step(now: at(4), playerBusy: false, loaded: nil, hasFile: all) == [.done("b")] && q.isEmpty)
}
do {
    var q = R.Queue()
    q.receive(turn("a", 1), now: at(0))
    check("播放器在放别的（用户自己点的重播）→ 等",
          q.step(now: at(0), playerBusy: true, loaded: "old", hasFile: { _ in true }) == [])
    check("别的停在暂停 → 不等它，直接放（新回复不被一个忘了的暂停卡住）",
          q.step(now: at(1), playerBusy: false, loaded: "old", hasFile: { _ in true }) == [.play("a")])
    check("用户换去放别的 ＝ 我们这段结束",
          q.step(now: at(2), playerBusy: true, loaded: "old", hasFile: { _ in true }) == [.done("a")])
}

// ④ 缺段时等待
do {
    var q = R.Queue()
    var have: Set<String> = ["b"]
    q.receive(turn("a", 1), now: at(0))
    q.receive(turn("b", 2), now: at(0))
    check("第一段还没文件 → 停在那儿，第二段有也不先放",
          q.step(now: at(1), playerBusy: false, loaded: nil, hasFile: { have.contains($0) }) == [])
    check("9.9 秒还在等", q.step(now: at(9.9), playerBusy: false, loaded: nil, hasFile: { have.contains($0) }) == [])
    have.insert("a")
    check("文件到了接着放第一段",
          q.step(now: at(9.95), playerBusy: false, loaded: nil, hasFile: { have.contains($0) }) == [.play("a")])
}
do {
    var q = R.Queue()
    q.receive(turn("a", 1), now: at(0))
    q.receive(turn("b", 2), now: at(0))
    check("等满 10 秒（左闭）放弃这段、回 done、放下一段",
          q.step(now: at(10), playerBusy: false, loaded: nil, hasFile: { $0 == "b" }) == [.done("a"), .play("b")])
}

// ⑤ 失败跳过
do {
    var q = R.Queue()
    q.receive(turn("a", 1, .none), now: at(0))
    q.receive(turn("b", 2), now: at(0))
    check("none 那段不放", q.step(now: at(0), playerBusy: false, loaded: nil, hasFile: { _ in true }) == [.play("b")])
    check("播放器起不来 → 回 done", q.playFailed("b") == [.done("b")] && q.isEmpty)
    check("不是当前段的失败不理", q.playFailed("zz") == [])
}

// ⑥ 打断后清空
do {
    var q = R.Queue()
    q.receive(turn("a", 1), now: at(0))
    q.receive(turn("b", 2), now: at(0))
    q.receive(turn("c", 3), now: at(0))
    _ = q.step(now: at(0), playerBusy: false, loaded: nil, hasFile: { _ in true })
    check("打断：正在放的停播放器", q.stop() == [.stopPlayer("a")])
    check("打断：排着的全丢", q.isEmpty)
    check("打断之后不会再放旧的", q.step(now: at(1), playerBusy: false, loaded: nil, hasFile: { _ in true }) == [])
    var q2 = R.Queue()
    q2.receive(turn("x", 1), now: at(0))
    check("没在放时打断：不停播放器（别把用户自己的重播停了）", q2.stop() == [] && q2.isEmpty)
}

// ⑦ 过期
do {
    var q = R.Queue()
    q.receive(turn("a", 1), now: at(0))
    q.receive(turn("b", 2), now: at(100))
    check("排了 120 秒（左闭）的丢掉，后面新的照放",
          q.step(now: at(120), playerBusy: false, loaded: nil, hasFile: { _ in true }) == [.done("a"), .play("b")])
}

// ⑧ 服务端说「不播了」（skip，12-14 22:49：跳过本段 / 暂停着发了新消息）
do {
    var q = R.Queue()
    let all: (String) -> Bool = { _ in true }
    q.receive(turn("a", 1), now: at(0))
    _ = q.step(now: at(0), playerBusy: false, loaded: nil, hasFile: all)
    check("前提：a 在放", q.current?.fid == "a")
    check("暂停着：a 停着也等（暂停 ＝ 整个队列停，不自己往下走）",
          q.step(now: at(1), playerBusy: false, loaded: "a", hasFile: all) == [])
    check("skip 正在放（停着）的 a：停播放器、回 done", q.skip("a") == [.stopPlayer("a"), .done("a")] && q.current == nil)
    q.receive(turn("b", 2), now: at(2))
    check("之后下一段照常放", q.step(now: at(2), playerBusy: false, loaded: "a", hasFile: all) == [.play("b")])
    q.receive(turn("c", 3), now: at(2))
    check("skip 排着的 c：撤掉、不停在放的 b", q.skip("c") == [] && q.pending.isEmpty && q.current?.fid == "b")
    var q2 = R.Queue()
    q2.receive(turn("x", 1), now: at(0))
    q2.receive(turn("x", 1, .skip), now: at(0))
    check("skip 走 receive 也撤掉排着的同 fid", q2.pending.isEmpty)
}

// nonisolated 编译期断言：RoomDelegate 回调里要读 topic、解析
nonisolated func readFromNonisolated() -> Bool {
    R.parseTurn(Data(#"{"fid":"a","mode":"live"}"#.utf8)) != nil && R.turnTopic == "cc.reply.turn"
}
check("能从 nonisolated 上下文读（编译过就算过）", readFromNonisolated())

print("CCReplyQueueRules: \(passed) 通过, \(failed) 失败")
if failed > 0 { exit(1) }
