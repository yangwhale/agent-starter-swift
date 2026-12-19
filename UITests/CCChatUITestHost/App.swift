import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// 界面回归的空壳 host。平时就显示一个「Host」。
///
/// 耗电对照测试（`CCPowerUITests` / `UITests/run-power-ab.sh`）带 `-ccPowerHold YES` 把它拉到前台，当「替身前台」：
/// 被测的 VoiceAgent 因此进了后台（跟按 Home 一样是 background），而这边
/// ① 全黑（OLED 上黑色像素基本不耗电）、② 关自动锁屏 —— 手机受 MDM 管、锁屏要密码，
/// 一旦锁了后面的场景就没人能解锁，整晚的自动化就断了。所以屏幕是亮着的（黑屏），见执行单「已知限制」。
@main struct CCChatUITestHostApp: App {
    private let hold = UserDefaults.standard.bool(forKey: "ccPowerHold")

    var body: some Scene {
        WindowGroup {
            if hold {
                Color.black
                    .ignoresSafeArea()
                    .statusBarHidden(true)
                    .persistentSystemOverlays(.hidden)
                    .accessibilityIdentifier("cc.powerHold")
                    #if os(iOS)
                    .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
                    #endif
            } else {
                Text("Host")
            }
        }
    }
}
