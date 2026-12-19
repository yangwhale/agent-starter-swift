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

    // MARK: - 布局

    /// 每行的内容 y（顶边）和内容总高。`heights` 按显示顺序；行与行之间 `spacing`，上下各留 `pad`。
    static func origins(heights: [Double], spacing: Double, pad: Double) -> (ys: [Double], contentHeight: Double) {
        var ys: [Double] = []
        ys.reserveCapacity(heights.count)
        var y = pad
        for (i, h) in heights.enumerated() {
            ys.append(y)
            y += h
            if i < heights.count - 1 { y += spacing }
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
/// 同时识别 macOS `NSScrollView` 布局缩小后的回弹帧，避免末条消息被底部「处理中」卡片挡住。
nonisolated struct CCMacChatScrollState: Equatable, Sendable {
    struct Geometry: Equatable, Sendable {
        var offsetY: Double
        var contentHeight: Double
        var containerHeight: Double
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
    private(set) var distanceFromBottom: Double = 0
    private(set) var containerHeight: Double = 0
    private var lastGeometry: Geometry?
    private var pendingBounce: PendingBounce?

    mutating func geometryChanged(old: Geometry?, new: Geometry, userScrolling: Bool) -> Action {
        let prev = lastGeometry ?? old
        let wasFollowing = following
        let newDist = new.distanceFromBottom
        lastGeometry = new
        distanceFromBottom = newDist
        containerHeight = new.containerHeight

        if userScrolling {
            pendingBounce = nil
            following = newDist <= CCChatListRules.snapZone
            return .none
        }

        let layoutChanged: Bool
        if let prev {
            layoutChanged = abs(new.containerHeight - prev.containerHeight) > 0.5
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

    mutating func tailChanged(isLocalSend: Bool) -> Action {
        if isLocalSend {
            following = true
            return .scrollToBottom
        }
        return following ? .scrollToBottom : .none
    }

    /// 「处理中」卡片出现 / 消失（Chris 12-19 21:35：「还是会盖住我说的话」）。卡片固定在输入栏上方、
    /// 高度从出现起就是最大值（`CCWorkingCardRules`），所以一轮里列表可视区只矮一次、高一次。
    /// 贴底时**跟卡片同一个事务**就滚到底，不等下一次几何回调 —— 几何回调里的滚底要晚一帧，
    /// 那一帧卡片已经画出来、Chris 刚发的那句还压在它底下。几何回调那条路照旧兜底（两次滚底在底部是幂等的）。
    /// 读历史（不贴底）时什么都不做：卡片出现 / 消失都不能把人拉回底部。
    func workingCardChanged() -> Action {
        following ? .scrollToBottom : .none
    }

    mutating func jumpToBottom() -> Action {
        following = true
        pendingBounce = nil
        return .scrollToBottom
    }

    mutating func jumpToMessage() {
        following = false
        pendingBounce = nil
    }

    mutating func resetForRoomSwitch() {
        following = true
        distanceFromBottom = 0
        lastGeometry = nil
        pendingBounce = nil
    }

    var showsJumpButton: Bool {
        CCChatListRules.showsJumpButton(following: following, distanceFromBottom: distanceFromBottom,
                                        viewportHeight: containerHeight)
    }
}
