import SwiftUI

/// App 的根视图入口。iOS 上带启动参数 `-ccSpike YES` 时换成第 0 步原型页（`CCSpikeScreen`），
/// 其余情况（含 Mac / visionOS）就是 `CCRootView`。原型验完连同这个分支一起删。
struct CCLaunchRoot: View {
    let rooms: CCRooms

    var body: some View {
        #if os(iOS)
            if CCSpike.enabled {
                CCSpikeScreen()
            } else {
                CCRootView(rooms: rooms)
            }
        #else
            CCRootView(rooms: rooms)
        #endif
    }
}
