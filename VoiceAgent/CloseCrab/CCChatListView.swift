import LiveKit
import LiveKitComponents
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
    /// 右上角「＋」菜单里的「管理房间」：切到底部「房间」那一格。
    var onRooms: () -> Void = {}

    @Environment(\.ccRendering) private var rendering
    /// 正在换头像的那个房间（左滑 / 长按 →「换头像」）。
    @State private var iconEditing: CCRoomRef?
    @State private var query = ""

    private var shown: [CCRoomSlot] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? rooms.slots : rooms.slots.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: rendering ? 1 : 3600)) { _ in
            List {
                // 搜索框：灰底上一条白色圆角条，跟微信首页同一个位置、同一个样子。按名字筛 bot。
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15))
                        .foregroundStyle(CCChatLook.secondaryText)
                    TextField("搜索", text: $query)
                        .font(.system(size: 16))
                        .multilineTextAlignment(query.isEmpty ? .center : .leading)
                        .submitLabel(.search)
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CCChatLook.row))
                .listRowBackground(CCChatLook.page)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 10, trailing: 8))

                ForEach(shown) { slot in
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
                        .tint(slot.isMuted ? CCChatLook.brand : .orange)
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
                    .listRowBackground(CCChatLook.row)
                    .listRowSeparatorTint(CCChatLook.separator)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
        }
        .sheet(item: $iconEditing) { ref in
            CCIconPickerSheet(room: ref.id)
                .presentationDetents([.medium])
        }
        .background(CCChatLook.page)
        .navigationTitle(Text(verbatim: "CloseCrab"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(CCChatLook.page, for: .navigationBar)
        .toolbar {
            // 右上角一个描边「⊕」，跟微信同位置；点开就地下拉（管理房间 / 设置）。
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { onRooms() } label: { Label("管理房间", systemImage: "person.2") }
                    Button { onSettings() } label: { Label("设置", systemImage: "gearshape") }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(CCChatLook.primaryText)
                }
            }
            .sharedBackgroundVisibility(.hidden)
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
                        .foregroundStyle(CCChatLook.primaryText)
                        .lineLimit(1)
                    Spacer()
                    if let d = preview.date {
                        Text(verbatim: Self.timeLabel(d))
                            .font(.system(size: 12))
                            .foregroundStyle(CCChatLook.secondaryText)
                    }
                }
                HStack(spacing: 6) {
                    Text(verbatim: preview.text)
                        .font(.system(size: 14))
                        .foregroundStyle(preview.busy ? Color.orange : CCChatLook.secondaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // 静音了：右边一个小喇叭斜杠（微信「免打扰」那个铃铛的位置）。
                    if slot.isMuted {
                        Image(systemName: "bell.slash")
                            .font(.system(size: 13))
                            .foregroundStyle(CCChatLook.secondaryText)
                            .accessibilityLabel(Text(verbatim: "已静音"))
                    }
                }
            }
        }
        .contentShape(Rectangle())
        // 分隔线从文字那里开始，不从头像底下穿过（微信那样）。
        .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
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
            .frame(width: 48, height: 48)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.bg2))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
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

/// 聊天页导航栏中间：**一排小头像 ＋ 一行小字状态**。
///
/// Chris 2026-12-08 01:04：「头顶那个地方还是可以放原来那几个头像 …… 做小一点，至少能放 3 到 4 个；
/// 谁说话谁就有绿光；单击头像切换，双击静音或解除静音，这个挺有用的，弄回来。」
/// 状态小字留在下面（原来那条状态带收进这里）。
struct CCChatHeader: View {
    let rooms: CCRooms
    let active: CCRoomSlot
    let onSwitch: (String) -> Void

    /// 最多放 4 个（Chris 2026-12-08）。当前这个一定在里面，其余按原顺序补满，顺序不打乱。
    private var shown: [CCRoomSlot] {
        let all = rooms.slots
        guard all.count > 4 else { return all }
        let others = all.filter { $0.name != active.name }.prefix(3).map(\.name)
        let keep = Set(others + [active.name])
        return all.filter { keep.contains($0.name) }
    }

    var body: some View {
        let s = active.botStatus.snap
        let busy = s.map { $0.on || !$0.wait.isEmpty } ?? false
        VStack(spacing: 2) {
            HStack(alignment: .center, spacing: 8) {
                ForEach(shown) { slot in
                    CCMiniTile(slot: slot, isActive: slot.name == active.name,
                               presence: rooms.presence(for: slot))
                        // 双击写在单击前面：SwiftUI 会等双击判定失败再认单击。
                        .onTapGesture(count: 2) {
                            CCHaptics.toggleMute()
                            rooms.toggleMute(slot.name)
                        }
                        .onTapGesture {
                            if slot.name != active.name { onSwitch(slot.name) }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: "\(slot.name)\(slot.isMuted ? "，已静音" : "")"))
                        .accessibilityAction(named: Text(verbatim: slot.isMuted ? "取消静音" : "静音")) {
                            rooms.toggleMute(slot.name)
                        }
                }
            }
            // 在等你回话时只写「等你回话」—— 问的是什么，下面快捷回复和最后一条回复里都有。
            Text(verbatim: "\(active.name) · " + (s.map { $0.wait.isEmpty ? $0.headline : "等你回话" }
                 ?? (active.isConnected ? "空闲" : "没连上")))
                .font(.system(size: 10.5))
                .foregroundStyle(busy ? Color.orange : Color.fg3)
                .lineLimit(1)
        }
    }
}

/// 导航栏里的小头像：在说话外圈绿光，当前这个白圈，静音的变淡 ＋ 喇叭斜杠，右下角在线点。
private struct CCMiniTile: View {
    let slot: CCRoomSlot
    let isActive: Bool
    let presence: CCPresenceDot

    private var icons: CCRoomIcons { .shared }
    /// 当前这个大、其余小一号且变淡 —— 一眼看出谁是主（Chris 2026-12-08：两个图标分不清主次）。
    private var side: CGFloat { isActive ? 34 : 26 }

    var body: some View {
        ZStack {
            Group {
                if let img = icons.image(for: slot.name) {
                    img.resizable().scaledToFill()
                } else {
                    Text(verbatim: icons.icon(for: slot.name))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.fg0)
                }
            }
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.bg2))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .opacity(slot.isMuted ? 0.45 : (isActive ? 1 : 0.6))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(slot.isSpeaking ? Color.ccSpeaking
                                  : (isActive ? CCChatLook.brand : .clear),
                                  lineWidth: 2)
            )
            .shadow(color: slot.isSpeaking ? .ccSpeaking.opacity(0.7) : .clear, radius: 6)

            if slot.isMuted {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(2.5)
                    .background(Circle().fill(.fgSerious))
                    .offset(x: -side / 2 + 3, y: -side / 2 + 3)
            }
            CCPresenceDotView(dot: presence, size: 8)
                .offset(x: side / 2 - 2, y: side / 2 - 2)
        }
        .frame(width: side + 4, height: side + 4)
        .contentShape(Rectangle())
        .scaleEffect(slot.isSpeaking ? 1.06 : 1)
        .ccAnimation(CC.Motion.snap, value: slot.isSpeaking)
    }
}

/// 聊天页右上角「⋯」：就地往下弹的菜单（原来控制栏上的几样开关）。
///
/// 单独拆成一个视图，是为了用 `@ObservedObject` 订阅 `LocalMedia` —— 麦克风开没开
/// 要在菜单里打勾，不订阅的话菜单里会是旧状态。
struct CCChatMenu: View {
    let rooms: CCRooms
    let slot: CCRoomSlot
    @ObservedObject var localMedia: LocalMedia
    private var policy: CCAudioSessionPolicy { .shared }

    var body: some View {
        Menu {
            Button {
                Task { await localMedia.toggleMicrophone() }
            } label: {
                Label(localMedia.isMicrophoneEnabled ? "挂断语音通话" : "语音通话",
                      systemImage: localMedia.isMicrophoneEnabled ? "phone.down" : "phone")
            }
            Button {
                policy.setHeadsetControl(!policy.headsetControl)
            } label: {
                Label(policy.headsetControl ? "独占音频：开" : "独占音频：关",
                      systemImage: policy.headsetControl ? "checkmark.circle.fill" : "circle")
            }
            Button {
                CCHaptics.toggleMute()
                rooms.toggleMute(slot.name)
            } label: {
                Label(slot.isMuted ? "取消静音 \(slot.name)" : "静音 \(slot.name)",
                      systemImage: slot.isMuted ? "speaker.wave.2" : "speaker.slash")
            }
            Divider()
            Button(role: .destructive) {
                Task { await rooms.endAll() }
            } label: {
                Label("挂断全部", systemImage: "phone.down.fill")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.fg0)
        }
        .accessibilityLabel(Text(verbatim: "更多"))
    }
}

#endif
