import LiveKitComponents
import SwiftUI

struct ChatView: View {
    /// ⚠️ **这是全 app 唯一一个该保留 `@EnvironmentObject Session` 的地方。**
    ///
    /// 它显示的就是 `session.messages`，而那个属性没有镜像可读 ——
    /// 字幕本来就得跟着消息流走。代价（跟着 Session 每条变化重算）
    /// 在这里可以接受，因为**只有打开字幕时它才在视图树上**。
    ///
    /// 其余 8 处订阅都已经拆掉了，理由见 `CCRoomSlot` 里那段 ⛔。
    @EnvironmentObject private var session: Session
    @Environment(CCRoomSlot.self) private var slot

    /// 聊天框里的一行：LiveKit 的消息，或者按住说话发出去的一段原声（「我」的语音气泡）。
    ///
    /// 原来直接用 LiveKitComponents 的 `ChatScrollView`，它只认 `session.messages`，塞不进本地的
    /// 语音气泡（Chris 12-07 17:30 要在聊天框里回放自己录的原声）。所以这里照它的写法（倒置的
    /// ScrollView ＋ LazyVStack，新消息在底部、自动贴底）自己排一份，两种按时间混排。
    private enum Row: Identifiable {
        case message(ReceivedMessage)
        case clip(CCVoiceClips.Clip)
        var id: String {
            switch self {
            case let .message(m): "m-\(m.id)"
            case let .clip(c): "c-\(c.id)"
            }
        }
        var date: Date {
            switch self {
            case let .message(m): m.timestamp
            case let .clip(c): c.date
            }
        }
    }

    private var rows: [Row] {
        (session.messages.map(Row.message) + slot.voiceNote.clips.clips.map(Row.clip))
            .sorted { $0.date < $1.date }
    }

    var body: some View {
        let rows = rows
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack {
                    ForEach(rows.reversed()) { row in
                        view(for: row)
                            .upsideDown()
                            .id(row.id)
                    }
                }
            }
            .onChange(of: rows.count) { _, _ in proxy.scrollTo(rows.last?.id) }
            .upsideDown()
        }
        .padding(.horizontal)
        .ccAnimation(.default, value: rows.count)
    }

    @ViewBuilder
    private func view(for row: Row) -> some View {
        switch row {
        case let .message(m): message(m)
        case let .clip(c): voiceBubble(c)
        }
    }

    private func message(_ message: ReceivedMessage) -> some View {
        ZStack {
            switch message.content {
            case let .userTranscript(text), let .userInput(text):
                userTranscript(text)
            case let .agentTranscript(text):
                agentTranscript(text)
            }
        }
    }

    /// 「我」的语音气泡：播放键 ＋ 时长，转写回来以后**写在同一个气泡里**。点一下回放原声，再点停。
    ///
    /// Chris 12-07 22:51：一句话原来出现三遍（语音条、条下灰字、左边服务端回显）。
    /// 现在只留这一份 —— 服务端对带 clip id 的新版 App 不再回显那行（`livekit_out._publish_transcript`）。
    private func voiceBubble(_ clip: CCVoiceClips.Clip) -> some View {
        let playing = slot.voiceNote.clips.playingID == clip.id
        // 服务端转写（cc.voice.transcript）还没回来就只显示播放那一行。
        let line = CCVoiceNoteRules.transcriptLine(clip.transcript)
        return HStack(spacing: 2 * .grid) {
            Spacer(minLength: 4 * .grid)
            // 没发出去：气泡左边一个小三角，点一下按原 id 重发（跟微信那个红叹号一个位置）。
            if !clip.sent { retryButton(clip) }
            Button {
                slot.voiceNote.clips.toggle(clip)
            } label: {
                VStack(alignment: .leading, spacing: .grid) {
                    HStack(spacing: 2 * .grid) {
                        Image(systemName: playing ? "stop.fill" : "play.fill")
                        Image(systemName: "waveform")
                        Text(verbatim: String(format: "%.1f″", clip.duration))
                            .monospacedDigit()
                    }
                    .font(.system(size: 15))
                    .foregroundStyle(.fg2)
                    if let line {
                        Text(verbatim: line)
                            .font(.system(size: 17))
                            .foregroundStyle(clip.transcript?.status == .ok ? Color.fg1 : Color.fg4)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(.horizontal, 4 * .grid)
                .padding(.vertical, 2 * .grid)
                .background(
                    RoundedRectangle(cornerRadius: .cornerRadiusLarge)
                        .fill(.bg2)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: playing ? "停止回放" : "回放这段语音"))
        }
    }

    /// 重发键。补发途中换成转圈，防止连点发好几遍。
    @ViewBuilder
    private func retryButton(_ clip: CCVoiceClips.Clip) -> some View {
        if slot.voiceNote.resending.contains(clip.id) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 36, height: 36)
        } else {
            Button {
                slot.voiceNote.resend(clip)
            } label: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.orange)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "没发出去，点一下重发"))
        }
    }

    private func userTranscript(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 4 * .grid)
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 17))
                .padding(.horizontal, 4 * .grid)
                .padding(.vertical, 2 * .grid)
                .foregroundStyle(.fg1)
                .background(
                    RoundedRectangle(cornerRadius: .cornerRadiusLarge)
                        .fill(.bg2)
                )
        }
    }

    private func agentTranscript(_ text: String) -> some View {
        HStack {
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 17))
                .padding(.vertical, 2 * .grid)
            Spacer(minLength: 4 * .grid)
        }
    }
}

private struct UpsideDown: ViewModifier {
    func body(content: Content) -> some View {
        content
            .rotationEffect(.radians(Double.pi))
            .scaleEffect(x: -1, y: 1, anchor: .center)
    }
}

private extension View {
    func upsideDown() -> some View {
        modifier(UpsideDown())
    }
}
