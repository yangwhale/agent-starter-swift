import LiveKitComponents
import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// A multiplatform view that shows the chat input text field and send button.
struct ChatInputView: View {
    /// 只用来**发一条消息**（一个动作，不读任何状态），所以不订阅 ——
    /// `@EnvironmentObject` 会让这个输入框跟着 Session 的每条变化重算。
    /// 底部状态行只把 `slot.botStatus`（`let`，读它不算订阅）递给 `CCPhoneStatusFootnote`，
    /// 由那个小 View 自己读 `line` —— 状态变了只重算那一行。
    @Environment(CCRoomSlot.self) private var slot

    @FocusState.Binding var keyboardFocus: Bool
    @State private var messageText = ""
    /// iOS 输入框（`CCPhoneTextView`，UIKit）有没有焦点。`@FocusState` 管不到 UIKit 文本框，单独一份、双向同步。
    @State private var typing = false
    /// 这一行现在是「按住说话」还是打字框。默认语音（这个 app 主要靠说），记住上次的选择。
    @AppStorage("cc.chatInputVoice") private var voiceMode = true
    @State private var plusPresented = false
    #if os(iOS)
        @State private var emojiPresented = false
        @State private var emojiTarget = CCEmojiTarget()
        @State private var resumeTyping = false
        @State private var composing = false
        @State private var textHeight: CGFloat = ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight)
        @State private var cursorUTF16: Int?
        @State private var pendingCursor: Int?
        @State private var slashToast: String?
        @State private var slashToastTask: Task<Void, Never>?
    #endif
    /// 附件选取（＋ 面板里点了「照片 / 拍摄 / 文件」）。面板先关、关完再弹系统界面（两个 sheet 不能叠着弹）。
    @State private var attachPick: CCAttachPick?
    @State private var pendingPick: CCAttachPick?
    /// 宽屏（iPad 两栏）也用这条 iOS 输入行，但那边底部状态行在标题栏右侧（`CCMacChatHeader`），这里不画。
    @Environment(\.ccWide) private var wide
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
        /// 软键盘在不在屏幕上。**看系统键盘通知，不看 `keyboardFocus`**：
        /// 文字模式下点了别处、输入法自己收起、外接键盘时只剩一条候选栏 —— 这几种情况焦点和键盘对不上，
        /// 而底部状态行要躲的是「键盘这块东西」，不是「焦点」。
        @State private var keyboardUp = false
    #endif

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
        #if os(iOS)
            // 手机：**照微信输入行的尺寸比例**（Chris 2026-12-08 07:12「严格对标微信，人家 10 亿人测过」）：
            // 整条一块浅底 ＋ 顶上一根细线；左右是 30pt 描边圆圈图标；中间 40pt 高、6pt 圆角的白条，
            // 语音态是「按住 说话」，打字态是输入框。
            // 选了附件：输入行上方出一排缩略图托盘（`CCAttachTray`，设计 §4.2），托盘空时不占高度。
            VStack(spacing: 0) {
                CCSlashUnavailableToast(message: slashToast)
                if !voiceMode, !composing {
                    CCSlashCommandPanel(
                        store: slot.slashCommands,
                        text: messageText,
                        cursorUTF16: cursorUTF16,
                        isMac: false,
                        dismissedPrefix: nil,
                        selectedIndex: .constant(0),
                        onSelect: { applySlashCommand($0) }
                    )
                }
                VStack(spacing: 0) {
                    CCAttachTray(sender: slot.attach, onSend: { sendAttachments() })
                    HStack(alignment: .bottom, spacing: CCHitRules.Phone.spacing) {
                    modeButton()
                        .padding(.bottom, 5)
                    if voiceMode {
                        CCTalkBar(flat: true)
                    } else {
                        phoneTextField()
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CCChatLook.field))
                    }
                    CCActiveTurnsButton(style: .phone) { setTyping(false) }
                        .padding(.bottom, 5)
                    Button {
                        resumeTyping = typing
                        emojiTarget.capture()
                        setTyping(false)
                        emojiPresented = true
                    } label: {
                        // SF Symbols 的 face.smiling 在深色模式下会自动反转为实心圆；换用 .inverse 保持与旁侧按钮一致的描边样式。
                        Image(systemName: colorScheme == .dark ? "face.smiling.inverse" : "face.smiling")
                            .font(.system(size: 29, weight: .light))
                            .foregroundStyle(.fg0)
                            .frame(width: CCHitRules.Phone.emojiWidth, height: 30)
                            .ccHitOutset(CCHitRules.Phone.emoji)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 5)
                    .accessibilityLabel(Text(verbatim: "插入表情"))
                    .accessibilityIdentifier("cc.emoji")
                    plusButton()
                        .padding(.bottom, 5)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                // 引用条（App 引用第一期）：照微信放在输入行**下面**（Chris 原话；拍板第 2 条只把 Mac 挪到输入框里）。
                // 挂着时按住说话那段也带着它（R6）。
                CCQuoteBar(slot: slot)
            }
            .ccAnimation(.easeOut(duration: 0.15), value: slot.quote)
            .frame(maxWidth: .infinity)
            .background(CCChatLook.inputBar.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) {
                Rectangle().fill(CCChatLook.hairline).frame(height: 0.5)
            }
            // 底部状态行（`⏱ 45s · 📊 ctx 74% · …`，Chris 2026-12-13）：输入栏下面、home 指示条上面那块
            // 安全区空白的上半截。挂成 overlay 往下错开，**不占布局**：
            //   · 语音模式（「按住 说话」一条大按钮）：键盘不出来，底下一直是安全区空白，行就在那儿；
            //   · 文字模式：输入框长到三行时输入栏变高，overlay 贴着输入栏底边走，照样在安全区上半截；
            //     软键盘弹出时键盘直接贴着输入栏（第三方输入法底部那排地球 / 麦克风还占掉了 home 指示条那块），
            //     安全区空白没了 ⇒ **隐藏**，不插进输入框和键盘之间（那会把输入框顶高），也不盖在键盘上；
            //     键盘收起回到安全区上半截。
            // 两种模式切换、键盘弹收都只改透明度、不改任何尺寸，所以输入栏和聊天区不会跳。
            // 实现和「放不下就不画」的判据见 `CCPhoneStatusFootnote`。
            .overlay(alignment: .bottom) {
                if !wide {
                    CCPhoneStatusFootnote(status: slot.botStatus, keyboardUp: keyboardUp)
                }
            }
            }
            .animation(.easeOut(duration: 0.16), value: slashToast)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardUp = true
            }
            // 界面回归对照（r6）：测试页的「按钮发送」——不经过回车（"\n" 被拦下的那条路），直接走同一个发送函数
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("cc.uitest.sendNow"))) { _ in
                sendPipeline()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardUp = false
            }
            .sheet(isPresented: $plusPresented, onDismiss: {
                // 面板关干净了再弹相册 / 相机 / 文件（直接在面板里弹会撞上「已经在展示一个 sheet」）。
                if let p = pendingPick {
                    pendingPick = nil
                    attachPick = p
                }
            }) {
                CCPlusPanel(onPick: { pendingPick = $0 })
                    .presentationDetents([.height(CCPlusPanel.height)])
            }
            .modifier(CCAttachPickers(sender: slot.attach, pick: $attachPick, onSendLocation: { sendLocationMessage($0) }))
            // 按住说话松手时，托盘随语音走的话输入框里的字也一起带走（12-21，`CCRoomSlot.takeVoiceBundle`）；
            // 同时从 `slot.draftText` 恢复/同步草稿，切房间再回来草稿与多行高度不丢失。
            .onAppear {
                if messageText != slot.draftText { messageText = slot.draftText }
                let b = $messageText
                let curSlot = slot
                slot.draft = CCDraftBridge(
                    get: { b.wrappedValue },
                    clear: {
                        b.wrappedValue = ""
                        curSlot.draftText = ""
                    }
                )
            }
            .onChange(of: messageText) { _, newValue in
                if slot.draftText != newValue { slot.draftText = newValue }
                if newValue.isEmpty { cursorUTF16 = nil }
                if CCSlashCommandRules.activePrefix(text: newValue, cursorUTF16: cursorUTF16) != nil {
                    slot.slashCommands.ensureLoaded()
                }
            }
            .onChange(of: slot.name) { _, _ in
                messageText = slot.draftText
                cursorUTF16 = nil
                slashToast = nil
            }
            .sheet(isPresented: $emojiPresented, onDismiss: {
                if resumeTyping { setTyping(true) }
            }) {
                CCEmojiPicker { emoji in
                    messageText = voiceMode ? messageText + emoji : emojiTarget.insert(emoji, fallback: messageText)
                    voiceMode = false
                    resumeTyping = true
                }
                .presentationDetents([.medium, .large])
            }
        #elseif os(macOS)
            // Mac：照微信 Mac 版 —— 底部一整块大的多行输入框，下面一排小图标（在跑的任务、回形针、表情、按住说话的麦克风），
            // 右下角「发送」。回车发送、Shift+回车换行。Chris 2026-12-09 截图重做，见 `CCMacComposer`。
            CCMacComposer()
        #else
            textRow()
                .frame(maxWidth: maxLineWidth)
                .safeAreaPadding(.horizontal, 4 * .grid)
                .safeAreaPadding(.bottom, 4 * .grid)
        #endif
    }

    private func textRow() -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            textField()
            // 发送靠键盘上的「发送」键（微信也没有单独的发送箭头）。Chris 2026-12-08：「向上的小箭头用不着」。
            #if os(macOS)
                sendButton()
            #endif
        }
        .frame(minHeight: 12 * .grid)
            .background(.bg2)
            .clipShape(RoundedRectangle(cornerRadius: 6 * .grid))
    }

    /// 「＋」：微信那样的功能面板（`CCPlusPanel`）。
    private func plusButton() -> some View {
        Button {
            setTyping(false)
            plusPresented = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(.fg0)
                .frame(width: 30, height: 30)
                .overlay(Circle().strokeBorder(Color.fg0, lineWidth: 1.4))
                // 左边跟笑脸对半分空隙（原来各扩 7 重叠 4pt），右边扩到行尾内边距里补回 44（`CCHitRules.Phone`）。
                .ccHitOutset(CCHitRules.Phone.plus)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "更多功能"))
    }

    /// 打字 ⇄ 语音。切到打字直接弹键盘，切回语音收键盘。
    private func modeButton() -> some View {
        Button {
            voiceMode.toggle()
            setTyping(!voiceMode)
        } label: {
            Image(systemName: voiceMode ? "keyboard" : "speaker.wave.2")
                .font(.system(size: voiceMode ? 13 : 14, weight: .regular))
                .foregroundStyle(.fg0)
                .frame(width: 30, height: 30)
                .overlay(Circle().strokeBorder(Color.fg0, lineWidth: 1.4))
                .ccHitOutset(CCHitRules.Phone.mode)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: voiceMode ? "切到打字" : "切到语音"))
    }

    /// 弹 / 收键盘。iOS 的输入框是 UIKit 的（`CCPhoneTextView`），`keyboardFocus` 管不到它，两样一起改。
    private func setTyping(_ on: Bool) {
        keyboardFocus = on
        typing = on
    }

    #if os(iOS)
        /// iOS 打字框：UIKit TextKit 1 `UITextView`（`CCPhoneTextView`），为了长按「粘贴」能贴图片、iPad 拖文件到框上进托盘。
        /// 铺满剩余宽度横排折行，高度随内容增长至 5 行后框内滚动，删字缩回、发送恢复单行。
        private func phoneTextField() -> some View {
            CCPhoneTextView(
                text: $messageText,
                focused: $typing,
                composing: $composing,
                measuredHeight: $textHeight,
                emojiTarget: emojiTarget,
                sender: slot.attach,
                pendingCursor: $pendingCursor,
                onSelectionChange: { loc in
                    if cursorUTF16 != loc { cursorUTF16 = loc }
                }
            ) {
                sendPipeline()
            }
            .frame(maxWidth: .infinity)
            .frame(height: textHeight)
            .overlay(alignment: .topLeading) {
                if messageText.isEmpty, !composing {
                    Text("message.placeholder")
                        .font(.body)
                        .foregroundStyle(Color(uiColor: .placeholderText))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
        }

        private func applySlashCommand(_ command: CCSlashCommand) {
            switch CCSlashCommandRules.selectionAction(for: command) {
            case let .unavailable(msg):
                slashToast = msg
                slashToastTask?.cancel()
                slashToastTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2.8))
                    guard !Task.isCancelled, slashToast == msg else { return }
                    slashToast = nil
                }
            case let .send(cmdText):
                CCChatListRegistry.controller(slot.name)?.willSendMine()
                if slot.feed.send(text: cmdText, quote: nil) {
                    messageText = ""
                    slot.draftText = ""
                    cursorUTF16 = nil
                    pendingCursor = nil
                }
            }
        }
    #endif

    @ViewBuilder
    private func textField() -> some View {
        TextField("message.placeholder", text: $messageText, axis: .vertical)
        #if os(iOS)
            .focused($keyboardFocus)
        #endif
        .textFieldStyle(.plain)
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
        .foregroundStyle(.fg1)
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
        .buttonStyle(RoundButtonStyle())
    }

    /// 发送：回车 / 发送键里**同步**写进仓库、清空输入框（S10），**不收键盘**（S8，
    /// 原来发送路径上的 `setTyping(false)` 就是 18:41「发完键盘自己收回去」）。附件托盘照旧走 `CCAttachSender`。
    private func sendPipeline() {
        if !slot.attach.tray.isEmpty || (slot.quote != nil && !slot.serverSupportsQuote) {
            // 托盘有附件：整组走附件那条路（说明 ＋ 引用一起）；老服务端不认引用：折进正文那条路
            if slot.quote != nil {
                if slot.sendQuoted(text: messageText) { messageText = "" }
            } else if slot.attach.send(text: messageText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                messageText = ""
            }
            return
        }
        guard !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        #if os(iOS)
            if CCPasteTextView.sendClearOnly {   // 界面回归对照（r7 E 组）
                messageText = ""
                return
            }
            CCChatListRegistry.controller(slot.name)?.willSendMine()
        #endif
        if slot.feed.send(text: messageText, quote: slot.quote) {
            messageText = ""
            slot.quote = nil
        }
    }

    private func sendMessage() async {
        sendPipeline()
    }

    /// 发送已确认的位置文字消息，沿用现有文字发送链路。
    private func sendLocationMessage(_ message: String) {
        #if os(iOS)
            CCChatListRegistry.controller(slot.name)?.willSendMine()
        #endif
        _ = slot.feed.send(text: message, quote: nil)
    }

    /// 托盘整组 ＋ 输入框里的字（当说明）发出去。还在压缩 / 说明太长就不发、不清字（原因写在托盘上方）。
    private func sendAttachments() {
        let caption = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        if slot.quote != nil {
            if slot.sendQuoted(text: caption) {
                messageText = ""
                setTyping(false)
            }
            return
        }
        if slot.attach.send(text: caption) {
            messageText = ""
            setTyping(false)
        }
    }
}

#if os(iOS)
    /// 手机聊天页底部那行状态字，挂在输入栏的 `.overlay(alignment: .bottom)` 上（为什么放这儿见 `ChatInputView`）。
    ///
    /// 单独一个 View：读 `status.line` 的只有它，状态变了只重算这一行，不连带整条输入栏
    /// （`ChatInputView` 故意不订阅任何状态，见它顶上 `slot` 那段注释）。
    ///
    /// ## 怎么落到安全区上半截
    ///
    /// overlay 跟输入栏一样大、底边对齐；这行字的框高 = 安全区的一半，再往下错开同样的距离 ——
    /// 正好落在「输入栏底边 → 安全区中线」那一截。overlay 不占布局、也不被裁，画到输入栏外面没关系。
    ///
    /// 安全区高度读**窗口**的 `safeAreaInsets.bottom`，不用 GeometryReader：SwiftUI 那边的安全区
    /// 在键盘弹出时会把键盘也算进去，而这里要的只是 home 指示条那一块（键盘出来时本来就隐藏）。
    /// iPhone 只支持竖屏（pbxproj 里 `UISupportedInterfaceOrientations` 只有 Portrait），这个值不会中途变。
    ///
    /// 放不下就不画（Home 键机型安全区 0、iPad 窄窗口约 20pt），判据和理由在 `CCStatusLine.minSafeAreaInset`。
    /// 老服务端没有 `cc.status` ⇒ `line` 一直是 nil ⇒ 不画。
    struct CCPhoneStatusFootnote: View {
        let status: CCBotStatus
        let keyboardUp: Bool

        private static var homeIndicatorInset: CGFloat {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
            return (windows.first(where: \.isKeyWindow) ?? windows.first)?.safeAreaInsets.bottom ?? 0
        }

        var body: some View {
            let inset = Self.homeIndicatorInset
            if let line = status.line, CCStatusLine.fitsInSafeArea(bottomInset: Double(inset)) {
                CCStatusFootnote(line: line, color: CCChatLook.timestamp)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .frame(height: inset / 2)
                    .offset(y: inset / 2)
                    // 键盘弹出：立刻藏（不做淡出 —— 淡出那 0.15 秒里字会跟着输入栏一起压在升起的键盘上）。
                    // 键盘收起：等键盘落下去（系统动画约 0.25 秒）再淡入，不然字会先出现在还没收完的键盘上。
                    .opacity(keyboardUp ? 0 : 1)
                    .animation(keyboardUp ? nil : Animation.easeIn(duration: 0.2).delay(0.25), value: keyboardUp)
                    .allowsHitTesting(false)
            }
        }
    }
#endif

