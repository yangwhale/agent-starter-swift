#if os(iOS)
    import SwiftUI
    import UIKit

    // 第 0 步原型：UIKit 集合视图版消息列表（设计稿 §4.3）。
    //   - 自定义布局，每行高度在提交时由量字器 ＋ 固定尺寸常量（`CCSpikeMetrics`）同步算好，不用自适应高度；
    //   - 两层模型：仓库（`CCSpikeStore`）是数据，格子显示控制器手里「已提交」的 `CCSpikeLook`；
    //   - 每一批更新在同一个主线程回合里：记锚点 → 提交（不带动画）→ 布局 → 补偏移；
    //   - 拖动 / 惯性中不提交会改高度的变化，停下来一次提交；
    //   - 底部 inset ＝ 键盘遮住的高度（或底部安全区）＋ 输入栏高度，跟键盘同一条曲线改 inset 和偏移。

    // MARK: - 布局：高度全部已知，帧直接算

    final class CCSpikeLayout: UICollectionViewLayout {
        private(set) var ids: [String] = []
        private var heights: [Double] = []
        private var ys: [Double] = []
        private var contentHeight: Double = 0
        private var lastWidth: CGFloat = 0

        func update(ids: [String], heights: [String: CGFloat]) {
            self.ids = ids
            self.heights = ids.map { Double(heights[$0] ?? 44) }
            let r = CCChatListRules.origins(heights: self.heights, spacing: Double(CCSpikeMetrics.rowSpacing),
                                            pad: Double(CCSpikeMetrics.pad))
            ys = r.ys
            contentHeight = r.contentHeight
            invalidateLayout()
        }

        /// 某一行在内容坐标里的帧（不经过集合视图，直接按算好的高度给）。
        func frame(of id: String) -> CGRect? {
            guard let i = ids.firstIndex(of: id), let cv = collectionView else { return nil }
            return CGRect(x: 0, y: ys[i], width: cv.bounds.width, height: heights[i])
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

        /// 批量更新收尾时集合视图问「偏移该停在哪」：有我们算好的就用它（见控制器 `commit`）。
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

    // MARK: - 控制器

    final class CCSpikeListController: UIViewController, UICollectionViewDelegate {
        let store: CCSpikeStore
        private(set) var collectionView: UICollectionView!
        let layout = CCSpikeLayout()
        private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
        private(set) var looks: [String: CCSpikeLook] = [:]
        private var heights: [String: CGFloat] = [:]
        private(set) var committedIDs: [String] = []
        private(set) var following = true {
            didSet {
                if oldValue != following {
                    CCSpikeLog.followFlips.append("\(following ? "贴底" : "翻着")@\(followReason)")
                    if CCSpikeLog.followFlips.count > 12 { CCSpikeLog.followFlips.removeFirst() }
                }
            }
        }
        /// 诊断：最近一次改 `following` 的来由（第 7 轮有 1/10 次「一键到底」之后不是贴底，查是谁改的）。
        private var followReason = ""
        private var pending: [CCSpikeStore.Change] = []
        private var flushScheduled = false
        private var loaded = false
        private var rowWidth: CGFloat = 0
        private var composerHeight: CGFloat = 56
        /// 输入栏（SwiftUI）由这个控制器托管、钉在 `keyboardLayoutGuide` 顶上（Signal 的做法）。
        /// 第三轮真机：输入栏放在 SwiftUI 里靠它自己的键盘避让走，列表 inset 走 UIKit 动画块，两个时钟对不上——
        /// 一帧里输入栏挪了 67pt、列表只挪了 9pt，最后几行滑到输入栏底下最多约 280pt。放进同一个 UIKit 布局、
        /// 同一个动画块之后两者一起动。
        var composerView: AnyView?
        private var composerHost: UIHostingController<AnyView>?
        private var lastComposerTop: CGFloat = -1
        /// 程序发起的滚动动画进行中（探针据此判「静止期」）。
        private(set) var programmaticScroll = false
        private(set) var keyboardAnimating = false

        /// 往上翻着时来了几条新消息（「↓ N 条」）。
        /// 「一键到底」按钮的状态变了（显示与否、未读条数），给自检和外层用。
        var onJumpButton: ((Bool, Int) -> Void)?
        private(set) var maxSeenOseq = 0
        private(set) var unread = 0
        private(set) var jumpVisible = false
        private let jumpButton = UIButton(type: .custom)
        private let badge = UILabel()
        /// 进房间：列表第一次定好位、显示出来的那一刻（S4 计时终点）。
        var onPositioned: (() -> Void)?
        var probe: CCSpikeProbe?

        init(store: CCSpikeStore) {
            self.store = store
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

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
            cv.alpha = 0   // 定好位之前不可见（进房间不黑、不跳，§4.3）
            view.addSubview(cv)
            collectionView = cv

            let reg = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, id in
                guard let self, let look = self.looks[id] else { return }
                CCSpikeCounters.cellConfigs += 1
                cell.contentConfiguration = UIHostingConfiguration { CCSpikeRow(look: look) }.margins(.all, 0)
            }
            dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: cv) { cv, ip, id in
                cv.dequeueConfiguredReusableCell(using: reg, for: ip, item: id)
            }
            if let composerView {
                let h = UIHostingController(rootView: composerView)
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
                h.didMove(toParent: self)
                composerHost = h
            }
            setupJumpButton()
            store.onChange = { [weak self] changes in self?.enqueue(changes) }
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillChange(_:)),
                                                   name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let w = view.bounds.width
            guard w > 0 else { return }
            // 输入栏顶边变了（打字长到两三行、引用条出现）而且不在键盘动画里：当场同步改 inset，不带动画
            // 不包任何动画：如果这次布局发生在键盘的动画块里（输入栏跟着 keyboardLayoutGuide 走），
            // 这里改的 inset 和偏移就落在同一个动画里、同一条曲线（第四轮）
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

        // MARK: 进房间

        private func computeLook(_ id: String, at index: Int, ids: [String]) -> CCSpikeLook? {
            guard let r = store.row(id) else { return nil }
            let prev = index > 0 ? store.row(ids[index - 1]) : nil
            let nb = CCChatListRules.neighbors(previous: prev.map { .init(mine: $0.mine, ts: $0.ts) },
                                               current: .init(mine: r.mine, ts: r.ts))
            let style = CCSpikeMetrics.style(mine: r.mine)
            let size = CCTextMeasurer.shared.size(text: r.text, style: style,
                                                  width: CCSpikeMetrics.contentMax(rowWidth: rowWidth)) {
                CCBubbleRichText.make(r.text, style: style)
            }
            var look = CCSpikeLook(id: id, mine: r.mine, body: r.text, sending: r.sending, reactions: r.reactions,
                                   neighbors: nb, ts: r.ts, text: size)
            look.flash = looks[id]?.flash ?? false
            return look
        }

        private func setLook(_ id: String, at index: Int, ids: [String]) {
            guard let l = computeLook(id, at: index, ids: ids) else { return }
            looks[id] = l
            heights[id] = CCSpikeMetrics.rowHeight(l)
        }

        /// 进房间：所有行的高度先同步算完（布局里没有估高），提交、贴底，再显示。
        func loadAll() {
            let t0 = CACurrentMediaTime()
            let ids = store.ids
            for (i, id) in ids.enumerated() { setLook(id, at: i, ids: ids) }
            committedIDs = ids
            layout.update(ids: ids, heights: heights)
            var snap = NSDiffableDataSourceSnapshot<Int, String>()
            snap.appendSections([0])
            snap.appendItems(ids)
            UIView.performWithoutAnimation {
                dataSource.apply(snap, animatingDifferences: false)
                // 顶上留出状态栏 ＋ 原型的测试按钮那一排
                collectionView.contentInset.top = view.safeAreaInsets.top + 44
                updateBottomInset(animation: nil)
                collectionView.layoutIfNeeded()
                collectionView.contentOffset.y = maxOffset()
                collectionView.layoutIfNeeded()
            }
            following = true
            maxSeenOseq = store.latestOseq
            refreshSeenAndButton()
            collectionView.alpha = 1
            CCSpikeLog.mark("enter", ms: (CACurrentMediaTime() - t0) * 1000)
            onPositioned?()
        }

        private func remeasureAll() {
            let ids = committedIDs
            for (i, id) in ids.enumerated() { setLook(id, at: i, ids: ids) }
            commit(reconfigure: Set(ids), anchorFollow: following)
        }

        // MARK: 增量

        private func enqueue(_ changes: [CCSpikeStore.Change]) {
            pending += changes
            guard !flushScheduled else { return }
            flushScheduled = true
            // 同一个主线程回合里来的变化合成一批（§4.8）
            DispatchQueue.main.async { [weak self] in
                self?.flushScheduled = false
                self?.flush()
            }
        }

        private var userTouching: Bool { collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating }

        func flush() {
            guard loaded, !pending.isEmpty else { return }
            var now: [CCSpikeStore.Change] = []
            var later: [CCSpikeStore.Change] = []
            for c in pending {
                switch c {
                case .update(_, false): now.append(c)
                default: if userTouching || keyboardAnimating { later.append(c) } else { now.append(c) }
                }
            }
            pending = later
            guard !now.isEmpty else { return }

            let ids = store.ids
            var reconfigure = Set<String>()
            for c in now {
                switch c {
                case let .insert(id, _):
                    guard let i = ids.firstIndex(of: id) else { continue }
                    for k in CCChatListRules.neighborsAffectedByInsert(at: i, countAfterInsert: ids.count) {
                        setLook(ids[k], at: k, ids: ids)
                        if ids[k] != id { reconfigure.insert(ids[k]) }
                    }
                case let .update(id, _):
                    guard let i = ids.firstIndex(of: id) else { continue }
                    setLook(id, at: i, ids: ids)
                    reconfigure.insert(id)
                }
            }
            // 新插的行如果在本批之后又被改，只按插入处理
            let inserted = Set(ids).subtracting(committedIDs)
            reconfigure.subtract(inserted)
            committedIDs = ids
            commit(reconfigure: reconfigure, anchorFollow: following)
            refreshSeenAndButton()
        }

        /// 一批提交：记锚点 → 快照（不带动画）→ 布局 → 补偏移，同一个回合里完成。
        ///
        /// 12-16 真机第一轮：直接在 apply 之后设 `contentOffset` 被集合视图收尾批量更新时改回了原值（四项
        /// 漂移恰好等于新增内容的高度）。改法：新偏移先按我们自己的布局算好，交给布局的
        /// `targetContentOffset(forProposedContentOffset:)`——集合视图收尾时问的就是它——同时也直接设一次。
        private func commit(reconfigure: Set<String>, anchorFollow: Bool) {
            let offset = collectionView.contentOffset.y
            var anchor: (id: String, screenY: CGFloat)?
            if !anchorFollow, let r = layout.visibleRange(top: offset, bottom: offset + collectionView.bounds.height),
               r.lowerBound < layout.ids.count {
                let id = layout.ids[r.lowerBound]
                if let f = layout.frame(of: id) { anchor = (id, f.minY - offset) }
            }
            layout.update(ids: committedIDs, heights: heights)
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
            CCSpikeLog.lastCommit = "target=\(target.map { String(format: "%.1f", $0) } ?? "nil") after=\(String(format: "%.1f", collectionView.contentOffset.y)) contentH=\(String(format: "%.1f", layout.height))"
            // 集合视图可能在本回合稍后才收尾批量更新：收尾之后再清掉
            let finalTarget = target
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.layout.desiredOffsetY = nil
                // 诊断：如果集合视图在本回合之后又把偏移改走了，这里能看出来（计数 ＞ 0 就说明 target 钩子也没拦住）
                if let t = finalTarget, abs(self.collectionView.contentOffset.y - t) > 0.5 {
                    CCSpikeLog.corrections += 1
                    CCSpikeLog.lastCorrection = "want=\(t) got=\(self.collectionView.contentOffset.y)"
                }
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

        // MARK: 探针校准用（只在自检里调）

        /// 校准 A：往滚动层真实注入一帧 `dy` 的跳动（改偏移、下一帧改回），探针应当量到 ≈ dy。
        func debugInjectJump(_ dy: CGFloat) {
            collectionView.contentOffset.y += dy
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.collectionView.contentOffset.y -= dy }
        }

        /// 校准 B：模仿旧写法插一条——带动画提交、不补偿，0.1 秒后再带动画滚到底（跟旧 `ChatView` 的
        /// 隐式动画 ＋ 当场 scrollTo 打架同类）。探针应当判出漂移。
        func debugLegacyInsert(_ text: String) {
            let id = store.botReplySilently(text)
            let ids = store.ids
            if let i = ids.firstIndex(of: id) { setLook(id, at: i, ids: ids) }
            committedIDs = ids
            layout.update(ids: ids, heights: heights)
            var snap = NSDiffableDataSourceSnapshot<Int, String>()
            snap.appendSections([0])
            snap.appendItems(ids)
            dataSource.apply(snap, animatingDifferences: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                UIView.animate(withDuration: 0.35) { self.collectionView.contentOffset.y = self.maxOffset() }
            }
        }

        // MARK: 一键到底（Chris 12-16 21:10；样式照飞书：白色圆、轻阴影、双下箭头，右上角未读角标）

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
            b.accessibilityIdentifier = "spike.toBottom"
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
            // 钉在输入栏顶上，跟着键盘一起动
            if let h = composerHost {
                cons.append(b.bottomAnchor.constraint(equalTo: h.view.topAnchor, constant: -12))
            } else {
                cons.append(b.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12))
            }
            NSLayoutConstraint.activate(cons)
        }

        /// 视口里看到的最大序号推进、未读重算、按钮显隐（贴底时隐藏；往上翻离底一屏以上出现）。
        func refreshSeenAndButton() {
            guard loaded, collectionView != nil else { return }
            let off = collectionView.contentOffset.y
            if let r = layout.visibleRange(top: off, bottom: off + collectionView.bounds.height - collectionView.contentInset.bottom) {
                let seen = r.compactMap { store.row(layout.ids[$0])?.oseq }
                maxSeenOseq = CCChatListRules.updatedMaxSeen(previous: maxSeenOseq, visibleOseqs: seen)
            }
            if following { maxSeenOseq = max(maxSeenOseq, store.latestOseq) }
            unread = CCChatListRules.unread(oseqs: committedIDs.compactMap { store.row($0)?.oseq }, maxSeen: maxSeenOseq)
            let show = CCChatListRules.showsJumpButton(following: following, distanceFromBottom: distanceFromBottom,
                                                       viewportHeight: Double(collectionView.bounds.height))
            if show != jumpVisible {
                jumpVisible = show
                UIView.animate(withDuration: 0.15) { self.jumpButton.alpha = show ? 1 : 0 }
            }
            badge.isHidden = unread == 0
            badge.text = unread > 99 ? " 99+ " : " \(unread) "
            jumpButton.accessibilityValue = "unread=\(unread)"
            onJumpButton?(jumpVisible, unread)
        }

        /// 点「一键到底」：离得远先瞬移到离底一屏处，再短动画走完；到底后清零。
        func jumpToBottom(completion: (() -> Void)? = nil) {
            let vh = Double(collectionView.bounds.height)
            if let t = CCChatListRules.jumpTeleportOffset(distanceFromBottom: distanceFromBottom, viewportHeight: vh,
                                                          maxOffset: Double(maxOffset())) {
                UIView.performWithoutAnimation {
                    collectionView.contentOffset.y = CGFloat(t)
                    collectionView.layoutIfNeeded()
                }
            }
            following = true
            programmaticScroll = true
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut], animations: {
                self.collectionView.contentOffset.y = self.maxOffset()
            }, completion: { _ in
                self.programmaticScroll = false
                // 程序滚动到底：结束时再确认一次状态 ＝ 贴底（不被途中别的回调改掉）
                self.followReason = "一键到底完成"
                self.following = true
                self.maxSeenOseq = max(self.maxSeenOseq, self.store.latestOseq)
                self.refreshSeenAndButton()
                completion?()
            })
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if loaded { refreshSeenAndButton() }
        }

        // MARK: 程序滚动

        /// 自己发送：贴底时什么都不做（交给贴底提交）；往上翻着时在同一个回合里先切贴底再无动画滚到底。
        func willSendMine() {
            if !following {
                following = true
            }
        }

        func scrollToBottom(animated: Bool) {
            following = true
            if animated {
                programmaticScroll = true
                UIView.animate(withDuration: 0.25, animations: {
                    self.collectionView.contentOffset.y = self.maxOffset()
                }, completion: { _ in self.programmaticScroll = false })
            } else {
                collectionView.contentOffset.y = maxOffset()
            }
        }

        /// 往上翻 `screens` 屏（测试用）。
        func scrollUp(screens: CGFloat) {
            followReason = "测试往上翻"
            following = false
            let target = max(-collectionView.contentInset.top,
                             collectionView.contentOffset.y - screens * collectionView.bounds.height)
            collectionView.contentOffset.y = target
            refreshSeenAndButton()
        }

        /// 跳回原消息：高度全部已知，直接算目标位置，短动画滚到中间，闪一下；之后状态 ＝ 往上翻着。
        func jump(to id: String, completion: (() -> Void)? = nil) {
            guard let f = layout.frame(of: id) else { return }
            followReason = "跳回原消息"
            following = false
            let target = min(max(f.midY - collectionView.bounds.height / 2, -collectionView.contentInset.top), maxOffset())
            programmaticScroll = true
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut], animations: {
                self.collectionView.contentOffset.y = target
            }, completion: { _ in
                self.programmaticScroll = false
                self.setFlash(id, true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.setFlash(id, false) }
                completion?()
            })
        }

        private func setFlash(_ id: String, _ on: Bool) {
            guard var l = looks[id] else { return }
            l.flash = on
            looks[id] = l
            var snap = dataSource.snapshot()
            snap.reconfigureItems([id])
            UIView.performWithoutAnimation { dataSource.apply(snap, animatingDifferences: false) }
        }

        // MARK: 滚动代理

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            followReason = "开始拖动"
            following = false   // 非 idle 一律按往上翻着
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { settle() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

        private func settle() {
            // 程序发起的滚动还在走：状态由那次滚动自己定（§4.3 状态机），不按几何改
            guard !programmaticScroll else { return }
            switch CCChatListRules.onRelease(distanceFromBottom: distanceFromBottom) {
            case .snapToBottom: scrollToBottom(animated: true)
            case .browse:
                followReason = String(format: "松手离底 %.0fpt", distanceFromBottom)
                following = false
            }
            if !pending.isEmpty { flush() }
        }

        // MARK: 键盘与输入栏（inset，不改 frame）

        /// SwiftUI 量到输入栏新高度时同步调（不带动画）。
        func setComposerHeight(_ h: CGFloat) {
            guard abs(h - composerHeight) > 0.5 else { return }
            composerHeight = h
            guard loaded else { return }   // 还没进房间：进房间时一起算
            updateBottomInset(animation: nil)
        }

        @objc private func keyboardWillChange(_ n: Notification) {
            guard loaded, let info = n.userInfo else { return }
            let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            let curve = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
            CCSpikeLog.keyboardEvents += 1
            updateBottomInset(animation: (duration, curve))
        }

        /// 有键盘动画：在键盘那条曲线的动画块里让布局走到终点——输入栏跟着 layout guide 动，
        /// `viewDidLayoutSubviews` 里改的 inset 和偏移落在同一个动画里。没有动画：直接同步改。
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
                                   if !self.pending.isEmpty { self.flush() }
                               })
            } else {
                UIView.performWithoutAnimation {
                    self.view.layoutIfNeeded()
                    self.applyInsetForComposer()
                }
            }
        }

        /// 底部 inset ＝ 视图底边 − 输入栏顶边；贴底就留在底部，往上翻着就按变化量平移。不自己起动画。
        private func applyInsetForComposer() {
            guard collectionView != nil else { return }
            let top: CGFloat
            if let h = composerHost {
                top = h.view.frame.minY
            } else {
                top = view.bounds.maxY - view.safeAreaInsets.bottom - composerHeight
            }
            lastComposerTop = top
            let newBottom = max(0, view.bounds.maxY - top)
            let old = collectionView.contentInset.bottom
            guard abs(newBottom - old) > 0.5 else { return }
            let newOffset = CGFloat(CCChatListRules.offsetAfterInsetChange(
                offsetY: Double(collectionView.contentOffset.y), oldInsetBottom: Double(old),
                newInsetBottom: Double(newBottom), following: following, contentHeight: Double(layout.height),
                viewportHeight: Double(collectionView.bounds.height), insetTop: Double(collectionView.contentInset.top)))
            collectionView.contentInset.bottom = newBottom
            collectionView.verticalScrollIndicatorInsets.bottom = newBottom
            if !collectionView.isTracking { collectionView.contentOffset.y = newOffset }
            CCSpikeLog.lastKeyboard = "composerTop=\(top) insetB=\(newBottom) offset=\(newOffset)"
        }
    }

    /// 原型日志：`os_signpost` 之外再留一份文字，结果页和 JSON 用。
    @MainActor
    enum CCSpikeLog {
        static var marks: [(String, Double)] = []
        static var lastCommit = ""
        static var followFlips: [String] = []
        static var corrections = 0
        static var lastCorrection = ""
        static var keyboardEvents = 0
        static var lastKeyboard = ""
        static func mark(_ name: String, ms: Double) { marks.append((name, ms)) }
    }

    // MARK: - SwiftUI 包装

    struct CCSpikeListView: UIViewControllerRepresentable {
        let controller: CCSpikeListController
        func makeUIViewController(context: Context) -> CCSpikeListController { controller }
        func updateUIViewController(_ vc: CCSpikeListController, context: Context) {}
    }
#endif
