import Foundation

// 每房间一个消息仓库（设计稿 CloseCrab docs/app-chat-pipeline-design.md §1、§4.1、§4.6、§4.7、§4.9）。
// 只依赖 Foundation，离线可测（Tests/CCChatStoreTests.swift、Tests/CCSameTextTests.swift）。
//
// 三条铁律在这里落地：
//   · 编号：每一行只有一个 id（本机打字 `cca-<cid>`、服务端起的原样用），只按 id 合并，**不按文字 / 时间窗猜**；
//   · 顺序：已确认段按（排序键，id）升序，排序键 ＝ 服务端 `oseq`（待发行拿到回执时取 max(oseq, 已确认最大键 ＋ 1)，
//     不往上挪）；待发尾段永远在下面、按发送先后；已上屏行之间的先后永不改变；
//   · 增量：一份数据只改它带了的字段组（正文跟 `trev`、表情跟 `rrev`，附件 / 引用 / 轮次 / 首次时间只写一次），
//     对外发细粒度变化（插在哪、改了哪行、会不会改高度），列表只动那一两行。

nonisolated struct CCChatItem: Codable, Equatable, Sendable {
    enum Side: String, Codable, Sendable { case mine, bot, notice }
    /// 本机发的才有：待发 / 已送达 / 未确认 / 失败（§4.7）。其余行 `.none`。
    enum Send: String, Codable, Sendable {
        case none, pending, sent, unconfirmed, failed
        /// 在 bot 那边排队（前面还有一轮在跑）；可以取消（`cc.line.cancel`）。
        case queued
        /// 排队时被取消了，没交给 bot。
        case cancelled
    }

    let id: String
    var side: Side
    var text: String
    var cut: Bool = false
    var atts: [CCAttachMeta]? = nil
    var quote: CCQuoteRef? = nil
    /// 这一行上的表情（bot 行：App 用户点的；我这一侧：bot 回点的），按先后。nil ＝ 没有。
    var reactions: [String]? = nil
    /// 语音行的 clip id（`ccv-<clip>`）。
    var voiceRef: String? = nil
    /// 属于哪一轮（步骤入口，服务端 `log` / `cc.log`）。nil ＝ 不知道，"" ＝ 明确不属于任何一轮。
    var turnLog: String? = nil
    /// 影子行来源（`app` / `voice` / `feishu` / `inbox`，见契约 §5）；可选以兼容老快照与未带 `cc.source` 的实时行。
    var source: String? = nil
    /// 这一行有没有真的进 TTS（服务端 `spoken` / `cc.spoken`）；可选以兼容老快照与老服务端行（`nil` ＝ 未知）。
    var spoken: Bool? = nil
    var send: Send = .none
    /// 服务端不变序号；待发行为 nil。
    var oseq: Int? = nil
    /// 已确认段的排序键（通常 ＝ oseq）。待发行为 nil。
    var key: Int? = nil
    var trev: Int = 0
    var rrev: Int = 0
    /// unix 秒，只用来显示。
    var ts: Double
    /// 待发尾段里的先后。
    var local: Int = 0
    /// 发送失败的原因（显示用）。
    var error: String? = nil
    /// A2UI 卡片字段（见 `docs/a2ui-app-handoff.md` / `livekit-cross-end-contract.md` §5g）：
    /// 与普通消息共用同一仓库与 `(key, id)` 排序；更新按 `trev` 去重。
    var uiSid: String? = nil
    var uiKind: String? = nil
    var uiState: String? = nil
    var uiPlace: String? = nil
    var uiTemplate: String? = nil
    /// 这张卡当前的完整 A2UI 消息数组 JSON（同 `cc.ui` 正文 / `cc.history` `ui.msgs`），重启后直接重建 Surface。
    var uiPayload: String? = nil
    /// `show` 卡片的动态画板元数据 JSON（`row.ui["stage"]`），可选以兼容老快照。
    var uiStage: String? = nil
    /// 服务端因 15 KiB RPC 预算裁掉 `ui.msgs` 时置为 true；不得用它覆盖本地已有的 `uiPayload`。
    var uiTrimmed: Bool? = nil

    var isPending: Bool { key == nil }
    var isNotice: Bool { side == .notice }
    var hasAtts: Bool { !(atts?.isEmpty ?? true) }
    var effectiveUISid: String? {
        if let uiSid, !uiSid.isEmpty { return uiSid }
        guard id.hasPrefix("cck-") else { return nil }
        let s = String(id.dropFirst(4))
        return s.isEmpty ? nil : s
    }

    /// 讲课画板内嵌聊天栏是否展示这一行（主聊天页不受此影响）。
    /// 保留用户自己的 `app`/`voice` 消息、`ccr-<fid>` 回复段、`show` 卡与 `ask_form` 卡；
    /// 隐藏 `notice`（收件箱回执、进度播报、系统通知、本地汇总）、`inbox`/`feishu`/`notice` 来源及 `ccm-`/`ccf-` 等非发言行。
    var isShownInLectureStage: Bool {
        if let src = source, !src.isEmpty {
            if src == "inbox" || src == "notice" || src == "feishu" { return false }
        }
        switch side {
        case .notice:
            return false
        case .mine:
            if let src = source, !src.isEmpty {
                return src == "app" || src == "voice"
            }
            // source 缺失（老缓存 / 本机待发 / 实时推送未带 cc.source）：cca-/ccv- 必为 App 来源，
            // ccu- 仅保留服务端给语音助手加的 "🎙️ " 前缀，其余（飞书 / inbox）隐藏。
            if isPending || id.hasPrefix("cca-") || id.hasPrefix("ccv-") { return true }
            if id.hasPrefix("ccu-") { return text.hasPrefix("🎙️ ") }
            return false
        case .bot:
            if effectiveUISid != nil {
                return uiTemplate == "show" || uiKind == "ask_form"
            }
            if id.hasPrefix("ccr-") {
                guard let src = source, !src.isEmpty else { return true }
                return src == "voice" || src == "app"
            }
            return false
        }
    }

    /// 段 id 前缀 → 哪一侧（服务端 `_SIDE_BY_PREFIX`）。
    static func side(forID id: String) -> Side {
        switch id.split(separator: "-", maxSplits: 1).first.map(String.init) ?? "" {
        case "cca", "ccv", "ccu": .mine
        case "ccn", "cct": .notice
        default: .bot
        }
    }
}

/// 服务端来的一份行数据（实时 `lk.transcription` 的属性、`cc.history` 的一行、`cc.post` 回执、`cc.line.get`）。
/// 没带的字段是 nil ＝ 这份数据不管那一组。
nonisolated struct CCServerLine: Equatable, Sendable {
    var id: String
    var side: CCChatItem.Side? = nil
    var text: String? = nil
    var cut: Bool = false
    var atts: [CCAttachMeta]? = nil
    var quote: CCQuoteRef? = nil
    var reactions: [String]? = nil
    var voiceRef: String? = nil
    var log: String? = nil
    var source: String? = nil
    var spoken: Bool? = nil
    var state: String? = nil
    var oseq: Int? = nil
    var trev: Int? = nil
    var rrev: Int? = nil
    var ts: Double? = nil
    var uiSid: String? = nil
    var uiKind: String? = nil
    var uiState: String? = nil
    var uiPlace: String? = nil
    var uiTemplate: String? = nil
    var uiPayload: String? = nil
    var uiStage: String? = nil
    var uiTrimmed: Bool = false

    /// `cc.history` / `cc.line.get` 回包里的一行（服务端影子行）。
    static func parse(_ d: [String: Any]) -> CCServerLine? {
        guard let id = d["id"] as? String, !id.isEmpty else { return nil }
        func int(_ k: String) -> Int? {
            guard let n = d[k] as? NSNumber, !(d[k] is Bool) else { return nil }
            return n.intValue
        }
        func jsonString(_ raw: Any?) -> String? {
            if let s = raw as? String { return s.isEmpty ? nil : s }
            guard let raw, JSONSerialization.isValidJSONObject(raw),
                  let data = try? JSONSerialization.data(withJSONObject: raw),
                  let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
            return s
        }
        var side: CCChatItem.Side?
        switch d["side"] as? String {
        case "user": side = .mine
        case "notice", "tally": side = .notice
        case "bot": side = .bot
        default: side = nil
        }
        let ref = (d["voice_ref"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let source = (d["source"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let spoken = d["spoken"] as? Bool
        var text = d["text"] as? String
        if let t = text { text = t.trimmingCharacters(in: .whitespacesAndNewlines) }
        if side == .mine, ref != nil, let t = text, !t.hasPrefix("🎤") { text = "🎤 " + t }

        let ui = d["ui"] as? [String: Any]
        let uiSid = (ui?["sid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (d["ui_sid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let uiKind = (ui?["kind"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let uiState = (ui?["state"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let uiPlace = (ui?["place"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let uiTemplate = (ui?["template"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let uiTrimmed = (ui?["ui_trimmed"] as? Bool) == true
        let uiPayload = uiTrimmed ? nil : (jsonString(ui?["msgs"]) ?? jsonString(d["ui_payload"]))
        let uiStage = jsonString(ui?["stage"])

        return CCServerLine(id: id, side: side, text: text, cut: d["cut"] as? Bool ?? false,
                            atts: CCAttachMeta.parseList(d["atts"]), quote: CCQuoteRef.parse(d["quote"]),
                            reactions: CCReactionRules.parse(d["reactions"]) ?? (d["reactions"] == nil && int("rrev") != nil ? [] : nil),
                            voiceRef: ref, log: d["log"] as? String, source: source, spoken: spoken, state: d["state"] as? String,
                            oseq: int("oseq"), trev: int("trev"), rrev: int("rrev"),
                            ts: (d["ts"] as? NSNumber)?.doubleValue,
                            uiSid: uiSid, uiKind: uiKind, uiState: uiState, uiPlace: uiPlace,
                            uiTemplate: uiTemplate, uiPayload: uiPayload,
                            uiStage: uiStage, uiTrimmed: uiTrimmed)
    }

    /// 实时 `lk.transcription` 一行：正文 ＋ 属性 `cc.oseq` / `cc.trev` / `cc.rrev` / `cc.ts` / `cc.log` / `cc.state`（S7）。
    static func live(id: String, text: String, attributes a: [String: String]) -> CCServerLine {
        func int(_ k: String) -> Int? { a[k].flatMap { Int($0) } }
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ref = CCChatStore.clipID(lineID: id)
        if ref != nil, !t.hasPrefix("🎤") { t = "🎤 " + t }
        let source = a["cc.source"].flatMap { $0.isEmpty ? nil : $0 }
        let spoken: Bool? = switch a["cc.spoken"] {
        case "1": true
        case "0": false
        default: nil
        }
        return CCServerLine(id: id, side: CCChatItem.side(forID: id), text: t, voiceRef: ref,
                            log: a["cc.log"], source: source, spoken: spoken, state: a["cc.state"], oseq: int("cc.oseq"), trev: int("cc.trev"),
                            rrev: int("cc.rrev"), ts: a["cc.ts"].flatMap { Double($0) })
    }
}

/// MainActor（工程默认隔离）：所有调用都在主线程，`onChange` 直接通知列表控制器。
final class CCChatStore {
    nonisolated enum Change: Equatable, Sendable {
        /// 新行插在显示顺序的 `index` 处。
        case insert(id: String, index: Int)
        /// 已有行变了；`height` ＝ 会不会改高度（正文、表情、附件、引用）。
        case update(id: String, height: Bool)
        case remove(id: String)
        /// 顺序要整体重排（只在极少的情况：待发行回执乱序）。列表整份重提交。
        case reload
    }

    /// 本机保留多少行（裁剪只在调用方说「现在可以裁」时做，§4.6 规则 2b）。
    static let keep = 300

    private(set) var ids: [String] = []
    private(set) var items: [String: CCChatItem] = [:]
    /// 投屏卡 → 它引用的附件（`shownIDs`）。
    private var projectedFiles: [String: (payload: String, files: Set<String>)] = [:]
    /// 待挂（§4.9）：行还没到，附属物先到了。
    private(set) var parked: [String: Parked] = [:]
    /// 补拉游标（S9：拉全以后从 `head_seq` 起增量）。
    var headSeq: Int = 0
    /// 第一次拉全了没有（R11）。没拉全之前新仓库不当正式记录用。
    var ready = false
    private var localCounter = 0
    /// 主人在本机删掉的行（只删本机，不影响服务端）：补拉再带回来也不再上屏。
    private(set) var deletedLocal: Set<String> = []
    /// 设备与服务端时差（秒，服务端 − 本机），最近一次回包估出来的。待发行的显示时间用。
    var clockSkew: Double = 0

    var onChange: (([Change]) -> Void)?

    nonisolated struct Parked: Codable, Equatable, Sendable {
        var atts: [CCAttachMeta]? = nil
        var quote: CCQuoteRef? = nil
        var reactions: [String]? = nil
        var rrev: Int = 0
        var log: String? = nil
    }

    init() {}

    func item(_ id: String) -> CCChatItem? { items[id] }
    func index(of id: String) -> Int? { ids.firstIndex(of: id) }

    /// 已确认段里最大的排序键。
    var maxKey: Int { ids.reversed().lazy.compactMap { self.items[$0]?.key }.first ?? 0 }
    /// 已确认的最大 oseq（未读角标用）。
    var latestOseq: Int { ids.reversed().lazy.compactMap { self.items[$0]?.oseq }.first ?? 0 }

    nonisolated static func clipID(lineID: String) -> String? {
        guard lineID.hasPrefix("ccv-") else { return nil }
        let c = String(lineID.dropFirst(4))
        return c.isEmpty ? nil : c
    }

    // MARK: - 本机发送

    /// 按下发送：同步插到最后（S10），状态「待发」。返回行 id。
    @discardableResult
    func sendLocal(id: String, text: String, quote: CCQuoteRef? = nil, atts: [CCAttachMeta]? = nil,
                   voiceRef: String? = nil, now: Double = Date().timeIntervalSince1970) -> String {
        if items[id] != nil { return id }
        localCounter += 1
        var it = CCChatItem(id: id, side: .mine, text: text, ts: now + clockSkew)
        it.quote = quote
        it.atts = (atts?.isEmpty ?? true) ? nil : atts
        it.voiceRef = voiceRef
        it.send = .pending
        it.local = localCounter
        mergeParked(&it)
        items[id] = it
        ids.append(id)
        emit([.insert(id: id, index: ids.count - 1)])
        return id
    }

    /// 插一条仅本机可见、可引用的提示/DEBUG 行（如头部动作调试记录）：
    /// 立即落进已确认段（按时间顺序排，绝不钉死在待发尾段），长按/右键支持直接「引用」。
    @discardableResult
    func appendLocalNotice(id: String = "ccn-local-\(UUID().uuidString.lowercased())",
                           text: String, now: Double = Date().timeIntervalSince1970) -> String {
        if items[id] != nil { return id }
        let ts = now + clockSkew
        let o = Int(ts * 1000)
        var it = CCChatItem(id: id, side: .notice, text: text, ts: ts)
        it.oseq = o
        it.key = max(o, maxKey + 1)
        items[id] = it
        let pos = firstPendingIndex(excluding: nil)
        ids.insert(id, at: pos)
        emit([.insert(id: id, index: pos)])
        return id
    }

    /// 插一条本机 A2UI 卡片行（演示或离线联调）：跟普通消息共用同一列表与 `(key, id)` 排序，
    /// 落进已确认段并随仓库持久化，后续新消息自然排到它下面（不再沉底）。
    @discardableResult
    func appendLocalCard(id: String, uiSid: String, kind: String = "ask_form", state: String = "open",
                         place: String = "inline", text: String, uiPayload: String,
                         now: Double = Date().timeIntervalSince1970) -> String {
        if var existing = items[id] {
            existing.uiSid = uiSid
            existing.uiKind = kind
            existing.uiState = state
            existing.uiPlace = place
            existing.uiPayload = uiPayload
            existing.trev = max(existing.trev + 1, Int((now + clockSkew) * 1000))
            if !text.isEmpty { existing.text = text }
            items[id] = existing
            emit([.update(id: id, height: true)])
            return id
        }
        let ts = now + clockSkew
        let o = Int(ts * 1000)
        var it = CCChatItem(id: id, side: .bot, text: text, ts: ts)
        it.oseq = o
        it.key = max(o, maxKey + 1)
        it.trev = o
        it.uiSid = uiSid
        it.uiKind = kind
        it.uiState = state
        it.uiPlace = place
        it.uiPayload = uiPayload
        items[id] = it
        let pos = firstPendingIndex(excluding: nil)
        ids.insert(id, at: pos)
        emit([.insert(id: id, index: pos)])
        return id
    }

    /// 删除一条本机临时/演示行，不写入 `deletedLocal`（方便后续重新加载）。
    func removeLocalTransient(_ id: String) {
        guard items[id] != nil, let i = ids.firstIndex(of: id) else { return }
        items[id] = nil
        ids.remove(at: i)
        emit([.remove(id: id)])
    }

    /// 仓库里所有带 A2UI 卡片元数据的行（冷启动恢复和历史重建用）。
    func uiItems() -> [CCChatItem] {
        ids.compactMap { id in
            guard let it = items[id], it.effectiveUISid != nil else { return nil }
            return it
        }
    }

    /// 一条本机行服务端那边永远不会有（老服务端没有 `cc.line.get`、服务端说 gone、没人声的语音老服务端不记）：
    /// 按它自己的时间放进已确认段（排序键 ＝ max(时间毫秒, 已确认最大键 ＋ 1)），之后来的行照常排在它下面。
    /// 不这样做它会一直留在待发尾段、钉在最底下（Chris 12-17 01:02「没听到声音」那一行）。
    func settleLocal(_ id: String) {
        guard var it = items[id], it.key == nil else { return }
        let o = Int(it.ts * 1000)
        it.oseq = o
        it.key = max(o, maxKey + 1)
        if it.send == .pending || it.send == .unconfirmed { it.send = .none }
        items[id] = it
        let old = ids.firstIndex(of: id)!
        ids.remove(at: old)
        let pos = firstPendingIndex(excluding: nil)
        ids.insert(id, at: pos)
        emit(pos == old ? [.update(id: id, height: false)] : [.reload])
    }

    /// 本机行的正文（按住说话那段转写回来了）。服务端版本到了以后（trev > 0）就以服务端为准、这里不再改。
    func setLocalText(_ id: String, _ text: String) {
        guard var it = items[id], it.trev == 0, it.text != text else { return }
        it.text = text
        items[id] = it
        emit([.update(id: id, height: true)])
    }

    func setSend(_ id: String, _ s: CCChatItem.Send, error: String? = nil) {
        guard var it = items[id], it.send != s || it.error != error else { return }
        let before = it.belowBubbleLines
        it.send = s
        it.error = error
        // 没发出去 / 已取消的本机行一时拿不到服务端编号：先按它自己的时间归进已确认段（只给排序键、不给 oseq），
        // 不然它一直留在待发尾段、钉在最底下，后来的消息都排到它上面（Chris 12-21 22:05）。
        // oseq 仍空着：之后服务端其实有这一行（慢到 / 点重发成功）时照常按「第一次见到服务端版本」合并状态，位置不变。
        var moved = false
        if s == .failed || s == .cancelled, it.key == nil {
            it.key = max(Int(it.ts * 1000), maxKey + 1)
            moved = true
        }
        items[id] = it
        if moved {
            let old = ids.firstIndex(of: id)!
            ids.remove(at: old)
            let pos = firstPendingIndex(excluding: nil)
            ids.insert(id, at: pos)
            if pos != old { emit([.reload]); return }
        }
        // 气泡底下那几行（已取消 · 重发 · 删除 / 没有送达 · 删除 / 失败原因）多出来或没了 ⇒ 要重量行高
        // （原来一律报 height:false，iOS 列表不重量，新出来的那行被格子裁掉、点不到 —— Chris 12-17 15:57）
        emit([.update(id: id, height: it.belowBubbleLines != before)])
    }

    // MARK: - 服务端数据

    func apply(_ lines: [CCServerLine]) {
        var changes: [Change] = []
        for l in lines { changes += applyOne(l) }
        if changes.contains(.reload) { changes = [.reload] }
        emit(changes)
    }

    func apply(_ l: CCServerLine) { apply([l]) }

    private func sendState(_ state: String?) -> CCChatItem.Send? {
        switch state {
        case "received", "submitted": .sent
        case "queued": .queued
        case "cancelled": .cancelled
        case "abandoned", "failed", "rejected": .failed
        default: nil
        }
    }

    /// 只删本机的一行（没送达 / 没听到声音 / 发送失败的自己的行，Chris 12-17 07:45）。记进本机删除表，补拉不再带回来。
    func removeLocal(_ id: String) {
        guard items[id] != nil, let i = ids.firstIndex(of: id) else { return }
        items[id] = nil
        ids.remove(at: i)
        deletedLocal.insert(id)
        if deletedLocal.count > 2000 { deletedLocal.removeFirst() }
        emit([.remove(id: id)])
    }

    private func applyOne(_ l: CCServerLine) -> [Change] {
        if deletedLocal.contains(l.id) { return [] }
        if l.state == "deleted" {
            guard items[l.id] != nil, let i = ids.firstIndex(of: l.id) else { return [] }
            items[l.id] = nil
            ids.remove(at: i)
            return [.remove(id: l.id)]
        }
        if var it = items[l.id] {
            var height = false
            var any = false
            let oldBelow = it.belowBubbleLines
            // 正文组：跟 trev，大的赢；相同时完整的赢；老服务端没有 trev ⇒ 文字不同就换（但截短版不覆盖完整版）
            if let t = l.text, !t.isEmpty {
                let newer: Bool
                if let tr = l.trev {
                    newer = tr > it.trev || (tr == it.trev && it.cut && !l.cut)
                } else {
                    newer = t != it.text && !(l.cut && !it.cut)
                }
                if newer {
                    if t != it.text || it.cut != l.cut { height = true }
                    it.text = t
                    it.cut = l.cut
                    if let tr = l.trev { it.trev = tr }
                    if it.side == .mine, let s = sendState(l.state), s != it.send { it.send = s; it.error = nil; any = true }
                    any = true
                }
            } else if let tr = l.trev, tr >= it.trev, it.side == .mine, let s = sendState(l.state), s != it.send,
                      // 本机行还没拿到服务端那一行（没序号）时，光一个「已收到 / 已交给 bot」状态不算确认：
                      // 照旧转圈，等核对拿到那一行再说（Chris 12-17 14:55：转写期间就冒出「没有送达 · 删除」）
                      !(it.key == nil && it.send == .pending && s == .sent) {
                it.send = s
                it.error = nil
                it.trev = tr
                any = true
            }
            // 表情组：跟 rrev
            if let r = l.reactions {
                let newer = l.rrev.map { $0 > it.rrev } ?? true
                if newer, r != (it.reactions ?? []) || l.rrev != nil {
                    if (it.reactions ?? []).isEmpty != r.isEmpty || it.reactions != r { height = true }
                    it.reactions = r.isEmpty ? nil : r
                    if let rr = l.rrev { it.rrev = rr }
                    any = true
                }
            }
            // 只写一次的组
            if it.atts == nil, let a = l.atts, !a.isEmpty { it.atts = a; height = true; any = true }
            if it.quote == nil, let q = l.quote { it.quote = q; height = true; any = true }
            if it.turnLog == nil, let g = l.log { it.turnLog = g; any = true }
            if it.source == nil, let src = l.source, !src.isEmpty { it.source = src; any = true }
            if it.spoken == nil, let sp = l.spoken { it.spoken = sp; if !sp { height = true }; any = true }
            if it.voiceRef == nil, let v = l.voiceRef { it.voiceRef = v; any = true }
            // A2UI 卡片组：同一行按 trev 覆盖（>= 放行，同号重放无妨，旧号丢弃；见 docs/a2ui-app-handoff.md §3）。
            // `ui_trimmed: true` 的降级行不得覆盖本地已有的完整 `uiPayload`；`stage` 合并保留已有完整 `table`。
            if l.uiSid != nil || l.uiPayload != nil || l.uiState != nil || l.uiStage != nil || l.uiTrimmed {
                let incomingTrev = l.trev ?? it.trev
                if incomingTrev >= it.trev {
                    if incomingTrev > it.trev { it.trev = incomingTrev; any = true }
                    if let s = l.uiSid, !s.isEmpty, s != it.uiSid { it.uiSid = s; height = true; any = true }
                    if let k = l.uiKind, !k.isEmpty, k != it.uiKind { it.uiKind = k; any = true }
                    if let st = l.uiState, !st.isEmpty, st != it.uiState { it.uiState = st; height = true; any = true }
                    if let pl = l.uiPlace, !pl.isEmpty, pl != it.uiPlace { it.uiPlace = pl; any = true }
                    if let tpl = l.uiTemplate, !tpl.isEmpty, tpl != it.uiTemplate { it.uiTemplate = tpl; any = true }
                    if !l.uiTrimmed, let p = l.uiPayload, !p.isEmpty, p != it.uiPayload {
                        it.uiPayload = p
                        it.uiTrimmed = nil
                        height = true
                        any = true
                    } else if l.uiTrimmed, (it.uiPayload?.isEmpty ?? true), it.uiTrimmed != true {
                        it.uiTrimmed = true
                        any = true
                    }
                    if let incomingStage = l.uiStage, !incomingStage.isEmpty {
                        let merged = Self.mergeStageJSON(existing: it.uiStage, incoming: incomingStage)
                        if merged != it.uiStage { it.uiStage = merged; any = true }
                    }
                }
            }
            // 回执 / 第一次见到服务端版本：拿到 oseq，从待发尾段移进已确认段（§4.6 规则 4）
            var moved = false
            if it.oseq == nil, let o = l.oseq ?? l.ts.map({ Int($0 * 1000) }) {
                it.oseq = o
                if it.key == nil {
                    it.key = max(o, maxKey + 1)
                    moved = true
                }
                if let t = l.ts {
                    clockSkew = t - Date().timeIntervalSince1970
                    it.ts = t
                }
                // 按住说话那一行本机判过「没有送达 / 没发出去」、服务端却有这一行 ⇒ 其实到了，以服务端为准（12-17）
                let voiceFailed = it.send == .failed && it.id.hasPrefix("ccv-")
                if it.side == .mine, it.send == .pending || it.send == .unconfirmed || voiceFailed {
                    it.send = sendState(l.state) ?? .sent
                    if it.send != .failed || l.state != nil { it.error = nil }   // 服务端给了状态 ⇒ 本机的失败原因作废
                }
                any = true
            }
            guard any else { return [] }
            if it.send != .failed { it.error = nil }   // 错误原因只跟着失败走（服务端版本把失败改掉了就清）
            if it.belowBubbleLines != oldBelow { height = true }   // 气泡底下那几行变了，要重量行高（同 setSend）
            items[l.id] = it
            if moved {
                // 待发行变成已确认：放到已确认段末尾（排序键 ≥ 最大键 ＋ 1）。最老的那条待发行回执时位置不变。
                let old = ids.firstIndex(of: l.id)!
                ids.remove(at: old)
                let pos = firstPendingIndex(excluding: nil)
                ids.insert(l.id, at: pos)
                return pos == old ? [.update(id: l.id, height: height)] : [.reload]
            }
            return [.update(id: l.id, height: height)]
        }
        // 新行
        let hasUI = l.uiSid != nil || l.uiPayload != nil || l.uiStage != nil
        guard let text = l.text, !text.isEmpty || l.atts != nil || hasUI else {
            if hasUI {
                let oseq = l.oseq ?? l.ts.map { Int($0 * 1000) } ?? Int(Date().timeIntervalSince1970 * 1000)
                var it = CCChatItem(id: l.id, side: l.side ?? CCChatItem.side(forID: l.id), text: "",
                                    ts: l.ts ?? Date().timeIntervalSince1970)
                it.turnLog = l.log
                it.source = l.source
                it.spoken = l.spoken
                it.oseq = oseq
                it.key = oseq
                it.trev = l.trev ?? oseq
                it.rrev = l.rrev ?? 0
                it.uiSid = l.uiSid
                it.uiKind = l.uiKind
                it.uiState = l.uiState
                it.uiPlace = l.uiPlace
                it.uiTemplate = l.uiTemplate
                it.uiPayload = l.uiTrimmed ? nil : l.uiPayload
                it.uiStage = l.uiStage
                it.uiTrimmed = l.uiTrimmed ? true : nil
                mergeParked(&it)
                items[l.id] = it
                let at = insertionIndex(key: oseq, id: l.id)
                ids.insert(l.id, at: at)
                return [.insert(id: l.id, index: at)]
            }
            // 只有附属物（表情 / 附件 / 引用）：进待挂
            park(l)
            return []
        }
        let oseq = l.oseq ?? l.ts.map { Int($0 * 1000) } ?? Int(Date().timeIntervalSince1970 * 1000)
        var it = CCChatItem(id: l.id, side: l.side ?? CCChatItem.side(forID: l.id), text: text,
                            ts: l.ts ?? Date().timeIntervalSince1970)
        it.cut = l.cut
        it.atts = l.atts
        it.quote = l.quote
        it.reactions = (l.reactions?.isEmpty ?? true) ? nil : l.reactions
        it.voiceRef = l.voiceRef
        it.turnLog = l.log
        it.source = l.source
        it.spoken = l.spoken
        it.oseq = oseq
        it.key = oseq
        it.trev = l.trev ?? 0
        it.rrev = l.rrev ?? 0
        it.uiSid = l.uiSid
        it.uiKind = l.uiKind
        it.uiState = l.uiState
        it.uiPlace = l.uiPlace
        it.uiTemplate = l.uiTemplate
        it.uiPayload = l.uiTrimmed ? nil : l.uiPayload
        it.uiStage = l.uiStage
        it.uiTrimmed = l.uiTrimmed ? true : nil
        if it.side == .mine, let s = sendState(l.state) {
            it.send = (s == .failed || s == .queued || s == .cancelled) ? s : .none
        }
        mergeParked(&it)
        items[l.id] = it
        let at = insertionIndex(key: oseq, id: l.id)
        ids.insert(l.id, at: at)
        return [.insert(id: l.id, index: at)]
    }

    /// 已确认段里按（键，id）二分找插入位置；永远在待发尾段上面。
    private func insertionIndex(key: Int, id: String) -> Int {
        let end = firstPendingIndex(excluding: nil)
        var lo = 0, hi = end
        while lo < hi {
            let mid = (lo + hi) / 2
            let m = items[ids[mid]]!
            let mk = m.key ?? Int.max
            if mk < key || (mk == key && m.id < id) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func firstPendingIndex(excluding: String?) -> Int {
        for (i, id) in ids.enumerated() where id != excluding {
            if items[id]?.key == nil { return i }
        }
        return ids.count
    }

    // MARK: - 附属物（数据包 `cc.line.react` / `cc.line.atts` / `cc.line.quote`）

    func applyReactions(id: String, _ r: [String], rrev: Int? = nil) {
        apply(CCServerLine(id: id, reactions: r, rrev: rrev))
    }

    func applyAtts(id: String, _ a: [CCAttachMeta]) { apply(CCServerLine(id: id, atts: a)) }
    func applyQuote(id: String, _ q: CCQuoteRef) { apply(CCServerLine(id: id, quote: q)) }
    func applyLog(id: String, _ g: String) { apply(CCServerLine(id: id, log: g)) }

    /// 本机先改表情（点了 / 撤回），RPC 回包再按服务端为准。
    func setReactionsLocally(id: String, _ r: [String]) {
        guard var it = items[id] else { return }
        let new = r.isEmpty ? nil : r
        guard it.reactions != new else { return }
        it.reactions = new
        items[id] = it
        emit([.update(id: id, height: true)])
    }

    private func park(_ l: CCServerLine) {
        var p = parked[l.id] ?? Parked()
        if p.atts == nil { p.atts = l.atts }
        if p.quote == nil { p.quote = l.quote }
        if p.log == nil { p.log = l.log }
        if let r = l.reactions, (l.rrev ?? Int.max) >= p.rrev {
            p.reactions = r
            p.rrev = l.rrev ?? p.rrev
        }
        parked[l.id] = p
        if parked.count > 500 { parked.removeValue(forKey: parked.keys.first!) }
    }

    private func mergeParked(_ it: inout CCChatItem) {
        guard let p = parked.removeValue(forKey: it.id) else { return }
        if it.atts == nil { it.atts = p.atts }
        if it.quote == nil { it.quote = p.quote }
        if it.turnLog == nil { it.turnLog = p.log }
        if let r = p.reactions, p.rrev >= it.rrev {
            it.reactions = r.isEmpty ? nil : r
            it.rrev = p.rrev
        }
    }

    // MARK: - 裁剪与持久化

    /// 裁到 `keep` 行（只裁最老的已确认行）。贴底时 / 退后台时由调用方调。返回裁掉的 id。
    @discardableResult
    func trim() -> [String] {
        guard ids.count > Self.keep else { return [] }
        let drop = Array(ids.prefix(ids.count - Self.keep)).filter { items[$0]?.key != nil }
        guard !drop.isEmpty else { return [] }
        let set = Set(drop)
        ids.removeAll { set.contains($0) }
        for d in drop { items[d] = nil }
        emit(drop.map { .remove(id: $0) })
        return drop
    }

    nonisolated struct Snapshot: Codable, Sendable {
        var v = 1
        var items: [CCChatItem]
        var parked: [String: Parked]
        var headSeq: Int
        var ready: Bool
        var localCounter: Int
        /// 本机删除表（12-17 加；老快照没有这个键，解出来是 nil）。
        var deletedLocal: [String]? = nil
    }

    func snapshot() -> Snapshot {
        Snapshot(items: ids.compactMap { items[$0] }, parked: parked, headSeq: headSeq, ready: ready,
                 localCounter: localCounter, deletedLocal: Array(deletedLocal))
    }

    func restore(_ s: Snapshot) {
        ids = s.items.map(\.id)
        items = Dictionary(s.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        parked = s.parked
        headSeq = s.headSeq
        ready = s.ready
        localCounter = s.localCounter
        deletedLocal = Set(s.deletedLocal ?? [])
        emit([.reload])
    }

    /// 把已有服务端 `oseq` 但排序键 `key` 被滞后推到底部（`key != oseq`）的历史行按服务端 `oseq` 重新归位。
    /// 只动已确认段（`key != nil` 且 `oseq != nil`），待发尾段保持原相对顺序，不丢行、不重复。
    @discardableResult
    func realignToServerOrder() -> Int {
        var fixed = 0
        for id in ids {
            guard var it = items[id], let o = it.oseq, it.key != nil, it.key != o else { continue }
            it.key = o
            items[id] = it
            fixed += 1
        }
        guard fixed > 0 else { return 0 }
        let confirmed = ids.filter { items[$0]?.key != nil }
            .sorted { a, b in
                let ka = items[a]?.key ?? Int.max
                let kb = items[b]?.key ?? Int.max
                return ka != kb ? ka < kb : a < b
            }
        let pending = ids.filter { items[$0]?.key == nil }
        ids = confirmed + pending
        emit([.reload])
        return fixed
    }

    private func emit(_ c: [Change]) {
        guard !c.isEmpty else { return }
        onChange?(c)
    }

    /// 合并同一张 `show` 卡的 `stage` JSON：保留本地已有完整 `table`（当新包 `table_cut == true` 或实时 `cc.ui` 暂缺 `table`），
    /// 并优先采用非空字段。不依赖 `CCLectureStageRules`，保持已有离线单测脚本独立可编。
    nonisolated static func mergeStageJSON(existing: String?, incoming: String) -> String {
        guard let existing, !existing.isEmpty,
              let ed = existing.data(using: .utf8),
              let id = incoming.data(using: .utf8),
              let old = (try? JSONSerialization.jsonObject(with: ed)) as? [String: Any],
              var cur = (try? JSONSerialization.jsonObject(with: id)) as? [String: Any]
        else { return incoming }
        let oldDeck = old["deck"] as? String ?? ""
        let curDeck = cur["deck"] as? String ?? ""
        let oldFid = old["fid"] as? String ?? ""
        let curFid = cur["fid"] as? String ?? ""
        let sameCard = (curDeck.isEmpty || oldDeck.isEmpty || curDeck == oldDeck)
            && (curFid.isEmpty || oldFid.isEmpty || curFid == oldFid)
        if sameCard {
            let incomingCut = (cur["table_cut"] as? Bool) == true
            if (incomingCut || cur["table"] == nil), let oldTable = old["table"] {
                cur["table"] = oldTable
                cur.removeValue(forKey: "table_cut")
            }
            for k in ["deck", "fid", "kind", "title", "section", "caption", "src"] {
                let cv = (cur[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if cv.isEmpty, let ov = old[k] as? String, !ov.isEmpty { cur[k] = ov }
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: cur, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return incoming }
        return s
    }
}


/// 按住说话那一行（`ccv-<clip>`）算不算送达（Chris 12-17 13:54：语音显示发出、服务端根本没收到）。
///
/// **本机字节流发完 ≠ 服务端收到。** 只认服务端的确认：`cc.line.get` 拿到那一行、或者转写回传（服务端收到才会转写）。
/// 服务端带 `voiceack`（流在收 / 在转写时回 pending）才启用「没有送达」；老服务端转写期间也回 gone，分不清，照老规矩落定。
/// **只有服务端明确回 gone、且从发出算起过了 15 秒，才算没有送达**（Chris 12-17 14:55）：pending、问不到、
/// 影子没加载完都只是接着等（界面上不转圈，见 `CCVoiceSendMark`），等太久就先不问了，断线重连 / 回前台时再核对。
/// 误判成「没有送达」代价小：重发用同一个 clip id，服务端按 id 去重（影子里已有就不再交给 bot）。
nonisolated enum CCVoiceDelivery {
    /// 本机发完（字节流写完返回）这么久，服务端还明确说 gone ⇒ 没有送达。
    /// 只看「服务端收到」这一步，跟转写无关：服务端字节流**一开头**到就回 pending（比本机写完还早），
    /// 本机写完 5 秒还是 gone ＝ 流头根本没到。历史日志里没有「App 发完 → 服务端读到」的时刻，统计不出来，
    /// 先按 5 秒（Chris 12-17 14:56）；服务端已开始记录流头延迟，攒够了再按 P99 调（设计稿附录 B r14）。
    static let deadline: TimeInterval = 5
    /// 服务端一直说 pending / 一直问不到：问这么久就先停（不下结论），等下次重连 / 补拉再问
    static let pendingCap: TimeInterval = 180
    /// 老版本留下的「没听到声音」行：这么老、服务端也没有 ⇒ 直接从本机清掉（12-17 07:45 那批）
    static let legacyCleanup: TimeInterval = 600
    static let undeliveredError = "没有送达"
    /// 两次核对之间隔多久（每秒问一次，Chris 12-17 14:56）
    static let pollEvery: TimeInterval = 1

    enum Status: Equatable { case pending, unknown, gone, noAnswer }
    enum Action: Equatable { case waitAgain, undelivered, settle, remove, pauseAsking }

    static func status(_ s: String?) -> Status {
        switch s {
        case "pending": .pending
        case "unknown": .unknown
        case "gone": .gone
        default: .noAnswer
        }
    }

    /// 服务端没给出这一行时怎么办（拿到 line 直接合并，不进这里）。
    /// - `age`：发完（或补发完）到现在多少秒
    /// - `serverAcks`：服务端 caps 有 `voiceack`
    /// - `echoed`：转写已经回传过（＝服务端收到过）
    /// - `rejected`：回传的是「没听到声音 / 没识别出来」
    static func decide(_ status: Status, age: TimeInterval, serverAcks: Bool, echoed: Bool, rejected: Bool) -> Action {
        if echoed {
            // 服务端收到过：等它记进影子；等不到就按本机时间落定。老的「没听到声音」行太老了直接清
            if rejected, status == .gone, age > legacyCleanup { return .remove }
            if status == .pending || status == .unknown { return age < pendingCap ? .waitAgain : .settle }
            return age < deadline ? .waitAgain : .settle
        }
        guard serverAcks else {
            // 老服务端：转写期间也是 gone，没法判 —— 老规矩，等一会儿再落定
            return age < deadline ? .waitAgain : .settle
        }
        switch status {
        case .gone: return age < deadline ? .waitAgain : .undelivered
        case .pending, .unknown, .noAnswer: return age < pendingCap ? .waitAgain : .pauseAsking
        }
    }
}


/// 按住说话那条气泡左边挂什么（Chris 12-21 00:07：「发出去以后前面在那转圈圈到底干啥？…感觉一直没发出去。
/// 发出去就发出去，不要转圈圈」）。
///
/// 原来：字节流发完、气泡上屏后行状态是 `.pending`，要等 `cc.line.get` 拿到服务端那一行才变已发出 ——
/// 而服务端是**转写完才记那一行**，所以等转写的这几秒一直转圈。
/// 现在：**字节流发完就当已发出，什么都不挂**；后台照旧跟服务端核对（`CCVoiceDelivery`），
/// 真判出没有送达再亮重发键。转写回来正文静静地出现在气泡里，等的时候不放占位。
///
/// 气泡要等字节流发完才上屏，所以「上传中」只剩一种：点重发以后的补发。补发通常零点几秒，
/// **超过 `slowAfter` 还没发完才挂一个不动的小时钟**，不转圈；补发失败照旧回到重发键。
nonisolated enum CCVoiceSendMark {
    enum Mark: Equatable {
        /// 什么都不挂（已发出 / 核对中 / 补发刚开始）
        case none
        /// 补发超过 `slowAfter` 还没完：不动的小时钟
        case slow
        /// 没发出去：重发键
        case retry
        /// 在 bot 那边排队：可取消的小时钟（跟打字那条一样）
        case queued
    }

    /// 补发多久没完才挂小时钟。
    static let slowAfter: TimeInterval = 1

    /// - `clipSent`：本机这段算不算发出去了（`CCVoiceClips.Clip.sent`，判没有送达时会改回 false）
    /// - `resendingFor`：正在补发的话，已经补发了多少秒；没在补发 ＝ nil
    /// - `send`：这一行在仓库里的状态（老聊天页没有仓库，传 `.none`）
    static func mark(clipSent: Bool, resendingFor: TimeInterval?, send: CCChatItem.Send) -> Mark {
        if let t = resendingFor { return t >= slowAfter ? .slow : .none }
        guard clipSent else { return .retry }
        return send == .queued ? .queued : .none
    }

    /// 补发已经 `elapsed` 秒，还要等多久才该亮小时钟（0 ＝ 现在就该亮）。
    static func slowDelay(elapsed: TimeInterval) -> TimeInterval { max(0, slowAfter - max(0, elapsed)) }
}


extension CCChatItem {
    /// 气泡底下会多出来的那几行（行高跟着变）：已取消那行、删除入口、红字失败原因。
    /// 只换气泡旁边的转圈 / 小时钟不算（不改行高）。跟 `ChatView` 的 `failReason` / `localDelete` 同一套判据。
    nonisolated var belowBubbleLines: [String] {
        var out: [String] = []
        if side == .mine, send == .cancelled { out.append("cancelled") }
        if side == .mine, send == .failed, let e = error, e != CCVoiceDelivery.undeliveredError, !id.hasPrefix("ccv-") { out.append("why:" + e) }
        if let l = Self.localDeleteLabel(self) { out.append(l) }
        return out
    }

    /// 删除入口那行小字（纯函数，便于测试）。见 `CCChatFeed.localDeleteLabel`。
    nonisolated static func localDeleteLabel(_ it: CCChatItem) -> String? {
        guard it.side == .mine, it.send == .failed else { return nil }
        if it.id.hasPrefix("ccv-"), it.error == nil {
            // 服务端记的 rejected（没人声 / 转写失败）：发到了，只是没听清
            return it.text.contains("没识别") ? "没识别出来 · 删除" : "没听到声音 · 删除"
        }
        return "没有送达 · 删除"
    }
}


/// Mac 列表（SwiftUI）的一行：**把这一行的值本身放进 ForEach 的数据里**（Chris 12-17 15:46）。
/// 原来 ForEach 的数据只有（下标, id），行内容在闭包里现取仓库 —— 只改了状态（已取消 / 排队中 / 已发出）时
/// 数据没变，SwiftUI 可能沿用旧的那一行不重画：取消、重发服务端都成功了，Mac 上半天不变、点了像没反应。
nonisolated struct CCChatDisplayRow: Equatable, Identifiable, Sendable {
    var item: CCChatItem
    var showTime: Bool
    var id: String { item.id }
}

extension CCChatStore {
    /// 时间行规则：第一行、或者跟上一行隔了 5 分钟以上。
    static let timeGap: Double = 300

    /// 列表要显示的行。讲课投屏时服务端把同一张图发两份：投屏卡（`show`）里一份，普通附件（`ccf-` 行）一份给认不出
    /// `cc-file://` 的端兜底（`docs/a2ui-app-handoff.md` §13）。卡里已经画了，附件那一行就不再显示；仓库里照样留着。
    func shownIDs(stageOnly: Bool = false) -> [String] {
        var projected = Set<String>()
        for it in items.values where it.uiTemplate == "show" {
            guard let p = it.uiPayload else { continue }
            // 一张卡的内容几 KB，扫一遍不便宜；内容没变就用上次的
            if let c = projectedFiles[it.id], c.payload == p {
                projected.formUnion(c.files)
            } else {
                let f = Self.fileIDs(inPayload: p)
                projectedFiles[it.id] = (p, f)
                projected.formUnion(f)
            }
        }
        guard stageOnly || !projected.isEmpty else { return ids }
        return ids.filter { id in
            if stageOnly, items[id]?.isShownInLectureStage != true { return false }
            guard !projected.isEmpty, id.hasPrefix("ccf-"), let atts = items[id]?.atts, !atts.isEmpty else { return true }
            return !atts.allSatisfy { projected.contains($0.id) }
        }
    }

    /// 卡片消息里引用了哪些附件。`JSONSerialization` 会把 `/` 写成 `\/`，两种写法都认。
    static func fileIDs(inPayload payload: String) -> Set<String> {
        var out = Set<String>()
        for part in payload.components(separatedBy: "cc-file:").dropFirst() {
            let id = part.drop { $0 == "/" || $0 == "\\" }.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            if !id.isEmpty { out.insert(String(id)) }
        }
        return out
    }

    func displayRows(stageOnly: Bool = false) -> [CCChatDisplayRow] {
        var out: [CCChatDisplayRow] = []
        out.reserveCapacity(ids.count)
        var prev: CCChatItem?
        for id in shownIDs(stageOnly: stageOnly) {
            guard let it = item(id) else { continue }
            out.append(CCChatDisplayRow(item: it, showTime: prev == nil || it.ts - (prev?.ts ?? 0) > Self.timeGap))
            prev = it
        }
        return out
    }
}
