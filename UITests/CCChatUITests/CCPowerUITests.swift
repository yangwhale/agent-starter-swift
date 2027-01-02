import XCTest

/// iPhone 耗电对照测试（2026-12-19）。每个测试只做「把手机摆成某个状态」然后就返回，
/// 后台计时和 xctrace 录制由 Mac 上的 `UITests/run-power-ab.sh` 掌控 —— 测试进程不陪跑 10 分钟，
/// 所以录制期间手机上没有 XCUITest 在戳屏幕。
///
/// 参数走环境变量（xcodebuild 把 `TEST_RUNNER_` 前缀去掉传进来）：
/// - `CC_POWER_SCENARIO`：S0 / S1 / S7 / S7-sleep / S7-dual（也是 App 打点文件名里的 tag）
/// - `CC_POWER_ROOMS`：all / active / a,b（S0 不用）
/// - `CC_POWER_IDLE`：闲置休眠分钟数（只有 S7-sleep 给 1）
/// - `CC_POWER_DUAL`：1 ＝ 关掉单 PeerConnection
/// - `CC_POWER_SNAP`：快照名（pre / post）
///
/// App 侧的启动参数见 `VoiceAgent/Modules/CrabFoundation/Rules/CCPowerTest.swift`：`-ccPowerTest YES` 时 App **不写**任何房间 / 休眠设置，
/// 所以不存在「测完恢复」这一步；`testPowerSnapshot` 在测前测后各读一次持久化原值，脚本比对两次是否一字不差。
final class CCPowerUITests: XCTestCase {
    private let hostBundleID = "com.higcp.closecrab.uitesthost"
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    // MARK: - 测前 / 测后快照（持久化设置原值）

    @MainActor
    func testPowerSnapshot() {
        let name = env["CC_POWER_SNAP"] ?? "snap"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-ccPowerReport", "YES", "-ccUITestKeepAwake", "YES"]
        app.launch()
        let probe = app.descendants(matching: .any)["cc.power"]
        guard probe.waitForExistence(timeout: 30) else {
            print("CCPOWER_SNAPSHOT NAME=\(name) LABEL=NO_PROBE VALUE=找不到 cc.power（装的是 Debug 构建吗？）")
            shot("snapshot-\(name)")
            app.terminate()
            return
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        print("CCPOWER_SNAPSHOT NAME=\(name) LABEL=\(probe.label) VALUE=\(ccOneLine(probe))")
        shot("snapshot-\(name)")
        app.terminate()   // report 模式的进程也不留给人用
    }

    // MARK: - 摆场景

    /// 冷启动 App（带场景参数）→ 等房间全连上并稳定 15 秒 → 把黑屏 host 拉到前台，App 进后台。
    /// S0：只关掉 App、拉 host。
    @MainActor
    func testPowerPrepare() {
        let sc = env["CC_POWER_SCENARIO"] ?? "S7"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        if sc == "S0" {
            holdForeground()
            RunLoop.current.run(until: Date().addingTimeInterval(3))
            print("CCPOWER_PREP SCENARIO=S0 LABEL=OK APP=\(stateName(app.state)) VALUE=App 已关，黑屏 host 在前台")
            shot("prep-S0")
            return
        }
        var args = ["-ccPowerTest", "YES", "-ccPowerTag", sc, "-ccPowerRooms", env["CC_POWER_ROOMS"] ?? "all",
                    "-ccUITestKeepAwake", "YES"]
        if let m = env["CC_POWER_IDLE"], !m.isEmpty { args += ["-ccPowerIdleMinutes", m] }
        if env["CC_POWER_DUAL"] == "1" { args += ["-ccPowerDualPC", "YES"] }
        if let mute = env["CC_POWER_MUTE"], !mute.isEmpty { args += ["-ccPowerMute", mute] }
        if let hs = env["CC_POWER_HEADSET"], !hs.isEmpty { args += ["-ccPowerHeadset", hs] }
        if env["CC_POWER_AUDIO_ONLY"] == "1" { args += ["-ccPowerAudioOnly", "YES"] }
        if env["CC_POWER_NO_VP"] == "1" { args += ["-ccPowerNoVP", "YES"] }
        app.launchArguments = args
        app.launch()

        let probe = app.descendants(matching: .any)["cc.power"]
        guard probe.waitForExistence(timeout: 30) else {
            print("CCPOWER_PREP SCENARIO=\(sc) LABEL=NO_PROBE VALUE=找不到 cc.power（装的是 Debug 构建吗？）")
            shot("prep-\(sc)-noprobe")
            return
        }
        let roomsSpec = (env["CC_POWER_ROOMS"] ?? "all").trimmingCharacters(in: .whitespaces).lowercased()
        // 等「连上数 ＝ 要连的数」，最多 120 秒；之后再稳 15 秒（进房后的补拉 / 订阅收尾），期间掉了就重新等
        let deadline = Date().addingTimeInterval(120)
        var stableSince: Date?
        var label = probe.label
        while Date() < deadline {
            label = probe.label
            if let (c, w) = connected(label), (roomsSpec == "none" ? (w == 0 && c == 0) : (w > 0 && c == w)) {
                if stableSince == nil { stableSince = Date() }
                if Date().timeIntervalSince(stableSince!) >= 15 { break }
            } else {
                stableSince = nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        let ok = stableSince.map { Date().timeIntervalSince($0) >= 15 } ?? false
        let value = ccOneLine(probe)
        shot("prep-\(sc)-fg")
        holdForeground()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        print("CCPOWER_PREP SCENARIO=\(sc) LABEL=\(ok ? "OK" : "NOT_ALL_CONNECTED") APP=\(stateName(app.state)) "
            + "PROBE=\(label) VALUE=\(value)")
        shot("prep-\(sc)-bg")
    }

    /// 后台阶段结束时看一眼 App 的状态（`runningBackgroundSuspended` ＝ 被 iOS 挂起了，S7-sleep 期望如此）。不碰 App。
    @MainActor
    func testPowerCheck() {
        let sc = env["CC_POWER_SCENARIO"] ?? "?"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        let host = XCUIApplication(bundleIdentifier: hostBundleID)
        print("CCPOWER_CHECK SCENARIO=\(sc) APP=\(stateName(app.state)) HOST=\(stateName(host.state))")
        // xcodebuild 每次跑测试可能重装 host（重装会杀掉正在前台的它）：这里重新拉一次，免得测完露出主屏、30 秒后自动锁屏
        if host.state != .runningForeground { holdForeground() }
    }

    /// 可选的最后一组：锁屏（私有 API `pressLockButton`，没有就什么都不做）。锁了以后没人能解锁，**只能放在最后**。
    @MainActor
    func testPowerLock() {
        let dev = XCUIDevice.shared
        let sel = NSSelectorFromString("pressLockButton")
        if dev.responds(to: sel) {
            _ = dev.perform(sel)
            print("CCPOWER_LOCK LABEL=PRESSED")
        } else {
            print("CCPOWER_LOCK LABEL=UNSUPPORTED VALUE=XCUIDevice 没有 pressLockButton，靠自动锁定")
        }
    }

    /// 收尾：关掉带测试参数的 App 和黑屏 host，按正常方式（不带任何参数）重新拉起 App 让它照常连房间，再回主屏。
    @MainActor
    func testPowerFinish() {
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        let host = XCUIApplication(bundleIdentifier: hostBundleID)
        app.terminate()
        host.terminate()
        app.launchArguments = []
        app.launch()
        RunLoop.current.run(until: Date().addingTimeInterval(15))
        shot("finish-app-normal")
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        print("CCPOWER_FINISH LABEL=DONE APP=\(stateName(app.state)) VALUE=测试参数进程已关，App 已按正常方式重启并回到后台")
    }

    // MARK: - 小工具

    @MainActor
    private func holdForeground() {
        let host = XCUIApplication(bundleIdentifier: hostBundleID)
        host.launchArguments = ["-ccPowerHold", "YES"]
        host.launch()
    }

    /// `test connected=3/7 want=7 …` → (3, 7)。want 以 App 算出来的「要连几个」为准。
    private func connected(_ label: String) -> (Int, Int)? {
        guard let r = label.range(of: #"connected=(\d+)/(\d+) want=(\d+)"#, options: .regularExpression) else { return nil }
        let parts = label[r].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return (parts[0], parts[2])
    }

    private func stateName(_ s: XCUIApplication.State) -> String {
        switch s {
        case .unknown: "unknown"
        case .notRunning: "notRunning"
        case .runningBackgroundSuspended: "suspended"
        case .runningBackground: "background"
        case .runningForeground: "foreground"
        @unknown default: "other"
        }
    }

    /// 截图进 Runner 容器的 Documents/ccui-shots（`run-power-ab.sh` 拉回），同时挂进 xcresult。
    @MainActor
    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ccui-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: dir.appendingPathComponent("power-\(name).png"))
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
