#if os(macOS)
    import AppKit
#endif
import LiveKit
import LiveKitComponents
import SwiftUI

#if os(macOS)

/// 底部一整块大的多行输入框（约占窗口高度 1/4），下面一排小图标：在跑的任务、回形针、表情、按住说话的麦克风；
/// 右下角「发送」（空着灰底，有字变绿）。回车发送、Shift+回车换行。
///
/// 文本框用 AppKit 的 `NSTextView`（`CCMacTextView`）不用 SwiftUI `TextEditor`：
/// 回车发送要在**输入法没在拼字的时候**才算 —— 拼音输入时回车是「上屏英文」，
/// `NSTextViewDelegate.doCommandBy(insertNewline:)` 只在输入法不吃这个键时才回调，正好是这条判断。
struct CCMacComposer: View {
    @Environment(CCRoomSlot.self) private var slot
    @Environment(\.colorScheme) private var colorScheme
    @State private var text = ""
    /// 输入法正在拼字（有未上屏的 marked text）。
    @State private var composing = false
    @State private var emojiTarget = CCEmojiTarget()
    /// 回形针选文件（附件第一期）。
    @State private var attachPick: CCAttachPick?
    @State private var cursorUTF16: Int?
    @State private var pendingCursor: Int?
    @State private var selectedSlashIndex = 0
    @State private var lastSlashPrefix: String?
    @State private var dismissedSlashPrefix: String?
    @State private var slashToast: String?
    @State private var slashToastTask: Task<Void, Never>?

    /// 有字，或者托盘里有能发的附件（不在压缩中）。挂着引用时同样要有字或附件（引用本身不算一条消息）。
    private var canSend: Bool {
        slot.attach.tray.isEmpty ? !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : slot.attach.canSend
    }

    var body: some View {
        VStack(spacing: 0) {
            CCSlashUnavailableToast(message: slashToast)
            if !composing {
                CCSlashCommandPanel(
                    store: slot.slashCommands,
                    text: text,
                    cursorUTF16: cursorUTF16,
                    isMac: true,
                    dismissedPrefix: dismissedSlashPrefix,
                    selectedIndex: $selectedSlashIndex,
                    onSelect: { applySlashCommand($0) }
                )
            }
            composerBody
        }
        .animation(.easeOut(duration: 0.16), value: slashToast)
            // 按住 🎤 说话松手时，托盘随语音走的话框里的字也一起带走（12-21，`CCRoomSlot.takeVoiceBundle`）；
            // 同时同步 `slot.draftText`，切换房间带草稿回来不丢失。
            .onAppear {
                if text != slot.draftText { text = slot.draftText }
                let b = $text
                let curSlot = slot
                slot.draft = CCDraftBridge(
                    get: { b.wrappedValue },
                    clear: {
                        b.wrappedValue = ""
                        curSlot.draftText = ""
                    }
                )
            }
            .onChange(of: text) { _, newValue in
                if slot.draftText != newValue { slot.draftText = newValue }
                if newValue.isEmpty { cursorUTF16 = nil }
                syncSlashPrefixState(text: newValue, cursor: cursorUTF16)
            }
            .onChange(of: cursorUTF16) { _, newCursor in
                syncSlashPrefixState(text: text, cursor: newCursor)
            }
            .onChange(of: slot.name) { _, _ in
                text = slot.draftText
                cursorUTF16 = nil
                selectedSlashIndex = 0
                lastSlashPrefix = nil
                dismissedSlashPrefix = nil
                slashToast = nil
            }
    }

    @ViewBuilder
    private var composerBody: some View {
        VStack(spacing: 0) {
            // 选了 / 粘贴了 / 拖进来的附件：输入框上方一排缩略图（`CCAttachTray`）。发送用右下角那颗「发送」。
            CCAttachTray(sender: slot.attach)
            // 引用条（App 引用第一期）：Mac 放在输入框里、文字区上方（拍板第 2 条 —— 下面一排是工具按钮，放下面会挤）。
            CCQuoteBar(slot: slot, inComposer: true)
                .padding(.horizontal, 12)
                .padding(.top, slot.quote == nil ? 0 : 10)
            ZStack(alignment: .topLeading) {
                CCMacTextView(text: $text, composing: $composing, emojiTarget: emojiTarget, fontSize: 14,
                              pendingCursor: $pendingCursor,
                              onSelectionChange: { loc in
                                  if cursorUTF16 != loc { cursorUTF16 = loc }
                              },
                              onKeyCommand: { handleSlashKey($0) },
                              onPaste: { CCMacPasteboardIntake.take($0, into: slot.attach, prefix: "Pasted") },
                              onDrop: { CCMacPasteboardIntake.take($0, into: slot.attach, prefix: "Dropped") },
                              onDropTargeted: { slot.attach.dropHover = $0 }) { send() }
                // 输入法还在拼字（候选没上屏）时 `text` 仍是空的，占位字要跟着藏起来，
                // 不然会和输入法的拼音叠在一起（Chris 2026-12-10 截图）。
                if text.isEmpty, !composing {
                    Text(verbatim: "输入消息，按住 🎤 说话")
                        .font(.system(size: 14))
                        .foregroundStyle(CCMacLook.secondary)
                        .padding(.leading, 5)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            // 间距 16 → 14、图标布局框 26 → 28（`CCHitRules.Composer`）：点击区大了，图标中心一点没挪。
            HStack(spacing: CCHitRules.Composer.spacing) {
                CCActiveTurnsButton(style: .mac)

                // 回形针：选文件 / 图片（Mac 没有「＋」面板）。图片会压成 JPEG，其余原样发；也可以 ⌘V 粘贴、直接拖进聊天区。
                Button {
                    attachPick = .files
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(CCMacLook.icon)
                        .ccHitArea(CCHitRules.Composer.layout, hover: true)
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: "发送文件或图片（也可以 ⌘V 粘贴、拖进聊天区）"))
                .accessibilityLabel(Text(verbatim: "发送文件"))

                Button {
                    attachPick = .location
                } label: {
                    Image(systemName: "location")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(CCMacLook.icon)
                        .ccHitArea(CCHitRules.Composer.layout, hover: true)
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: "发送当前位置"))
                .accessibilityLabel(Text(verbatim: "发送位置"))

                Button {
                    guard let editor = emojiTarget.editor, let window = editor.window,
                          window.makeFirstResponder(editor) else { return }
                    NSApp.orderFrontCharacterPalette(nil)
                } label: {
                    // SF Symbols 的 face.smiling 在深色模式下会自动反转为实心圆；换用 .inverse 保持与同排按钮一致的描边样式。
                    Image(systemName: colorScheme == .dark ? "face.smiling.inverse" : "face.smiling")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(CCMacLook.icon)
                        .ccHitArea(CCHitRules.Composer.layout, hover: true)
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: "插入表情"))
                .accessibilityLabel(Text(verbatim: "插入表情"))
                .accessibilityIdentifier("cc.emoji")

                CCMacMicButton()

                Spacer(minLength: 8)

                Button {
                    send()
                } label: {
                    Text(verbatim: "发送")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(canSend ? Color.white : CCMacLook.secondary)
                        .frame(width: 72, height: 30)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(canSend ? CCChatLook.brand : CCMacLook.sendIdle))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(Text(verbatim: "发送（回车）"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CCMacLook.composer))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(CCMacLook.composerBorder, lineWidth: 1))
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 8)
        // 约占窗口高度的 1/4（截图里输入框从 68% 高处开始），窗口很矮时至少 140。
        .containerRelativeFrame(.vertical) { h, _ in max(140, (h * 0.25).rounded()) }
        // 输入框空着时按 Esc 取消引用（§2）。焦点在 NSTextView 里时 Esc 可能先被它吃掉 —— 那样就只能点 ✕（待实测）。
        .onExitCommand {
            if text.isEmpty, slot.quote != nil { slot.quote = nil }
        }
        .ccAnimation(.easeOut(duration: 0.15), value: slot.quote)
        .modifier(CCAttachPickers(sender: slot.attach, pick: $attachPick, onSendLocation: { sendLocationMessage($0) }))
    }

    private func sendLocationMessage(_ message: String) {
        _ = slot.feed.send(text: message, quote: nil)
    }

    private func syncSlashPrefixState(text: String, cursor: Int?) {
        let prefix = CCSlashCommandRules.activePrefix(text: text, cursorUTF16: cursor)
        if prefix != dismissedSlashPrefix { dismissedSlashPrefix = nil }
        if prefix != lastSlashPrefix {
            lastSlashPrefix = prefix
            selectedSlashIndex = 0
        }
        if prefix != nil { slot.slashCommands.ensureLoaded() }
    }

    private func activeSlashContext() -> (prefix: String, matches: [CCSlashMatch])? {
        guard !composing else { return nil }
        let store = slot.slashCommands
        guard store.isSupported, store.hasLoaded else { return nil }
        guard let prefix = CCSlashCommandRules.activePrefix(text: text, cursorUTF16: cursorUTF16),
              prefix != dismissedSlashPrefix else { return nil }
        let matches = CCSlashCommandRules.filter(store.commands, prefix: prefix)
        guard !matches.isEmpty else { return nil }
        return (prefix, matches)
    }

    private func handleSlashKey(_ key: CCMacComposerKey) -> Bool {
        guard let ctx = activeSlashContext() else { return false }
        switch key {
        case .moveUp:
            selectedSlashIndex = CCSlashCommandRules.moveSelection(current: selectedSlashIndex, delta: -1, count: ctx.matches.count)
            return true
        case .moveDown:
            selectedSlashIndex = CCSlashCommandRules.moveSelection(current: selectedSlashIndex, delta: 1, count: ctx.matches.count)
            return true
        case .cancel:
            dismissedSlashPrefix = ctx.prefix
            return true
        case .confirm:
            let idx = min(selectedSlashIndex, ctx.matches.count - 1)
            applySlashCommand(ctx.matches[idx].command)
            return true
        }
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
            if slot.feed.send(text: cmdText, quote: nil) {
                text = ""
                slot.draftText = ""
                cursorUTF16 = nil
                pendingCursor = nil
                dismissedSlashPrefix = nil
                lastSlashPrefix = nil
                selectedSlashIndex = 0
            }
        }
    }

    private func send() {
        // 打字一律本机起 cid、同步上屏、走 `cc.post`（R2）。托盘有附件 / 老服务端不认引用时走下面老路。
        if slot.attach.tray.isEmpty, slot.quote == nil || slot.serverSupportsQuote {
            if slot.feed.send(text: text, quote: slot.quote) {
                text = ""
                slot.quote = nil
            }
            return
        }
        // 挂着引用：整条走 `cc.post` 带 quote（老服务端折进正文），跟托盘里的附件合成一条（App 引用第一期）。
        if slot.quote != nil {
            if slot.sendQuoted(text: text) { text = "" }
            return
        }
        // 托盘里有附件：输入框的字当说明，整组发（`CCAttachSender.send`）。
        if !slot.attach.tray.isEmpty {
            if slot.attach.send(text: text) { text = "" }
        }
    }
}

/// 按住说话的小麦克风（输入框下面那排）。录音逻辑跟手机 / 原来那条说话条完全同一套（`CCVoiceNote`）：
/// 按下 `press`、拖动 `drag`（往上拖过 60pt 变「松开取消」）、松开 `release`。
/// 待机只是一颗灰麦克风；按住以后染色并在右边写当前状态（「松开 发送」之类，文案来自 `CCVoiceNoteRules.look`）。
private struct CCMacMicButton: View {
    @EnvironmentObject private var localMedia: LocalMedia
    @Environment(CCMicPolicy.self) private var mic
    @Environment(CCRoomSlot.self) private var slot

    private var note: CCVoiceNote { slot.voiceNote }

    private var look: CCVoiceNoteRules.Look {
        CCVoiceNoteRules.look(phase: note.phase,
                              micAlwaysOn: localMedia.isMicrophoneEnabled && !mic.isHolding,
                              micHeld: mic.isHolding, cancelArmed: note.cancelArmed, botName: CCBotName.display(slot.name))
    }

    private var tint: Color {
        switch look.tone {
        case .idle: CCMacLook.icon
        case .warming: .yellow
        case .live, .micOn, .ok: .ccSpeaking
        case .busy: .blue
        case .warn: .orange
        case .cancel: .red
        }
    }

    private var isLiveRecording: Bool { look.tone == .live && note.phase.isHeld }

    var body: some View {
        Group {
            if isLiveRecording {
                HStack(spacing: 6) {
                    Image(systemName: look.icon)
                        .font(.system(size: 13, weight: .semibold))
                    Text(verbatim: look.label)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if note.noVoiceHint {
                        Text(verbatim: "· 没听到声音")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.84))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                .padding(.horizontal, 10)
                .frame(minWidth: 148)
                .frame(height: CCHitRules.Composer.layout)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.ccSpeaking)
                        CCVoiceWaveBackdrop(levels: note.meterLevels, barWidth: 2, spacing: 2, maxBarFraction: 0.72)
                            .padding(.horizontal, 4)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: look.tone == .idle ? "mic" : look.icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(tint)
                        .frame(width: CCHitRules.Composer.layout, height: CCHitRules.Composer.layout)
                    if look.tone != .idle {
                        Text(verbatim: look.label)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(tint)
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                }
                .ccHitArea(CCHitRules.Composer.layout, hover: true)
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    note.press(micAlwaysOn: localMedia.isMicrophoneEnabled)
                    note.drag(dy: Double(v.translation.height))
                }
                .onEnded { _ in note.release() }
        )
        .ccAnimation(look.tone == .live || look.tone == .warming ? nil : CC.Motion.fade, value: look)
        .help(Text(verbatim: "按住说话"))
        .accessibilityLabel(Text(verbatim: look.label))
        .accessibilityAddTraits(.isButton)
        .onAppear {
            // 下一台录音机先建好，按下只剩 record()（同 `CCTalkBar`）。
            Task { @MainActor in note.prepareNext() }
        }
    }
}

#endif
