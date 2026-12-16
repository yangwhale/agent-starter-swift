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
            print("CCUI_SEND_ROUND=\(r)/5 LABEL=\(done ? label : "TIMEOUT") KEYBOARD_AFTER_SEND=\(kb) VALUE=\(ccOneLine(probe))")
            out.append(done ? label : "TIMEOUT")
            XCTAssertTrue(label.contains("U1=PASS"), "U1 round \(r)")
            XCTAssertTrue(label.contains("U11=PASS"), "U11 round \(r)")
        }
        print("CCUI_SEND_SUMMARY=\(out.joined(separator: ","))")
    }
}
