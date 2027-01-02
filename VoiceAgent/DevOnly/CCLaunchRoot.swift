import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// App 的根视图入口。iOS 上带启动参数 `-ccUITest YES` 时换成界面回归测试页；其余情况就是 `CCRootView`。
struct CCLaunchRoot: View {
    let rooms: CCRooms

    var body: some View {
        #if os(iOS)
            if CCUITest.enabled {
                // 第 1 步界面回归测试页（`VoiceAgent/DevOnly/`），跑法见 Tests/README.md「界面回归」
                CCUITestScreen()
                    .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
            } else {
                CCRootView(rooms: rooms)
                    // 真机界面回归（真数据冒烟）带 `-ccUITestKeepAwake YES` 启动：测试期间 App 在前台不自动锁屏。
                    // 只认这个启动参数，正式使用不受影响（公司 MDM 不让把自动锁定设成「永不」）。
                    .onAppear { if UserDefaults.standard.bool(forKey: "ccUITestKeepAwake") { UIApplication.shared.isIdleTimerDisabled = true } }
                    // 耗电对照测试的探针（Debug + `-ccPowerTest YES` / `-ccPowerReport YES` 才挂，见 CCPowerTest）
                    .overlay(alignment: .topLeading) {
                        if CCPowerTest.current.enabled || CCPowerTest.current.report { CCPowerProbe(rooms: rooms) }
                    }
            }
        #else
            CCRootView(rooms: rooms)
        #endif
    }
}

#if os(iOS)
    /// 耗电对照测试的 `cc.power` 探针：XCUITest 读 label 判断「房间都连上了没有」、核对持久化设置。
    /// 只在前台刷新（每秒一次）；进了后台 `TimelineView` 不走，不给后台读数添唤醒。
    struct CCPowerProbe: View {
        let rooms: CCRooms
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            if scenePhase == .active {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(verbatim: "power")
                        .font(.system(size: 1))
                        .frame(width: 1, height: 1)
                        .opacity(0.01)
                        .accessibilityIdentifier("cc.power")
                        .accessibilityLabel(Text(verbatim: label))
                        .accessibilityValue(Text(verbatim: CCStore.persistedSnapshot()))
                }
            }
        }

        /// `connected=3/7 want=7 room=jarvis idle=1 pc=single asleep=0`；report 模式开头是 `report`。
        private var label: String {
            let c = CCPowerTest.current
            let slots = rooms.slots
            let conn = slots.filter { $0.session.isConnected }.count
            let want = CloseCrabConfig.shared.onlineRooms.count
            let head = c.enabled ? "test" : "report"
            return "\(head) connected=\(conn)/\(slots.count) want=\(want) room=\(rooms.activeName) "
                + "idle=\(CloseCrabConfig.shared.idleSleep.rawValue) pc=\(c.dualPC ? "dual" : "single") "
                + "asleep=\(CCIdleSleep.shared.asleep ? 1 : 0)"
        }
    }

    /// 界面回归的键盘对照（r6）：带 `-ccUITestSystemKeyboard YES` 启动时整个 App 不许用第三方键盘，
    /// 好对照「发送时键盘掉到 0 再弹回」是不是第三方输入法造成的。不带这个参数时允许一切（跟原来一样）。
    final class CCUITestAppDelegate: NSObject, UIApplicationDelegate {
        func application(_ application: UIApplication,
                         shouldAllowExtensionPointIdentifier id: UIApplication.ExtensionPointIdentifier) -> Bool {
            !(id == .keyboard && UserDefaults.standard.bool(forKey: "ccUITestSystemKeyboard"))
        }
    }
#endif
