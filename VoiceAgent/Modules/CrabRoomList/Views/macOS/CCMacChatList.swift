#if os(macOS)
    import AppKit
#endif
import LiveKit
import SwiftUI

#if os(macOS) || os(iOS)

/// 我的头像。点一下换图（Chris 12-09 11:37：「我点我自己的头像，你也不给我换照片」）。
/// 存在 `CCRoomIcons` 里，键是 `CCMyAvatar.key`（它只把键当字符串用，房间方块那套选图 / 存图原样复用）；
/// 没设过就是灰底人形方块。聊天里「我」的气泡旁边读的是同一张。
struct CCMacMyAvatar: View {
    var side: CGFloat = 36

    var body: some View {
        CCMyAvatarButton(side: side)
            .help(Text(verbatim: "点一下换头像"))
    }
}

// MARK: - 最左边的图标栏

/// 最左边一条窄图标栏：顶上让给红黄绿，下面是我的头像、聊天 / 房间 / 设置，最底部「挂断 / 连接」
/// （＝ 手机底部四格栏，微信这里是通讯录、收藏那些）。
///
/// 「房间」弹管理房间那张 sheet（⌘K 同一个）、「设置」开 ⌘, 那个设置窗口 —— 都是 Mac 上已有的去处，
/// 不在主窗口里另起一页，所以选中态只有「聊天」这一格。
struct CCMacRail: View {
    let rooms: CCRooms
    let onRooms: () -> Void
    let onSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: CCMacLook.trafficLights)
            // 头像到第一颗图标、图标之间的间距照微信量的：头像底到聊天图标顶约 25.5pt、图标中心距 48pt
            // （原来 33.5 / 56，竖着拉得太散）。图标框 34 高，所以间距 14、头像下 18。
            CCMacMyAvatar(side: 36)
                .padding(.bottom, 18)
            VStack(spacing: 14) {
                item("聊天", "message.fill", selected: true) {}
                // 快捷键只有 Mac 有（`CCMacCommands`）；iPad 上写出来读屏会念一个按不出来的键。
                #if os(macOS)
                    item("管理房间（⌘K）", "person.2", selected: false, action: onRooms)
                    item("设置（⌘,）", "gearshape", selected: false, action: onSettings)
                #else
                    item("管理房间", "person.2", selected: false, action: onRooms)
                    item("设置", "gearshape", selected: false, action: onSettings)
                #endif
            }
            Spacer(minLength: 16)
            connectButton
                .padding(.bottom, 18)
        }
        #if os(iOS)
        // iPadOS 26 窗口化时左上角有系统的红黄绿，正压在头像上（Chris 2026-12-11）。
        // 让整条栏从顶边的圆角区域让开：有红黄绿时往下挪出它的高度、剩下的高度重新排，
        // 全屏没有红黄绿时这句不起作用。
        .containerCornerOffset(.top, sizeToFit: true)
        #endif
        .frame(width: CCMacLook.railWidth)
        .frame(maxHeight: .infinity)
        .background {
            CCMacLook.rail
                // iPad 版内容留在安全区里，灰底要自己伸到状态栏底下，不然顶上露一截别的颜色。
                // （Mac 那边整块已经 `ignoresSafeArea(.top)`，不用这句。）
                #if os(iOS)
                .ignoresSafeArea()
                #endif
                .overlay { CCWindowDragArea() }
        }
    }

    private func item(_ title: String, _ icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(selected ? CCChatLook.brand : CCMacLook.icon)
                .frame(width: 40, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: title))
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 手机标签栏第四格那颗：连着＝红色挂断（挂断全部），没连＝连接（把勾选的房间连上）。
    private var connectButton: some View {
        let on = rooms.wantConnected
        return Button {
            if on {
                Task { await rooms.endAll() }
            } else {
                Task { await rooms.startAll() }
            }
        } label: {
            Image(systemName: on ? "phone.down.fill" : "phone")
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(on ? Color.red : CCMacLook.icon)
                .frame(width: 40, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: on ? "挂断全部（⌘⇧H）" : "连接"))
        .accessibilityLabel(Text(verbatim: on ? "挂断全部" : "连接"))
    }
}

// MARK: - 会话列表栏

/// 会话列表栏：浅灰底、行没有白底；顶上搜索框 ＋「⊕」；选中行整行绿底。
///
/// ⚠️ 读 `session.messages` 不触发重算（Session 是老式 ObservableObject，故意不订阅），
/// 跟手机列表一样用 `TimelineView` 每秒采样一次。排序和预览口径跟手机一致（`CCChatListRow.lastMessage`）。
struct CCMacChatList: View {
    let rooms: CCRooms
    let selected: String
    let onOpen: (String) -> Void
    let onRooms: () -> Void
    let onSettings: () -> Void

    @Environment(\.ccRendering) private var rendering
    @State private var query = ""
    @State private var iconEditing: CCRoomRef?
    @State private var voiceEditing: CCRoomRef?

    private var shown: [CCRoomSlot] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let base = q.isEmpty ? rooms.slots : rooms.slots.filter {
            $0.name.lowercased().contains(q) || CCBotName.display($0.name).lowercased().contains(q)
        }
        return base.enumerated()
            .map { (i: $0.offset, slot: $0.element, at: CCChatListRow.lastMessageDate($0.element)) }
            .sorted { a, b in
                switch (a.at, b.at) {
                case let (x?, y?) where x != y: return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                default: return a.i < b.i
                }
            }
            .map { $0.slot }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchRow
            TimelineView(.periodic(from: .now, by: rendering ? 1 : 3600)) { _ in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { slot in
                            row(slot)
                        }
                    }
                }
                .scrollIndicators(.automatic)
            }
        }
        .frame(maxHeight: .infinity)
        .background(CCMacLook.list)
        .sheet(item: $iconEditing) { ref in
            CCIconPickerSheet(room: ref.id)
                .frame(minWidth: 420, minHeight: 420)
        }
        .sheet(item: $voiceEditing) { ref in
            CCVoicePickerSheet(room: ref.id)
                .frame(minWidth: 420, minHeight: 480)
        }
    }

    /// 搜索框（灰色圆角、放大镜 ＋「搜索」左对齐）＋ 右边一颗「⊕」。
    private var searchRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(CCMacLook.secondary)
                TextField(text: $query, prompt: Text(verbatim: "搜索")) { EmptyView() }
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(CCMacLook.primary)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CCMacLook.search))

            Menu {
                Button { onRooms() } label: { Label("管理房间", systemImage: "person.2") }
                Button { onSettings() } label: { Label("设置", systemImage: "gearshape") }
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(CCMacLook.icon)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text(verbatim: "管理房间 / 设置"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .frame(height: CCMacLook.headerHeight)
        .background { CCWindowDragArea() }
    }

    private func row(_ slot: CCRoomSlot) -> some View {
        let isSelected = slot.name == selected
        return Button { onOpen(slot.name) } label: {
            CCMacChatRow(slot: slot, presence: rooms.presence(for: slot), selected: isSelected)
        }
        .buttonStyle(.plain)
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
            if slot.serverSupportsVoice {
                Button {
                    voiceEditing = CCRoomRef(id: slot.name)
                } label: {
                    Label("换声音", systemImage: "waveform")
                }
            }
            if slot.serverSupportsLectureMode {
                Button {
                    CCBotProfileSync.shared.toggleLectureMedia(for: slot)
                } label: {
                    Label(slot.lectureMediaEnabled ? "关闭多媒体讲课模式" : "开启多媒体讲课模式",
                          systemImage: slot.lectureMediaEnabled ? "play.rectangle.fill" : "play.rectangle")
                }
            }
        }
    }
}

/// 列表一行：36pt 圆角方块头像（截图实量）、名字 14pt、右上角时间 12pt 浅灰（字号字色见 `CCChatType`）、
/// 第二行预览 12pt 灰单行截断、静音时右下角铃铛斜杠；行之间一条很淡的线（从文字处起）。
/// 选中整行绿底、字变白（截图如此）。说话时头像换金属竖条 ＋ 绿框（`CCSpeakingAvatar`），跟手机同一套。
private struct CCMacChatRow: View {
    let slot: CCRoomSlot
    let presence: CCPresenceDot
    let selected: Bool

    private static let side: CGFloat = 36
    private static let hPad: CGFloat = 12
    private static let gap: CGFloat = 10

    var body: some View {
        HStack(spacing: Self.gap) {
            avatar
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(verbatim: CCBotName.display(slot.name))
                        .font(.system(size: CCChatType.wideListName))
                        .foregroundStyle(selected ? Color.white : CCMacLook.primary)
                        .lineLimit(1)
                    #if os(macOS)
                        if slot.isLocal {
                            Text(verbatim: "本机")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(selected ? Color.white.opacity(0.92) : CCMacLook.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(selected ? Color.white.opacity(0.22) : CCMacLook.separator.opacity(0.85))
                                )
                                .layoutPriority(1)
                        }
                    #endif
                    Spacer(minLength: 0)
                    if let d = preview.date {
                        // 24 小时制「21:27」「昨天 15:46」：微信 Mac 版就这么写，比「晚上 10:33」短一截、不抢名字的位置。
                        Text(verbatim: CCChatTime.label(d, twentyFourHour: true))
                            .font(.system(size: CCChatType.wideListTime))
                            .foregroundStyle(selected ? Color.white.opacity(0.75) : CCMacLook.secondary)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                HStack(spacing: 6) {
                    previewText
                        .font(.system(size: CCChatType.wideListPreview))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if slot.isMuted {
                        Image(systemName: "bell.slash")
                            .font(.system(size: 11))
                            .foregroundStyle(selected ? Color.white.opacity(0.75) : CCMacLook.secondary)
                            .accessibilityLabel(Text(verbatim: "已静音"))
                    }
                }
            }
        }
        .padding(.horizontal, Self.hPad)
        // 65：两张微信截图选中行都是 130px（2x）。
        .frame(height: 65)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? CCMacLook.selected : Color.clear)
        .overlay(alignment: .bottom) {
            if !selected {
                Rectangle()
                    .fill(CCMacLook.separator)
                    .frame(height: 0.5)
                    .padding(.leading, Self.hPad + Self.side + Self.gap)
                    .padding(.trailing, Self.hPad)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 第二行。状态那段（「等你回话：」「在忙 · 」）只把**前缀**染橙，后面的内容跟普通预览一样灰 ——
    /// 微信列表里也只有「@某某」「[草稿]」那几个字带色。原来整行系统橙，一列里就它最跳。
    /// 选中行（绿底）一律白字。
    private var previewText: Text {
        let p = preview
        let rest = Self.withoutEmoji(p.text)
        // 一个 Text 里两段颜色：用 AttributedString 拼（颜色写在属性上，外面不再套 foregroundStyle）。
        typealias Fg = AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute
        var head = AttributedString(p.prefix)
        var tail = AttributedString(rest)
        head[Fg.self] = selected ? Color.white.opacity(0.85) : CCMacLook.notice
        tail[Fg.self] = selected ? Color.white.opacity(0.85) : CCMacLook.secondary
        return Text(head + tail)
    }

    /// 预览里去掉 emoji：bot 的回报常以 📫 ✅ 这类状态符号打头，挤在 12pt 的灰字里是一颗颗彩色方块，
    /// 选中行绿底上的 ✅ 更是糊成一团（Chris 2026-12-12 截图）。整条只有 emoji（发了个表情）时原样留着，
    /// 跟微信列表里显示 👌 一样。只动列表预览，聊天里的原文不变。
    static func withoutEmoji(_ s: String) -> String {
        let kept = s.filter { ch in
            guard let first = ch.unicodeScalars.first else { return true }
            // 数字、#、* 也带 isEmoji 属性，单独出现时不算 emoji；要么自带彩色呈现、要么后面跟了变体选择符才算。
            let emoji = first.properties.isEmojiPresentation
                || (first.properties.isEmoji && ch.unicodeScalars.count > 1)
            return !emoji
        }
        let squeezed = kept.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return squeezed.isEmpty ? s : squeezed
    }

    private var avatar: some View {
        CCSpeakingAvatar(slot: slot, side: Self.side,
                         offline: presence.ccLooksOffline(botPresent: slot.botPresent))
            .overlay(
                RoundedRectangle(cornerRadius: CCSquareAvatar.cornerRadius(for: Self.side), style: .continuous)
                    .strokeBorder(slot.speakingShown ? Color.ccSpeaking : .clear, lineWidth: 2)
            )
            .shadow(color: slot.speakingShown ? .ccSpeaking.opacity(0.6) : .clear, radius: 6)
            .accessibilityLabel(Text(verbatim: presence.spoken))
    }

    /// 第二行写什么：等你回话 > 在忙 > 最后一句 > 没连上（同手机 `CCChatListRow.preview`）。
    /// 状态那两种把前缀单独拆出来（`prefix`），好只给前缀染色。
    private var preview: (prefix: String, text: String, date: Date?) {
        let best = CCChatListRow.lastMessage(slot)
        if let s = slot.botStatus.snap {
            if !s.wait.isEmpty { return ("等你回话：", s.wait, best?.1) }
            if s.on { return ("在忙 · ", s.act.isEmpty ? "处理中" : s.act, best?.1) }
        }
        if let best { return ("", best.0, best.1) }
        return ("", slot.isConnected ? "" : "没连上", nil)
    }
}

#endif
