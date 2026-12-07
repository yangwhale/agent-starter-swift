import LiveKit
import SwiftUI

#if os(iOS)

/// 手机首页：**会话列表**，一个 bot 一行，点进去是这个 bot 的全屏聊天。
///
/// Chris 2026-12-07 23:17 指着微信：「又简单、又省地方、又占满屏 …… 上面那三个 bot
/// 放到第一屏，点击某一个就进入这个 bot。」示意图确认后先做第一步（列表 ＋ 全屏聊天）。
///
/// 一行的内容跟示意图一致：头像、名字、最后一句、时间；在忙 / 等你回话那行改成橙色；
/// 在说话的头像外圈发亮；右下角在线点跟原来方块上的同一个组件。
/// 所有房间照旧后台连着（`CCRooms` 不变），这里只是换了个入口。
///
/// ⚠️ 读 `session.messages` 不会触发重算（Session 是老式 ObservableObject，这里故意不订阅，
/// 理由见 `CCRoomSlot`），所以跟方块行一样用 `TimelineView` 每秒采样一次。
struct CCChatListView: View {
    let rooms: CCRooms
    let onOpen: (String) -> Void
    let onSettings: () -> Void

    @Environment(\.ccRendering) private var rendering
    /// 正在换头像的那个房间（左滑 / 长按 →「换头像」）。
    @State private var iconEditing: CCRoomRef?

    var body: some View {
        TimelineView(.periodic(from: .now, by: rendering ? 1 : 3600)) { _ in
            List {
                ForEach(rooms.slots) { slot in
                    Button { onOpen(slot.name) } label: {
                        CCChatListRow(slot: slot, presence: rooms.presence(for: slot))
                    }
                    .buttonStyle(.plain)
                    // 原来方块上的「双击静音、长按换图标」搬到这里，照微信：左滑出按钮，长按出菜单。
                    // Chris 2026-12-07：「三个 bot 单独开关语音都没有开关 …… 不知道咋打开」。
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            CCHaptics.toggleMute()
                            rooms.toggleMute(slot.name)
                        } label: {
                            Label(slot.isMuted ? "取消静音" : "静音",
                                  systemImage: slot.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        }
                        .tint(slot.isMuted ? .green : .orange)
                        Button {
                            iconEditing = CCRoomRef(id: slot.name)
                        } label: {
                            Label("换头像", systemImage: "photo")
                        }
                        .tint(.gray)
                    }
                    .contextMenu {
                        Button {
                            rooms.toggleMute(slot.name)
                        } label: {
                            Label(slot.isMuted ? "取消静音" : "静音",
                                  systemImage: slot.isMuted ? "speaker.wave.2" : "speaker.slash")
                        }
                        Button {
                            iconEditing = CCRoomRef(id: slot.name)
                        } label: {
                            Label("换头像", systemImage: "photo")
                        }
                    }
                    .listRowBackground(CCChatLook.background)
                    .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .sheet(item: $iconEditing) { ref in
            CCIconPickerSheet(room: ref.id)
                .presentationDetents([.medium])
        }
        .background(CCChatLook.background)
        .navigationTitle(Text(verbatim: "CloseCrab"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: onSettings) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel(Text(verbatim: "管理房间和设置"))
            }
        }
    }
}

private struct CCChatListRow: View {
    let slot: CCRoomSlot
    let presence: CCPresenceDot

    private var icons: CCRoomIcons { .shared }

    var body: some View {
        HStack(spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: slot.name)
                        .font(.system(size: 17))
                        .foregroundStyle(.fg0)
                        .lineLimit(1)
                    Spacer()
                    if let d = preview.date {
                        Text(verbatim: Self.timeLabel(d))
                            .font(.system(size: 12))
                            .foregroundStyle(.fg3)
                    }
                }
                HStack(spacing: 6) {
                    Text(verbatim: preview.text)
                        .font(.system(size: 14))
                        .foregroundStyle(preview.busy ? Color.orange : Color.fg3)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // 静音了：右边一个小喇叭斜杠（微信「免打扰」那个铃铛的位置）。
                    if slot.isMuted {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.fg3)
                            .accessibilityLabel(Text(verbatim: "已静音"))
                    }
                }
            }
        }
        .contentShape(Rectangle())
        // 分隔线从文字那里开始，不从头像底下穿过（微信那样）。
        .alignmentGuide(.listRowSeparatorLeading) { _ in 62 }
        .accessibilityElement(children: .combine)
    }

    private var avatar: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let img = icons.image(for: slot.name) {
                    img.resizable().scaledToFill()
                } else {
                    Text(verbatim: icons.icon(for: slot.name))
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.fg0)
                }
            }
            .frame(width: 50, height: 50)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.bg2))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(slot.isSpeaking ? Color.ccSpeaking : .clear, lineWidth: 2)
            )
            .shadow(color: slot.isSpeaking ? .ccSpeaking.opacity(0.6) : .clear, radius: 8)
            .opacity(slot.isMuted ? 0.55 : 1)

            CCPresenceDotView(dot: presence, size: 13)
                .offset(x: 3, y: 3)
        }
    }

    /// 这一行第二行写什么。优先级：等你回话 > 在忙 > 最后一句（回复或你的语音）> 没连上。
    private var preview: (text: String, date: Date?, busy: Bool) {
        var best: (String, Date)?
        if let m = slot.session.messages.last {
            switch m.content {
            case let .agentTranscript(t), let .userTranscript(t), let .userInput(t):
                best = (t.trimmingCharacters(in: .whitespacesAndNewlines), m.timestamp)
            }
        }
        // 刚重启时会话里还是空的：用本地存下的最后一条（`CCChatHistory`）。
        if let l = CCChatHistory.shared.lines(room: slot.name).last, l.date > (best?.1 ?? .distantPast) {
            best = (l.text, l.date)
        }
        if let c = slot.voiceNote.clips.clips.last, c.date > (best?.1 ?? .distantPast) {
            let t = c.transcript?.text ?? ""
            best = (t.isEmpty ? "[语音]" : "[语音] \(t)", c.date)
        }
        // 等你回话 / 在忙 排最前，但时间照样显示最后一条消息的（右上角不空着）。
        if let s = slot.botStatus.snap {
            if !s.wait.isEmpty { return ("等你回话：\(s.wait)", best?.1, true) }
            if s.on { return ("在忙 · \(s.act.isEmpty ? "处理中" : s.act)", best?.1, true) }
        }
        if let best { return (best.0, best.1, false) }
        return (slot.isConnected ? "" : "没连上", nil, false)
    }

    private static func timeLabel(_ d: Date) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        if cal.isDateInToday(d) {
            f.dateFormat = "HH:mm"
        } else if cal.isDateInYesterday(d) {
            return "昨天"
        } else {
            f.dateFormat = "M/d"
        }
        return f.string(from: d)
    }
}

/// 聊天页导航栏中间那两行：名字 ＋ 此刻状态（原来那条状态带收进这里）。
struct CCChatTitle: View {
    let slot: CCRoomSlot

    var body: some View {
        let s = slot.botStatus.snap
        let busy = s.map { $0.on || !$0.wait.isEmpty } ?? false
        VStack(spacing: 1) {
            Text(verbatim: slot.name)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.fg0)
            // 在等你回话时只写「等你回话」—— 问的是什么，下面快捷回复和最后一条回复里都有，
            // 这里再写一遍是同一句话说两遍（Chris 2026-12-07）。
            Text(verbatim: s.map { $0.wait.isEmpty ? $0.headline : "等你回话" }
                 ?? (slot.isConnected ? "空闲" : "没连上"))
                .font(.system(size: 11.5))
                .foregroundStyle(busy ? Color.orange : Color.fg3)
                .lineLimit(1)
        }
        .frame(maxWidth: 240)
    }
}

#endif
