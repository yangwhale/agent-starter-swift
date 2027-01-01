import SwiftUI

/// 新聊天页（`CCChatPipeline` 开着时 `AppView.chatStack` 用它）：iOS 是 UIKit 列表（输入栏由列表托管、钉在键盘上），
/// Mac 本期是 SwiftUI 列表接同一个仓库（设计稿 §4.3「Mac」，S5–S7 本期豁免）。点引用跳回原消息也在这里接：
/// 只按 id 找（G3），本机没有就弹小页，列表不动。
struct CCChatPage<Composer: View>: View {
    let slot: CCRoomSlot
    /// 输入栏那块要整个换掉的时机（见 `CCChatTimelineView.composerKey`）。
    var composerKey: AnyHashable = 0
    /// 讲课画板分屏时自动滚向当前正在播放的行 id（`ccr-<fid>`）；普通聊天页为 nil。
    var followPlayingLineID: String? = nil
    /// 作为讲课画板内嵌副实例时置 true（iOS 上卸载时恢复主聊天列表的 `onArrival`）。
    var embeddedInStage: Bool = false
    @ViewBuilder let composer: () -> Composer
    @State private var missing: CCQuoteSheetItem?

    var body: some View {
        Group {
            #if os(iOS)
                CCChatTimelineView(slot: slot, composerKey: composerKey,
                                   followPlayingLineID: followPlayingLineID,
                                   embeddedInStage: embeddedInStage,
                                   composer: composer)
                    .ignoresSafeArea(.keyboard)
            #else
                VStack(spacing: 0) {
                    CCChatListMac(slot: slot, followPlayingLineID: followPlayingLineID,
                                  embeddedInStage: embeddedInStage)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    composer()
                }
            #endif
        }
        .onChange(of: slot.quoteJump) { _, q in
            guard let q else { return }
            slot.quoteJump = nil
            #if os(iOS)
                if !q.id.isEmpty, CCChatListRegistry.controller(slot.name)?.jump(to: q.id) == true { return }
            #else
                if !q.id.isEmpty, slot.feed.store.item(q.id) != nil {
                    slot.feed.macJump = q.id
                    return
                }
            #endif
            missing = CCQuoteSheetItem(quote: q)
        }
        .sheet(item: $missing) { item in
            CCQuoteMissingSheet(slot: slot, quote: item.quote)
        }
        .overlay(alignment: .top) {
            if let toast = slot.lectureToast {
                Text(verbatim: toast)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.82)))
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: slot.lectureToast)
        #if os(macOS)
            .sheet(item: Bindable(slot.uiStore).activeConfirmSheet) { item in
                CCUIConfirmSheet(slot: slot, item: item)
            }
        #endif
    }
}

#if os(macOS)
    private struct CCUIConfirmSheet: View {
        let slot: CCRoomSlot
        let item: CCUISurfaceStore.ConfirmSheetItem

        var body: some View {
            let store = slot.uiStore
            let _ = store.revision
            let submitting = store.isSubmitting(item.surfaceID)
            VStack(alignment: .leading, spacing: 12) {
                if let vm = store.surface(for: item.surfaceID), vm.rootNode != nil {
                    Surface(
                        viewModel: vm,
                        catalogs: CCA2UICatalogs.all
                    )
                    .ccA2UIStyling(slot: slot)
                    .id(ObjectIdentifier(vm))
                    .disabled(submitting)
                    .opacity(submitting ? 0.65 : 1.0)
                }
                if let status = store.actionStatus[item.surfaceID] {
                    HStack(spacing: 6) {
                        if case .submitting = status {
                            ProgressView().controlSize(.small)
                            Text(verbatim: "正在提交…").font(.system(size: 12)).foregroundStyle(.secondary)
                        } else if case .failed(let msg) = status {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(.red)
                            Text(verbatim: msg).font(.system(size: 12)).foregroundStyle(.red)
                        } else if case .submitted(let msg) = status {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
                            Text(verbatim: msg).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(20)
            .frame(minWidth: 420, idealWidth: 460)
        }
    }
#endif

#if os(macOS)
    import A2UICore
    import A2UISwiftUI
    import AppKit
    import BasicCatalogSwiftUI

    /// 只给卡片行（`cck-`）记位置；行 id 不变，所以这个分支不会换来换去。
    private struct CCCardFrameReader: ViewModifier {
        let id: String
        let box: CCCardFrames
        let onVisible: (String) -> Void

        @ViewBuilder
        func body(content: Content) -> some View {
            if id.hasPrefix("cck-") {
                content
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { f in
                        box.frames[id] = f
                        if box.shows(id) { onVisible(id) }
                    }
                    .onDisappear { box.frames[id] = nil }
            } else {
                content
            }
        }
    }

    private final class CCScrollStateBox {
        var state = CCMacChatScrollState()
    }

    private final class CCCardFrames {
        var frames: [String: CGRect] = [:]
        var height: CGFloat = 0

        /// 整张都在可见区里；比可见区还高的，卡顶在就算。
        func shows(_ id: String) -> Bool {
            guard let f = frames[id], height > 0 else { return false }
            return f.minY >= -1 && (f.maxY <= height + 1 || (f.height > height && f.minY < height / 3))
        }
    }

    /// Mac 本期的列表：SwiftUI 懒列表、底部锚点，数据只读仓库（每一行一个 id、按 oseq 排）。
    /// 往上翻着时新消息会把内容往上推（SwiftUI 列表挡不住，S5–S7 本期豁免，第二期换 `NSCollectionView`）。
    struct CCChatListMac: View {
        let slot: CCRoomSlot
        var followPlayingLineID: String? = nil
        var embeddedInStage: Bool = false
        @State private var flash: String?
        @State private var pendingFollowID: String?
        @State private var userPausedFollow = false
        @State private var followVerifyTask: Task<Void, Never>?
        /// 滚动状态每帧都在变：放引用盒子里、不参与观察，不然每滚一帧整张列表（几百行数据）重算一遍。
        /// 界面要用的只有下面这个开关，变了才写。
        @State private var scrollBox = CCScrollStateBox()
        @State private var showsJump = false
        /// 引用类型、不参与观察：开始 / 停止滚动不会触发整张列表 `body` 重算。
        @State private var scrollGuard = CCMacScrollGuard()
        /// 卡片行此刻在可见区里的位置（只记卡片）。引用类型、不参与观察。
        @State private var cardFrames = CCCardFrames()
        /// 往上翻着时新到的卡：底部「新图 ↓」提示。
        @State private var newCard: CCUISurfaceStore.Arrival?
        @State private var lastSeenLocal = 0
        @State private var jumpToken = 0
        @State private var scrollEpoch = 0
        @State private var cardJump: CCUISurfaceStore.Arrival?
        /// 右键浮层（含表情浮条）：跟老界面一样挂在整个聊天区上（SwiftUI 列表，坐标系连得上）。
        @State private var menuHost = CCMessageMenuHost()
        @State private var demoAutoLoadedRoom: String?
        @State private var snapshotCaptured = false

        private var scrollState: CCMacChatScrollState {
            get { scrollBox.state }
            nonmutating set {
                scrollBox.state = newValue
                if showsJump != newValue.showsJumpButton { showsJump = newValue.showsJumpButton }
                if newValue.following, newCard != nil { newCard = nil }
            }
        }

        private static let bottomAnchorID = "__cc_mac_chat_bottom__"

        var body: some View {
            let feed = slot.feed
            _ = feed.revision
            // 行的值本身进 ForEach 数据（`CCChatDisplayRow`）：只改状态的那一行也会重画（Chris 12-17 15:46）
            let rows = feed.store.displayRows(stageOnly: embeddedInStage)
            let lastRow = rows.last
            // 「处理中」卡片是最后一行（12-19 22:02）：消息都排完再拼它，一轮里先到的回复自然在它上面
            let working = CCWorkingRow.shows(slot.botStatus)
            let hasRows = !rows.isEmpty || working
            let tailRowID = working ? CCChatListRules.workingRowID : lastRow?.id
            let tailID = tailRowID ?? Self.bottomAnchorID
            // GeometryReader 在首帧即提供真实宽度（避免 width=0 时气泡先按 730pt 上限排再收窄导致估高骤跳）；
            // LazyVStack 直接作为 ScrollView 子视图（不套外层 VStack），避免 macOS 27.3.1 把已物化行留在视口上方。
            return GeometryReader { geo in
                let width = geo.size.width
                if width > 0 {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { idx, r in
                                    let prevSender: String? = idx > 0 ? rows[idx - 1].item.side.rawValue : nil
                                    let gap = CCChatListRules.rowSpacing(
                                        previousSender: prevSender,
                                        currentSender: r.item.side.rawValue,
                                        showsTime: r.showTime
                                    )
                                    CCChatRowView(item: r.item, slot: slot, chatWidth: width,
                                                  showTime: r.showTime, flash: flash == r.id)
                                        .modifier(CCCardFrameReader(id: r.id, box: cardFrames, onVisible: cardBecameVisible))
                                        .padding(.top, CGFloat(gap))
                                        .id(r.id)
                                        .background(CCMacScrollGuard.RowMarker(owner: scrollGuard))
                                        .onAppear { scrollGuard.rowAppeared(r.id) }
                                        .onDisappear { scrollGuard.rowDisappeared(r.id) }
                                }
                                if working {
                                    let workingGap = CCChatListRules.rowSpacing(
                                        previousSender: rows.last?.item.side.rawValue,
                                        currentSender: CCChatItem.Side.bot.rawValue,
                                        showsTime: false
                                    )
                                    CCWorkingRow(slot: slot, chatWidth: width)
                                        .padding(.top, CGFloat(workingGap))
                                        .id(CCChatListRules.workingRowID)
                                        .background(CCMacScrollGuard.RowMarker(owner: scrollGuard))
                                        .onAppear { scrollGuard.rowAppeared(CCChatListRules.workingRowID) }
                                        .onDisappear { scrollGuard.rowDisappeared(CCChatListRules.workingRowID) }
                                }
                                Color.clear
                                    .frame(height: 2 * .grid + CCHitRules.listBottomGap)
                                    .id(Self.bottomAnchorID)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 2 * .grid)
                            .background(CCMacScrollGuard.Probe(owner: scrollGuard))
                        }
                        .defaultScrollAnchor(.bottom)
                        // 内容 / 可视区变大变小（最后一行多出「已取消 · 重发 · 删除」、卡片这一行出现消失、输入栏变高）时也按底部对齐
                        .defaultScrollAnchor(.bottom, for: .sizeChanges)
                        .onScrollGeometryChange(for: CCMacChatScrollState.Geometry.self) { g in
                            CCMacChatScrollState.Geometry(
                                offsetY: Double(g.contentOffset.y),
                                contentHeight: Double(g.contentSize.height),
                                containerHeight: Double(g.containerSize.height),
                                containerWidth: Double(g.containerSize.width),
                                insetTop: Double(g.contentInsets.top),
                                insetBottom: Double(g.contentInsets.bottom)
                            )
                        } action: { old, new in
                            cardFrames.height = CGFloat(new.containerHeight)
                            let now = ProcessInfo.processInfo.systemUptime
                            if scrollState.geometryChanged(old: old, new: new, userScrolling: scrollGuard.userScrolling, now: now) == .scrollToBottom {
                                // 离底超过底部留白时先由 SwiftUI 滚到最后一行唤醒 LazyVStack，余下几像素交由 scrollGuard 贴死底部，避免与 24pt 留白互相拉扯。
                                if new.distanceFromBottom > CCChatListRules.snapZone {
                                    proxy.scrollTo(tailID, anchor: .bottom)
                                }
                                scrollGuard.check()
                            }
                        }
                        .onChange(of: width) { _, newW in
                            guard newW > 0 else { return }
                            let now = ProcessInfo.processInfo.systemUptime
                            scrollState.beginWidthTransition(until: now + CCMacChatScrollState.widthSettleDuration)
                            scrollGuard.resetHardRecover()
                            if scrollState.following, !scrollState.pinnedToCard {
                                proxy.scrollTo(tailID, anchor: .bottom)
                            }
                            scrollGuard.check()
                        }
                        .onScrollPhaseChange { _, phase in
                            let wasUser = scrollGuard.userScrolling
                            scrollGuard.userScrolling = (phase == .interacting || phase == .decelerating)
                            if phase == .interacting {
                                userPausedFollow = true
                                followVerifyTask?.cancel()
                                followVerifyTask = nil
                            }
                            if phase == .idle {
                                if wasUser, scrollState.following { userPausedFollow = false }
                                scrollGuard.check()
                            }
                            if phase != .idle {
                                menuHost.dismiss()
                                CCBubbleSelection.clearActive()
                            }
                        }
                        .onChange(of: lastRow?.id) { _, id in
                            guard id != nil else { return }
                            let local = lastRow?.item.local ?? 0
                            let isLocalSend = local > lastSeenLocal
                            if isLocalSend {
                                lastSeenLocal = local
                                userPausedFollow = false
                            }
                            if scrollState.tailChanged(isLocalSend: isLocalSend, isNotice: lastRow?.item.isNotice ?? false) == .scrollToBottom {
                                scrollState.beginWidthTransition(until: ProcessInfo.processInfo.systemUptime + CCMacChatScrollState.widthSettleDuration)
                                proxy.scrollTo(tailID, anchor: .bottom)
                                scrollGuard.check()
                                if !isLocalSend, let a = slot.uiStore.arrival, a.isFresh, a.line != id { Task { await cardArrived(a, proxy) } }
                            }
                        }
                        // 卡片这一行出现 / 消失 ＝ 列表尾部换了一行，跟别人发来的新消息同一条规则：贴底就跟、读历史不拉回
                        .onChange(of: working) { _, _ in
                            if scrollState.tailChanged(isLocalSend: false, isNotice: true) == .scrollToBottom {
                                scrollState.beginWidthTransition(until: ProcessInfo.processInfo.systemUptime + CCMacChatScrollState.widthSettleDuration)
                                proxy.scrollTo(tailID, anchor: .bottom)
                                scrollGuard.check()
                            }
                        }
                        .onChange(of: tailID) { _, _ in
                            scrollGuard.hasRows = hasRows
                            scrollGuard.onBlankRecover = {
                                if let id = tailRowID { proxy.scrollTo(id, anchor: .bottom) }
                            }
                            if hasRows, scrollState.following, !scrollState.pinnedToCard { scrollGuard.check() }
                            if let pid = pendingFollowID, slot.feed.store.item(pid) != nil, !userPausedFollow, !scrollGuard.userScrolling {
                                pendingFollowID = nil
                                scrollToFollow(pid, isTail: pid == lastRow?.id, tailID: tailID, animated: true, proxy: proxy)
                            }
                        }
                        .onChange(of: slot.uiStore.arrival) { _, a in
                            guard let a else { return }
                            Task { await cardArrived(a, proxy) }
                        }
                        .onChange(of: slot.name) { _, _ in
                            newCard = nil
                            userPausedFollow = false
                            pendingFollowID = nil
                            followVerifyTask?.cancel()
                            followVerifyTask = nil
                            scrollState.resetForRoomSwitch()
                            scrollState.beginWidthTransition(until: ProcessInfo.processInfo.systemUptime + CCMacChatScrollState.widthSettleDuration)
                            scrollGuard.resetVisible()
                            scrollGuard.resetHardRecover()
                            scrollGuard.hasRows = hasRows
                            scrollGuard.onBlankRecover = {
                                if let id = tailRowID { proxy.scrollTo(id, anchor: .bottom) }
                            }
                            lastSeenLocal = rows.map(\.item.local).max() ?? 0
                            proxy.scrollTo(tailID, anchor: .bottom)
                            scrollGuard.check()
                        }
                        .onChange(of: jumpToken) { _, _ in
                            userPausedFollow = false
                            followVerifyTask?.cancel()
                            followVerifyTask = nil
                            if scrollState.jumpToBottom() == .scrollToBottom {
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(tailID, anchor: .bottom)
                                }
                                scrollGuard.check()
                            }
                        }
                        .onAppear {
                            let box = scrollBox
                            let roomName = slot.name
                            scrollGuard.resetVisible()
                            scrollGuard.follows = { box.state.following && !box.state.pinnedToCard }
                            scrollGuard.hasRows = hasRows
                            scrollGuard.diagLog = { CCDiagLog.shared.write("CCMacScroll", "\(roomName) \($0)") }
                            scrollGuard.onBlankRecover = {
                                if let id = tailRowID { proxy.scrollTo(id, anchor: .bottom) }
                            }
                            scrollGuard.onHardRecover = {
                                scrollEpoch &+= 1
                            }
                            scrollGuard.onUserScroll = {
                                userPausedFollow = true
                                followVerifyTask?.cancel()
                                followVerifyTask = nil
                            }
                            scrollGuard.onLiveScrollEnd = {
                                if box.state.following { userPausedFollow = false }
                            }
                            lastSeenLocal = rows.map(\.item.local).max() ?? 0
                            if UserDefaults.standard.bool(forKey: "ccA2UIDemo"), demoAutoLoadedRoom != slot.name {
                                demoAutoLoadedRoom = slot.name
                                slot.uiStore.loadDemoCards(into: slot.feed)
                            }
                            scrollState.beginWidthTransition(until: ProcessInfo.processInfo.systemUptime + CCMacChatScrollState.widthSettleDuration)
                            if let fid = followPlayingLineID {
                                if slot.feed.store.item(fid) != nil {
                                    scrollToFollow(fid, isTail: fid == lastRow?.id, tailID: tailID, animated: false, proxy: proxy)
                                } else {
                                    pendingFollowID = fid
                                    proxy.scrollTo(tailID, anchor: .bottom)
                                }
                            } else {
                                proxy.scrollTo(tailID, anchor: .bottom)
                            }
                            scrollGuard.check()
                            captureDemoSnapshotsIfRequested()
                        }
                        .onDisappear {
                            followVerifyTask?.cancel()
                            followVerifyTask = nil
                        }
                        .onChange(of: followPlayingLineID) { _, id in
                            guard let id else {
                                pendingFollowID = nil
                                followVerifyTask?.cancel()
                                followVerifyTask = nil
                                return
                            }
                            guard !userPausedFollow, !scrollGuard.userScrolling else { pendingFollowID = nil; return }
                            guard slot.feed.store.item(id) != nil else { pendingFollowID = id; return }
                            pendingFollowID = nil
                            scrollToFollow(id, isTail: id == lastRow?.id, tailID: tailID, animated: true, proxy: proxy)
                        }
                        .onChange(of: cardJump) { _, a in
                            guard let a else { return }
                            cardJump = nil
                            newCard = nil
                            show(a, proxy)
                        }
                        .onChange(of: feed.macJump) { _, id in
                            guard let id else { return }
                            feed.macJump = nil
                            scrollState.jumpToMessage()
                            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                            flash = id
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(900))
                                if flash == id { flash = nil }
                            }
                        }
                    }
                    .id(scrollEpoch)
                }
            }
            .overlay(alignment: .bottom) {
                if let a = newCard {
                    Button { cardJump = a } label: {
                        Text(verbatim: "\(a.hint) ↓")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(Capsule().fill(CCA2UIPalette.brandBlue))
                            .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cc.newCard")
                    .padding(.bottom, 14)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showsJump {
                    Button {
                        jumpToken += 1
                    } label: {
                        Image(systemName: "chevron.down.2")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(CCMacLook.icon)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(CCMacLook.composer))
                            .overlay(Circle().strokeBorder(CCMacLook.composerBorder, lineWidth: 1))
                            .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help(Text(verbatim: "回到最新"))
                    .accessibilityLabel(Text(verbatim: "回到最新"))
                    .accessibilityIdentifier("cc.toBottom")
                    .padding(.trailing, 14)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                }
            }
            .environment(\.ccMessageMenuHost, menuHost)
            .coordinateSpace(.named(CCMessageMenuHost.space))
            .overlay { CCMessageMenuOverlay(host: menuHost) }
        }

        /// 分屏跟播滚动：尾部行切回贴底跟随并触发 `scrollGuard` 盯到底，非尾部行按底边对齐确保整段完整露出，
        /// 并在 LazyVStack 补量后二次校正；期间若用户手动滚动立刻停手。
        private func scrollToFollow(_ id: String, isTail: Bool, tailID: String, animated: Bool, proxy: ScrollViewProxy) {
            followVerifyTask?.cancel()
            followVerifyTask = nil
            if isTail {
                _ = scrollState.jumpToBottom()
                scrollState.beginWidthTransition(until: ProcessInfo.processInfo.systemUptime + CCMacChatScrollState.widthSettleDuration)
                if animated {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(tailID, anchor: .bottom) }
                } else {
                    proxy.scrollTo(tailID, anchor: .bottom)
                }
                scrollGuard.check()
                followVerifyTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled, !userPausedFollow, !scrollGuard.userScrolling, scrollState.following else { return }
                    proxy.scrollTo(tailID, anchor: .bottom)
                    scrollGuard.check()
                }
            } else {
                scrollState.jumpToMessage()
                if animated {
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .bottom) }
                } else {
                    proxy.scrollTo(id, anchor: .bottom)
                }
                followVerifyTask = Task { @MainActor in
                    for ms in [180, 320] {
                        try? await Task.sleep(for: .milliseconds(ms))
                        guard !Task.isCancelled, !userPausedFollow, !scrollGuard.userScrolling, followPlayingLineID == id else { return }
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                }
            }
        }

        /// 一张卡实时到了：跟着看就让它露出来、描边闪一下；往上翻着看历史就只提示，不抢滚动。
        private func cardArrived(_ a: CCUISurfaceStore.Arrival, _ proxy: ScrollViewProxy) async {
            // 画板内嵌聊天栏已在画板侧展示 show 卡，且仅展示通过 isShownInLectureStage 的卡片（如 ask_form），其余不置顶不弹窗。
            if embeddedInStage {
                guard !a.isShow, slot.feed.store.item(a.line)?.isShownInLectureStage == true else { return }
            }
            guard scrollState.following else {
                newCard = a
                return
            }
            // 等这一行排好（在最底下的话，贴底跟随已经把它带出来了）
            try? await Task.sleep(for: .milliseconds(120))
            guard scrollState.following, slot.uiStore.arrival == a else { return }
            if cardFrames.shows(a.line) { slot.uiStore.highlight(a.surfaceID) } else { show(a, proxy) }
        }

        private func show(_ a: CCUISurfaceStore.Arrival, _ proxy: ScrollViewProxy) {
            scrollState.pinToCard()
            // 卡片靠顶，讲它的那段文字接在下面
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(a.line, anchor: .top) }
            slot.uiStore.highlight(a.surfaceID)
            // 离得远时那一带的行高是估的，第一下可能停偏；到了再核对两次
            Task {
                for wait in [350, 300] {
                    try? await Task.sleep(for: .milliseconds(wait))
                    guard scrollState.pinnedToCard, slot.uiStore.highlighted == a.surfaceID, !cardFrames.shows(a.line) else { return }
                    proxy.scrollTo(a.line, anchor: .top)
                }
            }
        }

        private func cardBecameVisible(_ id: String) {
            if newCard?.line == id { newCard = nil }
        }

        private func captureDemoSnapshotsIfRequested() {
            guard !snapshotCaptured,
                  let folderName = UserDefaults.standard.string(forKey: "ccA2UISnapshot"),
                  !folderName.isEmpty else { return }
            snapshotCaptured = true
            let store = slot.uiStore
            let feed = slot.feed
            Task { @MainActor in
                if !store.hasDemoCards(in: feed) {
                    store.loadDemoCards(into: feed)
                }
                try? await Task.sleep(for: .milliseconds(1600))
                guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
                let outDir = docs.appendingPathComponent(folderName, isDirectory: true)
                try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

                if let win = NSApp.windows.first(where: { $0.isVisible }) ?? NSApp.windows.first,
                   let contentView = win.contentView {
                    let bounds = contentView.bounds
                    if let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) {
                        contentView.cacheDisplay(in: bounds, to: rep)
                        if let png = rep.representation(using: .png, properties: [:]) {
                            try? png.write(to: outDir.appendingPathComponent("mac-chat-window.png"))
                        }
                    }
                }

                for (sid, filename) in [
                    (CCUIMockCards.choiceSurfaceID, "mac-card-choice.png"),
                    (CCUIMockCards.confirmSurfaceID, "mac-card-confirm.png"),
                ] {
                    if let vm = store.surface(for: sid) {
                        let cardView = Surface(viewModel: vm, catalogs: CCA2UICatalogs.all)
                            .frame(width: 480, alignment: .leading)
                            .padding(16)
                            .background(Color(nsColor: .windowBackgroundColor))
                        let host = NSHostingView(rootView: cardView)
                        host.layoutSubtreeIfNeeded()
                        let fit = host.fittingSize
                        let w = max(fit.width, 512)
                        let h = max(fit.height, 120)
                        host.frame = NSRect(x: 0, y: 0, width: w, height: h)
                        host.layoutSubtreeIfNeeded()
                        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: rep)
                            if let png = rep.representation(using: .png, properties: [:]) {
                                try? png.write(to: outDir.appendingPathComponent(filename))
                            }
                        }
                    }
                }
            }
        }
    }
#endif

/// 「处理中」卡片（新聊天页）：**列表的最后一行**，跟消息一起滚（Chris 12-19 22:02：「它本身就是蹦出来的一条序列里的消息，
/// 我滚动的时候它也得跟着大家一块滚动……活生生钉死 1/5 的屏幕空间赖着不走」）。行 id 是 `CCChatListRules.workingRowID`，
/// 不进仓库；列表在提交时拼在最后（`CCChatListRules.rowIDs`），一轮里先到的回复插在它上面，卡片消失时回复正好是最后一条。
///
/// 画法跟 bot 回复那一行一样：左边**同一个头像**（`CCChatRowView.botAvatarView`，同尺寸、同边距、同间距），
/// 卡片左边缘跟 bot 气泡对齐，左上角一个标题条颜色的小三角指向头像。卡片宽固定取气泡最大宽、高度从出现起固定
/// （`CCWorkingCardRules`，12-19 21:35）——在列表里换步骤时这一行不变高，上面的消息不跳。
/// 能拿到这一轮的日志 id 时整张可点，进步骤详情页（同老界面）；长按 / 右键「停止这一轮」。
struct CCWorkingRow: View {
    let slot: CCRoomSlot
    /// 聊天区宽度（含左右边距），跟 `CCChatRowView.chatWidth` 同一个数：卡片宽按它算。
    let chatWidth: CGFloat
    @Environment(\.ccOpenSteps) private var openSteps
    @Environment(\.ccWide) private var wide
    /// 长按 / 右键选了「停止这一轮」：卡片先显示「正在停止…」，服务端确认后随 `cc.status` 变空闲消失。
    @State private var stopping = false
    /// 停止失败 / 当时没有在跑的一轮：盖在卡片底部一行红字，几秒后消失。**盖在卡片上、不另占一行**：
    /// 卡片是列表的一行，行高只量一次，多出一行字会撑破格子。
    @State private var stopNote: String?

    /// 卡片这一行在不在（列表拼行时问它，见 `CCChatListRules.rowIDs`）。
    static func shows(_ st: CCBotStatus) -> Bool { st.snap?.on == true }

    /// 卡片宽：**跟 bot 回复气泡同一个函数**（Chris 12-19 21:47「宽度大家都一样」）。气泡是内容短就收窄，
    /// 卡片流水一直在变、跟着收会来回抖，所以固定取最大宽；窗口变窄时跟气泡一起变窄。
    private var cardWidth: CGFloat { CCChatRowView.bubbleOuterMax(chatWidth: chatWidth, wide: wide) }

    var body: some View {
        HStack(alignment: .top, spacing: CCChatRowView.avatarGap) {
            CCChatRowView.botAvatarView(room: slot.name)
            cardBlock
                // 宽度还没量到（0 或 ∞）就让它自己撑，量到以后固定
                .frame(width: cardWidth.isFinite && cardWidth > 0 ? cardWidth : nil)
            Spacer(minLength: CCChatRowView.trailingGap)
        }
        .padding(.horizontal, CCChatRowView.sideInset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cc.row.working")
    }

    @ViewBuilder
    private var cardBlock: some View {
        let st = slot.botStatus
        let log = st.currentLog.flatMap { $0 == st.snap?.log ? $0 : nil }
        Group {
            if let log, let openSteps {
                Button {
                    openSteps(CCStepsRoute(log: log, sub: "", title: "本轮"))
                } label: {
                    card(openable: true)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(verbatim: "查看这一轮的全部步骤"))
            } else {
                card(openable: false)
            }
        }
        .overlay {
            if stopping {
                RoundedRectangle(cornerRadius: CCWorkingCard.cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(Label("正在停止这一轮…", systemImage: "stop.circle").font(.system(size: 14, weight: .medium)))
                    .accessibilityIdentifier("cc.working.stopping")
            }
        }
        .overlay(alignment: .bottom) {
            if let note = stopNote {
                Text(verbatim: note)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 3 * .grid)
                    .padding(.vertical, .grid)
                    .background(.regularMaterial)
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: CCWorkingCard.cornerRadius,
                                                      bottomTrailingRadius: CCWorkingCard.cornerRadius,
                                                      style: .continuous))
                    .accessibilityIdentifier("cc.working.note")
            }
        }
        // 长按（iOS）/ 右键（Mac）：系统菜单，一项红色「停止这一轮」，写清楚后台任务不受影响
        .contextMenu {
            if slot.feed.serverSupportsStop {
                Button(role: .destructive) { stop() } label: {
                    Label("停止这一轮", systemImage: "stop.circle")
                }
                Text(verbatim: "只停当前正在跑的这一轮，后台任务不受影响")
            } else {
                // 这个 bot 的服务端还没有 cc.turn.stop（caps 里没有 stop）：原来菜单是空的，Mac 右键像没反应
                // （Chris 12-17 16:10 在 hulk 房间，hulk 还是 6c5782a）。给一行灰字说清楚。
                Button {} label: { Label("停止这一轮（这个 bot 的服务端版本太旧，还不支持）", systemImage: "stop.circle") }
                    .disabled(true)
            }
        }
        .accessibilityIdentifier("cc.working")
        .onChange(of: st.snap?.on) { _, on in if on != true { stopping = false } }
    }

    private func stop() {
        guard !stopping else { return }
        stopping = true
        CCHaptics.messageMenu()
        let feed = slot.feed
        Task { @MainActor in
            let r = await feed.stopTurn()
            switch r {
            case .stopped:
                // 卡片随 `cc.status` 变空闲消失；10 秒还没消失就撤掉「正在停止」、提示一句
                try? await Task.sleep(for: .seconds(10))
                if stopping { stopping = false; note("停止指令已发出，bot 还没停下来") }
            case .idle:
                stopping = false
                note("当前没有正在跑的一轮")
            case let .failed(why):
                stopping = false
                note("没停下来：\(why)")
            }
        }
    }

    private func note(_ s: String) {
        stopNote = s
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if stopNote == s { stopNote = nil }
        }
    }

    private func card(openable: Bool) -> some View {
        CCWorkingCard(status: slot.botStatus, openable: openable, showsTail: true)
            .contentShape(Rectangle())
    }
}
