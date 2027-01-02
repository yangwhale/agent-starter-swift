import SwiftUI

// MARK: - 省电：后台闲置休眠（iPhone / iPad）

#if os(iOS)
    /// 后台闲置多久让 App 休眠（`CCIdleSleep`，Chris 12-19）。规则在 `CCIdleSleepPolicy`：
    /// 只算用户的动作（任何一台 App 上的操作都算，见 `CCAttentionRules`），bot 忙不忙不管；
    /// 休眠后断开所有房间、交还音频，回到 App 自动重连并补回消息。
    struct CCIdleSleepSection: View {
        @Bindable private var config = CloseCrabConfig.shared

        var body: some View {
            Section {
                Picker(selection: $config.idleSleep) {
                    ForEach(CCIdleSleepPolicy.Choice.allCases) { c in
                        Text(verbatim: c.label).tag(c)
                    }
                } label: {
                    Text(verbatim: "后台闲置后休眠")
                }
            } header: {
                Text(verbatim: "省电")
            } footer: {
                Text(verbatim: "在后台这么久没有操作（任何一台设备上的都算），就断开连接让手机休眠；打开 App 自动重连、补回消息。休眠期间收不到提醒。")
            }
        }
    }
#endif
