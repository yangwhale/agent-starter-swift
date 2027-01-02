#if os(macOS)
    import AppKit
#endif
import LiveKit
import SwiftUI

extension CCShell {
    @ViewBuilder
    func touchLayout() -> some View {
        #if os(iOS)
            phoneLayout()
        #else
            tileLayout()
        #endif
    }

    #if os(iOS)
        /// 手机：**微信式两级** —— 首页会话列表，点一个 bot 推进它的全屏聊天。
        ///
        /// Chris 2026-12-07 23:17 定的（示意图确认后先做第一步）。原来那套方块行 ＋ 横滑分页 ＋
        /// 底部说话条 ＋ 控制栏（`tileLayout`）手机上不再用；visionOS 仍走它。
        ///
        /// - 点进去先 `rooms.activate`：麦克风、Now Playing、耳机按键都跟着「当前房间」走，
        ///   跟原来横滑切过去是同一条路。
        /// - 聊天页底部只剩输入那一行（打字 / 按住说话切换），快捷回复排在它上面；
        ///   原来控制栏上的开关先收进右上角 ⋯（第二步再拆成正式菜单）。
        /// - 返回就是回列表，房间不断。
        private func phoneLayout() -> some View {
            // 底部四格：聊天 / 房间 / 设置 / 挂断（连接）。
            //
            // ⚠️ 2026-12-08 13:08 起**不用系统 TabView**：iOS 26 的 TabView 是一条浮起来的 Liquid Glass 胶囊，
            // 跟微信那条贴底的扁平标签栏质感差很远（Chris：「做成一模一样的」）。改成自己画：
            // 三页叠在一起只切显示（各自的导航状态不丢），底下一条 #F7F7F7 扁平条 ＋ 顶上一根细线。
            // 「挂断」那格不是一页：点了就挂断全部 / 重新连上，选中的格不变。
            // ⚠️ 标签栏**挂在每一页自己的底部**（safeAreaInset），不放在外层 VStack 里跟着
            // openRoom 显示 / 隐藏。原来那样：点进聊天页的那一刻外层先拿掉标签栏、整块重新排版，
            // 聊天页底下那截要等这次重排才到位 —— Chris 12-08 13:50 / 14:13 说的「下边那条晚出来」。
            // 挂在列表页上，推进聊天页时它就跟着列表一起滑走（微信也是这样），聊天页从头就是完整的。
            ZStack {
                    NavigationStack {
                        CCChatListView(
                            rooms: rooms,
                            onOpen: { name in
                                rooms.activate(name)
                                openRoom = name
                                // 挂断着点进来：顺手把勾选的房间重新连上。
                                if !rooms.wantConnected { Task { await rooms.startAll() } }
                            },
                            onSettings: { phoneTab = "settings" },
                            onRooms: { phoneTab = "rooms" }
                        )
                        .safeAreaInset(edge: .bottom, spacing: 0) { phoneTabBar() }
                        .navigationDestination(item: $openRoom) { name in
                            if let slot = rooms.slots.first(where: { $0.name == name }) {
                                chatScreen(slot)
                            }
                        }
                    }
                    .opacity(phoneTab == "chat" ? 1 : 0)
                    .allowsHitTesting(phoneTab == "chat")

                    if phoneTab == "rooms" {
                        CCRoomListView()
                            .environment(\.ccDone, { phoneTab = "chat" })
                            .safeAreaInset(edge: .bottom, spacing: 0) { phoneTabBar() }
                    }
                    if phoneTab == "settings" {
                        CloseCrabSettingsView()
                            .environment(\.ccDone, { phoneTab = "chat" })
                            .environment(\.ccSubpage, { settingsSubpage = $0 })
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                if !settingsSubpage { phoneTabBar() }
                            }
                    }
            }
            .tint(CCChatLook.brand)
        }

        /// 微信那样的扁平标签栏：图标 ＋ 小字，选中的用品牌绿，其余深灰。
        private func phoneTabBar() -> some View {
            HStack(spacing: 0) {
                tabItem("chat", "聊天", "bubble.left.and.bubble.right", "bubble.left.and.bubble.right.fill")
                tabItem("rooms", "房间", "person.2", "person.2.fill")
                tabItem("settings", "设置", "gearshape", "gearshape.fill")
                Button {
                    if rooms.wantConnected {
                        Task { await rooms.endAll() }
                    } else {
                        Task { await rooms.startAll() }
                    }
                } label: {
                    // Chris 12-09 09:17：图标保持红色，文字跟其他三格一样的颜色（原来连字一起红，太抢眼）。
                    tabLabel(rooms.wantConnected ? "挂断" : "连接",
                             rooms.wantConnected ? "phone.down" : "phone",
                             tint: CCChatLook.primaryText,
                             iconTint: rooms.wantConnected ? Color.red : CCChatLook.primaryText)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 7)
            .padding(.bottom, 2)
            .background(CCChatLook.tabBar.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) {
                Rectangle().fill(CCChatLook.separator).frame(height: 0.5)
            }
        }

        private func tabItem(_ tag: String, _ title: String, _ icon: String, _ selectedIcon: String) -> some View {
            let on = phoneTab == tag
            return Button {
                phoneTab = tag
            } label: {
                tabLabel(title, on ? selectedIcon : icon, tint: on ? CCChatLook.brand : CCChatLook.primaryText)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
        }

        /// `iconTint` 不给就跟文字同色；「挂断」那格图标单独染红。
        private func tabLabel(_ title: String, _ icon: String, tint: Color, iconTint: Color? = nil) -> some View {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .regular))
                    .frame(height: 26)
                    .foregroundStyle(iconTint ?? tint)
                Text(verbatim: title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }

        private func chatScreen(_ slot: CCRoomSlot) -> some View {
            page(slot, chat: true, showStatusStrip: false,
                 inlineQuickReply: rooms.presence(for: slot))
                // 步骤 / 文件 / 浏览器单页：在同一个导航栈里再推一层（会话列表 → 聊天 → 单页），边缘右滑回来。
                // 一次只有一个页面，页里再点开别的就替换（2026-12-14 sidebar 第一期，拍板「iPhone 一次一页」）。
                .modifier(CCPhonePageHost(slot: slot))
                .background(CCChatLook.background)
                .navigationBarTitleDisplayMode(.inline)
                // 导航栏实色、跟底下输入行同一个底色，上下对称（微信那样），不透出、不模糊。
                .toolbarBackground(CCChatLook.inputBar, for: .navigationBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        CCChatHeader(rooms: rooms, active: slot) { name in
                            rooms.activate(name)
                            openRoom = name
                        }
                    }
                    // 照微信：右上角就是一个黑色「⋯」，不带玻璃圆底、不染绿（Chris 2026-12-08 10:12）。
                    // 点开就在按钮那儿往下弹一个菜单（正常的「⋯」逻辑），不再从底下弹面板。
                    // Chris 2026-12-08 10:23。
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 12) {
                            CCOpenStageToolbarButton(slot: slot)
                            CCChatMenu(rooms: rooms, slot: slot, localMedia: slot.localMedia)
                        }
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        }

        private struct CCOpenStageToolbarButton: View {
            let slot: CCRoomSlot
            @Environment(\.self) private var environment

            var body: some View {
                Button {
                    CCPhoneProjector.openRoomStage(slot: slot, environment: environment)
                } label: {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.fg0)
                }
                .accessibilityLabel(Text(verbatim: "打开讲课画板"))
            }
        }
    #endif
}
