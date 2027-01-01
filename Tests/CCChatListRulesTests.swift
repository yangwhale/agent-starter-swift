// 聊天列表纯逻辑（`CCChatListRules`，设计稿 CloseCrab docs/app-chat-pipeline-design.md §4.3 / §4.6 / §7.2）。
//
// 要钉住的：
//   ① 贴底 ＝ 离底 ≤ 1pt；松手 40pt 内吸底；内容不满一屏时最大偏移 ＝ −insetTop；
//   ② 锚点补偿：往上翻着时一批更新之后锚定行回到原屏幕位置；夹在合法范围内；
//   ③ 底部 inset 变化：贴底 ⇒ 到底；往上翻着 ⇒ 按变化量平移；
//   ④ 布局排布与可见范围；
//   ⑤ 邻居描述：时间分隔 / 连发合并；插入只影响自己和下面一行；
//   ⑥ 探针判定：锚定行换了不算位移；静止期外不计；空白帧计数；
//   ⑦ 一键到底按钮与未读；
//   ⑧ Mac 滚动状态机：输入栏那块变高 / AppKit 回弹 / 读历史不抢滚 / 主动跳转；
//   ⑨ 「处理中」卡片是列表最后一行（Chris 12-19 22:02）：出现 / 换步骤 / 回复插在上面 / 消失，贴底跟、读历史不拉回；
//   ⑩ 卡片这一行在列表里的位置（`rowIDs`）与拖动中先不提交（`workingToCommit`）。
//
// 跑法：
//   mkdir -p /tmp/swtest-list && cp VoiceAgent/CloseCrab/CCChatListRules.swift /tmp/swtest-list/
//   cp Tests/CCChatListRulesTests.swift /tmp/swtest-list/main.swift
//   docker run --rm -v /tmp/swtest-list:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCChatListRules.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond { passed += 1 } else { failed += 1; print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")") }
}
typealias L = CCChatListRules

// ① 贴底
check("最大偏移：内容超一屏", L.maxOffset(contentHeight: 2000, viewportHeight: 800, insetTop: 0, insetBottom: 100) == 1300)
check("最大偏移：内容不满一屏 ⇒ −insetTop", L.maxOffset(contentHeight: 300, viewportHeight: 800, insetTop: 10, insetBottom: 100) == -10)
let d0 = L.distanceFromBottom(offsetY: 1300, contentHeight: 2000, viewportHeight: 800, insetTop: 0, insetBottom: 100)
check("在底部 ⇒ 离底 0", d0 == 0)
check("离底 0.8 算贴底", L.isFollowing(distanceFromBottom: 0.8))
check("离底 1.5 不算贴底", !L.isFollowing(distanceFromBottom: 1.5))
check("离底不会是负数（弹性滚动超出底部）",
      L.distanceFromBottom(offsetY: 1350, contentHeight: 2000, viewportHeight: 800, insetTop: 0, insetBottom: 100) == 0)
check("松手 30pt ⇒ 吸底", L.onRelease(distanceFromBottom: 30) == .snapToBottom)
check("松手 40pt ⇒ 吸底（闭区间）", L.onRelease(distanceFromBottom: 40) == .snapToBottom)
check("松手 41pt ⇒ 往上翻着", L.onRelease(distanceFromBottom: 41) == .browse)

// ② 锚点补偿：锚定行原来在屏幕 y=120，内容上方插入 300pt 后它的内容 y 从 900 变成 1200
let off = L.compensatedOffset(anchorOldScreenY: 120, anchorNewContentY: 1200, contentHeight: 5000,
                              viewportHeight: 800, insetTop: 0, insetBottom: 100)
check("补偿后锚定行回到原屏幕位置", 1200 - off == 120, "\(off)")
let offHi = L.compensatedOffset(anchorOldScreenY: -500, anchorNewContentY: 4900, contentHeight: 5000,
                                viewportHeight: 800, insetTop: 0, insetBottom: 100)
check("补偿结果不超过最大偏移", offHi == L.maxOffset(contentHeight: 5000, viewportHeight: 800, insetTop: 0, insetBottom: 100))
let offLo = L.compensatedOffset(anchorOldScreenY: 900, anchorNewContentY: 100, contentHeight: 5000,
                                viewportHeight: 800, insetTop: 20, insetBottom: 100)
check("补偿结果不低于 −insetTop", offLo == -20)

// ③ 底部 inset 变化（键盘弹出 300pt）
let f1 = L.offsetAfterInsetChange(offsetY: 1300, oldInsetBottom: 100, newInsetBottom: 400, following: true,
                                  contentHeight: 2000, viewportHeight: 800, insetTop: 0)
check("贴底时 inset 变大 ⇒ 仍在底部", f1 == 1600, "\(f1)")
let f2 = L.offsetAfterInsetChange(offsetY: 500, oldInsetBottom: 100, newInsetBottom: 400, following: false,
                                  contentHeight: 2000, viewportHeight: 800, insetTop: 0)
check("往上翻着时按变化量平移", f2 == 800, "\(f2)")
let f3 = L.offsetAfterInsetChange(offsetY: 1500, oldInsetBottom: 400, newInsetBottom: 100, following: false,
                                  contentHeight: 2000, viewportHeight: 800, insetTop: 0)
check("往上翻着时 inset 变小，夹到新的最大偏移", f3 == 1200, "\(f3)")

// ④ 布局
let lay = L.origins(heights: [40, 60, 100], spacing: 12, pad: 8)
check("行顶边", lay.ys == [8, 60, 132], "\(lay.ys)")
check("内容总高 ＝ 最后一行底 ＋ pad", lay.contentHeight == 240, "\(lay.contentHeight)")
check("空列表内容高 0", L.origins(heights: [], spacing: 12, pad: 8).contentHeight == 0)
check("可见范围", L.visibleRange(ys: lay.ys, heights: [40, 60, 100], top: 50, bottom: 140) == 1 ... 2)
check("可见范围：完全在内容下面 ⇒ nil", L.visibleRange(ys: lay.ys, heights: [40, 60, 100], top: 300, bottom: 400) == nil)
check("可见范围：刚好卡在行缝里", L.visibleRange(ys: lay.ys, heights: [40, 60, 100], top: 49, bottom: 59) == nil)
// 大列表随机核对：二分结果与暴力一致
var hs: [Double] = []
var seed: UInt64 = 42
for _ in 0 ..< 500 { seed = seed &* 6364136223846793005 &+ 1; hs.append(Double(30 + Int(seed >> 33) % 400)) }
let big = L.origins(heights: hs, spacing: 12, pad: 8)
var agree = true
for t in stride(from: 0.0, to: big.contentHeight, by: 337) {
    let r = L.visibleRange(ys: big.ys, heights: hs, top: t, bottom: t + 800)
    let brute = big.ys.indices.filter { big.ys[$0] < t + 800 && big.ys[$0] + hs[$0] > t }
    if (r.map { Array($0) } ?? []) != brute { agree = false; break }
}
check("可见范围二分与暴力一致（500 行）", agree)

// ⑤ 邻居描述
typealias S = L.Stamp
check("第一行画时间", L.neighbors(previous: nil, current: S(mine: true, ts: 0)) == .init(showsTime: true, grouped: false))
check("同侧 30 秒内 ⇒ 连发合并、不画时间",
      L.neighbors(previous: S(mine: true, ts: 0), current: S(mine: true, ts: 30)) == .init(showsTime: false, grouped: true))
check("异侧不合并", L.neighbors(previous: S(mine: false, ts: 0), current: S(mine: true, ts: 30)).grouped == false)
check("同侧 2 分钟 ⇒ 不合并、不画时间",
      L.neighbors(previous: S(mine: true, ts: 0), current: S(mine: true, ts: 120)) == .init(showsTime: false, grouped: false))
check("隔 6 分钟 ⇒ 画时间、不合并",
      L.neighbors(previous: S(mine: true, ts: 0), current: S(mine: true, ts: 360)) == .init(showsTime: true, grouped: false))
check("插在中间 ⇒ 影响自己和下面一行", L.neighborsAffectedByInsert(at: 3, countAfterInsert: 10) == [3, 4])
check("插在末尾 ⇒ 只影响自己（≤ 2 行）", L.neighborsAffectedByInsert(at: 9, countAfterInsert: 10) == [9])
check("删掉中间一行 ⇒ 只影响挪上来的那行", L.neighborsAffectedByRemove(at: 3, countAfterRemove: 9) == [3])
check("删掉最后一行 ⇒ 不影响别的行", L.neighborsAffectedByRemove(at: 9, countAfterRemove: 9) == [])

// ⑥ 探针判定
typealias P = L.Sample
let steady = (0 ..< 10).map { P(frame: $0, anchorID: "a", anchorScreenY: 700, quiet: true, viewportHitsContent: true) }
check("纹丝不动 ⇒ 0", L.evaluate(steady).maxQuietDelta == 0 && L.evaluate(steady).pass(tolerance: 0.5))
var sink = steady
sink[5].anchorScreenY = 712   // 18:38 那种「往下蹲」
check("中途下沉 12pt ⇒ 抓到", L.evaluate(sink).maxQuietDelta == 12 && !L.evaluate(sink).pass(tolerance: 0.5))
var swap = steady
for i in 5 ..< 10 { swap[i].anchorID = "b"; swap[i].anchorScreenY = 650 }   // 新行成了最后一行：锚定行换人
check("锚定行换了不算位移", L.evaluate(swap).maxQuietDelta == 0)
var drag = steady
drag[5].quiet = false; drag[5].anchorScreenY = 400; drag[6].quiet = false; drag[6].anchorScreenY = 300
check("手指拖动期间不计", L.evaluate(drag).maxQuietDelta == 0)
var gap = steady
gap.remove(at: 5)   // 丢帧：不同帧号之间不比较
for i in 5 ..< gap.count { gap[i].anchorScreenY = 705 }   // 丢掉的那一帧里挪了 5pt，之后不动
check("跨丢帧照样比较（用户看到的仍是一跳）", L.evaluate(gap).maxQuietDelta == 5)
var black = steady
black[3].viewportHitsContent = false
check("视口落在内容外 ⇒ 记空白帧、不通过", L.evaluate(black).blankFrames == 1 && !L.evaluate(black).pass(tolerance: 0.5))
check("没有采样不算通过", !L.evaluate([]).pass(tolerance: 0.5))

// ⑦ 一键到底与未读
check("贴底时不显示", !L.showsJumpButton(following: true, distanceFromBottom: 5000, viewportHeight: 800))
check("离底半屏不显示", !L.showsJumpButton(following: false, distanceFromBottom: 400, viewportHeight: 800))
check("离底超过一屏显示", L.showsJumpButton(following: false, distanceFromBottom: 801, viewportHeight: 800))
check("未读：尾部 3 条比看到过的大", L.unread(oseqs: [1000, 2000, 3000, 4000, 5000, 6000], maxSeen: 3000) == 3)
check("未读：序号不连续也按条数（毫秒序号）", L.unread(oseqs: [1_765_000_000_123, 1_765_000_004_567, 1_765_000_009_001], maxSeen: 1_765_000_000_123) == 2)
check("未读：全看过 ⇒ 0", L.unread(oseqs: [1, 2, 3], maxSeen: 3) == 0)
check("未读：空列表 ⇒ 0", L.unread(oseqs: [], maxSeen: 0) == 0)
check("看到过的最大序号只增不减", L.updatedMaxSeen(previous: 5000, visibleOseqs: [1000, 2000]) == 5000)
check("看到更新的就推进", L.updatedMaxSeen(previous: 5000, visibleOseqs: [5000, 7000]) == 7000)
check("离底 3 屏 ⇒ 先瞬移到离底一屏", L.jumpTeleportOffset(distanceFromBottom: 2400, viewportHeight: 800, maxOffset: 10000) == 9200)
check("离底 1.5 屏 ⇒ 不瞬移，直接动画", L.jumpTeleportOffset(distanceFromBottom: 1200, viewportHeight: 800, maxOffset: 10000) == nil)

// ⑧ Mac 滚动状态机（CCMacChatScrollState）：输入栏那块（多行输入 / 快捷回复条 / 播放条）变高 / 再变高 / AppKit 回弹 / 收回 / 读历史不抢滚 / 主动跳转
//    卡片 12-19 22:02 起进了列表，不再挤可视区；这里的「可视区缩小」现在来自输入栏那块
typealias MG = CCMacChatScrollState.Geometry
do {
    var s = CCMacChatScrollState()
    let g0 = MG(offsetY: 1000, contentHeight: 1500, containerHeight: 500)
    check("Mac 初始贴底", s.geometryChanged(old: nil, new: g0, userScrolling: false) == .none && s.following)

    // 输入栏那块变高：容器缩小 90pt，但 offset 还没动（原竞态场景）⇒ 保持贴底并要求滚底
    let gAppear = MG(offsetY: 1000, contentHeight: 1500, containerHeight: 410)
    check("Mac 输入栏变高不误判上翻且滚底",
          s.geometryChanged(old: g0, new: gAppear, userScrolling: false) == .scrollToBottom && s.following)

    // 滚底落地
    let gAppearSettled = MG(offsetY: 1090, contentHeight: 1500, containerHeight: 410)
    check("Mac 输入栏变高滚底落地", s.geometryChanged(old: gAppear, new: gAppearSettled, userScrolling: false) == .none && s.following)

    // 输入栏再变高（再缩 55pt）：先按 defaultScrollAnchor 到了 1145，再被 NSScrollView 弹回 1090
    let gGrow1 = MG(offsetY: 1145, contentHeight: 1500, containerHeight: 355)
    check("Mac 输入栏再变高首帧贴底", s.geometryChanged(old: gAppearSettled, new: gGrow1, userScrolling: false) == .none && s.following)
    let gGrowBounce = MG(offsetY: 1090, contentHeight: 1500, containerHeight: 355)
    check("Mac 输入栏再变高 AppKit 回弹被识别并拉回底",
          s.geometryChanged(old: gGrow1, new: gGrowBounce, userScrolling: false) == .scrollToBottom && s.following)
    let gGrowSettled = MG(offsetY: 1145, contentHeight: 1500, containerHeight: 355)
    check("Mac 输入栏再变高拉回落地", s.geometryChanged(old: gGrowBounce, new: gGrowSettled, userScrolling: false) == .none && s.following)

    // 输入栏收回：容器恢复 500pt，继续贴底
    let gHide = MG(offsetY: 1000, contentHeight: 1500, containerHeight: 500)
    check("Mac 输入栏收回恢复贴底", s.geometryChanged(old: gGrowSettled, new: gHide, userScrolling: false) == .none && s.following)

    // 用户上翻读历史（超一屏）⇒ 解除贴底、显示回到底部按钮
    let gUp = MG(offsetY: 400, contentHeight: 1500, containerHeight: 500)
    check("Mac 用户上翻解除贴底", s.geometryChanged(old: gHide, new: gUp, userScrolling: true) == .none && !s.following)
    check("Mac 上翻超一屏显示跳底按钮", s.showsJumpButton)

    // 读历史时输入栏变高 / 收回 / bot 来新消息 ⇒ 全都不抢滚
    let gHistCard = MG(offsetY: 400, contentHeight: 1500, containerHeight: 410)
    check("Mac 读历史时输入栏变高不抢滚", s.geometryChanged(old: gUp, new: gHistCard, userScrolling: false) == .none && !s.following)
    check("Mac 读历史时 bot 新消息不拉回", s.tailChanged(isLocalSend: false) == .none && !s.following)
    let gHistNewContent = MG(offsetY: 400, contentHeight: 1620, containerHeight: 410)
    check("Mac 读历史时内容变高不抢滚", s.geometryChanged(old: gHistCard, new: gHistNewContent, userScrolling: false) == .none && !s.following)
    let gHistHide = MG(offsetY: 400, contentHeight: 1620, containerHeight: 500)
    check("Mac 读历史时输入栏收回不抢滚", s.geometryChanged(old: gHistNewContent, new: gHistHide, userScrolling: false) == .none && !s.following)

    // 读历史时用户发消息 ⇒ 立刻跟底
    check("Mac 读历史时本机发送跟底", s.tailChanged(isLocalSend: true) == .scrollToBottom && s.following)

    // 引用跳转 ⇒ 解除贴底
    s.jumpToMessage()
    check("Mac 引用跳转解除贴底", !s.following)

    // 主动点跳底按钮 ⇒ 恢复贴底并滚底
    check("Mac 主动跳底恢复贴底", s.jumpToBottom() == .scrollToBottom && s.following)
    check("Mac 贴底后隐藏跳底按钮", !s.showsJumpButton)

    // 非 phase 的滚动条拖拽上翻也能解除贴底
    let gBot = MG(offsetY: 1120, contentHeight: 1620, containerHeight: 500)
    _ = s.geometryChanged(old: gHistHide, new: gBot, userScrolling: false)
    let gBarUp = MG(offsetY: 700, contentHeight: 1620, containerHeight: 500)
    check("Mac 拖滚动条上翻解除贴底", s.geometryChanged(old: gBot, new: gBarUp, userScrolling: false) == .none && !s.following)

    // 内容不满一屏时输入栏变高保持贴底且不误滚
    var short = CCMacChatScrollState()
    let s0 = MG(offsetY: 0, contentHeight: 200, containerHeight: 500)
    _ = short.geometryChanged(old: nil, new: s0, userScrolling: false)
    let s1 = MG(offsetY: 0, contentHeight: 200, containerHeight: 410)
    check("Mac 内容不满一屏输入栏变高保持贴底", short.geometryChanged(old: s0, new: s1, userScrolling: false) == .none && short.following)
}

// ⑨ 「处理中」卡片是列表的最后一行（Chris 12-19 22:02「它本身就是蹦出来的一条序列里的消息，我滚动的时候它也得跟着大家一块滚动」）。
//    原来卡片钉在输入栏上方、出现 / 消失时挤可视区（12-19 21:35 的 `workingCardChanged`），现在它出现 / 消失 ＝ 列表尾部多一行 / 少一行，
//    走 `tailChanged(isLocalSend: false)`，跟别人发来的新消息同一条规则；可视区高度一轮里一直不变。
//    原来覆盖的场景逐条改写：贴底时出现 / 消失都贴底、同帧落地不再滚、晚一帧几何兜底、换步骤不滚、回复到了仍贴底、
//    消失只收一次不回弹、读历史两样都不拉回；新增：读历史时回复插在卡片上面不拉回、读历史时本机发送照样回底。
do {
    let cardH = 150.0   // 卡片这一行（固定高）＋ 行间距
    let vh = 500.0      // 可视区：卡片在列表里，一轮里不变
    var s = CCMacChatScrollState()
    let g0 = MG(offsetY: 1000, contentHeight: 1500, containerHeight: vh)
    _ = s.geometryChanged(old: nil, new: g0, userScrolling: false)
    // Chris 发一句：本机发送 ⇒ 滚底，内容高 60
    check("卡片前本机发送滚底", s.tailChanged(isLocalSend: true) == .scrollToBottom)
    let gSent = MG(offsetY: 1060, contentHeight: 1560, containerHeight: vh)
    check("本机发送落地贴底", s.geometryChanged(old: g0, new: gSent, userScrolling: false) == .none && s.following)

    // 卡片这一行出现：尾部多一行 ⇒ 贴底就跟（同一个事务滚底）
    check("贴底时卡片行出现：滚底", s.tailChanged(isLocalSend: false) == .scrollToBottom && s.following)
    // 滚底跟内容变高同一帧落地（底部锚点）：offset 已经是新底 ⇒ 几何回调什么都不用做
    let gCard = MG(offsetY: 1060 + cardH, contentHeight: 1560 + cardH, containerHeight: vh)
    check("卡片行出现与滚底同帧落地：贴底、不再滚", s.geometryChanged(old: gSent, new: gCard, userScrolling: false) == .none && s.following)
    check("卡片行出现后它就是最底下那一行（离底 0）", s.distanceFromBottom == 0)
    // 万一滚底没赶上同一帧（offset 还在旧位置，卡片在视口下面）：几何回调兜底，仍然滚底、仍然贴底
    var late = CCMacChatScrollState()
    let gLate = MG(offsetY: 1060, contentHeight: 1560 + cardH, containerHeight: vh)
    _ = late.geometryChanged(old: nil, new: gSent, userScrolling: false)
    check("滚底晚一帧时几何回调兜底", late.geometryChanged(old: gSent, new: gLate, userScrolling: false) == .scrollToBottom && late.following)

    // 卡片里换步骤：行高固定 ⇒ 几何不变 ⇒ 不滚、不改贴底
    var stepOK = true
    for _ in 0 ..< 10 where !(s.geometryChanged(old: gCard, new: gCard, userScrolling: false) == .none && s.following) { stepOK = false }
    check("换步骤几何不变不滚（10 次）", stepOK)
    check("换步骤可视区不变", s.containerHeight == vh)

    // bot 回复在卡片还在时到了：插在卡片上面（最后一条消息换了）⇒ 贴底仍跟
    check("卡片在时 bot 回复（插在卡片上面）跟底", s.tailChanged(isLocalSend: false) == .scrollToBottom)
    let gReply = MG(offsetY: 1060 + cardH + 80, contentHeight: 1640 + cardH, containerHeight: vh)
    check("卡片在时 bot 回复落地贴底", s.geometryChanged(old: gCard, new: gReply, userScrolling: false) == .none && s.following)

    // 卡片这一行消失：尾部少一行 ⇒ 贴底就跟；内容变矮、offset 被夹到新底（回复正好是最后一条）
    check("贴底时卡片行消失：滚底", s.tailChanged(isLocalSend: false) == .scrollToBottom && s.following)
    let gGone = MG(offsetY: 1140, contentHeight: 1640, containerHeight: vh)
    check("卡片行消失只收一次：贴底、不滚", s.geometryChanged(old: gReply, new: gGone, userScrolling: false) == .none && s.following)
    check("卡片行消失后离底 0", s.distanceFromBottom == 0)
    check("卡片行消失后静止帧不再滚（不往回弹）", s.geometryChanged(old: gGone, new: gGone, userScrolling: false) == .none && s.following)

    // 读历史：卡片出现 / 换步骤 / 回复插在它上面 / 消失，都不拉回底部、offset 不动（正在看的内容不跳）
    let gUp = MG(offsetY: 300, contentHeight: 1640, containerHeight: vh)
    _ = s.geometryChanged(old: gGone, new: gUp, userScrolling: true)
    check("上翻后不贴底", !s.following)
    check("读历史时卡片行出现不拉回", s.tailChanged(isLocalSend: false) == .none && !s.following)
    let gUpCard = MG(offsetY: 300, contentHeight: 1640 + cardH, containerHeight: vh)
    check("读历史时卡片行出现几何不拉回", s.geometryChanged(old: gUp, new: gUpCard, userScrolling: false) == .none && !s.following)
    check("读历史时换步骤不拉回", s.geometryChanged(old: gUpCard, new: gUpCard, userScrolling: false) == .none && !s.following)
    check("读历史时回复插在卡片上面不拉回", s.tailChanged(isLocalSend: false) == .none && !s.following)
    let gUpReply = MG(offsetY: 300, contentHeight: 1720 + cardH, containerHeight: vh)
    check("读历史时回复落地几何不拉回", s.geometryChanged(old: gUpCard, new: gUpReply, userScrolling: false) == .none && !s.following)
    check("读历史时卡片行消失不拉回", s.tailChanged(isLocalSend: false) == .none && !s.following)
    let gUpGone = MG(offsetY: 300, contentHeight: 1720, containerHeight: vh)
    check("读历史时卡片行消失几何不拉回", s.geometryChanged(old: gUpReply, new: gUpGone, userScrolling: false) == .none && !s.following)
    check("读历史时跳底按钮还在", s.showsJumpButton)

    // 读历史时 bot 在忙、本机又发一句（排队那条，插在卡片上面）⇒ 本机发送照样回底
    _ = s.geometryChanged(old: gUpGone, new: gUpCard, userScrolling: false)
    check("卡片在时读历史本机发送回底", s.tailChanged(isLocalSend: true) == .scrollToBottom && s.following)
}

// ⑩ 卡片这一行在列表里的位置（`rowIDs`）：永远最后一行；回复先到插在它上面；卡片消失时回复是最后一条
do {
    let W = L.workingRowID
    check("不在忙：只有消息", L.rowIDs(messages: ["a", "b"], working: false) == ["a", "b"])
    check("在忙：卡片拼在最后", L.rowIDs(messages: ["a", "b"], working: true) == ["a", "b", W])
    check("空房间在忙：只有卡片一行", L.rowIDs(messages: [], working: true) == [W])
    check("空房间不在忙：空", L.rowIDs(messages: [], working: false).isEmpty)
    // 一轮：Chris 发 m → 卡片出现 → 回复 r 到了（仓库里多一行）→ 卡片消失
    let t1 = L.rowIDs(messages: ["a", "m"], working: true)
    let t2 = L.rowIDs(messages: ["a", "m", "r"], working: true)
    let t3 = L.rowIDs(messages: ["a", "m", "r"], working: false)
    check("卡片出现在最后一条消息下面", t1 == ["a", "m", W])
    check("回复插在卡片上面、卡片仍是最后", t2 == ["a", "m", "r", W])
    check("回复插入只在卡片前多一行（卡片上面的行不动）", Array(t2.prefix(2)) == Array(t1.prefix(2)) && t2.last == W)
    check("卡片消失后回复就是最后一条", t3.last == "r" && !t3.contains(W))
    check("卡片消失不挪别的行", t3 == Array(t2.dropLast()))
    // 一轮里多条回复 / 提示行：都排在卡片上面
    check("多条回复都在卡片上面", L.rowIDs(messages: ["m", "r1", "n", "r2"], working: true) == ["m", "r1", "n", "r2", W])
    // 仓库里万一混进了卡片 id（不该有）：不重复、仍只在最后
    check("卡片 id 不重复", L.rowIDs(messages: ["a", W, "b"], working: true) == ["a", "b", W])
    check("卡片 id 不在忙时不出现", L.rowIDs(messages: ["a", W], working: false) == ["a"])
    check("认得卡片行", L.isWorkingRow(W) && !L.isWorkingRow("ccr-1") && !L.isWorkingRow(""))
    check("卡片 id 不会撞服务端行 id 前缀", !W.hasPrefix("ccr-") && !W.hasPrefix("cca-") && !W.hasPrefix("ccn-"))

    // 拖动 / 键盘动画中先不提交卡片的出现 / 消失（跟消息插入删除同一条），停下来再提交 —— 2×2×2 真值表
    for desired in [false, true] {
        for committed in [false, true] {
            check("不在拖动：照目标提交 d=\(desired) c=\(committed)",
                  L.workingToCommit(desired: desired, committed: committed, deferring: false) == desired)
            check("拖动中：保持已提交 d=\(desired) c=\(committed)",
                  L.workingToCommit(desired: desired, committed: committed, deferring: true) == committed)
        }
    }
    // 拖动中卡片出现又消失（一轮很短）：始终不提交，停下来时也已经不在 ⇒ 列表没闪一下
    var committed = false
    for (desired, deferring) in [(true, true), (true, true), (false, true), (false, false)] {
        committed = L.workingToCommit(desired: desired, committed: committed, deferring: deferring)
    }
    check("拖动中一闪而过的一轮不进列表", committed == false)
    // 拖动中出现、停下来还在 ⇒ 停下来那一批提交
    committed = false
    var seq: [Bool] = []
    for (desired, deferring) in [(true, true), (true, true), (true, false)] {
        committed = L.workingToCommit(desired: desired, committed: committed, deferring: deferring)
        seq.append(committed)
    }
    check("拖动中出现、松手后提交", seq == [false, false, true])
}

// ⑪ 连续消息垂直间距（同发送者 10pt，不同发送者 / 时间分隔 / 收件箱通知 18pt）
do {
    check("同发送者间距在 8–12pt 之间", L.sameSenderSpacing >= 8 && L.sameSenderSpacing <= 12, "\(L.sameSenderSpacing)")
    check("不同发送者间距大于同发送者", L.differentSenderSpacing > L.sameSenderSpacing,
          "\(L.differentSenderSpacing) vs \(L.sameSenderSpacing)")
    check("首行无上间距", L.rowSpacing(previousSender: nil, currentSender: "bot", showsTime: true) == 0)
    check("同 bot 连续两条回复（不插时间）⇒ 10pt",
          L.rowSpacing(previousSender: "bot", currentSender: "bot", showsTime: false) == L.sameSenderSpacing)
    check("同 mine 连续两条消息（不插时间）⇒ 10pt",
          L.rowSpacing(previousSender: "mine", currentSender: "mine", showsTime: false) == L.sameSenderSpacing)
    check("不同发送者 mine → bot ⇒ 18pt",
          L.rowSpacing(previousSender: "mine", currentSender: "bot", showsTime: false) == L.differentSenderSpacing)
    check("不同发送者 bot → mine ⇒ 18pt",
          L.rowSpacing(previousSender: "bot", currentSender: "mine", showsTime: false) == L.differentSenderSpacing)
    check("同发送者但带时间分隔 ⇒ 18pt",
          L.rowSpacing(previousSender: "bot", currentSender: "bot", showsTime: true) == L.differentSenderSpacing)
    check("notice 行一律用不同发送者间距 ⇒ 18pt",
          L.rowSpacing(previousSender: "notice", currentSender: "notice", showsTime: false) == L.differentSenderSpacing)

    // 差异化间距布局计算：mine(40) → bot(80) → bot(60) → mine(40)
    // ys: [8, 8+40+18=66, 66+80+10=156, 156+60+18=234], contentHeight: 234+40+8=282
    let gaps = [
        L.rowSpacing(previousSender: nil, currentSender: "mine", showsTime: true),
        L.rowSpacing(previousSender: "mine", currentSender: "bot", showsTime: false),
        L.rowSpacing(previousSender: "bot", currentSender: "bot", showsTime: false),
        L.rowSpacing(previousSender: "bot", currentSender: "mine", showsTime: false),
    ]
    let diffLay = L.origins(heights: [40, 80, 60, 40], spacings: gaps, pad: 8)
    check("差异化间距行顶边准确", diffLay.ys == [8, 66, 156, 234], "\(diffLay.ys)")
    check("差异化间距内容总高准确", diffLay.contentHeight == 282, "\(diffLay.contentHeight)")
}

// 手还没离开触控板时来了新消息（Chris 12-29 18:35）：内容在底下变高、位置没往上，原来贴底就还算贴底；真往上翻才解除
do {
    typealias G = CCMacChatScrollState.Geometry
    var s = CCMacChatScrollState()
    let a = G(offsetY: 1530, contentHeight: 2000, containerHeight: 470)
    _ = s.geometryChanged(old: nil, new: a, userScrolling: false)
    let grown = G(offsetY: 1530, contentHeight: 2300, containerHeight: 470)
    _ = s.geometryChanged(old: a, new: grown, userScrolling: true)
    check("惯性中来新消息仍算贴底", s.following)
    let up = G(offsetY: 1400, contentHeight: 2300, containerHeight: 470)
    _ = s.geometryChanged(old: grown, new: up, userScrolling: true)
    check("接着往上翻就解除贴底", !s.following)
    _ = s.geometryChanged(old: up, new: G(offsetY: 1400, contentHeight: 2600, containerHeight: 470), userScrolling: true)
    check("读历史时来消息不会变回贴底", !s.following)
}

// 投屏卡跟着语音到，插在讲稿后面、不一定在最底下（handoff §13.5）
do {
    func off(_ top: Double, _ h: Double, at y: Double) -> Double? {
        CCChatListRules.cardOffset(cardTop: top, cardHeight: h, offsetY: y, contentHeight: 3000, viewportHeight: 600, insetTop: 0, insetBottom: 100)
    }
    check("卡片整张看得见就不动", off(2600, 300, at: 2500) == nil)
    check("卡片在上面放得下：顶边对齐", off(2000, 300, at: 2500) == 1992)
    check("卡片在下面放得下：底边露全", off(2600, 300, at: 2000) == 2408)
    check("比可见区高：从卡顶看起", off(2100, 700, at: 2500) == 2092)
    check("已经从卡顶看着高卡：不动", off(2100, 700, at: 2092) == nil)

    typealias G = CCMacChatScrollState.Geometry
    var s = CCMacChatScrollState()
    let bottom = G(offsetY: 1530, contentHeight: 2000, containerHeight: 470)
    _ = s.geometryChanged(old: nil, new: bottom, userScrolling: false)
    s.pinToCard()
    let onCard = G(offsetY: 1200, contentHeight: 2000, containerHeight: 470)
    check("停到卡上不往回拉、仍算跟着看", s.geometryChanged(old: bottom, new: onCard, userScrolling: false) == .none && s.following && s.pinnedToCard)
    check("停在卡上时来通知行不打断", s.tailChanged(isLocalSend: false, isNotice: true) == .none && s.pinnedToCard)
    check("停在卡上时播放条出现不往回拉",
          s.geometryChanged(old: onCard, new: G(offsetY: 1200, contentHeight: 2000, containerHeight: 410), userScrolling: false) == .none)
    check("bot 来新回复就回到底部", s.tailChanged(isLocalSend: false) == .scrollToBottom && !s.pinnedToCard)
    s.pinToCard()
    _ = s.geometryChanged(old: onCard, new: G(offsetY: 1100, contentHeight: 2000, containerHeight: 470), userScrolling: true)
    check("停在卡上时用户往上翻 ⇒ 解除", !s.pinnedToCard && !s.following)
}

// ⑫ Mac 宽度变化（侧栏开合 / 拖窗）与首帧负 offsetY 不误解除贴底（2026-12-31）
do {
    typealias G = CCMacChatScrollState.Geometry
    var s = CCMacChatScrollState()
    let g0 = G(offsetY: 67874, contentHeight: 68418, containerHeight: 544, containerWidth: 992)
    _ = s.geometryChanged(old: nil, new: g0, userScrolling: false, now: 10.0)
    // 宽度收窄瞬间 contentHeight 未变、offsetY 被系统上推 600pt ⇒ 不误判上翻且滚底
    let gNarrow = G(offsetY: 67272, contentHeight: 68418, containerHeight: 544, containerWidth: 404)
    check("⭐ 侧栏收窄首帧 offsetY 偏移不误判上翻",
          s.geometryChanged(old: g0, new: gNarrow, userScrolling: false, now: 10.1) == .scrollToBottom && s.following)
    // 宽度停住后的宽限期内（0.6s）再次延迟偏移仍保持贴底
    let gLate = G(offsetY: 67000, contentHeight: 68418, containerHeight: 544, containerWidth: 404)
    check("⭐ 宽度变化宽限期内延迟偏移仍保持贴底",
          s.geometryChanged(old: gNarrow, new: gLate, userScrolling: false, now: 10.5) == .scrollToBottom && s.following)
    // 宽限期过后非布局偏移（拖滚动条上翻）照常解除贴底
    let gAfter = G(offsetY: 60000, contentHeight: 68418, containerHeight: 544, containerWidth: 404)
    check("⭐ 宽限期过后拖滚动条上翻照常解除贴底",
          s.geometryChanged(old: gLate, new: gAfter, userScrolling: false, now: 12.0) == .none && !s.following)
    // 读历史态下宽度变化不抢滚到底部
    s.beginWidthTransition(until: 12.8)
    let gHistWide = G(offsetY: 60000, contentHeight: 68418, containerHeight: 544, containerWidth: 992)
    check("⭐ 读历史时宽度变化保持不贴底且不抢滚",
          s.geometryChanged(old: gAfter, new: gHistWide, userScrolling: false, now: 12.2) == .none && !s.following)
    // 宽限期内用户主动滚动立刻解除贴底
    _ = s.jumpToBottom()
    s.beginWidthTransition(until: 15.0)
    let gUser = G(offsetY: 60000, contentHeight: 68418, containerHeight: 544, containerWidth: 992)
    check("⭐ 宽度变化宽限期内用户主动上翻立刻解除贴底",
          s.geometryChanged(old: g0, new: gUser, userScrolling: true, now: 14.5) == .none && !s.following)
    // 首帧内容不满一屏且 defaultScrollAnchor 报负 offsetY ⇒ 保持贴底
    var short = CCMacChatScrollState()
    let sh0 = G(offsetY: -536, contentHeight: 40, containerHeight: 576, containerWidth: 992)
    let sh1 = G(offsetY: -1072, contentHeight: 40, containerHeight: 576, containerWidth: 992)
    _ = short.geometryChanged(old: nil, new: sh0, userScrolling: false, now: 1.0)
    check("⭐ 内容不满一屏时负 offsetY 抖动不误判上翻",
          short.geometryChanged(old: sh0, new: sh1, userScrolling: false, now: 1.1) == .none && short.following)
    // 读历史态下缩窗瞬间 LazyVStack 估高塌陷到不满一屏 ⇒ 不顺手翻回贴底
    short.jumpToMessage()
    check("⭐ 读历史态下内容高瞬间塌陷不误翻回贴底",
          short.geometryChanged(old: sh1, new: sh0, userScrolling: false, now: 1.2) == .none && !short.following)
}

// MARK: - 画板分屏跟播滚动（followLineOffset / isTailMessage）
do {
    let w = CCChatListRules.workingRowID
    check("isTailMessage 忽略末尾处理中卡片",
          CCChatListRules.isTailMessage("ccr-2", in: ["ccr-1", "ccr-2", w])
          && !CCChatListRules.isTailMessage("ccr-1", in: ["ccr-1", "ccr-2", w])
          && CCChatListRules.isTailMessage("ccr-2", in: ["ccr-1", "ccr-2"]))
    // 尾部行半露在底部 ⇒ 直接滚到 maxOffset（2000 + 100 - 600 = 1500）
    let tailTarget = CCChatListRules.followLineOffset(
        rowTop: 1850, rowHeight: 150, offsetY: 1350, contentHeight: 2000,
        viewportHeight: 600, insetTop: 0, insetBottom: 100, isTail: true
    )
    check("followLineOffset 尾部行滚到 maxOffset", tailTarget == 1500)
    // 尾部行已在 maxOffset ⇒ nil
    check("followLineOffset 尾部行已贴底不重复滚",
          CCChatListRules.followLineOffset(
            rowTop: 1850, rowHeight: 150, offsetY: 1500, contentHeight: 2000,
            viewportHeight: 600, insetTop: 0, insetBottom: 100, isTail: true
          ) == nil)
    // 非尾部行被底部输入栏（insetBottom=100）裁掉一半 ⇒ 滚到底边完整露出
    let midTarget = CCChatListRules.followLineOffset(
        rowTop: 1200, rowHeight: 160, offsetY: 800, contentHeight: 2000,
        viewportHeight: 600, insetTop: 0, insetBottom: 100, isTail: false
    )
    check("followLineOffset 非尾部行扣除输入栏 inset 完整露出",
          midTarget != nil && midTarget! >= 1200 + 160 - (600 - 100) && midTarget! <= 1500)
    // 非尾部行已完整在可视区内 ⇒ nil
    check("followLineOffset 非尾部行已完整可见不抖动",
          CCChatListRules.followLineOffset(
            rowTop: 900, rowHeight: 120, offsetY: 800, contentHeight: 2000,
            viewportHeight: 600, insetTop: 0, insetBottom: 100, isTail: false
          ) == nil)
    // 非尾部行比可视区（500）还高 ⇒ 对齐顶边附近
    let tallTarget = CCChatListRules.followLineOffset(
        rowTop: 1100, rowHeight: 650, offsetY: 800, contentHeight: 2500,
        viewportHeight: 600, insetTop: 0, insetBottom: 100, isTail: false
    )
    check("followLineOffset 超高行对齐顶边",
          tallTarget != nil && tallTarget! <= 1100 && tallTarget! >= 1070)
}

print("CCChatListRules: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
