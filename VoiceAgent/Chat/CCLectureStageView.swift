import A2UICore
import A2UISwiftUI
import SwiftUI

/// 多媒体讲课模式全屏动态画板（iPhone 与 Mac 共用）。
/// - 支持自动锁步翻页（投影 `STATE.fid`）、本机手动左右翻页（进入 `Browsing` 不打断音频）、
///   前言导语过渡页、原生静音循环动图、不截断全量表格与单音频通道约束（绝不渲染 A2UI `AudioPlayer`）。
struct CCLectureStageView: View {
    let model: CCLectureStageModel
    var fallbackNode: Node?
    var safeInsets: EdgeInsets = EdgeInsets()
    var zoom: CCImageZoom?
    var onTitleChange: ((String) -> Void)?
    let onClose: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var hudVisible = true
    @State private var isScrubbing = false
    @State private var isZoomed = false
    @State private var hideTask: Task<Void, Never>?
    #if os(iOS)
    @State private var scrolledID: String?
    @State private var syncingScroll = false
    #elseif os(macOS)
    @State private var lastHoverPoint: CCStageHUDRules.HoverPoint?
    @State private var lastManualHideAt: Double?
    #endif

    private var hudPinned: Bool {
        CCStageHUDRules.shouldPinHUD(
            st: model.deckActive ? model.playStatus : .idle,
            isPTTActive: model.slot.isHoldingToTalk,
            isScrubbing: isScrubbing,
            isVoiceOver: voiceOver
        )
    }

    private var showsZoom: Bool {
        #if os(macOS)
        return !model.isTextPage && model.visibleSlide?.kind == "image"
        #else
        return false
        #endif
    }

    private var isPlayingTranscript: Bool {
        model.deckActive && !model.transcriptFid.isEmpty && model.transcriptFid == model.playingFid
    }

    var body: some View {
        GeometryReader { geo in
            let compactLandscape = geo.size.width > geo.size.height && geo.size.height < 480
            #if os(macOS)
            let sideBySide = geo.size.width >= 520
            #else
            let sideBySide = geo.size.width > geo.size.height
            #endif
            let hudBottomPad: CGFloat = model.hasAnyAudioBinding ? (compactLandscape ? 110 : 156) : 64
            let hudTopPad: CGFloat = 72
            ZStack {
                Color.black.ignoresSafeArea()
                if model.layout == .split {
                    if model.isTextPage {
                        // 分屏布局遇到无图段落：不重复画文字页、不留空图区，由真实聊天控件占满（顶部留精简栏）。
                        VStack(spacing: 0) {
                            CCStageSplitTextBar(model: model, isSideBySide: sideBySide, safeInsets: safeInsets, onClose: onClose)
                            CCStageChatPane(model: model, trailingInset: sideBySide ? safeInsets.trailing : 0)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else if sideBySide {
                        let chatW = min(460, max(320, (geo.size.width * 0.38).rounded()))
                        let mediaW = max(1, geo.size.width - chatW)
                        let mediaInsets = EdgeInsets(top: safeInsets.top, leading: safeInsets.leading, bottom: safeInsets.bottom, trailing: 0)
                        HStack(spacing: 0) {
                            ZStack {
                                mediaPane
                                stageHUD(compactLandscape: compactLandscape, compactTitle: mediaW < 460,
                                         isSideBySide: true, insets: mediaInsets)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                            Rectangle().fill(Color.primary.opacity(0.16)).frame(width: 1)
                            CCStageChatPane(model: model, trailingInset: safeInsets.trailing)
                                .frame(width: chatW)
                                .frame(maxHeight: .infinity)
                        }
                    } else {
                        let mediaH = (geo.size.height * 0.40).rounded()
                        let mediaInsets = EdgeInsets(top: safeInsets.top, leading: safeInsets.leading, bottom: 0, trailing: safeInsets.trailing)
                        VStack(spacing: 0) {
                            ZStack {
                                mediaPane
                                stageHUD(compactLandscape: true, compactTitle: geo.size.width < 460,
                                         isSideBySide: false, insets: mediaInsets)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: mediaH)
                            .clipped()
                            Rectangle().fill(Color.primary.opacity(0.16)).frame(height: 1)
                            CCStageChatPane(model: model, trailingInset: 0)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                } else {
                    if model.isTextPage {
                        transcriptPane(topInset: hudTopPad + safeInsets.top, bottomInset: hudBottomPad + safeInsets.bottom)
                    } else {
                        mediaPane
                    }
                    stageHUD(compactLandscape: compactLandscape, compactTitle: geo.size.width < 460,
                             isSideBySide: sideBySide, insets: safeInsets)
                }
            }
        }
        .environment(\.ccA2UISlot, model.slot)
        .onAppear {
            model.start()
            #if os(iOS)
            scrolledID = model.visibleSlide?.id
            #elseif os(macOS)
            model.onPointerMove = { x, y in handlePointerMove(x: x, y: y) }
            model.onPointerExit = { lastHoverPoint = nil }
            #endif
            scheduleHideIfNeeded()
        }
        .onDisappear {
            hideTask?.cancel()
            hideTask = nil
            #if os(macOS)
            model.onPointerMove = nil
            model.onPointerExit = nil
            lastHoverPoint = nil
            #endif
            model.stop()
        }
        .onChange(of: hudPinned) { _, pinned in
            if pinned {
                hideTask?.cancel()
                hideTask = nil
                hudVisible = true
            } else {
                scheduleHideIfNeeded()
            }
        }
        .onChange(of: model.display) { _, _ in
            isZoomed = false
            let t: String
            if model.isTextPage {
                t = model.isPreamble ? "本轮导语" : (model.deckActive ? "文字讲解" : "文字讲稿")
            } else if model.visibleSlide?.kind == "text" {
                t = model.deckActive ? "文字讲解" : "文字讲稿"
            } else {
                t = model.visibleSlide?.title.isEmpty == false ? model.visibleSlide!.title : "讲课画板"
            }
            onTitleChange?(t)
            #if os(iOS)
            guard let newID = model.visibleSlide?.id, scrolledID != newID else { return }
            syncingScroll = true
            withAnimation(.easeInOut(duration: 0.25)) { scrolledID = newID }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(280))
                syncingScroll = false
            }
            #endif
        }
    }

    @ViewBuilder
    private var mediaPane: some View {
        #if os(iOS)
        iosPager
        #else
        macStage
        #endif
    }

    private func stageHUD(compactLandscape: Bool, compactTitle: Bool, isSideBySide: Bool, insets: EdgeInsets) -> some View {
        CCStageHUDView(
            model: model,
            visible: hudVisible || hudPinned,
            isCompactLandscape: compactLandscape,
            compactTitle: compactTitle,
            isSideBySide: isSideBySide,
            safeInsets: insets,
            isScrubbing: $isScrubbing,
            zoom: zoom,
            showsZoom: showsZoom,
            onInteract: { noteInteraction() },
            onClose: onClose
        )
    }

    private func transcriptPane(topInset: CGFloat, bottomInset: CGFloat) -> some View {
        CCStageTranscriptView(
            fid: model.transcriptFid,
            text: model.transcriptText,
            isPreamble: model.isPreamble,
            totalCount: model.totalCount,
            isLive: model.isLive,
            isPlayingThisFid: isPlayingTranscript,
            pos: model.playPos,
            dur: model.deckActive ? model.playDur : nil,
            topInset: topInset,
            bottomInset: bottomInset,
            onTap: { toggleHUD() }
        )
    }

    // MARK: - iPhone 横向分页

    #if os(iOS)
    private var iosPager: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(Array(model.slides.enumerated()), id: \.element.id) { idx, slide in
                    slideContent(slide, isActive: model.visibleIndex == idx)
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(slide.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolledID)
        .scrollDisabled(isZoomed || model.slides.count <= 1)
        .scrollEdgeEffectHidden(true, for: .all)
        .onAppear {
            if let cur = model.visibleSlide?.id, scrolledID != cur { scrolledID = cur }
        }
        .onChange(of: scrolledID) { _, newID in
            guard !syncingScroll, let newID,
                  let idx = model.slides.firstIndex(where: { $0.id == newID }),
                  idx != model.visibleIndex else { return }
            model.userPaged(to: idx)
            noteInteraction()
        }
    }
    #endif

    // MARK: - Mac 独立窗

    #if os(macOS)
    private var macStage: some View {
        ZStack {
            if let slide = model.visibleSlide {
                slideContent(slide, isActive: true)
                    .id(slide.id)
            }
            if model.slides.count > 1 && (hudVisible || hudPinned) {
                HStack {
                    if let i = model.visibleIndex, i > 0 {
                        navArrow("chevron.left", label: "上一张") {
                            noteInteraction()
                            model.userPaged(to: i - 1)
                        }
                    }
                    Spacer()
                    if let i = model.visibleIndex, i + 1 < model.slides.count {
                        navArrow("chevron.right", label: "下一张") {
                            noteInteraction()
                            model.userPaged(to: i + 1)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func navArrow(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 56)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
    }
    #endif

    // MARK: - 内容渲染（严禁渲染 A2UI AudioPlayer）

    @ViewBuilder
    private func slideContent(_ slide: CCLectureSlide, isActive: Bool) -> some View {
        switch slide.kind {
        case "video":
            if let fid = slide.fileID {
                CCFileMediaView(id: fid, large: true) { url in
                    CCLoopingVideo(url: url, large: true, isPlaying: isActive, onTap: { toggleHUD() })
                        .id(url)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                missingMediaView(slide.title)
            }
        case "table":
            tableView(slide)
        case "text":
            let liveText = (slide.fid.isEmpty ? nil : model.slot.feed.store.item("ccr-\(slide.fid)")?.text) ?? slide.fallbackText
            let isPlayingSlide = isActive && model.roomActive && !slide.fid.isEmpty && slide.fid == model.playingFid
            let topPad: CGFloat = 68 + safeInsets.top
            let botPad: CGFloat = model.hasAnyAudioBinding ? (148 + safeInsets.bottom) : (56 + safeInsets.bottom)
            CCStageTranscriptView(
                fid: slide.fid,
                text: liveText,
                isPreamble: false,
                totalCount: model.totalCount,
                isLive: isPlayingSlide && model.playDur == nil,
                isPlayingThisFid: isPlayingSlide,
                pos: isPlayingSlide ? model.playPos : 0,
                dur: isPlayingSlide ? model.playDur : nil,
                topInset: topPad,
                bottomInset: botPad,
                onTap: { toggleHUD() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            if let fid = slide.fileID {
                CCFileMediaView(id: fid, large: true) { url in
                    CCZoomImage(
                        url: url,
                        zoom: zoom,
                        onClose: { onClose() },
                        onSingleTap: { toggleHUD() },
                        onZoomStateChange: { zoomed in
                            if isActive { isZoomed = zoomed }
                        }
                    )
                    .id(url)
                    .ignoresSafeArea()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let fb = fallbackNode, model.slides.count == 1 {
                fallbackTableNode(fb)
            } else {
                missingMediaView(slide.title)
            }
        }
    }

    private func tableView(_ slide: CCLectureSlide) -> some View {
        Group {
            if let table = slide.table {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 10) {
                        if slide.tableCut {
                            Text(verbatim: "超大表已截断，完整表见文字版")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.orange)
                        }
                        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                            if !table.columns.isEmpty {
                                GridRow {
                                    ForEach(Array(table.columns.enumerated()), id: \.offset) { _, col in
                                        Text(verbatim: col)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 9)
                                            .frame(minWidth: 96, maxWidth: 320, alignment: .topLeading)
                                            .background(Color.white.opacity(0.12))
                                            .border(Color.white.opacity(0.18), width: 0.5)
                                    }
                                }
                            }
                            ForEach(Array(table.rows.enumerated()), id: \.offset) { rIdx, row in
                                GridRow {
                                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                        Text(verbatim: cell.isEmpty ? "—" : cell)
                                            .font(.system(size: 13))
                                            .foregroundStyle(.white.opacity(0.92))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .frame(minWidth: 96, maxWidth: 320, alignment: .topLeading)
                                            .background(rIdx % 2 == 1 ? Color.white.opacity(0.04) : Color.clear)
                                            .border(Color.white.opacity(0.14), width: 0.5)
                                    }
                                }
                            }
                        }
                        .textSelection(.enabled)
                        if let note = table.note, !note.isEmpty {
                            Text(verbatim: note)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.68))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 88)
                }
                .ccNoScrollEdgeEffect()
            } else if let fb = fallbackNode, model.slides.count == 1 {
                fallbackTableNode(fb)
            } else if let vm = model.slot.uiStore.surface(for: slide.surfaceID),
                      let grid = Self.findNode(id: "z_col", in: vm.rootNode) ?? Self.findNode(id: "v_grid", in: vm.rootNode) {
                fallbackTableNode(grid)
            } else {
                ScrollView(.vertical) {
                    Text(verbatim: slide.fallbackText.isEmpty ? "表格加载中…" : slide.fallbackText)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 24)
                        .padding(.vertical, 96)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { toggleHUD() }
    }

    private func fallbackTableNode(_ node: Node) -> some View {
        ScrollView(.vertical) {
            ComponentNodeView(node: node)
                .textSelection(.enabled)
                .environment(\.ccA2UIHideAudio, true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white))
                .environment(\.colorScheme, .light)
                .padding(.horizontal, 16)
                .padding(.vertical, 84)
        }
        .ccNoScrollEdgeEffect()
    }

    private func missingMediaView(_ title: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "photo").font(.system(size: 34)).foregroundStyle(.white.opacity(0.45))
            Text(verbatim: title.isEmpty ? "媒体暂不可用" : title).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { toggleHUD() }
    }

    // MARK: - HUD 显隐定时器

    private func toggleHUD() {
        if hudPinned {
            hudVisible = true
            return
        }
        hudVisible.toggle()
        if hudVisible {
            #if os(macOS)
            lastManualHideAt = nil
            #endif
            scheduleHideIfNeeded()
        } else {
            #if os(macOS)
            lastManualHideAt = Date().timeIntervalSince1970
            #endif
            hideTask?.cancel()
            hideTask = nil
        }
    }

    #if os(macOS)
    private func handlePointerMove(x: Double, y: Double) {
        let res = CCStageHUDRules.shouldRevealOnHover(
            previous: lastHoverPoint,
            current: .init(x: x, y: y),
            hudVisible: hudVisible || hudPinned,
            lastManualHideAt: lastManualHideAt,
            now: Date().timeIntervalSince1970
        )
        lastHoverPoint = res.nextPrevious
        if res.reveal { noteInteraction() }
    }
    #endif

    private func noteInteraction() {
        hudVisible = true
        scheduleHideIfNeeded()
    }

    private func scheduleHideIfNeeded() {
        hideTask?.cancel()
        hideTask = nil
        guard !hudPinned, hudVisible else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(CCLectureStageRules.hudHideDelay))
            guard !Task.isCancelled, !hudPinned else { return }
            hudVisible = false
        }
    }

    private static func findNode(id: String, in root: Node?) -> Node? {
        guard let root else { return nil }
        if root.id == id { return root }
        for c in root.allChildNodes {
            if let hit = findNode(id: id, in: c) { return hit }
        }
        return nil
    }

    /// 顶栏「打开讲课画板」入口：加载整间房的 `show` 卡与无卡文字段，在播时跟播当前、空闲时停在最新一页可左划回看。
    static func makeRoomModel(slot: CCRoomSlot) -> CCLectureStageModel {
        CCLectureStageModel(slot: slot, deck: "", tappedLineID: nil, staticFallback: nil, roomTimeline: true)
    }

    /// 依据当前点击的 `show` 卡构造画板模型；若为无 `stage` 元数据的老卡，则优雅降级为单卡静图/表格查看。
    static func makeModel(
        slot: CCRoomSlot,
        surfaceID: String?,
        lineID: String? = nil,
        fallbackNode: Node? = nil,
        fallbackFileID: String? = nil,
        fallbackKind: String = "image",
        fallbackTitle: String? = nil
    ) -> CCLectureStageModel? {
        let resolvedLine = lineID
            ?? surfaceID.flatMap { slot.uiStore.lineID(for: $0) }
            ?? surfaceID.map { "cck-\($0)" }
        let item = resolvedLine.flatMap { slot.feed.store.item($0) }
        let meta = CCStageMeta.parse(item?.uiStage)
        let deck = (meta?.deck.isEmpty == false ? meta?.deck : nil) ?? item?.turnLog ?? ""
        if let meta, !deck.isEmpty {
            let fb = CCLectureSlide(
                id: item?.id ?? resolvedLine ?? "single", surfaceID: surfaceID ?? item?.effectiveUISid ?? "",
                idx: meta.idx, total: meta.total, fid: meta.fid, kind: meta.kind,
                title: meta.title, section: meta.section, caption: meta.caption,
                src: meta.src, table: meta.table, tableCut: meta.tableCut,
                oseq: item?.oseq ?? item?.key ?? 0, fallbackText: item?.text ?? ""
            )
            return CCLectureStageModel(slot: slot, deck: deck, tappedLineID: item?.id ?? resolvedLine, staticFallback: fb)
        }
        // 老服务端单卡降级（未传 fallbackNode 时从 Surface 里补取 z_col，与点「放大看」一致）
        let resolvedNode = fallbackNode ?? surfaceID.flatMap { findNode(id: "z_col", in: slot.uiStore.surface(for: $0)?.rootNode) }
        let children = resolvedNode?.children(for: "children") ?? []
        let title = (children.first { $0.id == "z_title" }?.string(for: "text") ?? fallbackTitle ?? "")
            .replacingOccurrences(of: "**", with: "")
        let caption = children.first { $0.id == "z_cap" }?.string(for: "text")
        var kind = fallbackKind
        var src = fallbackFileID.map { "\(CCA2UICatalogs.fileScheme)\($0)" }
        if let v = children.first(where: { $0.type == "Video" }), let u = v.string(for: "url") {
            kind = "video"; src = u
        } else if let im = children.first(where: { $0.type == "Image" }), let u = im.string(for: "url") {
            kind = "image"; src = u
        } else if resolvedNode != nil && src == nil {
            kind = "table"
        }
        guard src != nil || kind == "table" || meta != nil else { return nil }
        let single = CCLectureSlide(
            id: resolvedLine ?? UUID().uuidString, surfaceID: surfaceID ?? "",
            idx: 1, total: 1, fid: meta?.fid ?? "", kind: meta?.kind ?? kind,
            title: meta?.title.isEmpty == false ? meta!.title : title,
            section: meta?.section, caption: meta?.caption ?? caption,
            src: meta?.src ?? src, table: meta?.table, tableCut: meta?.tableCut ?? false,
            oseq: item?.oseq ?? 0, fallbackText: item?.text ?? ""
        )
        return CCLectureStageModel(slot: slot, deck: deck, tappedLineID: single.id, staticFallback: single)
    }
}

private extension View {
    @ViewBuilder
    func ccNoScrollEdgeEffect() -> some View {
        #if os(iOS)
        self.scrollEdgeEffectHidden(true, for: .all)
        #else
        self
        #endif
    }
}

/// 分屏布局右侧（Mac/横屏）或底部（竖屏 iPhone）的真实聊天控件：直接复用 `CCChatPage` ＋ `CCQuickReplyBar` ＋ `ChatInputView`，
/// 保留文字输入、按住说话、附件、快捷回复按钮与内联 `ask_form` 卡片；注入 `ccStageHighlight` 高亮正在念的那一段，
/// 并注入 `ccStageSelectSlide` 将 `show` 卡收窄为紧凑标题/缩略图条（主聊天页保持原样）。
private struct CCStageChatPane: View {
    let model: CCLectureStageModel
    let trailingInset: CGFloat
    @Environment(CCRooms.self) private var rooms: CCRooms?
    @FocusState private var keyboardFocus: Bool

    var body: some View {
        let slot = model.slot
        let presence = rooms?.presence(for: slot) ?? CCPresenceDot.derive(
            wantConnected: slot.presencePhase != .disconnected,
            phase: slot.presencePhase,
            botPresent: slot.botPresent,
            quality: slot.presenceQuality
        )
        CCChatPage(slot: slot, composerKey: "stage:\(presence.rawValue)",
                   followPlayingLineID: model.followPlayingLineID,
                   embeddedInStage: true) {
            VStack(spacing: 0) {
                CCQuickReplyBar(slot: slot, presence: presence, compact: true)
                    .padding(.horizontal, 4 * .grid)
                ChatInputView(keyboardFocus: $keyboardFocus)
            }
        }
        .environment(slot)
        .environmentObject(slot.session)
        .environment(\.ccStageHighlight, model.highlight)
        .environment(\.ccStageSelectSlide, CCStageSlideSelector(owner: ObjectIdentifier(model)) { [weak model] lineID, surfaceID in
            model?.selectSlide(lineID: lineID, surfaceID: surfaceID)
        })
        #if os(macOS)
        .environment(\.ccWide, true)
        .background(CCMacLook.chat)
        #else
        .environment(\.ccWide, false)
        .background(CCChatLook.background)
        #endif
        .padding(.trailing, trailingInset)
        .clipped()
    }
}

/// 画板分屏聊天流里的紧凑 `show` 卡行：去掉重复大图、「放大看」按钮与独立小播放器，
/// 只留一张小缩略图（或类型图标）与单行标题，点击在画板侧切到对应页。
struct CCStageCompactShowRow: View {
    let item: CCChatItem
    let surfaceID: String
    let slot: CCRoomSlot
    let chatWidth: CGFloat
    let onSelect: () -> Void

    @Environment(\.ccWide) private var wide

    private var resolved: (kind: String, title: String, fileID: String?) {
        var meta = CCStageMeta.parse(item.uiStage)
        if meta == nil, let payload = item.uiPayload,
           let sj = CCLectureStageRules.stageJSONFromLive(msgsJSON: payload, deck: item.turnLog ?? "",
                                                          fid: "", idx: nil, total: nil, allowEmptyAttrs: true) {
            meta = CCStageMeta.parse(sj)
        }
        let kind = meta?.kind ?? "image"
        let rawTitle = meta?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawSection = meta?.section?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = kind == "video" ? "动画" : (kind == "table" ? "表格" : "插图")
        let title = (!rawTitle.isEmpty ? rawTitle : (!rawSection.isEmpty ? rawSection : fallback))
            .replacingOccurrences(of: "**", with: "")
        return (kind, title, meta?.fileID)
    }

    var body: some View {
        let info = resolved
        let maxW = CCChatRowView.bubbleOuterMax(chatWidth: chatWidth, wide: wide)
        HStack(spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    CCStageMiniThumb(room: slot.name, kind: info.kind, fileID: info.fileID)
                    Text(verbatim: info.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: maxW.isFinite && maxW > 0 ? maxW : nil, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.leading, CCChatRowView.avatarSide + CCChatRowView.avatarGap)
            Spacer(minLength: CCChatRowView.trailingGap)
        }
        .accessibilityLabel(Text(verbatim: "画板卡片：\(info.title)"))
        .accessibilityIdentifier("cc.row.stageCompact.\(surfaceID)")
    }
}

private struct CCStageMiniThumb: View {
    let room: String
    let kind: String
    let fileID: String?
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                let icon = kind == "video" ? "film" : (kind == "table" ? "tablecells" : "photo")
                ZStack {
                    Color.primary.opacity(0.06)
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 34, height: 24)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .task(id: "\(room)#\(fileID ?? "")") {
            guard kind != "video", kind != "table", let id = fileID, !id.isEmpty else {
                image = nil
                return
            }
            let url = CCFileStore.shared.thumbURL(room: room, id: id)
                ?? CCFileStore.shared.fullURL(room: room, id: id)
            guard let url else { return }
            if let cached = CCFileImageCache.get(url, 96) {
                image = cached
                return
            }
            image = await CCFileImageCache.decode(url, 96)
        }
    }
}

#if os(iOS) || os(macOS)
/// `ui_trimmed: true` 且本地没有完整 `Surface` 的降级 `show` 卡行：提供直接打开画板入口。
struct CCTrimmedStageButton: View {
    let slot: CCRoomSlot
    let lineID: String
    let surfaceID: String
    @Environment(\.self) private var environment

    var body: some View {
        Button {
            #if os(macOS)
            CCProjector.shared.openStage(slot: slot, lineID: lineID, surfaceID: surfaceID, environment: environment)
            #else
            CCPhoneProjector.openStage(slot: slot, surfaceID: surfaceID, lineID: lineID, environment: environment)
            #endif
        } label: {
            Label { Text(verbatim: "打开讲课画板") } icon: { Image(systemName: "play.rectangle") }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}
#endif
