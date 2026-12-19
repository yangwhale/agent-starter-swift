// 播放状态轮询节奏（`CCPlaybackPollPolicy`）的测试。
//
// 要害（Chris 12-19 21:59「后台放慢」；10-06「省电不是重要的，实时的同步才是重要的」）：
//   ① 前台一律 1 秒一次，在不在放都一样 —— **一点不能变**；
//   ② 后台没在放：10 秒一次（原来实测一分钟约 57 次）；
//   ③ 后台正在放这个房间的语音（锁屏在听）：仍 1 秒；
//   ④ 回前台立刻刷一次、恢复每秒一次，不等后台那 10 秒睡完；进后台不额外刷。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCPlaybackPollPolicy.swift /tmp/swtest/
//   cp Tests/CCPlaybackPollPolicyTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCPlaybackPollPolicy.swift main.swift -o t && ./t'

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

typealias P = CCPlaybackPollPolicy

// MARK: - ① ② ③ 间隔真值表

print("间隔")
check("前台、在放 ＝ 1 秒", P.interval(foreground: true, playing: true) == 1)
check("前台、没在放 ＝ 1 秒（10-06 起前台一律每秒，12-19 不变）", P.interval(foreground: true, playing: false) == 1)
check("后台、在放 ＝ 1 秒（锁屏在听）", P.interval(foreground: false, playing: true) == 1)
check("后台、没在放 ＝ 10 秒（Chris 12-19）", P.interval(foreground: false, playing: false) == 10)
// 钉需求不只钉常量：常量被改了，上面那几条照样会红（它们写的是字面量，不读常量）。
check("常量：前台 1 秒", P.activeInterval == 1)
check("常量：后台闲 10 秒", P.backgroundIdleInterval == 10)
check("前台不论在不在放都一样", P.interval(foreground: true, playing: true) == P.interval(foreground: true, playing: false))
check("后台闲确实比前台慢", P.interval(foreground: false, playing: false) > P.interval(foreground: true, playing: false))
for fg in [false, true] {
    for pl in [false, true] {
        let g = P.interval(foreground: fg, playing: pl)
        check("间隔为正且有限（fg=\(fg) pl=\(pl)）", g > 0 && g.isFinite)
    }
}

// MARK: - 「在放」

print("在放")
for active in [false, true] {
    for paused in [false, true] {
        for local in [false, true] {
            let want = (active && !paused) || local
            check("active=\(active) paused=\(paused) local=\(local) → \(want)",
                  P.isPlaying(remoteActive: active, remotePaused: paused, localPlayingThisRoom: local) == want)
        }
    }
}
check("暂停着（active 仍为 true）不算在放",
      !P.isPlaying(remoteActive: true, remotePaused: true, localPlayingThisRoom: false))
check("播完可重播（active=false）不算在放",
      !P.isPlaying(remoteActive: false, remotePaused: false, localPlayingThisRoom: false))
check("服务端说暂停、本机还在放这个房间的段 ⇒ 算在放",
      P.isPlaying(remoteActive: true, remotePaused: true, localPlayingThisRoom: true))

// MARK: - ④ 前后台切换

print("前后台切换")
check("后台 → 前台：立刻刷", P.refreshNowOnSceneChange(wasForeground: false, isForeground: true))
check("前台 → 后台：不额外刷", !P.refreshNowOnSceneChange(wasForeground: true, isForeground: false))
check("前台 → 前台（重复通知）：不刷", !P.refreshNowOnSceneChange(wasForeground: true, isForeground: true))
check("后台 → 后台（inactive → background 两步）：不刷", !P.refreshNowOnSceneChange(wasForeground: false, isForeground: false))

// MARK: - 端到端模拟：照 `CCPlaybackRemote.startPollerIfNeeded` 的循环走

/// 一段时间线上什么时刻拉了一次。`scene(t)` 前台与否、`playing(t)` 在不在放；
/// 循环：拉 → 按此刻的节奏睡 → 再拉；后台→前台那一刻按 `refreshNowOnSceneChange` 取消这一觉、立刻拉。
func simulate(until end: Double, step: Double = 0.1,
              scene: (Double) -> Bool, playing: (Double) -> Bool) -> [Double] {
    var pulls: [Double] = []
    var nextAt = 0.0
    var wasFg = scene(0)
    var t = 0.0
    while t <= end + 1e-9 {
        let fg = scene(t)
        if P.refreshNowOnSceneChange(wasForeground: wasFg, isForeground: fg) { nextAt = t }
        wasFg = fg
        if t + 1e-9 >= nextAt {
            pulls.append(t)
            nextAt = t + P.interval(foreground: fg, playing: playing(t))
        }
        t = (t + step).rounded(toPlaces: 1)
    }
    return pulls
}

extension Double {
    func rounded(toPlaces n: Int) -> Double {
        let m = pow(10, Double(n))
        return (self * m).rounded() / m
    }
}

print("端到端")
do {
    // 前台一分钟：60 次（59.x 秒内 0,1,…,59 → 60 次），间隔全是 1 秒。
    let fg = simulate(until: 59.9, scene: { _ in true }, playing: { _ in false })
    check("前台一分钟 60 次", fg.count == 60, "\(fg.count)")
    let gaps = zip(fg.dropFirst(), fg).map { ($0 - $1).rounded(toPlaces: 1) }
    check("前台每一跳都是 1 秒", gaps.allSatisfy { $0 == 1 }, "\(Set(gaps))")

    // 后台闲一分钟：6 次（原来实测约 57 次）。
    let bg = simulate(until: 59.9, scene: { _ in false }, playing: { _ in false })
    check("后台闲一分钟 6 次", bg.count == 6, "\(bg.count)")

    // 后台在放一分钟：仍每秒。
    let bgPlay = simulate(until: 59.9, scene: { _ in false }, playing: { _ in true })
    check("后台在放一分钟 60 次", bgPlay.count == 60, "\(bgPlay.count)")

    // 前台 0–5 秒、后台 5–33 秒、33 秒回前台：回前台那一刻立刻拉（不等后台那一觉到 35 秒），之后每秒。
    let mix = simulate(until: 40, scene: { $0 < 5 || $0 >= 33 }, playing: { _ in false })
    check("回前台那一刻（33 秒）立刻拉", mix.contains(33), "\(mix)")
    check("回前台后每秒一次（34…40 都在）", (34...40).allSatisfy { mix.contains(Double($0)) }, "\(mix)")
    check("后台 10 秒一跳：5 秒那次之后是 15、25", mix.contains(15) && mix.contains(25) && !mix.contains(6), "\(mix)")
    check("后台那段（5–33 秒）只拉了 5、15、25 三次",
          mix.filter { $0 > 4.9 && $0 < 33 }.count == 3, "\(mix)")
    check("进后台那一刻不额外拉（4 秒那次之后下一次是 5 秒，照常 1 秒节奏）",
          mix.filter { $0 >= 4 && $0 <= 5 } == [4, 5], "\(mix)")

    // 后台闲着、20 秒开始放（推送已到）：这一觉不提前醒，下一次醒来（20 秒）起每秒。
    let startPlay = simulate(until: 30, scene: { _ in false }, playing: { $0 >= 20 })
    check("后台开始放之后回到每秒", (20...30).allSatisfy { startPlay.contains(Double($0)) }, "\(startPlay)")
    check("开始放之前只有 0、10", startPlay.filter { $0 < 20 } == [0, 10], "\(startPlay)")

    // 后台放完：放完之后那次起 10 秒一跳。
    let stopPlay = simulate(until: 40, scene: { _ in false }, playing: { $0 < 12 })
    check("后台放完后 10 秒一跳（12 → 22 → 32）",
          stopPlay.filter { $0 >= 12 } == [12, 22, 32], "\(stopPlay)")
}

// MARK: - nonisolated（编译期断言）

/// 规则从非隔离上下文也能调（以后挪到后台线程算也编得过）。拿掉 enum 上的 `nonisolated` 这里会编不过。
nonisolated func callFromNonisolated() -> TimeInterval {
    _ = CCPlaybackPollPolicy.isPlaying(remoteActive: true, remotePaused: false, localPlayingThisRoom: false)
    _ = CCPlaybackPollPolicy.refreshNowOnSceneChange(wasForeground: false, isForeground: true)
    return CCPlaybackPollPolicy.interval(foreground: false, playing: false) + CCPlaybackPollPolicy.backgroundIdleInterval
}
check("nonisolated 可调", callFromNonisolated() == 20)

print("\n\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
