import LiveKitComponents

/// 中间那块主画面：**数字人在说话就播数字人，否则画柱子。**
///
/// ## 说完就收，不留停止帧
///
/// 数字人只在有音频时生成帧 —— 说完就没有新帧了。视频轨还在，画面会僵在
/// 最后一帧上不动。Chris 2026-09-18：「咱不要那个最后那个停止帧了，就正常
/// 视频，别给我拼了，有什么播什么。」
///
/// 所以显示条件不是「有没有视频轨」而是「**这一刻在不在说**」：开口展开、
/// 说完收走。收尾留了一小段宽限期，不然句子之间的换气会让画面一闪一闪。
struct AgentView: View {
    /// 这一页的槽位。**显示一律读它的镜像**（见 `CCRoomSlot` 里那段 ⛔）。
    @Environment(CCRoomSlot.self) private var slot
    @Environment(CCRooms.self) private var rooms
    /// 只为「显示网络读数」那个排障开关订阅 —— 它同时控制柱子底下那行帧数。
    private var config: CloseCrabConfig { .shared }

    @Environment(\.namespace) private var namespace
    /// 几何 id 按页分区。**多房间分页时不分区会跨页撞 id**，见 `geoScope` 的注释。
    @Environment(\.geoScope) private var geoScope

    /// 最后一次「在说话」的时刻。
    @State private var lastSpokeAt: Date?
    /// 当前时刻。**每个 tick 都要更新它** —— 否则说话停下来之后没有任何东西
    /// 会让 body 重算，画面就永远收不回去（`lastSpokeAt` 此时已经不再变了）。
    @State private var now = Date.now

    /// 换气宽限。两个作用：
    /// 1. 句与句之间 `isSpeaking` 会短暂落下去，照着它立刻收画面会一闪一闪。
    /// 2. **要比收起动画长一点** —— 否则刚开始收就被下一句拽回来，
    ///    画面在「收一半」和「展开」之间来回抖。
    private static let hideGrace: TimeInterval = 1.4
    /// 采样间隔。跟 `CCBotStatusStrip` 同一个量级，别更密 —— 这两处会同时重算。
    private static let tick: TimeInterval = 0.2

    /// 定时器的起点。**必须是存下来的固定值，不能每次写 `.now`。**
    ///
    /// ⛔ 这是 2026-09-20「一从空闲变在忙就卡死、而且再也回不来」的真因：
    ///
    /// `.periodic(from:by:)` 的**第一个刻度就是 `from` 本身**。写成 `from: .now`
    /// 的话，每次重算 body 都会取一次当前时间当起点 —— 于是**每次重建都立刻
    /// 触发一跳**，那一跳又回写 `@State`，回写又触发重建。闭环，而且是死的。
    ///
    /// 为什么只在「在忙」时才发作：SwiftUI 按**读取**建依赖。空闲时那个时刻值
    /// 根本没被读到，写它不会让 body 失效，环就合不上；一变在忙就读了，
    /// 环当场闭合。`AgentView` 那个采样器是**一模一样的形状**，
    /// 只是它的条件（数字人正在说话）平时不成立，所以一直没发作。
    ///
    /// 存成 `@State` 之后起点不动了：重建之后当前刻度还是同一个值，
    /// `onChange` 不会被触发，环断开。
    @State private var epoch = Date.now

    private var avatarTrack: (any VideoTrack)? { slot.avatarVideoTrack }

    /// 现在该不该显示数字人。
    ///
    /// 条件是「**这一刻在不在说**」而不是「有没有视频轨」：数字人只在有音频时
    /// 生成帧，说完就没有新帧了，而轨还在 —— 画面会僵在最后一帧上。
    /// Chris 2026-09-18 明确说不要那张停止帧。
    private var showAvatar: Bool {
        guard avatarTrack != nil, let t = lastSpokeAt else { return false }
        return now.timeIntervalSince(t) < Self.hideGrace
    }
    /// 看不见就别定时重算 —— 见 `CCRenderGate`。
    @Environment(\.ccRendering) private var rendering
    /// 活脸底下那排小柱子离底边多高（由 `AppView` 按开没开文字框给）。
    @Environment(\.ccFaceBarsBottomInset) private var barsInset


    var body: some View {
        ZStack {
            // ⚠️ 走 `ccAvatarVideoTrack` 不走 `session.agent.avatarVideoTrack` ——
            //    我们的数字人挂在播报旁路名下，SDK 那条关联查不到。
            //    理由写在 `CCRooms.swift` 那个属性上。
            if let avatarVideoTrack = avatarTrack, showAvatar {
                SwiftUIVideoView(avatarVideoTrack)
                    .clipShape(RoundedRectangle(cornerRadius: .cornerRadiusPerPlatform))
                    .aspectRatio(avatarVideoTrack.aspectRatio, contentMode: .fit)
                    .padding(.horizontal, avatarVideoTrack.aspectRatio == 1 ? 4 * .grid : .zero)
                    .shadow(radius: 20, y: 10)
                    .transition(.ccLineReveal)
            } else if slot.isConnected {
                // 这里原来在柱子底下写一行「在听,说吧 / 它在说 / 在想…」。
                // 2026-09-18 Chris 让去掉 —— 当时同样的信息在顶部那排成员牌上
                // （成员牌 2026-12-07 也删了），底下再写一遍是重复。
                //
                // ⭐ 活脸：**只有这个房间选了活脸皮肤时**才换成「大脸 ＋ 脸下面一排小柱子」。
                //    没选（还是 emoji / 照片）就是原来那排柱子，大小位置一点不变（Chris 2026-10-05）。
                if let skin = CCRoomIcons.shared.faceSkin(for: slot.name) {
                    faceStage(skin)
                        .transition(.opacity)
                } else {
                    voiceBars
                        .transition(.opacity)
                }
            }
        }
        // ⚠️ 时长从 `CCLineReveal.duration` 取，**别在这儿另写一个数** ——
        //    两处不一致的话进场退场节奏对不上，而那种不对劲很难指认。
        //    曲线用 linear：三段时序已经在 `CCLineReveal` 里编排好了，
        //    外面再叠一条缓动会把「先快后慢」压平，又变回看不出过程。
        .ccAnimation(.linear(duration: CCLineReveal.duration), value: showAvatar)
        // ⛔ 这儿原来有一句 `botStatus.attach(room:)`。**绑定不能放在界面里** ——
        //    分页横滑时两页同时 onAppear，后来那次会把先来那次的 delegate 挤掉。
        //    现在绑定在 `CCRoomSlot.init`，一房一次。
        .ccAnimation(.snappy, value: slot.agentAudioTrack?.id)
        // ⭐ id 必须带页分区。横滑时相邻页同时在场，不分区就是 N 个 view
        //    在同一个 group 里都当 source —— SwiftUI 对此的行为是未定义的，
        //    而 09-19 那次看门狗崩溃的栈正卡在 preference 传递上
        //    （`HostPreferencesTransform.updateValue`），matchedGeometryEffect
        //    底层走的就是 preference。
        .matchedGeometryEffect(id: "agent-\(geoScope)", in: namespace!)
        // ⚠️ **没有数字人就整个不装。** 见 `sampler` 的注释。
        .overlay { if avatarTrack != nil { sampler } }
    }

    // MARK: - 采样

    /// ⚠️ **必须轮询采样，不能用 `.onChange(of: session.ccIsSpeaking)`。**
    ///
    /// `ccIsSpeaking` 读的是 `participant.isSpeaking` / `agentState`，这些**不保证
    /// 会让 `Session` 发出变更通知** —— 不通知就不重算 body，`onChange` 也就
    /// 永远不触发。原来顶上那排成员牌（已删）当初就是踩了这个才改成 `TimelineView`
    /// 定时刷的，这里是同一个坑，用同一个办法。
    ///
    /// 放在 `overlay` 里而不是包住整个 body：`TimelineView` 每个 tick 都会重算
    /// 它的内容，包住主画面的话 `SwiftUIVideoView` 会跟着每秒被重算五次。
    /// ⚠️ **只在有数字人视频轨时才挂**（见上面 `.overlay` 那一行）。
    ///
    /// 它存在的唯一理由是给「说完之后收画面」那段宽限期计时 ——
    /// 没有数字人就没有画面要收，这个 5 Hz 的定时器纯属白跳。
    /// 而数字人**默认是关的**，所以绝大多数时候它现在根本不存在。
    ///
    /// 2026-09-20：原来它无条件常驻。当时还兼着「采样 isSpeaking」的活，
    /// 现在 `slot.isSpeaking` 是 @Observable 镜像，那一半理由也没了。
    private var sampler: some View {
        // ⭐ 看不见就把周期拉到一小时。写法理由见 `CCBotStatusStrip.sampler`。
        TimelineView(.periodic(from: epoch, by: rendering ? Self.tick : 3600)) { ctx in
            Color.clear
                .allowsHitTesting(false)
                .onChange(of: ctx.date, initial: true) { _, t in
                    now = t
                    if slot.isSpeaking { lastSpokeAt = t }
                    // 轨没了就立刻清掉，不用等宽限期 ——
                    // 那不是「说完了」，是「走了」。
                    if avatarTrack == nil { lastSpokeAt = nil }
                }
        }
    }

    // MARK: - 活脸

    /// 大脸 ＋ 底下缩小的柱子。脸没有自己的底，直接落在中间这个大框里（跟柱子一样）。
    ///
    /// 小柱子的身份色取**这一页**的房间（`slot.name`），跟上面那张脸一致；
    /// 大柱子那条沿用原来的 `rooms.activeName`，没动。
    private func faceStage(_ skin: CCFaceSkin) -> some View {
        GeometryReader { g in
            let side = max(80, min(g.size.width * 0.72, g.size.height * 0.62, 300))
            // 脸在整块里居中；小柱子单独贴底、离底边 `barsInset`（为什么分开见 `AppView.barsInsetChat`）。
            ZStack(alignment: .bottom) {
                CCSlotFace(slot: slot, presence: rooms.presence(for: slot), skin: skin, side: side)
                    // 原来脸和柱子（44 高 ＋ 间距 8）一起在 VStack 里居中，脸的中心在正中偏上 26pt。
                    // 柱子拆走之后补回这 26pt，脸的位置跟 2026-10-06 之前一模一样。
                    .offset(y: -(44 + 2 * .grid) / 2)
                    .frame(width: g.size.width, height: g.size.height)
                CCVoiceBars(
                    tracks: slot.botAudioTracks,
                    isSpeaking: slot.isSpeaking,
                    tint: CCIdentityColor.color(for: slot.name),
                    showsDebug: config.netReadout,
                    localRoom: slot.name,
                    barWidth: 8,
                    spacing: 6,
                    maxHeight: 44,
                    glow: 0.35
                )
                .padding(.bottom, barsInset)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
    }

    // MARK: - 柱状图

    /// 中间那排柱子。实现在 `CCVoiceBars`，**不再用 SDK 的 `BarAudioVisualizer`**。
    ///
    /// 换掉的原因写在 `CCVoiceBars` 的文档注释里，一句话版本：
    /// 那个组件的柱子高度**只有一个来源**（`AudioProcessor.bands`），
    /// 一帧音频都收不到时它在任何状态下都只能是一排等高的圆点，
    /// 而且不会有任何迹象说明它没收到音频 —— 是个完全静默的失败。
    ///
    /// `isSpeaking` 单独传进去：音频那条路万一是断的，`agentState` 仍然是准的
    /// （这行状态提示一直在变就是证据），可以拿它跑兜底动画。
    private var voiceBars: some View {
        CCVoiceBars(
            tracks: slot.botAudioTracks,
            isSpeaking: slot.isSpeaking,
            tint: CCIdentityColor.color(for: rooms.activeName),
            showsDebug: config.netReadout,
            localRoom: slot.name
        )
    }

}


/// 活脸底下那排小柱子离底边多高。默认 0 ＝ 贴底；`AppView` 按底下有哪些控件给值。
private struct CCFaceBarsBottomInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var ccFaceBarsBottomInset: CGFloat {
        get { self[CCFaceBarsBottomInsetKey.self] }
        set { self[CCFaceBarsBottomInsetKey.self] = newValue }
    }
}
