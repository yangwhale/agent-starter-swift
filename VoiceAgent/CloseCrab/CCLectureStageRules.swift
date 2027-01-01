import Foundation

/// 多媒体讲课模式「动态画板」的纯逻辑与数据契约（只依赖 Foundation，离线可测）。
/// 对应 CloseCrab `35494ff` 与 `docs/livekit-cross-end-contract.md`。
nonisolated struct CCStageTable: Equatable, Sendable, Codable {
    var columns: [String]
    var rows: [[String]]
    var nRows: Int
    var nCols: Int
    var note: String?

    static func parse(_ raw: Any?) -> CCStageTable? {
        guard let o = raw as? [String: Any] else { return nil }
        let cols = (o["columns"] as? [Any] ?? []).map { "\($0)" }
        let rows = (o["rows"] as? [Any] ?? []).compactMap { row -> [String]? in
            guard let arr = row as? [Any] else { return nil }
            return arr.map { "\($0)" }
        }
        guard !cols.isEmpty || !rows.isEmpty else { return nil }
        let nr = (o["n_rows"] as? NSNumber)?.intValue ?? rows.count
        let nc = (o["n_cols"] as? NSNumber)?.intValue ?? cols.count
        let note = (o["note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return CCStageTable(columns: cols, rows: rows, nRows: nr, nCols: nc, note: note)
    }
}

nonisolated struct CCStageMeta: Equatable, Sendable {
    var deck: String
    var fid: String
    var idx: Int
    var total: Int
    var kind: String
    var title: String
    var section: String?
    var caption: String?
    var src: String?
    var table: CCStageTable?
    var tableCut: Bool

    var fileID: String? {
        guard let src, src.hasPrefix("cc-file://") else { return nil }
        let id = String(src.dropFirst("cc-file://".count))
        return id.isEmpty ? nil : id
    }

    static func parse(_ json: String?) -> CCStageMeta? {
        guard let json, !json.isEmpty, let d = json.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        return parse(object: o)
    }

    static func parse(object o: [String: Any]) -> CCStageMeta? {
        let deck = (o["deck"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fid = (o["fid"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let idx = max(1, (o["idx"] as? NSNumber)?.intValue ?? 1)
        let total = max(1, (o["total"] as? NSNumber)?.intValue ?? idx)
        let kind = (o["kind"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "image"
        let title = (o["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !deck.isEmpty || !fid.isEmpty || !title.isEmpty || o["idx"] != nil else { return nil }
        let section = (o["section"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let caption = (o["caption"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let src = (o["src"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let table = CCStageTable.parse(o["table"])
        let tableCut = (o["table_cut"] as? Bool) == true
        return CCStageMeta(deck: deck, fid: fid, idx: idx, total: total, kind: kind, title: title,
                           section: section, caption: caption, src: src, table: table, tableCut: tableCut)
    }

    /// 合并同一张卡的 stage：新包标 `table_cut == true` 或暂缺 `table` 时保留已有完整 `table`。
    static func merged(existing: CCStageMeta?, incoming: CCStageMeta) -> CCStageMeta {
        guard let old = existing else { return incoming }
        let sameDeck = incoming.deck.isEmpty || old.deck.isEmpty || incoming.deck == old.deck
        let sameFid = incoming.fid.isEmpty || old.fid.isEmpty || incoming.fid == old.fid
        guard sameDeck && sameFid else { return incoming }
        var out = incoming
        if (incoming.tableCut || incoming.table == nil), let t = old.table {
            out.table = t
            out.tableCut = false
        }
        if out.deck.isEmpty { out.deck = old.deck }
        if out.fid.isEmpty { out.fid = old.fid }
        if out.title.isEmpty { out.title = old.title }
        if out.section == nil { out.section = old.section }
        if out.caption == nil { out.caption = old.caption }
        if out.src == nil { out.src = old.src }
        return out
    }
}

nonisolated struct CCLectureSlide: Identifiable, Equatable, Sendable {
    var id: String
    var surfaceID: String
    var idx: Int
    var total: Int
    var fid: String
    var kind: String
    var title: String
    var section: String?
    var caption: String?
    var src: String?
    var table: CCStageTable?
    var tableCut: Bool
    var oseq: Int
    var fallbackText: String

    var fileID: String? {
        guard let src, src.hasPrefix("cc-file://") else { return nil }
        let rest = String(src.dropFirst("cc-file://".count))
        return rest.isEmpty ? nil : rest
    }
}

nonisolated enum CCLectureStageRules {
    static let pendingFallbackDelay: TimeInterval = 1.5
    static let hudHideDelay: TimeInterval = 3.0
    static let hudFadeDuration: TimeInterval = 0.25
    static let replayQueueMax = 16

    enum PlayStatus: Equatable, Sendable { case playing, paused, idle }

    struct PlaybackSnapshot: Equatable, Sendable {
        var fid: String
        var st: PlayStatus
        var pos: Double
        var dur: Double?
        var queued: Int = 0
    }

    enum Mode: Equatable, Sendable { case following, browsing, historyIdle }

    enum Display: Equatable, Sendable {
        case preamble(total: Int)
        case slide(Int)
    }

    struct OpenResult: Equatable, Sendable {
        var mode: Mode
        var display: Display
        var playingIndex: Int?
    }

    struct ProjectionOutput: Equatable, Sendable {
        var mode: Mode
        var display: Display
        var playingIndex: Int?
        var pendingTargetFid: String?
        var pendingSince: Double?
        var shouldPullHistory: Bool
    }

    static func effectiveTotal(slides: [CCLectureSlide], hint: Int) -> Int {
        max(1, hint, slides.count, slides.map(\.total).max() ?? 0, slides.map(\.idx).max() ?? 0)
    }

    static func playingIndex(for fid: String, in slides: [CCLectureSlide]) -> Int? {
        guard !fid.isEmpty else { return nil }
        return slides.firstIndex { $0.fid == fid }
    }

    static func clamp(_ display: Display, slides: [CCLectureSlide]) -> Display {
        switch display {
        case let .preamble(t):
            return .preamble(total: max(t, slides.count, 1))
        case let .slide(i):
            guard !slides.isEmpty else { return .preamble(total: 1) }
            return .slide(min(max(0, i), slides.count - 1))
        }
    }

    /// 打开画板时的初始态：点当前播放卡（或未指定）进 `.following`；点历史更早卡进 `.browsing`（若本轮在播）或 `.historyIdle`。
    static func initialOpen(
        tappedLineID: String?,
        slides: [CCLectureSlide],
        playback: PlaybackSnapshot,
        fidBelongsToDeck: Bool,
        fidBeforeFirstSlide: Bool,
        totalHint: Int
    ) -> OpenResult {
        let total = effectiveTotal(slides: slides, hint: totalHint)
        let active = playback.st != .idle && !playback.fid.isEmpty
        let playIdx = active ? playingIndex(for: playback.fid, in: slides) : nil
        let tappedIdx = tappedLineID.flatMap { id in slides.firstIndex { $0.id == id } }

        if slides.isEmpty {
            return OpenResult(mode: (active && fidBelongsToDeck) ? .following : .historyIdle,
                              display: .preamble(total: total), playingIndex: nil)
        }
        guard active else {
            let idx = tappedIdx ?? 0
            return OpenResult(mode: .historyIdle, display: .slide(idx), playingIndex: nil)
        }
        if let playIdx {
            if let tappedIdx, tappedIdx != playIdx {
                return OpenResult(mode: .browsing, display: .slide(tappedIdx), playingIndex: playIdx)
            }
            return OpenResult(mode: .following, display: .slide(playIdx), playingIndex: playIdx)
        }
        if fidBelongsToDeck && fidBeforeFirstSlide {
            if let tappedIdx {
                return OpenResult(mode: .browsing, display: .slide(tappedIdx), playingIndex: nil)
            }
            return OpenResult(mode: .following, display: .preamble(total: total), playingIndex: nil)
        }
        return OpenResult(mode: .historyIdle, display: .slide(tappedIdx ?? 0), playingIndex: nil)
    }

    /// 直接把播放状态投影为画板状态；`stop=True`（`.idle`）护栏下新卡批量涌入时不翻页。
    static func project(
        slides: [CCLectureSlide],
        playback: PlaybackSnapshot,
        currentMode: Mode,
        currentDisplay: Display,
        pendingTargetFid: String?,
        pendingSince: Double?,
        alreadyPulledFid: String?,
        fidBelongsToDeck: Bool,
        fidBeforeFirstSlide: Bool,
        totalHint: Int,
        now: Double
    ) -> ProjectionOutput {
        let total = effectiveTotal(slides: slides, hint: totalHint)
        let clamped = clamp(currentDisplay, slides: slides)

        // stop=True / 回合结束护栏：保持当前页不动，静默吸收后续涌入的卡片，不触发补拉。
        guard playback.st != .idle else {
            let display: Display
            if case .preamble = clamped, !slides.isEmpty {
                display = .slide(0)
            } else {
                display = clamped
            }
            return ProjectionOutput(mode: .historyIdle, display: display, playingIndex: nil,
                                    pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false)
        }

        if let playIdx = playingIndex(for: playback.fid, in: slides) {
            if currentMode == .browsing {
                if case let .slide(cur) = clamped, cur != playIdx {
                    return ProjectionOutput(mode: .browsing, display: clamped, playingIndex: playIdx,
                                            pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false)
                }
            }
            return ProjectionOutput(mode: .following, display: .slide(playIdx), playingIndex: playIdx,
                                    pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false)
        }

        if !playback.fid.isEmpty && fidBelongsToDeck {
            if fidBeforeFirstSlide || (slides.isEmpty && currentMode != .browsing) {
                if currentMode == .browsing, case .slide = clamped {
                    return ProjectionOutput(mode: .browsing, display: clamped, playingIndex: nil,
                                            pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false)
                }
                return ProjectionOutput(mode: .following, display: .preamble(total: total), playingIndex: nil,
                                        pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false)
            }
            // 毫秒级竞态缓冲：音频 fid 先于 cc.ui 卡片到达，停在当前页不闪白；超 1.5s 触发一次 cc.history 兜底。
            let since = (pendingTargetFid == playback.fid) ? (pendingSince ?? now) : now
            let shouldPull = (alreadyPulledFid != playback.fid) && (now - since >= pendingFallbackDelay)
            return ProjectionOutput(mode: currentMode == .browsing ? .browsing : .following,
                                    display: clamped, playingIndex: nil,
                                    pendingTargetFid: playback.fid, pendingSince: since,
                                    shouldPullHistory: shouldPull)
        }

        // 另一轮在播或 fid 为空：不抢屏，停在当前页。
        let display: Display = {
            if case .preamble = clamped, !slides.isEmpty { return .slide(0) }
            return clamped
        }()
        return ProjectionOutput(mode: .historyIdle, display: display, playingIndex: nil,
                                pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false)
    }

    static func manualPage(
        to index: Int,
        slides: [CCLectureSlide],
        playback: PlaybackSnapshot,
        deckActive: Bool,
        playingIndex: Int?
    ) -> (Mode, Display) {
        guard !slides.isEmpty else { return (.historyIdle, .preamble(total: 1)) }
        let i = min(max(0, index), slides.count - 1)
        if playback.st == .idle || !deckActive { return (.historyIdle, .slide(i)) }
        return playingIndex == i ? (.following, .slide(i)) : (.browsing, .slide(i))
    }

    static func replayQueue(from index: Int, slides: [CCLectureSlide]) -> (fid: String, queue: [String])? {
        guard slides.indices.contains(index) else { return nil }
        let head = slides[index].fid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty else { return nil }
        var seen: Set<String> = [head]
        var q: [String] = []
        if index + 1 < slides.count {
            for s in slides[(index + 1)...] {
                let f = s.fid.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !f.isEmpty, seen.insert(f).inserted else { continue }
                q.append(f)
                if q.count >= replayQueueMax { break }
            }
        }
        return (head, q)
    }

    /// 从实时 `cc.ui` 文本流正文与 attributes（`cc.log` / `cc.fid` / `cc.stage_idx` / `cc.stage_total`）拼出初始 `stage` JSON。
    static func stageJSONFromLive(msgsJSON: String, deck: String, fid: String, idx: Int?, total: Int?) -> String? {
        let d = deck.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = fid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !d.isEmpty || !f.isEmpty || idx != nil || total != nil else { return nil }
        var kind = "image"
        var title = ""
        var section = ""
        var caption = ""
        var src = ""
        if let data = msgsJSON.data(using: .utf8),
           let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            for msg in arr {
                let container = (msg["createSurface"] as? [String: Any]) ?? (msg["updateComponents"] as? [String: Any])
                guard let comps = container?["components"] as? [[String: Any]] else { continue }
                for c in comps {
                    let cid = c["id"] as? String ?? ""
                    let ctype = c["component"] as? String ?? ""
                    if cid == "z_title" || (cid == "head" && title.isEmpty) {
                        title = cleanHeading(stringProp(c, "text") ?? "")
                    } else if cid == "sec", section.isEmpty {
                        section = (stringProp(c, "text") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if cid == "z_cap" || (cid == "cap" && caption.isEmpty) {
                        caption = (stringProp(c, "text") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    } else if (cid == "v_vid" || cid == "z_vid" || ctype == "Video"), src.isEmpty {
                        kind = "video"
                        src = stringProp(c, "url") ?? ""
                    } else if (cid == "v_img" || cid == "z_img" || ctype == "Image"), src.isEmpty, kind != "video" {
                        kind = "image"
                        src = stringProp(c, "url") ?? ""
                    } else if cid == "v_grid" || cid == "z_grid" {
                        kind = "table"
                    }
                }
            }
        }
        var out: [String: Any] = [
            "deck": d,
            "fid": f,
            "idx": max(1, idx ?? 1),
            "total": max(1, total ?? idx ?? 1),
            "kind": kind,
            "title": title,
        ]
        if !section.isEmpty { out["section"] = section }
        if !caption.isEmpty { out["caption"] = caption }
        if !src.isEmpty { out["src"] = src }
        guard let encoded = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]),
              let s = String(data: encoded, encoding: .utf8) else { return nil }
        return s
    }

    private static func stringProp(_ comp: [String: Any], _ key: String) -> String? {
        if let s = comp[key] as? String { return s }
        if let dict = comp[key] as? [String: Any], let lit = dict["literalString"] as? String { return lit }
        return nil
    }

    private static func cleanHeading(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["🖼", "🎬", "📊"] {
            if s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return s
    }
}

nonisolated enum CCStageHUDRules {
    /// 5 把 HUD 常驻锁：任一成立则取消 3.0s 淡出定时器，HUD 保持常驻。
    static func shouldPinHUD(
        st: CCLectureStageRules.PlayStatus,
        isPTTActive: Bool,
        isScrubbing: Bool,
        isVoiceOver: Bool
    ) -> Bool {
        st == .paused || st == .idle || isPTTActive || isScrubbing || isVoiceOver
    }

    static let hoverMoveThreshold: Double = 3.0
    static let hoverCooldownAfterHide: Double = 0.18

    struct HoverPoint: Equatable, Sendable {
        var x: Double
        var y: Double
    }

    /// Mac 端鼠标移动/进入画板时决定是否显示或续命 HUD，过滤零位移重复事件与单击隐藏后的短暂微抖。
    static func shouldRevealOnHover(
        previous: HoverPoint?,
        current: HoverPoint,
        hudVisible: Bool,
        lastManualHideAt: Double?,
        now: Double
    ) -> (reveal: Bool, nextPrevious: HoverPoint) {
        if let hidden = lastManualHideAt, !hudVisible, now - hidden >= 0, now - hidden < hoverCooldownAfterHide {
            return (false, current)
        }
        guard let prev = previous else {
            return (true, current)
        }
        if hypot(current.x - prev.x, current.y - prev.y) >= hoverMoveThreshold {
            return (true, current)
        }
        return (false, prev)
    }

    static func formatClock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    /// 直播态 `dur == nil` 绝不编造分母。
    static func timeLabel(pos: Double, dur: Double?) -> (text: String, isLive: Bool, progress: Double?) {
        let p = max(0, pos)
        guard let dur else {
            return ("LIVE \(formatClock(p)) · 合成中", true, nil)
        }
        let d = max(0, dur)
        let frac = d > 0 ? min(1, max(0, p / d)) : 0
        return ("\(formatClock(p)) / \(formatClock(d))", false, frac)
    }

    enum ControlAction: Equatable, Sendable {
        case pause(String?)
        case resume(String?)
        case replay(fid: String, queue: [String])
        case skipSection(String?)
        case none
    }

    static func primaryAction(
        mode: CCLectureStageRules.Mode,
        st: CCLectureStageRules.PlayStatus,
        visibleIndex: Int?,
        slides: [CCLectureSlide],
        playingFid: String?
    ) -> ControlAction {
        if mode == .browsing {
            guard let i = visibleIndex, let rq = CCLectureStageRules.replayQueue(from: i, slides: slides) else { return .none }
            return .replay(fid: rq.fid, queue: rq.queue)
        }
        let cur = (playingFid?.isEmpty == false) ? playingFid : nil
        switch st {
        case .playing: return .pause(cur)
        case .paused: return .resume(cur)
        case .idle:
            if let i = visibleIndex, let rq = CCLectureStageRules.replayQueue(from: i, slides: slides) {
                return .replay(fid: rq.fid, queue: rq.queue)
            }
            return cur.map { .replay(fid: $0, queue: []) } ?? .none
        }
    }

    static func prevAction(visibleIndex: Int?, slides: [CCLectureSlide]) -> ControlAction {
        guard let i = visibleIndex, i > 0,
              let rq = CCLectureStageRules.replayQueue(from: i - 1, slides: slides) else { return .none }
        return .replay(fid: rq.fid, queue: rq.queue)
    }

    static func nextAction(
        deckActive: Bool,
        visibleIndex: Int?,
        slides: [CCLectureSlide],
        playingFid: String?
    ) -> ControlAction {
        if deckActive {
            let cur = (playingFid?.isEmpty == false) ? playingFid : nil
            return .skipSection(cur)
        }
        guard let i = visibleIndex, i + 1 < slides.count,
              let rq = CCLectureStageRules.replayQueue(from: i + 1, slides: slides) else { return .none }
        return .replay(fid: rq.fid, queue: rq.queue)
    }
}
