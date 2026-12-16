import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// 旧代码对照分支（73eb623 ＋ 第 1 步测试页）的根视图：`-ccUITest YES` 打开测试页，其余就是 `CCRootView`。
struct CCLaunchRoot: View {
    let rooms: CCRooms

    var body: some View {
        #if os(iOS)
            if CCUITest.enabled {
                CCUITestScreen()
                    .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
            } else {
                CCRootView(rooms: rooms)
            }
        #else
            CCRootView(rooms: rooms)
        #endif
    }
}
