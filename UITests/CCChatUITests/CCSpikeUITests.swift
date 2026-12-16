import XCTest

/// 第 0 步原型（`-ccSpike YES` 自检页、`-ccSpikeLegacy YES` 旧代码校准页）。原型删掉时一起删。
final class CCSpikeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    @MainActor
    func testSpikeR5Iphone10Rounds() {
        var results: [String] = []
        for r in 1...10 {
            let res = runRound(
                tag: "IPHONE",
                round: r,
                total: 10,
                launchArgs: ["-ccSpike", "YES"],
                doneLabels: ["PASS", "FAIL"],
                timeout: 150
            )
            results.append(res)
        }
        print("SPIKE_IPHONE_SUMMARY=\(results.joined(separator: ","))")
    }

    @MainActor
    func testSpikeR9Iphone3Rounds() {
        var results: [String] = []
        for r in 1...3 {
            let res = runRound(
                tag: "IPHONE",
                round: r,
                total: 3,
                launchArgs: ["-ccSpike", "YES"],
                doneLabels: ["PASS", "FAIL"],
                timeout: 150
            )
            results.append(res)
        }
        print("SPIKE_IPHONE_SUMMARY=\(results.joined(separator: ","))")
    }

    @MainActor
    func testSpikeR5Legacy3Rounds() {
        var results: [String] = []
        for r in 1...3 {
            let res = runRound(
                tag: "LEGACY",
                round: r,
                total: 3,
                launchArgs: ["-ccSpikeLegacy", "YES"],
                doneLabels: ["CAUGHT", "MISSED"],
                timeout: 60,
                preTapDelay: 3.0,
                retryTapIfIdleAfter: 10.0
            )
            results.append(res)
        }
        print("SPIKE_LEGACY_SUMMARY=\(results.joined(separator: ","))")
    }
}
