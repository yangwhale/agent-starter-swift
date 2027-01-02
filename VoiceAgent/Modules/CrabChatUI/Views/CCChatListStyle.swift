import SwiftUI

/// 点一下就弹换头像（Chris 12-09 11:37：「我点我自己的头像，你也不给我换照片」）。
/// 自带弹窗状态，放在哪都能用：Mac 图标栏顶上、聊天里「我」的气泡旁边。
struct CCMyAvatarButton: View {
    let side: CGFloat
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: { CCMyAvatar(side: side) }
            .buttonStyle(.plain)
            .sheet(isPresented: $editing) {
                CCIconPickerSheet(room: CCMyAvatar.key)
                #if os(iOS)
                    .presentationDetents([.medium])
                #endif
            }
    }
}


// MARK: - 功能开关

/// 暂时下线的功能。Chris 12-09 17:2x：Gemini Live 语音助手归档（不好用，等新版再说），
/// 「语音通话」按钮点了没人接，先藏起来。恢复：改成 true，并把服务端 lk-gemini-agent 重新启用。
enum CCFeatures {
    nonisolated static let voiceCall = false
}
