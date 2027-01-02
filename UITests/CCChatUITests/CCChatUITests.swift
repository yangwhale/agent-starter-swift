import XCTest

/// 第 1 步起的界面回归（设计稿 §6 第 1 步、§7.2）。App 带 `-ccUITest YES` 启动，打开 `CCUITestScreen`。
/// 日志里每轮一行 `CCUI_<用例>_ROUND=i/n LABEL=… VALUE=…`，脚本按它数通过 / 失败。
final class CCChatUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    private func launch() -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-ccUITest", "YES"]
        app.launch()
        return (app, app.descendants(matching: .any)["cc.probe"])
    }

    @MainActor
    private func wait(_ probe: XCUIElement, labelIn labels: [String], timeout: TimeInterval) -> Bool {
        let pred = NSPredicate(format: "label IN %@", labels)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: pred, object: probe)], timeout: timeout) == .completed
    }

    @MainActor
    private func wait(_ probe: XCUIElement, labelPrefix p: String, timeout: TimeInterval) -> Bool {
        let pred = NSPredicate(format: "label BEGINSWITH %@", p)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: pred, object: probe)], timeout: timeout) == .completed
    }

    @MainActor
    func testEmojiPickerEditsDraft() throws {
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.launchArguments = ["-ccUITest", "YES", "-ccUITestSystemKeyboard", "YES"]
        app.launch()
        defer { app.terminate() }
        let input = app.textViews["cc.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 20))
        input.tap()
        let key = app.keys.matching(NSPredicate(format: "label ==[c] %@", "h")).firstMatch
        try XCTSkipUnless(key.waitForExistence(timeout: 5), "需要苹果英文软键盘")
        key.tap()
        let draft = try XCTUnwrap(input.value as? String)
        func openEmojiPicker() {
            let plus = app.buttons["cc.plus"]
            XCTAssertTrue(plus.waitForExistence(timeout: 5))
            plus.tap()
            let picker = app.buttons["cc.emoji"]
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            picker.tap()
        }
        openEmojiPicker()
        let witty = app.buttons["cc.emoji.😏"]
        XCTAssertTrue(witty.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["常用短句"].exists)
        witty.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, draft + "😏")
        openEmojiPicker()
        let people = app.buttons["cc.emoji.category.手势与人物"]
        XCTAssertTrue(people.waitForExistence(timeout: 5))
        people.tap()
        let wave = app.buttons["cc.emoji.👋🏽"]
        XCTAssertTrue(wave.waitForExistence(timeout: 5))
        wave.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, draft + "😏👋🏽")
        openEmojiPicker()
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, draft + "😏👋🏽")
    }

    /// U5 / U6（18:29 切走回来黑屏）：页面自己切走 / 切回 6 次，第 1 次是冷启动后第一次（≤ 300 ms），其余 ≤ 150 ms。
    @MainActor
    func testU5BlankIphone5Rounds() {
        var out: [String] = []
        for r in 1 ... 5 {
            let (app, probe) = launch()
            let btn = app.buttons["uitest.U5"]
            guard btn.waitForExistence(timeout: 20) else {
                print("CCUI_U5_ROUND=\(r)/5 LABEL=ERROR VALUE=uitest.U5 not found")
                out.append("ERROR")
                continue
            }
            btn.tap()
            let done = wait(probe, labelIn: ["PASS", "FAIL"], timeout: 60)
            let label = probe.exists ? probe.label : "MISSING"
            print("CCUI_U5_ROUND=\(r)/5 LABEL=\(done ? label : "TIMEOUT") VALUE=\(ccOneLine(probe))")
            out.append(done ? label : "TIMEOUT")
            XCTAssertEqual(label, "PASS", "U5 round \(r)")
        }
        print("CCUI_U5_SUMMARY=\(out.joined(separator: ","))")
    }

    /// U1（18:38 发出去往下沉、消失）＋ U11（18:41 发送后键盘收起）：真点输入框、真打字回车，连发三条「hi」。
    /// 键盘被收了（旧代码）就像人一样再点一下输入框，接着发下一条；结论由 App 内探针给。
    @MainActor
    func testU1U11SendIphone5Rounds() {
        var out: [String] = []
        for r in 1 ... 5 {
            let (app, probe) = launch()
            let arm = app.buttons["uitest.send"]
            guard arm.waitForExistence(timeout: 20) else {
                print("CCUI_SEND_ROUND=\(r)/5 LABEL=ERROR VALUE=uitest.send not found")
                out.append("ERROR")
                continue
            }
            arm.tap()
            guard wait(probe, labelIn: ["armed", "ERROR"], timeout: 15), probe.label == "armed" else {
                print("CCUI_SEND_ROUND=\(r)/5 LABEL=ERROR VALUE=\(ccOneLine(probe))")
                out.append("ERROR")
                continue
            }
            let input = app.textViews["cc.input"]
            var kbAfter: [Bool] = []
            for _ in 1 ... 3 {
                if !app.keyboards.firstMatch.exists {
                    input.tap()
                    _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
                    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
                }
                input.typeText("hi\n")
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
                kbAfter.append(app.keyboards.firstMatch.exists)
            }
            app.buttons["uitest.finish"].tap()
            let done = wait(probe, labelPrefix: "DONE", timeout: 15)
            let label = probe.exists ? probe.label : "MISSING"
            let kb = kbAfter.map { $0 ? "在" : "收了" }.joined(separator: "/")
            // KEYBOARD_AFTER_SEND 是 XCUITest 的 app.keyboards，第三方输入法下查不到（r2 实测），只作参考；判定以 App 内的系统键盘通知为准
            print("CCUI_SEND_ROUND=\(r)/5 LABEL=\(done ? label : "TIMEOUT") XCUI_KEYBOARD_UNRELIABLE=\(kb) VALUE=\(ccOneLine(probe))")
            out.append(done ? label : "TIMEOUT")
            XCTAssertTrue(label.contains("U1=PASS"), "U1 round \(r)")
            XCTAssertTrue(label.contains("U11=PASS"), "U11 round \(r)")
        }
        print("CCUI_SEND_SUMMARY=\(out.joined(separator: ","))")
    }

    // MARK: - 真数据冒烟（连测试 bot jarvis-lab，不是判定测试：截图 ＋ 计数给人看）

    @MainActor
    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ccui-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: dir.appendingPathComponent("\(name).png"))
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// 打开 jarvis-lab 房间的聊天页，连发三条「hi」，截图并数「hi」气泡。房间名由启动参数临时指定（不改 App 存的设置）。
    @MainActor
    func testRealJarvisLabSmoke() {
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-cc.rooms", "jarvis-lab", "-cc.room", "jarvis-lab", "-cc.onlineRooms", "jarvis-lab",
                               "-cc.chatInputVoice", "NO", "-ccUITestKeepAwake", "YES"]
        app.launch()
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        // 手机在被人用（r2：23:04 Chris 正在用别的 App，我们的 App 被切到后台）⇒ 立刻停，不点、不打字、不截别人的屏
        guard app.state == .runningForeground else {
            print("CCUI_REAL LABEL=NOT_FOREGROUND VALUE=App 不在前台（手机可能正被人使用），没做任何操作")
            return
        }
        shot("01-launched")
        // 手机上先是会话列表：点进 jarvis-lab（显示名可能不是房间名原样，按包含找）
        let cell = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'jarvis' AND label CONTAINS[c] 'lab'")).firstMatch
        if !app.textViews["cc.input"].exists, cell.waitForExistence(timeout: 5) { cell.tap() }
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        guard app.state == .runningForeground else {
            print("CCUI_REAL LABEL=NOT_FOREGROUND VALUE=进房间途中 App 被切走，停")
            return
        }
        shot("02-room")
        let input = app.textViews["cc.input"]
        guard input.waitForExistence(timeout: 10) else {
            print("CCUI_REAL LABEL=NO_INPUT VALUE=找不到输入框（看 02-room.png）")
            return
        }
        let hiBefore = app.textViews.matching(NSPredicate(format: "value == 'hi'")).count
        input.tap()
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        var kb: [String] = []
        for _ in 1 ... 3 {
            if !app.keyboards.firstMatch.exists { input.tap(); RunLoop.current.run(until: Date().addingTimeInterval(0.6)) }
            input.typeText("hi\n")
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            kb.append(app.keyboards.firstMatch.exists ? "在" : "收了")
        }
        guard app.state == .runningForeground else { print("CCUI_REAL LABEL=NOT_FOREGROUND"); return }
        shot("03-sent")
        RunLoop.current.run(until: Date().addingTimeInterval(25))
        shot("04-after-25s")
        let hiAfter = app.textViews.matching(NSPredicate(format: "value == 'hi'")).count
        let cells = app.collectionViews["cc.chatList"].cells.count
        print("CCUI_REAL LABEL=DONE VISIBLE_HI_BEFORE=\(hiBefore) VISIBLE_HI_AFTER=\(hiAfter) XCUI_KEYBOARD_UNRELIABLE=\(kb.joined(separator: "/")) VISIBLE_CELLS=\(cells)")
        // 往上翻两屏，看一键到底按钮
        let list = app.collectionViews["cc.chatList"]
        if list.exists {
            list.swipeDown(velocity: .fast)
            list.swipeDown(velocity: .fast)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            shot("05-scrolled-up")
            let btn = app.buttons["cc.toBottom"]
            print("CCUI_REAL TOBOTTOM_EXISTS=\(btn.exists) VALUE=\(btn.exists ? String(describing: btn.value ?? "") : "-")")
            if btn.exists { btn.tap(); RunLoop.current.run(until: Date().addingTimeInterval(1)); shot("06-to-bottom") }
        }
        defer { app.terminate() }   // 带测试启动参数的进程不能留给人接着用（见 testRealSmokeG 末尾）
        // 切到后台再回来（18:29 黑屏）
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.activate()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        shot("07-back-300ms")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        shot("08-back-1800ms")
    }

    // MARK: - 一次连续跑完（Chris 放下手机充电时用）

    /// 设备锁着 / App 没到前台 ⇒ true（调用方立刻停，报「锁屏」，不出假结果）。
    @MainActor
    private func lockedOrAway(_ app: XCUIApplication, _ tag: String) -> Bool {
        if app.wait(for: .runningForeground, timeout: 8) { return false }
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let locked = sb.otherElements["CoverSheetView"].exists || sb.staticTexts["Swipe up to open"].exists
            || sb.staticTexts["向上轻扫以打开"].exists
        print("CCUI_ALL STEP=\(tag) LABEL=\(locked ? "LOCKED" : "NOT_FOREGROUND") VALUE=\(locked ? "锁屏" : "App 不在前台（手机可能正被人使用）")，停")
        return true
    }

    /// U5（切回来不黑）→ U1/U11（连发三条、键盘按系统通知判）在同一次启动里接着跑，再换真数据冒烟（jarvis-lab）。
    /// 全程 App 在前台、不自动锁屏（测试页和真数据冒烟都关了自动锁屏）；每段开头先查锁屏 / 前台。
    @MainActor
    func testIphoneAllOnce() {
        let (app, probe) = launch()
        if lockedOrAway(app, "launch") { return }
        // U5 / U6
        let u5 = app.buttons["uitest.U5"]
        if u5.waitForExistence(timeout: 20) {
            u5.tap()
            let done = wait(probe, labelIn: ["PASS", "FAIL"], timeout: 60)
            print("CCUI_ALL STEP=U5 LABEL=\(done ? probe.label : "TIMEOUT") VALUE=\(ccOneLine(probe))")
        } else {
            print("CCUI_ALL STEP=U5 LABEL=ERROR VALUE=uitest.U5 not found")
        }
        if lockedOrAway(app, "U1U11") { return }
        // U1 / U11（同一次启动接着跑）
        app.buttons["uitest.send"].tap()
        if wait(probe, labelIn: ["armed", "ERROR"], timeout: 15), probe.label == "armed" {
            let input = app.textViews["cc.input"]
            input.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1.0))
            for _ in 1 ... 3 {
                input.typeText("hi\n")
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
            app.buttons["uitest.finish"].tap()
            let done = wait(probe, labelPrefix: "DONE", timeout: 15)
            print("CCUI_ALL STEP=U1U11 LABEL=\(done ? probe.label : "TIMEOUT") VALUE=\(ccOneLine(probe))")
        } else {
            print("CCUI_ALL STEP=U1U11 LABEL=ERROR VALUE=\(ccOneLine(probe))")
        }
        // 真数据冒烟（换启动参数，得重启一次 App）
        testRealJarvisLabSmoke()
        print("CCUI_ALL STEP=END")
        XCUIApplication(bundleIdentifier: ccAppBundleID).terminate()
    }

    // MARK: - 键盘对照（r6：发送时键盘掉到 0 再弹回，是发送方式、清空方式还是输入法）

    @MainActor
    private func keyboardRun(_ app: XCUIApplication, _ probe: XCUIElement, arm: String, button: Bool, tag: String,
                             insertOnly: Bool = false) {
        if lockedOrAway(app, tag) { return }
        app.buttons[arm].tap()
        guard wait(probe, labelIn: ["armed", "ERROR"], timeout: 15), probe.label == "armed" else {
            print("CCUI_KB MODE=\(tag) LABEL=ERROR VALUE=\(ccOneLine(probe))")
            return
        }
        let input = app.textViews["cc.input"]
        input.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        for _ in 1 ... 3 {
            if insertOnly {
                app.buttons["uitest.insertOnly"].tap()
            } else if button {
                input.typeText("hi")
                app.buttons["uitest.sendNow"].tap()
            } else {
                input.typeText("hi\n")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
        app.buttons["uitest.finish"].tap()
        let done = wait(probe, labelPrefix: "DONE", timeout: 15)
        print("CCUI_KB MODE=\(tag) LABEL=\(done ? probe.label : "TIMEOUT") VALUE=\(ccOneLine(probe))")
    }

    /// 四组各发三条，每组只改一个变量：A 回车＋整段赋值清空（现状）、B 按钮发送、C 按编辑操作清空、A-sys 不许第三方键盘。
    @MainActor
    func testKeyboardMatrix() {
        var (app, probe) = launch()
        if lockedOrAway(app, "launch") { return }
        guard app.buttons["uitest.send"].waitForExistence(timeout: 20) else {
            print("CCUI_KB MODE=launch LABEL=ERROR VALUE=测试页没出来")
            return
        }
        keyboardRun(app, probe, arm: "uitest.send", button: false, tag: "A")
        keyboardRun(app, probe, arm: "uitest.arm.B", button: true, tag: "B")
        keyboardRun(app, probe, arm: "uitest.arm.C", button: false, tag: "C")
        // 系统键盘对照：重启一次，带不许第三方键盘的参数
        app.terminate()
        app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.launchArguments = ["-ccUITest", "YES", "-ccUITestSystemKeyboard", "YES"]
        app.launch()
        probe = app.descendants(matching: .any)["cc.probe"]
        guard app.buttons["uitest.send"].waitForExistence(timeout: 20) else {
            print("CCUI_KB MODE=A-sys LABEL=ERROR VALUE=测试页没出来")
            return
        }
        keyboardRun(app, probe, arm: "uitest.send", button: false, tag: "A-sys")
        print("CCUI_KB STEP=END")
        app.terminate()   // 带测试启动参数的进程不能留给人接着用
    }

    /// r7 二分：A（现状）→ E（回车只清空输入框，不写仓库、不动列表）→ F（只往列表插一行，不碰输入框）。
    /// 结论看每组的「键盘高度变化」和「响应者记录」（所有 UIResponder 的 become / resign / reloadInputViews ＋ 键盘通知时的第一响应者）。
    @MainActor
    func testKeyboardBisect() {
        let (app, probe) = launch()
        if lockedOrAway(app, "launch") { return }
        guard app.buttons["uitest.send"].waitForExistence(timeout: 20) else {
            print("CCUI_KB MODE=launch LABEL=ERROR VALUE=测试页没出来")
            return
        }
        keyboardRun(app, probe, arm: "uitest.send", button: false, tag: "A")
        keyboardRun(app, probe, arm: "uitest.arm.E", button: false, tag: "E")
        keyboardRun(app, probe, arm: "uitest.arm.F", button: false, tag: "F", insertOnly: true)
        print("CCUI_KB STEP=END")
        app.terminate()   // 带测试启动参数的进程不能留给人接着用
    }

    // MARK: - r8：键盘掉是不是 typeText（模拟硬件键盘）造成的假象

    @MainActor
    private func armAndFocus(_ app: XCUIApplication, _ probe: XCUIElement, _ tag: String) -> XCUIElement? {
        if lockedOrAway(app, tag) { return nil }
        app.buttons["uitest.send"].tap()
        guard wait(probe, labelIn: ["armed", "ERROR"], timeout: 15), probe.label == "armed" else {
            print("CCUI_KB MODE=\(tag) LABEL=ERROR VALUE=\(ccOneLine(probe))")
            return nil
        }
        let input = app.textViews["cc.input"]
        input.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        return input
    }

    @MainActor
    private func finish(_ app: XCUIApplication, _ probe: XCUIElement, _ tag: String) {
        app.buttons["uitest.finish"].tap()
        let done = wait(probe, labelPrefix: "DONE", timeout: 15)
        print("CCUI_KB MODE=\(tag) LABEL=\(done ? probe.label : "TIMEOUT") VALUE=\(ccOneLine(probe))")
    }

    /// H：App 自己往输入框插字再发（不经 typeText）；F：只插行看首帧（已跳过「已提交未渲染」帧）；
    /// G：重启后只许苹果键盘，逐个点软键盘上的 h、i 和发送键（不经 typeText）。
    @MainActor
    func testKeyboardVerify() {
        var (app, probe) = launch()
        if lockedOrAway(app, "launch") { return }
        guard app.buttons["uitest.send"].waitForExistence(timeout: 20) else {
            print("CCUI_KB MODE=launch LABEL=ERROR VALUE=测试页没出来")
            return
        }
        // H
        if armAndFocus(app, probe, "H") != nil {
            for _ in 1 ... 3 {
                app.buttons["uitest.hookSend"].tap()
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
            finish(app, probe, "H")
        }
        // F（盖帧复核）
        keyboardRun(app, probe, arm: "uitest.arm.F", button: false, tag: "F", insertOnly: true)
        // G：只许苹果键盘，逐个点键
        app.terminate()
        app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.launchArguments = ["-ccUITest", "YES", "-ccUITestSystemKeyboard", "YES"]
        app.launch()
        probe = app.descendants(matching: .any)["cc.probe"]
        guard app.buttons["uitest.send"].waitForExistence(timeout: 20) else {
            print("CCUI_KB MODE=G LABEL=ERROR VALUE=测试页没出来")
            return
        }
        if armAndFocus(app, probe, "G") != nil {
            let kb = app.keyboards.firstMatch
            let sendKey = kb.buttons.matching(NSPredicate(format: "label IN %@", ["send", "Send", "发送", "return", "Return", "换行"])).firstMatch
            func key(_ c: String) -> XCUIElement { app.keys.matching(NSPredicate(format: "label ==[c] %@", c)).firstMatch }
            guard kb.waitForExistence(timeout: 5), key("h").exists, sendKey.exists else {
                print("CCUI_KB MODE=G LABEL=ERROR VALUE=苹果键盘上找不到 h / 发送键（keys=\(app.keys.count)）")
                return
            }
            for _ in 1 ... 3 {
                key("h").tap()
                key("i").tap()
                sendKey.tap()
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
            finish(app, probe, "G")
        }
        print("CCUI_KB STEP=END")
        app.terminate()   // 带测试启动参数的进程不能留给人接着用
    }

    // MARK: - 上线冒烟（真 App、真房间；不用 typeText：只许苹果键盘、逐个点键，键盘读数可信）

    /// 房间名由环境变量给：`TEST_RUNNER_CC_ROOM=jarvis xcodebuild …`（xcodebuild 把 TEST_RUNNER_ 前缀去掉传给测试），默认 jarvis-lab。
    /// 发一条「ok」：会让 bot 开一轮，正式房间上只发这一条。
    @MainActor
    func testRealSmokeG() {
        let room = ProcessInfo.processInfo.environment["CC_ROOM"] ?? "jarvis-lab"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-cc.rooms", room, "-cc.room", room, "-cc.onlineRooms", room,
                               "-cc.chatInputVoice", "NO", "-ccUITestKeepAwake", "YES", "-ccUITestSystemKeyboard", "YES"]
        app.launch()
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        guard app.state == .runningForeground else {
            print("CCUI_SMOKE ROOM=\(room) LABEL=NOT_FOREGROUND VALUE=App 不在前台或锁屏，没做任何操作")
            return
        }
        shot("s1-launched")
        let words = room.split(separator: "-").map(String.init)
        let fmt = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " AND ")
        let cell = app.staticTexts.containing(NSPredicate(format: fmt, argumentArray: words)).firstMatch
        if !app.textViews["cc.input"].exists, cell.waitForExistence(timeout: 5) { cell.tap() }
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        shot("s2-room")
        let input = app.textViews["cc.input"]
        guard input.waitForExistence(timeout: 10) else {
            print("CCUI_SMOKE ROOM=\(room) LABEL=NO_INPUT VALUE=找不到输入框（看 s2-room.png）")
            return
        }
        let cellsBefore = app.collectionViews["cc.chatList"].cells.count
        input.tap()
        let kb = app.keyboards.firstMatch
        func key(_ c: String) -> XCUIElement { app.keys.matching(NSPredicate(format: "label ==[c] %@", c)).firstMatch }
        let sendKey = kb.buttons.matching(NSPredicate(format: "label IN %@", ["send", "Send", "发送", "return", "Return", "换行"])).firstMatch
        guard kb.waitForExistence(timeout: 5), key("o").exists, sendKey.exists else {
            print("CCUI_SMOKE ROOM=\(room) LABEL=ERROR VALUE=苹果键盘上找不到 o / 发送键")
            return
        }
        key("o").tap()
        key("k").tap()
        sendKey.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        let kbAfter = kb.exists
        shot("s3-sent-1.2s")
        RunLoop.current.run(until: Date().addingTimeInterval(30))
        shot("s4-after-30s")
        let cellsAfter = app.collectionViews["cc.chatList"].cells.count
        print("CCUI_SMOKE ROOM=\(room) LABEL=DONE KEYBOARD_AFTER_SEND=\(kbAfter ? "在" : "收了") VISIBLE_CELLS=\(cellsBefore)->\(cellsAfter)")
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        app.activate()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        shot("s5-back-300ms")
        // ⚠️ 收尾必须把 App 关掉：XCUITest 带的启动参数（只留这一个房间、禁用第三方键盘）在这个进程活着期间一直生效，
        // 12-17 00:15 Chris 接着用的就是测试拉起来的那个进程——除了 jarvis 别的房间都点不了、输入法也被换成苹果键盘。
        app.terminate()
    }

    // MARK: - 表情浮条（真房间，只看不点：长按最后一条 bot 回复 → 「表情回应」→ 截图 → 点空白关掉）

    /// 截图目录先清空，免得把上一轮的同名旧图当成这次的拷回去（r9 就这样混进了 13 张旧图）。
    private func clearShots() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ccui-shots", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    @MainActor
    func testReactionBarSmoke() {
        clearShots()
        let room = ProcessInfo.processInfo.environment["CC_ROOM"] ?? "jarvis"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-cc.rooms", room, "-cc.room", room, "-cc.onlineRooms", room, "-ccUITestKeepAwake", "YES"]
        app.launch()
        defer { app.terminate() }   // 带测试启动参数的进程不能留给人接着用
        func fail(_ why: String) {
            shot("r0-fail")
            print("CCUI_REACT ROOM=\(room) LABEL=FAIL VALUE=\(why)（看 r0-fail.png）")
            XCTFail(why)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        guard app.state == .runningForeground else {
            print("CCUI_REACT ROOM=\(room) LABEL=NOT_FOREGROUND VALUE=App 不在前台或锁屏，没做任何操作")
            return
        }
        let words = room.split(separator: "-").map(String.init)
        let fmt = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " AND ")
        let cell = app.staticTexts.containing(NSPredicate(format: fmt, argumentArray: words)).firstMatch
        let list = app.collectionViews["cc.chatList"]
        if !list.exists, cell.waitForExistence(timeout: 5) { cell.tap() }
        guard list.waitForExistence(timeout: 10) else { return fail("没进到聊天页") }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        // 屏幕上能按到的最后一条 bot 回复（按行的无障碍 id 找，不按文字 / 下标）
        let botRows = list.descendants(matching: .any).matching(identifier: "cc.row.bot")
        let n = botRows.count
        guard n > 0 else { return fail("屏幕上没有 bot 回复（cc.row.bot 0 个）") }
        var target: XCUIElement?
        for k in stride(from: n - 1, through: max(0, n - 4), by: -1) {
            let r = botRows.element(boundBy: k)
            if r.exists, r.isHittable { target = r; break }
        }
        guard let row = target else { return fail("最后几条 bot 回复都不在可按的位置") }
        let bubble = row.textViews.firstMatch.exists ? row.textViews.firstMatch : row
        bubble.press(forDuration: 0.6)
        let item = app.menuItems["表情回应"].exists ? app.menuItems["表情回应"] : app.buttons["表情回应"]
        guard item.waitForExistence(timeout: 3) else { return fail("长按后菜单里没有「表情回应」") }
        item.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        shot("r1-reaction-bar")
        // 横排浮条：7 个常用表情在同一行（y 差不超过 4pt）；竖排系统选单会一行一个
        let pills = CCReactionCheck.common.compactMap { e -> XCUIElement? in
            let q = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", e)).firstMatch
            return q.exists ? q : nil
        }
        let ys = pills.map { $0.frame.midY }
        let horizontal = pills.count >= 5 && (ys.max() ?? 0) - (ys.min() ?? 0) <= 4
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.12)).tap()   // 点空白关掉，不点表情
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        shot("r2-dismissed")
        if horizontal {
            print("CCUI_REACT ROOM=\(room) LABEL=PASS VALUE=横排浮条：找到 \(pills.count) 个常用表情、同一行（y \(Int(ys.min() ?? 0))–\(Int(ys.max() ?? 0))）")
        } else {
            fail("不是横排浮条：找到 \(pills.count) 个常用表情，y 跨度 \(Int((ys.max() ?? 0) - (ys.min() ?? 0)))pt")
        }
    }
}

// MARK: - 停止这一轮（长按「处理中」卡片）

extension CCChatUITests {
    /// 进 jarvis-lab（环境变量 CC_ROOM），等「处理中」卡片出现（需要这时 bot 正在跑一轮：由服务端那边的脚本在 App 进房后发一条长任务），
    /// 长按卡片 → 「停止这一轮」→ 应立刻出现「正在停止…」，10 秒内卡片消失。不打字、不发消息；收尾关掉 App。
    @MainActor
    func testStopTurnSmoke() {
        clearShots()
        let room = ProcessInfo.processInfo.environment["CC_ROOM"] ?? "jarvis-lab"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-cc.rooms", room, "-cc.room", room, "-cc.onlineRooms", room, "-ccUITestKeepAwake", "YES"]
        app.launch()
        defer { app.terminate() }
        func fail(_ why: String) {
            shot("t0-fail")
            print("CCUI_STOP ROOM=\(room) LABEL=FAIL VALUE=\(why)（看 t0-fail.png）")
            XCTFail(why)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        guard app.state == .runningForeground else {
            print("CCUI_STOP ROOM=\(room) LABEL=NOT_FOREGROUND VALUE=App 不在前台或锁屏，没做任何操作")
            return
        }
        let words = room.split(separator: "-").map(String.init)
        let fmt = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " AND ")
        let cell = app.staticTexts.containing(NSPredicate(format: fmt, argumentArray: words)).firstMatch
        if !app.collectionViews["cc.chatList"].exists, cell.waitForExistence(timeout: 5) { cell.tap() }
        let card = app.descendants(matching: .any)["cc.working"].firstMatch
        guard card.waitForExistence(timeout: 120) else { return fail("120 秒内没等到「处理中」卡片（bot 没在跑？）") }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("t1-working")
        card.press(forDuration: 1.0)
        let item = app.buttons["停止这一轮"].firstMatch
        guard item.waitForExistence(timeout: 3) else { return fail("长按卡片后菜单里没有「停止这一轮」") }
        shot("t2-menu")
        item.tap()
        let stopping = app.descendants(matching: .any)["cc.working.stopping"].firstMatch
        let sawStopping = stopping.waitForExistence(timeout: 2)
        shot("t3-stopping")
        let gone = NSPredicate(format: "exists == false")
        let disappeared = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: card)], timeout: 12) == .completed
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("t4-after")
        let note = app.descendants(matching: .any)["cc.working.note"].firstMatch
        if disappeared {
            print("CCUI_STOP ROOM=\(room) LABEL=PASS VALUE=出现「正在停止」：\(sawStopping ? "是" : "否")；卡片 12 秒内消失")
        } else {
            fail("卡片 12 秒内没消失（正在停止：\(sawStopping ? "是" : "否")；提示：\(note.exists ? note.label : "无")）")
        }
    }
}

// MARK: - 取消排队中的消息

extension CCChatUITests {
    /// 进 jarvis-lab，等「处理中」卡片（服务端脚本在 App 进房后发一条长任务），只许苹果键盘、逐个点键连发三条 aa / bb / cc，
    /// 取消中间那条（bb）：点它旁边的「排队中」→「取消发送」→ 应出现「已取消」。bot 是否只处理了 aa、cc 由服务端日志核对。收尾关掉 App。
    @MainActor
    func testQueueCancelSmoke() {
        clearShots()
        let room = ProcessInfo.processInfo.environment["CC_ROOM"] ?? "jarvis-lab"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-cc.rooms", room, "-cc.room", room, "-cc.onlineRooms", room, "-cc.chatInputVoice", "NO",
                               "-ccUITestKeepAwake", "YES", "-ccUITestSystemKeyboard", "YES"]
        app.launch()
        defer { app.terminate() }
        func fail(_ why: String) {
            shot("q0-fail")
            print("CCUI_QUEUE ROOM=\(room) LABEL=FAIL VALUE=\(why)（看 q0-fail.png）")
            XCTFail(why)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        guard app.state == .runningForeground else {
            print("CCUI_QUEUE ROOM=\(room) LABEL=NOT_FOREGROUND VALUE=App 不在前台或锁屏，没做任何操作")
            return
        }
        let words = room.split(separator: "-").map(String.init)
        let fmt = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " AND ")
        let cell = app.staticTexts.containing(NSPredicate(format: fmt, argumentArray: words)).firstMatch
        if !app.collectionViews["cc.chatList"].exists, cell.waitForExistence(timeout: 5) { cell.tap() }
        let card = app.descendants(matching: .any)["cc.working"].firstMatch
        guard card.waitForExistence(timeout: 120) else { return fail("120 秒内没等到「处理中」卡片（bot 没在跑？）") }
        let input = app.textViews["cc.input"]
        guard input.waitForExistence(timeout: 5) else { return fail("找不到输入框") }
        input.tap()
        let kb = app.keyboards.firstMatch
        func key(_ c: String) -> XCUIElement { app.keys.matching(NSPredicate(format: "label ==[c] %@", c)).firstMatch }
        let sendKey = kb.buttons.matching(NSPredicate(format: "label IN %@", ["send", "Send", "发送", "return", "Return", "换行"])).firstMatch
        guard kb.waitForExistence(timeout: 5), key("a").exists, sendKey.exists else { return fail("苹果键盘上找不到按键 / 发送键") }
        for c in ["a", "b", "c"] {
            key(c).tap(); key(c).tap(); sendKey.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        }
        let badges = app.descendants(matching: .any).matching(identifier: "cc.row.queued")
        let deadline = Date().addingTimeInterval(6)
        while badges.count < 3, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        shot("q1-queued")
        guard badges.count >= 3 else { return fail("连发三条后「排队中」标记只有 \(badges.count) 个") }
        // 中间那条：按屏幕位置排序取第二个
        let sorted = (0 ..< badges.count).map { badges.element(boundBy: $0) }.sorted { $0.frame.minY < $1.frame.minY }
        sorted[sorted.count - 2].tap()
        let confirm = app.buttons["取消发送"].firstMatch
        guard confirm.waitForExistence(timeout: 3) else { return fail("点「排队中」后没有「取消发送」") }
        confirm.tap()
        let cancelled = app.descendants(matching: .any)["cc.row.cancelled"].firstMatch
        let ok = cancelled.waitForExistence(timeout: 5)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        shot("q2-cancelled")
        guard ok else { return fail("点「取消发送」后 5 秒内没出现「已取消」") }
        // 14:55：已取消那条不许写「没有送达」，要有「重发」和「删除」；点重发 ⇒「已取消」消失（按原编号重新交给 bot）
        let undelivered = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "没有送达")).count
        let resubmit = app.descendants(matching: .any)["cc.row.resubmit"].firstMatch
        let hasResubmit = resubmit.exists
        let hasDelete = app.descendants(matching: .any).matching(identifier: "cc.row.localDelete").count > 0
        guard undelivered == 0, hasResubmit, hasDelete else {
            return fail("已取消那条：「没有送达」字样 \(undelivered) 处；重发：\(hasResubmit ? "有" : "没有")；删除：\(hasDelete ? "有" : "没有")")
        }
        resubmit.tap()
        let gone = NSPredicate(format: "exists == false")
        let back = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: cancelled)], timeout: 8) == .completed
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        shot("q3-resubmitted")
        if back {
            print("CCUI_QUEUE ROOM=\(room) LABEL=PASS VALUE=三条都显示排队中；取消中间那条后出现「已取消 · 重发 · 删除」、没有「没有送达」；点重发后「已取消」消失（bot 处理顺序看服务端日志）")
        } else {
            fail("点「重发」后 8 秒内「已取消」没消失")
        }
    }
}

/// 表情浮条一排的 7 个（同 App `CCReactionRules.common`；测试工程不链 App 代码，抄一份）。
enum CCReactionCheck {
    static let common = ["👍", "✅", "❤️", "😂", "🎉", "❓", "❌"]
}

// MARK: - 语音没有送达（Chris 12-17 13:54）

extension CCChatUITests {
    /// 进 jarvis-lab（服务端要带 `voiceack`），启动参数 `-ccUITestVoiceDropOnce YES` 让第一段语音「假装发出、其实不发」，
    /// 复现「本机字节流发完了、服务端没收到」。按住说话 2.5 秒 → 30 秒内该出现重发键（cc.row.voiceRetry）和「没有送达 · 删除」
    /// （cc.row.localDelete）→ 点重发（这次真发）→ 25 秒内重发键消失（服务端收到了；录的是静音，服务端会记「没听到声音」）。收尾关掉 App。
    @MainActor
    func testVoiceUndeliveredSmoke() {
        clearShots()
        let room = ProcessInfo.processInfo.environment["CC_ROOM"] ?? "jarvis-lab"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-cc.rooms", room, "-cc.room", room, "-cc.onlineRooms", room, "-ccUITestKeepAwake", "YES",
                               "-ccUITestVoiceDropOnce", "YES"]
        app.launch()
        defer { app.terminate() }
        func fail(_ why: String) {
            shot("v0-fail")
            print("CCUI_VOICE ROOM=\(room) LABEL=FAIL VALUE=\(why)（看 v0-fail.png）")
            XCTFail(why)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        guard app.state == .runningForeground else {
            print("CCUI_VOICE ROOM=\(room) LABEL=NOT_FOREGROUND VALUE=App 不在前台或锁屏，没做任何操作")
            return
        }
        let words = room.split(separator: "-").map(String.init)
        let fmt = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " AND ")
        let cell = app.staticTexts.containing(NSPredicate(format: fmt, argumentArray: words)).firstMatch
        if !app.collectionViews["cc.chatList"].exists, cell.waitForExistence(timeout: 5) { cell.tap() }
        let ptt = app.descendants(matching: .any)["cc.ptt"].firstMatch
        guard ptt.waitForExistence(timeout: 10) else { return fail("没找到按住说话（cc.ptt）") }
        // 麦克风权限弹窗（第一次）：点允许再按一次
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        ptt.press(forDuration: 2.5)
        for label in ["允许", "Allow", "好", "OK"] where springboard.buttons[label].waitForExistence(timeout: 1) {
            springboard.buttons[label].tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            ptt.press(forDuration: 2.5)
            break
        }
        let released = Date()
        shot("v1-sent")
        let retry = app.descendants(matching: .any)["cc.row.voiceRetry"].firstMatch
        guard retry.waitForExistence(timeout: 30) else { return fail("30 秒内没出现重发键（没判出没有送达）") }
        let undeliveredAfter = Date().timeIntervalSince(released)
        let del = app.descendants(matching: .any)["cc.row.localDelete"].firstMatch
        let hasDelete = del.exists
        shot("v2-undelivered")
        retry.tap()
        let gone = NSPredicate(format: "exists == false")
        let cleared = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: retry)], timeout: 25) == .completed
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot("v3-after-resend")
        let undeliveredText = NSPredicate(format: "label CONTAINS %@", "没有送达")
        // r13b 截图：重发键消失 2 秒后「没有送达 · 删除」还挂着。服务端确认那一行以后它必须消失
        // （录到静音时服务端记「没听到声音」，那种行保留删除入口是对的，单独报出来）
        var spinnerSeen = app.activityIndicators.count > 0
        var delGone = false
        let until = Date().addingTimeInterval(20)
        var undeliveredAgain = false
        while Date() < until {
            if !del.exists { delGone = true; break }
            if app.activityIndicators.count > 0 { spinnerSeen = true }
            // 重发真的送到了：之后只许出现转圈 /「没听到声音 · 删除」，不许再出现「没有送达」
            if app.buttons.matching(undeliveredText).count > 0 || app.staticTexts.matching(undeliveredText).count > 0 { undeliveredAgain = true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        let noVoice = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "没听到声音")).count > 0
        shot("v4-settled")
        let detail = "删除入口在重发后 \(delGone ? "20 秒内消失" : "20 秒后还在")；途中见过转圈：\(spinnerSeen ? "是" : "否")；屏上有「没听到声音」：\(noVoice ? "是" : "否")；重发后又出现「没有送达」：\(undeliveredAgain ? "是" : "否")；松手到判没有送达 \(String(format: "%.1f", undeliveredAfter)) 秒"
        if cleared && hasDelete && (delGone || noVoice) && !undeliveredAgain {
            print("CCUI_VOICE ROOM=\(room) LABEL=PASS VALUE=没有送达时出现重发键和删除；重发后重发键消失；\(detail)")
        } else {
            fail("删除入口（没有送达时）：\(hasDelete ? "有" : "没有")；重发后重发键\(cleared ? "消失" : "25 秒内没消失")；\(detail)")
        }
    }
}


// MARK: - 转写期间不许冒「没有送达」（Chris 12-17 14:55）

extension CCChatUITests {
    /// 正常按住说话（不丢包）：松手后 15 秒内每 0.3 秒看一眼，**任何时候都不许出现「没有送达」**。
    /// 录到的是静音，服务端会记「没听到声音」，最后出现「没听到声音 · 删除」是对的。收尾关掉 App。
    @MainActor
    func testVoiceNoEarlyUndelivered() {
        clearShots()
        let room = ProcessInfo.processInfo.environment["CC_ROOM"] ?? "jarvis-lab"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-cc.rooms", room, "-cc.room", room, "-cc.onlineRooms", room, "-ccUITestKeepAwake", "YES"]
        app.launch()
        defer { app.terminate() }
        func fail(_ why: String) {
            shot("e0-fail")
            print("CCUI_VOICE2 ROOM=\(room) LABEL=FAIL VALUE=\(why)（看 e0-fail.png）")
            XCTFail(why)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        guard app.state == .runningForeground else {
            print("CCUI_VOICE2 ROOM=\(room) LABEL=NOT_FOREGROUND VALUE=App 不在前台或锁屏，没做任何操作")
            return
        }
        let words = room.split(separator: "-").map(String.init)
        let fmt = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " AND ")
        let cell = app.staticTexts.containing(NSPredicate(format: fmt, argumentArray: words)).firstMatch
        if !app.collectionViews["cc.chatList"].exists, cell.waitForExistence(timeout: 5) { cell.tap() }
        let ptt = app.descendants(matching: .any)["cc.ptt"].firstMatch
        guard ptt.waitForExistence(timeout: 10) else { return fail("没找到按住说话（cc.ptt）") }
        let before = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "没有送达")).count
            + app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "没有送达")).count
        ptt.press(forDuration: 2.5)
        let released = Date()
        let bad = NSPredicate(format: "label CONTAINS %@", "没有送达")
        var firstBad: Double?
        var spinner = false
        var noVoiceAt: Double?
        while Date().timeIntervalSince(released) < 15 {
            let t = Date().timeIntervalSince(released)
            let n = app.staticTexts.matching(bad).count + app.buttons.matching(bad).count
            if n > before, firstBad == nil { firstBad = t; shot("e1-undelivered-appeared") }
            if app.activityIndicators.count > 0 { spinner = true }
            if noVoiceAt == nil, app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "没听到声音 · 删除")).count > 0
                || app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "没听到声音 · 删除")).count > 0 {
                noVoiceAt = t
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        shot("e2-end")
        let detail = "途中见过转圈：\(spinner ? "是" : "否")；「没听到声音 · 删除」出现于 \(noVoiceAt.map { String(format: "%.1f 秒", $0) } ?? "没出现")"
        if let t = firstBad {
            fail("松手后 \(String(format: "%.1f", t)) 秒冒出「没有送达」；\(detail)")
        } else {
            print("CCUI_VOICE2 ROOM=\(room) LABEL=PASS VALUE=松手后 15 秒内没有出现「没有送达」；\(detail)")
        }
    }
}

// MARK: - 处理中卡片在时最后一行的入口点得到（Chris 12-17 15:57）

extension CCChatUITests {
    /// 进 jarvis-lab，等「处理中」卡片（服务端脚本在 App 进房后派长任务），苹果键盘逐个点键连发 aa / bb，
    /// 取消最后那条（bb）⇒ 它成了列表最后一行、底下是「已取消 · 重发 · 删除」。检查：「重发」「删除」都 hittable、
    /// 高 ≥ 44、整块在卡片上方（不重叠）。收尾关掉 App。
    @MainActor
    func testWorkingStripLastRowHittable() {
        clearShots()
        let room = ProcessInfo.processInfo.environment["CC_ROOM"] ?? "jarvis-lab"
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = ["-cc.rooms", room, "-cc.room", room, "-cc.onlineRooms", room, "-cc.chatInputVoice", "NO",
                               "-ccUITestKeepAwake", "YES", "-ccUITestSystemKeyboard", "YES"]
        app.launch()
        defer { app.terminate() }
        func fail(_ why: String) {
            shot("h0-fail")
            print("CCUI_HIT ROOM=\(room) LABEL=FAIL VALUE=\(why)（看 h0-fail.png）")
            XCTFail(why)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        guard app.state == .runningForeground else {
            print("CCUI_HIT ROOM=\(room) LABEL=NOT_FOREGROUND VALUE=App 不在前台或锁屏，没做任何操作")
            return
        }
        let words = room.split(separator: "-").map(String.init)
        let fmt = words.map { _ in "label CONTAINS[c] %@" }.joined(separator: " AND ")
        let cell = app.staticTexts.containing(NSPredicate(format: fmt, argumentArray: words)).firstMatch
        if !app.collectionViews["cc.chatList"].exists, cell.waitForExistence(timeout: 5) { cell.tap() }
        let card = app.descendants(matching: .any)["cc.working"].firstMatch
        guard card.waitForExistence(timeout: 120) else { return fail("120 秒内没等到「处理中」卡片（bot 没在跑？）") }
        let input = app.textViews["cc.input"]
        guard input.waitForExistence(timeout: 5) else { return fail("找不到输入框") }
        input.tap()
        let kb = app.keyboards.firstMatch
        func key(_ c: String) -> XCUIElement { app.keys.matching(NSPredicate(format: "label ==[c] %@", c)).firstMatch }
        let sendKey = kb.buttons.matching(NSPredicate(format: "label IN %@", ["send", "Send", "发送", "return", "Return", "换行"])).firstMatch
        guard kb.waitForExistence(timeout: 5), key("a").exists, sendKey.exists else { return fail("苹果键盘上找不到按键 / 发送键") }
        for c in ["a", "b"] {
            key(c).tap(); key(c).tap(); sendKey.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        }
        let badges = app.descendants(matching: .any).matching(identifier: "cc.row.queued")
        let deadline = Date().addingTimeInterval(6)
        while badges.count < 2, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        guard badges.count >= 2 else { return fail("连发两条后「排队中」标记只有 \(badges.count) 个") }
        let sorted = (0 ..< badges.count).map { badges.element(boundBy: $0) }.sorted { $0.frame.minY < $1.frame.minY }
        sorted[sorted.count - 1].tap()                       // 最后一条
        let confirm = app.buttons["取消发送"].firstMatch
        guard confirm.waitForExistence(timeout: 3) else { return fail("点「排队中」后没有「取消发送」") }
        confirm.tap()
        let resubmit = app.descendants(matching: .any)["cc.row.resubmit"].firstMatch
        guard resubmit.waitForExistence(timeout: 6) else { return fail("取消后 6 秒内没出现「重发」") }
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))  // 等列表重新贴底
        shot("h1-cancelled-last")
        guard card.exists else { return fail("卡片已经消失（长任务太短），这一轮没测到") }
        let dels = app.descendants(matching: .any).matching(identifier: "cc.row.localDelete")
        let del = (0 ..< dels.count).map { dels.element(boundBy: $0) }.max { $0.frame.maxY < $1.frame.maxY }
        let cardTop = card.frame.minY
        let r = resubmit.frame, d = del?.frame ?? .zero
        let detail = String(format: "重发 高 %.0f 底 %.0f hittable %@；删除 高 %.0f 底 %.0f hittable %@；卡片顶 %.0f",
                            r.height, r.maxY, resubmit.isHittable ? "是" : "否",
                            d.height, d.maxY, (del?.isHittable ?? false) ? "是" : "否", cardTop)
        let ok = resubmit.isHittable && (del?.isHittable ?? false) && r.height >= 44 && d.height >= 44
            && r.maxY <= cardTop && d.maxY <= cardTop
        if ok {
            print("CCUI_HIT ROOM=\(room) LABEL=PASS VALUE=卡片在时最后一行的重发 / 删除都点得到、高 ≥ 44、在卡片上方；\(detail)")
        } else {
            fail("最后一行入口不合格：\(detail)")
        }
    }
}
