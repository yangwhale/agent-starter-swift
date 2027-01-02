#if os(macOS)
    import AppKit
#endif
import LiveKit
import LiveKitComponents
import SwiftUI

// Mac 和 iPad 宽屏共用：**照微信 Mac 版截图逐项排**（Chris 2026-12-09 否掉 60f06ca 那版两栏后重做）。
//
// ```
// ┌──────┬────────────────┬──────────────────────────────────┐
// │●●●   │ [🔍 搜索    ] ⊕ │ bot 名                    📞  ⋯  │ ← 标题栏只有名字 ＋ 小图标
// │ 头像 │ ▢ 名字   时间  │──────────────────────────────────│
// │ 💬   │   预览      🔕 │  ▢ 气泡               气泡 ▢     │
// │ 👥   │▓▓选中行（绿）▓▓│                                  │
// │ ⚙︎   │ ▢ …            │ ┌──────────────────────────────┐ │
// │      │                │ │ 大输入框                      │ │ ← 约占窗口 1/4
// │ 📞   │                │ │ 😊 🎤                  [发送] │ │
// └──────┴────────────────┴─┴──────────────────────────────┴─┘
//  60pt     250pt            其余
// ```
//
// 颜色是从截图上取的像素（浅色）：图标栏 #E3E3E3、列表 #EEEEF0、搜索框 #FAFAFA、选中行 #16AB71
// （截图里选中行的名字和时间是**白字**）、聊天底 #FAFAFA、对方气泡 #EEEEF0、输入框描边 #DBDBDB、
// 次要字 #9B9B9D。
//
// 2026-12-12 第二轮（Chris：跟微信 Mac 版并排放「显得很 low」）：两张微信截图逐项量过一遍，
// 对比表和量法在 `docs/mac-wechat-polish.md`。改动：自己的气泡 #95EC69 → #9DF29F（微信 Mac 版实际取色，
// #95EC69 是微信手机版的老绿）、正文 / 名字 #141414 → #1A1A1A、图标灰 #606060 → #676767、
// 标题 16 medium → 14 medium、图标栏间距 56 → 48、预览里的状态只染前缀且换微信的橙。
//
// iPad 宽屏（horizontalSizeClass == .regular）2026-12-11 起也走这套（Chris：「iPad 也用 Mac 那套两栏」）。
// 原来整份 `#if os(macOS)`，现在只把真正跟 AppKit / Mac 窗口绑死的留在 macOS 分支：
// 窗口拖动（`WindowDragGesture`）、底部大输入框（`NSTextView`，见 `CCMacComposer`）。
// iPad 聊天页底部用手机那条输入行（`ChatInputView` 的 iOS 分支：按住说话 ／ 打字切换）——
// 触屏上「按住说话」要一整条大按钮，Mac 那颗 26pt 小麦克风手指按不准；输入法拼字也交给 UIKit 自己处理。
// iPhone 竖屏仍是 `CCChatListView` 那套两级界面，不经过这里。
#if os(macOS) || os(iOS)

enum CCMacLook {
    #if os(macOS)
        static let railWidth: CGFloat = 60
    #else
        /// iPad 加宽到 72：iPadOS 26 系统红黄绿那颗胶囊从窗口左沿算到右端约 64pt，60 的栏会露出一截在会话列表上
        /// （Chris 2026-12-11 实机照片）。
        static let railWidth: CGFloat = 72
    #endif
    static let listWidth: CGFloat = 250
    /// 标题栏 / 搜索那一行的高度：两边对齐成一条线（截图里搜索框和 bot 名同一条中线）。
    static let headerHeight: CGFloat = 52
    #if os(macOS)
        /// 红黄绿三颗窗口按钮占掉的高度（图标栏顶上空出来给它们）。
        /// 52：微信头像顶边在红黄绿圆心下方约 36–38pt（两张截图量的），原来 40 只有 24pt，头像挤着红黄绿；
        /// 改成跟 `headerHeight` 一样，头像顶边正好对齐会话列表第一行的顶边（微信也是这样）。
        static let trafficLights: CGFloat = 52
    #else
        /// iPad 没有红黄绿：顶上的状态栏由安全区让开（iPad 版不 `ignoresSafeArea`），这里只留一点呼吸，
        /// 不然头像贴着状态栏底边。
        static let trafficLights: CGFloat = 10
    #endif

    private static func gray(_ v: Double) -> Color { Color(red: v / 255, green: v / 255, blue: v / 255) }

    static let rail = Color.ccAdaptive(light: gray(227), dark: Color(white: 0.11))
    static let list = Color.ccAdaptive(light: Color(red: 238 / 255, green: 238 / 255, blue: 240 / 255),
                                       dark: Color(white: 0.14))
    static let search = Color.ccAdaptive(light: gray(250), dark: Color(white: 0.21))
    /// 选中行：截图取色 #16AB71（微信绿 #07C160 那一族，略暗）。
    static let selected = Color(red: 22 / 255, green: 171 / 255, blue: 113 / 255)
    static let separator = Color.ccAdaptive(light: gray(226), dark: Color(white: 0.2))
    static let chat = Color.ccAdaptive(light: gray(250), dark: Color(white: 0.09))
    static let theirs = Color.ccAdaptive(light: Color(red: 238 / 255, green: 238 / 255, blue: 240 / 255),
                                         dark: Color(white: 0.19))
    static let composer = Color.ccAdaptive(light: gray(253), dark: Color(white: 0.12))
    static let composerBorder = Color.ccAdaptive(light: gray(219), dark: Color(white: 0.24))
    /// 聊天页标题栏下沿那根线（`ChatTopEdge` 宽屏时用）：微信是 1pt 的 #F2F2F2，几乎看不出来；
    /// 原来用手机那根 #D9D9D9，在近白底上是一道明显的灰线。
    static let headerLine = Color.ccAdaptive(light: gray(242), dark: Color(white: 0.18))
    /// 正文 / 名字 / 标题的字色：微信量出来是中性的 #1A1A1A。原来 #141414 偏黑，
    /// bot 回复用的 `.fg0` 更是带紫调的 #14152B —— 并排看「我们的字更黑」主要是这个。
    /// 2026-12-15 改照飞书：#1A1A1A → #1F2329（官方「一级正文」，截图取色 #202224）。见 `CCChatType`。
    static let primary = Color.ccAdaptive(light: CCChatType.inkLight, dark: Color(white: 0.9))
    /// 次要字（列表时间 / 预览 / 时间行）：#9B9B9D → #8F959E（飞书官方「次要信息」，截图时间取色 #939498）。
    static let secondary = Color.ccAdaptive(light: CCChatType.mutedLight, dark: Color(white: 0.5))
    /// 图标栏 / 标题栏 / 输入框下面那排图标的灰。微信图标栏取色约 #676767（原来 #606060，略黑一档）。
    static let icon = Color.ccAdaptive(light: gray(103), dark: Color(white: 0.72))
    /// 自己的气泡：微信 Mac 版两张截图取色都是 #9DF29F（偏冷的薄荷绿）。
    /// 原来用的 #95EC69 是微信手机版的绿，并排一看偏黄。深色沿用手机那档暗绿。
    static let mine = Color.ccAdaptive(light: Color(red: 157 / 255, green: 242 / 255, blue: 159 / 255),
                                       dark: Color(red: 0.24, green: 0.71, blue: 0.41))
    /// 预览里「等你回话：」「在忙 · 」那段前缀的橙。微信列表里「@某某」那种标记取色约 #E69D50（抗锯齿后），
    /// 跟 WeUI 色板的橙 #FA9D3B 对得上；原来是系统橙 #FF9500，又整行都染，在列表里最跳。
    static let notice = Color(red: 250 / 255, green: 157 / 255, blue: 59 / 255)
    static let sendIdle = Color.ccAdaptive(light: gray(233), dark: Color(white: 0.2))
}

/// 拖动窗口：标题栏藏起来以后（`.windowStyle(.hiddenTitleBar)`），顶上那条空白要自己接住拖动。
/// iPad 没有可拖的窗口（`WindowDragGesture` 也只有 macOS 有），给个透明占位，调用处不用分平台。
struct CCWindowDragArea: View {
    var body: some View {
        #if os(macOS)
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
        #else
            Color.clear
        #endif
    }
}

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

// MARK: - 聊天页标题栏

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

// MARK: - 底部输入区（只有 Mac：iPad 用 `ChatInputView` 的 iOS 那条输入行）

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

/// 把一块剪贴板 / 拖放板交给附件托盘。判断规则是纯函数 `CCAttachRules.pasteAction(types:fileURLCount:text:)`
/// （有测试）；这里只管从 AppKit 读出类型、文件地址、文字和图片字节。
enum CCMacPasteboardIntake {
    static func fileURLs(_ pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    static func action(_ pb: NSPasteboard) -> CCAttachRules.PasteAction {
        let types = (pb.types ?? []).map(\.rawValue)
        return CCAttachRules.pasteAction(types: types, fileURLCount: fileURLs(pb).count,
                                         text: pb.string(forType: .string))
    }

    /// 进了托盘返回 true；剪贴板里是文字（或读不出图）返回 false，调用方照常粘字。
    /// 数量、大小上限和超限提示都在 `CCAttachSender` 里（跟回形针、相册同一条路）。
    static func take(_ pb: NSPasteboard, into sender: CCAttachSender, prefix: String) -> Bool {
        switch action(pb) {
        case .files:
            let urls = fileURLs(pb)
            guard !urls.isEmpty else { return false }
            sender.addFiles(urls)
            return true
        case .image:
            let types = (pb.types ?? []).map(\.rawValue)
            guard let t = CCAttachRules.preferredImageType(types),
                  let data = pb.data(forType: NSPasteboard.PasteboardType(t)) else { return false }
            sender.addImages([data], prefix: prefix)
            return true
        case .text:
            return false
        }
    }
}

/// 多行文本框（AppKit `NSTextView`）。回车 → `onSubmit`；Shift+回车 → 换行；输入法拼字时的回车归输入法。
/// 拼字状态要单独报出来：输入法的 marked text 不触发 `textDidChange`，外面的 `text` 拼字期间一直是空的。
final class CCComposingTextView: NSTextView {
    var onComposingChange: ((Bool) -> Void)?
    /// ⌘V 先问这里：返回 true ＝ 剪贴板里是图片 / 文件、已经进了附件托盘，不再按文字粘。
    var onPaste: ((NSPasteboard) -> Bool)?
    /// 文件 / 图片拖到输入框上松手：进托盘（返回 true ＝ 收下了）。
    var onDrop: ((NSPasteboard) -> Bool)?
    /// 拖着文件 / 图片进出输入框：让聊天区那层「松开添加」亮 / 灭。
    var onDropTargeted: ((Bool) -> Void)?
    /// 这一趟拖放是附件（文件 / 图片），由我们收；false ＝ 拖来一段字，交给 NSTextView 照常插。
    private var attachDrag = false
    /// 刚收下的附件拖放：`concludeDragOperation` 别再让 NSTextView 收尾（它会去插字）。
    private var attachConcluded = false

    // MARK: ⌘V
    //
    // 第一版只重写了 `paste(_:)`，截图后 ⌘V 照样没反应：**Edit ▸ Paste 菜单项先过 NSTextView 的验证**，
    // 纯文本框（`isRichText = false`、`importsGraphics = false`）只认文字类剪贴板，
    // 剪贴板里只有 PNG / TIFF 时菜单项是灰的，⌘V 直接「嘟」一声、`paste(_:)` 根本不被调用。
    // 所以剪贴板里有图片 / 文件地址时要先把菜单点亮（规则 `CCAttachRules.pasteEnabled`）。

    private static func attachablePasteboard() -> Bool {
        let types = (NSPasteboard.general.types ?? []).map(\.rawValue)
        return CCAttachRules.pasteEnabled(types: types, hasFileURL: types.contains(NSPasteboard.PasteboardType.fileURL.rawValue))
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)), isEditable, onPaste != nil, Self.attachablePasteboard() { return true }
        return super.validateMenuItem(menuItem)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable, onPaste != nil, Self.attachablePasteboard() { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        if let onPaste, onPaste(NSPasteboard.general) { return }
        super.paste(sender)
    }

    // ⌥⇧⌘V「粘贴并匹配样式」走的是另一个动作，剪贴板里是图 / 文件时同样进托盘。
    override func pasteAsPlainText(_ sender: Any?) {
        if let onPaste, onPaste(NSPasteboard.general) { return }
        super.pasteAsPlainText(sender)
    }

    // MARK: 拖放
    //
    // NSTextView 自己就是拖放目标：Finder 拖来的文件它会把**路径当文字插进来**，
    // 而且它在最里层，外面 SwiftUI 的 `.onDrop`（聊天区）在输入框上方收不到。
    // 所以输入框自己接：文件 / 图片 → 托盘（高亮交给聊天区那层），一段字 → 照常插字。

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        var types = super.acceptableDragTypes
        let extra = [NSPasteboard.PasteboardType.fileURL] + CCAttachRules.pasteImageTypes.map { NSPasteboard.PasteboardType($0) }
        for t in extra where !types.contains(t) {
            types.append(t)
        }
        return types
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attachDrag = onDrop != nil && CCMacPasteboardIntake.action(sender.draggingPasteboard) != .text
        if attachDrag {
            onDropTargeted?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attachDrag ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if attachDrag {
            attachDrag = false
            onDropTargeted?(false)
            return
        }
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attachDrag ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard attachDrag else { return super.performDragOperation(sender) }
        attachDrag = false
        attachConcluded = true
        onDropTargeted?(false)
        return onDrop?(sender.draggingPasteboard) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if attachConcluded {
            attachConcluded = false
            return
        }
        super.concludeDragOperation(sender)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncTextContainerWidth()
    }

    override func layout() {
        super.layout()
        syncTextContainerWidth()
    }

    func syncTextContainerWidth() {
        guard let tc = textContainer, bounds.width >= 1 else { return }
        let targetW = max(1, bounds.width - textContainerInset.width * 2)
        if abs(tc.containerSize.width - targetW) > 0.5 {
            tc.containerSize = NSSize(width: targetW, height: CGFloat.greatestFiniteMagnitude)
            layoutManager?.ensureLayout(for: tc)
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onComposingChange?(hasMarkedText())
    }

    override func unmarkText() {
        super.unmarkText()
        onComposingChange?(hasMarkedText())
    }
}

enum CCMacComposerKey {
    case moveUp, moveDown, confirm, cancel
}

struct CCMacTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var composing: Bool
    let emojiTarget: CCEmojiTarget
    var fontSize: CGFloat
    var pendingCursor: Binding<Int?> = .constant(nil)
    var onSelectionChange: ((Int) -> Void)? = nil
    var onKeyCommand: ((CCMacComposerKey) -> Bool)? = nil
    /// ⌘V 先给它（附件托盘），返回 false 才照常粘文字。
    var onPaste: ((NSPasteboard) -> Bool)? = nil
    /// 文件 / 图片拖到输入框上松手（附件托盘）。
    var onDrop: ((NSPasteboard) -> Bool)? = nil
    /// 附件拖进 / 拖出输入框（聊天区「松开添加」那层）。
    var onDropTargeted: ((Bool) -> Void)? = nil
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        // 自己搭 scrollView + 子类文本框（`scrollableTextView()` 只给原生 NSTextView，拿不到拼字回调）。
        let tv = CCComposingTextView(frame: .zero)
        emojiTarget.editor = tv
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        do {
            let coordinator = context.coordinator
            tv.onComposingChange = { [weak coordinator] on in
                guard let coordinator, coordinator.parent.composing != on else { return }
                coordinator.parent.composing = on
            }
            tv.onPaste = { [weak coordinator] pb in coordinator?.parent.onPaste?(pb) ?? false }
            tv.onDrop = { [weak coordinator] pb in coordinator?.parent.onDrop?(pb) ?? false }
            tv.onDropTargeted = { [weak coordinator] on in coordinator?.parent.onDropTargeted?(on) }
            tv.delegate = context.coordinator
            tv.drawsBackground = false
            tv.isRichText = false
            tv.importsGraphics = false
            tv.allowsUndo = true
            tv.isAutomaticQuoteSubstitutionEnabled = false
            tv.isAutomaticDashSubstitutionEnabled = false
            tv.font = NSFont.systemFont(ofSize: fontSize)
            tv.textColor = NSColor.labelColor
            tv.textContainerInset = NSSize(width: 0, height: 2)
            tv.string = text
            // 子类加了文件 / 图片拖放类型（`acceptableDragTypes`），按新列表重新登记一次。
            tv.updateDragTypeRegistration()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? CCComposingTextView else { return }
        // 窗口/切房后同步 NSTextView 宽度与 textContainer 宽，防止初始 frame=.zero 导致窄列折行。
        let contentW = scroll.contentSize.width
        if contentW >= 1, abs(tv.frame.width - contentW) > 0.5 {
            tv.frame.size.width = contentW
            tv.syncTextContainerWidth()
        }
        // 外面清空了（发出去了）或切房恢复草稿时写回；输入法拼字中不碰，免得把拼音打断。
        if tv.string != text, !tv.hasMarkedText() {
            tv.string = text
            tv.syncTextContainerWidth()
        }
        if let pos = pendingCursor.wrappedValue, !tv.hasMarkedText() {
            let clamped = max(0, min(pos, tv.string.utf16.count))
            tv.setSelectedRange(NSRange(location: clamped, length: 0))
            let binding = pendingCursor
            DispatchQueue.main.async { binding.wrappedValue = nil }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CCMacTextView

        init(_ parent: CCMacTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            if !tv.hasMarkedText() {
                parent.onSelectionChange?(tv.selectedRange().location)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView,
                  !tv.hasMarkedText(),
                  let cb = parent.onSelectionChange else { return }
            let loc = tv.selectedRange().location
            DispatchQueue.main.async { cb(loc) }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                return parent.onKeyCommand?(.moveUp) ?? false
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                return parent.onKeyCommand?(.moveDown) ?? false
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                return parent.onKeyCommand?(.cancel) ?? false
            }
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            if parent.onKeyCommand?(.confirm) == true { return true }
            parent.onSubmit()
            return true
        }
    }
}

#endif

#endif
