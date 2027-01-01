import Foundation
import Observation

/// 动态讲课画板状态模型：直接投影 `CCPlaySyncDriver` 的 `STATE.fid`，实现多端零漂移锁步跟播。
@MainActor
@Observable
final class CCLectureStageModel {
    let slot: CCRoomSlot
    let deck: String
    /// 老服务端无 `stage` 元数据时的单卡降级（`total == 1`）。
    private let staticFallback: CCLectureSlide?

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

    @ObservationIgnored private var pendingSince: Double?
    @ObservationIgnored private var alreadyPulledFid: String?
    @ObservationIgnored private var pendingTask: Task<Void, Never>?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var feedToken: UUID?
    @ObservationIgnored private var syncToken: UUID?
    @ObservationIgnored private var didOpen = false
    #if os(macOS)
    @ObservationIgnored var onPointerMove: ((Double, Double) -> Void)?
    @ObservationIgnored var onPointerExit: (() -> Void)?
    #endif

    init(slot: CCRoomSlot, deck: String, tappedLineID: String?, staticFallback: CCLectureSlide? = nil) {
        self.slot = slot
        self.deck = deck
        self.staticFallback = staticFallback
        reloadSlides()
        let snap = readPlayback()
        applyPlaybackFields(snap)
        let (belongs, beforeFirst) = fidDeckRelation(snap.fid)
        let open = CCLectureStageRules.initialOpen(
            tappedLineID: tappedLineID,
            slides: slides,
            playback: snap,
            fidBelongsToDeck: belongs,
            fidBeforeFirstSlide: beforeFirst,
            totalHint: staticFallback?.total ?? 1
        )
        mode = open.mode
        display = open.display
        playingIndex = open.playingIndex
        didOpen = true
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
    }

    var visibleIndex: Int? {
        if case let .slide(i) = display, slides.indices.contains(i) { return i }
        return nil
    }

    var visibleSlide: CCLectureSlide? {
        visibleIndex.map { slides[$0] }
    }

    var isPreamble: Bool {
        if case .preamble = display { return true }
        return false
    }

    var deckActive: Bool {
        guard playStatus != .idle, !playingFid.isEmpty else { return false }
        if playingIndex != nil { return true }
        return fidDeckRelation(playingFid).belongs
    }

    var hasAnyAudioBinding: Bool {
        slides.contains { !$0.fid.isEmpty } || !playingFid.isEmpty
    }

    // MARK: - 用户操作

    func userPaged(to index: Int) {
        let snap = readPlayback()
        let (nextMode, nextDisplay) = CCLectureStageRules.manualPage(
            to: index, slides: slides, playback: snap, deckActive: deckActive, playingIndex: playingIndex
        )
        if mode != nextMode { mode = nextMode }
        if display != nextDisplay { display = nextDisplay }
    }

    func backToCurrent() {
        guard let k = playingIndex, slides.indices.contains(k) else {
            if deckActive {
                mode = .following
                reproject()
            }
            return
        }
        mode = .following
        display = .slide(k)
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
            mode: mode, st: playStatus, visibleIndex: visibleIndex, slides: slides, playingFid: playingFid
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
        var collected: [CCLectureSlide] = []
        if !deck.isEmpty {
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
        if collected != slides { slides = collected }
        let hint = staticFallback?.total ?? 1
        let t = CCLectureStageRules.effectiveTotal(slides: collected, hint: hint)
        if t != totalCount { totalCount = t }
    }

    private func reproject() {
        let snap = readPlayback()
        applyPlaybackFields(snap)
        guard didOpen else { return }
        let (belongs, beforeFirst) = fidDeckRelation(snap.fid)
        let now = Date().timeIntervalSince1970
        let out = CCLectureStageRules.project(
            slides: slides, playback: snap, currentMode: mode, currentDisplay: display,
            pendingTargetFid: pendingTargetFid, pendingSince: pendingSince,
            alreadyPulledFid: alreadyPulledFid, fidBelongsToDeck: belongs,
            fidBeforeFirstSlide: beforeFirst, totalHint: totalCount, now: now
        )
        if mode != out.mode { mode = out.mode }
        if display != out.display { display = out.display }
        if playingIndex != out.playingIndex { playingIndex = out.playingIndex }
        pendingTargetFid = out.pendingTargetFid
        pendingSince = out.pendingSince
        if out.shouldPullHistory, let pf = out.pendingTargetFid {
            alreadyPulledFid = pf
            slot.feed.sync(reason: "画板等待卡片 \(pf) 兜底")
        }
        schedulePendingCheck()
        updateProgressTicker()
    }

    private func schedulePendingCheck() {
        guard let pf = pendingTargetFid, let since = pendingSince, alreadyPulledFid != pf else {
            pendingTask?.cancel()
            pendingTask = nil
            return
        }
        let remain = max(0.05, CCLectureStageRules.pendingFallbackDelay - (Date().timeIntervalSince1970 - since))
        pendingTask?.cancel()
        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(remain))
            guard !Task.isCancelled else { return }
            self?.reproject()
        }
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
