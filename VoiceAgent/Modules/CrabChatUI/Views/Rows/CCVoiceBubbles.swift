import SwiftUI

/// 另一台设备上按住说话的那段（补拉来的 / 实时同步来的 `ccv-<clip id>`）：跟本机语音气泡一个样子 ——
/// 播放键 ＋ 波形 ＋ 转写。点了才去服务端取音频（`cc.audio`，`CCHistoryAudio`），取回存本地、之后离线也能播；
/// 取的时候转圈，服务端也没了写「音频已过期」（Chris 2026-12-10：音频也要能在新设备上播）。
///
/// 单独成一个 View：自己的 `body` 只观察 `CCHistoryAudio` 里跟这一条有关的状态（同 `CCReplyControls` 的理由）。
struct CCRemoteVoiceBubble<Avatar: View>: View {
    let slot: CCRoomSlot
    let ref: String
    let text: String
    let avatarGap: CGFloat
    let textSize: CGFloat
    /// 气泡内容上限（`ChatView.bubbleLimit`，跟文字气泡同一个数）。
    let maxContent: CGFloat
    let mine: Color
    /// 菜单里「引用」（引转写，App 引用第一期）。nil 不出。
    let quote: (() -> Void)?
    @ViewBuilder let avatar: () -> Avatar

    var body: some View {
        let audio = CCHistoryAudio.shared
        let playing = audio.isPlaying(room: slot.name, ref: ref)
        let status = audio.status(room: slot.name, kind: .voice, ref: ref)
        return HStack(alignment: .top, spacing: avatarGap) {
            Spacer(minLength: 12 * .grid)
            CCVoiceBubbleBody(
                playing: playing,
                transcript: text,
                transcriptDimmed: false,
                copyText: CCCopyRules.remoteVoice(text),
                quote: quote,
                textSize: textSize,
                lineSpacing: CCChatType.lineSpacing(for: textSize),
                maxContent: maxContent,
                mine: mine,
                toggle: { Task { await audio.toggleVoice(slot, ref: ref) } }
            ) {
                HStack(spacing: 2 * .grid) {
                    if status == .fetching {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: playing ? "stop.fill" : "play.fill")
                    }
                    Image(systemName: "waveform")
                    if let note = CCHistoryAudioRules.label(status) {
                        Text(verbatim: note).font(.system(size: 12))
                    }
                }
            }
            avatar()
        }
    }
}

/// 右边语音气泡的身子（本机按住说话的那段、另一台设备同步来的那段共用）：上面播放那一行，下面转写。
///
/// 转写要能选中、能拷贝（Chris 2026-12-15）。原来整个气泡是一个 `Button`，转写的 `Text` 在按钮的 label 里 ——
/// 按钮把点按和拖动都吃掉了，挂 `.textSelection` 也没用。两个平台分开处理：
/// - **Mac**：只有播放那一行是按钮；转写挪出按钮、`.textSelection(.enabled)`，
///   跟 bot 回复一样拖选 ＋ ⌘C ＋ 右键「拷贝」。播放那一行右键也有「拷贝」（拷整段转写）。
/// - **iOS**：照旧整个气泡点一下回放（手指点在字上也能放，不改老习惯），长按出「拷贝」菜单拷整段转写。
///   iOS 上 SwiftUI `Text` 的 `.textSelection` 也是长按出菜单拷整段、不能拖选局部（文字气泡同样如此），两边效果一致。
/// 转写还没回来 / 是占位符（「没听到声音」）时 `copyText` 为 nil，不出菜单（规则见 `CCCopyRules`）。
struct CCVoiceBubbleBody<Header: View>: View {
    let playing: Bool
    let transcript: String?
    let transcriptDimmed: Bool
    let copyText: String?
    /// 菜单里「引用」（引转写，App 引用第一期 2026-12-15）。转写没回来 / 占位符 / 没发出去 ⇒ nil，不出这一项。
    let quote: (() -> Void)?
    let textSize: CGFloat
    let lineSpacing: CGFloat
    /// 内容上限（跟文字气泡同一个数），转写长了照样折行，不比文字气泡宽。
    let maxContent: CGFloat
    let mine: Color
    let toggle: () -> Void
    @ViewBuilder let header: () -> Header

    var body: some View {
        #if os(macOS)
            CCMaxWidth(max: maxContent) {
                VStack(alignment: .leading, spacing: .grid) {
                    Button(action: toggle) {
                        styledHeader
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: playing ? "停止回放" : "回放这段语音"))
                    transcriptText
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, CCChatType.bubblePadH)
            .padding(.vertical, CCChatType.bubblePadV)
            .ccBubble(mine, tailLeft: false)
            // 右键：引用 · 拷贝（整个气泡一层 AppKit 右键，转写上的选字不抢；在鼠标处弹浮层）
            .ccMessageMenu(menuActions)
        #else
            Button(action: toggle) {
                CCMaxWidth(max: maxContent) {
                    VStack(alignment: .leading, spacing: .grid) {
                        styledHeader
                        transcriptText
                    }
                }
                .padding(.horizontal, CCChatType.bubblePadH)
                .padding(.vertical, CCChatType.bubblePadV)
                .ccBubble(mine, tailLeft: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: playing ? "停止回放" : "回放这段语音"))
            // 长按：引用 · 拷贝，气泡旁弹锚定浮层（12-16 二次返工）。短按照旧回放。
            .ccMessageMenu(menuActions)
        #endif
    }

    private var styledHeader: some View {
        header()
            .font(.system(size: 14))
            .foregroundStyle(CCChatLook.onMine.opacity(0.7))
    }

    @ViewBuilder
    private var transcriptText: some View {
        if let transcript {
            Text(verbatim: transcript)
                .font(.system(size: textSize))
                .lineSpacing(lineSpacing)
                .foregroundStyle(transcriptDimmed ? CCChatLook.onMine.opacity(0.55) : CCChatLook.onMine)
                .multilineTextAlignment(.leading)
        }
    }

    /// 拷贝 · 引用（引转写）。没有可拷的字、也不能引 ⇒ 空表，不挂菜单。
    private var menuActions: [CCMenuAction] {
        CCMenuAction.message(copy: copyText, quote: quote)
    }
}

/// 补发（点了重发键）途中气泡左边那一格：头 1 秒什么都不画，还没发完才亮一个**不动的**浅灰小时钟 ——
/// 不转圈（Chris 12-21 00:07「一转圈圈人就会焦虑」）。阈值在 `CCVoiceSendMark.slowAfter`。
struct CCVoiceResendClock: View {
    let since: Date
    @State private var shown: Bool

    init(since: Date) {
        self.since = since
        _shown = State(initialValue: CCVoiceSendMark.slowDelay(elapsed: Date().timeIntervalSince(since)) == 0)
    }

    var body: some View {
        Group {
            if shown {
                Image(systemName: "clock")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(verbatim: "还在发"))
            } else {
                Color.clear
            }
        }
        .frame(width: 36, height: 36)
        .task(id: since) {
            let wait = CCVoiceSendMark.slowDelay(elapsed: Date().timeIntervalSince(since))
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled { shown = true }
        }
    }
}
