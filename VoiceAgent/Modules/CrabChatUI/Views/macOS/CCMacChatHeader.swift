import LiveKitComponents
import SwiftUI

#if os(macOS) || os(iOS)

/// 聊天页顶上：左边只有 bot 名字，右边两颗小图标（语音通话、⋯）。分隔细线由聊天列表上沿画（`ChatTopEdge`）。
struct CCMacChatHeader: View {
    let rooms: CCRooms
    let slot: CCRoomSlot
    /// 要订阅：语音通话那颗跟着麦克风开没开换图标。
    @ObservedObject var localMedia: LocalMedia
    /// 单栏（窗口窄、会话列表收起）时名字左边的「‹」：点了回会话列表（12-14 下午，照微信 Mac 版窄窗口）。nil ＝ 不画。
    var onBack: (() -> Void)? = nil
    /// 最右边画 sidebar 开关（sidebar 关着时；开着时它在 sidebar 的 tab 栏最右，2026-12-14 sidebar 第一期）。
    var sidebarButton = false
    @Environment(\.self) private var environment

    var body: some View {
        HStack(spacing: CCHitRules.Header.spacing) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(CCMacLook.icon)
                        .ccHitArea(CCHitRules.Header.layout, hover: true)
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: "返回会话列表"))
                .accessibilityLabel(Text(verbatim: "返回会话列表"))
                // 跟名字挨着（HStack 的 18 太开），用负间距收回来
                .padding(.trailing, -10)
            }
            // 16 medium（2026-12-15 照飞书「四级标题 16/24 Medium，用于群名称」；截图「Jarvis」宽 89px，
            // 我们 14 时 77px）。12-12 照微信改成过 14，现在对照对象换成飞书。见 `CCChatType`。
            Text(verbatim: CCBotName.display(slot.name))
                .font(.system(size: CCChatType.titleSize, weight: CCChatType.titleWeight))
                .foregroundStyle(CCMacLook.primary)
                .lineLimit(1)
                // 窗口窄、放不下时先截右边的状态行，名字不让。
                .layoutPriority(1)
            Spacer(minLength: 12)
            // 状态行（`⏱ 45s · 📊 ctx 74% · 🔄 T40 · 👷 CC · 🧠 Opus 5.5`，Chris 2026-12-13）放标题栏右侧、
            // 两颗小图标左边。手机放输入栏下面的安全区（`ChatInputView`），宽屏这两处都不合适：
            //   · Mac 底部是一整块大输入框（`CCMacComposer`），微信 Mac 版输入框下面什么都没有，
            //     再垫一行等于把输入框往上顶、聊天区变矮；
            //   · iPad 底部安全区只有约 20pt，上半截放不下 11pt 的字（判据见 `CCStatusLine.minSafeAreaInset`）。
            // 标题栏这一行本来就有大段空白（名字靠左、图标靠右），放进去不占任何高度；灰字小号、靠右，
            // 跟名字隔开，读起来是「这个会话的附注」而不是标题的一部分。
            // Mac 和 iPad 宽屏共用这个标题栏，所以两边位置一样。老服务端没有 `cc.status` 就不画，标题栏照旧。
            CCHeaderStatusLine(status: slot.botStatus)
            if CCFeatures.voiceCall {
                Button {
                    Task { await localMedia.toggleMicrophone() }
                } label: {
                    Image(systemName: localMedia.isMicrophoneEnabled ? "phone.down.fill" : "phone")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(localMedia.isMicrophoneEnabled ? Color.red : CCMacLook.icon)
                        .ccHitArea(CCHitRules.Header.layout, hover: true)
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: localMedia.isMicrophoneEnabled ? "挂断语音通话" : "语音通话"))
            }

            Button {
                #if os(macOS)
                CCProjector.shared.openRoomStage(slot: slot, environment: environment)
                #else
                CCPhoneProjector.openRoomStage(slot: slot, environment: environment)
                #endif
            } label: {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(CCMacLook.icon)
                    .ccHitArea(CCHitRules.Header.layout, hover: true)
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: "打开讲课画板"))
            .accessibilityLabel(Text(verbatim: "打开讲课画板"))

            // 点击区在 label 上撑（`inHeader`）：plain 风格按钮外层 frame / contentShape 管不到点击区。
            CCChatMenu(rooms: rooms, slot: slot, localMedia: localMedia, inHeader: true)
                .buttonStyle(.plain)
                .fixedSize()
            if sidebarButton { CCSidebarToggleButton(slot: slot) }
        }
        // 16：微信标题字左沿离聊天区左边约 16.5–17pt（两张截图），原来 20。有「‹」时往左让一点，箭头贴近边。
        .padding(.leading, onBack == nil ? 16 : 8)
        .padding(.trailing, 18)
        .frame(height: CCMacLook.headerHeight)
        .background { CCWindowDragArea() }
    }
}

/// 标题栏右侧那行状态字。单独一个 View：读 `status.line` 的只有它，状态变了只重算这一行。
private struct CCHeaderStatusLine: View {
    let status: CCBotStatus

    var body: some View {
        if let line = status.line {
            CCStatusFootnote(line: line, color: CCMacLook.secondary)
        }
    }
}

#endif
