import Foundation

/// 聊天列表（UIKit 集合视图版，设计稿 `CloseCrab/docs/app-chat-pipeline-design.md` §4.3）里**不依赖 UIKit 的那部分规则**：
/// 贴底判定、锚点补偿怎么算、布局的纵向排布、邻居描述（时间分隔 / 连发合并）、探针怎么判「漂了没有」。
/// 纯逻辑、离线可测（`Tests/CCChatListRulesTests.swift`）。第 0 步原型（`CCSpike*`）和正式实现共用。
///
/// 坐标约定：内容坐标 y 向下为正；滚动偏移 `offsetY` 是视口顶边在内容里的 y；
/// 屏幕位置 ＝ 内容 y − offsetY（相对视口顶边）。`insetTop` / `insetBottom` 是集合视图的 contentInset。
nonisolated enum CCChatListRules {
    // MARK: - 贴底

    /// 离底 ≤ 这么多算「贴底」（§0.2 术语：贴底 ＝ 离底 ≤ 1pt）。
    static let followTolerance: Double = 1
    /// 松手时离底 ≤ 这么多就顺手吸到底（§4.3）。
    static let snapZone: Double = 40

    /// 偏移能到的最大值（滚到最底）。内容不满一屏时为 −insetTop（贴顶）——正向列表内容少时从上往下排。
    static func maxOffset(contentHeight: Double, viewportHeight: Double, insetTop: Double, insetBottom: Double) -> Double {
        max(-insetTop, contentHeight + insetBottom - viewportHeight)
    }

    /// 离底多远（≥ 0）。
    static func distanceFromBottom(offsetY: Double, contentHeight: Double, viewportHeight: Double,
                                   insetTop: Double, insetBottom: Double) -> Double {
        max(0, maxOffset(contentHeight: contentHeight, viewportHeight: viewportHeight,
                         insetTop: insetTop, insetBottom: insetBottom) - offsetY)
    }

    static func isFollowing(distanceFromBottom d: Double) -> Bool { d <= followTolerance }

    /// 用户手势结束（含惯性停下）时的判定：40pt 内 ⇒ 吸到底、贴底；否则往上翻着。
    enum ReleaseDecision: Equatable { case snapToBottom, browse }
    static func onRelease(distanceFromBottom d: Double) -> ReleaseDecision {
        d <= snapZone ? .snapToBottom : .browse
    }

    // MARK: - 「一键到底」按钮与未读角标（Chris 12-16 21:10，设计稿 §4.3「一键到底」）

    /// 离底超过这么多屏才出现（Chris：「往上翻离开底部一屏左右出现」；Telegram 是 40pt，见设计稿出处 [t23]）。
    static let jumpButtonScreens: Double = 1

    static func showsJumpButton(following: Bool, distanceFromBottom d: Double, viewportHeight: Double) -> Bool {
        !following && d > viewportHeight * jumpButtonScreens
    }

    /// 未读 ＝ 序号比「看到过的最大序号」大的行数。**按行数，不直接拿序号相减**：服务端 seq 从毫秒时间戳起步、
    /// 不连续（`app_chat_shadow.py:148-151`），相减得到的是毫秒差而不是条数；两者只在序号连续时相等。
    /// `oseqs` 按显示顺序（升序），从尾部往前数，遇到不大于 `maxSeen` 的就停。
    static func unread(oseqs: [Int], maxSeen: Int) -> Int {
        var n = 0
        for o in oseqs.reversed() {
            if o > maxSeen { n += 1 } else { break }
        }
        return n
    }

    /// 视口里看到的最大序号只增不减（往回翻不会让已读变未读）。
    static func updatedMaxSeen(previous: Int, visibleOseqs: [Int]) -> Int {
        max(previous, visibleOseqs.max() ?? previous)
    }

    /// 点「一键到底」：离底超过 `teleportScreens` 屏时先无动画瞬移到离底一屏处，再用短动画走完最后一屏；
    /// 否则直接短动画。返回瞬移目标偏移（nil ＝ 不瞬移）。
    static let teleportScreens: Double = 2
    static func jumpTeleportOffset(distanceFromBottom d: Double, viewportHeight vh: Double, maxOffset: Double) -> Double? {
        d > vh * teleportScreens ? maxOffset - vh : nil
    }

    // MARK: - 锚点补偿

    /// 一批更新之后，往上翻着时要把锚定行放回原来的屏幕位置：新偏移 ＝ 锚定行新的内容 y − 它原来的屏幕位置，
    /// 再夹到合法范围里。（贴底时直接用 `maxOffset`。）
    static func compensatedOffset(anchorOldScreenY: Double, anchorNewContentY: Double,
                                  contentHeight: Double, viewportHeight: Double,
                                  insetTop: Double, insetBottom: Double) -> Double {
        let want = anchorNewContentY - anchorOldScreenY
        let hi = maxOffset(contentHeight: contentHeight, viewportHeight: viewportHeight,
                           insetTop: insetTop, insetBottom: insetBottom)
        return min(max(want, -insetTop), hi)
    }

    /// 底部 inset 变了（键盘、输入栏行数）：贴底 ⇒ 到底；往上翻着 ⇒ 偏移跟着 inset 变化量平移（视口里的行不动）。
    static func offsetAfterInsetChange(offsetY: Double, oldInsetBottom: Double, newInsetBottom: Double,
                                       following: Bool, contentHeight: Double, viewportHeight: Double,
                                       insetTop: Double) -> Double {
        let hi = maxOffset(contentHeight: contentHeight, viewportHeight: viewportHeight,
                           insetTop: insetTop, insetBottom: newInsetBottom)
        if following { return hi }
        return min(max(offsetY + (newInsetBottom - oldInsetBottom), -insetTop), hi)
    }

    // MARK: - 新到的卡片（投屏卡跟着语音一张张到，按排序位置插在讲稿后面，不一定在最底下）

    /// 要把这张卡放进可见区，偏移该是多少；已经整张看得见 ⇒ nil（不动）。
    /// 放得下就底边对齐可见区底边（动得最少、下面的行照样露着）；比可见区还高就从卡顶看起。
    static let cardGap: Double = 8
    static func cardOffset(cardTop: Double, cardHeight: Double, offsetY: Double, contentHeight: Double,
                           viewportHeight: Double, insetTop: Double, insetBottom: Double) -> Double? {
        let visible = viewportHeight - insetTop - insetBottom
        let top = offsetY + insetTop, bottom = offsetY + viewportHeight - insetBottom
        let hi = maxOffset(contentHeight: contentHeight, viewportHeight: viewportHeight, insetTop: insetTop, insetBottom: insetBottom)
        func clamp(_ y: Double) -> Double { min(max(y, -insetTop), hi) }
        let target: Double
        if cardHeight + cardGap > visible {
            target = clamp(cardTop - cardGap - insetTop)
        } else if cardTop >= top - 1, cardTop + cardHeight <= bottom + 1 {
            return nil
        } else if cardTop < top {
            target = clamp(cardTop - cardGap - insetTop)
        } else {
            target = clamp(cardTop + cardHeight + cardGap - viewportHeight + insetBottom)
        }
        return abs(target - offsetY) > 1 ? target : nil
    }

    /// 判断 `id` 是否为最后一条真实消息行（忽略末尾挂着的「处理中」卡片）。
    static func isTailMessage(_ id: String, in rowIDs: [String]) -> Bool {
        rowIDs.last(where: { !isWorkingRow($0) }) == id
    }

    /// 画板分屏跟播某一行时应停在的 `offsetY`（`nil` 表示当前已完整可见且无需移动）。
    /// 尾部行直接贴底（`maxOffset`），保证流式增长与底部留白完整露出；
    /// 非尾部行复用 `cardOffset`（扣除上下 inset），整段放得下就完整露出，比可视区还高就对齐顶边。
    static func followLineOffset(rowTop: Double, rowHeight: Double, offsetY: Double, contentHeight: Double,
                                 viewportHeight: Double, insetTop: Double, insetBottom: Double,
                                 isTail: Bool) -> Double? {
        if isTail {
            let hi = maxOffset(contentHeight: contentHeight, viewportHeight: viewportHeight,
                               insetTop: insetTop, insetBottom: insetBottom)
            return abs(hi - offsetY) > 1 ? hi : nil
        }
        return cardOffset(cardTop: rowTop, cardHeight: rowHeight, offsetY: offsetY, contentHeight: contentHeight,
                          viewportHeight: viewportHeight, insetTop: insetTop, insetBottom: insetBottom)
    }

    // MARK: - 布局

    /// 同一发送者连续消息之间的垂直间距（pt，落在 8–12pt 合理区间）。
    static let sameSenderSpacing: Double = 10
    /// 不同发送者切换、插入时间分隔行或收件箱通知行之间的垂直间距（pt）。
    static let differentSenderSpacing: Double = 18

    /// 相邻两行之间的垂直间距（iPhone / iPad / Mac 三端共用）：
    /// - 首行无上间距（0）；
    /// - 同为 `mine` 或同为 `bot` 且不插时间分隔 ⇒ `sameSenderSpacing`（10pt）；
    /// - 不同发送者 / 插时间分隔 / `notice` 行 ⇒ `differentSenderSpacing`（18pt）。
    static func rowSpacing(previousSender: String?, currentSender: String, showsTime: Bool) -> Double {
        guard let prev = previousSender else { return 0 }
        if showsTime { return differentSenderSpacing }
        if prev == currentSender, currentSender == "mine" || currentSender == "bot" {
            return sameSenderSpacing
        }
        return differentSenderSpacing
    }

    /// 每行的内容 y（顶边）和内容总高。`heights` 按显示顺序；行与行之间 `spacing`，上下各留 `pad`。
    static func origins(heights: [Double], spacing: Double, pad: Double) -> (ys: [Double], contentHeight: Double) {
        let spacings = heights.indices.map { $0 == 0 ? 0 : spacing }
        return origins(heights: heights, spacings: spacings, pad: pad)
    }

    /// 每行的内容 y（顶边）和内容总高（支持相邻行差异化间距：`spacings[i]` 为第 i 行与第 i-1 行之间的间距）。
    static func origins(heights: [Double], spacings: [Double], pad: Double) -> (ys: [Double], contentHeight: Double) {
        var ys: [Double] = []
        ys.reserveCapacity(heights.count)
        var y = pad
        for (i, h) in heights.enumerated() {
            if i > 0 {
                y += i < spacings.count ? spacings[i] : sameSenderSpacing
            }
            ys.append(y)
            y += h
        }
        return (ys, heights.isEmpty ? 0 : y + pad)
    }

    /// 和 [top, bottom] 相交的行的下标范围（`ys` 升序）。没有相交 ⇒ nil。
    static func visibleRange(ys: [Double], heights: [Double], top: Double, bottom: Double) -> ClosedRange<Int>? {
        guard !ys.isEmpty, ys.count == heights.count else { return nil }
        // 第一个底边 > top 的
        var lo = 0, hi = ys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ys[mid] + heights[mid] > top { hi = mid } else { lo = mid + 1 }
        }
        let first = lo
        guard first < ys.count, ys[first] < bottom else { return nil }
        var last = first
        while last + 1 < ys.count, ys[last + 1] < bottom { last += 1 }
        return first ... last
    }

    // MARK: - 「处理中」卡片这一行（Chris 12-19 22:02「它本身就是蹦出来的一条序列里的消息，我滚动的时候它也得跟着大家一块滚动」）

    /// 卡片在列表里的行 id。不进仓库（它不是一条消息、没有 oseq），由列表在提交时拼到最后。
    static let workingRowID = "__cc_working__"

    static func isWorkingRow(_ id: String) -> Bool { id == workingRowID }

    /// 列表要显示的行：仓库里的消息按原顺序，bot 在干活时**最后再拼一行卡片**。
    /// 卡片永远是最后一行 —— 一轮里 bot 的回复先到时插在卡片上面（回复是仓库里的一行，卡片不在仓库里），
    /// 卡片消失时回复正好成为最后一条，不用再挪。
    static func rowIDs(messages: [String], working: Bool) -> [String] {
        working ? messages.filter { !isWorkingRow($0) } + [workingRowID] : messages.filter { !isWorkingRow($0) }
    }

    /// 这一批提交里卡片在不在：手指在屏幕上 / 键盘在动时先保持已提交的样子，停下来再一起提交 ——
    /// 跟消息的插入、删除同一条规矩（会改内容高度的变化不在拖动中提交，§4.3）。
    static func workingToCommit(desired: Bool, committed: Bool, deferring: Bool) -> Bool {
        deferring ? committed : desired
    }

    // MARK: - 邻居描述（Telegram 的思路：只有邻居变了的那一行重算）

    /// 一行用来算邻居描述的最少信息。`ts` 是秒（服务端时间；待发行用估过时差的设备时间）。
    struct Stamp: Equatable {
        var mine: Bool
        var ts: Double
    }

    /// 邻居描述：上面要不要画时间、是否跟上一条连发合并（同一侧、间隔不超过 `groupGap`）。
    struct Neighbors: Equatable {
        var showsTime: Bool
        var grouped: Bool
    }

    /// 超过这么多秒插一行时间（同现在 `ChatView` 的 300 秒）。
    static let timeGap: Double = 300
    /// 同一侧、间隔不超过这么多秒算连发。
    static let groupGap: Double = 60

    static func neighbors(previous: Stamp?, current: Stamp) -> Neighbors {
        guard let p = previous else { return Neighbors(showsTime: true, grouped: false) }
        let gap = current.ts - p.ts
        let showsTime = gap > timeGap
        return Neighbors(showsTime: showsTime, grouped: !showsTime && p.mine == current.mine && gap <= groupGap)
    }

    /// 在 `index` 插入一行后，哪些行的邻居描述可能变：它自己和它下面那一行（§4.6 第 5 条）。
    static func neighborsAffectedByInsert(at index: Int, countAfterInsert n: Int) -> [Int] {
        [index, index + 1].filter { $0 >= 0 && $0 < n }
    }

    /// 删掉 `index` 那一行之后（删除前的下标），哪一行的邻居描述可能变：原来在它下面、现在挪到 `index` 的那一行。
    static func neighborsAffectedByRemove(at index: Int, countAfterRemove n: Int) -> [Int] {
        index < n ? [index] : []
    }

    // MARK: - 探针判定（§0.2 S1 / S5 / S6 的量化口径）

    /// 一帧采样：锚定行（贴底时看最后一行底边，往上翻着时看视口里最上面那一行顶边）的屏幕位置、
    /// 这一帧是不是在「静止期」（没手指、没惯性、没程序跳转）、视口是否与内容相交、锚定行是谁。
    struct Sample: Equatable {
        var frame: Int
        var anchorID: String
        var anchorScreenY: Double
        var quiet: Bool
        var viewportHitsContent: Bool
    }

    struct Verdict: Equatable {
        /// 静止期里、锚定行没换的相邻两帧之间，屏幕位置变化的最大绝对值。
        var maxQuietDelta: Double
        /// 出现过视口与内容不相交的帧数（应为 0）。
        var blankFrames: Int
        var samples: Int

        func pass(tolerance: Double) -> Bool { maxQuietDelta <= tolerance && blankFrames == 0 && samples > 0 }
    }

    /// 锚定行换了（新行成了最后一行）不算位移：比较的是「同一个锚定行在相邻两次采样之间」挪了多少。
    /// 丢帧也照样比较——丢掉的那一帧里挪了，用户看到的仍是一跳。
    static func evaluate(_ samples: [Sample]) -> Verdict {
        var maxDelta = 0.0
        var blank = 0
        var prev: Sample?
        for s in samples {
            if !s.viewportHitsContent { blank += 1 }
            if let p = prev, p.quiet, s.quiet, p.anchorID == s.anchorID {
                maxDelta = max(maxDelta, abs(s.anchorScreenY - p.anchorScreenY))
            }
            prev = s
        }
        return Verdict(maxQuietDelta: maxDelta, blankFrames: blank, samples: samples.count)
    }
}

/// Mac 列表（`CCChatListMac`）滚动贴底状态机：把滚动位置与容器/内容尺寸变化收在同一次几何回调里，
/// 避免独立 `onScrollGeometryChange` 与 `onGeometryChange` 竞态把布局缩小误判成用户上翻；
/// 同时识别 macOS `NSScrollView` 布局缩小（输入栏变高、快捷回复条 / 播放条出现）后的回弹帧，避免末条消息被输入栏那块挡住。
/// 「处理中」卡片是列表的最后一行（12-19 22:02），出现 / 消失走 `tailChanged(isLocalSend: false)`，跟别人发来的新消息同一条规则。
nonisolated struct CCMacChatScrollState: Equatable, Sendable {
    struct Geometry: Equatable, Sendable {
        var offsetY: Double
        var contentHeight: Double
        var containerHeight: Double
        var containerWidth: Double = 0
        var insetTop: Double = 0
        var insetBottom: Double = 0

        var maxOffset: Double {
            CCChatListRules.maxOffset(contentHeight: contentHeight, viewportHeight: containerHeight,
                                      insetTop: insetTop, insetBottom: insetBottom)
        }

        var distanceFromBottom: Double {
            CCChatListRules.distanceFromBottom(offsetY: offsetY, contentHeight: contentHeight,
                                               viewportHeight: containerHeight, insetTop: insetTop,
                                               insetBottom: insetBottom)
        }
    }

    enum Action: Equatable, Sendable {
        case none
        case scrollToBottom
    }

    private struct PendingBounce: Equatable, Sendable {
        var preOffsetY: Double
        var maxDelta: Double
    }

    /// 逻辑上是否处于「贴底跟随」态。只有用户主动上翻或引用跳转才变 false，布局变化绝不误改。
    private(set) var following: Bool = true
    /// 停在一张新到的卡上（它不在最底下）。仍算「跟着看」（`following` 不变），只是不往底部拉；
    /// 用户一滚、自己发消息、bot 来新回复就解除。
    private(set) var pinnedToCard = false
    private(set) var distanceFromBottom: Double = 0
    private(set) var containerHeight: Double = 0
    /// 宽度变化（侧栏开合 / 拖窗）后延迟 `offsetY` 抖动的宽限期（秒）：期间不把非用户偏移误判成上翻。
    static let widthSettleDuration: Double = 0.6

    private var lastGeometry: Geometry?
    private var pendingBounce: PendingBounce?
    private var suppressUnfollowUntil: Double = -Double.infinity

    /// 宽度即将或刚刚变化：若当前贴底，在 `until` 之前保持贴底（用户主动滚轮会立刻清除）。
    mutating func beginWidthTransition(until: Double) {
        guard following else { return }
        suppressUnfollowUntil = max(suppressUnfollowUntil, until)
        pendingBounce = nil
    }

    mutating func geometryChanged(old: Geometry?, new: Geometry, userScrolling: Bool, now: Double? = nil) -> Action {
        let prev = lastGeometry ?? old
        let wasFollowing = following
        let newDist = new.distanceFromBottom
        lastGeometry = new
        distanceFromBottom = newDist
        containerHeight = new.containerHeight

        if pinnedToCard, !userScrolling {
            pendingBounce = nil
            return .none
        }

        if userScrolling {
            pinnedToCard = false
            pendingBounce = nil
            suppressUnfollowUntil = -Double.infinity
            // 手还没离开触控板 / 惯性没停时来了新消息：是内容变高、不是用户往上翻，原来贴底就还算贴底（松手后补到底）
            let grewUnderneath = prev.map { new.contentHeight > $0.contentHeight + 0.5 && new.offsetY >= $0.offsetY - 0.5 } ?? false
            following = newDist <= CCChatListRules.snapZone || (wasFollowing && grewUnderneath)
            return .none
        }

        // 内容不满一屏时不存在「上翻读历史」：拦住首帧 defaultScrollAnchor(.bottom) 的负 offsetY 误判，
        // 但读历史态下遇到 LazyVStack 缩窗瞬间估高塌陷不顺手翻回贴底。
        if new.maxOffset <= -new.insetTop + 0.5 {
            pendingBounce = nil
            return .none
        }

        let widthChanged = prev.map {
            $0.containerWidth > 0 && new.containerWidth > 0 && abs(new.containerWidth - $0.containerWidth) > 0.5
        } ?? false
        if widthChanged, wasFollowing, let now {
            suppressUnfollowUntil = max(suppressUnfollowUntil, now + Self.widthSettleDuration)
        }

        let layoutChanged: Bool
        if let prev {
            layoutChanged = widthChanged
                || abs(new.containerHeight - prev.containerHeight) > 0.5
                || abs(new.contentHeight - prev.contentHeight) > 0.5
                || abs(new.insetBottom - prev.insetBottom) > 0.5
        } else {
            layoutChanged = false
        }

        if layoutChanged {
            if wasFollowing {
                following = true
                if let prev {
                    let delta = max(0, new.maxOffset - prev.maxOffset)
                    if delta > 0.5 {
                        let baseOffset = pendingBounce?.preOffsetY ?? prev.offsetY
                        let accumDelta = max(delta, (pendingBounce?.maxDelta ?? 0) + delta)
                        pendingBounce = PendingBounce(preOffsetY: baseOffset, maxDelta: accumDelta)
                    } else if newDist <= CCChatListRules.followTolerance {
                        pendingBounce = nil
                    }
                }
                return newDist > CCChatListRules.followTolerance ? .scrollToBottom : .none
            }
            pendingBounce = nil
            return .none
        }

        if wasFollowing, let now, now <= suppressUnfollowUntil {
            following = true
            return newDist > CCChatListRules.followTolerance ? .scrollToBottom : .none
        }

        if newDist <= CCChatListRules.snapZone {
            following = true
            if newDist <= CCChatListRules.followTolerance { pendingBounce = nil }
            return .none
        }

        if wasFollowing, let b = pendingBounce {
            let looksLikeLayoutBounce = new.offsetY >= b.preOffsetY - 2.0 && newDist <= b.maxDelta + 2.0
            pendingBounce = nil
            if looksLikeLayoutBounce {
                following = true
                return .scrollToBottom
            }
        }

        let oldDist = prev?.distanceFromBottom ?? 0
        if newDist > oldDist + 0.5 {
            following = false
        }
        return .none
    }

    /// 列表尾部换了：新的一条消息到了，或者「处理中」卡片这一行出现 / 消失（它是最后一行，算别人发来的、`isLocalSend == false`）。
    /// 本机发送一律回到底部；其余贴底才跟，读历史时不拉回。
    /// 停在卡上时，通知行（`isNotice`，别的 bot 回报之类）和「处理中」卡片不打断。
    mutating func tailChanged(isLocalSend: Bool, isNotice: Bool = false) -> Action {
        if isLocalSend {
            following = true
            pinnedToCard = false
            return .scrollToBottom
        }
        if pinnedToCard, isNotice { return .none }
        pinnedToCard = false
        return following ? .scrollToBottom : .none
    }

    /// 跟着看的时候来了一张不在最底下的卡：停到它上面。
    mutating func pinToCard() {
        following = true
        pinnedToCard = true
        pendingBounce = nil
    }

    mutating func jumpToBottom() -> Action {
        following = true
        pinnedToCard = false
        pendingBounce = nil
        return .scrollToBottom
    }

    mutating func jumpToMessage() {
        following = false
        pinnedToCard = false
        pendingBounce = nil
    }

    mutating func resetForRoomSwitch() {
        following = true
        pinnedToCard = false
        distanceFromBottom = 0
        lastGeometry = nil
        pendingBounce = nil
        suppressUnfollowUntil = -Double.infinity
    }

    var showsJumpButton: Bool {
        CCChatListRules.showsJumpButton(following: following, distanceFromBottom: distanceFromBottom,
                                        viewportHeight: containerHeight)
    }
}
