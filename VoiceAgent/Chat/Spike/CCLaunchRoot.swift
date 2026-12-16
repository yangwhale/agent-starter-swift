import SwiftUI

/// App 的根视图入口。iOS 上带启动参数 `-ccSpike YES` 时换成第 0 步原型页（`CCSpikeScreen`），
/// `-ccSpikeLegacy YES` 时换成旧代码校准页（`CCSpikeLegacyScreen`），
/// Mac 上 `-ccSpike YES` 换成 Mac 版原型（`CCSpikeMacScreen`，SwiftUI 列表接同一个仓库）；其余情况就是 `CCRootView`。原型验完连同这个分支一起删。
struct CCLaunchRoot: View {
    let rooms: CCRooms

    var body: some View {
        #if os(iOS)
            if CCSpikeLegacy.enabled {
                CCSpikeLegacyScreen()
            } else if CCSpike.enabled {
                CCSpikeScreen()
            } else {
                CCRootView(rooms: rooms)
            }
        #elseif os(macOS)
            if CCSpike.enabled {
                CCSpikeMacScreen()
            } else {
                CCRootView(rooms: rooms)
            }
        #else
            CCRootView(rooms: rooms)
        #endif
    }
}
