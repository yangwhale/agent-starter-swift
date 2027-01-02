#if os(iOS)
    import SwiftUI
    import UIKit

    // 新聊天页的消息列表（设计稿 CloseCrab docs/app-chat-pipeline-design.md §4.3；第 0 步原型 `Spike/CCSpikeList` 验过的那套）：
    //   - UIKit 集合视图、正向、自定义布局；每行高度在提交时同步算好（用同一个行视图离屏量），不用自适应高度；
    //   - 数据只读仓库（`CCChatFeed.store`）：来一条只插一行、改一行只重配那一格（铁律三）；
    //   - 每一批更新在同一个主线程回合里：记锚点 → 提交（不带动画）→ 布局 → 补偏移；贴底就留在底，往上翻着锚定行不动；
    //   - 拖动 / 惯性 / 键盘动画中不提交会改高度的变化，停下来一次提交；
    //   - 「处理中」卡片是最后一行（`CCChatListRules.workingRowID`，不在仓库里，提交时拼上；Chris 12-19 22:02），
    //     出现 / 消失跟消息的插入 / 删除走同一条提交路径：贴底留在底，往上翻着锚定行不动；
    //   - 输入栏由这个控制器托管、钉在 keyboardLayoutGuide 上，键盘弹收和列表 inset 同一个动画块（第 0 步 r4）；
    //   - 右下角「一键到底」按钮 ＋ 未读角标（按 oseq 数行，Chris 12-16 21:10）。

    // MARK: - 布局：高度全部已知，帧直接算

    final class CCChatLayout: UICollectionViewLayout {
        private(set) var ids: [String] = []
        private var heights: [Double] = []
        private var ys: [Double] = []
        private var contentHeight: Double = 0
        private var lastWidth: CGFloat = 0
        static let spacing: Double = 12
        static let pad: Double = 8

        func update(ids: [String], heights: [String: CGFloat], spacings: [Double]) {
            self.ids = ids
            self.heights = ids.map { Double(heights[$0] ?? 44) }
            let r = CCChatListRules.origins(heights: self.heights, spacings: spacings, pad: Self.pad)
            ys = r.ys
            contentHeight = r.contentHeight
            invalidateLayout()
        }

        func frame(of id: String) -> CGRect? {
            guard let i = ids.firstIndex(of: id) else { return nil }
            return frame(at: i)
        }

        func frame(at i: Int) -> CGRect {
            CGRect(x: 0, y: ys[i], width: collectionView?.bounds.width ?? 0, height: heights[i])
        }

        func visibleRange(top: CGFloat, bottom: CGFloat) -> ClosedRange<Int>? {
            CCChatListRules.visibleRange(ys: ys, heights: heights, top: Double(top), bottom: Double(bottom))
        }

        var height: CGFloat { CGFloat(contentHeight) }

        override var collectionViewContentSize: CGSize {
            CGSize(width: collectionView?.bounds.width ?? 0, height: CGFloat(contentHeight))
        }

        override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
            guard let range = visibleRange(top: rect.minY, bottom: rect.maxY) else { return [] }
            return range.map { attrs(at: $0) }
        }

        override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
            guard indexPath.item < ids.count else { return nil }
            return attrs(at: indexPath.item)
        }

        private func attrs(at i: Int) -> UICollectionViewLayoutAttributes {
            let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
            a.frame = frame(at: i)
            return a
        }

        /// 批量更新收尾时集合视图问「偏移该停在哪」：有我们算好的就用它（第 0 步 r1 的教训）。
        var desiredOffsetY: CGFloat?

        override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
            if let y = desiredOffsetY { return CGPoint(x: proposedContentOffset.x, y: y) }
            return super.targetContentOffset(forProposedContentOffset: proposedContentOffset)
        }

        override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
            defer { lastWidth = newBounds.width }
            return newBounds.width != lastWidth
        }
    }

    /// 行视图和输入栏放进 UIKit 以后拿不到外面 SwiftUI 的环境，由这里显式注入（§4.3「格子里的 SwiftUI 功能」）。
    struct CCChatEnv {
        var wide = false
        var openSteps: ((CCStepsRoute) -> Void)?
        var openAttachment: ((CCAttachMeta) -> Bool)?
        var openLocalPage: ((URL) -> Void)?
        var rooms: CCRooms? = nil
        var stageHighlight: CCStageHighlight? = nil
        var stageSelectSlide: CCStageSlideSelector? = nil
    }

    private struct CCChatEnvModifier: ViewModifier {
        let slot: CCRoomSlot
        let env: CCChatEnv
        func body(content: Content) -> some View {
            content
                .environment(slot)
                .environmentObject(slot.session)
                .environment(env.rooms)
                .environment(\.ccWide, env.wide)
                .environment(\.ccOpenSteps, env.openSteps)
                .environment(\.ccOpenAttachment, env.openAttachment)
                .environment(\.ccOpenLocalPage, env.openLocalPage)
                .environment(\.ccStageHighlight, env.stageHighlight)
                .environment(\.ccStageSelectSlide, env.stageSelectSlide)
        }
    }

    // MARK: - 控制器

    final class CCChatListController: UIViewController, UICollectionViewDelegate {
        let slot: CCRoomSlot
        var env: CCChatEnv
        private var store: CCChatStore { slot.feed.store }
        private(set) var collectionView: UICollectionView!
        let layout = CCChatLayout()
        private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
        private var heights: [String: CGFloat] = [:]
        private var showTime: [String: Bool] = [:]
        private var flashID: String?
        private(set) var committedIDs: [String] = [] {
            didSet { committedOseqs = committedIDs.compactMap { store.item($0)?.oseq } }
        }

        /// 未读角标每滚一帧都要算，别每帧把几百行数据翻一遍。
        private var committedOseqs: [Int] = []
        private(set) var following = true
        private var pending: [CCChatStore.Change] = []
        private var flushScheduled = false
        private var loaded = false
        private var rowWidth: CGFloat = 0
        private var listenID: UUID?
        var embeddedInStage = false
        private var previousOnArrival: ((CCUISurfaceStore.Arrival) -> Void)?
        private var lastFollowID: String?
        private var pendingFollowID: String?
        private var userPausedFollow = false
        private let sizer = UIHostingController(rootView: AnyView(EmptyView()))
        var composerView: AnyView
        private var composerHost: UIHostingController<AnyView>?
        private var lastComposerTop: CGFloat = -1
        private(set) var programmaticScroll = false
        private(set) var keyboardAnimating = false
        private(set) var maxSeenOseq = 0
        private(set) var unread = 0
        private var jumpVisible = false
        private let jumpButton = UIButton(type: .custom)
        private let badge = UILabel()
        /// bot 此刻在不在干活（卡片该不该在）。由 `observeWorking` 跟着 `slot.botStatus` 更新。
        private var workingShown = false
        /// `workingShown` 变了、还没提交（拖动 / 键盘动画中先攒着，跟 `pending` 一起提交）。
        private var workingDirty = false
        /// 显示中的卡片自己报上来的新行高，还没提交。
        private var liveHeights: [String: CGFloat] = [:]
        /// 刚到达、还没处理的卡（等它进了列表、手也离开屏幕再处理）。
        private var arrivals: [CCUISurfaceStore.Arrival] = []
        /// 停在一张新到的卡上（它不在最底下）：仍算跟着看，bot 来新回复 / 自己发消息就回到底部；手一拖就解除。
        private var pinned: String?
        private var newCard: CCUISurfaceStore.Arrival?
        private let cardHint = UIButton(type: .custom)
        private var hasPending: Bool { !pending.isEmpty || workingDirty || !liveHeights.isEmpty || !arrivals.isEmpty }

        init(slot: CCRoomSlot, env: CCChatEnv, composer: AnyView) {
            self.slot = slot
            self.env = env
            composerView = composer
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        private func row(_ id: String) -> AnyView {
            if CCChatListRules.isWorkingRow(id) {
                return AnyView(CCWorkingRow(slot: slot, chatWidth: rowWidth)
                    .modifier(CCChatEnvModifier(slot: slot, env: env)))
            }
            guard let it = store.item(id) else { return AnyView(EmptyView()) }
            return AnyView(CCChatRowView(item: it, slot: slot, chatWidth: rowWidth, showTime: showTime[id] ?? false,
                                         flash: flashID == id)
                .modifier(CCChatEnvModifier(slot: slot, env: env)))
        }

        /// 格子里显示的行。A2UI 卡片装好以后还会自己变高（切页签、图片晚到、底部回执出现 / 消失），
        /// 而行高是进列表前量好的，所以卡片要把实际高度报回来，不然多出来的部分会被裁掉。
        private func cellRow(_ id: String) -> AnyView {
            guard store.item(id)?.effectiveUISid != nil else { return row(id) }
            return AnyView(row(id)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] h in
                    self?.cardHeightChanged(id, h)
                }
                .frame(maxHeight: .infinity, alignment: .top))
        }

        private func cardHeightChanged(_ id: String, _ height: CGFloat) {
            let h = max(1, ceil(height))
            guard loaded, let old = heights[id] else { return }
            guard abs(old - h) >= 1 else { liveHeights[id] = nil; return }
            liveHeights[id] = h
            scheduleFlush()
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            let cv = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
            cv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cv.backgroundColor = .clear
            cv.contentInsetAdjustmentBehavior = .never
            cv.keyboardDismissMode = .onDrag
            cv.allowsSelection = false
            cv.alwaysBounceVertical = true
            cv.delegate = self
            cv.alpha = 0   // 定好位之前不可见（进房间不黑、不跳）
            cv.accessibilityIdentifier = "cc.chatList"
            view.addSubview(cv)
            collectionView = cv
            // 点聊天区背景收键盘（只挂在背景上：格子里的按钮、气泡照常响应）
            let tap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
            tap.cancelsTouchesInView = false
            cv.addGestureRecognizer(tap)

            let reg = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, id in
                guard let self else { return }
                let v = self.cellRow(id)
                cell.contentConfiguration = UIHostingConfiguration { v }.margins(.all, 0)
            }
            dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: cv) { cv, ip, id in
                cv.dequeueConfiguredReusableCell(using: reg, for: ip, item: id)
            }
            sizer.sizingOptions = []
            sizer.safeAreaRegions = []

            let h = UIHostingController(rootView: AnyView(composerView.modifier(CCChatEnvModifier(slot: slot, env: env))))
            h.sizingOptions = [.intrinsicContentSize]
            h.safeAreaRegions = []
            h.view.backgroundColor = .clear
            addChild(h)
            view.addSubview(h.view)
            h.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                h.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                h.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                h.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            ])
            if embeddedInStage {
                // 画板通过 CCRotating 全屏展示并清除了 safeAreaRegions，collectionView 会延到底部安全区；
                // 在输入栏下方与底部安全区之间补一块不透明底条（位于列表之上、输入栏之下，不遮挡向下错开的 CCPhoneStatusFootnote）。
                let backdrop = UIView()
                backdrop.backgroundColor = UIColor(CCChatLook.inputBar)
                backdrop.isUserInteractionEnabled = false
                backdrop.translatesAutoresizingMaskIntoConstraints = false
                view.insertSubview(backdrop, belowSubview: h.view)
                NSLayoutConstraint.activate([
                    backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    backdrop.topAnchor.constraint(equalTo: h.view.bottomAnchor),
                    backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                ])
            }
            h.didMove(toParent: self)
            composerHost = h
            setupJumpButton()
            setupCardHint()
            listenID = slot.feed.listen { [weak self] changes in self?.enqueue(changes) }
            observeWorking()
            let prevArrival = slot.uiStore.onArrival
            if embeddedInStage { previousOnArrival = prevArrival }
            slot.uiStore.onArrival = { [weak self] a in
                guard let self else { return }
                if self.embeddedInStage {
                    prevArrival?(a)
                    if a.isShow { return }
                }
                self.arrivals.append(a)
                self.scheduleFlush()
            }
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChange(_:)),
                                                   name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        }

        func cleanup() {
            if let id = listenID { slot.feed.unlisten(id); listenID = nil }
            NotificationCenter.default.removeObserver(self)
            if embeddedInStage {
                slot.uiStore.onArrival = previousOnArrival
                previousOnArrival = nil
            }
        }

        func setFollowPlayingLine(_ id: String?) {
            guard id != lastFollowID else { return }
            lastFollowID = id
            guard !userPausedFollow else { pendingFollowID = nil; return }
            pendingFollowID = id
            attemptFollowScroll(animated: loaded)
        }

        private func attemptFollowScroll(animated: Bool) {
            guard collectionView != nil, loaded, !userPausedFollow, let id = pendingFollowID,
                  !userTouching, !keyboardAnimating,
                  committedIDs.contains(id), let f = layout.frame(of: id) else { return }
            pendingFollowID = nil
            let isTail = CCChatListRules.isTailMessage(id, in: committedIDs)
            pinned = nil
            if isTail { following = true }
            guard let target = CCChatListRules.followLineOffset(
                rowTop: Double(f.minY), rowHeight: Double(f.height),
                offsetY: Double(collectionView.contentOffset.y),
                contentHeight: Double(layout.height),
                viewportHeight: Double(collectionView.bounds.height),
                insetTop: Double(collectionView.contentInset.top),
                insetBottom: Double(collectionView.contentInset.bottom),
                isTail: isTail
            ).map({ CGFloat($0) }) else {
                refreshSeenAndButton()
                return
            }
            if !isTail { following = false }
            if animated {
                programmaticScroll = true
                UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut], animations: {
                    self.collectionView.contentOffset.y = target
                }, completion: { _ in
                    self.programmaticScroll = false
                    self.refreshSeenAndButton()
                })
            } else {
                collectionView.contentOffset.y = target
                refreshSeenAndButton()
            }
        }

        /// 输入栏那块的内容换了（快捷回复条出现 / 消失）：同一个托管控制器换根视图（类型不变，里面的状态保留）。
        private var composerKey: AnyHashable?
        func setInitialComposerKey(_ k: AnyHashable) { composerKey = k }

        /// 只有 key 变了才换（快捷回复条出现 / 消失）。r4：每次外层重算都换根视图，发送时输入框被拆掉重建，
        /// 键盘掉到 0 再弹回、输入栏上下跳 344pt —— 18:41 那个现象。
        func setComposer(_ v: AnyView, key: AnyHashable) {
            guard key != composerKey else { return }
            composerKey = key
            composerHost?.rootView = AnyView(v.modifier(CCChatEnvModifier(slot: slot, env: env)))
        }

        @objc private func backgroundTapped(_ g: UITapGestureRecognizer) {
            let p = g.location(in: collectionView)
            // 点在某一行上（气泡、头像）不收；点在行与行之间的空白、列表上下空白才收
            if collectionView.indexPathForItem(at: p) == nil {
                view.endEditing(true)
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let w = view.bounds.width
            guard w > 0 else { return }
            if loaded, let h = composerHost, abs(h.view.frame.minY - lastComposerTop) > 0.5 {
                applyInsetForComposer()
            }
            if !loaded {
                loaded = true
                rowWidth = w
                loadAll()
            } else if w != rowWidth {
                rowWidth = w
                remeasureAll()
            }
        }

        // MARK: 量高

        /// 量好的行高跨控制器缓存（切走再回来、退出房间再进都不重量；r3 真机：每次全量 200 行，切回来 211 ms）。
        /// 键里放所有会改高度的东西：正文版本 / 长度、表情、附件、引用、轮次、发送状态、时间分隔、宽度。
        private static var heightCache: [String: CGFloat] = [:]
        /// 进房间时没量、先用估值的行（显示后在空闲时补量，补量只动视口外的行）。
        private var estimated: Set<String> = []
        private static let estimate: CGFloat = 90
        /// 进房间时同步量的行数（最后一屏多一点）。
        private static let syncRows = 30

        private func cacheKey(_ id: String) -> String? {
            // 卡片高度固定（`CCWorkingCardRules`）：只跟宽度、宽屏与否有关，一个宽度量一次
            if CCChatListRules.isWorkingRow(id) { return "\(id)|\(Int(rowWidth))|\(env.wide)" }
            guard let it = store.item(id) else { return nil }
            let hasTurn = it.turnLog.map { g in !g.isEmpty && slot.botStatus.turnRefs.contains { $0.log == g } } ?? false
            // 画板内嵌流里 show 卡画成紧凑条，与主聊天页完整卡高度不同，同宽时分开缓存。
            let stageTag = (embeddedInStage && it.effectiveUISid != nil) ? "|st" : ""
            let spokenTag = it.spoken.map { $0 ? 1 : 0 } ?? -1
            return "\(id)|\(Int(rowWidth))|\(env.wide)|\(showTime[id] ?? false)|\(it.trev)|\(it.text.count)|\(it.rrev)|"
                + "\(it.reactions?.count ?? 0)|\(it.atts?.count ?? 0)|\(it.quote?.id ?? "")|\(it.turnLog ?? "")|\(hasTurn)|\(it.send.rawValue)|\(it.error ?? "")|\(spokenTag)\(stageTag)"
        }

        /// 按相邻两行的发送者与时间分隔计算每行与上一行的间距（同发送者 10pt、不同发送者 / 时间分隔 18pt）。
        private func rowSpacings(for ids: [String]) -> [Double] {
            var out: [Double] = []
            out.reserveCapacity(ids.count)
            var prevSender: String?
            for id in ids {
                let sender: String
                let st: Bool
                if CCChatListRules.isWorkingRow(id) {
                    sender = CCChatItem.Side.bot.rawValue
                    st = false
                } else if let it = store.item(id) {
                    sender = it.side.rawValue
                    st = showTime[id] ?? false
                } else {
                    sender = CCChatItem.Side.notice.rawValue
                    st = false
                }
                out.append(CCChatListRules.rowSpacing(previousSender: prevSender, currentSender: sender, showsTime: st))
                prevSender = sender
            }
            return out
        }

        private func measure(_ id: String) -> CGFloat {
            let key = cacheKey(id)
            if let key, let h = Self.heightCache[key] { return h }
            sizer.rootView = row(id)
            let s = sizer.sizeThatFits(in: CGSize(width: rowWidth, height: .greatestFiniteMagnitude))
            let h = max(1, ceil(s.height))
            if let key {
                if Self.heightCache.count > 3000 { Self.heightCache.removeAll(keepingCapacity: true) }
                Self.heightCache[key] = h
            }
            estimated.remove(id)
            return h
        }

        /// 缓存里有就用缓存，没有先给估值、记下来等补量。
        private func cachedOrEstimate(_ i: Int, ids: [String]) {
            recomputeTime(at: i, ids: ids)
            let id = ids[i]
            if let key = cacheKey(id), let h = Self.heightCache[key] {
                heights[id] = h
            } else {
                heights[id] = Self.estimate
                estimated.insert(id)
            }
        }

        /// 空闲时补量估值行，每个主线程回合量一小批；贴底时视口不动，往上翻着由锚点补偿。
        private func fillEstimated(after delay: Double = 0) {
            guard !estimated.isEmpty else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.loaded else { return }
                if self.userTouching || self.keyboardAnimating {
                    // 手指在屏幕上 / 键盘在动：晚一点再补，不在每个回合里空转
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.fillEstimated() }
                    return
                }
                let ids = self.committedIDs
                // 每个回合最多量 6 ms，不挤掉渲染（r4：一次量 15 行、紧跟在显示那一帧前面，首屏被拖到 615 ms）
                let t0 = CACurrentMediaTime()
                for (i, id) in ids.enumerated().reversed() where self.estimated.contains(id) {
                    self.setRow(i, ids: ids)
                    if CACurrentMediaTime() - t0 > 0.006 { break }
                }
                self.estimated = self.estimated.intersection(ids)
                self.commit(reconfigure: [], anchorFollow: self.following, reloadAll: false)
                self.fillEstimated()
            }
        }

        private func recomputeTime(at i: Int, ids: [String]) {
            guard i < ids.count, let cur = store.item(ids[i]) else { return }
            let prev = i > 0 ? store.item(ids[i - 1]) : nil
            showTime[ids[i]] = prev == nil || cur.ts - (prev?.ts ?? 0) > 300
        }

        private func setRow(_ i: Int, ids: [String]) {
            recomputeTime(at: i, ids: ids)
            heights[ids[i]] = measure(ids[i])
        }

        /// 进房间：所有行的高度先同步算完，提交、贴底，再显示（§4.3「进房间 / 切回来」）。
        func loadAll() {
            workingDirty = false
            let ids = CCChatListRules.rowIDs(messages: store.shownIDs(stageOnly: embeddedInStage), working: workingShown)
            // 最后一屏多一点同步量准（定位贴底要它们），更早的有缓存用缓存、没有先估，显示后补量（§4.3「进房间」）
            let syncFrom = max(0, ids.count - Self.syncRows)
            for i in ids.indices {
                if i >= syncFrom { setRow(i, ids: ids) } else { cachedOrEstimate(i, ids: ids) }
            }
            committedIDs = ids
            layout.update(ids: ids, heights: heights, spacings: rowSpacings(for: ids))
            var snap = NSDiffableDataSourceSnapshot<Int, String>()
            snap.appendSections([0])
            snap.appendItems(ids)
            UIView.performWithoutAnimation {
                dataSource.apply(snap, animatingDifferences: false)
                collectionView.contentInset.top = 0
                let b = initialBottomInset()
                collectionView.contentInset.bottom = b
                collectionView.verticalScrollIndicatorInsets.bottom = b
                collectionView.layoutIfNeeded()
                collectionView.contentOffset.y = maxOffset()
                collectionView.layoutIfNeeded()
            }
            following = true
            maxSeenOseq = store.latestOseq
            attemptFollowScroll(animated: false)
            refreshSeenAndButton()
            collectionView.alpha = 1
            // 首屏那一帧先画出去，再开始补量
            fillEstimated(after: 0.3)
        }

        /// 进房间时输入栏还没被 SwiftUI 排过（第一遍布局里托管视图高度是 0），直接问它要多高、按键盘参考线算底部 inset，
        /// 一次就定准；不然先按 0 定位、下一遍布局再改，最后一行有几帧藏在输入栏后面（r4：U6 空白 4 帧）。
        private func initialBottomInset() -> CGFloat {
            guard let h = composerHost else { return 0 }
            let ch = h.sizeThatFits(in: CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude)).height
            let guideTop = view.keyboardLayoutGuide.layoutFrame.minY
            lastComposerTop = guideTop - ch
            return max(0, view.bounds.maxY - lastComposerTop) + CCHitRules.listBottomGap
        }

        private func remeasureAll() {
            workingDirty = false
            let ids = CCChatListRules.rowIDs(messages: store.shownIDs(stageOnly: embeddedInStage), working: workingShown)
            for i in ids.indices { setRow(i, ids: ids) }
            committedIDs = ids
            commit(reconfigure: Set(ids), anchorFollow: following, reloadAll: true)
        }

        // MARK: 增量

        /// 跟着 `slot.botStatus` 看卡片该不该在。`withObservationTracking` 只报一次「要变了」，所以每次回调都重新挂上；
        /// 值真的变了才排一次提交（快照每几秒来一次，大多数时候 on 不变）。
        private func observeWorking() {
            let on = withObservationTracking {
                CCWorkingRow.shows(slot.botStatus)
            } onChange: { [weak self] in
                // 回调在「即将改变」时、在任意线程上来：跳回主线程、等值落定再读
                Task { @MainActor in self?.observeWorking() }
            }
            guard on != workingShown else { return }
            workingShown = on
            guard loaded else { return }   // 还没进房间：loadAll 会按 workingShown 拼行
            workingDirty = true
            scheduleFlush()
        }

        private func scheduleFlush() {
            guard !flushScheduled else { return }
            flushScheduled = true
            // 同一个主线程回合里来的变化合成一批（§4.8）
            DispatchQueue.main.async { [weak self] in
                self?.flushScheduled = false
                self?.flush()
            }
        }

        private func enqueue(_ changes: [CCChatStore.Change]) {
            pending += changes
            scheduleFlush()
        }

        private var userTouching: Bool { collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating }

        func flush() {
            flushChanges()
            handleArrivals()
        }

        private func flushChanges() {
            guard loaded, hasPending else { return }
            if pending.contains(.reload) {
                pending = []
                remeasureAll()
                refreshSeenAndButton()
                return
            }
            var now: [CCChatStore.Change] = []
            var later: [CCChatStore.Change] = []
            for c in pending {
                switch c {
                case .update(_, false): now.append(c)
                default: if userTouching || keyboardAnimating { later.append(c) } else { now.append(c) }
                }
            }
            pending = later
            // 卡片这一行跟消息的插入 / 删除同一条规矩：拖动 / 键盘动画中先保持已提交的样子
            let deferring = userTouching || keyboardAnimating
            let committedWorking = committedIDs.last.map(CCChatListRules.isWorkingRow) ?? false
            let working = CCChatListRules.workingToCommit(desired: workingShown, committed: committedWorking,
                                                          deferring: deferring)
            let workingChanges = working != committedWorking
            if !deferring { workingDirty = false }
            let grown = deferring ? [:] : liveHeights
            if !deferring { liveHeights = [:] }
            guard !now.isEmpty || workingChanges || !grown.isEmpty else { return }

            let ids = CCChatListRules.rowIDs(messages: store.shownIDs(stageOnly: embeddedInStage), working: working)
            var index: [String: Int] = [:]
            var reconfigure = Set<String>()
            func idx(_ id: String) -> Int? {
                if index.isEmpty { for (i, x) in ids.enumerated() { index[x] = i } }
                return index[id]
            }
            for c in now {
                switch c {
                case let .insert(id, _):
                    guard let i = idx(id) else { continue }
                    for k in CCChatListRules.neighborsAffectedByInsert(at: i, countAfterInsert: ids.count) {
                        setRow(k, ids: ids)
                        if ids[k] != id { reconfigure.insert(ids[k]) }
                    }
                case let .update(id, height):
                    guard let i = idx(id) else {
                        if heights.removeValue(forKey: id) != nil {
                            showTime[id] = nil
                            if let j = committedIDs.firstIndex(of: id), j + 1 < committedIDs.count, let k = idx(committedIDs[j + 1]) {
                                setRow(k, ids: ids)
                                reconfigure.insert(ids[k])
                            }
                        }
                        continue
                    }
                    let wasHidden = heights[id] == nil
                    if height || wasHidden {
                        if wasHidden {
                            for k in CCChatListRules.neighborsAffectedByInsert(at: i, countAfterInsert: ids.count) where k != i {
                                setRow(k, ids: ids)
                                reconfigure.insert(ids[k])
                            }
                        }
                        setRow(i, ids: ids)
                    }
                    reconfigure.insert(id)
                case let .remove(id):
                    heights[id] = nil
                    showTime[id] = nil
                    // 删掉以后它下面那一行的邻居变了
                    if let j = committedIDs.firstIndex(of: id), j + 1 < committedIDs.count, let k = idx(committedIDs[j + 1]) {
                        setRow(k, ids: ids)
                        reconfigure.insert(ids[k])
                    }
                case .reload:
                    break
                }
            }
            for (id, h) in grown where heights[id] != nil {
                heights[id] = h
                estimated.remove(id)
                if let key = cacheKey(id) { Self.heightCache[key] = h }
            }
            // 卡片这一行刚出现：量它（同一宽度只真量一次，之后走缓存）
            if working, !committedWorking, let i = idx(CCChatListRules.workingRowID) { setRow(i, ids: ids) }
            guard ids != committedIDs || !reconfigure.isEmpty || !grown.isEmpty || workingChanges else { return }
            if pinned != nil {
                // 停在卡上时尾部来了新消息：通知行、「处理中」卡片不打断，别的就回到底部
                func tail(_ x: [String]) -> String? { x.last { !CCChatListRules.isWorkingRow($0) } }
                if let t = tail(ids), t != tail(committedIDs), let it = store.item(t), !it.isNotice {
                    pinned = nil
                    following = true
                }
            }
            if following, let a = slot.uiStore.arrival, a.isFresh, !(embeddedInStage && a.isShow), arrivals.isEmpty, let t = ids.last(where: { !CCChatListRules.isWorkingRow($0) }),
               t != a.line, !committedIDs.contains(t), store.item(t)?.side == .bot {
                arrivals = [a]   // 讲这张卡的那段文字紧跟着到了：到底以后再看一眼，卡被顶出去就让它靠顶
            }
            if let fid = lastFollowID, !userPausedFollow, !userTouching,
               !CCChatListRules.isTailMessage(fid, in: ids),
               reconfigure.contains(fid) || grown[fid] != nil {
                pendingFollowID = fid
            }
            let inserted = Set(ids).subtracting(committedIDs)
            reconfigure.subtract(inserted)
            committedIDs = ids
            commit(reconfigure: reconfigure, anchorFollow: following, reloadAll: false)
            // 停着的那张卡后来又变高了（图片晚到）：还让它整张露着
            if let p = pinned, !programmaticScroll, !userTouching, let y = offsetShowing(p) { collectionView.contentOffset.y = y }
            refreshSeenAndButton()
        }

        // MARK: 新到的卡

        private func offsetShowing(_ id: String) -> CGFloat? {
            guard let f = layout.frame(of: id) else { return nil }
            return CCChatListRules.cardOffset(
                cardTop: Double(f.minY), cardHeight: Double(f.height), offsetY: Double(collectionView.contentOffset.y),
                contentHeight: Double(layout.height), viewportHeight: Double(collectionView.bounds.height),
                insetTop: Double(collectionView.contentInset.top), insetBottom: Double(collectionView.contentInset.bottom)
            ).map { CGFloat($0) }
        }

        /// 用户自己翻到这张卡了（卡顶露出来就算）。
        private func topIsVisible(_ id: String) -> Bool {
            guard let f = layout.frame(of: id) else { return false }
            let top = collectionView.contentOffset.y + collectionView.contentInset.top
            let bottom = collectionView.contentOffset.y + collectionView.bounds.height - collectionView.contentInset.bottom
            return f.minY >= top - 1 && f.minY + min(f.height, 80) <= bottom
        }

        /// 跟着看就让新卡露出来、描边闪一下；往上翻着看历史就只提示，不抢滚动。
        private func handleArrivals() {
            guard loaded, !arrivals.isEmpty, !userTouching, !keyboardAnimating else { return }
            guard let a = arrivals.last(where: { committedIDs.contains($0.line) }) else { return }
            arrivals = []
            if following || pinned != nil { show(a) } else { setNewCard(a) }
        }

        private func show(_ a: CCUISurfaceStore.Arrival) {
            setNewCard(nil)
            slot.uiStore.highlight(a.surfaceID)
            guard let y = offsetShowing(a.line) else { return }
            pinned = a.line
            following = false
            programmaticScroll = true
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut], animations: {
                self.collectionView.contentOffset.y = y
            }, completion: { _ in
                self.programmaticScroll = false
                self.refreshSeenAndButton()
                if self.hasPending { self.flush() }
            })
        }

        private func setNewCard(_ a: CCUISurfaceStore.Arrival?) {
            newCard = a
            if let a { cardHint.configuration?.title = "\(a.hint) ↓" }
            UIView.animate(withDuration: 0.15) { self.cardHint.alpha = a == nil ? 0 : 1 }
        }

        private func setupCardHint() {
            var c = UIButton.Configuration.filled()
            c.cornerStyle = .capsule
            c.baseBackgroundColor = UIColor(CCA2UIPalette.brandBlue)
            c.baseForegroundColor = .white
            c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
            cardHint.configuration = c
            cardHint.alpha = 0
            cardHint.accessibilityIdentifier = "cc.newCard"
            cardHint.translatesAutoresizingMaskIntoConstraints = false
            cardHint.addAction(UIAction { [weak self] _ in
                guard let self, let a = newCard else { return }
                show(a)
            }, for: .touchUpInside)
            view.addSubview(cardHint)
            NSLayoutConstraint.activate([
                cardHint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                cardHint.bottomAnchor.constraint(equalTo: composerHost?.view.topAnchor ?? view.keyboardLayoutGuide.topAnchor, constant: -12),
            ])
        }

        /// 一批提交：记锚点 → 快照（不带动画）→ 布局 → 补偏移，同一个回合里完成。
        private func commit(reconfigure: Set<String>, anchorFollow: Bool, reloadAll: Bool) {
            let offset = collectionView.contentOffset.y
            var anchor: (id: String, screenY: CGFloat)?
            if !anchorFollow, let r = layout.visibleRange(top: offset, bottom: offset + collectionView.bounds.height),
               r.lowerBound < layout.ids.count {
                let id = layout.ids[r.lowerBound]
                if let f = layout.frame(of: id) { anchor = (id, f.minY - offset) }
            }
            layout.update(ids: committedIDs, heights: heights, spacings: rowSpacings(for: committedIDs))
            var target: CGFloat?
            if anchorFollow {
                target = maxOffset()
            } else if let a = anchor, let f = layout.frame(of: a.id) {
                target = CGFloat(CCChatListRules.compensatedOffset(
                    anchorOldScreenY: Double(a.screenY), anchorNewContentY: Double(f.minY),
                    contentHeight: Double(layout.height), viewportHeight: Double(collectionView.bounds.height),
                    insetTop: Double(collectionView.contentInset.top),
                    insetBottom: Double(collectionView.contentInset.bottom)))
            }
            layout.desiredOffsetY = target
            var snap = NSDiffableDataSourceSnapshot<Int, String>()
            snap.appendSections([0])
            snap.appendItems(committedIDs)
            let keep = reconfigure.filter { committedIDs.contains($0) }
            if !keep.isEmpty { snap.reconfigureItems(Array(keep)) }
            UIView.performWithoutAnimation {
                dataSource.apply(snap, animatingDifferences: false)
                collectionView.layoutIfNeeded()
                if let t = target { collectionView.contentOffset.y = t }
                collectionView.layoutIfNeeded()
            }
            DispatchQueue.main.async { [weak self] in
                self?.layout.desiredOffsetY = nil
                self?.attemptFollowScroll(animated: !reloadAll)
            }
        }

        private func maxOffset() -> CGFloat {
            CGFloat(CCChatListRules.maxOffset(contentHeight: Double(layout.height),
                                              viewportHeight: Double(collectionView.bounds.height),
                                              insetTop: Double(collectionView.contentInset.top),
                                              insetBottom: Double(collectionView.contentInset.bottom)))
        }

        private var distanceFromBottom: Double {
            CCChatListRules.distanceFromBottom(offsetY: Double(collectionView.contentOffset.y),
                                               contentHeight: Double(layout.height),
                                               viewportHeight: Double(collectionView.bounds.height),
                                               insetTop: Double(collectionView.contentInset.top),
                                               insetBottom: Double(collectionView.contentInset.bottom))
        }

        // MARK: 一键到底 ＋ 未读角标

        private func setupJumpButton() {
            let b = jumpButton
            b.translatesAutoresizingMaskIntoConstraints = false
            b.backgroundColor = .systemBackground
            b.layer.cornerRadius = 20
            b.layer.shadowColor = UIColor.black.cgColor
            b.layer.shadowOpacity = 0.12
            b.layer.shadowRadius = 6
            b.layer.shadowOffset = CGSize(width: 0, height: 2)
            let img = UIImage(systemName: "chevron.down.2") ?? UIImage(systemName: "chevron.down")
            b.setImage(img?.withConfiguration(UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
            b.tintColor = .secondaryLabel
            b.accessibilityIdentifier = "cc.toBottom"
            b.accessibilityLabel = "回到最新"
            b.alpha = 0
            b.addAction(UIAction { [weak self] _ in self?.jumpToBottom() }, for: .touchUpInside)
            view.addSubview(b)
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.font = .systemFont(ofSize: 11, weight: .semibold)
            badge.textColor = .white
            badge.backgroundColor = .systemRed
            badge.textAlignment = .center
            badge.layer.cornerRadius = 9
            badge.layer.masksToBounds = true
            badge.isHidden = true
            b.addSubview(badge)
            var cons = [
                b.widthAnchor.constraint(equalToConstant: 40),
                b.heightAnchor.constraint(equalToConstant: 40),
                b.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
                badge.centerXAnchor.constraint(equalTo: b.trailingAnchor, constant: -4),
                badge.centerYAnchor.constraint(equalTo: b.topAnchor, constant: 4),
                badge.heightAnchor.constraint(equalToConstant: 18),
                badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
            ]
            if let h = composerHost {
                cons.append(b.bottomAnchor.constraint(equalTo: h.view.topAnchor, constant: -12))
            } else {
                cons.append(b.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12))
            }
            NSLayoutConstraint.activate(cons)
        }

        /// 看到过的最大序号推进、未读重算、按钮显隐（贴底时隐藏；往上翻离底一屏以上出现）。
        func refreshSeenAndButton() {
            guard loaded, collectionView != nil else { return }
            let off = collectionView.contentOffset.y
            if let r = layout.visibleRange(top: off, bottom: off + collectionView.bounds.height - collectionView.contentInset.bottom) {
                let seen = r.compactMap { $0 < layout.ids.count ? store.item(layout.ids[$0])?.oseq : nil }
                maxSeenOseq = CCChatListRules.updatedMaxSeen(previous: maxSeenOseq, visibleOseqs: seen)
            }
            if following { maxSeenOseq = max(maxSeenOseq, store.latestOseq) }
            unread = CCChatListRules.unread(oseqs: committedOseqs, maxSeen: maxSeenOseq)
            if let a = newCard, following || topIsVisible(a.line) { setNewCard(nil) }
            let show = CCChatListRules.showsJumpButton(following: following, distanceFromBottom: distanceFromBottom,
                                                       viewportHeight: Double(collectionView.bounds.height))
            if show != jumpVisible {
                jumpVisible = show
                UIView.animate(withDuration: 0.15) { self.jumpButton.alpha = show ? 1 : 0 }
            }
            badge.isHidden = unread == 0
            badge.text = unread > 99 ? " 99+ " : " \(unread) "
            jumpButton.accessibilityValue = "unread=\(unread)"
        }

        /// 点「一键到底」：离得远先瞬移到离底一屏处，再短动画走完；到底后清零。
        func jumpToBottom() {
            let vh = Double(collectionView.bounds.height)
            if let t = CCChatListRules.jumpTeleportOffset(distanceFromBottom: distanceFromBottom, viewportHeight: vh,
                                                          maxOffset: Double(maxOffset())) {
                UIView.performWithoutAnimation {
                    collectionView.contentOffset.y = CGFloat(t)
                    collectionView.layoutIfNeeded()
                }
            }
            pinned = nil
            following = true
            userPausedFollow = false
            programmaticScroll = true
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut], animations: {
                self.collectionView.contentOffset.y = self.maxOffset()
            }, completion: { _ in
                self.programmaticScroll = false
                self.following = true
                self.maxSeenOseq = max(self.maxSeenOseq, self.store.latestOseq)
                self.refreshSeenAndButton()
                if self.hasPending { self.flush() }
            })
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if loaded { refreshSeenAndButton() }
        }

        /// 自己发送：一律回到底部、切回贴底（S5 例外）。在发送的那个回合里调，插入那一批就按贴底提交。
        func willSendMine() {
            pinned = nil
            following = true
            userPausedFollow = false
        }

        func scrollToBottom(animated: Bool) {
            pinned = nil
            following = true
            userPausedFollow = false
            if animated {
                programmaticScroll = true
                UIView.animate(withDuration: 0.25, animations: {
                    self.collectionView.contentOffset.y = self.maxOffset()
                }, completion: { _ in self.programmaticScroll = false })
            } else {
                collectionView.contentOffset.y = maxOffset()
            }
        }

        /// 跳回原消息：短动画滚到中间、闪一下；之后状态 ＝ 往上翻着（S7）。本机没有 ⇒ false（调用方弹小页）。
        @discardableResult
        func jump(to id: String) -> Bool {
            guard let f = layout.frame(of: id) else { return false }
            pinned = nil
            following = false
            let target = min(max(f.midY - collectionView.bounds.height / 2, -collectionView.contentInset.top), maxOffset())
            programmaticScroll = true
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut], animations: {
                self.collectionView.contentOffset.y = target
            }, completion: { _ in
                self.programmaticScroll = false
                self.setFlash(id)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { self.setFlash(nil) }
            })
            return true
        }

        private func setFlash(_ id: String?) {
            let old = flashID
            flashID = id
            let ids = [old, id].compactMap { $0 }.filter { committedIDs.contains($0) }
            guard !ids.isEmpty else { return }
            var snap = dataSource.snapshot()
            snap.reconfigureItems(ids)
            UIView.performWithoutAnimation { dataSource.apply(snap, animatingDifferences: false) }
        }

        // MARK: 滚动代理

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            pinned = nil
            following = false
            userPausedFollow = true
            pendingFollowID = nil
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { settle() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

        private func settle() {
            guard !programmaticScroll else { return }
            switch CCChatListRules.onRelease(distanceFromBottom: distanceFromBottom) {
            case .snapToBottom:
                userPausedFollow = false
                scrollToBottom(animated: true)
            case .browse: following = false
            }
            if hasPending { flush() }
        }

        // MARK: 键盘与输入栏（改 inset，不改 frame）

        @objc private func keyboardWillChange(_ n: Notification) {
            guard loaded, let info = n.userInfo else { return }
            let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            let curve = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
            updateBottomInset(animation: (duration, curve))
        }

        private func updateBottomInset(animation: (Double, UInt)?) {
            guard collectionView != nil else { return }
            if let (d, c) = animation, d > 0 {
                keyboardAnimating = true
                UIView.animate(withDuration: d, delay: 0,
                               options: [UIView.AnimationOptions(rawValue: c << 16), .beginFromCurrentState],
                               animations: {
                                   self.view.setNeedsLayout()
                                   self.view.layoutIfNeeded()
                                   self.applyInsetForComposer()
                               }, completion: { _ in
                                   self.keyboardAnimating = false
                                   if self.hasPending { self.flush() }
                               })
            } else {
                UIView.performWithoutAnimation {
                    self.view.layoutIfNeeded()
                    self.applyInsetForComposer()
                }
            }
        }

        /// 底部 inset ＝ 视图底边 − 输入栏顶边（输入栏这块含快捷回复条 / 播放条，出现 / 消失它跟着变高变矮）
        /// ＋ 一道缝（`CCHitRules.listBottomGap`）；贴底就留在底部，往上翻着就按变化量平移。不自己起动画。
        private func applyInsetForComposer() {
            guard collectionView != nil, let h = composerHost else { return }
            let top = h.view.frame.minY
            lastComposerTop = top
            let newBottom = max(0, view.bounds.maxY - top) + CCHitRules.listBottomGap
            let old = collectionView.contentInset.bottom
            guard abs(newBottom - old) > 0.5 else { return }
            let newOffset = CGFloat(CCChatListRules.offsetAfterInsetChange(
                offsetY: Double(collectionView.contentOffset.y), oldInsetBottom: Double(old),
                newInsetBottom: Double(newBottom), following: following, contentHeight: Double(layout.height),
                viewportHeight: Double(collectionView.bounds.height), insetTop: Double(collectionView.contentInset.top)))
            collectionView.contentInset.bottom = newBottom
            collectionView.verticalScrollIndicatorInsets.bottom = newBottom
            if !collectionView.isTracking {
                collectionView.contentOffset.y = newOffset
                if let fid = lastFollowID, !userPausedFollow, !following, !userTouching {
                    pendingFollowID = fid
                    attemptFollowScroll(animated: false)
                }
            }
        }
    }

    // MARK: - SwiftUI 包装

    /// 手机聊天页：列表铺满，输入栏（`composer`）叠在列表里、钉在键盘上。环境（宽屏、步骤页、附件）在这里读出来交给 UIKit 那层。
    struct CCChatTimelineView<Composer: View>: UIViewControllerRepresentable {
        let slot: CCRoomSlot
        /// 输入栏那块什么时候需要换（快捷回复条有没有）。别的变化输入栏自己观察，不换根视图。
        var composerKey: AnyHashable = 0
        var followPlayingLineID: String? = nil
        var embeddedInStage: Bool = false
        @ViewBuilder let composer: () -> Composer
        @Environment(\.ccWide) private var wide
        @Environment(\.ccOpenSteps) private var openSteps
        @Environment(\.ccOpenAttachment) private var openAttachment
        @Environment(\.ccOpenLocalPage) private var openLocalPage
        @Environment(CCRooms.self) private var rooms: CCRooms?
        @Environment(\.ccStageHighlight) private var stageHighlight
        @Environment(\.ccStageSelectSlide) private var stageSelectSlide

        func makeUIViewController(context: Context) -> CCChatListController {
            let env = CCChatEnv(wide: wide, openSteps: openSteps, openAttachment: openAttachment,
                                openLocalPage: openLocalPage, rooms: rooms, stageHighlight: stageHighlight,
                                stageSelectSlide: stageSelectSlide)
            let c = CCChatListController(slot: slot, env: env, composer: AnyView(composer()))
            c.embeddedInStage = embeddedInStage
            c.setInitialComposerKey(composerKey)
            c.setFollowPlayingLine(followPlayingLineID)
            CCChatListRegistry.push(c, for: slot.name)
            return c
        }

        func updateUIViewController(_ vc: CCChatListController, context: Context) {
            vc.env = CCChatEnv(wide: wide, openSteps: openSteps, openAttachment: openAttachment,
                               openLocalPage: openLocalPage, rooms: rooms, stageHighlight: stageHighlight,
                               stageSelectSlide: stageSelectSlide)
            vc.setComposer(AnyView(composer()), key: composerKey)
            vc.setFollowPlayingLine(followPlayingLineID)
        }

        static func dismantleUIViewController(_ vc: CCChatListController, coordinator: ()) {
            CCChatListRegistry.pop(vc, for: vc.slot.name)
            vc.cleanup()
        }
    }

    final class WeakController {
        weak var c: CCChatListController?
        init(_ c: CCChatListController) { self.c = c }
    }

    /// 发送、跳回原消息要找到这个房间正在显示的列表（栈式登记：画板分屏副实例关闭后自动退回主列表）。
    @MainActor
    enum CCChatListRegistry {
        private static var stacks: [String: [WeakController]] = [:]
        static var controllers: [String: WeakController] = [:]

        static func push(_ c: CCChatListController, for room: String) {
            var list = (stacks[room] ?? []).filter { $0.c != nil && $0.c !== c }
            list.append(WeakController(c))
            stacks[room] = list
            controllers[room] = WeakController(c)
        }

        static func pop(_ c: CCChatListController, for room: String) {
            let list = (stacks[room] ?? []).filter { $0.c != nil && $0.c !== c }
            stacks[room] = list
            controllers[room] = list.last
        }

        static func controller(_ room: String) -> CCChatListController? {
            if let last = stacks[room]?.reversed().first(where: { $0.c != nil })?.c { return last }
            return controllers[room]?.c
        }
    }
#endif
