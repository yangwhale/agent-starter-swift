import XCTest

/// 被测的是装在真机上的 VoiceAgent 正式 App（同一个 bundle id），这个工程只有一个空壳 host 和 UI 测试 target。
/// 判定在 App 里做（设计稿 §7.2），测试只读 `cc.probe` 的 label / value。跑法见仓库 Tests/README.md「界面回归」。
let ccAppBundleID = "com.higcp.closecrab.voice"

extension XCTestCase {
    /// 把 probe 的 value 拍成一行打进日志（tommy 的脚本 grep 这一行）。
    func ccOneLine(_ probe: XCUIElement) -> String {
        let raw = (probe.value as? String) ?? String(describing: probe.value ?? "nil")
        return raw.replacingOccurrences(of: "\r\n", with: " | ")
            .replacingOccurrences(of: "\n", with: " | ")
            .replacingOccurrences(of: "\r", with: " | ")
    }

    @MainActor
    func runRound(
        tag: String,
        round: Int,
        total: Int,
        launchArgs: [String],
        doneLabels: Set<String>,
        timeout: TimeInterval,
        preTapDelay: TimeInterval = 0,
        retryTapIfIdleAfter: TimeInterval? = nil
    ) -> String {
        let app = XCUIApplication(bundleIdentifier: ccAppBundleID)
        app.terminate()
        app.launchArguments = launchArgs
        app.launch()

        let runBtn = app.buttons["spike.runAll"]
        guard runBtn.waitForExistence(timeout: 20) else {
            print("SPIKE_\(tag)_ROUND=\(round)/\(total) LABEL=ERROR VALUE=spike.runAll not found")
            XCTFail("\(tag) round \(round): spike.runAll not found")
            return "ERROR"
        }

        if preTapDelay > 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(preTapDelay))
        }

        let probe = app.descendants(matching: .any)["cc.probe"]
        runBtn.tap()

        if let retryWait = retryTapIfIdleAfter {
            let leftIdle = NSPredicate(format: "label != 'idle' AND label != ''")
            let exp1 = XCTNSPredicateExpectation(predicate: leftIdle, object: probe)
            if XCTWaiter.wait(for: [exp1], timeout: retryWait) != .completed {
                let lbl1 = probe.exists ? probe.label : "MISSING"
                if lbl1 == "idle" || lbl1 == "" {
                    print("SPIKE_\(tag)_ROUND=\(round)/\(total) NOTE=点完 \(Int(retryWait))s 后 label 仍为 \(lbl1)，再点一次 spike.runAll")
                    runBtn.tap()
                    let exp2 = XCTNSPredicateExpectation(predicate: leftIdle, object: probe)
                    if XCTWaiter.wait(for: [exp2], timeout: retryWait) != .completed {
                        let lbl2 = probe.exists ? probe.label : "MISSING"
                        if lbl2 == "idle" || lbl2 == "" {
                            let rawVal = (probe.value as? String) ?? String(describing: probe.value ?? "nil")
                            let oneLine = rawVal.replacingOccurrences(of: "\r\n", with: " | ")
                                .replacingOccurrences(of: "\n", with: " | ")
                                .replacingOccurrences(of: "\r", with: " | ")
                            print("SPIKE_\(tag)_ROUND=\(round)/\(total) REACHED=false SHOTS=0 LABEL=NOT_STARTED NOTE=没跑起来（二次点击后仍为 \(lbl2)，不算 MISSED） VALUE=\(oneLine)")
                            return "NOT_STARTED"
                        }
                    }
                }
            }
        }

        let pred = NSPredicate(format: "label IN %@", Array(doneLabels))
        let exp = XCTNSPredicateExpectation(predicate: pred, object: probe)
        let reached = (XCTWaiter.wait(for: [exp], timeout: timeout) == .completed)

        let label = probe.exists ? probe.label : "MISSING"
        let rawVal = (probe.value as? String) ?? String(describing: probe.value ?? "nil")
        let oneLine = rawVal.replacingOccurrences(of: "\r\n", with: " | ")
            .replacingOccurrences(of: "\n", with: " | ")
            .replacingOccurrences(of: "\r", with: " | ")
        print("SPIKE_\(tag)_ROUND=\(round)/\(total) REACHED=\(reached) SHOTS=0 LABEL=\(label) VALUE=\(oneLine)")
        if !reached {
            XCTFail("\(tag) round \(round): timeout waiting for \(doneLabels), got \(label)")
            return "TIMEOUT"
        }
        return label
    }

}
