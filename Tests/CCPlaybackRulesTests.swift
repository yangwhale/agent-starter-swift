// 回复语音播放控制作用在谁身上（`CCPlaybackRules`，2026-12-14 晚）。
//
// 起因（Chris 12-14 21:51）：「播着播着，服务器端把完整的音频文件生成完了，就推了过来，我的播放器随即切成播放本地文件。
// 这时我点暂停……本地的播放没有暂停。结果就是在这种边界条件下我没法暂停，非得一直播到结束。」
//
// 要钉住的：
//   ① Chris 那一条（两种进法）：直播中途完整音频到达 → 切到本地 → 按暂停：本地播放器停、服务端收到 pause(fid)、
//      之后**谁都不出声**；中间每一步也不出声（远程那路等服务端停了才还）
//   ② 继续：本地接着放、服务端一起放开，只有本地出声
//   ③ 一颗键（耳机 / 锁屏 / 手表）不点名：认当前段，暂停 ⇄ 继续
//   ④ ±10 秒：本地在放就挪本地并让远程跟着挪；直播段有文件切本地、暂停着还停着；没文件走远程比例
//   ⑤ 服务端说轮到 App 本地播的段：暂停 / 继续同步给服务端；本地放旧段（服务端不管）不去停服务端
//   ⑥ 按下去那一刻刚好播完 / 自动接下一段：暂停停的是此刻在出声的；什么都没出声 → 下一段先停住（3 秒左闭右开）
//   ⑦ 切换途中按的暂停 / 继续折进切换里
//   ⑧ 不变量（全组合）：暂停绝不让任何东西开始出声；只有一个声源时暂停之后一定安静；继续绝不停掉在出声的那段
//   ⑨ 重播 / 停止 / 切到本地 / 当前段的认法 / 比例换算
//   ⑩ Chris 12-14 22:49 拍板：暂停 ＝ 整个队列停（不跳下一段）；继续接着往下；跳过本段 ＝ 这段结束、下一段立刻播，
//      暂停着按 ＝ 跳过＋继续；耳机「下一曲」＝ 跳过；气泡 ⏭ 只画在当前段
//   ⑪ Chris 12-21 13:49：⏭ 哪一段都能按，最后一段 ＝ 直接播完、结束播放（不重播、不跳到别处）
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCPlaybackRules.swift /tmp/swtest/
//   cp Tests/CCPlaybackRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCPlaybackRules.swift main.swift -o t && ./t'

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

typealias R = CCPlaybackRules
typealias A = CCPlaybackRules.Action

// MARK: - 一个小世界：本地播放器 ＋ 服务端播放器 ＋ 远程在本端压没压。按动作推进，看最后谁在出声。

struct World {
    var localFid: String?
    var localPlaying = false
    var localPos = 0.0
    var remoteActive = false
    var remotePaused = false
    var remoteFid = ""
    var remotePos = 0.0
    var remoteTotal: Double? = 100
    /// 本地停了但远程那路还压着（`localPause(keepDuck: true)` 之后、`releaseDuck` 之前）。
    var duckHeld = false
    var turnFid: String?
    var files: Set<String> = []
    var hold = false
    /// 服务端收到的点名暂停 / 继续。
    var serverPaused: [String] = []
    var serverResumed: [String] = []
    /// 服务端是新版（认 fid，只在播放器正放着这段时才动）。
    var fidAwareServer = true
    /// 服务端队列里排在当前段后面的段（跳过 / 播完时依次轮到）。
    var serverQueue: [String] = []
    var serverSkipped: [String] = []

    var ducked: Bool { localPlaying || duckHeld }
    var localAudible: Bool { localPlaying }
    var remoteAudible: Bool { remoteActive && !remotePaused && !ducked }
    var silent: Bool { !localAudible && !remoteAudible }

    var snapshot: R.Snapshot {
        R.Snapshot(localFid: localFid, localPlaying: localPlaying, remoteActive: remoteActive,
                   remotePaused: remotePaused, remoteFid: remoteFid, remoteTotal: remoteTotal,
                   ducked: ducked, turnFid: turnFid, queued: serverQueue.count)
    }

    mutating func apply(_ a: A) {
        switch a {
        case let .localPause(keepDuck):
            if localPlaying { localPlaying = false; duckHeld = keepDuck }
        case .localResume:
            if localFid != nil { localPlaying = true; duckHeld = false }
        case let .localSeek(d):
            localPos += d
        case .localStop:
            localFid = nil; localPlaying = false; duckHeld = false
        case let .localPlay(f):
            localFid = f; localPlaying = true; localPos = 0; duckHeld = false
        case let .handoff(f, d, paused):
            guard remoteActive, remoteFid == f else { return }
            localFid = f; localPlaying = !paused; localPos = remotePos + d; duckHeld = false
        case .releaseDuck:
            duckHeld = false
        case let .remotePause(f):
            serverPaused.append(f)
            if remoteActive, !fidAwareServer || remoteFid == f { remotePaused = true }
        case let .remoteResume(f):
            serverResumed.append(f)
            if remoteActive, !fidAwareServer || remoteFid == f { remotePaused = false }
        case .remoteStop:
            remoteActive = false
        case let .remoteSeek(r):
            remotePos += r * (remoteTotal ?? 0)
        case let .remoteReplay(f):
            if let f { remoteFid = f }
            remoteActive = true; remotePaused = false; remotePos = 0
        case let .remoteSkip(f):
            // 服务端：点名的是当前段（远程在推 / 轮到 App 本地播）或者不点名 ⇒ 这段结束，下一段开播（不停着），
            // 「下一段先停住」也取消。
            serverSkipped.append(f)
            hold = false
            let cur = turnFid ?? (remoteActive ? remoteFid : "")
            guard f.isEmpty || f == cur else { return }
            turnFid = nil
            if let next = serverQueue.first {
                serverQueue.removeFirst()
                remoteActive = true; remotePaused = false; remoteFid = next; remotePos = 0
            } else {
                remoteActive = false; remotePaused = false     // 最后一段：服务端回空闲（12-21 13:49）
            }
        case .holdNext:
            hold = true
        case .clearHold:
            hold = false
        }
    }

    /// 按一下。`trace` 记下每个动作做完以后的世界（看中间状态）。
    @discardableResult
    mutating func press(_ i: R.Intent, _ fid: String?, trace: ((World) -> Void)? = nil) -> [A] {
        let fs = files
        let acts = R.decide(i, fid: fid, hasFile: { fs.contains($0) }, snapshot)
        for a in acts {
            apply(a)
            trace?(self)
        }
        return acts
    }
}

/// 直播 F 正在出声，完整音频还没到。
func liveF(total: Double? = 100) -> World {
    var w = World()
    w.remoteActive = true
    w.remoteFid = "F"
    w.remotePos = 40
    w.remoteTotal = total
    return w
}

// MARK: - ① Chris 12-14 21:51 那一条

do {
    // 进法一：完整音频到了，还没切，直接按暂停（气泡上画的是「暂停」）。
    var w = liveF()
    w.files.insert("F")
    check("前提：远程在出声", w.remoteAudible)
    let acts = w.press(.pause, "F")
    check("① 先停服务端、再装到本地停住", acts == [.remotePause("F"), .handoff("F", delta: 0, paused: true)], "\(acts)")
    check("① 暂停之后谁都不出声", w.silent, "\(w)")
    check("① 本地装着这段、停着（继续时本地接着放）", w.localFid == "F" && !w.localPlaying)
    check("① 本地停在服务端停住的位置", w.localPos == 40, "\(w.localPos)")
    check("① 服务端收到 pause(F)", w.serverPaused == ["F"])
}

do {
    // 进法二（Chris 原话）：已经切成播放本地文件了 —— 本地在放 F，服务端还推着同一段（本端压着）。
    var w = liveF()
    w.files.insert("F")
    w.apply(.handoff("F", delta: 0, paused: false))   // 已切到本地（气泡上那颗「切到本地」12-14 去掉了，状态照样会有）
    check("前提：本地在出声、远程压着、服务端还在推", w.localPlaying && w.ducked && w.remoteActive && !w.remotePaused)
    var leaked: [String] = []
    let acts = w.press(.pause, "F") { mid in
        if mid.remoteAudible { leaked.append("远程漏出来了 \(mid)") }
    }
    check("⭐ ① 本地先停（远程先别还）、再停服务端、再还远程",
          acts == [.localPause(keepDuck: true), .remotePause("F"), .releaseDuck], "\(acts)")
    check("⭐ ① 本地播放器停了", w.localFid == "F" && !w.localPlaying)
    check("⭐ ① 通知了服务端 pause(F)", w.serverPaused == ["F"] && w.remotePaused)
    check("⭐ ① 最后谁都不出声（原来远程那路被还回来、接着念到结束）", w.silent, "\(w)")
    check("⭐ ① 中间每一步都不漏远程的声音", leaked.isEmpty, leaked.joined(separator: "; "))

    // ② 继续：本地接着放，服务端一起放开（本端压着，只听本地）。
    let r = w.press(.resume, "F")
    check("② 继续：本地放、服务端放开", r == [.clearHold, .localResume, .remoteResume("F")], "\(r)")
    check("② 只有本地出声", w.localAudible && !w.remoteAudible && !w.remotePaused)
    check("② 服务端收到 resume(F)", w.serverResumed == ["F"])

    // ③ 耳机捏一下（不点名）：停的是同一段，两边都停。
    let t = w.press(.toggle, nil)
    check("③ 一颗键在放时 ＝ 暂停，认得出是 F", t == [.localPause(keepDuck: true), .remotePause("F"), .releaseDuck], "\(t)")
    check("③ 一颗键暂停后安静", w.silent)
    let t2 = w.press(.toggle, nil)
    check("③ 再按一下 ＝ 继续", t2 == [.clearHold, .localResume, .remoteResume("F")], "\(t2)")
}

do {
    // 原来留下的状态：本地停着、服务端还推着同一段、远程被还回来（老版本切过来以后暂停的样子）。再按暂停要能停住。
    var w = liveF()
    w.files.insert("F")
    w.localFid = "F"
    w.localPlaying = false
    check("前提：用户听到的是远程", w.remoteAudible)
    // 界面上本地装着、停着 → 画的是「继续」；但耳机那颗不点名的键按出声认 → 暂停的是远程那段。
    let t = w.press(.toggle, nil)
    check("老状态：一颗键认出远程在出声 → 停服务端", t.first == .remotePause("F"), "\(t)")
    check("老状态：之后安静", w.silent)
    var w2 = liveF()
    w2.files.insert("F")
    w2.localFid = "F"
    let p = w2.press(.pause, "F")
    check("老状态：点名暂停也停服务端", p == [.remotePause("F"), .releaseDuck] && w2.silent, "\(p)")
}

// MARK: - ④ ±10 秒

do {
    var w = liveF()
    w.files.insert("F")
    w.apply(.handoff("F", delta: 0, paused: false))
    let a = w.press(.seek(10), "F")
    check("④ 本地在放：挪本地，远程跟着挪同样的秒数", a == [.localSeek(10), .remoteSeek(0.1)], "\(a)")
    check("④ 两边位置一致", w.localPos == w.remotePos, "\(w.localPos) vs \(w.remotePos)")
    w.remoteTotal = nil
    check("④ 远程总长未知就不跟着挪（不拿 15% 瞎挪）", w.press(.seek(-10), "F") == [.localSeek(-10)])

    var paused = liveF()
    paused.files.insert("F")
    paused.press(.pause, "F")
    let b = paused.press(.seek(-10), "F")
    check("④ 暂停着拖：只挪本地，仍然停着", b == [.localSeek(-10), .remoteSeek(-0.1)] && paused.silent, "\(b)")

    var live = liveF()
    live.files.insert("F")
    let c = live.press(.seek(10), "F")
    check("④ 直播段有文件：从远程位置 +10 切本地接着放，远程跟着挪",
          c == [.handoff("F", delta: 10, paused: false), .remoteSeek(0.1)], "\(c)")
    check("④ 切过去后只有本地出声", live.localAudible && !live.remoteAudible && live.localPos == 50)

    var livePaused = liveF()
    livePaused.files.insert("F")
    livePaused.remotePaused = true
    let d = livePaused.press(.seek(10), "F")
    check("④ 远程暂停着的直播段：切本地后还停着", d.first == .handoff("F", delta: 10, paused: true) && livePaused.silent, "\(d)")

    var noFile = liveF(total: nil)
    check("④ 没文件、总长未知：远程按 15% 拖", noFile.press(.seek(10), "F") == [.remoteSeek(0.15)])
    check("④ 往回同理是 -15%", noFile.press(.seek(-10), "F") == [.remoteSeek(-0.15)])
    var noFile2 = liveF(total: 200)
    noFile2.localFid = "OLD"   // 本地装着别的段（暂停着）
    check("④ 没文件、本地装着别的段：先停本地还远程，再按秒数换比例拖",
          noFile2.press(.seek(-10), "F") == [.localStop, .remoteSeek(-0.05)])
    var idle = World()
    idle.files.insert("X")
    check("④ 这段既不在本地也不在远程：拖没有意义，什么都不做", idle.press(.seek(10), "X").isEmpty)
}

// MARK: - ⑤ 服务端说轮到 App 本地播的段 / 本地放旧段

do {
    var w = World()
    w.files = ["Y"]
    w.localFid = "Y"
    w.localPlaying = true
    w.turnFid = "Y"              // cc.reply.turn local，服务端在等 done（LiveKit 那一路不推）
    let p = w.press(.pause, "Y")
    check("⑤ 本地播的轮次段：停本地 ＋ 告诉服务端这段停着", p == [.localPause(keepDuck: false), .remotePause("Y")], "\(p)")
    check("⑤ 安静", w.silent)
    let r = w.press(.resume, "Y")
    check("⑤ 继续：本地放 ＋ 告诉服务端放开", r == [.clearHold, .localResume, .remoteResume("Y")], "\(r)")

    // 本地重播一段旧的 X，服务端那边在推新回复 G（本端压着、进时移）—— 暂停 X 不去停服务端的 G（12-09 时移的设计）。
    var o = World()
    o.files = ["X"]
    o.localFid = "X"
    o.localPlaying = true
    o.remoteActive = true
    o.remoteFid = "G"
    let q = o.press(.pause, "X")
    check("⑤ 本地放旧段：只停本地，不给服务端发任何东西", q == [.localPause(keepDuck: false)] && o.serverPaused.isEmpty, "\(q)")

    // 老服务端（不认 fid、只会停当前段）：本地放旧段时绝不能发 pause，否则停的是别人。
    var old = o
    old.fidAwareServer = false
    old.localPlaying = true
    old.press(.pause, "X")
    check("⑤ 老服务端也不会被误停", !old.remotePaused)
}

// MARK: - ⑥ 按下去那一刻刚好播完 / 自动接下一段

do {
    // 气泡 X 上画的是「暂停」，按下去时 X 刚放完、队列已经接上了 Y（本地）。
    var w = World()
    w.files = ["X", "Y"]
    w.localFid = "Y"
    w.localPlaying = true
    w.turnFid = "Y"
    let a = w.press(.pause, "X")
    check("⑥ 停的是此刻在出声的 Y（不是从头再放 X）", a == [.localPause(keepDuck: false), .remotePause("Y")], "\(a)")
    check("⑥ 安静", w.silent)

    // 按下去时 X 刚放完、Y 还没开播：记下「下一段先停住」。
    var gap = World()
    gap.files = ["X", "Y"]
    let g = gap.press(.pause, "X")
    check("⑥ 两段之间按暂停 → holdNext，不放 X", g == [.holdNext], "\(g)")
    let t0 = Date(timeIntervalSince1970: 1_765_700_000)
    let until = t0.addingTimeInterval(R.holdWindow)
    check("⑥ 3 秒内自动开播的段先停住", R.startsPaused(now: t0.addingTimeInterval(0.25), holdUntil: until))
    check("⑥ 2.999 秒还算", R.startsPaused(now: t0.addingTimeInterval(2.999), holdUntil: until))
    check("⑥ 正好 3 秒不算（右开）", !R.startsPaused(now: until, holdUntil: until))
    check("⑥ 没按过不停", !R.startsPaused(now: t0, holdUntil: nil))
    check("⑥ 继续会清掉 hold", gap.press(.resume, "Y").first == .clearHold && !gap.hold)

    // 远程直播在两段之间换段：X（远程）刚放完、远程已经在推 G 了。
    var r = World()
    r.remoteActive = true
    r.remoteFid = "G"
    let rr = r.press(.pause, "X")
    check("⑥ 远程已换到下一段：停远程那段", rr == [.remotePause("G")] && r.silent, "\(rr)")
}

// MARK: - ⑦ 切换途中按的

do {
    check("⑦ 切换途中按暂停：切完停着", R.fold(.pause, wantPaused: false) == true)
    check("⑦ 切换途中按继续：切完接着放", R.fold(.resume, wantPaused: true) == false)
    check("⑦ 一颗键按切换此刻的意思翻（本来要放 → 停）", R.fold(.toggle, wantPaused: false) == true)
    check("⑦ 一颗键（本来要停 → 放）", R.fold(.toggle, wantPaused: true) == false)
    check("⑦ 停止：切完停着", R.fold(.stop, wantPaused: false) == true)
    check("⑦ 拖动 / 重播 / 跳过不改切换", R.fold(.seek(10), wantPaused: false) == nil
        && R.fold(.replay, wantPaused: true) == nil && R.fold(.skip, wantPaused: true) == nil)
}

// MARK: - ⑧ 不变量（全组合）

do {
    let fids: [String?] = [nil, "F", "G"]
    var combos = 0
    var startsOnPause: [String] = []
    var loudAfterPause: [String] = []
    var stopsOnResume: [String] = []
    for localFid in [nil, "F", "G"] as [String?] {
        for localPlaying in [false, true] where localFid != nil || !localPlaying {
            for remoteActive in [false, true] {
                for remotePaused in [false, true] where remoteActive || !remotePaused {
                    for remoteFid in ["", "F", "G"] where remoteActive || remoteFid.isEmpty {
                        if remoteActive, remoteFid.isEmpty { continue }
                        for duckHeld in [false, true] {
                            for turn in [nil, "F", "G"] as [String?] {
                                for files in [Set<String>(), ["F"], ["F", "G"]] {
                                    var w = World()
                                    w.localFid = localFid
                                    w.localPlaying = localPlaying
                                    w.remoteActive = remoteActive
                                    w.remotePaused = remotePaused
                                    w.remoteFid = remoteFid
                                    w.duckHeld = duckHeld && !localPlaying
                                    w.turnFid = turn
                                    w.files = files
                                    for f in fids {
                                        combos += 1
                                        let before = w
                                        var pw = w
                                        let acts = pw.press(.pause, f)
                                        for a in acts {
                                            switch a {
                                            case .localPlay, .localResume, .remoteResume, .remoteReplay:
                                                startsOnPause.append("\(f ?? "nil") \(before) → \(acts)")
                                            case let .handoff(_, _, paused) where !paused:
                                                startsOnPause.append("\(f ?? "nil") \(before) → \(acts)")
                                            default: break
                                            }
                                        }
                                        // 只有一个声源在出声（或者两边是同一段）：暂停之后必须安静。
                                        let sources = (before.localAudible ? 1 : 0) + (before.remoteAudible ? 1 : 0)
                                        let sameSeg = before.localFid != nil && before.localFid == before.remoteFid
                                        // 本地放旧段、远程推着别的段压着（12-09 时移：本地停了先放积压）是设计如此，不算。
                                        let timeshiftByDesign = before.localPlaying && before.remoteActive && !before.remotePaused
                                            && before.remoteFid != before.localFid
                                        if (sources == 1 || sameSeg) && !timeshiftByDesign && !pw.silent {
                                            loudAfterPause.append("\(f ?? "nil") \(before) → \(acts) → \(pw)")
                                        }
                                        var rw = w
                                        let racts = rw.press(.resume, f)
                                        if let f, before.localFid == f, before.localPlaying, !rw.localPlaying {
                                            stopsOnResume.append("\(f) \(before) → \(racts)")
                                        }
                                        if racts.contains(where: { if case .localPause = $0 { true } else { false } })
                                            || racts.contains(where: { if case .remotePause = $0 { true } else { false } }) {
                                            stopsOnResume.append("\(f ?? "nil") \(before) → \(racts)")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    check("⑧ 组合够多（\(combos)）", combos > 1000)
    check("⑧ 暂停绝不让任何东西开始出声", startsOnPause.isEmpty, startsOnPause.prefix(3).joined(separator: "\n    "))
    check("⑧ 只有一个声源（或两边同一段）时暂停之后一定安静", loudAfterPause.isEmpty,
          loudAfterPause.prefix(3).joined(separator: "\n    "))
    check("⑧ 继续绝不停掉在出声的那段", stopsOnResume.isEmpty, stopsOnResume.prefix(3).joined(separator: "\n    "))
}

// MARK: - ⑨ 其余操作

do {
    // 继续 / 播放
    var w = liveF()
    w.remotePaused = true
    check("继续：远程暂停着、没文件 → 远程放开", w.press(.resume, "F") == [.clearHold, .remoteResume("F")])
    var w2 = liveF()
    w2.remotePaused = true
    w2.files = ["F"]
    let r2 = w2.press(.resume, "F")
    check("继续：远程暂停着、有文件 → 按停住的位置切本地放、再放开服务端",
          r2 == [.clearHold, .handoff("F", delta: 0, paused: false), .remoteResume("F")], "\(r2)")
    check("继续后只有本地出声", w2.localAudible && !w2.remoteAudible)
    var ducked = liveF()
    ducked.files = ["F", "OLD"]
    ducked.localFid = "OLD"
    ducked.localPlaying = true
    check("播放：远程推着 F 但本端压着（本地在放别的）→ 切到 F", ducked.press(.resume, "F") == [.clearHold, .handoff("F", delta: 0, paused: false)])
    var duckedNoFile = liveF()
    duckedNoFile.localFid = "OLD"
    duckedNoFile.localPlaying = true
    check("播放：远程推着 F 压着、F 没文件 → 停本地把远程还回来", duckedNoFile.press(.resume, "F") == [.clearHold, .localStop])
    var done = World()
    done.files = ["X"]
    check("播放：不在放、有文件 → 本地从头放", done.press(.resume, "X") == [.clearHold, .localPlay("X")])
    var gone = World()
    gone.localFid = "OLD"
    check("播放：不在放、没文件 → 停本地、远程重播（取不到再 cc.audio）",
          gone.press(.resume, "X") == [.clearHold, .localStop, .remoteReplay("X")])
    var playing = liveF()
    check("播放：在出声的再按继续不动", playing.press(.resume, "F") == [.clearHold])

    // 重播
    var rp = liveF()
    rp.files = ["F"]
    rp.remotePaused = true
    check("重播：有文件本地从头放；服务端还停在这段就一起放开（不然它一直等着）",
          rp.press(.replay, "F") == [.clearHold, .localPlay("F"), .remoteResume("F")])
    var rp2 = World()
    rp2.localFid = "Z"
    check("重播：没文件 → 停本地、远程重播", rp2.press(.replay, "X") == [.clearHold, .localStop, .remoteReplay("X")])
    var empty = World()
    check("重播：一颗键什么都没有 → 远程重播当前段", empty.press(.replay, nil) == [.clearHold, .remoteReplay(nil)])

    // 停止
    var st = liveF()
    st.files = ["F"]
    st.apply(.handoff("F", delta: 0, paused: false))
    check("停止：本地、远程一起停", st.press(.stop, nil) == [.clearHold, .localStop, .remoteStop] && st.silent)
    var st2 = liveF()
    st2.localFid = "X"
    st2.localPlaying = true
    check("停止点名 X：远程推的是别的段不去停它", st2.press(.stop, "X") == [.clearHold, .localStop])

    // 当前段
    check("当前段：本地在放优先", R.currentFid(R.Snapshot(localFid: "L", localPlaying: true, remoteActive: true, remoteFid: "G")) == "L")
    check("当前段：本地停着、远程在出声 → 远程", R.currentFid(R.Snapshot(localFid: "L", remoteActive: true, remoteFid: "G")) == "G")
    check("当前段：远程压着不算出声 → 本地装着的",
          R.currentFid(R.Snapshot(localFid: "L", remoteActive: true, remoteFid: "G", ducked: true)) == "L")
    check("当前段：都没 → 远程记着的（可重播）", R.currentFid(R.Snapshot(remoteFid: "G")) == "G")
    check("当前段：什么都没有 nil", R.currentFid(R.Snapshot()) == nil)
    check("一颗键什么都没有：暂停 → holdNext、继续不动",
          R.decide(.toggle, fid: nil, hasFile: { _ in false }, R.Snapshot()) == []
            && R.decide(.pause, fid: nil, hasFile: { _ in false }, R.Snapshot()) == [.holdNext])

    // 比例
    check("比例：10/100", R.ratio(10, total: 100) == 0.1)
    check("比例：夹在 ±1", R.ratio(500, total: 100) == 1 && R.ratio(-500, total: 100) == -1)
    check("比例：总长未知 ±15%", R.ratio(10, total: nil) == 0.15 && R.ratio(-10, total: 0) == -0.15)

    // 服务端在不在管
    check("服务端在管：远程推着同一段", R.serverTracks(R.Snapshot(remoteActive: true, remoteFid: "F"), "F"))
    check("服务端在管：轮到 App 本地播的段", R.serverTracks(R.Snapshot(turnFid: "F"), "F"))
    check("服务端不管：远程播完了（active=false）", !R.serverTracks(R.Snapshot(remoteActive: false, remoteFid: "F"), "F"))
}

// MARK: - ⑩ 暂停 / 继续 / 跳过（Chris 12-14 22:49 拍板）

do {
    // 暂停 ＝ 整个队列停：只停这段，不让服务端往下走（原来「一按暂停就跳下一段」不要了）。
    var w = liveF()
    w.serverQueue = ["G", "H"]
    let p = w.press(.pause, "F")
    check("⑩ 暂停只停这段：不发跳过", p == [.remotePause("F")], "\(p)")
    check("⑩ 暂停之后安静、还停在 F、后面的一段没动", w.silent && w.remoteFid == "F" && w.remotePaused
          && w.serverQueue == ["G", "H"] && w.serverSkipped.isEmpty, "\(w)")
    // 继续：从停住的位置接着放，队列不动。
    let r = w.press(.resume, "F")
    check("⑩ 继续：放开 F，接着往下", r == [.clearHold, .remoteResume("F")] && w.remoteAudible && w.remoteFid == "F"
          && w.remotePos == 40 && w.serverQueue == ["G", "H"], "\(r) \(w)")
}

do {
    // 跳过正在放的直播段 → 下一段立刻开播。
    var w = liveF()
    w.serverQueue = ["G"]
    let a = w.press(.skip, "F")
    check("⑩ 跳过在放的：告诉服务端跳 F", a == [.clearHold, .remoteSkip("F")], "\(a)")
    check("⑩ 跳过之后下一段 G 在出声", w.remoteAudible && w.remoteFid == "G", "\(w)")
}

do {
    // 暂停着跳过（直播段暂停时装到本地停住了）：本地那份停掉（按钮回到「播放」、可重播），下一段直接放、不停着。
    var w = liveF()
    w.files = ["F"]
    w.serverQueue = ["G"]
    w.press(.pause, "F")
    check("前提：F 本地装着停着、服务端停着", w.localFid == "F" && !w.localPlaying && w.remotePaused)
    let a = w.press(.skip, "F")
    check("⑩ 暂停着跳过：停本地、跳服务端", a == [.clearHold, .localStop, .remoteSkip("F")], "\(a)")
    check("⑩ 暂停着跳过 ＝ 跳过＋继续：G 在出声、不是停着", w.remoteAudible && w.remoteFid == "G" && !w.remotePaused, "\(w)")
    check("⑩ F 不再装在本地（按钮回到「播放」），文件还在可重播", w.localFid == nil && w.files.contains("F"))
}

do {
    // 轮到 App 本地播的段在放：跳过 ＝ 停本地 ＋ 告诉服务端（服务端那边不再等这段播完）。
    var w = World()
    w.files = ["F"]
    w.localFid = "F"
    w.localPlaying = true
    w.turnFid = "F"
    w.serverQueue = ["G"]
    let a = w.press(.skip, "F")
    check("⑩ 跳过本地播的段：停本地、跳服务端", a == [.clearHold, .localStop, .remoteSkip("F")], "\(a)")
    check("⑩ 下一段 G 开播", w.remoteFid == "G" && w.remoteAudible && w.localFid == nil, "\(w)")
}

do {
    // 一颗键（耳机「下一曲」/ AirPods 双击）：不点名 ＝ 当前段。
    var w = liveF()
    w.serverQueue = ["G"]
    check("⑩ 一颗键跳过认当前段", w.press(.skip, nil) == [.clearHold, .remoteSkip("F")] && w.remoteFid == "G")
    var e = World()
    e.hold = true
    let a = e.press(.skip, nil)
    check("⑩ 什么都不知道（两段之间暂停着）：不点名跳 ＝ 取消「下一段先停住」",
          a == [.clearHold, .remoteSkip("")] && !e.hold, "\(a)")
    check("⑩ 跳过不折进切换（切换途中按的跳过照常排队）", R.fold(.skip, wantPaused: true) == nil)
}

// MARK: - ⑪ 最后一段也能跳（Chris 12-21 13:49）

do {
    // 最后一段在放（后面没排着的）：⏭ 能按，按了 ＝ 直接播完、结束播放 —— 不重播、不跳到别处。
    for paused in [false, true] {
        var w = liveF()
        w.files = ["F"]
        if paused { w.press(.pause, "F") }
        let tag = paused ? "暂停着" : "在放"
        check("⑪ 最后一段\(tag)：⏭ 画、能按", R.skipButton(w.snapshot, "F") == (true, true))
        let a = w.press(.skip, "F")
        check("⑪ 最后一段\(tag)：发跳过（不发重播）", a.contains(.remoteSkip("F"))
              && !a.contains { if case .remoteReplay = $0 { return true }; return false }, "\(a)")
        check("⑪ 最后一段\(tag)：按完安静、服务端空了、本地也没装着", w.silent && !w.remoteActive && w.localFid == nil
              && !w.remotePaused, "\(w)")
        check("⑪ 最后一段\(tag)：⏭ 不再画（没有当前段）", R.skipButton(w.snapshot, "F") == (false, false))
    }
    // 轮到 App 本地播的最后一段。
    var w = World()
    w.files = ["F"]; w.localFid = "F"; w.localPlaying = true; w.turnFid = "F"
    check("⑪ 本地播的最后一段：⏭ 能按", R.skipButton(w.snapshot, "F") == (true, true))
    let a = w.press(.skip, "F")
    check("⑪ 本地播的最后一段：停本地、跳服务端、之后安静", a == [.clearHold, .localStop, .remoteSkip("F")]
          && w.silent && w.turnFid == nil && w.localFid == nil, "\(a) \(w)")
    // 一颗键（耳机「下一曲」/ 锁屏 ⏭）在最后一段上：同样结束。
    var k = liveF()
    check("⑪ 一颗键在最后一段：跳当前段、结束", k.press(.skip, nil) == [.clearHold, .remoteSkip("F")] && k.silent && !k.remoteActive)
}

do {
    // 气泡上的 ⏭
    let live = R.Snapshot(remoteActive: true, remoteFid: "F", queued: 2)
    check("⏭ 当前直播段、后面有段：画、能按", R.skipButton(live, "F") == (true, true))
    check("⏭ 当前直播段、后面没段：画、也能按（12-21 13:49）", R.skipButton(R.Snapshot(remoteActive: true, remoteFid: "F"), "F") == (true, true))
    check("⏭ 最后一段暂停着：画、能按", R.skipButton(R.Snapshot(remoteActive: true, remotePaused: true, remoteFid: "F"), "F") == (true, true))
    check("⏭ 最后一段轮到 App 本地播：画、能按", R.skipButton(R.Snapshot(localFid: "F", localPlaying: true, turnFid: "F"), "F") == (true, true))
    check("⏭ 能不能按跟后面排几段无关", (0...5).allSatisfy { n in
        R.skipButton(R.Snapshot(remoteActive: true, remoteFid: "F", queued: n), "F") == (true, true) })
    check("⏭ 暂停着也画（暂停着按 ＝ 跳过＋继续）",
          R.skipButton(R.Snapshot(remoteActive: true, remotePaused: true, remoteFid: "F", queued: 1), "F") == (true, true))
    check("⏭ 轮到 App 本地播的段：画", R.skipButton(R.Snapshot(localFid: "F", turnFid: "F", queued: 1), "F") == (true, true))
    check("⏭ 别的气泡（旧段、本地重播）：不画", R.skipButton(live, "OLD") == (false, false)
          && R.skipButton(R.Snapshot(localFid: "OLD", localPlaying: true, queued: 3), "OLD") == (false, false))
    check("⏭ 播完了（active=false）：不画", R.skipButton(R.Snapshot(remoteFid: "F", queued: 1), "F") == (false, false))
    check("⏭ 没 fid：不画", R.skipButton(live, nil) == (false, false))
}

// nonisolated 编译期断言：从非 MainActor 上下文能调（工程默认 MainActor 隔离）。
nonisolated func offMain() -> Bool { R.decide(.pause, fid: nil, hasFile: { _ in false }, R.Snapshot()) == [.holdNext] }
check("nonisolated 可用", offMain())

// 卡片里的录音和 bot 出声互斥（handoff §13.5 第 8 条）：只有「开始出声」才停卡片，对表 / 拖动 / 暂停不停
do {
    let f = CCPlaybackRules.startsAudible
    check("新的一段开始", f(false, "", true, "a"))
    check("接着放下一段", f(true, "a", true, "b"))
    check("暂停后继续", f(false, "a", true, "a"))
    check("同一段对表 / 拖动不算", !f(true, "a", true, "a"))
    check("暂停 / 放完不算", !f(true, "a", false, "a") && !f(true, "a", false, ""))
}

print("CCPlaybackRules: \(passed) 过 / \(failed) 挂")
exit(failed == 0 ? 0 : 1)
