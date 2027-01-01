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
    /// 同轮有未到达卡片但 `ccr-<fid>` 仍无文本时，等待兜底补拉后再切文字页的上限（秒）。
    static let textFallbackDelay: TimeInterval = 2.0
    /// 跨轮新回复暂无 `show` 卡时，给首张卡 `cc.ui` 留出的短暂竞态宽限（秒），之后切文字页。
    static let newTurnCardGrace: TimeInterval = 0.4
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
        /// 无 `show` 卡的段落（含前言段 `fid_0`）：直接显示该 `fid` 对应的回复正文。
        case text(fid: String, isPreamble: Bool, total: Int)
        case slide(Int)

        var textFid: String? {
            if case let .text(fid, _, _) = self { return fid }
            return nil
        }

        var isPreamble: Bool {
            if case let .text(_, pre, _) = self { return pre }
            return false
        }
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
        /// 需要延迟多久后再次执行 `project`（用于 0.4s / 1.5s / 2.0s 定时切换或补拉）；nil 表示无需定时。
        var nextCheckDelay: TimeInterval?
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
        case let .text(fid, pre, t):
            return .text(fid: fid, isPreamble: pre, total: max(t, slides.count, 1))
        case let .slide(i):
            guard !slides.isEmpty else { return .text(fid: "", isPreamble: false, total: 1) }
            return .slide(min(max(0, i), slides.count - 1))
        }
    }

    /// 打开画板时的初始态：点当前播放卡（或未指定）进 `.following`；
    /// 在播期间点更早卡或他轮旧卡进 `.browsing`（不抢屏）；空闲进 `.historyIdle`。
    static func initialOpen(
        tappedLineID: String?,
        slides: [CCLectureSlide],
        playback: PlaybackSnapshot,
        fidBelongsToDeck: Bool,
        fidBeforeFirstSlide: Bool,
        totalHint: Int,
        preferLatest: Bool = false
    ) -> OpenResult {
        let total = effectiveTotal(slides: slides, hint: totalHint)
        let active = playback.st != .idle && !playback.fid.isEmpty
        let playIdx = active ? playingIndex(for: playback.fid, in: slides) : nil
        let tappedIdx = tappedLineID.flatMap { id in slides.firstIndex { $0.id == id } }

        if slides.isEmpty {
            return OpenResult(mode: (active && fidBelongsToDeck) ? .following : .historyIdle,
                              display: .text(fid: active ? playback.fid : "", isPreamble: fidBeforeFirstSlide, total: total),
                              playingIndex: nil)
        }
        guard active else {
            let fallbackIdx = preferLatest ? (slides.count - 1) : 0
            return OpenResult(mode: .historyIdle, display: .slide(tappedIdx ?? fallbackIdx), playingIndex: nil)
        }
        if let playIdx {
            if let tappedIdx, tappedIdx != playIdx {
                return OpenResult(mode: .browsing, display: .slide(tappedIdx), playingIndex: playIdx)
            }
            return OpenResult(mode: .following, display: .slide(playIdx), playingIndex: playIdx)
        }
        if fidBelongsToDeck {
            if let tappedIdx {
                return OpenResult(mode: .browsing, display: .slide(tappedIdx), playingIndex: nil)
            }
            return OpenResult(mode: .following,
                              display: .text(fid: playback.fid, isPreamble: fidBeforeFirstSlide, total: total),
                              playingIndex: nil)
        }
        // 他轮已在播时主动点开旧卡 → `.browsing`，不抢走当前画面，但允许点「回到当前」切回直播。
        return OpenResult(mode: .browsing, display: .slide(tappedIdx ?? 0), playingIndex: nil)
    }

    /// 直接把播放状态投影为画板状态；
    /// - `stop=True`（`.idle`）护栏下新卡批量涌入时不翻页；
    /// - 同轮无卡段（前言 / 全部期望卡片已到 / 竞态超时后）或跨轮无卡段（非 `.browsing` 且过 0.4s 宽限）切 `.text` 文字页；
    /// - 后续 `show` 卡到达并命中 `playback.fid` 时立即切回 `.slide`。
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
        hasTextForFid: Bool = false,
        followOtherDeck: Bool = true,
        totalHint: Int,
        now: Double
    ) -> ProjectionOutput {
        let total = effectiveTotal(slides: slides, hint: totalHint)
        let clamped = clamp(currentDisplay, slides: slides)

        // stop=True / 回合结束护栏：保持当前页不动，静默吸收后续涌入的卡片，不触发补拉。
        guard playback.st != .idle else {
            let display: Display
            if case let .text(fid, pre, _) = clamped, pre, fid.isEmpty || !hasTextForFid, !slides.isEmpty {
                display = .slide(0)
            } else {
                display = clamped
            }
            return ProjectionOutput(mode: .historyIdle, display: display, playingIndex: nil,
                                    pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false,
                                    nextCheckDelay: nil)
        }

        if let playIdx = playingIndex(for: playback.fid, in: slides) {
            if currentMode == .browsing {
                if case let .slide(cur) = clamped, cur != playIdx {
                    return ProjectionOutput(mode: .browsing, display: clamped, playingIndex: playIdx,
                                            pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false,
                                            nextCheckDelay: nil)
                }
            }
            return ProjectionOutput(mode: .following, display: .slide(playIdx), playingIndex: playIdx,
                                    pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false,
                                    nextCheckDelay: nil)
        }

        // 手动浏览旧页期间，无论无卡段或新回合都不抢屏。
        if currentMode == .browsing, case .slide = clamped {
            return ProjectionOutput(mode: .browsing, display: clamped, playingIndex: nil,
                                    pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false,
                                    nextCheckDelay: nil)
        }

        if !playback.fid.isEmpty && fidBelongsToDeck {
            let allCardsArrived = !slides.isEmpty && slides.count >= total
            if fidBeforeFirstSlide || allCardsArrived || slides.isEmpty {
                return ProjectionOutput(mode: .following,
                                        display: .text(fid: playback.fid, isPreamble: fidBeforeFirstSlide, total: total),
                                        playingIndex: nil, pendingTargetFid: nil, pendingSince: nil,
                                        shouldPullHistory: false, nextCheckDelay: nil)
            }
            // 同轮仍有期望卡片未到：停在当前页缓冲竞态；1.5s 触发一次 cc.history 兜底，之后转文字页。
            let since = (pendingTargetFid == playback.fid) ? (pendingSince ?? now) : now
            let elapsed = max(0, now - since)
            let shouldPull = (alreadyPulledFid != playback.fid) && (elapsed >= pendingFallbackDelay)
            let readyForText = elapsed >= (hasTextForFid ? pendingFallbackDelay : textFallbackDelay)
            if readyForText {
                return ProjectionOutput(mode: .following,
                                        display: .text(fid: playback.fid, isPreamble: false, total: total),
                                        playingIndex: nil, pendingTargetFid: nil, pendingSince: nil,
                                        shouldPullHistory: shouldPull, nextCheckDelay: nil)
            }
            let nextPull = (alreadyPulledFid != playback.fid && elapsed < pendingFallbackDelay) ? (pendingFallbackDelay - elapsed) : nil
            let targetText = hasTextForFid ? pendingFallbackDelay : textFallbackDelay
            let nextText = targetText - elapsed
            let delay = [nextPull, nextText].compactMap { $0 }.min()
            return ProjectionOutput(mode: .following, display: clamped, playingIndex: nil,
                                    pendingTargetFid: playback.fid, pendingSince: since,
                                    shouldPullHistory: shouldPull, nextCheckDelay: delay.map { max(0.05, $0) })
        }

        // 同房间切到新一轮且暂无匹配 show 卡：留 0.4s 给新轮首卡到达，之后切文字页继续跟播。
        if !playback.fid.isEmpty && followOtherDeck {
            if case let .text(curFid, _, _) = clamped, curFid == playback.fid {
                return ProjectionOutput(mode: .following, display: clamped, playingIndex: nil,
                                        pendingTargetFid: nil, pendingSince: nil,
                                        shouldPullHistory: false, nextCheckDelay: nil)
            }
            let since = (pendingTargetFid == playback.fid) ? (pendingSince ?? now) : now
            let elapsed = max(0, now - since)
            if elapsed >= newTurnCardGrace {
                let shouldPull = !hasTextForFid && alreadyPulledFid != playback.fid
                return ProjectionOutput(mode: .following,
                                        display: .text(fid: playback.fid, isPreamble: false, total: 1),
                                        playingIndex: nil, pendingTargetFid: nil, pendingSince: nil,
                                        shouldPullHistory: shouldPull, nextCheckDelay: nil)
            }
            return ProjectionOutput(mode: .following, display: clamped, playingIndex: nil,
                                    pendingTargetFid: playback.fid, pendingSince: since,
                                    shouldPullHistory: false, nextCheckDelay: max(0.05, newTurnCardGrace - elapsed))
        }

        // 禁止跨轮或 fid 为空：停在当前页。
        let display: Display = {
            if case let .text(_, pre, _) = clamped, pre, !slides.isEmpty { return .slide(0) }
            return clamped
        }()
        return ProjectionOutput(mode: .historyIdle, display: display, playingIndex: nil,
                                pendingTargetFid: nil, pendingSince: nil, shouldPullHistory: false,
                                nextCheckDelay: nil)
    }

    static func manualPage(
        to index: Int,
        slides: [CCLectureSlide],
        playback: PlaybackSnapshot,
        deckActive: Bool,
        playingIndex: Int?
    ) -> (Mode, Display) {
        guard !slides.isEmpty else { return (.historyIdle, .text(fid: "", isPreamble: false, total: 1)) }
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

    struct TimelineEntry: Equatable, Sendable {
        var id: String
        var surfaceID: String
        var oseq: Int
        var isShowCard: Bool
        var stage: CCStageMeta?
        var turnLog: String
        var text: String
        var fallbackKind: String = "image"
        var fallbackTitle: String = ""
        var fallbackSrc: String? = nil
    }

    static let defaultRoomTimelineLimit = 80

    /// 构造整间房按时间顺序排列的画板时间线：保留所有 `show` 卡与未被 `show` 卡覆盖的非空 `ccr-<fid>` 文字段，
    /// 供顶栏「打开讲课画板」直接向前回翻历史段落和卡片；保留最新 `maxSlides` 页并重新编号 1...N。
    static func buildRoomTimeline(entries: [TimelineEntry], maxSlides: Int = defaultRoomTimelineLimit) -> [CCLectureSlide] {
        var coveredFids = Set<String>()
        for e in entries where e.isShowCard {
            if let f = e.stage?.fid.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty {
                coveredFids.insert(f)
            }
        }
        var raw: [(oseq: Int, order: Int, slide: CCLectureSlide)] = []
        raw.reserveCapacity(entries.count)
        for (order, e) in entries.enumerated() {
            if e.isShowCard {
                if let m = e.stage {
                    raw.append((e.oseq, order, CCLectureSlide(
                        id: e.id, surfaceID: e.surfaceID, idx: m.idx, total: m.total, fid: m.fid,
                        kind: m.kind, title: m.title, section: m.section, caption: m.caption,
                        src: m.src, table: m.table, tableCut: m.tableCut, oseq: e.oseq, fallbackText: e.text
                    )))
                } else if e.fallbackSrc != nil || e.fallbackKind == "table" {
                    raw.append((e.oseq, order, CCLectureSlide(
                        id: e.id, surfaceID: e.surfaceID, idx: 1, total: 1, fid: "",
                        kind: e.fallbackKind, title: e.fallbackTitle, section: nil, caption: nil,
                        src: e.fallbackSrc, table: nil, tableCut: false, oseq: e.oseq, fallbackText: e.text
                    )))
                }
            } else if e.id.hasPrefix("ccr-") {
                let fid = String(e.id.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmed = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !fid.isEmpty, !trimmed.isEmpty, !coveredFids.contains(fid) else { continue }
                raw.append((e.oseq, order, CCLectureSlide(
                    id: e.id, surfaceID: "", idx: 1, total: 1, fid: fid,
                    kind: "text", title: "", section: nil, caption: nil,
                    src: nil, table: nil, tableCut: false, oseq: e.oseq, fallbackText: trimmed
                )))
            }
        }
        raw.sort { a, b in
            if a.oseq != b.oseq { return a.oseq < b.oseq }
            if a.slide.idx != b.slide.idx { return a.slide.idx < b.slide.idx }
            if a.order != b.order { return a.order < b.order }
            return a.slide.id < b.slide.id
        }
        let limit = max(1, maxSlides)
        let sliced = raw.count > limit ? Array(raw.suffix(limit)) : raw
        let total = sliced.count
        return sliced.enumerated().map { i, item in
            var s = item.slide
            s.idx = i + 1
            s.total = total
            return s
        }
    }

    /// 从实时 `cc.ui` 文本流正文与 attributes（`cc.log` / `cc.fid` / `cc.stage_idx` / `cc.stage_total`）拼出初始 `stage` JSON。
    static func stageJSONFromLive(msgsJSON: String, deck: String, fid: String, idx: Int?, total: Int?,
                                  allowEmptyAttrs: Bool = false) -> String? {
        let d = deck.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = fid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowEmptyAttrs || !d.isEmpty || !f.isEmpty || idx != nil || total != nil else { return nil }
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
        activeTextFid: String? = nil,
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
            if let tf = activeTextFid?.trimmingCharacters(in: .whitespacesAndNewlines), !tf.isEmpty {
                return .replay(fid: tf, queue: [])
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

/// 讲课画板布局：默认仅图（`.media`），或分屏图加文字（`.split`）。
nonisolated enum CCStageLayout: String, Equatable, Sendable {
    case media
    case split

    var toggled: CCStageLayout { self == .media ? .split : .media }
}

/// 画板正文切分与按 `pos / dur` 字符权重估算当前句（用于整屏文字页与聊天流高亮）。
nonisolated enum CCStageTranscriptRules {
    struct Chunk: Identifiable, Equatable, Sendable {
        var id: Int
        var text: String
        var isParagraphBreak: Bool
    }

    private static let sentenceEnders: Set<Character> = ["。", "！", "？", "!", "?", "；", ";"]
    private static let trailingClosers: Set<Character> = ["」", "』", "”", "’", ")", "）", "]", "】", "\""]

    static func split(_ raw: String) -> [Chunk] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let paragraphs = trimmed
            .components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var out: [Chunk] = []
        for (pIdx, para) in paragraphs.enumerated() {
            let sentences = splitParagraph(para)
            for (sIdx, s) in sentences.enumerated() {
                out.append(Chunk(id: out.count, text: s, isParagraphBreak: pIdx > 0 && sIdx == 0))
            }
        }
        return out
    }

    private static func splitParagraph(_ para: String) -> [String] {
        var result: [String] = []
        var buf = ""
        let chars = Array(para)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            buf.append(c)
            if sentenceEnders.contains(c) {
                while i + 1 < chars.count, trailingClosers.contains(chars[i + 1]) {
                    i += 1
                    buf.append(chars[i])
                }
                let piece = buf.trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { result.append(piece) }
                buf = ""
            }
            i += 1
        }
        let rest = buf.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { result.append(rest) }
        return result.isEmpty ? [para] : result
    }

    /// 直播态 `dur == nil` 返回 nil（不编造进度高亮）；点播态按字符数加权映射 `pos / dur`。
    static func estimatedIndex(chunks: [Chunk], pos: Double, dur: Double?) -> Int? {
        guard !chunks.isEmpty, let dur, dur > 0 else { return nil }
        let ratio = min(0.9999, max(0, pos / dur))
        let weights = chunks.map { max(1, $0.text.count) }
        let total = weights.reduce(0, +)
        let target = ratio * Double(total)
        var acc = 0.0
        for (idx, w) in weights.enumerated() {
            acc += Double(w)
            if target < acc { return idx }
        }
        return chunks.count - 1
    }
}
