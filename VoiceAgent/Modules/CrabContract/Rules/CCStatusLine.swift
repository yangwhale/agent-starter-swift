import Foundation

/// 聊天页底部那行小灰字的数据 —— 服务端参与者属性 `cc.status`。
/// **只依赖 Foundation，离线可测**（`Tests/CCStatusLineTests.swift`）。
///
/// Chris 2026-12-13：内容同飞书进度卡片底部那行
///
///     ⏱ 45s · 📊 ctx 74% · 🔄 T40 · 👷 CC · 🧠 Opus 5.5
///
/// 耗时只在 bot 处理中时显示，不处理时只显示 ctx · 轮次 · worker · 模型。
///
/// ## 服务端只给原料，字在这里拼
///
/// 服务端（CloseCrab `core/app_status.py`）发的是
/// `{"busy": true, "started_at": 1765600000.0, "ctx_pct": 74, "turns": 40, "worker": "CC", "model": "Opus 5.5"}`。
/// **耗时不在里面** —— 给的是这一轮开始的 epoch 秒，App 本地每秒算；服务端每秒改一次属性等于拿信令刷屏。
/// 字段表在 CloseCrab `docs/livekit-cross-end-contract.md`（参与者属性那张表）。
///
/// ## 解码宽松
///
/// 每个字段都可缺（`decodeIfPresent`），`ctx_pct` / `turns` 是小数也认 —— 服务端哪天多发 / 少发一个键，
/// 不该让整行消失。只有**整段不是 JSON 对象**才算解不出来（返回 nil，调用方保持上一份）。
/// 老服务端根本没有这个键 ⇒ 永远是 nil ⇒ 整行不显示，不报错。
nonisolated struct CCStatusLine: Equatable, Sendable, Decodable {
    /// 参与者属性的键。被 `CCBotStatus` 的 delegate 回调（nonisolated）读，所以要标 nonisolated（见 `CCBotAttr` 那段）。
    nonisolated static let attr = "cc.status"

    var busy = false
    /// 这一轮开始的 epoch 秒。不忙时 nil。
    var startedAt: Double?
    var ctxPct = 0
    var turns = 0
    /// worker 简称（CC / OC / KL / GM / JS / AG），服务端缩好的。
    var worker = ""
    /// 模型简称（Opus 5.5 / G31P …），服务端缩好的。
    var model = ""

    init(busy: Bool = false, startedAt: Double? = nil, ctxPct: Int = 0, turns: Int = 0,
         worker: String = "", model: String = "") {
        self.busy = busy
        self.startedAt = startedAt
        self.ctxPct = ctxPct
        self.turns = turns
        self.worker = worker
        self.model = model
    }

    private enum K: String, CodingKey {
        case busy, worker, model, turns
        case startedAt = "started_at"
        case ctxPct = "ctx_pct"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        busy = (try? c.decodeIfPresent(Bool.self, forKey: .busy)) ?? false
        startedAt = try? c.decodeIfPresent(Double.self, forKey: .startedAt)
        ctxPct = Self.int(c, .ctxPct)
        turns = Self.int(c, .turns)
        worker = (try? c.decodeIfPresent(String.self, forKey: .worker)) ?? ""
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? ""
    }

    /// 整数或小数都认（小数四舍五入），缺了 / 类型不对给 0。
    private static func int(_ c: KeyedDecodingContainer<K>, _ k: K) -> Int {
        if let v = try? c.decodeIfPresent(Int.self, forKey: k) { return v }
        if let d = try? c.decodeIfPresent(Double.self, forKey: k), d.isFinite { return Int(d.rounded()) }
        return 0
    }

    /// 属性原文 → 一份。不是 JSON 对象返回 nil。
    static func parse(_ raw: String) -> CCStatusLine? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CCStatusLine.self, from: data)
    }

    /// 这一轮跑了多少秒。不忙 / 没给开始时刻 ⇒ nil。
    /// 手机时钟比服务端慢一点会算出负数 —— 按 0 算（显示「刚开始」），不显示负的。
    func elapsed(now: Date) -> Double? {
        guard busy, let t0 = startedAt else { return nil }
        return max(0, now.timeIntervalSince1970 - t0)
    }

    /// 「刚开始」「45s」—— 跟飞书卡片同一个写法（`f"{elapsed:.0f}s" if elapsed >= 1 else "刚开始"`）。
    static func elapsedText(_ seconds: Double) -> String {
        seconds >= 1 ? "\(Int(seconds.rounded()))s" : "刚开始"
    }

    /// 整行字。忙：`⏱ 45s · 📊 ctx 74% · 🔄 T40 · 👷 CC · 🧠 Opus 5.5`；不忙去掉 ⏱ 那段。
    /// worker / 模型空串就不写那一段（飞书也是）。
    func text(now: Date) -> String {
        var parts: [String] = []
        if let s = elapsed(now: now) { parts.append("⏱ " + Self.elapsedText(s)) }
        parts.append("📊 ctx \(ctxPct)%")
        parts.append("🔄 T\(turns)")
        if !worker.isEmpty { parts.append("👷 " + worker) }
        if !model.isEmpty { parts.append("🧠 " + model) }
        return parts.joined(separator: " · ")
    }

    // MARK: - 手机：放不放得进底部安全区

    /// 手机上这行字放在输入栏下面、底部安全区的**上半截**（下半截是 home 指示条）。
    /// 安全区小于这个数就不显示：
    ///
    /// - 全面屏 iPhone 竖屏底部安全区 34pt → 上半截 17pt，11pt 字（行高约 13pt）放得下，
    ///   home 指示条贴在安全区最底下那一截（约 5pt 高、离底边约 8pt —— 这组数是估的，没有官方数字，
    ///   **要实机看一眼有没有碰到**），上半截碰不到。
    /// - 有 Home 键的 iPhone（SE 等）安全区是 0：**不显示**。那种机型屏幕本来就矮，
    ///   为一行状态字在输入栏下面再垫一条，等于把聊天区再压矮一截；而且没有「本来就空着」的地方可用 ——
    ///   这行字的前提就是借用 home 指示条上方那块闲置空白。
    /// - iPad 窄窗口（分屏 / 侧拉走手机布局）安全区约 20pt → 上半截 10pt 放不下 11pt 字，同样不显示。
    nonisolated static let minSafeAreaInset: Double = 28

    static func fitsInSafeArea(bottomInset: Double) -> Bool {
        bottomInset >= minSafeAreaInset
    }
}
