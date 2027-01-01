import Foundation
import Observation

/// 驱动聊天流内「正在念的那一条」的按进度估算高亮；单独作为 `@Observable` 对象，
/// 使非当前行的聊天消息只在 `fid`/`active` 切换时失效，不随 250ms `pos` 重绘。
@MainActor
@Observable
final class CCStageHighlight {
    var fid: String = ""
    var pos: Double = 0
    var dur: Double?
    var active: Bool = false

    func matches(_ candidateFid: String) -> Bool {
        active && !fid.isEmpty && fid == candidateFid
    }

    func update(fid: String, pos: Double, dur: Double?, active: Bool) {
        if self.fid != fid { self.fid = fid }
        if self.active != active { self.active = active }
        if self.dur != dur { self.dur = dur }
        if abs(self.pos - pos) >= 0.05 || pos == 0 { self.pos = pos }
    }

    func clear() {
        update(fid: "", pos: 0, dur: nil, active: false)
    }
}

/// 动态讲课画板状态模型：直接投影 `CCPlaySyncDriver` 的 `STATE.fid`，实现多端零漂移锁步跟播。
@MainActor
@Observable
final class CCLectureStageModel {
    let slot: CCRoomSlot
    let roomTimeline: Bool
    private(set) var deck: String
    /// 老服务端无 `stage` 元数据时的单卡降级（`total == 1`）。
    private var staticFallback: CCLectureSlide?

    private(set) var slides: [CCLectureSlide] = []
    private(set) var mode: CCLectureStageRules.Mode = .historyIdle
    private(set) var display: CCLectureStageRules.Display = .slide(0)
    private(set) var playingIndex: Int?
    private(set) var totalCount: Int = 1
    private(set) var playStatus: CCLectureStageRules.PlayStatus = .idle
    private(set) var playPos: Double = 0
    private(set) var playDur: Double?
    private(set) var playingFid: String = ""
    private(set) var pendingTargetFid: String?
    /// 画板布局：默认 `.media` 仅图，`.split` 分屏图加文字，持久化到 `CCStore.stageLayout`。
    private(set) var layout: CCStageLayout
    /// 当前页（文字页或当前幻灯片）对应的回复 `fid` 与正文（来自 `ccr-<fid>` 影子行）。
    private(set) var transcriptFid: String = ""
    private(set) var transcriptText: String = ""
    @ObservationIgnored let highlight = CCStageHighlight()

    @ObservationIgnored private var pendingSince: Double?
    @ObservationIgnored private var alreadyPulledFid: String?
    @ObservationIgnored private var fetchedTextFids: Set<String> = []
    @ObservationIgnored private var holdsSplitDraft = false
    private static var splitDraftCount: [String: Int] = [:]
    private static var savedMainDraft: [String: CCDraftBridge] = [:]

    private func acquireSplitDraft() {
        guard !holdsSplitDraft else { return }
        holdsSplitDraft = true
        let n = Self.splitDraftCount[slot.name, default: 0]
        if n == 0, let d = slot.draft { Self.savedMainDraft[slot.name] = d }
        Self.splitDraftCount[slot.name] = n + 1
    }

    private func releaseSplitDraft() {
        guard holdsSplitDraft else { return }
        holdsSplitDraft = false
        let n = max(0, Self.splitDraftCount[slot.name, default: 0] - 1)
        Self.splitDraftCount[slot.name] = n
        if n == 0 {
            if let prev = Self.savedMainDraft.removeValue(forKey: slot.name) {
                slot.draft = prev
            }
        }
    }
    @ObservationIgnored private var pendingTask: Task<Void, Never>?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var feedToken: UUID?
    @ObservationIgnored private var syncToken: UUID?
    @ObservationIgnored private var didOpen = false
    #if os(macOS)
    @ObservationIgnored var onPointerMove: ((Double, Double) -> Void)?
    @ObservationIgnored var onPointerExit: (() -> Void)?
    #endif

    init(slot: CCRoomSlot, deck: String, tappedLineID: String?, staticFallback: CCLectureSlide? = nil,
         roomTimeline: Bool = false) {
        self.slot = slot
        self.roomTimeline = roomTimeline
        self.deck = deck
        self.staticFallback = staticFallback
        self.layout = CCStore.stageLayout
        if self.layout == .split { acquireSplitDraft() }
        reloadSlides()
        let snap = readPlayback()
        applyPlaybackFields(snap)
        let (belongs, beforeFirst) = roomTimeline ? (true, false) : fidDeckRelation(snap.fid)
        let open = CCLectureStageRules.initialOpen(
            tappedLineID: tappedLineID,
            slides: slides,
            playback: snap,
            fidBelongsToDeck: belongs,
            fidBeforeFirstSlide: beforeFirst,
            totalHint: staticFallback?.total ?? 1,
            preferLatest: roomTimeline
        )
        mode = open.mode
        display = open.display
        playingIndex = open.playingIndex
        didOpen = true
        refreshTranscript()
        updateProgressTicker()
    }

    func start() {
        slot.playback.acquirePolling("lecture-stage")
        if !CCPlaySyncDriver.shared.synced(slot.name) {
            let s = slot
            Task { @MainActor in _ = await CCPlaySyncDriver.shared.pull(s) }
        }
        if feedToken == nil {
            feedToken = slot.feed.listen { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reloadSlides()
                    self?.reproject()
                }
            }
        }
        if syncToken == nil {
            let roomName = slot.name
            syncToken = CCPlaySyncDriver.shared.addStateListener { [weak self] changed in
                guard changed == roomName else { return }
                self?.reproject()
            }
        }
        reloadSlides()
        reproject()
    }

    func stop() {
        slot.playback.releasePolling("lecture-stage")
        if let t = feedToken { slot.feed.unlisten(t); feedToken = nil }
        if let t = syncToken { CCPlaySyncDriver.shared.removeStateListener(t); syncToken = nil }
        pendingTask?.cancel()
        pendingTask = nil
        progressTask?.cancel()
        progressTask = nil
        highlight.clear()
        releaseSplitDraft()
    }

    var visibleIndex: Int? {
        if case let .slide(i) = display, slides.indices.contains(i) { return i }
        return nil
    }

    var visibleSlide: CCLectureSlide? {
        visibleIndex.map { slides[$0] }
    }

    var isTextPage: Bool {
        if case .text = display { return true }
        return false
    }

    var isPreamble: Bool {
        display.isPreamble
    }

    var activeTextFid: String? {
        display.textFid
    }

    var isLive: Bool {
        roomActive && playDur == nil
    }

    /// 房间内此刻是否有任何一段正在播或暂停（用于浏览旧轮时显示「回到当前」）。
    var roomActive: Bool {
        playStatus != .idle && !playingFid.isEmpty
    }

    var deckActive: Bool {
        guard roomActive else { return false }
        if roomTimeline { return true }
        if playingIndex != nil { return true }
        if let tf = activeTextFid, tf == playingFid { return true }
        return fidDeckRelation(playingFid).belongs
    }

    var hasAnyAudioBinding: Bool {
        slides.contains { !$0.fid.isEmpty } || !playingFid.isEmpty || !(activeTextFid ?? "").isEmpty
    }

    /// 分屏聊天流自动滚向的当前行 id（仅在 `following` 且房间在播/暂停时跟随）。
    var followPlayingLineID: String? {
        guard mode == .following, roomActive else { return nil }
        return "ccr-\(playingFid)"
    }

    // MARK: - 用户操作

    func toggleLayout() {
        let next = layout.toggled
        if next == .split { acquireSplitDraft() } else { releaseSplitDraft() }
        layout = next
        CCStore.stageLayout = layout
        refreshTranscript()
    }

    func userPaged(to index: Int) {
        let snap = readPlayback()
        let (nextMode, nextDisplay) = CCLectureStageRules.manualPage(
            to: index, slides: slides, playback: snap, deckActive: roomActive, playingIndex: playingIndex
        )
        if mode != nextMode { mode = nextMode }
        if display != nextDisplay { display = nextDisplay }
        refreshTranscript()
    }

    /// 在分屏聊天栏里点了某张紧凑 `show` 卡条：跳到该页（若在播则本机进 `Browsing`，不打断音频）。
    func selectSlide(lineID: String, surfaceID: String) {
        if let idx = slides.firstIndex(where: { $0.id == lineID || (!surfaceID.isEmpty && $0.surfaceID == surfaceID) }) {
            userPaged(to: idx)
            return
        }
        guard !roomTimeline, let it = slot.feed.store.item(lineID) else { return }
        let meta = CCStageMeta.parse(it.uiStage)
        let targetDeck = (meta?.deck.isEmpty == false ? meta?.deck : it.turnLog) ?? ""
        guard !targetDeck.isEmpty, targetDeck != deck else { return }
        deck = targetDeck
        staticFallback = nil
        reloadSlides()
        if let idx = slides.firstIndex(where: { $0.id == lineID || (!surfaceID.isEmpty && $0.surfaceID == surfaceID) }) {
            userPaged(to: idx)
        }
    }

    func backToCurrent() {
        if let k = playingIndex, slides.indices.contains(k) {
            mode = .following
            display = .slide(k)
            refreshTranscript()
            return
        }
        if roomActive {
            mode = .following
            pendingTargetFid = playingFid
            pendingSince = Date().timeIntervalSince1970 - CCLectureStageRules.newTurnCardGrace
            reproject()
        }
    }

    func listenThisSection() {
        guard let i = visibleIndex, let rq = CCLectureStageRules.replayQueue(from: i, slides: slides) else { return }
        mode = .following
        Task {
            await CCLocalReplyPlayer.shared.perform(.replay, slot: slot, fid: rq.fid, replayQueue: rq.queue)
        }
    }

    func primaryPlayPause() {
        let act = CCStageHUDRules.primaryAction(
            mode: mode, st: playStatus, visibleIndex: visibleIndex,
            activeTextFid: activeTextFid, slides: slides, playingFid: playingFid
        )
        dispatch(act)
    }

    func prev() {
        dispatch(CCStageHUDRules.prevAction(visibleIndex: visibleIndex, slides: slides))
    }

    func next() {
        dispatch(CCStageHUDRules.nextAction(
            deckActive: deckActive, visibleIndex: visibleIndex, slides: slides, playingFid: playingFid
        ))
    }

    func seek(delta: Double) {
        guard playStatus != .idle else { return }
        let fid = playingFid.isEmpty ? nil : playingFid
        Task { await CCLocalReplyPlayer.shared.perform(.seek(delta), slot: slot, fid: fid) }
    }

    func seek(to targetSeconds: Double) {
        guard playStatus != .idle, let dur = playDur, dur > 0 else { return }
        let clamped = min(max(0, targetSeconds), max(0, dur - 0.1))
        let delta = clamped - readPlayback().pos
        guard abs(delta) >= 0.25 else { return }
        playPos = clamped
        seek(delta: delta)
    }

    private func dispatch(_ action: CCStageHUDRules.ControlAction) {
        switch action {
        case let .pause(f):
            Task { await CCLocalReplyPlayer.shared.perform(.pause, slot: slot, fid: f) }
        case let .resume(f):
            Task { await CCLocalReplyPlayer.shared.perform(.resume, slot: slot, fid: f) }
        case let .replay(fid, queue):
            mode = .following
            Task { await CCLocalReplyPlayer.shared.perform(.replay, slot: slot, fid: fid, replayQueue: queue) }
        case let .skipSection(f):
            mode = .following
            Task { await CCLocalReplyPlayer.shared.perform(.skip, slot: slot, fid: f, skipScope: "section") }
        case .none:
            break
        }
    }

    // MARK: - 投影与兜底

    private func reloadSlides() {
        let store = slot.feed.store
        let prevVisibleID = didOpen ? visibleSlide?.id : nil
        var collected: [CCLectureSlide] = []
        if roomTimeline {
            var entries: [CCLectureStageRules.TimelineEntry] = []
            entries.reserveCapacity(store.ids.count)
            for id in store.ids {
                guard let it = store.item(id), it.side == .bot else { continue }
                let isShow = it.uiTemplate == "show"
                guard isShow || it.id.hasPrefix("ccr-") else { continue }
                var meta = isShow ? CCStageMeta.parse(it.uiStage) : nil
                var fbKind = "image"
                var fbTitle = ""
                var fbSrc: String? = nil
                if isShow, meta == nil, let payload = it.uiPayload,
                   let sj = CCLectureStageRules.stageJSONFromLive(msgsJSON: payload, deck: it.turnLog ?? "",
                                                                  fid: "", idx: nil, total: nil, allowEmptyAttrs: true),
                   let parsed = CCStageMeta.parse(sj) {
                    fbKind = parsed.kind
                    fbTitle = parsed.title
                    fbSrc = parsed.src
                    meta = nil
                }
                entries.append(CCLectureStageRules.TimelineEntry(
                    id: it.id, surfaceID: it.effectiveUISid ?? "",
                    oseq: it.oseq ?? it.key ?? 0, isShowCard: isShow, stage: meta,
                    turnLog: it.turnLog ?? "", text: it.text,
                    fallbackKind: fbKind, fallbackTitle: fbTitle, fallbackSrc: fbSrc
                ))
            }
            collected = CCLectureStageRules.buildRoomTimeline(entries: entries)
        } else if !deck.isEmpty {
            for id in store.ids {
                guard let it = store.item(id), it.uiTemplate == "show" else { continue }
                let meta = CCStageMeta.parse(it.uiStage)
                let itemDeck = (meta?.deck.isEmpty == false ? meta?.deck : nil) ?? it.turnLog ?? ""
                guard itemDeck == deck else { continue }
                if let meta {
                    collected.append(CCLectureSlide(
                        id: it.id, surfaceID: it.effectiveUISid ?? "",
                        idx: meta.idx, total: meta.total, fid: meta.fid, kind: meta.kind,
                        title: meta.title, section: meta.section, caption: meta.caption,
                        src: meta.src, table: meta.table, tableCut: meta.tableCut,
                        oseq: it.oseq ?? it.key ?? 0, fallbackText: it.text
                    ))
                }
            }
            collected.sort { a, b in
                if a.idx != b.idx { return a.idx < b.idx }
                if a.oseq != b.oseq { return a.oseq < b.oseq }
                return a.id < b.id
            }
        }
        if collected.isEmpty, let fb = staticFallback { collected = [fb] }
        if collected != slides {
            slides = collected
            if let prevVisibleID, case .slide = display,
               let newIdx = collected.firstIndex(where: { $0.id == prevVisibleID }) {
                display = .slide(newIdx)
            }
        }
        let hint = staticFallback?.total ?? 1
        let t = CCLectureStageRules.effectiveTotal(slides: collected, hint: hint)
        if t != totalCount { totalCount = t }
    }

    private func reproject() {
        let snap = readPlayback()
        applyPlaybackFields(snap)
        guard didOpen else { return }

        // 非手动浏览时，如果房间新起的一段已经命中另一轮的 `show` 卡，立刻切到该轮继续跟播。
        if !roomTimeline, mode != .browsing, snap.st != .idle, !snap.fid.isEmpty,
           CCLectureStageRules.playingIndex(for: snap.fid, in: slides) == nil,
           let otherDeck = deckOwningSlide(fid: snap.fid), otherDeck != deck {
            deck = otherDeck
            staticFallback = nil
            reloadSlides()
        }

        let (belongs, beforeFirst) = roomTimeline ? (false, false) : fidDeckRelation(snap.fid)
        let textCheckFid = (snap.st == .idle ? (display.textFid ?? snap.fid) : snap.fid)
        let hasText = !rawText(forFid: textCheckFid).isEmpty
        let now = Date().timeIntervalSince1970
        let out = CCLectureStageRules.project(
            slides: slides, playback: snap, currentMode: mode, currentDisplay: display,
            pendingTargetFid: pendingTargetFid, pendingSince: pendingSince,
            alreadyPulledFid: alreadyPulledFid, fidBelongsToDeck: belongs,
            fidBeforeFirstSlide: beforeFirst, hasTextForFid: hasText,
            followOtherDeck: true, totalHint: totalCount, now: now
        )
        if !roomTimeline, case let .text(tf, _, _) = out.display, !tf.isEmpty, !belongs {
            let newDeck = logForFid(tf) ?? ""
            if !newDeck.isEmpty, newDeck != deck {
                deck = newDeck
                staticFallback = nil
                reloadSlides()
            } else if newDeck.isEmpty, !slides.isEmpty, !deck.isEmpty {
                deck = ""
                staticFallback = nil
                reloadSlides()
            }
        }
        if mode != out.mode { mode = out.mode }
        if display != out.display { display = out.display }
        if playingIndex != out.playingIndex { playingIndex = out.playingIndex }
        pendingTargetFid = out.pendingTargetFid
        pendingSince = out.pendingSince
        if out.shouldPullHistory, let pf = out.pendingTargetFid ?? (snap.fid.isEmpty ? nil : snap.fid) {
            alreadyPulledFid = pf
            slot.feed.sync(reason: "画板等待卡片 \(pf) 兜底")
        }
        schedulePendingCheck(delay: out.nextCheckDelay)
        refreshTranscript()
        updateProgressTicker()
    }

    private func schedulePendingCheck(delay: TimeInterval?) {
        guard let delay else {
            pendingTask?.cancel()
            pendingTask = nil
            return
        }
        pendingTask?.cancel()
        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0.05, delay)))
            guard !Task.isCancelled else { return }
            self?.reproject()
        }
    }

    private func refreshTranscript() {
        let fid: String = {
            if let tf = activeTextFid { return tf }
            if let s = visibleSlide, !s.fid.isEmpty { return s.fid }
            return deckActive ? playingFid : ""
        }()
        let text = rawText(forFid: fid)
        if transcriptFid != fid { transcriptFid = fid }
        if transcriptText != text { transcriptText = text }
        if text.isEmpty, !fid.isEmpty, (layout == .split || isTextPage), !fetchedTextFids.contains(fid) {
            fetchedTextFids.insert(fid)
            slot.feed.fetchLine("ccr-\(fid)")
        }
    }

    private func rawText(forFid fid: String) -> String {
        guard !fid.isEmpty else { return "" }
        return (slot.feed.store.item("ccr-\(fid)")?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func logForFid(_ fid: String) -> String? {
        guard !fid.isEmpty else { return nil }
        if let g = slot.feed.store.item("ccr-\(fid)")?.turnLog, !g.isEmpty { return g }
        if let g = slot.botStatus.replyBook.logs[fid], !g.isEmpty { return g }
        return nil
    }

    private func deckOwningSlide(fid: String) -> String? {
        let store = slot.feed.store
        for id in store.ids.reversed() {
            guard let it = store.item(id), it.uiTemplate == "show",
                  let meta = CCStageMeta.parse(it.uiStage), meta.fid == fid else { continue }
            let d = meta.deck.isEmpty ? (it.turnLog ?? "") : meta.deck
            if !d.isEmpty { return d }
        }
        return nil
    }

    private func updateProgressTicker() {
        if playStatus == .playing && deckActive {
            guard progressTask == nil else { return }
            progressTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, !Task.isCancelled else { return }
                    let snap = self.readPlayback()
                    self.applyPlaybackFields(snap)
                    if snap.st != .playing { self.progressTask = nil; return }
                }
            }
        } else {
            progressTask?.cancel()
            progressTask = nil
        }
    }

    private func readPlayback() -> CCLectureStageRules.PlaybackSnapshot {
        if let s = CCPlaySyncDriver.shared.effective(slot.name) {
            let st: CCLectureStageRules.PlayStatus = switch s.st {
            case .playing: .playing
            case .paused: .paused
            case .idle: .idle
            }
            let pos = CCPlaySync.position(s, serverNow: CCPlaySyncDriver.shared.serverNow(slot.name))
            return .init(fid: s.fid, st: st, pos: pos, dur: s.dur, queued: s.queued)
        }
        let p = slot.playback
        let st: CCLectureStageRules.PlayStatus = p.isActive ? (p.isPaused ? .paused : .playing) : .idle
        return .init(fid: p.fid, st: st, pos: p.played, dur: p.total, queued: p.queued)
    }

    private func applyPlaybackFields(_ s: CCLectureStageRules.PlaybackSnapshot) {
        if playStatus != s.st { playStatus = s.st }
        if playingFid != s.fid { playingFid = s.fid }
        if playDur != s.dur { playDur = s.dur }
        if abs(playPos - s.pos) >= 0.05 || s.pos == 0 { playPos = s.pos }
        let active = s.st != .idle && !s.fid.isEmpty
        highlight.update(fid: active ? s.fid : "", pos: s.pos, dur: s.dur, active: active)
    }

    private func fidDeckRelation(_ fid: String) -> (belongs: Bool, beforeFirst: Bool) {
        guard !deck.isEmpty, !fid.isEmpty else { return (false, false) }
        let line = slot.feed.store.item("ccr-\(fid)")
        let log = line?.turnLog ?? slot.botStatus.replyBook.logs[fid]
        let belongs = (log == deck)
        guard belongs else { return (false, false) }
        if let first = slides.first, let lo = line?.oseq ?? line?.key, first.oseq > 0, lo < first.oseq {
            return (true, true)
        }
        return (true, false)
    }
}
