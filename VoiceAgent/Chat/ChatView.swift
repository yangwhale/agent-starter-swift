import LiveKitComponents
import SwiftUI

struct ChatView: View {
    /// ⚠️ **这是全 app 唯一一个该保留 `@EnvironmentObject Session` 的地方。**
    ///
    /// 它显示的就是 `session.messages`，而那个属性没有镜像可读 ——
    /// 字幕本来就得跟着消息流走。代价（跟着 Session 每条变化重算）
    /// 在这里可以接受，因为**只有打开字幕时它才在视图树上**。
    ///
    /// 其余 8 处订阅都已经拆掉了，理由见 `CCRoomSlot` 里那段 ⛔。
    @EnvironmentObject private var session: Session
    @Environment(CCRoomSlot.self) private var slot
    /// 打开步骤详情页（手机 push / Mac 抽屉，见 `CCStepsView.swift`）。nil ＝ 这套布局没有详情页：
    /// 「处理中」卡片不可点、回复下面不挂「N 步 ›」—— 跟原来一样。
    @Environment(\.ccOpenSteps) private var openSteps
    /// 正文字号：iOS 跟系统「字体大小」走（动态字体，基准值是飞书移动端的 16）；Mac 恒等于 14。见 `CCChatType`。
    @ScaledMetric(relativeTo: .body) private var bodySize = CCChatType.bodySize
    /// 行高跟字号同比例长（飞书 PC 22/14、移动端 24/16）。
    private var bodyLineSpacing: CGFloat { CCChatType.lineSpacing(for: bodySize) }

    /// 聊天框里的一行：一条文字（bot 回复 / 你打的字 / 语音助手转写），或者按住说话发出去的一段原声。
    ///
    /// 原来直接用 LiveKitComponents 的 `ChatScrollView`，它只认 `session.messages`，塞不进本地的
    /// 语音气泡（Chris 12-07 17:30 要在聊天框里回放自己录的原声）。所以这里自己排一份 ScrollView ＋ LazyVStack，
    /// 两种按时间混排。原来照它的写法倒置列表，12-16 改成正向 ＋ `.defaultScrollAnchor(.bottom)`（见 `body`）。
    ///
    /// 文字一律先换成 `CCChatHistory.Line` 再画：当前会话里的（`session.messages`）和
    /// 本地存下来的老记录是同一种东西，按 id 合并（Chris 12-07 23:27：重启后只剩语音条、回复全没了）。
    private enum Row: Identifiable {
        case line(CCChatHistory.Line)
        case clip(CCVoiceClips.Clip)
        var id: String {
            switch self {
            case let .line(l): "m-\(l.id)"
            case let .clip(c): "c-\(c.id)"
            }
        }
        var date: Date {
            switch self {
            case let .line(l): l.date
            case let .clip(c): c.date
            }
        }
    }

    private var liveLines: [CCChatHistory.Line] {
        session.messages.map { m in
            switch m.content {
            case let .agentTranscript(t):
                // 服务端发来的一律算 bot 一侧，主人自己说的话例外、画在右边：
                // `ccu-` 飞书私聊里说的（Chris 12-09 20:55）；`cca-` / `ccv-` 是你在另一台设备（手机 / Mac）上
                // 打的字 / 说的语音，服务端同步过来（Chris 12-10 21:22：手机和 Mac 要跟飞书两端一样同步）。
                // `ccn-` 是别的 bot 经 inbox 发来的指令 / 回执 / 进度：左侧收件箱气泡。
                // `ccv-<clip id>`（另一台设备上按住说话）带上 clip id：画成语音气泡，点了去服务端取音频（12-10）。
                // 带附件的行（`ccf-` bot 发的图 / 文件、`cca-` 另一台设备发的、`ccu-` 飞书发来的图）：
                // 服务端紧挨在这行之前发了 `cc.line.atts`（`CCFileStore` 记着），带上就画成图片 / 文件气泡。
                CCChatHistory.Line(id: m.id, date: m.timestamp, agent: !Self.isOwnerLine(m.id),
                                   text: t.trimmingCharacters(in: .whitespacesAndNewlines),
                                   kind: m.id.hasPrefix("ccn-") ? CCChatHistory.Line.noticeKind : nil,
                                   voiceRef: CCHistoryAudioRules.voiceRef(lineID: m.id),
                                   atts: CCFileStore.shared.atts(room: slot.name, lineID: m.id),
                                   // 另一台设备发的带引用的一行：服务端紧挨着先发了 `cc.line.quote`（`CCQuoteBook` 记着）
                                   quote: CCQuoteBook.shared.quote(room: slot.name, lineID: m.id))
            case let .userTranscript(t), let .userInput(t):
                CCChatHistory.Line(id: m.id, date: m.timestamp, agent: false,
                                   text: t.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private var rows: [Row] {
        // 补拉（`cc.history`）并进了新行就重算 —— `CCChatHistory` 不是 Observable，靠这个计数挂依赖。
        _ = slot.chatSync.revision
        // 本机刚发出去的附件消息记进了聊天记录（`CCAttachSender.send`），同理靠它的计数重算。
        _ = slot.attach.revision
        // 本地记录打底，当前会话同 id 的覆盖它（流式转写可能比存下的那版更全）。
        // 实时那条没带附件元数据（`cc.line.atts` 没赶上 / 没发给本机）就沿用存下的那份，不让图退回成字。
        var byID: [String: CCChatHistory.Line] = [:]
        for l in CCChatHistory.shared.lines(room: slot.name) { byID[l.id] = l }
        for var l in liveLines where !l.text.isEmpty {
            if l.atts == nil { l.atts = byID[l.id]?.atts }
            if l.quote == nil { l.quote = byID[l.id]?.quote }
            if l.reactions == nil { l.reactions = byID[l.id]?.reactions }   // 表情记在存下的那份上（实时那条不带）
            byID[l.id] = l
        }
        // 本机录过的那段（`CCVoiceClips` 里有）已经画成本机的语音气泡了，同一段的转写行不再画一遍。
        let clipIDs = Set(slot.voiceNote.clips.clips.map(\.id))
        let lines = byID.values.filter { l in
            // 「用时 X 秒 · N 步」总结行不再画：本轮耗时已经在底部状态行（`cc.status`）里实时显示，
            // 每轮再留一行纯属占地方（Chris 2026-12-13）。老记录里存着的也一并跳过。
            if l.isTally { return false }
            guard let ref = Self.voiceRef(of: l) else { return true }
            // 老界面（新聊天页的应急回退）：本机有这段录音就不再画远端那一份。新界面里本机语音行 id 就是 `ccv-<clip>`，不用这一步
            return !ref.isEmpty && !clipIDs.contains(ref)
        }
        return (lines.map(Row.line) + slot.voiceNote.clips.clips.map(Row.clip))
            .sorted { $0.date < $1.date }
    }

    /// 这一行是不是另一台设备上按住说话的那段：补拉来的带 `voiceRef`；老记录 / 实时那条从段 id `ccv-<clip id>` 认。
    static func voiceRef(of l: CCChatHistory.Line) -> String? {
        guard !l.agent else { return nil }
        return l.voiceRef ?? CCHistoryAudioRules.voiceRef(lineID: l.id)
    }

    /// 最后一条 bot 回复的 id —— 播放控制挂在它的气泡上（不再单独浮一条播放栏）。
    /// 「用时 · 步数」那行（`isTally`）也记在 bot 一侧，但它不是回复，跳过。
    private func lastAgentID(_ rows: [Row]) -> String? {
        for r in rows.reversed() { if case let .line(l) = r, l.agent, !l.isTally, !l.isNotice, !l.hasAtts { return l.id } }
        return nil
    }

    /// bot 这一轮在不在跑（协议 `on`）—— 在跑就在最底下挂「处理中」卡片（Chris 12-09 08:2x）。
    private var working: Bool { slot.botStatus.snap?.on == true }
    private static let workingID = "cc-working"

    /// 消息变了（新来一条，或者流式转写长了）就落盘一次。
    private var recordKey: String {
        "\(session.messages.count)|\(liveLines.last?.text.count ?? 0)|\(CCFileStore.shared.lineAtts[slot.name]?.count ?? 0)"
    }

    var body: some View {
        let rows = rows
        let lastAgent = lastAgentID(rows)
        let turns = stepTurns(rows)
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            let showTime = i == 0 || row.date.timeIntervalSince(rows[i - 1].date) > 300
                            let prevSender: String? = i > 0 ? Self.rowSender(rows[i - 1]) : nil
                            let topGap = CCChatListRules.rowSpacing(
                                previousSender: prevSender,
                                currentSender: Self.rowSender(row),
                                showsTime: showTime
                            )
                            VStack(spacing: 3 * .grid) {
                                // 跟上一条隔了 5 分钟以上，先插一行时间（微信那样）。
                                if showTime {
                                    Text(verbatim: Self.stamp(row.date, twentyFourHour: wide))
                                        .font(.system(size: 12))
                                        .foregroundStyle(timestampColor)
                                        .frame(maxWidth: .infinity)
                                }
                                view(for: row, lastAgent: lastAgent, turns: turns)
                            }
                            .padding(.top, CGFloat(topGap))
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.yellow.opacity(flashRow == row.id ? 0.25 : 0)))
                            // 第 0 步探针校准（`-ccSpikeLegacy YES` 才开）：每行挂一个看不见的 UIKit 标记，探针读它在屏幕上的真实位置
                            .background { if spikeMarkers { CCSpikeMarker(id: row.id) } }
                            .id(row.id)
                        }
                        // 「处理中」卡片永远在最底下
                        if working {
                            let workingGap = CCChatListRules.rowSpacing(
                                previousSender: rows.last.map(Self.rowSender),
                                currentSender: "bot",
                                showsTime: false
                            )
                            workingCard
                                .padding(.top, CGFloat(workingGap))
                                .transition(.opacity)
                                .id(Self.workingID)
                        }
                    }
                    .padding(.vertical, 2 * .grid)
                }
                // 12-16 二次返工：列表从「倒置（转 180° 再镜像）」改成正向 ＋ 底部锚点。
                // `.defaultScrollAnchor(.bottom)` 一次管三件事（iOS 18 / macOS 15 起分成三个 role，部署目标是 26）：
                //   initialOffset —— 一打开就在最底下；
                //   sizeChanges   —— 内容变高（新消息、流式回复变长、顶上补进历史）时保持离底部的距离不变：
                //                    贴着底的继续贴底；补拉插在顶上的不把你顶走。底下变高时正在往上翻的人
                //                    看到的内容会跟着上移 —— 原来倒置列表也是这样（新的一条插在倒置内容的开头），不算退化；
                //   alignment     —— 消息不满一屏时贴底排（跟原来倒置列表的样子一样）。
                // 这正是原来倒置列表天然有的三条行为，所以换过来不改手感；好处是坐标不再翻转 ——
                // 长按浮层直接用气泡的真实位置，也不会再有任何「截到倒置层」的颠倒问题。
                .defaultScrollAnchor(.bottom)
                // 一滚动就关浮层（飞书 / Stream 都这样：气泡一挪，锚点就不对了）
                .onScrollPhaseChange { _, phase in
                    if phase != .idle {
                        menuHost.dismiss()
                        #if os(iOS)
                            CCBubbleSelection.clearActive()   // 气泡里的选区和系统菜单跟着清（菜单不会跟着滚）
                        #endif
                    }
                }
                // 新消息（最后一条换了）才贴底。原来看的是 `rows.count`：顶上补进历史也会把人拽到底，
                // 改看最后一条的 id 以后，补历史不动位置（交给 sizeChanges 锚点）。
                .onChange(of: rows.last?.id) { _, _ in
                    // 卡片挂着时贴到卡片（它在最底下），否则贴最新一条。
                    if working { proxy.scrollTo(Self.workingID, anchor: .bottom) } else { proxy.scrollTo(rows.last?.id, anchor: .bottom) }
                }
                // 重新进来（退出房间再进、切走再回来，整个聊天视图是新建的）再明确贴一次底。
                // 光靠 `.defaultScrollAnchor(.bottom)` 的初始位置是按 LazyVStack 估的总高定的，没建出来的行估错了
                // 视口会落在内容外面 —— 一整块黑、一条气泡都没有（Chris 12-16 18:29 截图）。scrollTo 按 id 找到最后
                // 一行、只建它附近那几行，不会把整段量一遍（同 `CCStepsView` 的 onAppear 贴底）。
                .onAppear {
                    if working { proxy.scrollTo(Self.workingID, anchor: .bottom) } else { proxy.scrollTo(rows.last?.id, anchor: .bottom) }
                }
                // 卡片一弹出来就滚到底，一发消息就看得见它在转。
                .onChange(of: working) { _, on in
                    if on { proxy.scrollTo(Self.workingID, anchor: .bottom) }
                }
                // 点了引用条 / 气泡下的引用块：滚到原消息、闪一下；本机没有就弹小页（§4.2 / §4.3）。
                .onChange(of: slot.quoteJump) { _, q in
                    guard let q else { return }
                    slot.quoteJump = nil
                    guard let id = CCQuoteRules.target(q, in: quoteCandidates(rows)) else {
                        missingQuote = CCQuoteSheetItem(quote: q)
                        return
                    }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                    flash(id)
                }
            }
            // 直播时移的积压控制条：最底下、输入栏上方，有积压才出现（Chris 12-09 10:19，见 `CCLiveTimeshift`）。
            CCTimeshiftBar(room: slot.name)
        }
        .padding(.horizontal, Self.sideInset)
        // 长按 / 右键浮层（12-16 二次返工）：气泡经环境拿到 host，在这个坐标系里报自己的位置；浮层盖在整个聊天区上。
        .environment(\.ccMessageMenuHost, menuHost)
        .coordinateSpace(.named(CCMessageMenuHost.space))
        .overlay { CCMessageMenuOverlay(host: menuHost) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            if chatWidth != $0 { menuHost.dismiss() }   // 转屏 / 拖窗口：锚点作废，直接关（同 Stream）
            chatWidth = $0
        }
        .onChange(of: slot.name) { _, _ in
            menuHost.dismiss()
            #if os(iOS) || os(macOS)
                CCBubbleSelection.clearActive()
            #endif
        }
        // 干完那一下卡片淡出、原位冒出「用时 · 步数」那行（同一帧写进了聊天记录，见 `CCBotStatus.trackRound`）。
        .ccAnimation(.easeOut(duration: 0.3), value: working)
        .onChange(of: recordKey, initial: true) { _, _ in
            CCChatHistory.shared.record(room: slot.name, liveLines)
        }
        .sheet(item: $missingQuote) { item in
            CCQuoteMissingSheet(slot: slot, quote: item.quote)
        }
        // 气泡上的播放控制要知道播到哪 —— 聊天开着就挂号轮询（原来是那条浮着的播放栏挂号）。
        .onAppear { slot.playback.acquirePolling("chat-view") }
        .onDisappear { slot.playback.releasePolling("chat-view") }
    }

    /// 回复气泡 id → 它属于哪一轮（最近 20 轮，按先后推断，规则见 `CCTurnSteps.assign`）。
    /// 那些回复的播放控制那排最右挂「N 步 · 耗时 ›」。没有详情页的布局不算。
    private func stepTurns(_ rows: [Row]) -> [String: CCTurnSteps.TurnRef] {
        guard openSteps != nil, !slot.botStatus.turnRefs.isEmpty else { return [:] }
        let replies = rows.compactMap { (r: Row) -> (id: String, date: Date)? in
            if case let .line(l) = r, l.agent, !l.isTally, !l.isNotice, !l.hasAtts { return (l.id, l.date) }
            return nil
        }
        return slot.botStatus.turnsForReplies(replies)
    }

    @ViewBuilder
    private func view(for row: Row, lastAgent: String?, turns: [String: CCTurnSteps.TurnRef]) -> some View {
        switch row {
        case let .line(l):
            if l.isTally {
                tallyLine(l.text)
            } else if l.isNotice {
                noticeLine(l)
            } else if l.hasAtts {
                attachLine(l)
            } else if l.agent {
                agentBubble(l, latest: l.id == lastAgent, turn: turns[l.id])
            } else if let ref = Self.voiceRef(of: l) {
                VStack(alignment: .trailing, spacing: .grid) {
                    CCRemoteVoiceBubble(slot: slot, ref: ref, text: CCHistoryAudioRules.transcript(l.text),
                                        avatarGap: Self.avatarGap, textSize: bodySize, maxContent: bubbleLimit,
                                        mine: mine, quote: quoteAction(CCQuoteRules.make(line: l, botName: CCBotName.display(slot.name)))) { myAvatar }
                    quoteBlock(l.quote)
                        .padding(.trailing, Self.avatarSide + Self.avatarGap)
                    botReactions(l.id)
                        .padding(.trailing, Self.avatarSide + Self.avatarGap)
                }
            } else {
                userBubble(l)
            }
        case let .clip(c): voiceBubble(c)
        }
    }

    /// 时间行：今天「晚上 7:20」，昨天「昨天 晚上 7:20」，更早「11月24日 下午1:27」。
    /// 宽屏（Mac / iPad 两栏）用 24 小时制「昨天 11:42」—— 微信 Mac 版聊天里的时间行就是这样（2026-12-09 截图）。
    private static func stamp(_ d: Date, twentyFourHour: Bool = false) -> String {
        let cal = Calendar.current
        if twentyFourHour {
            let hm = CCChatTime.clock24(d, cal)
            if cal.isDateInToday(d) { return hm }
            if cal.isDateInYesterday(d) { return "昨天 " + hm }
            return "\(cal.component(.month, from: d))月\(cal.component(.day, from: d))日 " + hm
        }
        let h = cal.component(.hour, from: d)
        let part = h < 6 ? "凌晨" : h < 12 ? "上午" : h < 13 ? "中午" : h < 18 ? "下午" : "晚上"
        let h12 = h % 12 == 0 ? 12 : h % 12
        let hm = "\(part) \(h12):" + String(format: "%02d", cal.component(.minute, from: d))
        if cal.isDateInToday(d) { return hm }
        if cal.isDateInYesterday(d) { return "昨天 " + hm }
        return "\(cal.component(.month, from: d))月\(cal.component(.day, from: d))日 " + hm
    }

    // MARK: - 引用（App「引用」第一期，2026-12-15）

    /// 菜单里「引用」那一项：挂到输入框上（再点别的就替换，R5）。不能引的（nil）不出这一项。
    private func quoteAction(_ q: CCQuoteRef?) -> (() -> Void)? {
        guard let q else { return nil }
        return { slot.quote = q }
    }

    /// 气泡下面那块引用（右边气泡用；bot 一侧第一期不会出现引用）。
    @ViewBuilder
    private func quoteBlock(_ q: CCQuoteRef?) -> some View {
        if let q {
            CCQuoteBlock(slot: slot, quote: q, textSize: bodySize, maxWidth: bubbleLimit)
        }
    }

    /// 跳回原消息时能落脚的行：文字行按段 id，本机语音按 `ccv-<clip id>`（服务端影子同一个 id）。
    private func quoteCandidates(_ rows: [Row]) -> [CCQuoteRules.Candidate] {
        rows.map { r in
            switch r {
            case let .line(l):
                CCQuoteRules.Candidate(rowID: r.id, lineID: l.id, mine: !l.agent,
                                       text: CCQuoteRules.splitPrefixed(l.text)?.body ?? l.text)
            case let .clip(c):
                CCQuoteRules.Candidate(rowID: r.id, lineID: "ccv-\(c.id)", mine: true, text: c.transcript?.text ?? "")
            }
        }
    }

    private func flash(_ rowID: String) {
        withAnimation(.easeOut(duration: 0.15)) { flashRow = rowID }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            withAnimation(.easeOut(duration: 1.2)) { if flashRow == rowID { flashRow = nil } }
        }
    }

    // MARK: - 头像

    /// bot 头像：跟会话列表 / 房间方块同一张图（传过图用图，否则 emoji / 首字母）。
    private var botAvatar: some View {
        // 跟会话列表同一个组件：浅色底的圆角方块 + emoji / 图片（Chris 12-09 11:34 截图里聊天页头像还是白底 emoji）。
        CCSquareAvatar(room: slot.name, side: Self.avatarSide)
    }

    /// 「我」的头像：点一下换图（手机和 Mac 同一套，存本机；Chris 12-09 11:37）。
    private var myAvatar: some View { CCMyAvatarButton(side: Self.avatarSide) }

    private static let avatarSide: CGFloat = 36

    /// 宽屏标记（`CCShell` 算好往下发）。决定气泡封不封顶（见 `bubbleLimit`）和配色。
    @Environment(\.ccWide) private var wide
    /// 第 0 步探针校准用（`CCSpikeLegacyScreen`），平时恒为 false。
    @Environment(\.ccSpikeMarkers) private var spikeMarkers

    /// 聊天区宽度（含左右边距），`body` 最外层量出来的。气泡上限按它算。
    @State private var chatWidth: CGFloat = 0

    // App「引用」第一期（2026-12-15，`docs/quote-design.md`）。「选择文字」页 12-16 三次返工删掉：
    // 选字直接在气泡里（长按全选、拖手柄），见 `CCBubbleText.swift`。
    /// 点引用时原消息不在本机记录里（本地只留 200 行）弹的小页。
    @State private var missingQuote: CCQuoteSheetItem?
    /// 跳回原消息后闪一下底色的那一行（1.2 秒淡出）。
    @State private var flashRow: String?
    /// 长按 / 右键浮层（12-16 二次返工，`CCMessageMenu.swift`）。
    @State private var menuHost = CCMessageMenuHost()

    /// 气泡封顶算不算宽屏：Mac 永远算；iOS 看 `wide`（iPad 两栏）；visionOS 跟原来一样不封。
    private var capsBubbles: Bool {
        #if os(macOS)
            true
        #elseif os(iOS)
            wide
        #else
            false
        #endif
    }

    /// 气泡**内容**最宽多少（已减内边距）。左右两边、文字 / 语音 / 附件配字 / 提示 / 处理中卡片**全用这一个数**：
    /// 宽屏 `min(聊天区 × 0.64, 730) − 24`，手机 `.infinity`（不封，交给行尾 Spacer）。数和来源见 `CCChatType`。
    /// 原来只有 bot 那边封了 560、自己那边没封，宽窗口里绿气泡横贯整屏（Chris 2026-12-15 11:19）。
    private var bubbleLimit: CGFloat {
        CCChatType.bubbleContentMax(chatWidth: chatWidth, wide: capsBubbles)
    }
    /// 自己的气泡。宽屏用微信 Mac 版实测的 #9DF29F（`CCMacLook.mine`），手机照旧 #95EC69。
    private var mine: Color {
        #if os(macOS) || os(iOS)
            wide ? CCMacLook.mine : CCChatLook.mine
        #else
            CCChatLook.mine
        #endif
    }
    /// bot 回复 / 提示行的正文字色。宽屏用微信那种中性近黑 #1A1A1A（`CCMacLook.primary`）：
    /// `.fg0` 是带紫调的 #14152B，跟微信并排看又黑又偏色（2026-12-12 截图取色）。手机照旧。
    private var bodyColor: Color {
        #if os(macOS) || os(iOS)
            wide ? CCMacLook.primary : CCChatLook.body
        #else
            CCChatLook.body
        #endif
    }
    /// 时间行 / 「用时 · 步数」那行的灰。宽屏跟会话列表的次要字同一个灰（微信时间行取色约 #9D9DA0）。
    private var timestampColor: Color {
        #if os(macOS) || os(iOS)
            wide ? CCMacLook.secondary : CCChatLook.timestamp
        #else
            CCChatLook.timestamp
        #endif
    }
    /// 对方气泡。iPad 两栏跟 Mac 一样是近白底上的浅灰气泡 —— 用手机那套「浅灰底 ＋ 白气泡」的话，
    /// 聊天区底色跟左边会话列表一样灰，两栏糊成一片（Chris 2026-12-11 iPad 实机照片）。
    private var theirs: Color {
        #if os(iOS)
            wide ? CCMacLook.theirs : Self.theirs
        #else
            Self.theirs
        #endif
    }

    // 手机照微信 iOS；Mac 照微信 Mac 版截图（Chris 2026-12-09）：字 14、对方气泡浅灰（底是近白）、左右留 20。
    // 2026-12-12 复量（`docs/mac-wechat-polish.md`）：字号、气泡底色、圆角、内边距都跟微信对得上，
    // 改的是头像到气泡 12 → 14（两张截图都是 28px@2x）和行距（见 `lineSpacing`）。
    #if os(macOS)
        private static let theirs = CCMacLook.theirs
        private static let avatarGap: CGFloat = 14
        private static let sideInset: CGFloat = 20
        // 字号 / 行距 2026-12-15 起照飞书，挪进 `CCChatType`（14pt、行高 22，原来 lineSpacing 3 → 行高 20）。
        // 气泡最大宽度也挪进 `CCChatType`（原来 Mac 固定 560、只管 bot 那边）。
    #else
        private static let theirs = CCChatLook.theirs
        private static let avatarGap: CGFloat = 2 * .grid
        private static let sideInset: CGFloat = 3 * .grid
        // iPad 两栏（宽屏）原来封 560（2026-12-11），现在跟 Mac 同一条规则；iPhone 照旧不封（`bubbleLimit`）。
    #endif

    // MARK: - 气泡

    /// bot 在干活时最底下那张卡片（老界面）：左边头像 ＋ `CCWorkingCard`，宽度上限跟回复气泡同一个数。
    ///
    /// 整张可点（Chris 2026-12-14 批的步骤详情页，入口 A）：手机推进步骤详情、Mac 拉出右侧抽屉。
    /// 只有服务端给了这一轮的日志 id、而且这套布局有详情页时才可点（老服务端照旧不可点）。
    private var workingCard: some View {
        let st = slot.botStatus
        let log = st.currentLog.flatMap { $0 == st.snap?.log ? $0 : nil }
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            botAvatar
            if let log, let openSteps {
                Button {
                    openSteps(CCStepsRoute(log: log, sub: "", title: "本轮"))
                } label: {
                    workingBubble(openable: true)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(verbatim: "查看这一轮的全部步骤"))
            } else {
                workingBubble(openable: false)
            }
            Spacer(minLength: 12 * .grid)
        }
    }

    /// 卡片自己画底色、圆角和顶上的标题条（12-19 21:47），不再套 `ccBubble`；上限跟回复气泡同一个数（内容上限 ＋ 两边内边距）。
    private func workingBubble(openable: Bool) -> some View {
        CCMaxWidth(max: bubbleLimit + 2 * CCChatType.bubblePadH) {
            CCWorkingCard(status: slot.botStatus, openable: openable, showsTail: true)
        }
        .contentShape(Rectangle())
    }

    /// 一轮干完留下的「用时 45 秒 · 12 步」：居中小灰字，跟时间行一个样子，不画头像气泡、不挂播放控制。
    private func tallyLine(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(timestampColor)
            .frame(maxWidth: .infinity)
    }

    /// 服务端的提示行（`ccn-`）：别的 bot 经 inbox 发来的指令、回执、多阶段进度。
    ///
    /// 放进左边一个气泡、按 markdown 渲染（Chris 2026-12-10：飞书里它在一张卡片里，App 里原来是居中灰字，
    /// 长回报铺满屏、`**` 原样露出来）。头像位放一个收件箱图标 —— 这不是当前 bot 说的话，不挂它的头像，
    /// 也不挂播放控制。
    private func noticeLine(_ l: CCChatHistory.Line) -> some View {
        let text = l.text
        let q = CCQuoteRules.make(line: l, botName: CCBotName.display(slot.name))
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: Self.avatarSide * 0.42))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: Self.avatarSide, height: Self.avatarSide)
                .background(RoundedRectangle(cornerRadius: CCSquareAvatar.cornerRadius(for: Self.avatarSide),
                                             style: .continuous).fill(Color(white: 0.45)))
                .accessibilityLabel(Text(verbatim: "收件箱"))
            CCMaxWidth(max: bubbleLimit) {
                CCBubbleText(text: text,
                             style: .init(size: bodySize - 1, lineSpacing: CCChatType.lineSpacing(for: bodySize - 1),
                                          color: wide ? bodyColor : .fg1, markdown: true),
                             copyAll: CCCopyRules.text(text), quote: quoteAction(q))
            }
            .padding(.horizontal, CCChatType.bubblePadH)
            .padding(.vertical, CCChatType.bubblePadV)
            .ccBubble(theirs, tailLeft: true)
            // 长按 / 右键 ＝ 整条全选 ＋ 系统选择菜单（12-16 三次返工，见 `CCBubbleText.swift`）
            .ccSelectableBubble(copy: CCCopyRules.text(text), quote: quoteAction(q))
            Spacer(minLength: 12 * .grid)
        }
    }

    /// 「我」打的字 / 语音助手转写的我的话 / 飞书同步过来的（`ccu-`）/ 另一台设备打的字（`cca-`）。
    ///
    /// 能选中、能拷贝（Chris 2026-12-15）：跟 bot 回复气泡一样挂 `.textSelection(.enabled)` ——
    /// Mac 上拖选 ＋ ⌘C ＋ 右键「拷贝」，iOS 上长按出「拷贝」。原来这里漏了它，所以选不了。
    ///
    /// 引用（2026-12-15）：带引用的（本机 `cc.post` 发的、补拉 / 另一台设备同步来的）气泡下面挂一块引用；
    /// 正文开头是 `[引用消息…]` 块的（飞书引用回复同步过来的、老服务端降级发的）拆开画（`CCQuoteRules.splitPrefixed`）。
    /// 本机 `cc.post` 发的纯文字（带引用）跟附件消息一样挂发送状态：转圈 / 红色感叹号（点了重发）。
    private func userBubble(_ l: CCChatHistory.Line) -> some View {
        let split = CCQuoteRules.splitPrefixed(l.text)
        let text = split?.body ?? l.text
        let quote = l.quote ?? split?.quote
        let msg: CCAttachSender.Message? = l.id.hasPrefix("cca-") ? slot.attach.state(cid: String(l.id.dropFirst(4))) : nil
        // 没发出去的不能引（R2）
        let q = msg?.state == .failed ? nil : CCQuoteRules.make(line: l, botName: CCBotName.display(slot.name))
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            Spacer(minLength: 12 * .grid)
            if let msg { attachStatus(msg) }
            VStack(alignment: .trailing, spacing: .grid) {
                // 飞书转过来的带图消息，正文里是服务端给 bot 拼的「[Attached image: … (saved at /tmp/…)]」——
                // 显示时换成「[图片]」，不露服务器路径（`CCChatText.attachments`；拷贝仍是原文）。
                // 跟 bot 回复同一个上限（`bubbleLimit`）—— 原来这里没封，宽窗口里横贯整屏。
                CCMaxWidth(max: bubbleLimit) {
                    CCBubbleText(text: CCChatText.attachments(text),
                                 style: .init(size: bodySize, lineSpacing: bodyLineSpacing,
                                              color: CCChatLook.onMine, markdown: false),
                                 copyAll: CCCopyRules.text(text), quote: quoteAction(q))
                }
                .padding(.horizontal, CCChatType.bubblePadH)
                .padding(.vertical, CCChatType.bubblePadV)
                .ccBubble(mine, tailLeft: false)
                .ccSelectableBubble(copy: CCCopyRules.text(text), quote: quoteAction(q))
                quoteBlock(quote)
                botReactions(l.id)
                if let msg, msg.state == .failed, let why = msg.error {
                    Text(verbatim: why)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.trailing)
                }
            }
            myAvatar
        }
    }

    /// 带附件的一行（附件第一期，2026-12-14）：一个附件一个气泡竖着排（图片缩略图 / 文件卡片），
    /// 兜底字去掉「[图片] ×3」之类的标签后剩下的话另起一个文字气泡（`CCAttachRules.display`）。
    /// bot 发的（`ccf-`）在左边、不挂播放控制；我发的（本机 `cca-<cid>`、另一台设备、飞书）在右边。
    /// 本机发的那条左边挂状态：发送中转圈，失败红色感叹号（点了重发）＋ 下面一行原因。
    private func attachLine(_ l: CCChatHistory.Line) -> some View {
        let d = CCAttachRules.display(text: l.text, atts: l.atts)
        let mineSide = !l.agent
        let msg: CCAttachSender.Message? = l.id.hasPrefix("cca-") ? slot.attach.state(cid: String(l.id.dropFirst(4))) : nil
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            if mineSide {
                Spacer(minLength: 12 * .grid)
                if let msg { attachStatus(msg) }
            } else {
                botAvatar
            }
            VStack(alignment: mineSide ? .trailing : .leading, spacing: 2 * .grid) {
                CCAttachPieces(slot: slot, pieces: d.pieces, mine: mineSide, wide: wide, maxWidth: bubbleLimit)
                    // 附件长按 / 右键菜单里的「引用」（引单个附件）。没发出去的不能引。
                    .environment(\.ccQuoteAttachment, msg?.state == .failed ? nil : { (meta: CCAttachMeta) in
                        slot.quote = CCQuoteRules.make(att: meta, lineID: l.id, agent: l.agent, botName: CCBotName.display(slot.name))
                    })
                if let cap = d.caption {
                    let capQuote = msg?.state == .failed ? nil : CCQuoteRules.make(line: l, botName: CCBotName.display(slot.name), caption: cap)
                    CCMaxWidth(max: bubbleLimit) {
                        // 我发的按原文，bot 发的按 markdown（同原来）
                        CCBubbleText(text: cap,
                                     style: .init(size: bodySize, lineSpacing: bodyLineSpacing,
                                                  color: mineSide ? CCChatLook.onMine : bodyColor, markdown: !mineSide),
                                     copyAll: CCCopyRules.text(cap), quote: quoteAction(capQuote))
                    }
                    .padding(.horizontal, CCChatType.bubblePadH)
                    .padding(.vertical, CCChatType.bubblePadV)
                    .ccBubble(mineSide ? mine : theirs, tailLeft: !mineSide)
                    .ccSelectableBubble(copy: CCCopyRules.text(cap), quote: quoteAction(capQuote))
                }
                if mineSide {
                    quoteBlock(l.quote)
                    botReactions(l.id)
                }
                if let msg, msg.state == .failed, let why = msg.error {
                    Text(verbatim: why)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.trailing)
                }
            }
            if mineSide { myAvatar } else { Spacer(minLength: 12 * .grid) }
        }
    }

    /// 本机发的附件消息左边那个状态：发送中转圈（没有百分比 —— SDK 2.17 没进度回调，拍板第 11 条），失败点了重发。
    @ViewBuilder
    private func attachStatus(_ msg: CCAttachSender.Message) -> some View {
        switch msg.state {
        case .sending:
            ProgressView()
                .controlSize(.small)
                .frame(width: 36, height: 36)
                .accessibilityLabel(Text(verbatim: "发送中"))
        case .failed:
            Button {
                slot.attach.retry(msg.cid)
            } label: {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.red)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "没发出去，点一下重发"))
        case .sent:
            EmptyView()
        }
    }

    /// bot 的回复：左边头像 ＋ 灰气泡。每条带播放控制（暂停 / 继续 / 重播）。
    /// 外面包一层 `CCHoverReader`：Mac 上那排按钮平时压淡，鼠标移到这条上才亮（见 `CCReplyControls`）。
    /// `turn`：这条回复属于哪一轮（有就在播放控制那排最右挂「N 步 · 耗时 ›」，点了看那一轮的过程）。
    private func agentBubble(_ l: CCChatHistory.Line, latest: Bool, turn: CCTurnSteps.TurnRef? = nil) -> some View {
        CCHoverReader { hovering in
            HStack(alignment: .top, spacing: Self.avatarGap) {
                botAvatar
                CCMaxWidth(max: bubbleLimit) {
                    VStack(alignment: .leading, spacing: 2 * .grid) {
                        CCBubbleText(text: l.text,
                                     style: .init(size: bodySize, lineSpacing: bodyLineSpacing, color: bodyColor, markdown: true),
                                     copyAll: CCCopyRules.text(l.text), quote: agentQuote(l),
                                     react: slot.reactAction(l), reacted: l.reactions ?? [])
                        // 不另起一行：放在播放控制那一排的最右边（设计稿 §1 入口 B），回复不会因此变高。
                        // 不用 Spacer 顶到最右 —— 那样短回复的气泡会被撑到最大宽度。
                        // 间距就是 `CCHitRules.Reply.tailGap`：重播键往右、步骤图标往左各吃一半，中间没有死区。
                        HStack(spacing: CCHitRules.Reply.tailGap(CCHitRules.current)) {
                            CCReplyControls(slot: slot, fid: Self.fid(of: l), latest: latest, hovering: hovering)
                            if let turn {
                                CCStepsEntry(slot: slot, turn: turn, hovering: hovering)
                            }
                        }
                        // 表情回应（§13）：气泡底部一排小胶囊，点一下撤回
                        if let r = l.reactions, !r.isEmpty {
                            CCReactionPills(emojis: r, mine: true) { slot.toggleReaction(l.id, $0) }
                        }
                    }
                }
                .padding(.horizontal, CCChatType.bubblePadH)
                .padding(.vertical, CCChatType.bubblePadV)
                .ccBubble(theirs, tailLeft: true)
                // 长按（落在正文、边距、播放键那一排都算）/ 右键 ＝ 整条全选 ＋ 系统选择菜单：整条有「引用」，
                // 拖手柄改成一段就只剩拷贝（12-16 三次返工，照飞书，见 `CCBubbleText.swift`）。
                // 播放键照常点：短按不满 0.35 s 照旧交给按钮。
                .ccSelectableBubble(copy: CCCopyRules.text(l.text), quote: agentQuote(l))
                Spacer(minLength: 12 * .grid)
            }
        }
    }

    /// bot 给「我」这一行点的表情（第二期 `<react/>`，`CCBotReactionBook`）：「我」的气泡下面、靠右一排胶囊，只能看不能点。
    @ViewBuilder
    private func botReactions(_ lineID: String) -> some View {
        let r = CCBotReactionBook.shared.reactions(room: slot.name, lineID: lineID)
        if !r.isEmpty {
            CCReactionPills(emojis: r, mine: false, botName: CCBotName.display(slot.name), tap: nil)
        }
    }

    private func agentQuote(_ l: CCChatHistory.Line) -> (() -> Void)? {
        quoteAction(CCQuoteRules.make(line: l, botName: CCBotName.display(slot.name)))
    }

    // bot 回复是 markdown（**粗体**、`代码`、列表）。`Text(String)` 不解析 markdown，原样显示星号 ——
    // Chris 12-09 11:34 Mac 截图里满屏 `**`。解析挪到 `CCChatType.markdown`（2026-12-15）：只解析行内语法、
    // 保留换行，另外行首「- 」换圆点、粗体用 Medium（照飞书）。

    /// 服务端发来、但其实是主人自己说的话（画右边）：飞书同步过来的 `ccu-`，另一台设备的打字 `cca-` / 语音转写 `ccv-`。
    static func isOwnerLine(_ id: String) -> Bool {
        id.hasPrefix("ccu-") || id.hasPrefix("cca-") || id.hasPrefix("ccv-")
    }

    /// 这条回复对应服务端播放器里的哪一段。服务端发回复文字时把段 id 设成 `ccr-<fid>`
    /// （`livekit_out.publish_reply_text`），聊天消息的 id 就是它；不是这个前缀（老记录、语音助手转写）就是 nil。
    static func fid(of l: CCChatHistory.Line) -> String? {
        l.id.hasPrefix("ccr-") ? String(l.id.dropFirst(4)) : nil
    }

    private static func rowSender(_ row: Row) -> String {
        switch row {
        case let .line(l):
            if l.isNotice { return "notice" }
            return l.agent ? "bot" : "mine"
        case .clip:
            return "mine"
        }
    }

    /// 「我」的语音气泡：播放键 ＋ 时长，转写回来以后**写在同一个气泡里**。点一下回放原声，再点停。
    ///
    /// Chris 12-07 22:51：一句话原来出现三遍（语音条、条下灰字、左边服务端回显）。
    /// 现在只留这一份 —— 服务端对带 clip id 的新版 App 不再回显那行（`livekit_out._publish_transcript`）。
    private func voiceBubble(_ clip: CCVoiceClips.Clip) -> some View {
        let playing = slot.voiceNote.clips.playingID == clip.id
        // 服务端转写（cc.voice.transcript）还没回来就只显示播放那一行。
        let line = CCVoiceNoteRules.transcriptLine(clip.transcript)
        let ok = clip.transcript?.status == .ok
        // 引用（2026-12-15）：转写成功、发出去了才能引；这段自己带的引用记在 `CCQuoteBook`（`ccv-<clip id>`）。
        let q = clip.sent && ok ? CCQuoteRules.make(clipID: clip.id, transcript: clip.transcript?.text) : nil
        let own = CCQuoteBook.shared.quote(room: slot.name, lineID: "ccv-\(clip.id)")
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            Spacer(minLength: 12 * .grid)
            // 没发出去：气泡左边一个小三角，点一下按原 id 重发（跟微信那个红叹号一个位置）。
            // 发出去了什么都不挂（Chris 12-21：不要转圈），见 `CCVoiceSendMark`。
            retryButton(clip)
            VStack(alignment: .trailing, spacing: .grid) {
            CCVoiceBubbleBody(
                playing: playing,
                transcript: line,
                transcriptDimmed: !ok,
                copyText: CCCopyRules.voice(clip.transcript),
                quote: quoteAction(q),
                textSize: bodySize,
                lineSpacing: bodyLineSpacing,
                maxContent: bubbleLimit,
                mine: mine,
                toggle: { slot.voiceNote.clips.toggle(clip) }
            ) {
                HStack(spacing: 2 * .grid) {
                    Image(systemName: playing ? "stop.fill" : "play.fill")
                    Image(systemName: "waveform")
                    Text(verbatim: String(format: "%.1f″", clip.duration))
                        .monospacedDigit()
                }
            }
            quoteBlock(own)
            botReactions("ccv-\(clip.id)")
            }
            myAvatar
        }
    }

    /// 重发键。补发途中收起（防止连点发好几遍），补发超过 1 秒还没完才挂一个不动的小时钟（不转圈，Chris 12-21）。
    @ViewBuilder
    private func retryButton(_ clip: CCVoiceClips.Clip) -> some View {
        let since = slot.voiceNote.resending[clip.id]
        switch CCVoiceSendMark.mark(clipSent: clip.sent, resendingFor: since.map { Date().timeIntervalSince($0) }, send: .none) {
        case .none, .queued:
            if let since { CCVoiceResendClock(since: since) }
        case .slow:
            CCVoiceResendClock(since: since ?? Date())
        case .retry:
            Button {
                slot.voiceNote.resend(clip)
            } label: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.orange)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "没发出去，点一下重发"))
        }
    }

}

/// 另一台设备上按住说话的那段（补拉来的 / 实时同步来的 `ccv-<clip id>`）：跟本机语音气泡一个样子 ——
/// 播放键 ＋ 波形 ＋ 转写。点了才去服务端取音频（`cc.audio`，`CCHistoryAudio`），取回存本地、之后离线也能播；
/// 取的时候转圈，服务端也没了写「音频已过期」（Chris 2026-12-10：音频也要能在新设备上播）。
///
/// 单独成一个 View：自己的 `body` 只观察 `CCHistoryAudio` 里跟这一条有关的状态（同 `CCReplyControls` 的理由）。
private struct CCRemoteVoiceBubble<Avatar: View>: View {
    let slot: CCRoomSlot
    let ref: String
    let text: String
    let avatarGap: CGFloat
    let textSize: CGFloat
    /// 气泡内容上限（`ChatView.bubbleLimit`，跟文字气泡同一个数）。
    let maxContent: CGFloat
    let mine: Color
    /// 菜单里「引用」（引转写，App 引用第一期）。nil 不出。
    let quote: (() -> Void)?
    @ViewBuilder let avatar: () -> Avatar

    var body: some View {
        let audio = CCHistoryAudio.shared
        let playing = audio.isPlaying(room: slot.name, ref: ref)
        let status = audio.status(room: slot.name, kind: .voice, ref: ref)
        return HStack(alignment: .top, spacing: avatarGap) {
            Spacer(minLength: 12 * .grid)
            CCVoiceBubbleBody(
                playing: playing,
                transcript: text,
                transcriptDimmed: false,
                copyText: CCCopyRules.remoteVoice(text),
                quote: quote,
                textSize: textSize,
                lineSpacing: CCChatType.lineSpacing(for: textSize),
                maxContent: maxContent,
                mine: mine,
                toggle: { Task { await audio.toggleVoice(slot, ref: ref) } }
            ) {
                HStack(spacing: 2 * .grid) {
                    if status == .fetching {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: playing ? "stop.fill" : "play.fill")
                    }
                    Image(systemName: "waveform")
                    if let note = CCHistoryAudioRules.label(status) {
                        Text(verbatim: note).font(.system(size: 12))
                    }
                }
            }
            avatar()
        }
    }
}

/// 右边语音气泡的身子（本机按住说话的那段、另一台设备同步来的那段共用）：上面播放那一行，下面转写。
///
/// 转写要能选中、能拷贝（Chris 2026-12-15）。原来整个气泡是一个 `Button`，转写的 `Text` 在按钮的 label 里 ——
/// 按钮把点按和拖动都吃掉了，挂 `.textSelection` 也没用。两个平台分开处理：
/// - **Mac**：只有播放那一行是按钮；转写挪出按钮、`.textSelection(.enabled)`，
///   跟 bot 回复一样拖选 ＋ ⌘C ＋ 右键「拷贝」。播放那一行右键也有「拷贝」（拷整段转写）。
/// - **iOS**：照旧整个气泡点一下回放（手指点在字上也能放，不改老习惯），长按出「拷贝」菜单拷整段转写。
///   iOS 上 SwiftUI `Text` 的 `.textSelection` 也是长按出菜单拷整段、不能拖选局部（文字气泡同样如此），两边效果一致。
/// 转写还没回来 / 是占位符（「没听到声音」）时 `copyText` 为 nil，不出菜单（规则见 `CCCopyRules`）。
private struct CCVoiceBubbleBody<Header: View>: View {
    let playing: Bool
    let transcript: String?
    let transcriptDimmed: Bool
    let copyText: String?
    /// 菜单里「引用」（引转写，App 引用第一期 2026-12-15）。转写没回来 / 占位符 / 没发出去 ⇒ nil，不出这一项。
    let quote: (() -> Void)?
    let textSize: CGFloat
    let lineSpacing: CGFloat
    /// 内容上限（跟文字气泡同一个数），转写长了照样折行，不比文字气泡宽。
    let maxContent: CGFloat
    let mine: Color
    let toggle: () -> Void
    @ViewBuilder let header: () -> Header

    var body: some View {
        #if os(macOS)
            CCMaxWidth(max: maxContent) {
                VStack(alignment: .leading, spacing: .grid) {
                    Button(action: toggle) {
                        styledHeader
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: playing ? "停止回放" : "回放这段语音"))
                    transcriptText
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, CCChatType.bubblePadH)
            .padding(.vertical, CCChatType.bubblePadV)
            .ccBubble(mine, tailLeft: false)
            // 右键：引用 · 拷贝（整个气泡一层 AppKit 右键，转写上的选字不抢；在鼠标处弹浮层）
            .ccMessageMenu(menuActions)
        #else
            Button(action: toggle) {
                CCMaxWidth(max: maxContent) {
                    VStack(alignment: .leading, spacing: .grid) {
                        styledHeader
                        transcriptText
                    }
                }
                .padding(.horizontal, CCChatType.bubblePadH)
                .padding(.vertical, CCChatType.bubblePadV)
                .ccBubble(mine, tailLeft: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: playing ? "停止回放" : "回放这段语音"))
            // 长按：引用 · 拷贝，气泡旁弹锚定浮层（12-16 二次返工）。短按照旧回放。
            .ccMessageMenu(menuActions)
        #endif
    }

    private var styledHeader: some View {
        header()
            .font(.system(size: 14))
            .foregroundStyle(CCChatLook.onMine.opacity(0.7))
    }

    @ViewBuilder
    private var transcriptText: some View {
        if let transcript {
            Text(verbatim: transcript)
                .font(.system(size: textSize))
                .lineSpacing(lineSpacing)
                .foregroundStyle(transcriptDimmed ? CCChatLook.onMine.opacity(0.55) : CCChatLook.onMine)
                .multilineTextAlignment(.leading)
        }
    }

    /// 拷贝 · 引用（引转写）。没有可拷的字、也不能引 ⇒ 空表，不挂菜单。
    private var menuActions: [CCMenuAction] {
        CCMenuAction.message(copy: copyText, quote: quote)
    }
}

/// 把「鼠标停在上面没有」交给内容。`ChatView.agentBubble` 是方法不是 View，自己存不了每一行的悬停状态，
/// 包一层这个就各行各管各的。iOS 上也包着（iPad 指针也会报），但只有 Mac 拿它来用（`CCReplyControls.dimsWhenIdle`）。
private struct CCHoverReader<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering)
            .onHover { hovering = $0 }
    }
}

/// 气泡里那行播放控制：**每条回复都有**（Chris 12-08 22:29：「前面发过的那些按钮别消失，
/// 点哪句重播哪句」），四颗齐全：后退 10 秒、暂停 / 继续、重播、前进 10 秒。
///
/// - 正在放的就是这条：四颗都作用在它上面，外加一条进度。
/// - 放的不是这条：点「播放」或「重播」都是从头放这条；前进 / 后退变灰（没在放的东西没法拖）。
/// - 认不出是哪一段（老记录）：只在最后一条上给，作用于当前段，跟原来一样。
///
/// ## 2026-12-09 起：本地有这段的完整音频就本地放（Chris 12-09 08:10）
///
/// 服务端每段回复整段生成完会把音频推过来（`cc.reply-audio` → `CCReplyAudioStore`）。
/// 本地有 → 四颗都控本地播放器（`CCLocalReplyPlayer`）；没有 → 照旧 RPC 遥控服务端。
/// 正在直播的那段文件到了以后，点它的任何一颗都会**从远程当前位置切到本地**、远程在本端静音。
/// 判断全在 `CCPlaybackRules`（离线可测），执行在 `CCLocalReplyPlayer.perform`，手表 / 锁屏 / 耳机共用同一条。
///
/// ⚠️ 按钮带的是**画出来的那个意思**（画的是「暂停」就传 `.pause`，不传「翻一下」）：按下去那一刻本地刚好
/// 播完、自动接到下一段时，按的仍然是暂停，不会变成「从头再放一遍」（Chris 12-14 21:51 之后）。
/// 暂停 / 继续同步给服务端（远程还推着这段、或者服务端在等 App 本地播完这段时），两边状态一致。
///
/// 原来的第五颗「切到本地」（灰色电脑 / 手机图标，12-09 08:13 加）2026-12-14 去掉（Chris 23:57）：
/// 播放键外面的圆角框已经表示「这段在本地」，直播段文件到了以后点后退 / 暂停 / 继续 / 前进都会从远程当前位置切到本地
/// （`CCPlaybackRules` 里的 `.handoff`），用不着单独一颗。
///
/// ## 为什么单独成一个 View（Chris 12-09 09:37：本地播放时 ±10 秒失效、进度条没了、图标不换）
///
/// 原来是 `ChatView` 里的一个 `@ViewBuilder` 方法，挂在聊天 `LazyVStack` 的 `ForEach` 行闭包里（当时列表还是倒置的）。
/// 根因是 `CCLocalReplyPlayer.isLoaded` 先看 `@ObservationIgnored` 的 `player` 短路，界面没登记
/// `room` / `fid`（已在那边修掉）；顺手把这行拆成独立的 View —— **自己的 `body` 就是自己的观察范围**，
/// 本地 / 远程播放器哪个属性变了只重算这一行，不靠懒加载行闭包的观察登记，也不牵动整页。
///
/// 「在放」一律按**听得见**算：远程那条在本端被静音（`speakerDucked`，本地刚播完、远程还在推同一段）时
/// 远程那套状态不算「在放」—— 显示「播放」、不给进度、不能拖。
private struct CCReplyControls: View {
    let slot: CCRoomSlot
    let fid: String?
    let latest: Bool
    /// 鼠标是不是停在这条回复上（`CCHoverReader` 给的）。只有 Mac 拿它来决定亮不亮。
    var hovering = false
    /// 「已缓存到本地」那个方框：减弱动态效果时不淡入、直接出现（`CCReplyCacheRules.fade`）。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = slot
        let p = s.playback
        let local = CCLocalReplyPlayer.shared
        // 跟服务端状态走（2026-12-15 13:27 起）：这一行**只从服务端状态算**（`p` 的字段这时全由状态推出来，
        // `CCPlaySync.bubble`）—— 不看本地播放器、不看远程那路压没压。谁按的都一样：本机、另一台设备、飞书。
        // 2026-12-18：本机有文件时按下去本地先动，`p` 这时画的是本机推出来的那一版（`CCPlaySyncDriver.effective`），图标不等网络。
        // 老服务端才用下面那套本地 / 远程分开看的老判断。
        let synced = CCPlaySyncDriver.shared.synced(s.name)
        let b = CCPlaySync.bubble(CCPlaySync.RemoteView(active: p.isActive, paused: p.isPaused, fid: p.fid,
                                                        played: p.played, total: p.total, queued: p.queued,
                                                        shelved: p.shelved),
                                  fid: fid, latest: latest)
        let isLocal = !synced && local.isLoaded(room: s.name, fid: fid)
        let isCurrent = fid != nil ? (fid == p.fid) : latest
        // 远程那边：这条正在放（暂停也算）、而且听得见。本地装着这条时远程那套状态不看。
        let remoteLive = synced ? b.current : (!isLocal && isCurrent && p.isActive && !s.speakerDucked)
        let canSeek = synced ? b.canSeek : (isLocal || remoteLive)
        // 播放 / 暂停图标跟实际出声走：本地看 `local.isPlaying`，远程看 `isPaused`。
        let audible = synced ? b.audible : (isLocal ? local.isPlaying : (remoteLive && !p.isPaused))
        // Mac：平时压淡到 0.3，鼠标移到这条回复上、或者正在放的就是这条（本地装着 / 远程在放）才全亮。
        // 微信气泡里没有这种常驻按钮，每条回复底下一排四颗深色图标是并排看最抢眼的一处（2026-12-12）。
        // 不整个藏掉：藏了每个气泡底下留一截空白，而且第一次用的人不知道那里有东西。
        // 搁置着（2026-12-22：手动暂停着又发了新消息，这段让路）：写「停在 0:23」，播放键从那儿接着放。
        let shelvedAt = synced ? b.shelvedAt : nil
        let dim = Self.dimsWhenIdle && !(hovering || isLocal || remoteLive)
        // 文字先到、声音还在服务端排队（2026-12-14 起服务端收下就发文字，见 `CCReplyMeta`）：
        // 先画「待播」占位，轮到它（服务端在放的换成它）或整段音频到了再换成四颗按钮。
        let pending = !isLocal && s.botStatus.isReplyPending(
            fid: fid, currentFid: p.fid, hasLocal: { CCReplyAudioStore.shared.has(room: s.name, fid: $0) })
        let barMinHeight = CCHitRules.Reply.key(CCHitRules.current).height
        if pending {
            HStack(spacing: Self.spacing) {
                Image(systemName: "hourglass")
                Text(verbatim: "待播")
                    .font(.system(size: 12))
                    .lineLimit(1)
            }
            .font(.system(size: Self.iconSize - 2, weight: Self.iconWeight))
            .foregroundStyle(Self.tint)
            // 锁定与四颗播放按钮等高（iOS 36pt / Mac 16pt）：从「待播」切到播放控制条时行高零跳变，避免固定高度格子溢出压到下一条气泡。
            .frame(minHeight: barMinHeight)
            .opacity(Self.dimsWhenIdle && !hovering ? 0.5 : 0.8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "语音排队中，轮到了会自动播放"))
        } else if fid != nil || (latest && (p.isActive || p.canReplay || s.isSpeaking)) {
            HStack(spacing: Self.spacing) {
                // 播放键之间间距 0、每颗宽度就是点击区宽度（`CCHitRules.Reply`）：挨着但不重叠、不留缝。
                HStack(spacing: CCHitRules.Reply.keySpacing) {
                    controlButton("gobackward.10", "后退") { Task { await local.perform(.seek(-10), slot: s, fid: fid) } }
                        .disabled(!canSeek)
                    // 播放 / 暂停这一颗：本地有这段的完整音频就外加一个圆角方框（Chris 12-14 22:23）。
                    // 外观只看「在不在本地」（`CCReplyCacheRules.look`），读的是 `CCReplyAudioStore` 那一份索引 ——
                    // 预合成写盘、直播段整段到达、历史取回、淘汰，那一刻这里就重画。
                    let cache = CCReplyCacheRules.look(cached: CCReplyAudioStore.shared.has(room: s.name, fid: fid))
                    Group {
                        if audible {
                            controlButton("pause.fill", "暂停") { Task { await local.perform(.pause, slot: s, fid: fid) } }
                        } else if isLocal || remoteLive || shelvedAt != nil {
                            controlButton("play.fill", "继续") { Task { await local.perform(.resume, slot: s, fid: fid) } }
                        } else {
                            controlButton("play.fill", "播放") { Task { await local.perform(.resume, slot: s, fid: fid) } }
                        }
                    }
                    .modifier(CCCachedFrame(look: cache, tint: Self.tint, size: Self.cacheFrameSize,
                                            radius: Self.cacheFrameRadius, reduceMotion: reduceMotion))
                    controlButton("goforward.10", "前进") { Task { await local.perform(.seek(10), slot: s, fid: fid) } }
                        .disabled(!canSeek)
                    // 跳过本段（Chris 12-14 22:49）：只画在当前段上；最后一段也能按 ＝ 直接播完、结束播放（12-21 13:49，`CCPlaybackRules.skipButton`）。
                    let skip = CCPlaybackRules.skipButton(local.snapshot(s), fid)
                    if skip.show {
                        controlButton("forward.end.fill", "跳过本段") { Task { await local.perform(.skip, slot: s, fid: fid) } }
                            .disabled(!skip.enabled)
                    }
                    // 重播放在前进后面：后退 · 播放 · 前进 三颗一组，播放夹在中间（Chris 2026-12-10）
                    controlButton("arrow.counterclockwise", "重播", last: true) { Task { await local.perform(.replay, slot: s, fid: fid) } }
                }
                if let shelvedAt {
                    Text(verbatim: CCPlaySync.shelfLabel(shelvedAt))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                // 服务端重播不了、`cc.audio` 也取不到（历史回复，服务端重播缓存 7 天）：如实写出来（12-10）。
                // 服务端说这段**根本没合成出来**（12-16）：写「语音没生成」，旁边给「重新生成」 —— 点了让服务端
                // 现合成一遍、发过来，到了就本地放。
                if let fid, !isLocal {
                    let hs = CCHistoryAudio.shared.status(room: s.name, kind: .reply, ref: fid)
                    if let note = CCHistoryAudioRules.label(hs) {
                        Text(verbatim: note)
                            .font(.system(size: 12))
                            .lineLimit(1)
                    }
                    if CCHistoryAudioRules.offersRegen(hs) {
                        Button {
                            Task {
                                if await CCHistoryAudio.shared.regenerate(s, ref: fid) != nil {
                                    local.play(slot: s, fid: fid)
                                }
                            }
                        } label: {
                            Text(verbatim: CCHistoryAudioRules.regenTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .underline()
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(CCHistoryAudioRules.regenTitle)
                    }
                }
                // 同一条进度：本地播时吃本地播放器的 played / duration（出声时 0.2 秒刷一次），远程吃 progress 轮询。
                if isLocal, local.duration > 0 {
                    ProgressView(value: min(local.played, local.duration), total: local.duration)
                        .tint(.fg2)
                        .frame(maxWidth: 60)
                } else if remoteLive, let total = p.total, total > 0 {
                    ProgressView(value: min(p.played, total), total: total)
                        .tint(.fg2)
                        .frame(maxWidth: 60)
                }
            }
            .frame(minHeight: barMinHeight)
            .labelStyle(.iconOnly)
            .font(.system(size: Self.iconSize, weight: Self.iconWeight))
            .foregroundStyle(Self.tint)
            .opacity(dim ? 0.3 : 1)
            .ccAnimation(.easeOut(duration: 0.15), value: dim)
        }
    }

    /// Mac 上整行小一号，别抢眼（Chris 2026-12-09）。
    #if os(macOS)
        private static let iconSize: CGFloat = 12
        /// 播放键那组和后面的「音频已过期」/ 进度条之间（播放键之间是 0，见 `CCHitRules.Reply`）。
        private static let spacing: CGFloat = 3 * .grid
        /// Mac：笔画 medium → regular、颜色从带紫调的 `.fg2`（#5A5E7A）换成图标栏那个中性灰，
        /// 跟微信图标一个粗细一个灰（2026-12-12）。
        private static let iconWeight: Font.Weight = .regular
        private static let tint: Color = CCMacLook.icon
        private static let dimsWhenIdle = true
        /// 「已缓存」方框：Mac 上图标 12 号，框比图标四周各宽出 4～5 pt，
        /// 不撑开这一行（overlay 不参与布局），也不碰到两边的 ±10 秒（按钮布局框 28 宽，框 22 宽画在里面）。
        private static let cacheFrameSize = CGSize(width: 22, height: 19)
        private static let cacheFrameRadius: CGFloat = 5
    #else
        /// 手机上按钮放大：15 号图标总按不到（Chris 2026-12-10）。点击区 2026-12-15 起 44×44（`CCHitRules.Reply`）。
        private static let iconSize: CGFloat = 21
        private static let spacing: CGFloat = 1 * .grid
        private static let iconWeight: Font.Weight = .medium
        private static let tint: Color = .fg2
        /// 触屏没有悬停（iPad 两栏也一样），压淡了就再也亮不起来 —— iOS 一律不压。
        private static let dimsWhenIdle = false
        /// 「已缓存」方框：手机上图标 21 号、布局框 44×36，框画在里面一圈（不撑开这一行）。
        private static let cacheFrameSize = CGSize(width: 34, height: 30)
        private static let cacheFrameRadius: CGFloat = 8
    #endif

    /// 点击区（2026-12-15）：原来 Mac 上只有字形本身（约 13×14 pt，键间 12 pt 全是死区），手机 40×36、键间 4 pt 死区。
    /// 现在布局框取 `CCHitRules.Reply.key`（Mac 28×16、手机 44×36）、键间 0，上下再用 contentShape 外扩到 28 / 44 ——
    /// 气泡不变高。`last`（重播）往右再吃掉和步骤图标之间空隙的一半。
    private func controlButton(_ symbol: String, _ title: String, last: Bool = false,
                               _ action: @escaping () -> Void) -> some View {
        let p = CCHitRules.current
        let size = CCHitRules.Reply.key(p)
        return Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)   // 四颗齐了放不下字，只留图标（读屏仍念标题）
                .frame(width: size.width, height: size.height)
                .ccHitOutset(CCHitRules.Reply.keyOutset(p, last: last))
        }
        .buttonStyle(.plain)
    }
}

/// 播放 / 暂停那颗按钮外面「已缓存到本地」的圆角方框（Chris 2026-12-14 22:23），加读屏文字和 Mac 悬停提示。
///
/// 外观、文字、淡入时长全在 `CCReplyCacheRules`（离线可测），这里只画。
/// 方框是 overlay：**不参与布局**，有没有框这一行都不挪；也不接点击（`allowsHitTesting(false)`）。
private struct CCCachedFrame: ViewModifier {
    let look: CCReplyCacheRules.Look
    let tint: Color
    let size: CGSize
    let radius: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(tint.opacity(CCReplyCacheRules.strokeOpacity), lineWidth: CCReplyCacheRules.strokeWidth)
                    .frame(width: size.width, height: size.height)
                    .opacity(look.framed ? 1 : 0)
                    .animation(CCReplyCacheRules.fade(reduceMotion: reduceMotion).map { Animation.easeOut(duration: $0) },
                               value: look.framed)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // 读屏：「播放，已缓存到本地」/「播放，在线」—— 名字来自按钮自己的 Label，这里补后半句。
            .accessibilityValue(Text(verbatim: look.accessibilityValue))
        #if os(macOS)
            // ⚠️ `.help` 同时会被当成读屏的提示（hint）念出来；只在 Mac 上加，手机 / iPad 不念两遍。
            .help(Text(verbatim: look.tooltip))
        #endif
    }
}

/// 聊天页 / 会话列表的配色，照微信（Chris 2026-12-07 23:29 发的参考图），**跟系统深浅色走**：
/// 深色＝中性深灰底、灰气泡、暗绿气泡；浅色＝浅灰底、白气泡、微信那种亮绿。自己气泡一律深色字。
///
/// ⚠️ 12-08 06:53 截图：第一版只写了深色值，手机在浅色模式下名字用的是自适应前景色（变成深色），
/// 叠在写死的深灰底上几乎看不见。底色和前景必须同一套深浅判断。
enum CCChatLook {
    static let background = Color.ccAdaptive(light: Color(white: 0.93), dark: Color(white: 0.07))
    static let theirs = Color.ccAdaptive(light: .white, dark: Color(white: 0.17))
    static let mine = Color.ccAdaptive(light: Color(red: 149 / 255, green: 236 / 255, blue: 105 / 255),
                                       dark: Color(red: 0.24, green: 0.71, blue: 0.41))
    /// 自己气泡（绿底）上的字：照飞书正文色 #1F2329（2026-12-15，原来是黑色 88% ≈ #1F1F1F 偏黑）。气泡绿不动。
    static let onMine = CCChatType.inkLight
    /// 微信的品牌绿 #07C160：标签栏选中、开关、当前头像框用它。气泡那个浅绿（#95EC69）只用在气泡上 ——
    /// Chris 2026-12-08 11:25：「这个绿也太浅了，跟微信那个绿的色号不一样」（标签栏染的是气泡色）。
    static let brand = Color(red: 7 / 255, green: 193 / 255, blue: 96 / 255)
    static let timestamp = Color.ccAdaptive(light: Color(white: 0.55), dark: Color(white: 0.45))
    /// 输入行底条（比聊天底略浅 / 略深一档）和输入框底色。
    static let inputBar = Color.ccAdaptive(light: Color(white: 0.97), dark: Color(white: 0.11))
    static let field = Color.ccAdaptive(light: .white, dark: Color(white: 0.19))
    static let hairline = Color.ccAdaptive(light: Color(white: 0.85), dark: Color(white: 0.2))
    // 会话列表 / 标签栏，照微信首页（Chris 2026-12-08 13:08「做成一模一样的」）：
    // 顶部和搜索区灰底 #EDEDED，列表行白底，次要字 #B2B2B2，分隔线 #E5E5E5，标签栏 #F7F7F7。
    static let page = Color.ccAdaptive(light: Color(red: 237 / 255, green: 237 / 255, blue: 237 / 255),
                                       dark: Color(white: 0.07))
    static let row = Color.ccAdaptive(light: .white, dark: Color(white: 0.1))
    /// Mac 左栏里右边正打开着的那一行（微信 Mac 版的选中灰）。手机不用。
    static let selectedRow = Color.ccAdaptive(light: Color(white: 0.87), dark: Color(white: 0.2))
    /// 次要字（列表时间 / 预览）。2026-12-15 照飞书移动端 #8F959E（原来微信的 #B2B2B2，见 `CCChatType.mutedLight`）。
    static let secondaryText = Color.ccAdaptive(light: CCChatType.mutedLight, dark: Color(white: 0.42))
    /// 名字 / 标题。2026-12-15 照飞书 #1F2329（原来 #191919，见 `CCChatType.inkLight`）。
    static let primaryText = Color.ccAdaptive(light: CCChatType.inkLight, dark: Color(white: 0.9))
    /// 手机 bot 回复正文：浅色照飞书 #1F2329（原来 `.fg0` 带紫调的 #14152B），深色维持 `.fg0` 的深色值。
    static let body = Color.ccAdaptive(light: CCChatType.inkLight,
                                       dark: Color(red: 0.949, green: 0.953, blue: 0.980))
    static let separator = Color.ccAdaptive(light: Color(red: 229 / 255, green: 229 / 255, blue: 229 / 255),
                                            dark: Color(white: 0.17))
    static let tabBar = Color.ccAdaptive(light: Color(red: 247 / 255, green: 247 / 255, blue: 247 / 255),
                                         dark: Color(white: 0.09))
}

extension Color {
    /// 一个跟系统深浅色走的颜色。
    static func ccAdaptive(light: Color, dark: Color) -> Color {
        #if os(macOS)
            Color(NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
            })
        #else
            Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #endif
    }
}

/// 气泡侧边那个小尖角（微信那种），尖朝 `pointsLeft` 那边。
/// `nonisolated`：工程默认 MainActor 隔离，`Shape.path(in:)` 是非隔离要求（同 `CCTileNeckShape`）。
nonisolated struct CCBubbleTail: Shape {
    var pointsLeft: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if pointsLeft {
            p.move(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        }
        p.closeSubpath()
        return p
    }
}

private extension View {
    /// 圆角气泡底 ＋ 侧边小尖角。
    func ccBubble(_ color: Color, tailLeft: Bool) -> some View {
        background(RoundedRectangle(cornerRadius: 6).fill(color))
            .background(alignment: tailLeft ? .topLeading : .topTrailing) {
                CCBubbleTail(pointsLeft: tailLeft)
                    .fill(color)
                    .frame(width: 6, height: 11)
                    .offset(x: tailLeft ? -5 : 5, y: 12)
            }
    }
}


/// 给子视图的宽度提议封顶，但尺寸仍跟着子视图走（短消息不会被撑到最大宽度）。
/// `.frame(maxWidth:)` 做不到这一点：它会把框撑到 maxWidth。`max` 取 `.infinity` 时原样透传，iOS 行为不变。
struct CCMaxWidth: Layout {
    let max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let w = proposal.width.map { Swift.min($0, max) } ?? (max.isFinite ? max : nil)
        return child.sizeThatFits(ProposedViewSize(width: w, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: bounds.origin, anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// 表情胶囊（12-16 第二期照飞书 / 微信重画，§13.7）：浅灰底圆角胶囊，表情在胶囊里上下左右居中，有人数时右边写数字。
///
/// - `mine == true`：bot 回复底部、你自己点的 —— 浅灰底 ＋ 一圈淡强调色细描边（不再是实心蓝底），点一下撤回；
/// - `mine == false`：你的消息下面、bot 点的（`<react/>`）—— 浅灰底、无描边，只能看。
/// 表情放进 `pillEmojiBox` 见方的框里居中（`CCEmojiGlyph`），不靠字形自己的基线和左右留白。
struct CCReactionPills: View {
    let emojis: [String]
    var mine: Bool = true
    var botName: String = ""
    let tap: ((String) -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(emojis, id: \.self) { e in
                if let tap {
                    Button { tap(e) } label: { pill(e) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: CCReactionRules.accessibilityLabel(e)))
                } else {
                    pill(e)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: CCReactionRules.botAccessibilityLabel(e, botName: botName)))
                }
            }
        }
    }

    private func pill(_ e: String, count: Int = 1) -> some View {
        HStack(spacing: CGFloat(CCReactionRules.pillCountGap)) {
            CCEmojiGlyph(emoji: e, size: CCReactionRules.pillEmojiSize, box: CCReactionRules.pillEmojiBox)
            if let n = CCReactionRules.pillCount(count) {
                Text(verbatim: n)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, CGFloat(CCReactionRules.pillPadH))
        .frame(height: CGFloat(CCReactionRules.pillHeight))
        .background(Capsule().fill(Color.primary.opacity(mine ? 0.06 : 0.08)))
        .overlay {
            if mine { Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1) }
        }
        .contentShape(Capsule())
    }
}

/// 一个表情字形，放进 `box` 见方的框里上下左右居中。
///
/// 直接 `Text(e).padding()` 会偏：emoji 字形坐在基线上、行框下面还留着下行部的空，左右留白也不对称 ——
/// 第一期胶囊和浮条选中圈「表情不居中」就是这个。`fixedSize` 先让字形按自然大小排好，再放进定宽定高的框居中；
/// 剩下的竖直偏差用 `CCReactionRules.emojiNudgeY` 修（真机截图量出来的，见 §13.7）。
struct CCEmojiGlyph: View {
    let emoji: String
    let size: Double
    let box: Double

    var body: some View {
        Text(verbatim: emoji)
            .font(.system(size: CGFloat(size)))
            .lineLimit(1)
            .fixedSize()
            .offset(y: CGFloat(CCReactionRules.emojiNudgeY(size: size)))
            .frame(width: CGFloat(box), height: CGFloat(box))
    }
}

// MARK: - 新聊天页的一行（`feat/chat-pipeline`，设计稿 §4.3）

/// 新列表（iOS `CCChatListController` 的格子、Mac `CCChatListMac`）里的一行，只读仓库里这一行的值（`CCChatItem`）。
/// 画法照抄上面 `ChatView` 的几种气泡（同一个文件，才能用到 `CCReplyControls` 这些文件内私有的视图）；
/// 跟老界面的区别只在数据：每一行一个 id，表情 / 引用 / 轮次 / 发送状态都是这一行自己的字段，不按文字或「最后一条」去猜。
/// 时间分隔（`showTime`）是列表按上下邻居算好给的。
struct CCChatRowView: View {
    let item: CCChatItem
    let slot: CCRoomSlot
    /// 聊天区宽度（含左右边距），气泡上限按它算。
    let chatWidth: CGFloat
    let showTime: Bool
    var flash = false

    @Environment(\.ccWide) private var wide
    @Environment(\.ccStageHighlight) private var stageHighlight
    @Environment(\.ccStageSelectSlide) private var stageSelectSlide
    @ScaledMetric(relativeTo: .body) private var bodySize = CCChatType.bodySize
    private var bodyLineSpacing: CGFloat { CCChatType.lineSpacing(for: bodySize) }

    #if os(macOS)
        static let avatarGap: CGFloat = 14
        static let sideInset: CGFloat = 20
    #else
        static let avatarGap: CGFloat = 2 * .grid
        static let sideInset: CGFloat = 3 * .grid
    #endif
    static let avatarSide: CGFloat = 36
    /// bot 气泡行尾 `Spacer` 的最小宽：气泡最多顶到离右边这么远。
    static let trailingGap: CGFloat = 12 * .grid

    /// 一行里气泡以外的东西一共占多宽（`CCBubbleWidth.rowBubble` 的 `rowReserve`）：Mac 138、iOS 116。
    static var bubbleRowReserve: CGFloat { 2 * sideInset + avatarSide + avatarGap + trailingGap }

    /// 一条 bot 气泡（含内边距）最宽能多宽 —— 封顶值和行里剩的取小，规则见 `CCBubbleWidth.rowBubble`。
    /// 「处理中」卡片固定取这个宽（12-19 21:47）。
    static func bubbleOuterMax(chatWidth: CGFloat, wide: Bool) -> CGFloat {
        CGFloat(CCBubbleWidth.rowBubble(chatWidth: Double(chatWidth), wide: CCChatType.capsBubbles(wide: wide),
                                        ratio: Double(CCChatType.bubbleMaxRatio), cap: Double(CCChatType.bubbleMaxCap),
                                        rowReserve: Double(bubbleRowReserve)))
    }

    private var capsBubbles: Bool { CCChatType.capsBubbles(wide: wide) }

    private var bubbleLimit: CGFloat { CCChatType.bubbleContentMax(chatWidth: chatWidth, wide: capsBubbles) }
    private var mine: Color {
        #if os(macOS) || os(iOS)
            wide ? CCMacLook.mine : CCChatLook.mine
        #else
            CCChatLook.mine
        #endif
    }
    private var bodyColor: Color {
        #if os(macOS) || os(iOS)
            wide ? CCMacLook.primary : CCChatLook.body
        #else
            CCChatLook.body
        #endif
    }
    private var timestampColor: Color {
        #if os(macOS) || os(iOS)
            wide ? CCMacLook.secondary : CCChatLook.timestamp
        #else
            CCChatLook.timestamp
        #endif
    }
    private var theirs: Color {
        #if os(iOS)
            wide ? CCMacLook.theirs : CCChatLook.theirs
        #elseif os(macOS)
            CCMacLook.theirs
        #else
            CCChatLook.theirs
        #endif
    }

    /// 这一行换成老的聊天记录行（引用规则 `CCQuoteRules.make(line:)` 吃它）。
    private var line: CCChatHistory.Line {
        CCChatHistory.Line(id: item.id, date: Date(timeIntervalSince1970: item.ts), agent: item.side != .mine,
                           text: item.text, kind: item.isNotice ? CCChatHistory.Line.noticeKind : nil,
                           voiceRef: item.voiceRef, atts: item.atts, quote: item.quote, reactions: item.reactions)
    }

    var body: some View {
        VStack(spacing: 3 * .grid) {
            if showTime {
                Text(verbatim: Self.stamp(Date(timeIntervalSince1970: item.ts), twentyFourHour: wide))
                    .font(.system(size: 12))
                    .foregroundStyle(timestampColor)
                    .frame(maxWidth: .infinity)
            }
            content
        }
        .padding(.horizontal, Self.sideInset)
        .background(Color.yellow.opacity(flash ? 0.25 : 0))
        // 界面回归按它找行（不按文字 / 下标）：cc.row.<bot|mine|notice>，里面的元素照常可访问
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cc.row.\(item.side.rawValue)")
    }

    @ViewBuilder
    private var content: some View {
        if let sid = item.effectiveUISid {
            let _ = slot.uiStore.revision
            let isShow = item.uiTemplate == "show" || slot.uiStore.template(for: sid) == "show"
            if let onSelect = stageSelectSlide, isShow {
                CCStageCompactShowRow(item: item, surfaceID: sid, slot: slot, chatWidth: chatWidth) {
                    onSelect(item.id, sid)
                }
            } else if let vm = slot.uiStore.surface(for: sid), vm.rootNode != nil {
                CCUISurfaceRow(surfaceID: sid, viewModel: vm, slot: slot, chatWidth: chatWidth)
            } else if item.uiTemplate == "show", item.uiStage != nil {
                VStack(alignment: .leading, spacing: 6) {
                    agentBubble
                    #if os(iOS) || os(macOS)
                    CCTrimmedStageButton(slot: slot, lineID: item.id, surfaceID: sid)
                        .padding(.leading, Self.avatarSide + Self.avatarGap)
                    #endif
                }
            } else {
                agentBubble
            }
        } else if item.isNotice {
            noticeLine
        } else if item.side == .mine, item.hasAtts, let ref = item.voiceRef {
            voiceWithAtts(ref)
        } else if item.hasAtts {
            attachLine
        } else if item.side == .bot {
            agentBubble
        } else if let ref = item.voiceRef {
            voiceLine(ref, text: CCHistoryAudioRules.transcript(item.text))
        } else {
            userBubble
        }
    }

    /// 按住说话那一行：本机录的画原声气泡，别的设备 / 补拉来的画远端语音气泡（点了用 `cc.audio` 取）。
    @ViewBuilder
    private func voiceLine(_ ref: String, text: String) -> some View {
        if let clip = slot.voiceNote.clips.clips.first(where: { $0.id == ref }) {
            voiceBubble(clip)
        } else {
            VStack(alignment: .trailing, spacing: .grid) {
                CCRemoteVoiceBubble(slot: slot, ref: ref, text: text,
                                    avatarGap: Self.avatarGap, textSize: bodySize, maxContent: bubbleLimit,
                                    mine: mine, quote: quoteAction(CCQuoteRules.make(line: line, botName: CCBotName.display(slot.name)))) { myAvatar }
                quoteBlock(item.quote).padding(.trailing, Self.avatarSide + Self.avatarGap)
                botReactions.padding(.trailing, Self.avatarSide + Self.avatarGap)
            }
        }
    }

    /// 按住说话带着输入框附件发的那一条（12-21，Chris：「把图和语音一块发出去」）：**一行**里语音气泡在上、
    /// 缩略图（和输入框里打的字）紧贴在下，右边对齐气泡（让出头像那一列），跟打字配图那条同一套附件画法。
    /// 本机那条的字从语音那段的 `bundle` 取；别的设备 / 补拉来的只有兜底正文（「[图片] 名 转写」），去掉标签当转写画。
    private func voiceWithAtts(_ ref: String) -> some View {
        let d = CCAttachRules.display(text: "", atts: item.atts)
        let local = slot.voiceNote.clips.clips.first { $0.id == ref }
        let typed = local?.bundle?.text ?? ""
        let remoteText = CCHistoryAudioRules.transcript(CCAttachRules.stripLabels(item.text, atts: item.atts ?? []))
        let l = line
        let s = slot
        let canQuote = item.send != .failed
        return VStack(alignment: .trailing, spacing: 2 * .grid) {
            voiceLine(ref, text: remoteText)
            VStack(alignment: .trailing, spacing: 2 * .grid) {
                CCAttachPieces(slot: slot, pieces: d.pieces, mine: true, wide: wide, maxWidth: bubbleLimit)
                    .environment(\.ccQuoteAttachment, canQuote ? { (meta: CCAttachMeta) in
                        s.quote = CCQuoteRules.make(att: meta, lineID: l.id, agent: l.agent, botName: s.name)
                    } : nil)
                if !typed.isEmpty {
                    CCMaxWidth(max: bubbleLimit) {
                        CCBubbleText(text: typed,
                                     style: .init(size: bodySize, lineSpacing: bodyLineSpacing,
                                                  color: CCChatLook.onMine, markdown: false),
                                     copyAll: CCCopyRules.text(typed), quote: nil)
                    }
                    .padding(.horizontal, CCChatType.bubblePadH)
                    .padding(.vertical, CCChatType.bubblePadV)
                    .ccBubble(mine, tailLeft: false)
                    .ccSelectableBubble(copy: CCCopyRules.text(typed), quote: nil)
                }
            }
            .padding(.trailing, Self.avatarSide + Self.avatarGap)
            .padding(.leading, 12 * .grid)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: "这段语音带的 \(item.atts?.count ?? 0) 个附件"))
        }
    }

    // MARK: 小件

    private var botAvatar: some View { Self.botAvatarView(room: slot.name) }
    /// bot 回复气泡左边的头像。「处理中」卡片那一行（`CCWorkingRow`）用同一个，尺寸位置一模一样。
    static func botAvatarView(room: String) -> some View { CCSquareAvatar(room: room, side: avatarSide) }
    private var myAvatar: some View { CCMyAvatarButton(side: Self.avatarSide) }

    private func quoteAction(_ q: CCQuoteRef?) -> (() -> Void)? {
        guard let q else { return nil }
        let s = slot
        return { s.quote = q }
    }

    @ViewBuilder
    private func quoteBlock(_ q: CCQuoteRef?) -> some View {
        if let q { CCQuoteBlock(slot: slot, quote: q, textSize: bodySize, maxWidth: bubbleLimit) }
    }

    /// bot 给「我」这一行点的表情：这一行自己的字段（不再按正文开头去找，G2）。
    @ViewBuilder
    private var botReactions: some View {
        if let r = item.reactions, !r.isEmpty {
            CCReactionPills(emojis: r, mine: false, botName: CCBotName.display(slot.name), tap: nil)
        }
    }

    private var reactAction: ((String) -> Void)? {
        guard CCReactionRules.canReact(lineID: item.id), slot.serverSupportsReact else { return nil }
        let f = slot.feed, id = item.id
        return { e in f.toggleReaction(id, e) }
    }

    /// 步骤入口：只认随行到达的轮次（`turnLog`），不按时间窗推（G4）。本机还没有那一轮的记录就不画。
    private var turn: CCTurnSteps.TurnRef? {
        guard let g = item.turnLog, !g.isEmpty else { return nil }
        return slot.botStatus.turnRefs.first { $0.log == g }
    }

    /// 本机发的那条左边的状态：发送中 / 未确认转圈，失败红色感叹号（点了重发）。附件消息看 `CCAttachSender` 那份。
    @ViewBuilder
    private var sendStatus: some View {
        let attachMsg: CCAttachSender.Message? = item.id.hasPrefix("cca-") ? slot.attach.state(cid: String(item.id.dropFirst(4))) : nil
        if let m = attachMsg {
            switch m.state {
            case .sending: spinner
            case .failed: failedButton { slot.attach.retry(m.cid) }
            case .sent: EmptyView()
            }
        } else {
            switch item.send {
            case .pending, .unconfirmed: spinner
            case .queued:
                // bot 不在忙了还挂着「排队中」＝ 这条没进锁就被处理掉了（命令 / 急停之类），不再显示
                if slot.botStatus.snap?.on == true { CCQueuedBadge(slot: slot, id: item.id) }
            case .failed:
                if item.id.hasPrefix("cca-") { failedButton { slot.feed.retry(item.id) } } else { EmptyView() }
            default: EmptyView()
            }
        }
    }

    private var spinner: some View {
        ProgressView()
            .controlSize(.small)
            .frame(width: 36, height: 36)
            .accessibilityLabel(Text(verbatim: "发送中"))
    }

    private func failedButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.red)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "没发出去，点一下重发"))
    }

    @ViewBuilder
    private var failReason: some View {
        if item.send == .cancelled {
            CCCancelledLine(slot: slot, id: item.id)
        } else if item.send == .failed, let why = item.error, why != CCVoiceDelivery.undeliveredError {
            Text(verbatim: why)
                .font(.system(size: 12))
                .foregroundStyle(.red)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: 几种气泡（照 ChatView）

    private var noticeLine: some View {
        let text = item.text
        let q = CCQuoteRules.make(line: line, botName: CCBotName.display(slot.name))
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: Self.avatarSide * 0.42))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: Self.avatarSide, height: Self.avatarSide)
                .background(RoundedRectangle(cornerRadius: CCSquareAvatar.cornerRadius(for: Self.avatarSide),
                                             style: .continuous).fill(Color(white: 0.45)))
                .accessibilityLabel(Text(verbatim: "收件箱"))
            CCMaxWidth(max: bubbleLimit) {
                CCBubbleText(text: text,
                             style: .init(size: bodySize - 1, lineSpacing: CCChatType.lineSpacing(for: bodySize - 1),
                                          color: wide ? bodyColor : .fg1, markdown: true),
                             copyAll: CCCopyRules.text(text), quote: quoteAction(q))
            }
            .padding(.horizontal, CCChatType.bubblePadH)
            .padding(.vertical, CCChatType.bubblePadV)
            .ccBubble(theirs, tailLeft: true)
            .ccSelectableBubble(copy: CCCopyRules.text(text), quote: quoteAction(q))
            Spacer(minLength: 12 * .grid)
        }
    }

    private var agentBubble: some View {
        let fid: String? = item.id.hasPrefix("ccr-") ? String(item.id.dropFirst(4)) : nil
        let playFid: String? = item.spoken == false ? nil : fid
        let isStagePlaying = fid.map { stageHighlight?.matches($0) == true } ?? false
        let q = quoteAction(CCQuoteRules.make(line: line, botName: CCBotName.display(slot.name)))
        let turn = self.turn
        return CCHoverReader { hovering in
            HStack(alignment: .top, spacing: Self.avatarGap) {
                botAvatar
                CCMaxWidth(max: bubbleLimit) {
                    VStack(alignment: .leading, spacing: 2 * .grid) {
                        if isStagePlaying, let stageHighlight, !CCMarkdownBlocks.hasBlock(item.text) {
                            CCStageHighlightedBubbleText(highlight: stageHighlight, text: item.text,
                                                         size: bodySize, lineSpacing: bodyLineSpacing, color: bodyColor)
                        } else {
                            CCBubbleText(text: item.text,
                                         style: .init(size: bodySize, lineSpacing: bodyLineSpacing, color: bodyColor, markdown: true),
                                         copyAll: CCCopyRules.text(item.text), quote: q,
                                         react: reactAction, reacted: item.reactions ?? [])
                        }
                        // 播放控制只挂在有 fid 且非仅显示（spoken != false）的回复上（G8：不再把「最后一条」当成正在播的那条）
                        if playFid != nil || turn != nil {
                            HStack(spacing: CCHitRules.Reply.tailGap(CCHitRules.current)) {
                                if let playFid { CCReplyControls(slot: slot, fid: playFid, latest: false, hovering: hovering) }
                                if let turn { CCStepsEntry(slot: slot, turn: turn, hovering: hovering) }
                            }
                        }
                        if let r = item.reactions, !r.isEmpty {
                            let f = slot.feed, id = item.id
                            CCReactionPills(emojis: r, mine: true) { f.toggleReaction(id, $0) }
                        }
                    }
                }
                .padding(.horizontal, CCChatType.bubblePadH)
                .padding(.vertical, CCChatType.bubblePadV)
                .ccBubble(theirs, tailLeft: true)
                .overlay {
                    if isStagePlaying {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                }
                .ccSelectableBubble(copy: CCCopyRules.text(item.text), quote: q)
                Spacer(minLength: Self.trailingGap)
            }
        }
    }

    private var userBubble: some View {
        let split = CCQuoteRules.splitPrefixed(item.text)
        let text = split?.body ?? item.text
        let quote = item.quote ?? split?.quote
        let q = item.send == .failed ? nil : CCQuoteRules.make(line: line, botName: CCBotName.display(slot.name))
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            Spacer(minLength: 12 * .grid)
            sendStatus
            VStack(alignment: .trailing, spacing: .grid) {
                CCMaxWidth(max: bubbleLimit) {
                    CCBubbleText(text: CCChatText.attachments(text),
                                 style: .init(size: bodySize, lineSpacing: bodyLineSpacing,
                                              color: CCChatLook.onMine, markdown: false),
                                 copyAll: CCCopyRules.text(text), quote: quoteAction(q))
                }
                .padding(.horizontal, CCChatType.bubblePadH)
                .padding(.vertical, CCChatType.bubblePadV)
                .ccBubble(mine, tailLeft: false)
                .ccSelectableBubble(copy: CCCopyRules.text(text), quote: quoteAction(q))
                .opacity(item.send == .cancelled ? 0.45 : 1)
                quoteBlock(quote)
                botReactions
                failReason
                localDelete
            }
            myAvatar
        }
    }

    private var attachLine: some View {
        let d = CCAttachRules.display(text: item.text, atts: item.atts)
        let mineSide = item.side == .mine
        let canQuote = item.send != .failed
        let l = line
        let s = slot
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            if mineSide {
                Spacer(minLength: 12 * .grid)
                sendStatus
            } else {
                botAvatar
            }
            VStack(alignment: mineSide ? .trailing : .leading, spacing: 2 * .grid) {
                CCAttachPieces(slot: slot, pieces: d.pieces, mine: mineSide, wide: wide, maxWidth: bubbleLimit)
                    .environment(\.ccQuoteAttachment, canQuote ? { (meta: CCAttachMeta) in
                        s.quote = CCQuoteRules.make(att: meta, lineID: l.id, agent: l.agent, botName: s.name)
                    } : nil)
                if let cap = d.caption {
                    let capQuote = canQuote ? CCQuoteRules.make(line: l, botName: CCBotName.display(slot.name), caption: cap) : nil
                    CCMaxWidth(max: bubbleLimit) {
                        CCBubbleText(text: cap,
                                     style: .init(size: bodySize, lineSpacing: bodyLineSpacing,
                                                  color: mineSide ? CCChatLook.onMine : bodyColor, markdown: !mineSide),
                                     copyAll: CCCopyRules.text(cap), quote: quoteAction(capQuote))
                    }
                    .padding(.horizontal, CCChatType.bubblePadH)
                    .padding(.vertical, CCChatType.bubblePadV)
                    .ccBubble(mineSide ? mine : theirs, tailLeft: !mineSide)
                    .ccSelectableBubble(copy: CCCopyRules.text(cap), quote: quoteAction(capQuote))
                }
                if mineSide {
                    quoteBlock(item.quote)
                    botReactions
                }
                failReason
            }
            if mineSide { myAvatar } else { Spacer(minLength: 12 * .grid) }
        }
    }

    private func voiceBubble(_ clip: CCVoiceClips.Clip) -> some View {
        let playing = slot.voiceNote.clips.playingID == clip.id
        let tline = CCVoiceNoteRules.transcriptLine(clip.transcript)
        let ok = clip.transcript?.status == .ok
        let q = clip.sent && ok ? CCQuoteRules.make(clipID: clip.id, transcript: clip.transcript?.text) : nil
        let own = item.quote ?? CCQuoteBook.shared.quote(room: slot.name, lineID: "ccv-\(clip.id)")
        let s = slot
        return HStack(alignment: .top, spacing: Self.avatarGap) {
            Spacer(minLength: 12 * .grid)
            // 字节流发完就当已发出、什么都不挂（Chris 12-21 00:07：等转写那几秒转圈，像没发出去）。
            // 后台照旧跟服务端核对，判出没有送达才亮重发键；在 bot 那边排队 ⇒ 小时钟（可取消），跟打字那条一样。
            let since = slot.voiceNote.resending[clip.id]
            switch CCVoiceSendMark.mark(clipSent: clip.sent, resendingFor: since.map { Date().timeIntervalSince($0) },
                                        send: item.send) {
            case .none:
                // 补发刚开始：先不挂，到 1 秒还没完自己亮小时钟
                if let since { CCVoiceResendClock(since: since) }
            case .slow:
                CCVoiceResendClock(since: since ?? Date())
            case .queued:
                if slot.botStatus.snap?.on == true { CCQueuedBadge(slot: slot, id: item.id) }
            case .retry:
                Button {
                    s.voiceNote.resend(clip)
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.orange)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "没发出去，点一下重发"))
                .accessibilityIdentifier("cc.row.voiceRetry")
            }
            VStack(alignment: .trailing, spacing: .grid) {
                CCVoiceBubbleBody(
                    playing: playing,
                    transcript: tline,
                    transcriptDimmed: !ok,
                    copyText: CCCopyRules.voice(clip.transcript),
                    quote: quoteAction(q),
                    textSize: bodySize,
                    lineSpacing: bodyLineSpacing,
                    maxContent: bubbleLimit,
                    mine: mine,
                    toggle: { s.voiceNote.clips.toggle(clip) }
                ) {
                    HStack(spacing: 2 * .grid) {
                        Image(systemName: playing ? "stop.fill" : "play.fill")
                        Image(systemName: "waveform")
                        Text(verbatim: String(format: "%.1f″", clip.duration))
                            .monospacedDigit()
                    }
                }
                quoteBlock(own)
                botReactions
                if item.send == .cancelled { CCCancelledLine(slot: slot, id: item.id) }
                localDelete
            }
            myAvatar
        }
    }

    /// 自己发的、明确失败的行下面一行小字「没有送达 · 删除」/「没听到声音 · 删除」：点一下（或长按）只删本机，不影响服务端。
    @ViewBuilder
    private var localDelete: some View {
        if let label = slot.feed.localDeleteLabel(item) {
            CCLocalDeleteLink(slot: slot, id: item.id, label: label)
        }
    }

    /// 时间行（同 `ChatView.stamp`）。
    static func stamp(_ d: Date, twentyFourHour: Bool = false) -> String {
        let cal = Calendar.current
        if twentyFourHour {
            let hm = CCChatTime.clock24(d, cal)
            if cal.isDateInToday(d) { return hm }
            if cal.isDateInYesterday(d) { return "昨天 " + hm }
            return "\(cal.component(.month, from: d))月\(cal.component(.day, from: d))日 " + hm
        }
        let h = cal.component(.hour, from: d)
        let part = h < 6 ? "凌晨" : h < 12 ? "上午" : h < 13 ? "中午" : h < 18 ? "下午" : "晚上"
        let h12 = h % 12 == 0 ? 12 : h % 12
        let hm = "\(part) \(h12):" + String(format: "%02d", cal.component(.minute, from: d))
        if cal.isDateInToday(d) { return hm }
        if cal.isDateInYesterday(d) { return "昨天 " + hm }
        return "\(cal.component(.month, from: d))月\(cal.component(.day, from: d))日 " + hm
    }
}


/// 补发（点了重发键）途中气泡左边那一格：头 1 秒什么都不画，还没发完才亮一个**不动的**浅灰小时钟 ——
/// 不转圈（Chris 12-21 00:07「一转圈圈人就会焦虑」）。阈值在 `CCVoiceSendMark.slowAfter`。
struct CCVoiceResendClock: View {
    let since: Date
    @State private var shown: Bool

    init(since: Date) {
        self.since = since
        _shown = State(initialValue: CCVoiceSendMark.slowDelay(elapsed: Date().timeIntervalSince(since)) == 0)
    }

    var body: some View {
        Group {
            if shown {
                Image(systemName: "clock")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(verbatim: "还在发"))
            } else {
                Color.clear
            }
        }
        .frame(width: 36, height: 36)
        .task(id: since) {
            let wait = CCVoiceSendMark.slowDelay(elapsed: Date().timeIntervalSince(since))
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled { shown = true }
        }
    }
}

/// 自己那条还在 bot 那边排队（前面还有一轮在跑）：气泡左边一个小时钟。点一下 / 长按 ⇒ 「取消发送」（`cc.line.cancel`，按行 id）。
/// 取消成功气泡变灰、写「已取消」；已经在跑 ⇒ 提示去长按「处理中」卡片停；已经处理完 ⇒ 提示。
struct CCQueuedBadge: View {
    let slot: CCRoomSlot
    let id: String
    @State private var asking = false
    @State private var note: String?
    @State private var busy = false

    var body: some View {
        Button { asking = true } label: {
            VStack(spacing: 1) {
                Image(systemName: busy ? "hourglass" : "clock")
                    .font(.system(size: 16))
                Text(verbatim: "排队中").font(.system(size: 9))
            }
            .foregroundStyle(.secondary)
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!slot.feed.serverSupportsCancel || busy)
        .accessibilityIdentifier("cc.row.queued")
        .accessibilityLabel(Text(verbatim: "排队中，点一下可以取消发送"))
        .contextMenu {
            if slot.feed.serverSupportsCancel {
                Button(role: .destructive) { cancel() } label: { Label("取消发送", systemImage: "xmark.circle") }
            }
        }
        .confirmationDialog("这条还在排队，取消发送？", isPresented: $asking, titleVisibility: .visible) {
            Button("取消发送", role: .destructive) { cancel() }
            Button("不取消", role: .cancel) {}
        } message: {
            Text(verbatim: "取消后 bot 不会收到这条；正在跑的那一轮不受影响。")
        }
        .overlay(alignment: .top) {
            if let note {
                Text(verbatim: note)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .fixedSize()
                    .offset(y: -16)
            }
        }
    }

    private func cancel() {
        guard !busy else { return }
        busy = true
        let feed = slot.feed, id = id
        Task { @MainActor in
            let r = await feed.cancelLine(id)
            busy = false
            switch r {
            case .cancelled: break
            case .running: show("这条正在处理，长按「处理中」卡片可以停")
            case .done: show("这条已经处理完了")
            case .unknown: show("服务刚重启过，这条已经不在队列里")
            case let .failed(why): show("没取消成功：\(why)")
            }
        }
    }

    private func show(_ s: String) {
        note = s
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if note == s { note = nil }
        }
    }
}


/// 「没有送达 · 删除」：点一下弹确认，长按直接出菜单。只删本机这一行（`CCChatStore.removeLocal`），服务端不动。
struct CCLocalDeleteLink: View {
    let slot: CCRoomSlot
    let id: String
    var label = "没有送达 · 删除"
    var message = "这条没有送达服务端，只从这台设备上删掉，bot 那边不受影响。"
    @State private var asking = false

    var body: some View {
        Button { asking = true } label: {
            Text(verbatim: label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .underline()
                .ccLinkHitArea()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cc.row.localDelete")
        .contextMenu {
            Button(role: .destructive) { slot.feed.store.removeLocal(id) } label: {
                Label("删除（只删本机）", systemImage: "trash")
            }
        }
        .confirmationDialog("删除这一行？", isPresented: $asking, titleVisibility: .visible) {
            Button("删除（只删本机）", role: .destructive) { slot.feed.store.removeLocal(id) }
            Button("不删", role: .cancel) {}
        } message: {
            Text(verbatim: message)
        }
    }
}


/// 取消了的那条下面一行：「已取消 · 重发 · 删除」（Chris 12-17 14:55）。
/// 重发 ＝ `cc.line.resubmit`，同一个编号重新交给 bot（位置不变）；服务端不支持就不出。删除只删本机。
struct CCCancelledLine: View {
    let slot: CCRoomSlot
    let id: String
    @State private var busy = false
    @State private var note: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: "已取消").foregroundStyle(.secondary)
                .accessibilityIdentifier("cc.row.cancelled")
            if slot.feed.serverSupportsResubmit {
                Text(verbatim: "·").foregroundStyle(.secondary)
                Button {
                    busy = true
                    Task { @MainActor in
                        let r = await slot.feed.resubmitLine(id)
                        busy = false
                        note = r
                    }
                } label: {
                    Text(verbatim: busy ? "重发中…" : "重发").underline()
                        .ccLinkHitArea()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(busy)
                .accessibilityIdentifier("cc.row.resubmit")
            }
            Text(verbatim: "·").foregroundStyle(.secondary)
            CCLocalDeleteLink(slot: slot, id: id, label: "删除",
                              message: "这条已取消、没有交给 bot，只从这台设备上删掉。")
        }
        .font(.system(size: 12))
        .alert(Text(verbatim: note ?? ""), isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
            Button("好", role: .cancel) {}
        }
    }
}
