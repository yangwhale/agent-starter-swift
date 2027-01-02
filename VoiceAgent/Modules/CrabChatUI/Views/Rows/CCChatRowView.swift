import LiveKitComponents
import SwiftUI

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
