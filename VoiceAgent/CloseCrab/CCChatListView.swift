import LiveKit
import LiveKitComponents
import SwiftUI

// iOS：首页会话列表（两级导航）。macOS：「微信 Mac 版」的左栏（`CCRootView.macChatLayout`），
// 右边是选中 bot 的聊天页。两端共用这一份；Mac 不一样的地方各自就地 `#if os(macOS)`，iOS 分支原样不动。
// visionOS 不用（仍走 `tileLayout`）。
#if os(iOS) || os(macOS)

/// 手机首页：**会话列表**，一个 bot 一行，点进去是这个 bot 的全屏聊天。
///
/// Chris 2026-12-07 23:17 指着微信：「又简单、又省地方、又占满屏 …… 上面那三个 bot
/// 放到第一屏，点击某一个就进入这个 bot。」示意图确认后先做第一步（列表 ＋ 全屏聊天）。
///
/// 一行的内容跟示意图一致：头像、名字、最后一句、时间；在忙 / 等你回话那行改成橙色；
/// 在说话的头像外圈发亮。Chris 12-09 09:17：右下角在线点去掉，掉线 / 没连上改成头像整块变灰。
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
    /// Mac 左栏：右边正打开着的那个 bot，这一行画成选中色（微信 Mac 版那样）。手机不传（nil ＝ 不画选中）。
    var selected: String? = nil

    @Environment(\.ccRendering) private var rendering
    /// 正在换头像的那个房间（长按 →「换头像」）。
    @State private var iconEditing: CCRoomRef?
    @State private var voiceEditing: CCRoomRef?
    /// 手指按着的那一行 / 刚点中的那一行：画成灰底，让人看到「点中了」再进去（照微信、飞书）。
    /// Chris 2026-12-17 21:49：加了左滑手势后按下没有灰底，「像是硬的、点不动」。
    @State private var pressedRow: String?
    @State private var tappedRow: String?
    @State private var query = ""
    @FocusState private var searching: Bool

    /// 行是白的（`CCChatLook.row`），整页和顶部导航是同一个灰（`CCChatLook.page`），
    /// 最后一行下面露出灰底 —— 照微信。
    /// Chris 12-09 09:29 纠正：「为了三个 bot 下面不露出不一样的地方，其实就是要露出不一样的地方，
    /// 不能把背景跟 bot 弄成一个颜色」。09:17 那版把空白处也刷白是错的。

    /// 照微信：最后有消息的排最上面（Chris 12-09 09:44）。时间跟行上右上角显示的是同一个
    /// （`CCChatListRow.lastMessageDate`：会话里最后一条 / 本地记录最后一条非总结行 / 最后一段语音，取最新）。
    /// 一条消息都没有的排最后、保持原顺序。同一时间按原顺序 —— 稳定，不来回跳
    /// （不靠 `sorted` 自身稳不稳，显式拿原下标兜底）。
    private var shown: [CCRoomSlot] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let base = q.isEmpty ? rooms.slots : rooms.slots.filter { $0.name.lowercased().contains(q) }
        return Self.byLastMessage(base)
    }

    /// 列表的排序规则单独拿出来，聊天页头顶那排头像也用它 —— 两处顺序一致（Chris 2026-12-10）。
    static func byLastMessage(_ base: [CCRoomSlot]) -> [CCRoomSlot] {
        base.enumerated()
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
        TimelineView(.periodic(from: .now, by: rendering ? 1 : 3600)) { _ in
            List {
                // 搜索框：灰底上一条白色圆角条，跟微信首页同一个位置、同一个样子。按名字筛 bot。
                // Chris 12-09 09:17：没在搜的时候放大镜和「搜索」两个字**一起**居中，点进去 / 有字了再靠左。
                // 做法：底下一直是一个占满整条的输入框（接点击），居中态时把左边的放大镜和占位字藏起来，
                // 上面盖一组不接点击的「🔍 搜索」居中摆着。
                let leading = searching || !query.isEmpty
                ZStack {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15))
                            .foregroundStyle(CCChatLook.secondaryText)
                            .opacity(leading ? 1 : 0)
                        // ⚠️ 标签必须是空的：prompt 为 nil 时 iOS 会拿标签当占位字，左边就多出一个「搜索」，
                        // 和中间盖着的那组撞成两个（12-09 09:51 tommy 截图）。
                        TextField(text: $query, prompt: leading ? Text(verbatim: "搜索") : nil) {
                            EmptyView()
                        }
                        #if os(macOS)
                        .textFieldStyle(.plain)
                        #endif
                        .font(.system(size: Self.searchFont))
                        .submitLabel(.search)
                        .focused($searching)
                    }
                    if !leading {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 15))
                            Text(verbatim: "搜索")
                                .font(.system(size: Self.searchFont))
                        }
                        .foregroundStyle(CCChatLook.secondaryText)
                        .allowsHitTesting(false)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: leading)
                .padding(.horizontal, 10)
                .frame(height: Self.searchHeight)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CCChatLook.row))
                #if os(macOS)
                // 微信 Mac 版：搜索框右边紧挨一颗「＋」（手机上它在导航栏右上角，Mac 左栏没有导航栏）。
                .modifier(CCTrailingAccessory(spacing: 8) { plusMenu })
                #endif
                .listRowBackground(CCChatLook.page)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 10, trailing: 8))

                let lastName = shown.last?.name
                ForEach(shown) { slot in
                    Button {
                        // 刚横着滑过（切静音）的那一下松手，Button 也会认成单击 —— 吞掉，不进房间
                        // （Chris 2026-12-17 21:44：「想要静音却点到播放的里边去了」）。
                        #if os(iOS)
                        if CCSwipeToggle.swipedRecently { return }
                        // 灰底先画出来一帧再进：完全不等时灰底来不及上屏，看着不对（Chris 22:01）。
                        // 0.01 秒 ≈ 120 Hz 屏上一帧多一点；再短（如 0.005）不到一帧，跟不等一样。
                        tappedRow = slot.name
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { onOpen(slot.name) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                            if tappedRow == slot.name { tappedRow = nil }
                        }
                        #else
                        onOpen(slot.name)
                        #endif
                    } label: {
                        CCChatListRow(slot: slot, presence: rooms.presence(for: slot))
                    }
                    .buttonStyle(CCRowPressStyle(name: slot.name, pressed: $pressedRow))
                    // 只有左滑，左滑一下就切换静音（Chris 2026-12-17 21:03：左右分两个方向记不住；
                    // 系统的「滑到底才执行」要拖大半行，太远）。拖过一小段就生效、震一下、喇叭爆一下，
                    // 松手弹回。换头像只留在长按菜单里。
                    #if os(iOS)
                    .modifier(CCSwipeToggle(muted: slot.isMuted) {
                        CCHaptics.toggleMute()
                        rooms.toggleMute(slot.name)
                    })
                    #else
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            rooms.toggleMute(slot.name)
                        } label: {
                            Label(slot.isMuted ? "取消静音" : "静音",
                                  systemImage: slot.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        }
                        .tint(slot.isMuted ? CCChatLook.brand : .orange)
                    }
                    #endif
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
                    // 最后一行底下也要线（Chris 12-09 09:29：白行和灰底之间要有那条线）。
                    // plain 列表最后一行的系统分隔线不一定画，所以最后一行自己在行背景底边画一条通栏细线。
                    .listRowBackground((slot.name == selected || slot.name == pressedRow || slot.name == tappedRow
                                        ? CCChatLook.selectedRow : CCChatLook.row)
                        .overlay(alignment: .bottom) {
                        if slot.name == lastName {
                            Rectangle().fill(CCChatLook.separator).frame(height: 0.5)
                        }
                    })
                    .listRowSeparatorTint(CCChatLook.separator)
                    .listRowSeparator(slot.name == lastName ? .hidden : .visible, edges: .bottom)
                    // 右边距不放在行插入里，放进行内容（`CCChatListRow` 自己 padding）——
                    // 分隔线的右端跟着行内容右缘走，插入留 16 的话线就在屏幕右边提前断了（Chris 12-09 09:17）。
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 0))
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
        .sheet(item: $voiceEditing) { ref in
            CCVoicePickerSheet(room: ref.id)
                .presentationDetents([.medium, .large])
        }
        // 整页灰底，跟顶部导航同色；行自己是白的。
        .background(CCChatLook.page)
        #if os(iOS)
        .navigationTitle(Text(verbatim: "CloseCrab"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(CCChatLook.page, for: .navigationBar)
        .toolbar {
            // 标题自己画：系统 inline 标题是 semibold，微信首页那个是中等字重 17pt（Chris 12-09 09:17：不要粗体）。
            // `navigationTitle` 仍然留着 —— 返回按钮和读屏用它。
            ToolbarItem(placement: .principal) {
                Text(verbatim: "CloseCrab")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(CCChatLook.primaryText)
            }
            .sharedBackgroundVisibility(.hidden)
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
        #endif
    }

    #if os(iOS)
        private static let searchFont: CGFloat = 16
        private static let searchHeight: CGFloat = 36
    #else
        private static let searchFont: CGFloat = 13
        private static let searchHeight: CGFloat = 28
    #endif

    #if os(macOS)
        /// Mac 左栏搜索框右边那颗「＋」：管理房间 / 设置，外加连接 / 挂断全部
        /// （手机上「挂断 / 连接」在底部标签栏第四格，Mac 没有标签栏，放这儿）。
        private var plusMenu: some View {
            Menu {
                Button { onRooms() } label: { Label("管理房间", systemImage: "person.2") }
                Button { onSettings() } label: { Label("设置", systemImage: "gearshape") }
                if let active = rooms.active {
                    let _ = active.feed.revision
                    let hasDemo = active.uiStore.hasDemoCards(in: active.feed)
                    Button {
                        if hasDemo {
                            active.uiStore.clearDemoCards(from: active.feed)
                        } else {
                            active.uiStore.loadDemoCards(into: active.feed)
                        }
                    } label: {
                        Label(hasDemo ? "隐藏 A2UI 示例卡" : "显示 A2UI 示例卡",
                              systemImage: hasDemo ? "rectangle.on.rectangle.slash" : "rectangle.on.rectangle")
                    }
                }
                Divider()
                if rooms.wantConnected {
                    Button(role: .destructive) { Task { await rooms.endAll() } } label: {
                        Label("挂断全部", systemImage: "phone.down")
                    }
                } else {
                    Button { Task { await rooms.startAll() } } label: {
                        Label("连接", systemImage: "phone")
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(CCChatLook.primaryText)
                    .frame(width: Self.searchHeight, height: Self.searchHeight)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CCChatLook.row))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text(verbatim: "管理房间 / 设置 / 连接"))
        }
    #endif
}

#if os(macOS)
    /// 在一个视图右边并排挂一个小件（Mac 左栏：搜索框 ＋「＋」）。写成修饰符是为了能挂进
    /// 搜索框那条修饰符链的 `#if` 里，不用把 iOS 那段改写成 HStack。
    private struct CCTrailingAccessory<Accessory: View>: ViewModifier {
        let spacing: CGFloat
        @ViewBuilder let accessory: () -> Accessory
        func body(content: Content) -> some View {
            HStack(spacing: spacing) {
                content
                accessory()
            }
        }
    }
#endif

/// 会话行的按钮样式：外观同 `.plain`，只把「按下了没有」报给列表，列表据此把整行底色刷灰。
/// 不在 label 里自己垫背景：label 盖不住行的左右留白，刷 `listRowBackground` 才是整行。
struct CCRowPressStyle: ButtonStyle {
    let name: String
    @Binding var pressed: String?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { _, down in
                if down { pressed = name } else if pressed == name { pressed = nil }
            }
    }
}

#if os(iOS)
/// 会话行左滑一下切换静音：横着往左拖过 `trigger` 就执行一次（每次拖动只执行一次），
/// 行跟手最多挪 `maxShift`，右边露出的喇叭在触发那一下放大再回弹（「按钮爆开」）；松手弹回原位。
/// 只认明显横向的拖动（横向位移 > 竖向 1.5 倍），竖着滚列表不受影响；起拖门槛 20 pt，单击照常打开。
/// 露出的图标画**切换之后**的样子：没静音时露橙色斜杠喇叭（拖过去就静音），静音中露绿色喇叭。
struct CCSwipeToggle: ViewModifier {
    let muted: Bool
    let action: () -> Void

    static let trigger: CGFloat = 56

    /// 最近一次横向拖动的时刻。行上的 Button 松手时会照样认单击，靠它判断「这一下是滑，不是点」。
    @MainActor static var lastSwipeAt = Date.distantPast
    /// 正在横着拖的行数（> 0 ＝ 手指还在滑）。
    @MainActor static var swiping = 0
    /// 松手那一下 Button 的单击和手势归零谁先到不一定，两头都挡：还在滑，或刚滑完 0.6 秒内。
    @MainActor static var swipedRecently: Bool { swiping > 0 || Date.now.timeIntervalSince(lastSwipeAt) < 0.6 }
    static let maxShift: CGFloat = 76

    /// 用 @GestureState：列表抢走手势（转去竖向滚动）时 onEnded 不会被调，GestureState 会自己归零弹回。
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.3, dampingFraction: 0.8)))
    private var drag = Drag()
    @State private var fired = false
    @State private var pop = false

    struct Drag: Equatable {
        var dx: CGFloat = 0
        var horizontal: Bool?
        var active = false
    }

    func body(content: Content) -> some View {
        content
            .offset(x: drag.dx)
            .background(alignment: .trailing) {
                // 触发那一刻 muted 已经翻了：fired 期间画的就是新状态本身（弹回途中不闪成下一次的动作）。
                let showMuteIcon = fired ? muted : !muted
                Image(systemName: showMuteIcon ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(showMuteIcon ? Color.orange : CCChatLook.brand))
                    .scaleEffect(pop ? 1.35 : min(1, max(0.4, -drag.dx / Self.trigger)))
                    .opacity(drag.dx < -4 ? 1 : 0)
                    .padding(.trailing, 18)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .updating($drag) { v, st, _ in
                        let w = v.translation.width, h = v.translation.height
                        st.active = true
                        if st.horizontal == nil { st.horizontal = abs(w) > abs(h) * 1.5 && w < 0 }
                        guard st.horizontal == true else { return }
                        st.dx = max(-Self.maxShift, min(0, w))
                    }
            )
            .onChange(of: drag.dx) { _, dx in
                guard drag.active, !fired, dx <= -Self.trigger else { return }
                fired = true
                action()
                withAnimation(.spring(response: 0.18, dampingFraction: 0.45)) { pop = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { pop = false }
                }
            }
            .onChange(of: drag.horizontal) { old, new in
                if new == true { Self.swiping += 1 }
                if old == true, new != true {
                    Self.swiping = max(0, Self.swiping - 1)
                    Self.lastSwipeAt = .now
                }
            }
            .onChange(of: drag.active) { _, active in
                // 手势结束（松手或被列表抢走）：等弹回动画走完再清，下一次拖又能触发。
                guard !active, fired else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { fired = false }
            }
    }
}
#endif

struct CCChatListRow: View {
    let slot: CCRoomSlot
    let presence: CCPresenceDot

    /// 头像边长。手机照微信 iOS 48；Mac 40。
    #if os(macOS)
        static let side: CGFloat = 40
    #else
        static let side: CGFloat = 48
    #endif
    /// 三行字号：基准值见 `CCChatType`（飞书移动端 17 / 14 / 12，跟原来微信那套一样）；
    /// iOS 跟系统「字体大小」走（动态字体），Mac 恒等于基准值。
    @ScaledMetric(relativeTo: .body) private var nameFont = CCChatType.listName
    @ScaledMetric(relativeTo: .subheadline) private var previewFont = CCChatType.listPreview
    @ScaledMetric(relativeTo: .caption) private var timeFont = CCChatType.listTime

    var body: some View {
        HStack(spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: CCBotName.display(slot.name))
                        .font(.system(size: nameFont))
                        .foregroundStyle(CCChatLook.primaryText)
                        .lineLimit(1)
                    Spacer()
                    if let d = preview.date {
                        Text(verbatim: CCChatTime.label(d))
                            .font(.system(size: timeFont))
                            .foregroundStyle(CCChatLook.secondaryText)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                HStack(spacing: 6) {
                    Text(verbatim: preview.text)
                        .font(.system(size: previewFont))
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
        // 右边距在这里给，不在行插入里给 —— 分隔线才能一直通到屏幕右边（见列表那边的注释）。
        .padding(.trailing, 16)
        .contentShape(Rectangle())
        // 分隔线从文字那里开始（头像 48 ＋ 间距 12），不从头像底下穿过；右端到行的最右边（微信那样）。
        .alignmentGuide(.listRowSeparatorLeading) { _ in Self.side + 12 }
        .alignmentGuide(.listRowSeparatorTrailing) { d in d.width }
        .accessibilityElement(children: .combine)
    }

    /// 48pt 圆角方块头像（Chris 12-09 09:17 照微信）。在线什么都不标；掉线 / 没连上整块变灰。
    /// 静音不再把头像调淡 —— 淡了跟「掉线变灰」分不清，静音看右边那个铃铛斜杠就够（微信免打扰也是这样）。
    /// 没有未读的概念，所以右上角也不放小红点。
    /// Chris 12-09 09:43：说话时头像位置换成金属柱子（`CCSpeakingAvatar`），绿框跟它同一个判断（`speakingShown`）。
    private var avatar: some View {
        CCSpeakingAvatar(slot: slot, side: Self.side, offline: presence.ccLooksOffline(botPresent: slot.botPresent))
            .overlay(
                RoundedRectangle(cornerRadius: CCSquareAvatar.cornerRadius(for: Self.side), style: .continuous)
                    .strokeBorder(slot.speakingShown ? Color.ccSpeaking : .clear, lineWidth: 2)
            )
            .shadow(color: slot.speakingShown ? .ccSpeaking.opacity(0.6) : .clear, radius: 8)
            .accessibilityLabel(Text(verbatim: presence.spoken))
    }

    /// 这一行第二行写什么。优先级：等你回话 > 在忙 > 最后一句（回复或你的语音）> 没连上。
    private var preview: (text: String, date: Date?, busy: Bool) {
        let best = Self.lastMessage(slot)
        // 等你回话 / 在忙 排最前，但时间照样显示最后一条消息的（右上角不空着）。
        if let s = slot.botStatus.snap {
            if !s.wait.isEmpty { return ("等你回话：\(s.wait)", best?.1, true) }
            if s.on { return ("在忙 · \(s.act.isEmpty ? "处理中" : s.act)", best?.1, true) }
        }
        if let best { return (best.0, best.1, false) }
        return (slot.isConnected ? "" : "没连上", nil, false)
    }
}

extension CCChatListRow {
    /// 这个房间最后一条消息：文字和时间。会话里最后一条、本地记录最后一条（跳过总结行）、
    /// 最后一段语音，三者取最新。行上的预览和列表排序（`CCChatListView.shown`）都用它，口径一致。
    static func lastMessage(_ slot: CCRoomSlot) -> (String, Date)? {
        // 新聊天页：仓库最后一行就是最新的（读 revision 挂依赖，来新消息时预览跟着变）
        if CCChatPipeline.enabled {
            _ = slot.feed.revision
            let store = slot.feed.store
            if let id = store.ids.last, let it = store.item(id) {
                var t = it.text
                if it.voiceRef != nil { t = "[语音] " + CCHistoryAudioRules.transcript(t) }
                return (CCChatText.attachments(t), Date(timeIntervalSince1970: it.ts))
            }
        }
        var best: (String, Date)?
        if let m = slot.session.messages.last {
            switch m.content {
            case let .agentTranscript(t), let .userTranscript(t), let .userInput(t):
                best = (t.trimmingCharacters(in: .whitespacesAndNewlines), m.timestamp)
            }
        }
        // 刚重启时会话里还是空的：用本地存下的最后一条（`CCChatHistory`）。
        // 跳过每轮结束写的「用时 X 秒 · N 步」总结行（`isTally`），时间也按真正那条取。
        if let l = CCChatHistory.shared.lines(room: slot.name).last(where: { !$0.isTally }),
           l.date > (best?.1 ?? .distantPast) {
            best = (l.text, l.date)
        }
        if let c = slot.voiceNote.clips.clips.last, c.date > (best?.1 ?? .distantPast) {
            let t = c.transcript?.text ?? ""
            best = (t.isEmpty ? "[语音]" : "[语音] \(t)", c.date)
        }
        // 飞书转来的带图消息：预览里也只写「[图片]」，不露服务端拼的文件名和路径（`CCChatText.attachments`）。
        return best.map { (CCChatText.attachments($0.0), $0.1) }
    }

    static func lastMessageDate(_ slot: CCRoomSlot) -> Date? { lastMessage(slot)?.1 }
}

extension CCPresenceDot {
    /// 头像要不要整块变灰：没连上 / 正在连 / 断了在重试，或者连着但 bot 不在房间（对用户来说就是它掉线了）。
    /// 连着、bot 也在、只是本机网差（`degraded` 但 bot 在）不算 —— 那是能聊的。
    /// Chris 12-09 09:17：在线什么都不标，掉线 / 没连上头像变灰。
    func ccLooksOffline(botPresent: Bool) -> Bool {
        switch self {
        case .online: false
        case .degraded: !botPresent
        case .off, .retrying, .connecting: true
        }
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

    /// 最多放 4 个（Chris 2026-12-08）。**当前这个排第一**，其余跟外面会话列表同一个顺序
    /// （最后有消息的在前，`CCChatListView.byLastMessage`）补满 —— Chris 2026-12-10：
    /// 「外面那个列表的顺序就是里边头顶的顺序，你进了谁，他自己肯定排在最前面」。
    private var shown: [CCRoomSlot] {
        let others = CCChatListView.byLastMessage(rooms.slots.filter { $0.name != active.name })
        return [active] + others.prefix(3)
    }

    var body: some View {
        #if os(macOS)
            // Mac 标题栏只有一行高：头像和状态并排，不上下叠。名字窗口标题里已经有了，状态这里不再重复。
            HStack(alignment: .center, spacing: 10) {
                tiles
                statusText(withName: false)
            }
        #else
            // 手机上不再要那行状态小字（Chris 2026-12-10）：在忙 / 等你回话已经有聊天里的工作卡片和快捷回复，
            // 腾出来的高度给头像，方块放大。
            tiles
        #endif
    }

    private var tiles: some View {
        HStack(alignment: .center, spacing: 8) {
            ForEach(shown) { slot in
                CCMiniTile(slot: slot, isActive: slot.name == active.name,
                           presence: rooms.presence(for: slot))
                    #if os(macOS)
                    // ⚠️ Mac 上不挂双击静音：挂了双击，单击就得等双击判定窗口（约半秒）才认 ——
                    // Chris 2026-09-21 在 Mac 侧栏上明确否过这个（「单击切换增加了 1 秒的延迟，感觉卡顿」，
                    // 见 `CCRoomListRow`）。静音走右键菜单。
                    .onTapGesture {
                        if slot.name != active.name { onSwitch(slot.name) }
                    }
                    .contextMenu {
                        Button(slot.isMuted ? "取消静音" : "静音") { rooms.toggleMute(slot.name) }
                    }
                    .help(Text(verbatim: "\(CCBotName.display(slot.name))（右键静音）"))
                    #else
                    // 双击写在单击前面：SwiftUI 会等双击判定失败再认单击。
                    .onTapGesture(count: 2) {
                        CCHaptics.toggleMute()
                        rooms.toggleMute(slot.name)
                    }
                    .onTapGesture {
                        if slot.name != active.name { onSwitch(slot.name) }
                    }
                    #endif
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "\(CCBotName.display(slot.name))\(slot.isMuted ? "，已静音" : "")"))
                    .accessibilityAction(named: Text(verbatim: slot.isMuted ? "取消静音" : "静音")) {
                        rooms.toggleMute(slot.name)
                    }
            }
        }
    }

    /// 在等你回话时只写「等你回话」—— 问的是什么，下面快捷回复和最后一条回复里都有。
    private func statusText(withName: Bool) -> some View {
        let s = active.botStatus.snap
        let busy = s.map { $0.on || !$0.wait.isEmpty } ?? false
        let state = s.map { $0.wait.isEmpty ? $0.headline : "等你回话" } ?? (active.isConnected ? "空闲" : "没连上")
        return Text(verbatim: withName ? "\(CCBotName.display(active.name)) · " + state : state)
            #if os(macOS)
            .font(.system(size: 11))
            #else
            .font(.system(size: 10.5))
            #endif
            .foregroundStyle(busy ? Color.orange : Color.fg3)
            .lineLimit(1)
    }
}

/// 方块头像 ⇄ 说话时的**金属柱子**（Chris 12-09 09:43：「找回原来那个金属光泽的竖条条」）。
///
/// 柱子不是新做的，就是原来方块行（`CCRoomTileRow.face`）说话时盖住头像的那个 `CCVoiceBars`
/// （09-15 `28bd5f5` 自己接音频表头、`bea382f` 两条 bot 音轨都喂；10-05 `d7fb619` 换成跟活脸同款的
/// 金属材质 `CCMetal` / `ccMetalGlow`）。微信化改版换成 `CCSquareAvatar` 时只留了绿框，柱子丢了。
///
/// - 说话（`speakingShown`，带 1 秒保持，句间停顿不闪回头像）→ 头像底色上一排柱子，身份色金属；
///   本地在放这个房间的回复时柱子吃本地电平（`localRoom`）。
/// - 不说话 → 原来的头像。
/// - 尺寸照方块行那版的比例缩（54pt 方块配 4/3/24），柱子只在说话时存在，不说话不挂表头。
struct CCSpeakingAvatar: View {
    let slot: CCRoomSlot
    let side: CGFloat
    var offline: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CCSquareAvatar.cornerRadius(for: side), style: .continuous)
        ZStack {
            if slot.speakingShown, !offline {
                shape
                    .fill(CCAvatarTint.color(for: slot.name))
                    .frame(width: side, height: side)
                CCVoiceBars(tracks: slot.botAudioTracks,
                            isSpeaking: slot.speakingShown,
                            tint: CCIdentityColor.color(for: slot.name),
                            localRoom: slot.name,
                            barWidth: side / 12,
                            spacing: side / 16,
                            maxHeight: side * 0.5,
                            glow: 0.22)
                    .transition(.opacity)
            } else {
                CCSquareAvatar(room: slot.name, side: side, offline: offline)
                    .transition(.opacity)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .ccAnimation(.easeOut(duration: 0.15), value: slot.speakingShown)
    }
}

/// 导航栏里的小头像：在说话外圈绿光，当前这个品牌色框，静音的变淡 ＋ 喇叭斜杠。
/// Chris 12-09 09:17：跟列表一样改成带浅色底的圆角方块（圆角＝边长 1/8），去掉右下角在线点，掉线整块变灰。
private struct CCMiniTile: View {
    let slot: CCRoomSlot
    let isActive: Bool
    let presence: CCPresenceDot

    /// 当前这个大、其余小一号且变淡 —— 一眼看出谁是主（Chris 2026-12-08：两个图标分不清主次）。
    #if os(macOS)
        // Mac 标题栏矮（约 52pt），小一号才放得下、不被裁。
        private var side: CGFloat { isActive ? 28 : 22 }
    #else
        // 状态小字去掉后整格高度都给头像（Chris 2026-12-10）：34 / 26 → 40 / 32，外框加 4 正好 44pt 导航栏高。
        private var side: CGFloat { isActive ? 40 : 32 }
    #endif

    var body: some View {
        let radius = CCSquareAvatar.cornerRadius(for: side)
        ZStack {
            CCSpeakingAvatar(slot: slot, side: side,
                             offline: presence.ccLooksOffline(botPresent: slot.botPresent))
                .opacity(slot.isMuted ? 0.45 : (isActive ? 1 : 0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(slot.speakingShown ? Color.ccSpeaking
                                      : (isActive ? CCChatLook.brand : .clear),
                                      lineWidth: 2)
                )
                .shadow(color: slot.speakingShown ? .ccSpeaking.opacity(0.7) : .clear, radius: 6)

            if slot.isMuted {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(2.5)
                    .background(Circle().fill(.fgSerious))
                    .offset(x: -side / 2 + 3, y: -side / 2 + 3)
            }
        }
        .frame(width: side + 4, height: side + 4)
        .contentShape(Rectangle())
        .scaleEffect(slot.speakingShown ? 1.06 : 1)
        .ccAnimation(CC.Motion.snap, value: slot.speakingShown)
    }
}

/// 聊天页右上角「⋯」：就地弹出的持久 popover（点里面任何选项都当场刷新、不收起；只有点外部才收起）。
///
/// iPhone 上加 `.presentationCompactAdaptation(.popover)` 防止退化成整屏 sheet，Mac 与 iPhone 行为一致。
struct CCChatMenu: View {
    let rooms: CCRooms
    let slot: CCRoomSlot
    @ObservedObject var localMedia: LocalMedia
    /// 放在宽屏标题栏（`CCMacChatHeader`，Mac ＋ iPad）里：label 撑成标题栏图标的点击区（`CCHitRules.Header`）。
    /// 手机导航栏那颗交给系统的工具栏按钮管点击区，不撑。
    var inHeader = false
    @State private var showPopover = false
    @State private var lectureSaving = false
    @State private var lectureNotice: String?
    #if os(macOS)
        /// Mac 没有标题栏工具按钮了，诊断窗口（⌘⌥D）的鼠标入口放这个弹出层里。
        @Environment(\.openWindow) private var openDiagWindow
    #endif

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            // 原来 label 就是这一个没给 frame 的符号：ellipsis 的外框只包住三个点（扁扁一长条），
            // 标题栏又是 `.buttonStyle(.plain)` ＋ `.fixedSize()` ⇒ 必须点中点点本身（Chris 12-15 12:48）。
            if inHeader {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.fg0)
                    .ccHitArea(CCHitRules.Header.layout, hover: true)
            } else {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.fg0)
            }
        }
        #if os(macOS)
        .help(Text(verbatim: "更多"))
        #endif
        .accessibilityLabel(Text(verbatim: "更多"))
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            popoverContent
                .presentationCompactAdaptation(.popover)
                .presentationBackground(CCVoiceModePalette.popoverSurface)
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if CCFeatures.voiceCall {
                Button {
                    Task { await localMedia.toggleMicrophone() }
                } label: {
                    Label(localMedia.isMicrophoneEnabled ? "挂断语音通话" : "语音通话",
                          systemImage: localMedia.isMicrophoneEnabled ? "phone.down" : "phone")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                Divider()
            }

            // 静音走顶部头像双击（iOS）/ 右键（Mac）、挂断全部走主界面右下角，
            // 这里只留三档模式选择器、头部控制四手势勾选和一行说明；每点一下就地刷新、不收起。
            CCVoiceModeControl()

            if slot.serverSupportsLectureMode {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: Binding(
                        get: { slot.lectureMediaEnabled },
                        set: { next in
                            guard !lectureSaving else { return }
                            lectureSaving = true
                            lectureNotice = nil
                            Task { @MainActor in
                                let err = await CCBotProfileSync.shared.setLectureMedia(next, for: slot.name)
                                lectureSaving = false
                                let msg = err ?? (next ? "已切换多媒体讲课模式，下一轮生效" : "已切换普通讲课模式，下一轮生效")
                                lectureNotice = msg
                                slot.showLectureToast(msg)
                            }
                        }
                    )) {
                        Text(verbatim: "多媒体讲课模式")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(lectureSaving)
                    Text(verbatim: lectureNotice ?? "开启：按节弹图/动画 + 动态画板；关闭：纯语音，下一轮生效")
                        .font(.system(size: 11))
                        .foregroundStyle(lectureNotice != nil ? Color.accentColor : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            #if os(macOS)
            Divider()
            Button {
                showPopover = false
                openDiagWindow(id: CCWindowID.diagnostics)
            } label: {
                Label("诊断", systemImage: "waveform.badge.magnifyingglass")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            #endif
        }
        .padding(14)
        #if os(macOS)
        .frame(width: 260)
        #else
        .frame(width: 316)
        #endif
        .fixedSize(horizontal: false, vertical: true)
    }
}

#endif
