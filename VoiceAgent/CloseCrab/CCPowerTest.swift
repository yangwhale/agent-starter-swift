import Foundation

/// iPhone 耗电对照测试的启动参数（2026-12-19，`UITests/run-power-ab.sh` 用）。**只在 Debug 构建生效**，
/// Release 里 `current` 永远是「没开」，下面这些参数一律被忽略。
///
/// 为什么不直接用 `-cc.onlineRooms jarvis` 这种 UserDefaults 参数域覆盖：参数域只管「读」，
/// App 里任何一次「写」（`syncOnline` 规范化、拉到名单后的 `applyDirectory`）都会落到**持久域**，
/// 写进去的正是参数给的那份临时值 —— 测完 Chris 的房间勾选就被改成了只剩一个。
/// 所以这里两件事一起做：
/// 1. **覆盖读**：房间勾选、当前房间、闲置休眠时长按参数给的算；
/// 2. **冻结写**：`-ccPowerTest YES` 时 `CCStore` 里这几项（以及静音名单）的 setter 什么都不写，
///    用户的持久化设置一个字节不动 —— 测完不用「恢复」，也就不存在恢复漏了的问题。
///
/// | 参数 | 值 | 作用 |
/// |---|---|---|
/// | `-ccPowerTest` | `YES` | 总开关：冻结写、开 `CCPowerMeter` 每分钟打点、根视图挂 `cc.power` 探针 |
/// | `-ccPowerRooms` | `all` / `active` / `a,b` | 连哪些房间：服务端名单全部 / 只连当前房间 / 指定名单（不在服务端名单里的丢掉） |
/// | `-ccPowerIdleMinutes` | `1` / `15` / `30` / `60` / `0` | 闲置休眠时长（`CCIdleSleepPolicy.Choice` 的 rawValue，0 ＝ 永不） |
/// | `-ccPowerDualPC` | `YES` | 关掉单 PeerConnection（回到每房间收发两条），做对照 |
/// | `-ccPowerTag` | 任意 `[A-Za-z0-9_-]` | 打点文件名里的场景名（`power-meter-<tag>.jsonl`） |
/// | `-ccPowerReport` | `YES` | 只挂 `cc.power` 探针、报**持久化**的设置（测前 / 测后核对用），不冻结、不打点、不覆盖 |
///
/// 纯 Foundation，离线测试：`Tests/CCPowerTestTests.swift`。
nonisolated enum CCPowerTest {
    struct Config: Equatable, Sendable {
        var enabled = false
        var report = false
        var rooms: String?
        var idleMinutes: Int?
        var dualPC = false
        var mute: String?
        var headsetControl: Bool?
        var audioOnly = false
        var noVP = false
        var tag = "run"

        /// 冻结持久化写入。只跟总开关走 —— `report` 模式是「看真实设置」，不能冻。
        var freezesSettings: Bool { enabled }
    }

    /// 从进程参数解析。参数形如 `-key value`（跟 UserDefaults 参数域同一个写法，XCUITest 的 `launchArguments` 原样给）。
    /// 子开关只在总开关开着时生效：漏传 `-ccPowerTest YES` 的话一律当没传，免得「只覆盖了读、没冻结写」。
    static func parse(_ args: [String]) -> Config {
        func value(_ key: String) -> String? {
            guard let i = args.firstIndex(of: "-" + key), i + 1 < args.count else { return nil }
            let v = args[i + 1].trimmingCharacters(in: .whitespaces)
            return v.isEmpty ? nil : v
        }
        func yes(_ key: String) -> Bool {
            guard let v = value(key)?.lowercased() else { return false }
            return ["yes", "true", "1"].contains(v)
        }
        var c = Config()
        c.report = yes("ccPowerReport")
        guard yes("ccPowerTest") else { return c }
        c.enabled = true
        c.rooms = value("ccPowerRooms")
        c.idleMinutes = value("ccPowerIdleMinutes").flatMap { Int($0) }
        c.dualPC = yes("ccPowerDualPC")
        c.mute = value("ccPowerMute")
        if let h = value("ccPowerHeadset")?.lowercased() {
            if ["on", "yes", "true", "1"].contains(h) { c.headsetControl = true }
            else if ["off", "no", "false", "0"].contains(h) { c.headsetControl = false }
        }
        c.audioOnly = yes("ccPowerAudioOnly")
        c.noVP = yes("ccPowerNoVP")
        if let t = value("ccPowerTag") {
            let ok = t.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
            if ok, t.count <= 40 { c.tag = t }
        }
        return c
    }

    /// 按 `-ccPowerRooms` 算「连哪些」和「话筒对着谁」。
    /// - `none`：0 个房间（配合 `-ccPowerAudioOnly YES` 做「0 房间但音频引擎开着」对照）。
    /// - `all`：服务端名单全部；当前房间不变。
    /// - `active`：只连当前房间。
    /// - `a,b`：只保留在服务端名单里的；当前房间不在其中时挪到名单第一个。全都不在 ⇒ 退回 `active`。
    /// 输出顺序跟服务端名单（同 `CCStore.onlineRooms` 的规矩）。
    static func resolve(spec: String, all: [String], savedActive: String) -> (online: [String], active: String) {
        let s = spec.trimmingCharacters(in: .whitespaces).lowercased()
        let active = all.contains(savedActive) ? savedActive : (all.first ?? savedActive)
        if s == "none" { return ([], active) }
        if s == "all" { return (all, active) }
        if s == "active" { return (all.isEmpty ? [] : [active], active) }
        let picked = Set(spec.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let online = all.filter { picked.contains($0) }
        guard let first = online.first else { return (all.isEmpty ? [] : [active], active) }
        return (online, online.contains(active) ? active : first)
    }

    /// 按 `-ccPowerMute` 算静音集合：`all` / `none` / `a,b`。
    static func resolveMute(spec: String, all: [String]) -> Set<String> {
        let s = spec.trimmingCharacters(in: .whitespaces).lowercased()
        if s == "all" { return Set(all) }
        if s == "none" { return [] }
        return Set(spec.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// 本进程的配置。Release 构建恒为「没开」。
    static let current: Config = {
        #if DEBUG
            return parse(ProcessInfo.processInfo.arguments)
        #else
            return Config()
        #endif
    }()
}
