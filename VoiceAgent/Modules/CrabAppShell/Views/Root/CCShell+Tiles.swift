#if os(macOS)
    import AppKit
#endif
import LiveKit
import SwiftUI

extension CCShell {
    /// 方块行 ＋ 横滑分页 ＋ 底部说话条 ＋ 控制栏。手机 2026-12-07 起改走 `phoneLayout`，这里只剩 visionOS 用。
    @ViewBuilder
    func tileLayout() -> some View {
        VStack(spacing: 0) {
            // 方块行 + 颈部。绑在一起是因为颈部要读方块的位置：
            // preference 只能从子树往上冒，overlay 必须挂在**包住方块行**的那一层。
            VStack(spacing: 0) {
                // ⭐ 汉堡和方块**共享第一行**（Chris 2026-09-20）。
                //    原来汉堡自己占一整行摆在左上角，方块行在它下面 ——
                //    等于为一颗图标付掉一整行高度，而那一行剩下全是空白。
                //
                //    汉堡放右边不是随意选的：左边要给方块行让位，而方块行是
                //    **可以横向滚的**，右边这颗必须钉死不动，否则房间一多
                //    它就跟着滚出屏幕了。滚动区域是 HStack 里的弹性一方，
                //    这颗按钮是固定一方，宽度自动让出来。
                //    ⚠️ **对齐的是方块本体的中线，不是整行的中线。**
                //    方块底下还挂着一行名字，按整行居中的话汉堡会低约 13pt ——
                //    Chris 2026-09-20 第一眼就看出来了：「它有点低了，应该往上点」。
                //    做法：整个 HStack 顶对齐，汉堡自己占一格**和方块等高**的区域，
                //    在那一格里居中 → 圆心正好落在方块中线上，而且跟着字号一起长。
                HStack(alignment: .top, spacing: 0) {
                    CCRoomTileRow()
                    menuButton()
                        .frame(height: tileSide)
                        .padding(.top, Self.tileRowInsetTop)
                }
                Color.clear.frame(height: CCTileConnector.height)
            }
            .overlayPreferenceValue(CCTileAnchorKey.self) { anchors in
                CCTileNeckView(
                    anchors: anchors,
                    activeName: rooms.activeName,
                    stroke: Self.cardStroke,
                    fill: Self.cardFill
                )
                .frame(height: CCTileConnector.height)
                .frame(maxHeight: .infinity, alignment: .bottom)
                // 颈部是画上去的装饰，不能挡住方块的点击。
                .allowsHitTesting(false)
            }

            pager()
        }
        .safeAreaInset(edge: .bottom) {
            if !keyboardFocus {
                bottomBar()
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
        }
    }

    /// 内容窗口。**只有这一块分页**。
    ///
    /// 窗口框是静止的，换的是里面的内容 —— 跟浏览器标签页一样：
    /// 标签移过去了，窗口还在原地。整个框跟着一起飞反而会让人以为换了个界面。
    func pager() -> some View {
        pages()
            .background(
                RoundedRectangle(cornerRadius: CC.Radius.card, style: .continuous)
                    .fill(Self.cardFill)
            )
            .clipShape(RoundedRectangle(cornerRadius: CC.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CC.Radius.card, style: .continuous)
                    .strokeBorder(Self.cardStroke, lineWidth: Self.cardLine)
            )
            // iPad 上限宽居中，iPhone 上比屏还宽所以是空操作。见 CC.Size.contentMax。
            .frame(maxWidth: CC.Size.contentMax)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, CC.Space.screen)
            // ⚠️ **这里一点都不留。** 窗口是 VStack 里唯一会伸缩的一块，
            //    所以这一格每减一点都直接变成窗口变高。
            //    Chris 2026-09-20：「照比下面那个按住说话中间有个缝……
            //    把这两个缝给我弄没有。我给你省出来的地方不是让你留缝的，
            //    是让你把中间的框变大的。」
            //
            //    说话条本身是一块玻璃、有自己的形状，窗口是实心圆角卡片 ——
            //    两者直接相邻不会糊在一起。真要是看着贴太紧，
            //    加回 `CC.Space.hairline`（2pt）就够，别加回 10。
    }

    @ViewBuilder
    func pages() -> some View {
        #if os(iOS)
            if isWide {
                // ⭐ **宽屏不分页。**
                //
                //    不只是「侧栏已经能切了，分页多余」—— 分页样式的
                //    `TabView` 要吃掉整块区域的**水平拖动**，而
                //    `NavigationSplitView` 在 iPad 竖屏时正是靠从左边缘
                //    往右拖来拉出侧栏的。两个手势抢同一个方向，
                //    结果不是「都能用」，是**其中一个静默失灵**。
                //
                //    ⚠️ 这条是推断，不是实测 —— 手上没有能装 iPad 的路子。
                //    但即使手势不打架，宽屏本来也不该有横滑（Mac 就没有），
                //    所以两个理由指向同一个做法，先按这个来。
                page(active)
            } else {
                touchPages()
            }
        #else
            // macOS / visionOS 没有分页样式，也没有横滑的意义 —— 直接显示当前房间。
            page(active)
        #endif
    }

    #if os(iOS)
        /// 手机上那个横滑分页器。
        @ViewBuilder
        private func touchPages() -> some View {
            // 页序和方块行一致，走 TabView 的标准分页方向：
            // 手指往左划 = 数组里的下一个 = 右边那个方块。
            //
            // 中间试过倒过来（把内容当一排实体按键、往左划取左边那个），
            // 真机上手后还是标准方向顺手 —— 它和系统相册、日历、
            // 所有分页界面是同一套肌肉记忆，独树一帜的代价比收益大。
            TabView(selection: pageSelection) {
                ForEach(rooms.slots) { slot in
                    page(slot)
                        .tag(slot.name)
                }
            }
            // 不要那排小圆点：方块行已经是更好的索引器，
            // 再来一排点就是同一件事说两遍，还占掉窗口底部一条。
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    #endif

    func page(_ slot: CCRoomSlot, chat: Bool? = nil, showStatusStrip: Bool = true,
                      inlineQuickReply: CCPresenceDot? = nil) -> some View {
        AppView(chat: chat ?? self.chat, keyboardFocus: $keyboardFocus,
                showStatusStrip: showStatusStrip, inlineQuickReply: inlineQuickReply)
            .environmentObject(slot.session)
            .environmentObject(slot.localMedia)
            .environment(slot.micPolicy)
            // ⭐ 给这一页的几何动画 id 分区。**不分区的话相邻页会抢同一个 id** ——
            //    理由写在 `EnvironmentValues.geoScope` 上，那条是承重的。
            .environment(\.geoScope, slot.name)
            // ⭐ 把**槽位本身**注入这一页。界面读它的 @Observable 镜像属性，
            //    不再 `@EnvironmentObject` 订阅 LiveKit 那个 Session ——
            //    后者是老式对象，**读它任何一个属性就等于订阅它全部变化**。
            .environment(slot)
            // ⭐ **看不见就不画。** 三个条件里这里管前两个：
            //    是不是当前页 ＋ 场景在不在前台。
            //
            //    ⚠️ `TabView` 的分页样式为了滑动跟手，**相邻页是同时活着的** ——
            //    不挂这个闸门的话，五个房间就是五份 30fps 的柱子泵
            //    ＋ 五个每 10ms 回调一次的音频渲染器，全在画没人看的东西。
            //
            //    ⚠️ 它**只关「画」不关「听」** —— 音频照收照放，
            //    `UIBackgroundModes: audio` 就是为这个开的。
            .ccRendering(slot.name == rooms.activeName && scenePhase == .active)
    }

    /// 分页选中项。
    ///
    /// **不能直接 `$rooms.activeName`** —— 那样只改了个字符串，
    /// `activate()` 里「把旧房间的麦克风关掉、同步 config.room」全跳过了。
    /// 全进程只有一个采集设备，漏掉关麦就是两个房间同时开着麦。
    var pageSelection: Binding<String> {
        Binding(
            get: { rooms.activeName },
            set: { rooms.activate($0) }
        )
    }
}
