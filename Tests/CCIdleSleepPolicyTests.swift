// 后台闲置休眠（`CCIdleSleepPolicy`）＋ 全局联动（`CCAttentionRules`）的测试。
//
// 要害（Chris 12-19 14:36 / 14:39 / 14:41）：
//   ① 只在后台计时，到点就睡 —— **不管 bot 在不在忙**（一轮可能跑一宿）；
//   ② 只有用户的动作复位：bot 发来回复、本机自动播放 bot 回复都不算；
//   ③ 别的设备上的操作（服务端广播的最后活跃时刻）也复位，起点取两者较大者；
//   ④ 睡了以后只有回前台能叫醒；
//   ⑤ 「永不」就永远不睡。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCIdleSleepPolicy.swift \
//       VoiceAgent/CloseCrab/CCAttentionRules.swift /tmp/swtest/
//   cp Tests/CCIdleSleepPolicyTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCIdleSleepPolicy.swift CCAttentionRules.swift main.swift -o t && ./t'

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

typealias P = CCIdleSleepPolicy
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
let min30: TimeInterval = 30 * 60

// MARK: - 设置

check("默认 30 分钟", P.Choice.default == .m30 && P.Choice.default.seconds == min30)
check("没存过 ⇒ 默认", P.Choice.parse(nil) == .m30)
check("认不出的值 ⇒ 默认", P.Choice.parse(7) == .m30)
check("存的 15 / 60 / 0 / 1 原样读回",
      P.Choice.parse(15) == .m15 && P.Choice.parse(60) == .m60 && P.Choice.parse(0) == .never && P.Choice.parse(1) == .m1)
check("永不没有时长", P.Choice.never.seconds == nil)
check("各档秒数", P.Choice.m15.seconds == 900 && P.Choice.m60.seconds == 3600 && P.Choice.m1.seconds == 60)
check("各档标签互异", Set(P.Choice.allCases.map(\.label)).count == P.Choice.allCases.count)
check("rawValue 往返无损", P.Choice.allCases.allSatisfy { P.Choice.parse($0.rawValue) == $0 })

// MARK: - 何时开始计时

do {
    var c = P.Clock()
    check("⭐ 前台不计时", c.check(now: at(10_000), choice: .m30) == .idle)
    check("前台没有截止时刻", c.deadline(.m30) == nil)
    c.enterBackground(now: at(0))
    check("⭐ 进后台那一刻起算", c.deadline(.m30) == at(min30))
    check("没到点 ⇒ 到截止时刻再看", c.check(now: at(60), choice: .m30) == .wakeAt(at(min30)))
    c.enterBackground(now: at(100))      // inactive → background 第二步
    check("⭐ 重复进后台不把起点往后挪（锁屏两步）", c.deadline(.m30) == at(min30))
    check("差 1 秒还没到", c.check(now: at(min30 - 1), choice: .m30) == .wakeAt(at(min30)))
    check("⭐ 到点就睡", c.check(now: at(min30), choice: .m30) == .sleep)
    check("睡了标记", c.asleep)
    check("⭐ 只睡一次（之后 idle，不重复收）", c.check(now: at(min30 + 5), choice: .m30) == .idle)
}

do {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    check("容差内算到点（浮点舍入不原地打转）",
          c.check(now: at(min30 - 0.001), choice: .m30) == .sleep)
}

do {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    check("醒晚了（被系统挂起过）一比就睡", c.check(now: at(5 * 3600), choice: .m30) == .sleep)
}

// MARK: - 哪些事件复位

for i in P.Interaction.allCases {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    let r = c.note(.user(i), now: at(600))
    check("⭐ 用户动作复位：\(i.rawValue)", r && c.deadline(.m30) == at(600 + min30))
}

for (e, name) in [(P.Event.botReply, "bot 发来回复"), (.autoPlayback, "本机自动播放 bot 回复"), (.botBusy, "bot 在忙 / 忙完")] {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    let r = c.note(e, now: at(600))
    check("⭐ 不复位：\(name)", !r && c.deadline(.m30) == at(min30))
    check("⭐ 只有那些事件时到点照睡：\(name)", c.check(now: at(min30), choice: .m30) == .sleep)
}
check("resets 只认 user", P.resets(.user(.watch)) && !P.resets(.botReply) && !P.resets(.autoPlayback) && !P.resets(.botBusy))

do {
    // bot 一直在忙（每分钟来一条回复、一直在自动播放）：照样 30 分钟到点睡
    var c = P.Clock()
    c.enterBackground(now: at(0))
    var slept = false
    for m in 1...40 {
        c.note(.botReply, now: at(Double(m) * 60))
        c.note(.autoPlayback, now: at(Double(m) * 60 + 1))
        if c.check(now: at(Double(m) * 60 + 2), choice: .m30) == .sleep { slept = true; check("⭐ bot 忙了一宿也在第 30 分钟睡", m == 30, "实际第 \(m) 分钟"); break }
    }
    check("⭐ bot 忙不挡休眠", slept)
}

// MARK: - 别的设备（全局联动）

do {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    check("⭐ 别的设备更晚的操作复位", c.noteRemote(at: at(900), now: at(1000)) && c.deadline(.m30) == at(900 + min30))
    check("更早的不倒退起点", !c.noteRemote(at: at(100), now: at(1100)) && c.deadline(.m30) == at(900 + min30))
    check("⭐ 服务端钟快（时刻在未来）按现在算",
          c.noteRemote(at: at(99_999), now: at(1200)) && c.deadline(.m30) == at(1200 + min30))
}
do {
    var c = P.Clock()
    check("前台不记远端时刻", !c.noteRemote(at: at(10), now: at(20)))
    c.enterBackground(now: at(0))
    check("后台：起点取本机和远端较大者（本机更晚）", { c.note(.user(.watch), now: at(500)); return !c.noteRemote(at: at(400), now: at(600)) }())
    check("起点是本机那次", c.deadline(.m30) == at(500 + min30))
}
do {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    _ = c.check(now: at(min30), choice: .m30)
    check("⭐ 睡了以后别的设备叫不醒", !c.noteRemote(at: at(min30 + 10), now: at(min30 + 10)) && c.asleep)
    check("⭐ 睡了以后后台的动作也叫不醒", !c.note(.user(.remoteCommand), now: at(min30 + 20)) && c.asleep)
    check("睡着时 check 仍是 idle", c.check(now: at(min30 * 3), choice: .m30) == .idle)
}

// MARK: - 回前台

do {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    _ = c.check(now: at(min30), choice: .m30)
    check("⭐ 睡了 → 回前台要恢复", c.enterForeground(now: at(min30 + 100)))
    check("回前台后不睡、不计时", !c.asleep && c.deadline(.m30) == nil)
    c.enterBackground(now: at(min30 + 200))
    check("⭐ 再进后台重新给满 30 分钟", c.deadline(.m30) == at(min30 + 200 + min30))
}
do {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    check("没睡就回前台：不用恢复", !c.enterForeground(now: at(60)))
    c.enterBackground(now: at(1000))
    check("回前台清零：下次从新的进后台时刻起算", c.deadline(.m30) == at(1000 + min30))
}

// MARK: - 永不 / 改设置

do {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    check("⭐ 永不：不计时", c.check(now: at(100 * 3600), choice: .never) == .idle && !c.asleep)
    check("永不改回 30 分钟：按原起点算，早过点就立刻睡", c.check(now: at(100 * 3600), choice: .m30) == .sleep)
}
do {
    var c = P.Clock()
    c.enterBackground(now: at(0))
    check("改成 15 分钟：截止时刻跟着变", c.check(now: at(60), choice: .m15) == .wakeAt(at(900)))
    check("1 分钟（测试档）", c.check(now: at(60), choice: .m1) == .sleep)
}

// MARK: - 时钟往回拨

do {
    var c = P.Clock()
    c.enterBackground(now: at(1000))
    check("⭐ 时钟往回拨：从现在重新起算（不卡在未来的起点上）",
          c.check(now: at(10), choice: .m30) == .wakeAt(at(10 + min30)))
}

// MARK: - 到点之后的动作序列

let steps = P.sleepSteps
check("动作齐全且不重复", Set(steps).count == P.Step.allCases.count && steps.count == P.Step.allCases.count)
func idx(_ s: P.Step) -> Int { steps.firstIndex(of: s)! }
check("⭐ 交还音频会话是最后一步", steps.last == .releaseAudioSession)
check("⭐ 先停后台挂麦和本地播放，再交还会话（I/O 还在跑会被拒）",
      idx(.stopBackgroundMic) < idx(.releaseAudioSession) && idx(.stopLocalPlayback) < idx(.releaseAudioSession))
check("⭐ 先停进度轮询 / 撤 Now Playing，再断房间", idx(.stopProgressPolling) < idx(.disconnectRooms)
      && idx(.clearNowPlaying) < idx(.disconnectRooms))
check("断房间在交还会话之前", idx(.disconnectRooms) < idx(.releaseAudioSession))

// MARK: - CCAttentionRules

typealias A = CCAttentionRules
check("RPC / 属性名", A.rpc == "cc.attention" && A.attr == "cc.attention")
check("没发过 ⇒ 发", A.shouldSend(lastSent: nil, now: at(0)))
check("⭐ 60 秒内不重复发", !A.shouldSend(lastSent: at(0), now: at(59)))
check("满 60 秒发", A.shouldSend(lastSent: at(0), now: at(60)))
check("时钟往回拨 ⇒ 发", A.shouldSend(lastSent: at(100), now: at(0)))
check("⭐ 解析毫秒", A.parse(#"{"t":1800000000500}"#) == Date(timeIntervalSince1970: 1_800_000_000.5))
check("解析带别的键", A.parse(#"{"t":1800000000000,"by":"x"}"#) == t0)
check("空 / 坏 JSON / 缺 t / 非正数 ⇒ nil",
      A.parse(nil) == nil && A.parse("") == nil && A.parse("{") == nil && A.parse(#"{"x":1}"#) == nil
      && A.parse(#"{"t":0}"#) == nil && A.parse(#"{"t":-5}"#) == nil && A.parse(#"{"t":"abc"}"#) == nil)

print(failed == 0 ? "✓ \(passed) 条全过" : "✗ \(failed) 条失败 / \(passed) 条通过")
exit(failed == 0 ? 0 : 1)
