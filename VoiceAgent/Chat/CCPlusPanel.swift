import LiveKitComponents
import SwiftUI

#if os(iOS)

/// 输入行右边那个「＋」弹出的面板（微信那样一格一格的功能）。
///
/// Chris 2026-12-08 01:04：「聊天框右下角那个加号 …… 应该是微信的功能，挺好用的。」
/// 先放眼下就能用的几样；照片 / 拍摄要服务端收图，先占位灰着。
struct CCPlusPanel: View {
    @Environment(CCRoomSlot.self) private var slot
    @Environment(CCRooms.self) private var rooms
    @EnvironmentObject private var localMedia: LocalMedia
    @Environment(\.dismiss) private var dismiss

    @State private var iconEditing: CCRoomRef?
    /// 读一次当前值画开关；点了以后自己翻（策略对象本身不是给界面订阅的）。
    @State private var exclusive = CCAudioSessionPolicy.shared.headsetControl

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            // 语音通话 ＝ 麦克风常开，跟语音助手实时对话（原来控制栏最左那颗）。
            item(localMedia.isMicrophoneEnabled ? "挂断通话" : "语音通话",
                 localMedia.isMicrophoneEnabled ? "phone.down.fill" : "phone.fill",
                 on: localMedia.isMicrophoneEnabled) {
                Task { await localMedia.toggleMicrophone() }
            }
            item("重播", "arrow.counterclockwise", enabled: slot.playback.canReplay) {
                Task { await slot.playback.replay() }
                dismiss()
            }
            item(slot.isMuted ? "取消静音" : "静音", slot.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill",
                 on: slot.isMuted) {
                CCHaptics.toggleMute()
                rooms.toggleMute(slot.name)
            }
            item("独占音频", exclusive ? "play.circle.fill" : "play.circle", on: exclusive) {
                exclusive.toggle()
                CCAudioSessionPolicy.shared.setHeadsetControl(exclusive)
            }
            item("换头像", "photo.on.rectangle") {
                iconEditing = CCRoomRef(id: slot.name)
            }
            item("照片", "photo", enabled: false) {}
            item("拍摄", "camera", enabled: false) {}
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(CCChatLook.background)
        .sheet(item: $iconEditing) { ref in
            CCIconPickerSheet(room: ref.id)
                .presentationDetents([.medium])
        }
    }

    private func item(_ title: String, _ symbol: String, on: Bool = false, enabled: Bool = true,
                      _ action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 24))
                    .foregroundStyle(on ? CCChatLook.onMine : Color.fg0)
                    .frame(width: 60, height: 60)
                    .background(RoundedRectangle(cornerRadius: 14).fill(on ? CCChatLook.mine : CCChatLook.theirs))
                Text(verbatim: title)
                    .font(.system(size: 12))
                    .foregroundStyle(.fg2)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}

#endif
