import SwiftUI

/// 一颗大圆按钮。文案 / 图标 / 色调全走 `CCWatchProtocol.watchLook`（纯函数，有单测），
/// 跟手机说话条同一套阶段（`CCVoiceNotePhase`）：
///
/// - 不能用（手机没连上 / 没有房间）：暗灰 + 一句提示，按了不录
/// - 没按：蓝，「按住说话」
/// - 按下（手指一接触）就变绿「松开发送」并震一下，不等录音机起来（跟手机一致）
/// - 在录：绿，「松开发送」（变绿那一下手表会震）
/// - 发送中：蓝 + 转圈；发出去：绿「已发给 jarvis」；太短 / 失败：橙，下面一行写原因
struct CCWatchTalkView: View {
    let model: CCWatchModel

    private var look: (title: String, hint: String, icon: String, tone: CCVoiceNoteRules.Tone) {
        CCWatchProtocol.watchLook(reachable: model.shownReachable, phonePhase: model.phase,
                                  note: model.note, cancelArmed: model.cancelArmed,
                                  room: model.display(model.note == .sent ? model.sentRoom : model.room))
    }

    private var color: Color {
        switch look.tone {
        case .idle: model.canTalk ? .blue : .gray.opacity(0.35)
        case .warming: .gray
        case .live, .ok, .micOn: .green
        case .busy: .blue
        case .warn: .orange
        case .cancel: .red
        }
    }

    private var spinning: Bool { look.tone == .warming || look.tone == .busy }

    private var avatar: (glyph: String, isCustom: Bool)? {
        CCWatchProtocol.watchAvatar(reachable: model.shownReachable, phonePhase: model.phase,
                                    note: model.note, avatar: model.avatars[model.room],
                                    displayName: model.display(model.room), room: model.room)
    }

    /// 单次触摸的互斥归属：由静止外层容器统一分发，边缘起滑与大圆点绝不同时激活。
    private enum ActiveTouch: Equatable {
        case none
        case edgePending(CCWatchProtocol.WatchEdge)
        case edgeLocked(CCWatchProtocol.WatchEdge)
        case circle
        case ignored
    }

    private static let pageGap: CGFloat = 16
    private static let commitSpring = Animation.interactiveSpring(response: 0.20, dampingFraction: 0.92)
    private static let bounceSpring = Animation.interactiveSpring(response: 0.20, dampingFraction: 0.88)

    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var scenePhase
    @State private var crownDetent = 0
    @FocusState private var crownFocused: Bool
    @State private var pageOffset: CGFloat = 0
    @State private var activeTouch: ActiveTouch = .none
    @GestureState private var gestureAlive = false
    @State private var settle = CCWatchProtocol.PagerSettle()
    /// 仅用于屏蔽翻页松手同一帧落到 askBar 上的误点，不再阻塞下一次翻页手势。
    @State private var suppressAskTapUntil: Date = .distantPast

    private var canPage: Bool {
        model.rooms.count >= 2 && CCWatchProtocol.crownCanSwitch(note: model.note)
    }

    private var isDraggingPage: Bool {
        if case .edgeLocked = activeTouch { return true }
        return false
    }

    var body: some View {
        // 12-08 17:17 退回系统工具栏的四个角位（Chris：自己排的那版把整个上排占了、时间被挤走，
        // 角上的钮也没变大，反而把大按钮压小了）。工具栏角位的好处是时间留在正中间、四颗钮贴着屏幕四角，
        // 不占中间的地方；这次把四颗钮本身做大（44 pt、图标 19 pt），大按钮占满中间。
        NavigationStack {
            // 始终用安全区尺寸算固定直径，把波形和左右竖条叠在外层 ZStack，避免切房间/弹收竖条/录音时圆圈忽大忽小。
            GeometryReader { geo in
                let diameter = CCWatchProtocol.watchCircleDiameter(width: geo.size.width, height: geo.size.height)
                let pageStep = geo.size.width + Self.pageGap
                let edgeWidth = CGFloat(CCWatchProtocol.edgeSwipeWidth(
                    pageWidth: Double(geo.size.width), circleDiameter: Double(diameter)
                ))
                ZStack {
                    if pageOffset > 0,
                       let prev = CCWatchProtocol.neighbor(of: model.room, in: model.rooms, step: -1) {
                        pageContent(roomName: prev, diameter: diameter, isCurrent: false, size: geo.size)
                            .offset(x: -pageStep + pageOffset)
                            .allowsHitTesting(false)
                    }
                    pageContent(roomName: model.room, diameter: diameter, isCurrent: true, size: geo.size)
                        .offset(x: pageOffset)
                    if pageOffset < 0,
                       let next = CCWatchProtocol.neighbor(of: model.room, in: model.rooms, step: 1) {
                        pageContent(roomName: next, diameter: diameter, isCurrent: false, size: geo.size)
                            .offset(x: pageStep + pageOffset)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .simultaneousGesture(pageTouchGesture(
                    size: geo.size, pageStep: pageStep, edgeWidth: edgeWidth, diameter: diameter
                ))
            }
                .onChange(of: gestureAlive) { was, now in
                    // 系统取消手势（通知/捂屏）不会回调 onEnded；这里补清未结束的触摸，防止残留计时器误录。
                    guard was, !now, activeTouch != .none else { return }
                    let mode = activeTouch
                    activeTouch = .none
                    switch mode {
                    case .circle:
                        model.touchUp(silent: true)
                    case .edgePending, .edgeLocked:
                        resetPaging()
                    case .none, .ignored:
                        break
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($crownFocused)
                .digitalCrownRotation(
                    detent: $crownDetent,
                    from: 0,
                    through: CCWatchProtocol.crownSpan - 1,
                    by: 1,
                    sensitivity: .low,
                    isContinuous: true,
                    isHapticFeedbackEnabled: false
                )
                .onChange(of: crownDetent) { old, new in
                    guard !isDraggingPage, old != new else { return }
                    if settle.isSettling { flushSettle() }
                    model.stepRoom(by: CCWatchProtocol.crownStep(from: old, to: new))
                }
                .onChange(of: model.room) { _, _ in
                    if !settle.isSettling, pageOffset != 0 { resetPaging() }
                }
                .onAppear { crownFocused = true }
                .onChange(of: dimmed) { _, isDimmed in
                    if isDimmed { resetPaging() } else { crownFocused = true }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { resetPaging() }
                }
                .onChange(of: canPage) { _, allowed in
                    if !allowed { resetPaging() }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        corner("gobackward.10", "倒退 10 秒", CCWatchProtocol.seekBack)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        corner("goforward.10", "前进 10 秒", CCWatchProtocol.seekFwd)
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        corner("playpause.fill", "暂停 / 继续", CCWatchProtocol.playToggle)
                        Spacer()
                        muteButton
                        Spacer()
                        corner("arrow.counterclockwise", "重播", CCWatchProtocol.replay)
                    }
                }
                .background(
                    LinearGradient(colors: [Color(red: 0.07, green: 0.09, blue: 0.16), .black],
                                   startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                )
        }
        // 抬腕放下（常亮暗屏）时整体压暗，不显示「手机没连上」那种吓人的状态（见 CCWatchModel.shownReachable）。
        .opacity(dimmed ? 0.5 : 1)
    }

    /// 竖长条选项：字一个一个竖着排，玻璃底。左边是第一个（推荐的），右边第二个。
    private func askBar(_ i: Int) -> some View {
        let label = model.askShorts.indices.contains(i) ? model.askShorts[i] : model.askTexts[i]
        return Button {
            guard !isDraggingPage, !settle.isSettling, Date.now >= suppressAskTapUntil else { return }
            model.answer(i)
        } label: {
            VStack(spacing: 1) {
                ForEach(Array(label.prefix(6).enumerated()), id: \.offset) { _, ch in
                    Text(String(ch))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                }
            }
            .foregroundStyle(.white)
            .frame(width: CCWatchProtocol.askBarWidth)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 15).fill(i == 0 ? Color.green.opacity(0.55) : Color.white.opacity(0.18)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: model.askTexts[i]))
    }

    /// 底边正中：静音开关（Chris 2026-12-17 20:39，四角之外只剩这一格空）。
    /// 图标画**现在的状态**：静音中是橙色斜杠喇叭，没静音是白色喇叭；点一下翻过来。
    private var muteButton: some View {
        Button {
            model.toggleMute()
        } label: {
            Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(model.muted ? Color.orange : Color.white)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(Text(verbatim: model.muted ? "已静音，点一下取消静音" : "点一下静音"))
    }

    private func corner(_ symbol: String, _ label: String, _ kind: String) -> some View {
        Button {
            model.remote(kind)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(Text(verbatim: label))
    }

    /// 中间的大按钮：固定直径。待机时用与 iPhone/Mac `CCAvatarTint` 一致的底色（手表深色界面取 dark 档）
    /// 并只放一个放大的 emoji / 首字；非待机时保留原来的状态色、波形与状态提示。
    private var recording: Bool { model.note == .recording }

    @ViewBuilder
    private func pageContent(roomName: String, diameter: CGFloat, isCurrent: Bool, size: CGSize) -> some View {
        ZStack {
            if isCurrent, recording {
                CCWatchWave(levels: model.levels)
                    .frame(width: size.width, height: 40)
                    .transition(.opacity)
            }
            if isCurrent {
                talkButton(diameter: diameter)
            } else {
                circleVisual(roomName: roomName, diameter: diameter, isCurrent: false)
            }
            if isCurrent, model.askTexts.count >= 2 {
                HStack(spacing: 0) {
                    askBar(0)
                    Spacer(minLength: 0)
                    askBar(1)
                }
                .padding(.horizontal, 2)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func pageTouchGesture(size: CGSize, pageStep: CGFloat, edgeWidth: CGFloat, diameter: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($gestureAlive) { _, state, _ in
                state = true
            }
            .onChanged { v in
                if activeTouch == .none {
                    switch CCWatchProtocol.classifyTouch(
                        x: Double(v.startLocation.x),
                        y: Double(v.startLocation.y),
                        pageWidth: Double(size.width),
                        pageHeight: Double(size.height),
                        edgeWidth: Double(edgeWidth),
                        circleDiameter: Double(diameter)
                    ) {
                    case let .edge(edge):
                        // 上一次翻页/回弹还在播时立刻无动画收尾到位，直接接上这次连续滑。
                        flushSettle()
                        model.cancelPendingHold()
                        activeTouch = canPage ? .edgePending(edge) : .ignored
                    case .circle:
                        flushSettle()
                        activeTouch = .circle
                        model.touchDown()
                    case .none:
                        activeTouch = .ignored
                    }
                }

                switch activeTouch {
                case .none, .ignored:
                    return
                case .circle:
                    model.touchMove(dx: Double(v.translation.width), dy: Double(v.translation.height))
                case let .edgePending(edge):
                    guard canPage else {
                        activeTouch = .ignored
                        return
                    }
                    guard let locked = CCWatchProtocol.edgeSwipeShouldLock(
                        edge: edge,
                        dx: Double(v.translation.width),
                        dy: Double(v.translation.height)
                    ) else { return }
                    if locked {
                        model.cancelPendingHold()
                        activeTouch = .edgeLocked(edge)
                        pageOffset = clampedOffset(v.translation.width, edge: edge, pageStep: pageStep)
                    } else {
                        activeTouch = .ignored
                    }
                case let .edgeLocked(edge):
                    guard canPage else {
                        resetPaging()
                        return
                    }
                    pageOffset = clampedOffset(v.translation.width, edge: edge, pageStep: pageStep)
                }
            }
            .onEnded { v in
                let mode = activeTouch
                activeTouch = .none
                switch mode {
                case .circle:
                    model.touchUp()
                case .none, .ignored, .edgePending:
                    break
                case let .edgeLocked(edge):
                    suppressAskTapUntil = .now.addingTimeInterval(0.05)
                    guard canPage else {
                        resetPaging()
                        return
                    }
                    let target = CCWatchProtocol.pageSwipeTarget(
                        edge: edge,
                        offset: Double(pageOffset),
                        predictedOffset: Double(v.predictedEndTranslation.width),
                        pageWidth: Double(pageStep)
                    )
                    let nextRoom: String? = (target != 0)
                        ? CCWatchProtocol.neighbor(of: model.room, in: model.rooms, step: target)
                            .flatMap { $0 == model.room ? nil : $0 }
                        : nil
                    let token = settle.begin(targetRoom: nextRoom)
                    let finalOffset: CGFloat = nextRoom != nil ? (target == 1 ? -pageStep : pageStep) : 0
                    let spring = nextRoom != nil ? Self.commitSpring : Self.bounceSpring
                    withAnimation(spring, completionCriteria: .logicallyComplete) {
                        pageOffset = finalOffset
                    } completion: {
                        let done = settle.complete(token: token)
                        guard done.applied else { return }
                        var tx = Transaction(animation: nil)
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            if let room = done.targetRoom {
                                model.switchRoom(to: room)
                            }
                            pageOffset = 0
                        }
                    }
                }
            }
    }

    private func flushSettle() {
        let result = settle.flush()
        guard result.flushed else { return }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            if let room = result.targetRoom {
                model.switchRoom(to: room)
            }
            pageOffset = 0
        }
    }

    private func clampedOffset(_ raw: CGFloat, edge: CCWatchProtocol.WatchEdge, pageStep: CGFloat) -> CGFloat {
        switch edge {
        case .leading: min(pageStep, max(0, raw))
        case .trailing: max(-pageStep, min(0, raw))
        }
    }

    private func resetPaging() {
        settle.cancel()
        if case .edgePending = activeTouch { activeTouch = gestureAlive ? .ignored : .none }
        if case .edgeLocked = activeTouch { activeTouch = gestureAlive ? .ignored : .none }
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            pageOffset = 0
        }
    }

    private func talkButton(diameter: CGFloat) -> some View {
        circleVisual(roomName: model.room, diameter: diameter, isCurrent: true)
            .sensoryFeedback(.impact, trigger: model.pressing) { _, now in !now }
    }

    private func circleVisual(roomName: String, diameter: CGFloat, isCurrent: Bool) -> some View {
        let badge = isCurrent
            ? avatar
            : CCWatchProtocol.watchAvatar(reachable: model.shownReachable, phonePhase: model.phase,
                                          note: .idle, avatar: model.avatars[roomName],
                                          displayName: model.display(roomName), room: roomName)
        let activeLook = isCurrent
            ? look
            : CCWatchProtocol.watchLook(reachable: model.shownReachable, phonePhase: model.phase,
                                        note: .idle, room: model.display(roomName))
        let activeColor: Color = isCurrent ? color : (model.canTalk ? .blue : .gray.opacity(0.35))
        let activeSpinning = isCurrent && spinning
        let isPressed = isCurrent && model.pressing
        // watchOS 始终深色底，取 CCAvatarTint 的 dark 档满不透明度，避免亮粉/浅黄在黑底上刺眼且不被 0.5 渐变压黑。
        let idleTint = badge != nil ? Self.hexColor(CCWatchProtocol.avatarTint(for: roomName).dark) : nil
        let glow = idleTint ?? activeColor

        return ZStack {
            if let idleTint {
                Circle().fill(idleTint)
            } else {
                Circle()
                    .fill(
                        RadialGradient(colors: [activeColor.opacity(0.95), activeColor.opacity(0.72), activeColor.opacity(0.5)],
                                       center: UnitPoint(x: 0.5, y: 0.28), startRadius: 4, endRadius: diameter * 0.58)
                    )
            }
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: idleTint != nil
                            ? [.white.opacity(0.35), .white.opacity(0.10)]
                            : [.white.opacity(0.6), .white.opacity(0.05)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1.5
                )
            if let badge {
                Text(verbatim: badge.glyph)
                    .font(.system(size: (diameter * (badge.isCustom ? 0.58 : 0.52)).rounded(),
                                  weight: badge.isCustom ? .regular : .bold,
                                  design: .rounded))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: diameter * 0.78, height: diameter * 0.78)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .accessibilityLabel(Text(verbatim: "\(model.display(roomName))，按住说话"))
            } else {
                VStack(spacing: 2) {
                    if activeSpinning {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: activeLook.icon)
                            .font(.system(size: 24, weight: .semibold))
                    }
                    Text(activeLook.title)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if isCurrent, recording, let t0 = model.recordStartedAt {
                        // 录音计时，跟语音备忘录一样精确到十分之一秒。
                        TimelineView(.periodic(from: t0, by: 0.1)) { ctx in
                            Text(verbatim: Self.clock(ctx.date.timeIntervalSince(t0)))
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .monospacedDigit()
                        }
                    } else {
                        Text(activeLook.hint)
                            .font(.system(size: 10, design: .rounded))
                            .opacity(0.8)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                .padding(.horizontal, 10)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .shadow(color: glow.opacity(isPressed ? 0.35 : (idleTint != nil ? 0.55 : 0.65)),
                radius: isPressed ? 6 : (idleTint != nil ? 10 : 14))
        .scaleEffect(isPressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.12), value: isPressed)
    }

    private static func hexColor(_ hex: UInt32) -> Color {
        Color(.sRGB,
              red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }

    private static func clock(_ t: TimeInterval) -> String {
        let s = max(0, t)
        return String(format: "%02d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }
}

/// 录音电平波形：按钮左右各画一半，最新的电平在最外侧，越往里越旧（声音从两边往按钮里流）。
struct CCWatchWave: View {
    let levels: [Float]

    var body: some View {
        Canvas { ctx, size in
            let n = 40   // 跟 CCWatchModel.levelCount 一致（Canvas 渲染闭包里不碰 MainActor 的静态量）
            let half = size.width / 2
            let step = half / CGFloat(n)
            let barW = max(1.5, step * 0.55)
            let mid = size.height / 2
            let padded = Array(repeating: Float(0), count: max(0, n - levels.count)) + levels.suffix(n)
            for (i, v) in padded.enumerated() {
                let h = max(2, CGFloat(v) * size.height)
                // i 越大越新：放在离中心越远的地方
                let offset = CGFloat(i) * step + step / 2
                for x in [half - offset, half + offset] {
                    let r = CGRect(x: x - barW / 2, y: mid - h / 2, width: barW, height: h)
                    ctx.fill(Path(roundedRect: r, cornerRadius: barW / 2), with: .color(.red.opacity(0.9)))
                }
            }
        }
    }
}
