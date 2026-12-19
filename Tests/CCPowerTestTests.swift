// 耗电对照测试启动参数（`CCPowerTest`，2026-12-19）的测试。
//
// 要害：
//   ① 子开关只在总开关 `-ccPowerTest YES` 开着时生效（漏了总开关 ⇒ 不覆盖读也不冻结写，不会出现「只覆盖了读」）；
//   ② 冻结写只跟总开关走，`-ccPowerReport` 不冻；
//   ③ `-ccPowerRooms` 三种写法：all / active / 名单；名单里不在服务端名单的丢掉，全丢光退回 active；
//      当前房间不在名单里挪到名单第一个；输出按服务端名单顺序；
//   ④ tag 只收 [A-Za-z0-9_-] 且 ≤40 字符（它进文件名）。
//
// 跑法（-D DEBUG 不影响这里：被测的 parse / resolve 不看编译条件）：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCPowerTest.swift /tmp/swtest/
//   cp Tests/CCPowerTestTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor -D DEBUG \
//                CCPowerTest.swift main.swift -o t && ./t'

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

typealias P = CCPowerTest

// ① 总开关
let none = P.parse(["VoiceAgent"])
check("不带参数 ⇒ 全关", none == P.Config() && !none.freezesSettings)
let noMaster = P.parse(["x", "-ccPowerRooms", "active", "-ccPowerIdleMinutes", "1", "-ccPowerDualPC", "YES"])
check("⭐ 没有总开关 ⇒ 子开关一律不生效", noMaster.rooms == nil && noMaster.idleMinutes == nil && !noMaster.dualPC
      && !noMaster.enabled && !noMaster.freezesSettings)
let full = P.parse(["x", "-ccPowerTest", "YES", "-ccPowerRooms", "all", "-ccPowerIdleMinutes", "1",
                    "-ccPowerDualPC", "YES", "-ccPowerTag", "S7-sleep"])
check("总开关开 ⇒ 子开关全读到", full.enabled && full.rooms == "all" && full.idleMinutes == 1 && full.dualPC
      && full.tag == "S7-sleep")
check("⭐ 总开关开 ⇒ 冻结写", full.freezesSettings)
check("YES / true / 1 都算开", ["YES", "true", "1", "yes"].allSatisfy { P.parse(["-ccPowerTest", $0]).enabled })
check("NO / 0 / 空 / 缺值 不算开",
      !P.parse(["-ccPowerTest", "NO"]).enabled && !P.parse(["-ccPowerTest", "0"]).enabled
      && !P.parse(["-ccPowerTest", ""]).enabled && !P.parse(["-ccPowerTest"]).enabled)
check("idle 不是数字 ⇒ nil", P.parse(["-ccPowerTest", "YES", "-ccPowerIdleMinutes", "abc"]).idleMinutes == nil)
check("没给 DualPC ⇒ 单连接", !P.parse(["-ccPowerTest", "YES"]).dualPC)

// ② report 不冻
let rep = P.parse(["-ccPowerReport", "YES"])
check("⭐ report 模式不冻结、不算开", rep.report && !rep.enabled && !rep.freezesSettings)
check("report 模式下带的 rooms 也不生效", P.parse(["-ccPowerReport", "YES", "-ccPowerRooms", "active"]).rooms == nil)

// ③ resolve
let all = ["bunny", "jarvis", "hulk", "tommy"]
check("all ⇒ 全部、当前不变", P.resolve(spec: "all", all: all, savedActive: "hulk") == (all, "hulk"))
check("ALL 大小写无关", P.resolve(spec: " ALL ", all: all, savedActive: "hulk").online == all)
check("⭐ active ⇒ 只连当前", P.resolve(spec: "active", all: all, savedActive: "jarvis") == (["jarvis"], "jarvis"))
check("active 但当前不在名单 ⇒ 名单第一个", P.resolve(spec: "active", all: all, savedActive: "gone") == (["bunny"], "bunny"))
check("名单 ⇒ 按服务端顺序", P.resolve(spec: "tommy,bunny", all: all, savedActive: "bunny") == (["bunny", "tommy"], "bunny"))
check("⭐ 当前不在名单 ⇒ 挪到名单第一个", P.resolve(spec: "tommy,hulk", all: all, savedActive: "bunny") == (["hulk", "tommy"], "hulk"))
check("名单里有下架的 ⇒ 丢掉", P.resolve(spec: "jarvis, ghost", all: all, savedActive: "jarvis") == (["jarvis"], "jarvis"))
check("名单全下架 ⇒ 退回 active", P.resolve(spec: "ghost", all: all, savedActive: "hulk") == (["hulk"], "hulk"))
check("服务端名单空 ⇒ 空", P.resolve(spec: "all", all: [], savedActive: "x").online.isEmpty
      && P.resolve(spec: "active", all: [], savedActive: "x").online.isEmpty)

// ④ tag
check("tag 合法", P.parse(["-ccPowerTest", "YES", "-ccPowerTag", "S1_a-2"]).tag == "S1_a-2")
check("⭐ tag 带斜杠 ⇒ 用默认", P.parse(["-ccPowerTest", "YES", "-ccPowerTag", "../x"]).tag == "run")
check("tag 过长 ⇒ 用默认", P.parse(["-ccPowerTest", "YES", "-ccPowerTag", String(repeating: "a", count: 41)]).tag == "run")

// ⑤ 新增对照参数（mute / headset / audioOnly / noVP / rooms=none）
let noMasterNew = P.parse(["x", "-ccPowerMute", "all", "-ccPowerHeadset", "off", "-ccPowerAudioOnly", "YES", "-ccPowerNoVP", "YES"])
check("没总开关时新子开关不生效", noMasterNew.mute == nil && noMasterNew.headsetControl == nil && !noMasterNew.audioOnly && !noMasterNew.noVP)
let ext = P.parse(["x", "-ccPowerTest", "YES", "-ccPowerRooms", "none", "-ccPowerMute", "all",
                   "-ccPowerHeadset", "off", "-ccPowerAudioOnly", "YES", "-ccPowerNoVP", "YES"])
check("新子开关全读到", ext.rooms == "none" && ext.mute == "all" && ext.headsetControl == false && ext.audioOnly && ext.noVP)
check("headset=on 解析为 true", P.parse(["-ccPowerTest", "YES", "-ccPowerHeadset", "on"]).headsetControl == true)
check("rooms=none ⇒ 空在线列表", P.resolve(spec: "none", all: all, savedActive: "hulk").online.isEmpty)
check("mute=all ⇒ 全部静音", P.resolveMute(spec: "all", all: all) == Set(all))
check("mute=none ⇒ 空静音", P.resolveMute(spec: "none", all: all).isEmpty)
check("mute=jarvis,tommy ⇒ 指定静音", P.resolveMute(spec: "jarvis, tommy", all: all) == Set(["jarvis", "tommy"]))

// CCStore（nonisolated）的 getter / setter 要读 `current` —— 编译期断言，编过就算过
nonisolated func readCurrentFromNonisolatedContext() -> Bool { CCPowerTest.current.freezesSettings }
check("current 能从 nonisolated 上下文读（编译过就算过）", readCurrentFromNonisolatedContext() == false)

print(failed == 0 ? "✓ \(passed) 条全过" : "✗ \(failed) 条失败 / \(passed) 条通过")
exit(failed == 0 ? 0 : 1)
