import Foundation

/// 外设输入事件日志的纯规则（只依赖 Foundation，离线测过：`Tests/CCInputLogRulesTests.swift`）。
/// 观察那一半（GCKeyboard / UIKit 按键 / 遥控命令 / 音量 / 路由 / 配件）在 `CCInputProbe`，只在 iOS。
///
/// ## 为什么有这个（Chris 12-22）
///
/// 腾讯 WorkBuddy 桌面小键盘（一个旋钮、三个键：麦克风 / 对勾 / 叉，内置麦克风）经一个 USB-C 无线接收器
/// 插 iPhone。它到底发什么 —— HID 键盘码、Consumer Control 媒体键、音量键、鼠标滚轮，还是只是个 USB 麦 ——
/// **全没确认**。这一期只采集：每一路可能的输入都记一行进 `CCDiagLog`（标签 `CCInput`），按一下就知道走的哪条。
///
/// ## 隐私（照 `CCDiagLogRules`）
///
/// 按键码可以写（Chris 明确允许）；**按键产生的字符不写原文** —— 外接键盘在输入框里打字时
/// `UIKey.characters` 就是正文。只写长度，控制字符 / 功能键私用区（U+F700…U+F8FF）这种不可打印的才写码点。
nonisolated enum CCInputLogRules {
    /// 落盘标签。`grep '\[CCInput\]'` 一把捞。
    static let tag = "CCInput"
    /// 诊断页「外设输入」显示几条。
    static let recentCap = 30

    // MARK: - 键码可读名

    /// HID 键盘页（usage page 0x07）的 usage → 名字。`GCKeyCode.rawValue` 和 `UIKeyboardHIDUsage.rawValue`
    /// 都就是这个数（Apple 头文件 GCKeyCodes.h / UIKeyConstants.h 按 HID Usage Tables 定义）。
    /// 认不出的返回 nil。
    static func keyName(_ usage: Int) -> String? {
        switch usage {
        case 0x04...0x1D:   // a…z
            return String(UnicodeScalar(UInt8(0x41 + usage - 0x04)))
        case 0x1E...0x26:   // 1…9
            return String(usage - 0x1E + 1)
        case 0x27: return "0"
        case 0x3A...0x45:   // F1…F12
            return "F\(usage - 0x3A + 1)"
        case 0x68...0x73:   // F13…F24
            return "F\(usage - 0x68 + 13)"
        case 0x59...0x61:   // Keypad1…Keypad9
            return "Keypad\(usage - 0x59 + 1)"
        case 0x87...0x8F:   // International1…9
            return "International\(usage - 0x87 + 1)"
        case 0x90...0x98:   // LANG1…9
            return "Lang\(usage - 0x90 + 1)"
        default:
            return named[usage]
        }
    }

    private static let named: [Int: String] = [
        0x28: "Return", 0x29: "Escape", 0x2A: "Backspace", 0x2B: "Tab", 0x2C: "Space",
        0x2D: "Minus", 0x2E: "Equal", 0x2F: "LeftBracket", 0x30: "RightBracket", 0x31: "Backslash",
        0x32: "NonUSPound", 0x33: "Semicolon", 0x34: "Quote", 0x35: "Grave", 0x36: "Comma",
        0x37: "Period", 0x38: "Slash", 0x39: "CapsLock",
        0x46: "PrintScreen", 0x47: "ScrollLock", 0x48: "Pause", 0x49: "Insert", 0x4A: "Home",
        0x4B: "PageUp", 0x4C: "DeleteForward", 0x4D: "End", 0x4E: "PageDown",
        0x4F: "RightArrow", 0x50: "LeftArrow", 0x51: "DownArrow", 0x52: "UpArrow",
        0x53: "NumLock", 0x54: "KeypadSlash", 0x55: "KeypadAsterisk", 0x56: "KeypadMinus",
        0x57: "KeypadPlus", 0x58: "KeypadEnter", 0x62: "Keypad0", 0x63: "KeypadPeriod",
        0x64: "NonUSBackslash", 0x65: "Application", 0x66: "Power", 0x67: "KeypadEqual",
        0x74: "Execute", 0x75: "Help", 0x76: "Menu", 0x77: "Select", 0x78: "Stop", 0x79: "Again",
        0x7A: "Undo", 0x7B: "Cut", 0x7C: "Copy", 0x7D: "Paste", 0x7E: "Find",
        // ⭐ 键盘页自带的三个音量键。旋钮如果走「键盘页」发音量，GCKeyboard 能看到这三个码；
        //    如果走 Consumer 页（0x0C 的 0xE9 / 0xEA），iOS 直接当系统音量处理，键盘这一路看不到，只会在音量 KVO 里体现。
        0x7F: "Mute", 0x80: "VolumeUp", 0x81: "VolumeDown",
        0x85: "KeypadComma",
        0xE0: "LeftControl", 0xE1: "LeftShift", 0xE2: "LeftAlt", 0xE3: "LeftGUI",
        0xE4: "RightControl", 0xE5: "RightShift", 0xE6: "RightAlt", 0xE7: "RightGUI",
    ]

    /// `128(0x80 VolumeUp)`；认不出 `200(0xC8 ?)`。
    static func keyDesc(_ usage: Int) -> String {
        "\(usage)(0x\(String(usage, radix: 16, uppercase: true)) \(keyName(usage) ?? "?"))"
    }

    // MARK: - 修饰键 / 字符 / UIPress

    /// `UIKeyModifierFlags.rawValue` → `shift+cmd`；没有 ⇒ `无`。位定义同 `NSEvent.ModifierFlags`。
    static func modifiers(_ raw: Int) -> String {
        let table: [(Int, String)] = [(1 << 16, "caps"), (1 << 17, "shift"), (1 << 18, "ctrl"),
                                      (1 << 19, "alt"), (1 << 20, "cmd"), (1 << 21, "numpad")]
        let names = table.filter { raw & $0.0 != 0 }.map(\.1)
        return names.isEmpty ? "无" : names.joined(separator: "+")
    }

    /// 按键产生的字符，**不写原文**：空 ⇒ `空`；全是不可打印（控制字符 / 功能键私用区 U+F700…U+F8FF /
    /// DEL）⇒ 写码点 `U+F700`；含可打印的 ⇒ 只写 `可打印N字`。
    static func charsSummary(_ s: String) -> String {
        if s.isEmpty { return "空" }
        let scalars = Array(s.unicodeScalars)
        let unprintable = scalars.allSatisfy { v in
            v.value < 0x20 || v.value == 0x7F || (0x80...0x9F).contains(v.value) || (0xF700...0xF8FF).contains(v.value)
        }
        if unprintable {
            return scalars.map { "U+" + String(format: "%04X", $0.value) }.joined(separator: ",")
        }
        return "可打印\(s.count)字"
    }

    /// `UIPress.Phase.rawValue`：began 0 / changed 1 / stationary 2 / ended 3 / cancelled 4。
    static func pressPhase(_ raw: Int) -> String {
        switch raw {
        case 0: return "began"
        case 1: return "changed"
        case 2: return "stationary"
        case 3: return "ended"
        case 4: return "cancelled"
        default: return "phase\(raw)"
        }
    }

    /// `UIPress.PressType.rawValue`（遥控器那套）。键盘键通常不在表里，原样写数。
    static func pressType(_ raw: Int) -> String {
        switch raw {
        case 0: return "upArrow"
        case 1: return "downArrow"
        case 2: return "leftArrow"
        case 3: return "rightArrow"
        case 4: return "select"
        case 5: return "menu"
        case 6: return "playPause"
        case 30: return "pageUp"
        case 31: return "pageDown"
        default: return "type\(raw)"
        }
    }

    // MARK: - 应用状态 / 快门事件探针（DJI Mic Mini 2 等音量+快门信号摸底）

    /// 事件发生时的前后台 / 锁屏状态。
    enum AppState: String, Equatable, Sendable {
        case foreground = "前台"
        case inactive = "非活跃"
        case background = "后台"
        case locked = "锁屏"
    }

    /// `UIApplication.State.rawValue`（active 0 / inactive 1 / background 2）＋ 锁屏标记 → 状态名。
    static func appState(isLocked: Bool, rawState: Int) -> AppState {
        if isLocked { return .locked }
        switch rawState {
        case 0: return .foreground
        case 1: return .inactive
        default: return .background
        }
    }

    /// `AVCaptureEventInteraction`（iOS 17.2+）探针开关模式。
    /// - `autoExternal`：只在检测到 USB / 线路输入外接麦时启用，平时完全不影响机身音量键。
    /// - `alwaysOn`：强制启用（供诊断页对照测机身音量键）。
    /// - `off`：关闭（对照测纯 KVO / UIPress 路径）。
    enum CaptureEventMode: String, CaseIterable, Equatable, Sendable {
        case autoExternal = "自动(外接麦)"
        case alwaysOn = "强制开"
        case off = "关"
    }

    static func shouldEnableCaptureEvent(mode: CaptureEventMode, externalInputPresent: Bool) -> Bool {
        switch mode {
        case .autoExternal: externalInputPresent
        case .alwaysOn: true
        case .off: false
        }
    }

    /// `AVCaptureEventInteraction` 探针配套的 `AVCaptureSession` 实验模式（只在诊断页手动切换，默认无 Session）。
    /// 用于真机实测 iOS 17.2+ 是否要求活跃的 `AVCaptureSession` 或相机权限才派发快门事件。
    enum CaptureSessionMode: String, CaseIterable, Equatable, Sendable {
        case none = "无Session"
        case empty = "空Session"
        case audioOnly = "仅音频Session"
        case camera = "相机Session(对照)"
    }

    /// 诊断日志一行：`快门探针Session 模式=仅音频Session 结果=已运行(无相机权限)`。
    static func captureSessionStatus(mode: CaptureSessionMode, result: String) -> String {
        "快门探针Session 模式=\(mode.rawValue) 结果=\(result)"
    }

    /// 外设探针「测试标签」：选中后每条事件日志自动带上当前标签，方便事后按来源切片对比。
    enum ProbeTag: String, CaseIterable, Equatable, Sendable {
        case none = "无"
        case djiButton = "大疆连接键"
        case phoneVolumeUp = "机身音量+"
        case airpodsSwipe = "AirPods滑动"
    }

    /// 给事件行加上测试标签；选「无」时原样返回。
    static func withProbeTag(_ line: String, tag: ProbeTag) -> String {
        guard tag != .none else { return line }
        return "[标签=\(tag.rawValue)] \(line)"
    }

    /// 从合并诊断日志里抽出所有 `[CCInput]` 行（保留 `#` 开头的导出头），供「导出外设日志」直接导出。
    static func filterInputLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.hasPrefix("#") || $0.contains("[\(tag)]") }
            .joined(separator: "\n")
    }

    /// `AVCaptureEventPhase.rawValue`：began 0 / ended 1 / cancelled 2。
    static func capturePhase(_ raw: Int) -> String {
        switch raw {
        case 0: return "began"
        case 1: return "ended"
        case 2: return "cancelled"
        default: return "phase\(raw)"
        }
    }

    /// `AVCaptureEventInteraction` 收到一次事件：`快门事件 primary began 状态=前台 入=[USBAudio「DJI Mic Mini」…] 音量=0.500`。
    static func captureEvent(
        button: String,
        phase: Int,
        appState: AppState,
        inputRoute: String,
        outputVolume: Float,
        shouldPlaySound: Bool? = nil
    ) -> String {
        var s = "快门事件 \(button) \(capturePhase(phase)) 状态=\(appState.rawValue)"
            + " 入=[\(inputRoute.isEmpty ? "无" : inputRoute)]"
            + " 音量=\(String(format: "%.3f", outputVolume))"
        if let shouldPlaySound {
            s += " 需播音=\(shouldPlaySound ? "是" : "否")"
        }
        return s
    }

    /// 输入端口列表里有没有外接 USB / 线路输入。
    static func hasExternalInput(_ ports: [Port]) -> Bool {
        ports.contains {
            let t = $0.type.replacingOccurrences(of: "AVAudioSessionPort", with: "")
            return t == "USBAudio" || t == "LineIn"
        }
    }

    /// 输入端口列表里有没有名字或 uid 含 DJI 的外接输入（用于摸底日志标记）。
    static func hasDJIInput(_ ports: [Port]) -> Bool {
        ports.contains {
            let t = $0.type.replacingOccurrences(of: "AVAudioSessionPort", with: "")
            guard t == "USBAudio" || t == "LineIn" else { return false }
            return $0.name.localizedCaseInsensitiveContains("dji")
                || $0.uid.localizedCaseInsensitiveContains("dji")
        }
    }

    // MARK: - 行

    /// GameController 键盘一个键：`GC键盘 ↓ 128(0x80 VolumeUp) 设备=WorkBuddy`。
    static func gcKey(usage: Int, pressed: Bool, device: String, appState: AppState? = nil) -> String {
        var s = "GC键盘 \(pressed ? "↓" : "↑") \(keyDesc(usage)) 设备=\(device.isEmpty ? "?" : device)"
        if let appState { s += " 状态=\(appState.rawValue)" }
        return s
    }

    /// UIKit 窗口上看到的一个 press。`usage` nil ＝ 这个 press 没有 `key`（不是键盘键）。
    static func uiPress(
        phase: Int,
        type: Int,
        usage: Int?,
        modifiers mods: Int,
        chars: String?,
        appState: AppState? = nil
    ) -> String {
        var s = "UIKit按键 \(pressPhase(phase)) \(pressType(type))"
        if let usage {
            s += " \(keyDesc(usage)) 修饰=\(modifiers(mods)) 字符=\(charsSummary(chars ?? ""))"
        } else {
            s += " 无key"
        }
        if let appState { s += " 状态=\(appState.rawValue)" }
        return s
    }

    /// 系统遥控命令（`MPRemoteCommandCenter`）收到：`遥控 toggle（已有处理）会话=…`。
    static func remote(name: String, handled: Bool, detail: String = "", session: String) -> String {
        "遥控 \(name)（\(handled ? "已有处理" : "未处理→commandFailed")）\(detail.isEmpty ? "" : detail + " ")会话=\(session)"
    }

    /// 系统音量：`音量 0.500 → 0.563（↑ +0.063）`；可选附带 5 位精度步长、与上次变化间隔、前后台/锁屏状态、输入/出声路由、外接麦状态、会话类别、远端 track.volume 与 voice processing 状态。
    static func volume(
        old: Float?,
        new: Float,
        outputRoute: String? = nil,
        category: String? = nil,
        trackVolumes: String? = nil,
        voiceProcessing: String? = nil,
        inputRoute: String? = nil,
        appState: AppState? = nil,
        externalMic: String? = nil,
        deltaMs: Int? = nil
    ) -> String {
        let n = String(format: "%.3f", new)
        var s: String
        if let old {
            let d = new - old
            let arrow = d > 0 ? "↑" : d < 0 ? "↓" : "="
            s = "音量 \(String(format: "%.3f", old)) → \(n)（\(arrow) \(String(format: "%+.3f", d))）"
            if let deltaMs {
                s += " 步长=\(String(format: "%+.5f", d)) 间隔=\(deltaMs)ms"
            }
        } else {
            s = "音量 初值 \(n)"
        }
        if let appState { s += " 状态=\(appState.rawValue)" }
        if let inputRoute, !inputRoute.isEmpty { s += " 入=[\(inputRoute)]" }
        if let outputRoute, !outputRoute.isEmpty { s += " 出=[\(outputRoute)]" }
        if let externalMic, !externalMic.isEmpty { s += " 外接麦=\(externalMic)" }
        if let category, !category.isEmpty { s += " 类别=\(category)" }
        if let trackVolumes, !trackVolumes.isEmpty { s += " 远端trackVol=[\(trackVolumes)]" }
        if let voiceProcessing, !voiceProcessing.isEmpty { s += " vp=\(voiceProcessing)" }
        return s
    }

    /// 能不能当 Now Playing（**推断**，系统没有公开 API 问）：会话没交还、没闲置休眠、不混音。
    /// 混音（`mixWithOthers`）的会话当不了 Now Playing —— 2026-09-24 真机上踩过（见 `CCNowPlaying`）。
    static func nowPlayingLikely(released: Bool, idleSuspended: Bool, mixWithOthers: Bool) -> Bool {
        !released && !idleSuspended && !mixWithOthers
    }

    // MARK: - 音频口

    struct Port: Equatable {
        var type: String
        var name: String
        var uid: String
        /// nil ＝ 系统没给 channels。
        var channels: Int?
    }

    /// `USBAudio「WorkBuddy」uid=AppleUSBAudioEngine:… ch=1`。端口类型去掉系统前缀。
    static func portDesc(_ p: Port) -> String {
        let t = p.type.replacingOccurrences(of: "AVAudioSessionPort", with: "")
        return "\(t)「\(p.name)」uid=\(p.uid) ch=\(p.channels.map(String.init) ?? "?")"
    }

    static func portList(_ ps: [Port]) -> String {
        ps.isEmpty ? "无" : ps.map(portDesc).joined(separator: " | ")
    }

    /// `AVAudioSession.RouteChangeReason.rawValue` → 名字。
    static func routeReason(_ raw: Int) -> String {
        switch raw {
        case 0: return "unknown"
        case 1: return "newDeviceAvailable"
        case 2: return "oldDeviceUnavailable"
        case 3: return "categoryChange"
        case 4: return "override"
        case 6: return "wakeFromSleep"
        case 7: return "noSuitableRouteForCategory"
        case 8: return "routeConfigurationChange"
        default: return "reason\(raw)"
        }
    }

    /// 路由一行：原因 ＋ 当前输入 / 输出 ＋ 全部可选输入。
    static func route(reason: String, inputs: [Port], outputs: [Port], available: [Port]) -> String {
        "路由 \(reason) 入=[\(portList(inputs))] 出=[\(portList(outputs))] 可选入=[\(portList(available))]"
    }

    // MARK: - 诊断页最近 N 条

    /// 新的在前，最多 `cap` 条。
    struct Recent: Equatable {
        let cap: Int
        private(set) var items: [String] = []
        init(cap: Int = CCInputLogRules.recentCap) { self.cap = max(0, cap) }
        mutating func push(_ line: String) {
            guard cap > 0 else { return }
            items.insert(line, at: 0)
            if items.count > cap { items.removeLast(items.count - cap) }
        }
    }

    // MARK: - 鼠标滚轮攒批

    /// 旋钮要是走鼠标滚轮，转一圈几十个事件 —— 攒一小段（调用方 0.3 秒后 `flush`）合成一行：
    /// `GC鼠标 滚轮 ×12 Σx=0.0 Σy=-12.0（↓）`。
    struct ScrollBatch: Equatable {
        private(set) var count = 0
        private(set) var sumX: Double = 0
        private(set) var sumY: Double = 0

        var isEmpty: Bool { count == 0 }

        /// 加一个事件；返回 true ＝ 这是这一批的第一个（调用方该排一次 flush）。
        mutating func add(x: Double, y: Double) -> Bool {
            count += 1
            sumX += x
            sumY += y
            return count == 1
        }

        /// 出一行并清空；空的返回 nil。
        mutating func flush() -> String? {
            guard count > 0 else { return nil }
            let dir = sumY > 0 ? "↑" : sumY < 0 ? "↓" : sumX > 0 ? "→" : sumX < 0 ? "←" : "="
            let s = "GC鼠标 滚轮 ×\(count) Σx=\(String(format: "%.1f", sumX)) Σy=\(String(format: "%.1f", sumY))（\(dir)）"
            self = ScrollBatch()
            return s
        }
    }
}
