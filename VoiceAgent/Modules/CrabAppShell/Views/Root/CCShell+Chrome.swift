#if os(macOS)
    import AppKit
#endif
import LiveKit
import SwiftUI

extension CCShell {
    /// 右上角那颗汉堡 —— 房间列表的入口。
    ///
    /// ## 为什么只有三条杠，名字去掉了
    ///
    /// Chris 2026-09-20：「那个字不要了，就只要三个横杠，那就省地方。」
    ///
    /// 名字**没有丢**：它就写在下面每个方块底下，当前那个还额外有玻璃材质
    /// 和颈部指着它。房间条上再写一遍是同一件事说两遍，而它占掉的是
    /// 这一行里最贵的横向空间 —— 方块行要往右滚的那部分。
    ///
    /// ⚠️ **但读屏用户会丢。** 他们看不到「哪个方块是选中的」那套视觉语言，
    /// 原来那行文字是他们唯一知道当前房间的地方。所以名字挪进
    /// `accessibilityValue` —— 屏幕上省掉，读屏里留着。
    /// （去掉可见文字＝同时去掉读屏内容，这一步很容易漏。）
    func menuButton() -> some View {
        Button {
            roomsPresented = true
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.fg0)
                // 11 × 4 = 44pt，正好是 Apple 给的最小点击目标。
                // 图标本身只有 17pt，剩下的是「摸得着」的余量。
                .frame(width: 11 * .grid, height: 11 * .grid)
                // 跟控制栏那排按钮同一种材质。
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("房间列表"))
        .accessibilityValue(Text(rooms.activeName))
        .padding(.trailing, 4 * .grid)
    }

    /// 说话条 + 控制栏。键盘起来时整块让位。
    func bottomBar() -> some View {
        // 两条同属一个玻璃容器：靠得近时系统会让两块玻璃的形状互相影响，
        // 出现/消失时也能互相融进融出，而不是各弹各的。
        VStack(spacing: CC.Space.tight) {
            GlassEffectContainer(spacing: CC.Space.snug) {
                VStack(spacing: CC.Space.snug) {
                    // bot「等你回话」时浮出两颗快捷回复（iOS 竖屏和 Mac / iPad 宽屏共用这条底栏）。
                    // 放进同一个玻璃容器：出现 / 消失时跟说话条融进融出。
                    CCQuickReplyBar(slot: active, presence: rooms.presence(for: active))
                    // 开着文字框时说话条并进输入框那一行（左边一个键切打字 / 语音，像微信），
                    // 这里不再单独占一层。Chris 2026-12-07：底部输入框、说话条、控制栏三层太厚。
                    if !chat { CCTalkBar() }
                    ControlBar(chat: $chat)
                }
            }
        }
        .frame(maxWidth: CC.Size.contentMax)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CC.Space.screen)
        .padding(.bottom, CC.Space.tight)
    }

    // MARK: -

    /// 错误条。
    ///
    /// ## 两个坑，14:22 那张截图上同时中了
    ///
    /// **一、它盖在柱状图正中间。** 原来整组挂在 `ZStack` 里不给对齐，
    /// 默认居中 —— 而屏幕正中间正好是可视化那块。一条「连接超时」把
    /// 唯一在动的东西整个遮住，人会以为界面死了。挪到顶上去。
    ///
    /// **二、连接恢复了它还赖着不走。** `session.error` 是粘性的，只有点叉才消。
    /// 于是一次瞬时的连接超时（同时连四个房间，其中一个慢了）会在屏幕上
    /// 留一条红色的「Connection failed」，而那个房间其实早就连上了 ——
    /// 截图里 jarvis 的方块是亮的、状态写着「在听,说吧」，红条却还在。
    ///
    /// 修法是：**连上了就自动把连接类的错误清掉**。判据用「现在连着」
    /// 而不是「过了多久」—— 后者只是把问题推迟，前者是问题本身没了。
    ///
    /// 媒体错误（麦克风拿不到）不自动清：那个不会自己好。
    @ViewBuilder
    func errors() -> some View {
        VStack(spacing: CC.Space.tight) {
                // 断线后 app 在自己重试（`CCRooms.retryStatus`）：前几次只显示一行安静的
                // 「正在重连」，试了一阵还不行才亮红条（`CCReconnectPolicy.showsError`）。
                if !active.isConnected, let retry = rooms.retryStatus[active.name] {
                    if CCReconnectPolicy.showsError(failures: retry.failures), let error = active.connectionError {
                        ErrorView(error: error, room: active.name,
                                  retryNote: reconnectLine(retry, prefix: "还在自动重试")) {
                            active.session.dismissError()
                        }
                    } else {
                        reconnectingPill(retry)
                    }
                } else if let error = active.connectionError, !active.isConnected {
                    ErrorView(error: error, room: active.name) {
                        active.clearConnectFailure()
                        active.session.dismissError()
                    }
                }

                if let agentError = active.agentError, !active.isConnected {
                    ErrorView(error: agentError, room: active.name) { Task { await active.session.end() }}
                }

                if let mediaError = active.localMedia.error {
                    ErrorView(error: mediaError) { active.localMedia.dismissError() }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            // 连上那一刻红条要滑走，不要「啪」地消失 —— 突然消失会让人
            // 怀疑自己看错了，滑走才读得出「刚才那个问题解决了」。
            .ccAnimation(CC.Motion.snap, value: active.isConnected)
    }

    /// 「第 N 次，X 秒后」。倒计时靠外面那层 `TimelineView` 每秒重算。
    func reconnectLine(_ r: (failures: Int, nextAt: Date), prefix: String, now: Date = .now) -> String {
        let left = max(0, Int(r.nextAt.timeIntervalSince(now).rounded(.up)))
        return left > 0 ? "\(prefix)：第 \(r.failures + 1) 次，\(left) 秒后" : "\(prefix)：第 \(r.failures + 1) 次，正在连…"
    }

    /// 安静的重连提示：一行小字加转圈，不用红色 —— 这是「正在处理」，不是「出事了」。
    func reconnectingPill(_ r: (failures: Int, nextAt: Date)) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: CC.Space.tight) {
                ProgressView()
                    #if !os(macOS)
                        .controlSize(.small)
                    #endif
                Text(verbatim: "\(CCBotName.display(active.name)) " + reconnectLine(r, prefix: "正在重连", now: ctx.date))
                    .font(.system(size: 13))
                    .foregroundStyle(.fg2)
            }
            .padding(.horizontal, 3 * .grid)
            .padding(.vertical, 1.5 * .grid)
            .background(.bg2, in: Capsule())
            .safeAreaPadding(4 * .grid)
        }
    }

    // MARK: - 样式

    /// 窗口和颈部共用同一套描边/填充，接缝处才不会露馅。
    ///
    /// ## 填充从「不透明白」换成了材质
    ///
    /// 原来是 `Color.bg2` —— 浅色模式下那是**纯白、不透明**。而这块窗口占了
    /// 屏幕六成以上，于是加了背景图之后整屏只剩四边一圈能看见图，
    /// 中间最大的一块还是一张白纸。Chris 装上第一版的反应是「跟之前没啥变化」，
    /// 根因一半在这儿（另一半是那层雾压太狠，见 `CCBackdrop.scrim`）。
    ///
    /// **Liquid Glass 的价值在于背后有东西可折射 —— 前提是它自己得是透的。**
    /// 一个不透明的大白块盖在背景图上，等于把折射源挡掉，剩下的玻璃
    /// （说话条、控制栏、方块）只能折射到边角那一点点图。
    ///
    /// 换成系统材质：它自带模糊和对环境色的采样，底下的图能透出来，
    /// 同时文字仍然坐在一层材质上，可读性不靠背景买单。
    ///
    /// ## 为什么颈部也得跟着换，而且必须是同一个
    ///
    /// 颈部是把方块和窗口缝成一体的那截带子。两边材质只要有一点差别，
    /// 接缝处就会出现一道边 —— 而那道边正好在最显眼的位置上。
    /// 所以 `CCTileNeckView.fill` 的类型从 `Color` 放宽成 `AnyShapeStyle`，
    /// 就是为了让它能收下同一个材质。
    #if os(macOS)
        /// Mac 上用系统分隔线色。**跟旁边系统控件颜色差一点点，
        /// 恰恰是最容易被看出来不原生的地方** —— 所以不自己调十六进制。
        static let cardStroke = CCMacSurface.separator
        static let cardLine: CGFloat = 1
    #else
        static let cardStroke = Color.separator1
        static let cardLine: CGFloat = 1.5
    #endif

    /// 窗口/颈部的填充。**四版下来只调这一个值，历史全在这儿。**
    ///
    /// | 版本 | 值 | 为什么换掉 |
    /// |---|---|---|
    /// | ① | `Color.bg2`（不透明白） | 占屏六成的大白块把折射源挡死，等于没加背景图 |
    /// | ② | `.ultraThinMaterial` × 0.62 | 反过来透过头：面板几乎不存在，文字直接压在云上 |
    /// | ③ | `.regularMaterial` × 0.88 | 还是偏透，中间态 |
    /// | ④ | **`.thickMaterial`，不乘透明度** | 现行 |
    ///
    /// 第四版是对比小米之家那套定的：**他们的卡片基本是实心的** ——
    /// 背景透不过来，卡片是「贴在」背景上的实体，不是「融进」背景。
    ///
    /// `.thickMaterial` 仍然会模糊、会采样环境色（Liquid Glass 的折射还在），
    /// 但面板本身是一块看得见、立得住的东西。
    ///
    /// ⛔ **不要再往上乘透明度了。** ②③ 两版都试过这条路，
    /// 结论是玻璃的实体感靠材质厚度，不靠把它调淡 ——
    /// 乘出来的只是「一层没擦干净的膜」，不是玻璃。
    #if os(macOS)
        /// ⚠️ **Mac 上不能用材质。** `.thickMaterial` 是半透明的 ——
        /// 它假设背后有东西（背景图）值得透出来。去掉背景图之后，
        /// 半透明只会让这块面板跟窗口底色糊在一起，边界消失。
        /// 换成实心的系统面板色，面板边界靠那 1px 线说清楚。
        static let cardFill = AnyShapeStyle(CCMacSurface.panel)
    #else
        static let cardFill = AnyShapeStyle(.thickMaterial)
    #endif
}
