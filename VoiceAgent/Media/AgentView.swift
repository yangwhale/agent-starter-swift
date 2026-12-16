import LiveKitComponents

/// 中间那块主画面：活脸或者柱子。
///
/// 数字人视频那一支 2026-12-16 随数字人归档删掉了（docs/settings-cleanup-design.md）。
struct AgentView: View {
    /// 这一页的槽位。**显示一律读它的镜像**（见 `CCRoomSlot` 里那段 ⛔）。
    @Environment(CCRoomSlot.self) private var slot
    @Environment(CCRooms.self) private var rooms
    /// 只为「显示网络读数」那个排障开关订阅 —— 它同时控制柱子底下那行帧数。
    private var config: CloseCrabConfig { .shared }

    @Environment(\.namespace) private var namespace
    /// 几何 id 按页分区。**多房间分页时不分区会跨页撞 id**，见 `geoScope` 的注释。
    @Environment(\.geoScope) private var geoScope

    /// 活脸底下那排小柱子离底边多高（由 `AppView` 按开没开文字框给）。
    @Environment(\.ccFaceBarsBottomInset) private var barsInset


    var body: some View {
        ZStack {
            if slot.isConnected {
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
