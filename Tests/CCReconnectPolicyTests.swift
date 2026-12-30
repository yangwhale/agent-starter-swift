// 断线重连规则的测试。
//
// 这条规则的要害是两件「写错了日常也看不出来」的事：
//   ① 不能有上限 —— 有上限就是把「断了不再连」换个时长再犯一次；
//   ② SDK 自己在重连时 isConnected 仍为 true，这时 app 不能插手，否则两层抢着连。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCReconnectPolicy.swift \
//       VoiceAgent/CloseCrab/CCPresence.swift /tmp/swtest/
//   cp Tests/CCReconnectPolicyTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCReconnectPolicy.swift CCPresence.swift main.swift -o t && ./t'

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

typealias P = CCReconnectPolicy

// MARK: - 退避间隔

check("⭐ 第一次重试要快（≤2 秒）", P.delay(attempt: 0) <= 2, "实际 \(P.delay(attempt: 0))")
check("负数次数按第一次算", P.delay(attempt: -3) == P.delay(attempt: 0))
var monotone = true
for n in 0..<20 where P.delay(attempt: n + 1) < P.delay(attempt: n) { monotone = false }
check("间隔单调不减", monotone)
check("⭐ 封顶不超过 60 秒（长时间没网也要隔一会儿就试）", P.delay(attempt: 1000) <= 60,
      "实际 \(P.delay(attempt: 1000))")
check("封顶之后保持最后一档", P.delay(attempt: 1000) == P.delays.last!)
check("间隔都是正数", (0..<50).allSatisfy { P.delay(attempt: $0) > 0 })

// ⭐ 不设上限：第 1000 次照样给出一个有限的等待，而不是「放弃」。
//    这条是在钉需求 —— 任何「超过 N 次就不试了」的改动都应该在这里红。
check("⭐ 第 1000 次仍然会试（有限等待）", P.delay(attempt: 1000).isFinite)

// MARK: - 该不该试：2×2×2 真值表

for want in [false, true] {
    for connected in [false, true] {
        for inFlight in [false, true] {
            let got = P.shouldRetry(wantConnected: want, isConnected: connected, inFlight: inFlight)
            let expect = want && !connected && !inFlight
            check("want=\(want) connected=\(connected) inFlight=\(inFlight)", got == expect)
        }
    }
}
check("⭐ 用户挂断后不再连", !P.shouldRetry(wantConnected: false, isConnected: false, inFlight: false))
check("⭐ SDK 自己在重连（isConnected 仍 true）时 app 不插手",
      !P.shouldRetry(wantConnected: true, isConnected: true, inFlight: false))
check("已有一次连接在路上时不重复发起",
      !P.shouldRetry(wantConnected: true, isConnected: false, inFlight: true))

// MARK: - 红条什么时候亮

check("⭐ 第一次失败不亮红条", !P.showsError(failures: 0))
check("⭐ 安静期吃得下一次 bot 重启（前几次等待合计 ≥10 秒）",
      (0..<P.quietAttempts).map { P.delay(attempt: $0) }.reduce(0, +) >= 10)
check("⭐ 安静期不超过 1 分钟（真坏了要让人知道）",
      (0..<P.quietAttempts).map { P.delay(attempt: $0) }.reduce(0, +) <= 60)
check("安静期边界：第 quietAttempts 次失败起亮红条", P.showsError(failures: P.quietAttempts))
check("安静期边界：前一次不亮", !P.showsError(failures: P.quietAttempts - 1))

// MARK: - 卡在 .reconnecting 多久强制重进（2026-12-12）

check("⭐ 卡住阈值要长过 SDK 自己一整轮重试（约 40 秒），否则短抖动会被误杀",
      P.stuckReconnectingSeconds > 40, "实际 \(P.stuckReconnectingSeconds)")
check("⭐ 阈值也不能太长（超过 2 分钟用户早就划掉 app 了）",
      P.stuckReconnectingSeconds <= 120, "实际 \(P.stuckReconnectingSeconds)")
check("刚进 .reconnecting 不算卡住", !P.isStuckReconnecting(seconds: 5))
check("差一点不算", !P.isStuckReconnecting(seconds: P.stuckReconnectingSeconds - 0.1))
check("到点就算卡住", P.isStuckReconnecting(seconds: P.stuckReconnectingSeconds))
check("卡了很久当然算", P.isStuckReconnecting(seconds: 3600))

// MARK: - 卡住看门狗也盯 .connecting（2026-12-19）

check("⭐ .connecting 也掐表（isConnected 在连接中也是 true，挂住的连接没人接手）",
      P.watchesForStuck(.connecting))
check(".reconnecting 掐表", P.watchesForStuck(.reconnecting))
check(".connected 不掐表（那是探活的事）", !P.watchesForStuck(.connected))
check(".disconnected 不掐表（那是断线重连的事）", !P.watchesForStuck(.disconnected))

// MARK: - 连着但不通：探活（2026-12-19，bunny 那次 71 分钟没人发现）

// 错误码 → 结论
check("⭐ ack 超时（1501）＝不通", P.probeOutcome(rpcErrorCode: 1501) == .dead)
check("⭐ 响应超时（1502）＝不通", P.probeOutcome(rpcErrorCode: 1502) == .dead)
check("发不出去（1505）＝不通", P.probeOutcome(rpcErrorCode: 1505) == .dead)
check("⭐ 不是 RpcError（SDK 状态错之类）＝不通", P.probeOutcome(rpcErrorCode: nil) == .dead)
check("⭐⭐ 方法不认识（1400）＝活着 —— 老服务端没有 cc.ping，回这个正说明一来一回通了",
      P.probeOutcome(rpcErrorCode: 1400) == .alive)
check("对端处理出错（1500）＝活着（是对端回的话）", P.probeOutcome(rpcErrorCode: 1500) == .alive)
check("版本不对（1404）＝活着", P.probeOutcome(rpcErrorCode: 1404) == .alive)
check("对端不在（1401）＝说不清（bot 可能在重启，不怪这条连接）",
      P.probeOutcome(rpcErrorCode: 1401) == .inconclusive)
check("对端断开（1503）＝说不清", P.probeOutcome(rpcErrorCode: 1503) == .inconclusive)
check("服务端不支持 RPC（1403）＝说不清", P.probeOutcome(rpcErrorCode: 1403) == .inconclusive)
check("应用自定义错误码＝活着", P.probeOutcome(rpcErrorCode: 42) == .alive)

// 该不该探：2×2×2
for want in [false, true] {
    for conn in [false, true] {
        for inFlight in [false, true] {
            let got = P.shouldProbe(wantConnected: want, phaseConnected: conn, inFlight: inFlight)
            check("probe want=\(want) connected=\(conn) inFlight=\(inFlight)", got == (want && conn && !inFlight))
        }
    }
}

// 时间参数钉需求不钉数字
check("⭐ 不定时探活（只靠回前台/换网/切房间事件，Chris 12-19 省电）", P.periodicProbe == false)
check("⭐ SDK 的 ack 等待短于硬超时（否则硬超时先到，错误码永远拿不到）",
      P.probeAckTimeout < P.probeHardTimeout)
check("SDK 响应等待短于硬超时", P.probeResponseTimeout < P.probeHardTimeout)
check("SDK 响应等待不短于 ack＋1（SDK 自己会夹到这个下限）",
      P.probeResponseTimeout >= P.probeAckTimeout + 1)
check("⭐ 至少 2 次不通才强制（网络切换时 SDK 自己 resume 要几秒，1 次会误杀）",
      P.probeFailuresToForce >= 2)
let worst = Double(P.probeFailuresToForce) * P.probeHardTimeout
    + Double(P.probeFailuresToForce - 1) * P.probeRetryGap
check("⭐ 从第一次探到强制重进最坏不超过 1 分钟", worst <= 60, "实际 \(worst)")
check("两次强制之间至少隔 1 分钟（bot 卡死时别每分钟拆一次）", P.minForceGap >= 60)
check("两次强制之间不超过 10 分钟（再坏一次要能救回来）", P.minForceGap <= 600)
check("方法名不是任何已有 cc.* RPC（服务端不认识才会回 1400）",
      !["cc.history", "cc.post", "cc.voice", "cc.status"].contains(P.probeMethod))

// 记账状态机
do {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var b = P.Liveness()
    check("活着 → 什么都不做", b.record(.alive, now: t0) == .none)
    check("⭐ 第一次不通 → 很快再探一次确认，不立刻拆", b.record(.dead, now: t0) == .reprobeSoon)
    check("⭐ 连续第二次不通 → 强制重进", b.record(.dead, now: t0.addingTimeInterval(5)) == .forceRejoin)
    check("强制后计数清零", b.failures == 0)
    check("记下强制时刻", b.lastForceAt == t0.addingTimeInterval(5))

    // 间隔保护：刚强制过，又连续两次不通 → 不再拆
    _ = b.record(.dead, now: t0.addingTimeInterval(20))
    check("⭐ 刚强制过（间隔内）又连续不通 → 不再拆（bot 卡死时重进也治不好）",
          b.record(.dead, now: t0.addingTimeInterval(30)) == .none)
    check("间隔内被挡住时计数保留（过了间隔下一次不通就拆）", b.failures >= P.probeFailuresToForce)
    check("⭐ 过了间隔下一次不通 → 强制",
          b.record(.dead, now: t0.addingTimeInterval(5 + P.minForceGap)) == .forceRejoin)

    var c = P.Liveness()
    _ = c.record(.dead, now: t0)
    check("中间夹一次活着 → 清零", c.record(.alive, now: t0) == .none && c.failures == 0)
    check("清零后再不通又从第一次算", c.record(.dead, now: t0) == .reprobeSoon)
    _ = c.record(.skipped, now: t0)
    check("没探（不在 connected / bot 不在）也清零", c.failures == 0)

    var d = P.Liveness()
    _ = d.record(.dead, now: t0)
    check("说不清 → 不动作", d.record(.inconclusive, now: t0) == .none)
    check("说不清不清零也不加", d.failures == 1)
    check("说不清之后再不通 → 凑满两次就拆", d.record(.dead, now: t0) == .forceRejoin)

    // 时钟倒退（改系统时间）不能把保护卡死成永远不拆
    var e = P.Liveness()
    _ = e.record(.dead, now: t0); _ = e.record(.dead, now: t0)
    _ = e.record(.dead, now: t0.addingTimeInterval(-3600))
    check("⭐ 时钟倒退后不被间隔保护挡死", e.record(.dead, now: t0.addingTimeInterval(-3600)) == .forceRejoin)

    // 一直不通：每次强制之间确实隔着 minForceGap
    var f = P.Liveness()
    var forces: [Double] = []
    var tt = 0.0
    while tt < 3600 {
        if f.record(.dead, now: t0.addingTimeInterval(tt)) == .forceRejoin { forces.append(tt) }
        tt += 5
    }
    let gaps = zip(forces.dropFirst(), forces).map { $0 - $1 }
    check("⭐ 一直不通：一小时里会反复强制（不设上限）", forces.count >= 10, "实际 \(forces.count) 次")
    check("一直不通：相邻两次强制间隔都 ≥ minForceGap", gaps.allSatisfy { $0 >= P.minForceGap },
          "\(gaps.prefix(5))")
}

// 网络变化什么时候踢
check("⭐ 没网 → 有网：踢", P.networkKickReason(wasSatisfied: false, satisfied: true,
                                                 oldSignature: "wifi-en0", newSignature: "wifi-en0") == "网络恢复")
check("⭐ 一直有网但换了出口（Wi-Fi → 蜂窝）：踢",
      P.networkKickReason(wasSatisfied: true, satisfied: true,
                          oldSignature: "wifi-en0", newSignature: "cellular-pdp_ip0") == "网络切换")
check("一直有网、出口没变：不踢",
      P.networkKickReason(wasSatisfied: true, satisfied: true,
                          oldSignature: "wifi-en0", newSignature: "wifi-en0") == nil)
check("刚启动第一次拿到网络信息：不踢",
      P.networkKickReason(wasSatisfied: true, satisfied: true,
                          oldSignature: "", newSignature: "wifi-en0") == nil)
check("没网：不踢", P.networkKickReason(wasSatisfied: true, satisfied: false,
                                         oldSignature: "wifi-en0", newSignature: "") == nil)

// 数据通、属性不通（2026-12-30）
let t0 = Date(timeIntervalSince1970: 1_000_000)
check("⭐ 数据包到了、从没收到过状态：断了", P.stateChannelStale(stateSeen: false, packetAt: t0, lastStateAt: nil))
check("⭐ 数据包到了、最后一份状态在它之前：断了",
      P.stateChannelStale(stateSeen: false, packetAt: t0, lastStateAt: t0.addingTimeInterval(-1)))
check("⭐ 这一轮的状态到过：没断", !P.stateChannelStale(stateSeen: true, packetAt: t0, lastStateAt: t0.addingTimeInterval(-60)))
check("数据包之后来过别的状态：没断", !P.stateChannelStale(stateSeen: false, packetAt: t0, lastStateAt: t0.addingTimeInterval(1)))
check("没强制过：可以", P.mayForce(lastForceAt: nil, now: t0))
check("⭐ 刚强制过：不行", !P.mayForce(lastForceAt: t0, now: t0.addingTimeInterval(P.minForceGap - 1)))
check("过了保护时间：可以", P.mayForce(lastForceAt: t0, now: t0.addingTimeInterval(P.minForceGap)))
check("时钟倒退不卡死", P.mayForce(lastForceAt: t0, now: t0.addingTimeInterval(-10)))
check("⭐ cc.boot 变了：重启过", P.bootChanged(from: "1", to: "2"))
check("cc.boot 没变", !P.bootChanged(from: "1", to: "1"))
check("第一次看到 cc.boot 不算重启", !P.bootChanged(from: nil, to: "1"))
check("老服务端没有 cc.boot", !P.bootChanged(from: "1", to: nil))

print(failed == 0 ? "✓ \(passed) 条全过" : "✗ \(failed) 条失败 / \(passed) 条通过")
exit(failed == 0 ? 0 : 1)

