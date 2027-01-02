import SwiftUI

// MARK: - 声音与触感

struct CCSoundSection: View {
    @Bindable private var config = CloseCrabConfig.shared

    var body: some View {
        Section {
            #if os(iOS)
                // 只给 iPhone：iPad 机身没有震动马达，开关拨了没反应。
                // 震动的分档（切房间轻、静音重、长按软、双击没连上的方块给一记「不行」）见 `CCHaptics`。
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Toggle(isOn: $config.haptics) {
                        Text(verbatim: "手势震动")
                    }
                }
            #endif
            Toggle(isOn: $config.faceChime) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "bot 提示音")
                    Text(verbatim: "等你回话、干完活时叮一声")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            #if os(iOS)
                CCVoiceModeControl()
                    .padding(.vertical, 4)
                Toggle(isOn: $config.headGestureRequireDouble) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "低灵敏度")
                        Text(verbatim: "开：点头、摇头、摆头要一去一回做完整才算，先往哪边都行，不容易误触；关：半个动作就触发，更灵敏但容易误触")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(CCAudioSessionPolicy.shared.voiceMode != .headControl)
                Toggle(isOn: $config.headGestureDebugBubble) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "显示头部动作调试信息")
                        Text(verbatim: "识别到头部动作时在聊天框写一条本地调试气泡；关掉不影响诊断日志")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $config.motionCaptureMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "运动采集模式")
                        Text(verbatim: "50Hz 记录耳机与手机原始运动数据并打标签，关掉即停止省电")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            #elseif os(macOS)
                CCVoiceModeControl()
                    .padding(.vertical, 2)
            #endif
        } header: {
            Text(verbatim: "声音与触感")
        }
    }
}
