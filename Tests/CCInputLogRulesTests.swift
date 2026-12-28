// 外设输入事件日志（Chris 12-22，WorkBuddy 桌面小键盘）的纯规则测试：
// HID 键码可读名、修饰键、字符不写原文、UIPress 相位 / 类型、各类行格式、音量、路由口、最近 30 条、滚轮攒批。
// 顺带钉住：这些行过一遍 `CCDiagLogRules.line` 不会被抹凭据的正则误伤（`keyCode=` 不是 `key=`）。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCInputLogRules.swift VoiceAgent/CloseCrab/CCDiagLogRules.swift /tmp/swtest/
//   cp Tests/CCInputLogRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCInputLogRules.swift CCDiagLogRules.swift main.swift -o t && ./t'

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

typealias R = CCInputLogRules

// MARK: - 键码可读名（HID 键盘页，照 HID Usage Tables 抄的锚点）

do {
    let anchors: [(Int, String)] = [
        (0x04, "A"), (0x1D, "Z"), (0x10, "M"),
        (0x1E, "1"), (0x26, "9"), (0x27, "0"),
        (0x28, "Return"), (0x29, "Escape"), (0x2A, "Backspace"), (0x2B, "Tab"), (0x2C, "Space"),
        (0x39, "CapsLock"), (0x3A, "F1"), (0x45, "F12"), (0x68, "F13"), (0x73, "F24"),
        (0x4F, "RightArrow"), (0x50, "LeftArrow"), (0x51, "DownArrow"), (0x52, "UpArrow"),
        (0x58, "KeypadEnter"), (0x59, "Keypad1"), (0x61, "Keypad9"), (0x62, "Keypad0"),
        (0x7F, "Mute"), (0x80, "VolumeUp"), (0x81, "VolumeDown"),
        (0x87, "International1"), (0x8F, "International9"), (0x90, "Lang1"), (0x98, "Lang9"),
        (0xE0, "LeftControl"), (0xE3, "LeftGUI"), (0xE7, "RightGUI"),
    ]
    for (u, n) in anchors {
        check("键码 0x\(String(u, radix: 16)) → \(n)", R.keyName(u) == n, R.keyName(u) ?? "nil")
    }
    // 区间两端外面一格不能被区间吞进去
    check("0x03 不是字母（区间下沿外）", R.keyName(0x03) == nil)
    check("0x00 认不出", R.keyName(0) == nil)
    check("0x82（LockingCapsLock）没收 → nil", R.keyName(0x82) == nil)
    check("0xE8 不是修饰键（区间上沿外）", R.keyName(0xE8) == nil)
    check("负数认不出", R.keyName(-1) == nil)
    check("0x99 不是 Lang（Lang 区间上沿外）", R.keyName(0x99) == nil)
    // 26 个字母各不相同且依次是 A…Z
    let letters = (0x04...0x1D).compactMap(R.keyName).joined()
    check("26 个字母依次 A…Z", letters == "ABCDEFGHIJKLMNOPQRSTUVWXYZ", letters)
    // 整张 0…255 表里有名字的互不重名
    let all = (0...255).compactMap(R.keyName)
    check("有名字的键码互不重名", Set(all).count == all.count, "\(all.count) vs \(Set(all).count)")

    check("keyDesc 带十进制、十六进制大写、名字", R.keyDesc(0x80) == "128(0x80 VolumeUp)", R.keyDesc(0x80))
    check("keyDesc 认不出写 ?", R.keyDesc(0xC8) == "200(0xC8 ?)", R.keyDesc(0xC8))
}

// MARK: - 修饰键

do {
    check("没修饰 ⇒ 无", R.modifiers(0) == "无")
    check("shift", R.modifiers(1 << 17) == "shift", R.modifiers(1 << 17))
    check("cmd+shift 按固定顺序", R.modifiers((1 << 20) | (1 << 17)) == "shift+cmd", R.modifiers((1 << 20) | (1 << 17)))
    check("六个全开", R.modifiers(0x3F << 16) == "caps+shift+ctrl+alt+cmd+numpad", R.modifiers(0x3F << 16))
    check("低位杂位不当修饰", R.modifiers(0xFFFF) == "无", R.modifiers(0xFFFF))
    check("alt 单独", R.modifiers(1 << 19) == "alt")
    check("ctrl 单独", R.modifiers(1 << 18) == "ctrl")
}

// MARK: - 字符不写原文（隐私）

do {
    check("空", R.charsSummary("") == "空")
    check("⭐ 可打印的只写长度，不写原文", R.charsSummary("a") == "可打印1字")
    check("⭐ 中文也不写原文", R.charsSummary("你好") == "可打印2字" && !R.charsSummary("你好").contains("你"))
    check("回车写码点", R.charsSummary("\r") == "U+000D", R.charsSummary("\r"))
    check("Esc 写码点", R.charsSummary("\u{1B}") == "U+001B")
    check("功能键私用区写码点（UIKeyInputUpArrow 那类）", R.charsSummary("\u{F700}") == "U+F700", R.charsSummary("\u{F700}"))
    check("私用区上沿 U+F8FF 也算功能键", R.charsSummary("\u{F8FF}") == "U+F8FF")
    check("私用区外一格 U+F900 算可打印", R.charsSummary("\u{F900}") == "可打印1字")
    check("DEL 写码点", R.charsSummary("\u{7F}") == "U+007F")
    check("空格算可打印（不写原文）", R.charsSummary(" ") == "可打印1字")
    check("混了可打印的 ⇒ 不写码点（防泄字）", R.charsSummary("a\r") == "可打印2字", R.charsSummary("a\r"))
    check("C1 控制字符写码点", R.charsSummary("\u{85}") == "U+0085")
    check("多个控制字符逗号分隔", R.charsSummary("\u{1B}\u{7F}") == "U+001B,U+007F")
}

// MARK: - UIPress 相位 / 类型

do {
    let phases = (0...4).map(R.pressPhase)
    check("五个相位名", phases == ["began", "changed", "stationary", "ended", "cancelled"], "\(phases)")
    check("未知相位原样写数", R.pressPhase(9) == "phase9")
    check("playPause = 6", R.pressType(6) == "playPause")
    check("select = 4", R.pressType(4) == "select")
    check("pageUp = 30 / pageDown = 31", R.pressType(30) == "pageUp" && R.pressType(31) == "pageDown")
    check("箭头 0…3", (0...3).map(R.pressType) == ["upArrow", "downArrow", "leftArrow", "rightArrow"])
    check("键盘键的 type 原样写数", R.pressType(2004) == "type2004")
}

// MARK: - 行格式

do {
    let g = R.gcKey(usage: 0x80, pressed: true, device: "WorkBuddy")
    check("GC 键盘按下", g == "GC键盘 ↓ 128(0x80 VolumeUp) 设备=WorkBuddy", g)
    check("GC 键盘抬起用 ↑", R.gcKey(usage: 4, pressed: false, device: "K").hasPrefix("GC键盘 ↑ 4(0x4 A)"),
          R.gcKey(usage: 4, pressed: false, device: "K"))
    check("设备名空写 ?", R.gcKey(usage: 4, pressed: true, device: "").hasSuffix("设备=?"))

    let u = R.uiPress(phase: 0, type: 2004, usage: 0x28, modifiers: 1 << 17, chars: "\r")
    check("UIKit 按键整行", u == "UIKit按键 began type2004 40(0x28 Return) 修饰=shift 字符=U+000D", u)
    let u2 = R.uiPress(phase: 3, type: 6, usage: nil, modifiers: 0, chars: nil)
    check("没 key 的 press", u2 == "UIKit按键 ended playPause 无key", u2)
    let u3 = R.uiPress(phase: 0, type: 2000, usage: 4, modifiers: 0, chars: "a")
    check("⭐ UIKit 行里不出现打出来的字", !u3.contains("字符=a") && u3.contains("可打印1字"), u3)
    check("chars nil 当空", R.uiPress(phase: 0, type: 0, usage: 4, modifiers: 0, chars: nil).hasSuffix("字符=空"))

    let r1 = R.remote(name: "toggle", handled: true, session: "S")
    check("遥控 已有处理", r1 == "遥控 toggle（已有处理）会话=S", r1)
    let r2 = R.remote(name: "seekForward", handled: false, detail: "type=begin", session: "S")
    check("遥控 未处理带细节", r2 == "遥控 seekForward（未处理→commandFailed）type=begin 会话=S", r2)
}

// MARK: - 音量

do {
    check("初值", R.volume(old: nil, new: 0.5) == "音量 初值 0.500", R.volume(old: nil, new: 0.5))
    let up = R.volume(old: 0.5, new: 0.5625)
    check("调大", up == "音量 0.500 → 0.562（↑ +0.062）" || up == "音量 0.500 → 0.563（↑ +0.063）", up)
    let dn = R.volume(old: 0.5, new: 0.4375)
    check("调小用 ↓ 带负号", dn.contains("↓") && dn.contains("-0.06"), dn)
    check("没变用 =", R.volume(old: 0.25, new: 0.25).contains("（= +0.000）"), R.volume(old: 0.25, new: 0.25))
    let rich = R.volume(old: 0.8, new: 0.9, outputRoute: "BluetoothHFP「Chris的AirPods 5」",
                        category: "PlayAndRecord/Default", trackVolumes: "jarvis-speaker:1.00",
                        voiceProcessing: "en=false/bypass=false")
    check("音量带路由与远端 trackVol", rich.contains("出=[BluetoothHFP「Chris的AirPods 5」]")
          && rich.contains("类别=PlayAndRecord/Default")
          && rich.contains("远端trackVol=[jarvis-speaker:1.00]")
          && rich.contains("vp=en=false/bypass=false"), rich)
    let djiVol = R.volume(old: 0.5, new: 0.5625, outputRoute: "BluetoothA2DP「AirPods」uid=bt1",
                          category: "PlayAndRecord/Default",
                          inputRoute: "USBAudio「DJI Mic Mini」uid=AppleUSBAudioEngine:DJI:1",
                          appState: .locked, externalMic: "开(DJI Mic Mini)", deltaMs: 420)
    check("音量带前后台/锁屏状态、输入路由、外接麦、5位步长与间隔",
          djiVol.contains("步长=+0.06250 间隔=420ms")
          && djiVol.contains("状态=锁屏")
          && djiVol.contains("入=[USBAudio「DJI Mic Mini」uid=AppleUSBAudioEngine:DJI:1]")
          && djiVol.contains("外接麦=开(DJI Mic Mini)"), djiVol)
}

// MARK: - 应用状态 / 快门事件探针 / DJI 外接输入识别

do {
    check("锁屏优先于 foreground", R.appState(isLocked: true, rawState: 0) == .locked)
    check("未锁屏 0=前台 1=非活跃 2=后台",
          R.appState(isLocked: false, rawState: 0) == .foreground
          && R.appState(isLocked: false, rawState: 1) == .inactive
          && R.appState(isLocked: false, rawState: 2) == .background)
    check("快门探针模式：自动只在有外接输入时开",
          R.shouldEnableCaptureEvent(mode: .autoExternal, externalInputPresent: true) == true
          && R.shouldEnableCaptureEvent(mode: .autoExternal, externalInputPresent: false) == false)
    check("快门探针模式：强制开 / 关",
          R.shouldEnableCaptureEvent(mode: .alwaysOn, externalInputPresent: false) == true
          && R.shouldEnableCaptureEvent(mode: .off, externalInputPresent: true) == false)
    check("快门相位名", (0...2).map(R.capturePhase) == ["began", "ended", "cancelled"])
    check("未知快门相位原样写数", R.capturePhase(7) == "phase7")
    let ce = R.captureEvent(button: "primary(Vol+)", phase: 0, appState: .foreground,
                            inputRoute: "USBAudio「DJI Mic Mini」uid=u1 ch=1",
                            outputVolume: 0.5, shouldPlaySound: false)
    check("快门事件整行",
          ce == "快门事件 primary(Vol+) began 状态=前台 入=[USBAudio「DJI Mic Mini」uid=u1 ch=1] 音量=0.500 需播音=否", ce)
    let usbDJI = R.Port(type: "AVAudioSessionPortUSBAudio", name: "DJI Mic Mini", uid: "AppleUSBAudio:1", channels: 2)
    let usbOther = R.Port(type: "USBAudio", name: "Moma Lark", uid: "AppleUSBAudio:2", channels: 1)
    let builtIn = R.Port(type: "AVAudioSessionPortBuiltInMic", name: "iPhone 麦克风", uid: "Built-In", channels: 1)
    check("外接输入检测", R.hasExternalInput([builtIn, usbOther]) && !R.hasExternalInput([builtIn]))
    check("DJI 输入识别（忽略大小写且要求外接端口）",
          R.hasDJIInput([usbDJI]) && !R.hasDJIInput([usbOther]) && !R.hasDJIInput([builtIn]))
    let uWithState = R.uiPress(phase: 0, type: 2004, usage: 0x80, modifiers: 0, chars: nil, appState: .background)
    check("UIKit按键带状态", uWithState.hasSuffix("状态=后台"), uWithState)
    let gWithState = R.gcKey(usage: 0x80, pressed: true, device: "DJI", appState: .foreground)
    check("GC键盘带状态", gWithState.hasSuffix("状态=前台"), gWithState)
    let cs = R.captureSessionStatus(mode: .audioOnly, result: "仅音频Session running=true")
    check("快门探针 Session 状态行", cs == "快门探针Session 模式=仅音频Session 结果=仅音频Session running=true", cs)
    check("快门探针 Session 四档全覆盖", R.CaptureSessionMode.allCases.count == 4)
    check("测试标签四档", R.ProbeTag.allCases.map(\.rawValue) == ["无", "大疆连接键", "机身音量+", "AirPods滑动"])
    check("测试标签=无不改原行", R.withProbeTag("音量 0.500", tag: .none) == "音量 0.500")
    let tagged = R.withProbeTag("快门事件 primary began", tag: .djiButton)
    check("测试标签前置拼接", tagged == "[标签=大疆连接键] 快门事件 primary began", tagged)
    let rawMerged = "# header\n2026-12-28 [app] start\n2026-12-28 [CCInput] a\n2026-12-28 [CCHeadset] b\n2026-12-28 [CCInput] c"
    check("导出过滤只留 # 头与 [CCInput]",
          R.filterInputLines(rawMerged) == "# header\n2026-12-28 [CCInput] a\n2026-12-28 [CCInput] c")
}

// MARK: - Now Playing 推断

do {
    var hits = 0
    for rel in [false, true] { for idle in [false, true] { for mix in [false, true] {
        let v = R.nowPlayingLikely(released: rel, idleSuspended: idle, mixWithOthers: mix)
        if v { hits += 1 }
        check("Now Playing 真值表 rel=\(rel) idle=\(idle) mix=\(mix)", v == (!rel && !idle && !mix))
    } } }
    check("八种里只有一种能当", hits == 1)
}

// MARK: - 音频口 / 路由

do {
    let p = R.Port(type: "USBAudio", name: "WorkBuddy", uid: "AppleUSBAudioEngine:X:1", channels: 1)
    check("端口描述", R.portDesc(p) == "USBAudio「WorkBuddy」uid=AppleUSBAudioEngine:X:1 ch=1", R.portDesc(p))
    let q = R.Port(type: "AVAudioSessionPortBuiltInMic", name: "iPhone 麦克风", uid: "Built-In Microphone", channels: nil)
    check("去掉系统前缀、没 channels 写 ?", R.portDesc(q) == "BuiltInMic「iPhone 麦克风」uid=Built-In Microphone ch=?", R.portDesc(q))
    check("空列表写 无", R.portList([]) == "无")
    check("多个用 | 分隔、保持顺序", R.portList([p, q]).hasPrefix("USBAudio") && R.portList([p, q]).contains(" | BuiltInMic"))
    let line = R.route(reason: "newDeviceAvailable", inputs: [p], outputs: [], available: [q, p])
    check("路由整行", line == "路由 newDeviceAvailable 入=[\(R.portDesc(p))] 出=[无] 可选入=[\(R.portDesc(q)) | \(R.portDesc(p))]", line)
    let reasons = [0, 1, 2, 3, 4, 6, 7, 8].map(R.routeReason)
    check("路由原因名", reasons == ["unknown", "newDeviceAvailable", "oldDeviceUnavailable", "categoryChange", "override",
                                   "wakeFromSleep", "noSuitableRouteForCategory", "routeConfigurationChange"], "\(reasons)")
    check("5 没有定义 → 原样写数", R.routeReason(5) == "reason5")
}

// MARK: - 最近 30 条

do {
    var r = R.Recent()
    check("默认上限 30", r.cap == 30)
    for i in 1...45 { r.push("e\(i)") }
    check("⭐ 封顶 30", r.items.count == 30, "\(r.items.count)")
    check("⭐ 新的在前", r.items.first == "e45")
    check("留的是最近 30 条（最旧的是 e16）", r.items.last == "e16", r.items.last ?? "")
    var z = R.Recent(cap: 0)
    z.push("x")
    check("上限 0 什么都不留", z.items.isEmpty)
    var n = R.Recent(cap: -3)
    n.push("x")
    check("负上限按 0", n.cap == 0 && n.items.isEmpty)
    var one = R.Recent(cap: 1)
    one.push("a"); one.push("b")
    check("上限 1 只留最新", one.items == ["b"])
    var few = R.Recent(cap: 5)
    few.push("a"); few.push("b")
    check("不满时一条不丢", few.items == ["b", "a"])
}

// MARK: - 滚轮攒批

do {
    var b = R.ScrollBatch()
    check("空批 flush 出 nil", b.flush() == nil)
    check("第一个事件返回 true（该排 flush）", b.add(x: 0, y: -1) == true)
    check("第二个返回 false（别重复排）", b.add(x: 0, y: -2) == false)
    _ = b.add(x: 0.5, y: 0)
    let s = b.flush()
    check("攒成一行", s == "GC鼠标 滚轮 ×3 Σx=0.5 Σy=-3.0（↓）", s ?? "nil")
    check("flush 后清空", b.isEmpty && b.flush() == nil)
    check("清空后第一个又返回 true", b.add(x: 0, y: 2) == true)
    check("向上 ↑", b.flush()?.hasSuffix("（↑）") == true)
    _ = b.add(x: 3, y: 0)
    check("只有横向 →", b.flush()?.hasSuffix("（→）") == true)
    _ = b.add(x: -3, y: 0)
    check("横向负 ←", b.flush()?.hasSuffix("（←）") == true)
    _ = b.add(x: 1, y: 0); _ = b.add(x: -1, y: 0)
    check("抵消 =", b.flush()?.hasSuffix("（=）") == true)
}

// MARK: - 过一遍落盘规则不被误抹

do {
    let lines = [
        R.gcKey(usage: 0x80, pressed: true, device: "WorkBuddy Receiver"),
        R.uiPress(phase: 0, type: 2004, usage: 0x28, modifiers: 1 << 17, chars: "\r"),
        R.remote(name: "changePlaybackPosition", handled: false, detail: "pos=12.0s", session: "playAndRecord 混音=否"),
        R.route(reason: "newDeviceAvailable",
                inputs: [R.Port(type: "USBAudio", name: "WorkBuddy", uid: "AppleUSBAudioEngine:Tencent:WB:1", channels: 1)],
                outputs: [], available: []),
        R.volume(old: 0.5, new: 0.5625),
        R.captureEvent(button: "primary(Vol+)", phase: 0, appState: .foreground,
                       inputRoute: "USBAudio「DJI Mic Mini」uid=u1 ch=2", outputVolume: 0.5, shouldPlaySound: false),
        R.withProbeTag(R.volume(old: 0.5, new: 0.55, deltaMs: 600), tag: .djiButton),
    ]
    for l in lines {
        let out = CCDiagLogRules.line(date: Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "UTC")!,
                                      tag: R.tag, text: l)
        check("落盘后原样（没被凭据正则误抹）：\(l.prefix(20))", out.hasSuffix("[CCInput] \(l)\n"), out)
    }
    check("标签就是 CCInput 且干净", CCDiagLogRules.cleanTag(R.tag) == "CCInput")
}

nonisolated func readFromNonisolated() -> Int {
    // GCKeyboard / 音量 KVO 的回调不在主线程：规则必须能从 nonisolated 上下文调（编译过就算过）。
    var b = CCInputLogRules.ScrollBatch()
    _ = b.add(x: 0, y: 1)
    return CCInputLogRules.gcKey(usage: 4, pressed: true, device: "x").count
        + CCInputLogRules.volume(old: nil, new: 1).count
        + CCInputLogRules.route(reason: "r", inputs: [], outputs: [], available: []).count
        + CCInputLogRules.captureEvent(button: "primary", phase: 0, appState: .foreground, inputRoute: "x", outputVolume: 0.5).count
        + (b.flush()?.count ?? 0) + CCInputLogRules.tag.count
}
check("能从 nonisolated 上下文调（编译过就算过）", readFromNonisolated() > 0)

print(failed == 0 ? "✓ \(passed) 条全过" : "✗ \(failed) 条失败 / \(passed) 条通过")
exit(failed == 0 ? 0 : 1)
