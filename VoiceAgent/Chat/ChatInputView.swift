import LiveKitComponents
import SwiftUI

/// A multiplatform view that shows the chat input text field and send button.
struct ChatInputView: View {
    /// 只用来**发一条消息**（一个动作，不读任何状态），所以不订阅 ——
    /// `@EnvironmentObject` 会让这个输入框跟着 Session 的每条变化重算。
    @Environment(CCRoomSlot.self) private var slot

    @FocusState.Binding var keyboardFocus: Bool
    @State private var messageText = ""
    /// 这一行现在是「按住说话」还是打字框。默认语音（这个 app 主要靠说），记住上次的选择。
    @AppStorage("cc.chatInputVoice") private var voiceMode = true
    @State private var plusPresented = false

    /// 输入框最宽多少。**一行文字超过约 512pt 就开始难读**，
    /// 眼睛回扫找下一行起点的距离太长 —— 这是个排版上限，不是设备上限。
    ///
    /// ## 为什么不再按 size class 分档
    ///
    /// 原来是 `horizontalSizeClass == .regular ? 512 : 368`。问题不在于
    /// size class 过时（它在分屏和可变窗口下是会跟着变的），而在于
    /// **拿一个只有两档的信号去驱动一个连续的量**：
    /// 窗口从 400 拖到 900 的过程中宽度是平滑变化的，输入框却只会在
    /// 某个阈值上「啪」地跳一下，跳之前还会有一段明显留白。
    ///
    /// WWDC26 把「iPhone app 可以被自由缩放」列为要适配的新常态，
    /// 这种二值跳变正是那个场景下最显眼的破绽。
    ///
    /// 改成只留上限：容器比它窄时 `maxWidth` 自然让位，跟着容器连续收缩；
    /// 比它宽时封顶。**少一个分支，行为反而更对。**
    private let maxLineWidth: CGFloat = 128 * .grid

    var body: some View {
        #if os(visionOS)
            textRow()
                .frame(maxWidth: maxLineWidth)
                .safeAreaPadding(.horizontal, 4 * .grid)
                .safeAreaPadding(.bottom, 4 * .grid)
        #else
            // 一行合并：左边切换键 ＋ 「按住说话」或打字框（Chris 2026-12-07，像微信）。
            // 底部那条独立的说话条在开着文字框时就不画了（见 `CCRootView.bottomBar`）。
            HStack(alignment: .bottom, spacing: 2 * .grid) {
                modeButton()
                if voiceMode {
                    CCTalkBar()
                } else {
                    textRow()
                }
                #if os(iOS)
                    plusButton()
                #endif
            }
            .frame(maxWidth: maxLineWidth)
            #if os(iOS)
            .sheet(isPresented: $plusPresented) {
                CCPlusPanel()
                    .presentationDetents([.height(260)])
            }
            #endif
            .safeAreaPadding(.horizontal, 4 * .grid)
            .safeAreaPadding(.bottom, 4 * .grid)
        #endif
    }

    private func textRow() -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            textField()
            // 发送靠键盘上的「发送」键（微信也没有单独的发送箭头）。Chris 2026-12-08：「向上的小箭头用不着」。
            #if os(visionOS) || os(macOS)
                sendButton()
            #endif
        }
        .frame(minHeight: 12 * .grid)
        #if !os(visionOS)
            .background(.bg2)
        #endif
            .clipShape(RoundedRectangle(cornerRadius: 6 * .grid))
    }

    /// 「＋」：微信那样的功能面板（`CCPlusPanel`）。
    private func plusButton() -> some View {
        Button {
            keyboardFocus = false
            plusPresented = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.fg1)
                .frame(width: 12 * .grid, height: 12 * .grid)
                .background(Circle().fill(.bg2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "更多功能"))
    }

    /// 打字 ⇄ 语音。切到打字直接弹键盘，切回语音收键盘。
    private func modeButton() -> some View {
        Button {
            voiceMode.toggle()
            keyboardFocus = !voiceMode
        } label: {
            Image(systemName: voiceMode ? "keyboard" : "mic")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.fg1)
                .frame(width: 12 * .grid, height: 12 * .grid)
                .background(Circle().fill(.bg2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: voiceMode ? "切到打字" : "切到语音"))
    }

    @ViewBuilder
    private func textField() -> some View {
        TextField("message.placeholder", text: $messageText, axis: .vertical)
        #if os(iOS)
            .focused($keyboardFocus)
        #endif
        #if os(visionOS)
        .textFieldStyle(.roundedBorder)
        .hoverEffectDisabled()
        #else
        .textFieldStyle(.plain)
        #endif
        .lineLimit(3)
        .submitLabel(.send)
        .onSubmit {
            // Will be called on macOS/Simulator with hardware keyboard
            Task {
                await sendMessage()
            }
        }
        .onChange(of: messageText.last?.isNewline ?? false) { _, forceSubmit in
            // onSubmit won't be called by the submit key when using a software keyboard with a .vertical TextField
            if forceSubmit {
                Task {
                    await sendMessage()
                }
            }
        }
        #if !os(visionOS)
        .foregroundStyle(.fg1)
        #endif
        .padding()
    }

    @ViewBuilder
    private func sendButton() -> some View {
        AsyncButton(action: sendMessage) {
            Image(systemName: "arrow.up")
                .frame(width: 8 * .grid, height: 8 * .grid)
        }
        #if os(iOS)
        .padding([.bottom, .trailing], 3 * .grid)
        #else
        .padding([.bottom, .trailing], 2 * .grid)
        #endif
        .disabled(messageText.isEmpty)
        #if os(visionOS)
            .buttonStyle(.plain)
        #else
            .buttonStyle(RoundButtonStyle())
        #endif
    }

    private func sendMessage() async {
        guard !messageText.isEmpty else { return }
        let text = messageText
        messageText = ""
        keyboardFocus = false
        await slot.session.send(text: text)
    }
}
