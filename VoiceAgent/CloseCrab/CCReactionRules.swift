import Foundation

/// 「表情回应」的纯逻辑（第一期 + 12-16 第二期）（2026-12-16，Chris 14:42 / 14:46「最小可用」；设计见 docs/quote-design.md §13）。
///
/// 只给 bot 的回复点表情（`ccr-` / `ccm-` / `ccf-`），一人可以点多个不同的，再点一下撤回。跟服务端逐字对齐
/// （CloseCrab `voice/app_react.py`）：
///   - RPC `cc.react` `{v:1, id, emoji, on}` → `{ok, id, reactions:{emoji: ts}}`
///   - 数据包 `cc.line.react` `{v:1, id, reactions}`：整份状态，发给房间里所有 App（包括点的那台）
///   - 影子行可缺字段 `reactions`（`cc.history` 补拉带回来）
/// 本地记在聊天记录那一行上（`CCChatHistory.Line.reactions`），按点的先后排。
nonisolated enum CCReactionRules {
    static let rpcMethod = "cc.react"
    static let lineTopic = "cc.line.react"

    /// 表情浮条一排的 7 个（§13.7，第二期）。✅ 从网格提上来排在 👍 后面：这一排正好是「点了 bot 会响应」的 7 个
    /// （服务端 `core/reactions.APP_TRIGGER`：👍 ✅ 认可、❌ 否决、❓ 要解释、❤️ 😂 🎉 情绪），网格里的只记录。
    static let common = ["👍", "✅", "❤️", "😂", "🎉", "❓", "❌"]
    /// 浮条点「+」展开的网格里的 12 个（✅ 挪走后补 💪，保持 6 × 2）。两张表合起来就是服务端白名单（`app_react.ALLOWED`）。
    static let more = ["🤔", "👌", "👏", "🙏", "🔥", "💯", "👀", "😅", "😮", "😢", "👎", "💪"]

    /// 白名单里的写法（`❤` / `❤️` 都认成 `❤️`）；不认识 ⇒ nil。
    static func canonical(_ e: String) -> String? {
        let bare = e.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{FE0F}", with: "")
        return (common + more).first { $0.replacingOccurrences(of: "\u{FE0F}", with: "") == bare }
    }

    /// 能不能点：只有 bot 的回复 / bot 发的文件（服务端影子 side=bot 的那三种前缀）。
    static func canReact(lineID: String) -> Bool {
        lineID.hasPrefix("ccr-") || lineID.hasPrefix("ccm-") || lineID.hasPrefix("ccf-")
    }

    /// 点一下以后：没点过 ⇒ 加在最后、`on = true`；点过 ⇒ 去掉、`on = false`（撤回）。
    static func toggled(_ current: [String], _ emoji: String) -> (list: [String], on: Bool) {
        if current.contains(emoji) { return (current.filter { $0 != emoji }, false) }
        return (current + [emoji], true)
    }

    static func request(id: String, emoji: String, on: Bool) -> String {
        let obj: [String: Any] = ["v": 1, "id": id, "emoji": emoji, "on": on]
        guard let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    /// `{emoji: ts}` → 按 ts 排好的表情（不认识的丢掉）。不是字典 ⇒ nil（＝ 不知道，别冲掉本地的）。
    static func parse(_ any: Any?) -> [String]? {
        guard let d = any as? [String: Any] else { return nil }
        return d.compactMap { k, v -> (String, Double)? in
            // 不判「是不是布尔」：NSNumber 的 0 / 1 会被当成 Bool（ts 1.0 就误杀）；服务端只发数字
            guard let e = canonical(k), let n = v as? NSNumber else { return nil }
            return (e, n.doubleValue)
        }
        .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
        .map(\.0)
    }

    /// 数据包 `cc.line.react` 解出来的一包。
    struct LinePacket: Equatable, Sendable {
        let id: String
        let reactions: [String]
        /// true ＝ bot 给「我」那一行点的（第二期，服务端带 `"by":"bot"`）；false ＝ bot 回复上「我」点的。
        var byBot: Bool = false
        /// bot 点的那行正文开头（≤ 40 字）：本机打的字是 SDK 起的 UUID、对不上服务端 `cca-<流 id>`，按它找本机那一行。
        var hint: String? = nil
    }

    /// 数据包 `cc.line.react` → 一包。看不懂 ⇒ nil。
    static func parseLine(_ data: Data) -> LinePacket? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (o["v"] as? NSNumber)?.intValue ?? 1 == 1,
              let id = o["id"] as? String, !id.isEmpty,
              let r = parse(o["reactions"]) else { return nil }
        let hint = (o["hint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return LinePacket(id: id, reactions: r, byBot: o["by"] as? String == "bot",
                          hint: (hint?.isEmpty ?? true) ? nil : hint)
    }

    // MARK: - bot 给「我」的消息点的表情（12-16 第二期，§13.7）

    /// 「我」这一侧的一行：本机打的字（SDK UUID）、飞书同步来的 `ccu-`、另一台设备的 `cca-` / `ccv-`、本机语音 `ccv-<clip>`。
    struct MineRow: Equatable {
        let id: String
        let text: String
    }

    /// bot 点的那行在本机叫什么 id：本机有同 id 的就是它；`cca-` 对不上（本机打的字是 UUID）就按 `hint`
    /// 找「我」这一侧**最新**一条正文以它开头的；都找不到 ⇒ 原 id（补拉回来那行就叫这个）。`rows` 按时间从旧到新。
    static func resolveMine(id: String, hint: String?, rows: [MineRow]) -> String {
        if rows.contains(where: { $0.id == id }) { return id }
        guard id.hasPrefix("cca-"), let h = hint, !h.isEmpty else { return id }
        return rows.last(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(h) })?.id ?? id
    }

    // MARK: - 胶囊（12-16 第二期，§13.7：照飞书 / 微信，浅灰底、表情居中、人数在右）

    /// 胶囊高、表情字号、左右内边距、表情和数字的间距（pt）。表情放进 `pillEmojiBox` 见方的框里居中，
    /// 不靠字形自己的基线（emoji 字形下沉、左右留白不等，直接 padding 会偏）。
    static let pillHeight: Double = 24
    static let pillEmojiSize: Double = 15
    static let pillEmojiBox: Double = 18
    static let pillPadH: Double = 7
    static let pillCountGap: Double = 3

    /// 表情字形放进见方框里以后，竖直方向再挪多少（pt，正数往下）。字形自己的基线偏差按字号成比例，
    /// 先取 0（框居中已经去掉了行框下行部那截空）；真机截图量出偏差再填比例（§13.7 检查点）。
    static let emojiNudgeRatio: Double = 0
    static func emojiNudgeY(size: Double) -> Double { (size * emojiNudgeRatio * 2).rounded() / 2 }

    /// 浮条上「已点」那个圈的直径（比格子小一圈，四周留白一样）。
    static func barSelectedDiameter(cell: Double = barCell) -> Double { cell - 6 }

    /// 胶囊右边写不写数字：只有一个人点（现在只有你自己 / bot）不写，两个以上才写（照飞书：单人显示头像，这里不画头像）。
    static func pillCount(_ n: Int) -> String? { n > 1 ? "\(n)" : nil }

    /// 胶囊宽：左右内边距 ＋ 表情框 ＋（有数字时）间距 ＋ 数字宽。`digitWidth` 由界面量好传进来。
    static func pillWidth(count: Int, digitWidth: Double = 7) -> Double {
        let n = pillCount(count).map { Double($0.count) * digitWidth + pillCountGap } ?? 0
        return 2 * pillPadH + pillEmojiBox + n
    }

    /// RPC 回包 → 服务端为准的整份表情；`ok` 不是 true / 看不懂 ⇒ nil（调用方退回点之前的样子）。
    static func parseReply(_ s: String) -> [String]? {
        guard let d = s.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              o["ok"] as? Bool == true else { return nil }
        return parse(o["reactions"] ?? [String: Any]())
    }

    // MARK: - 横排表情浮条（12-16 第二期，§13.6）

    /// 浮条上一个表情格的边长、格间距、浮条内边距（pt）。
    static let barCell: Double = 40
    static let barGap: Double = 2
    static let barPad: Double = 6
    /// 展开后网格几列（12 个 ⇒ 两整行）。
    static let gridColumns = 6

    /// 浮条宽：一排 7 个 ＋ 最右的「+」，正好放下；容器太窄（iPhone SE 竖屏的窄聊天区）就收到容器减两边边距，格子跟着挤。
    static func barWidth(container: Double, margin: Double = 8) -> Double {
        let n = Double(common.count + 1)
        let natural = n * barCell + (n - 1) * barGap + 2 * barPad
        return max(0, min(natural, container - 2 * margin))
    }

    /// 浮条上这个表情是不是「已点」（画选中态；再点一下 ＝ 撤回）。写法不同（❤ / ❤️）也认。
    static func isOn(_ emoji: String, reacted: [String]) -> Bool {
        guard let e = canonical(emoji) else { return false }
        return reacted.contains { canonical($0) == e }
    }

    /// 浮条格子的读屏文字：没点过「回应 👍」，点过「撤回 👍」。
    static func barLabel(_ emoji: String, on: Bool) -> String { (on ? "撤回 " : "回应 ") + emoji }

    /// 读屏念的那句。
    static func accessibilityLabel(_ e: String) -> String { "表情回应 \(e)，点一下撤回" }

    /// bot 给「我」的消息点的那个胶囊的读屏文字（只能看，不能点）。
    static func botAccessibilityLabel(_ e: String, botName: String) -> String { "\(botName) 回应了 \(e)" }
}
