#if os(macOS)
    import AppKit
#endif
import LiveKit
import SwiftUI

extension CCShell {
    /// 宽屏：左边房间侧栏，右边这个房间的全部。原来 Mac 和 iPad 共用；
    /// Mac 2026-12-09、iPad 2026-12-11 起都改走 `macChatLayout`，这里眼下没人走，留着备查。
    ///
    /// ## 横竖屏不用我们管
    ///
    /// Chris 要的「iPad 能横过来」这件事，`NavigationSplitView` 自己就做了：
    /// 横屏时两栏并排，竖屏时侧栏收起、留一颗系统给的开关把它拉出来。
    /// **我们不去读设备方向** —— 读方向就得自己处理分屏、外接屏、
    /// 台前调度这些情况，而系统那套本来就把它们全考虑过了。
    ///
    /// ⇒ 一般化：**「横屏还是竖屏」几乎从来不是真正的问题，
    /// 「现在有多宽」才是。** 前者是设备的属性，后者才是布局要的信息。
    ///
    /// ## 换掉 `touchLayout()` 之前逐条点过它的职责
    ///
    /// （侧栏文件里那条教训的直接应用：拿 B 换 A 要列清单，不能只看主用途。）
    ///
    /// | `touchLayout()` 提供的 | 宽屏这边谁接 |
    /// |---|---|
    /// | 方块行切房间 | 侧栏单击 ✅ |
    /// | 方块行看谁在说话 | 侧栏行的状态文字，**信息更多** ✅ |
    /// | 汉堡 → 管理房间抽屉 | 侧栏底部「管理房间…」✅ |
    /// | 抽屉里的齿轮 → 设置 | 同上，路径没变 ✅ |
    /// | 底部说话条 ＋ 控制栏 | 原样保留 ✅ |
    /// | **横滑切房间** | **没了** ⚠️ —— Mac 本来就没有；iPad 上用侧栏 |
    /// | 颈部装饰 | 不需要（它是缝合方块行和窗口的，两者都没了）|
    @ViewBuilder
    func wideLayout() -> some View {
        NavigationSplitView {
            CCRoomList(rooms: rooms, roomsPresented: $roomsPresented)
        } detail: {
            pager()
                // 说话条 ＋ 控制栏仍然在底部。
                //
                // **没有跟着挪进工具栏**：说话条是这个 app 里按得最频繁的
                // 东西，而且全局热键（右 Option）读的就是它那套状态 ——
                // 把它挪到窗口顶上，手和眼睛都要多跑一趟。
                // 静音 / 字幕 / 挂断那几个是候选，等侧栏落地之后再说。
                .safeAreaInset(edge: .bottom) {
                    if !keyboardFocus { bottomBar() }
                }
                #if os(iOS)
                // ⭐ **iPad 上必须给个标题。**
                //
                //    `NavigationSplitView` 在 iPad 竖屏时把侧栏收起来，
                //    那颗「拉出侧栏」的开关是系统放进**导航栏**的 ——
                //    没有导航栏就没有那颗开关，侧栏收起来就再也拉不出来了。
                //
                //    而导航栏一旦存在就必须有内容，否则是一条顶在屏幕上的空白带。
                //    放房间名正好：它是这块屏此刻在讲谁，跟 Mac 的窗口标题同义。
                //
                //    ⚠️ 这不是「顺手加个标题」，是**那颗开关的载体**。
                //    删它之前先确认侧栏还有别的出路。
                .navigationTitle(CCBotName.display(active.name))   // 只改显示（Chris 12-09 09:17）
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if os(macOS)
                // ⭐ **齿轮在右上角工具栏 —— 这是 Mac 的位置。**
                //
                //    Chris 2026-09-21 指着飞书 Mac 版：setting 按钮的摆放
                //    也要学。看那张图，右上角一排图标按钮，齿轮在最右 ——
                //    几乎每个 Mac 应用都是这个位置，它已经是肌肉记忆。
                //
                //    这三颗跟菜单里那三条是**同一批动作**，不是新功能。
                //    菜单负责「不用鼠标怎么做 ＋ 让人知道有」，
                //    工具栏负责「手在鼠标上时一下点到」。两者都要有。
                //
                //    ⚠️ **iPad 上没有这三颗，是刻意的**：`openWindow` /
                //    `openSettings` 都是 macOS 的场景 API，iPad 没有对应物；
                //    而这三件事在 iPad 上**已经有路** —— 侧栏底部「管理房间…」
                //    弹出的抽屉里就有齿轮。再加一排是同一件事说两遍。
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        macToolbarButtons()
                    }
                }
                #endif
        }
        #if os(iOS)
        // 侧栏拉出来时**挤占**内容宽度，不是盖在上面。
        //
        // iPad mini 竖屏逻辑宽约 744pt，减去 220pt 侧栏还剩 520 出头 ——
        // 正好在 `CC.Size.contentMax`（560）附近，内容不会被压变形。
        // 用 `.prominentDetail` 的话侧栏是浮层，看着更像手机上的抽屉，
        // 而 Chris 要的是「像 macOS 那个格式」。
        .navigationSplitViewStyle(.balanced)
        #endif
    }

    #if os(macOS)
        /// 右上角那三颗：管理房间 / 诊断 / 设置。只剩留着的 `wideLayout` 用（Mac 现行 `macChatLayout` 没有标题栏，这三样挪到图标栏和 ⋯ 菜单）。
        @ViewBuilder
        private func macToolbarButtons() -> some View {
            Button {
                roomsPresented = true
            } label: {
                Image(systemName: "person.2")
            }
            .help(Text(verbatim: "管理房间（⌘K）"))

            Button {
                openDiagWindow(id: CCWindowID.diagnostics)
            } label: {
                Image(systemName: "waveform.badge.magnifyingglass")
            }
            .help(Text(verbatim: "诊断（⌘⌥D）"))

            Button {
                openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
            }
            .help(Text(verbatim: "设置（⌘,）"))
        }
    #endif

    #if os(macOS) || os(iOS)
        /// 两栏里的「设置」：Mac 开 ⌘, 那个设置窗口（`Settings {}` 场景）；iPad 没有 `openSettings`，
        /// 弹设置 sheet（`settingsPresented` → body 上的 `ccSettingsSheet`）。
        func openChatSettings() {
            #if os(macOS)
                openSettingsWindow()
            #else
                settingsPresented = true
            #endif
        }

        /// Mac：**照微信 Mac 版截图三栏**（Chris 2026-12-09 否掉上一版两栏后，指着截图逐项重做）：
        ///
        /// 最左一条 60pt 图标栏（红黄绿在它顶上；我的头像、聊天 / 房间 / 设置，底部挂断·连接）
        /// ｜ 会话列表（默认 250pt、右沿可拖 180–380，浅灰底、选中行整行绿；窗口窄时先变窄、再窄收起）｜ 聊天页（标题栏只有 bot 名 ＋ 两颗小图标，
        /// 气泡、每条回复五颗播放键、处理中卡片、用时行、时移积压条，底部一整块大输入框）。
        /// 各块的实现都在 `CCMacChatLayout.swift`。
        ///
        /// - 点左边一行 ＝ `rooms.activate`（跟手机点进聊天页同一条路）；挂断着点进来顺手把勾选的房间连上。
        /// - 标题栏藏起来了（`VoiceAgentApp` 里 `.windowStyle(.hiddenTitleBar)`），所以这里不挂 toolbar；
        ///   原来右上角那三颗：管理房间 → 图标栏「房间」/ ⌘K，设置 → 图标栏齿轮 / ⌘,，诊断 → ⋯ 菜单 / ⌘⌥D。
        /// - 全局热键（右 Option / 空格）不依赖任何一栏，照旧能用。
        ///
        /// ## iPad（2026-12-11 起，宽屏才走这里）
        ///
        /// - 不 `ignoresSafeArea`：顶上是状态栏不是红黄绿，内容留在安全区里，三栏底色自己伸进状态栏底下。
        /// - 不设最小尺寸：iPad 窗口多宽由系统给，窄到 compact 时外面已经换成手机布局了（`isWide` 判的）；
        ///   还是 regular 但不到 612 宽时，这里先走单栏（图标栏 ＋ 聊天，「‹」回列表），再窄才换手机布局。
        /// - 设置走 sheet（`openChatSettings`）；管理房间跟 Mac 同一张 sheet。
        /// - 聊天页底部是手机那条输入行，不是 Mac 的大输入框（理由见 `CCMacChatLayout.swift` 顶部）。
        func macChatLayout() -> some View {
            // 三栏随窗口宽度怎么排（Chris 2026-12-14 下午：照微信 Mac 版，窗口能缩很小、布局动态切换），规则在 `CCMacColumns`：
            // 宽 ⇒ 列表照拖出来的宽度；中 ⇒ 先保聊天区 ≥ 360、再压列表（到 180 为止）；
            // 窄（Mac < 600、iPad < 612）⇒ 单栏：列表收起，聊天标题左边出「‹」，点了列表盖满聊天区，选一个会话再回聊天。
            //
            // 右侧 sidebar（2026-12-14 晚第一期，`CCMacColumns.split`）：不限宽、聊天至少 360；窗口窄了先压 sidebar 到 320、
            // 再压 / 收会话列表、最后盖在聊天页上（浮层）；全屏盖住整个窗口（连图标栏，Q12）。
            // ⚠️ sidebar 面板在并排 / 浮层 / 全屏三种状态下是 **ZStack 里同一个位置上的同一个视图**，只改宽度：
            //    切换时不重建，浏览器 tab 的网页不重载（设计 §4.3 ⑥，风险 R2）。
            let rail = CCMacLook.railWidth
            let room = active.name
            let sb = CCSidebarStore.shared.state(room)
            let split = CCMacColumns.split(total: Double(macLayoutWidth), rail: Double(rail), preferredList: macListWidth,
                                           open: sb.open, fullScreen: sb.fullScreen,
                                           preferredSidebar: macSidebarWidth, wasOverlay: macSidebarOverlay)
            #if os(macOS)
                let device = CCSidebarRules.Device.mac
            #else
                let device = CCSidebarRules.Device.pad
            #endif
            return ZStack(alignment: .topTrailing) {
                HStack(spacing: 0) {
                    CCMacRail(
                        rooms: rooms,
                        onRooms: { roomsPresented = true },
                        onSettings: { openChatSettings() }
                    )
                    if !split.single {
                        macChatList()
                            .frame(width: CGFloat(split.list))
                            .clipped()
                            .overlay(alignment: .trailing) { macListResizeHandle(current: split.list) }
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    // ⚠️ 聊天页在两种模式下是**同一个位置上的同一个视图**（上面的列表是条件分支，不改它的结构身份）：
                    //    单栏 ↔ 两栏切换时聊天页不重建，滚动位置、输入框草稿都在。单栏看列表时列表盖在它上面。
                    macChatPage(active, sidebarButton: split.mode == .closed,
                                onBack: split.single ? { setMacSingleShowsList(true) } : nil)
                        .overlay {
                            if split.single && macSingleShowsList {
                                macChatList(onPicked: { setMacSingleShowsList(false) })
                                    .transition(.opacity)
                            }
                        }
                    // 并排时给 sidebar 让出位置（面板本身画在 ZStack 上层，见下）。
                    Color.clear.frame(width: split.mode == .inline ? CGFloat(split.sidebar) : 0)
                }
                if split.mode != .closed {
                    CCSidebarPanel(slot: active, mode: split.mode, device: device)
                        .frame(width: CGFloat(split.sidebar))
                        .frame(maxHeight: .infinity)
                        .overlay(alignment: .leading) {
                            if split.mode == .inline {
                                CCSidebarSplitHandle(current: split.sidebar, page: split.chat + split.sidebar,
                                                     device: device) { macSidebarWidth = $0 }
                            }
                        }
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            // 聊天里点步骤图标 / 附件 / 链接：开或聚焦 sidebar 的 tab（Mac / iPad，规则见 `CCSidebarRules.route*`）、
            // 冒充域名确认框、快捷键。拆成一个修饰器（`CCSidebarWiring`）：这条链太长，编译器类型检查可能超时。
            .modifier(CCSidebarWiring(room: room, device: device, overlay: split.mode == .overlay))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { macLayoutWidth = $0 }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: split.single)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: split.mode)
            .onChange(of: split.single) { _, single in
                // 回到两栏：列表又常驻了，下次再窄下来先给聊天页
                if !single { macSingleShowsList = false }
            }
            .onChange(of: split.mode) { _, m in macSidebarOverlay = m == .overlay }
            #if os(macOS)
            // 菜单里的 sidebar 命令（⌘⇧B / ⌘⌥T / ⌘W …）跟着焦点窗口走；值是「现在是不是浮层」，nil ＝ 主窗口不在前台。
            .focusedSceneValue(\.ccSidebarOverlay, split.mode == .overlay)
            // 标题栏藏起来以后内容顶到窗口最上沿，红黄绿浮在图标栏顶上（截图那样）。
            .ignoresSafeArea(.container, edges: .top)
            // 窗口最小尺寸：原来照微信写死 900 × 600；12-14 下午起能缩到「图标栏 ＋ 最窄聊天」420 宽、500 高
            // （`windowResizability(.contentMinSize)` 读这个）。500 高：标题栏 52 ＋ 底部大输入框约 1/4 ＋ 至少几条气泡。
            .frame(minWidth: CGFloat(CCMacColumns.minWindowWidth(rail: Double(rail))), minHeight: 500)
            #endif
        }

        private func setMacSingleShowsList(_ v: Bool) {
            if reduceMotion {
                macSingleShowsList = v
            } else {
                withAnimation(.easeInOut(duration: 0.18)) { macSingleShowsList = v }
            }
        }

        /// 会话列表。`onPicked`：单栏时选了一个会话 ⇒ 收起列表回聊天。
        private func macChatList(onPicked: (() -> Void)? = nil) -> some View {
            CCMacChatList(
                rooms: rooms,
                selected: rooms.activeName,
                onOpen: { name in
                    rooms.activate(name)
                    if !rooms.wantConnected { Task { await rooms.startAll() } }
                    onPicked?()
                },
                onRooms: { roomsPresented = true },
                onSettings: { openChatSettings() }
            )
        }

        /// 列表右沿一条 6pt 宽的拖把，拖列表宽度（180–380，存本机）。
        /// 用全局坐标算位移：拖把跟着列表右沿一起动，用自己的坐标会抖。
        private func macListResizeHandle(current: Double) -> some View {
            Color.clear
                .frame(width: 6)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { v in
                            let base = macListDragBase ?? current
                            if macListDragBase == nil { macListDragBase = current }
                            macListWidth = CCMacColumns.clampList(base + Double(v.translation.width))
                        }
                        .onEnded { _ in macListDragBase = nil }
                )
                #if os(macOS)
                .onHover { inside in
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                #endif
                .offset(x: 3)
        }

        private func macChatPage(_ slot: CCRoomSlot, sidebarButton: Bool, onBack: (() -> Void)?) -> some View {
            // 步骤详情页 12-14 晚起是右侧 sidebar 的步骤 tab（`macChatLayout` 排版，原来是系统 inspector 包在这里）。
            VStack(spacing: 0) {
                CCMacChatHeader(rooms: rooms, slot: slot, localMedia: slot.localMedia, onBack: onBack,
                                sidebarButton: sidebarButton)
                page(slot, chat: true, showStatusStrip: false,
                     inlineQuickReply: rooms.presence(for: slot))
                    .environment(\.ccAttachDropOuter, true)
            }
            // 文件 / 图片拖到右侧聊天页任何地方（标题栏、聊天列表、输入框）都进托盘、整块亮「松开添加」。
            .modifier(CCAttachDropTarget(sender: slot.attach, botName: CCBotName.display(slot.name)))
            // 换 bot 时整页重建：`ChatView` 的进度轮询挂号（onAppear / onDisappear）、滚动位置、输入框草稿都按房间来。
            .id(slot.name)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            #if os(macOS)
            .background(CCMacLook.chat)
            #else
            // iPad 跟 Mac 同一个近白底，对方气泡也换成 Mac 的浅灰（`ChatView.theirs`）。
            // 原来用手机的浅灰底，跟左边会话列表一个颜色，两栏分不开（Chris 2026-12-11）。
            .background(CCMacLook.chat)
            #endif
        }
    #endif
}
