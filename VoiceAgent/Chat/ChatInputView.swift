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
    @State private var phrasesPresented = false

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
        #elseif os(iOS)
            // 手机：**照微信输入行的尺寸比例**（Chris 2026-12-08 07:12「严格对标微信，人家 10 亿人测过」）：
            // 整条一块浅底 ＋ 顶上一根细线；左右是 30pt 描边圆圈图标；中间 40pt 高、6pt 圆角的白条，
            // 语音态是「按住 说话」，打字态是输入框。
            HStack(alignment: .center, spacing: 10) {
                modeButton()
                if voiceMode {
                    CCTalkBar(flat: true)
                } else {
                    textField()
                        .frame(minHeight: 40)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CCChatLook.field))
                }
                phrasesButton()
                plusButton()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(CCChatLook.inputBar.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) {
                Rectangle().fill(CCChatLook.hairline).frame(height: 0.5)
            }
            .sheet(isPresented: $plusPresented) {
                CCPlusPanel()
                    .presentationDetents([.height(260)])
            }
            .sheet(isPresented: $phrasesPresented) {
                CCPhrasesSheet()
                    .presentationDetents([.medium, .large])
            }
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
                #if os(macOS)
                    // 常用短句：跟手机同一份列表（`cc.phrases`），点一句直接发（2026-12-09 同步到 Mac）。
                    phrasesButton()
                #endif
            }
            .frame(maxWidth: maxLineWidth)
            #if os(macOS)
            .sheet(isPresented: $phrasesPresented) {
                CCPhrasesSheet()
                    .frame(minWidth: 380, idealWidth: 420, minHeight: 440, idealHeight: 520)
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

    #if os(iOS) || os(macOS)
        /// 常用短句（微信表情按钮那个位置）。Chris 2026-12-08 07:38。
        private func phrasesButton() -> some View {
            Button {
                keyboardFocus = false
                phrasesPresented = true
            } label: {
                Image(systemName: "text.bubble")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.fg0)
                    .frame(width: 30, height: 30)
                    .overlay(Circle().strokeBorder(Color.fg0, lineWidth: 1.4))
                    .contentShape(Rectangle().inset(by: -7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "常用短句"))
        }
    #endif

    /// 「＋」：微信那样的功能面板（`CCPlusPanel`）。
    private func plusButton() -> some View {
        Button {
            keyboardFocus = false
            plusPresented = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(.fg0)
                .frame(width: 30, height: 30)
                .overlay(Circle().strokeBorder(Color.fg0, lineWidth: 1.4))
                .contentShape(Rectangle().inset(by: -7))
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
            Image(systemName: voiceMode ? "keyboard" : "speaker.wave.2")
                .font(.system(size: voiceMode ? 13 : 14, weight: .regular))
                .foregroundStyle(.fg0)
                .frame(width: 30, height: 30)
                .overlay(Circle().strokeBorder(Color.fg0, lineWidth: 1.4))
                .contentShape(Rectangle().inset(by: -7))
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
        #if os(iOS)
        // 微信输入框：字跟框边留得少，整框 40pt 上下。
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        #else
        .padding()
        #endif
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
