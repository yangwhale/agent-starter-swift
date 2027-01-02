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
    /// 消息和回应共用 Unicode；展示名只用于选择器，不写入历史。
    static let catalog: [(emoji: String, name: String)] = [
        ("👍", "赞"), ("✅", "同意"), ("❤️", "爱心"), ("😂", "笑哭"),
        ("🎉", "庆祝"), ("❓", "疑问"), ("❌", "不对"), ("😏", "机智"),
        ("😎", "得意"), ("🤦", "捂脸"), ("🤭", "偷笑"), ("🍉", "吃瓜"),
        ("🐶", "旺柴"), ("🤔", "思考"), ("👌", "OK"), ("👏", "鼓掌"),
        ("🙏", "合十"), ("🔥", "火"), ("💯", "满分"), ("👀", "围观"),
        ("😅", "尴尬"), ("😮", "惊讶"), ("😢", "流泪"), ("👎", "踩"),
        ("💪", "加油"), ("🙂", "微笑"), ("😁", "呲牙"), ("😆", "大笑"),
        ("🤣", "笑倒"), ("😊", "害羞"), ("😉", "眨眼"), ("😜", "调皮"),
        ("😝", "吐舌"), ("🥰", "喜欢"), ("😍", "色"), ("😘", "飞吻"),
        ("😚", "亲亲"), ("🤗", "拥抱"), ("🫡", "敬礼"), ("🤫", "嘘"),
        ("😇", "无辜"), ("🤓", "学霸"), ("🤑", "发财"), ("🥳", "派对"),
        ("🤩", "崇拜"), ("😋", "美味"), ("🤤", "流口水"), ("😌", "愉快"),
        ("🙄", "翻白眼"), ("😑", "无语"), ("😐", "发呆"), ("😶", "闭嘴"),
        ("😳", "脸红"), ("😬", "呲牙咧嘴"), ("🥺", "可怜"), ("😔", "失落"),
        ("😞", "难过"), ("😭", "大哭"), ("😤", "哼"), ("😠", "生气"),
        ("😡", "发怒"), ("🤯", "炸裂"), ("😱", "惊恐"), ("😨", "害怕"),
        ("😓", "冷汗"), ("😰", "紧张"), ("😵", "晕"), ("😷", "口罩"),
        ("🤢", "恶心"), ("🤮", "吐"), ("🤧", "感冒"), ("😴", "睡觉"),
        ("😪", "困"), ("🥱", "哈欠"), ("🤷", "摊手"), ("🤡", "小丑"),
        ("💀", "骷髅"), ("👋", "再见"), ("🤝", "握手"), ("🤜", "碰拳"),
        ("✌️", "胜利"), ("🫰", "比心"), ("🙌", "击掌"), ("✋", "举手"),
        ("☝️", "稍等"), ("💔", "心碎"), ("💋", "唇印"), ("🌹", "玫瑰"),
        ("☀️", "太阳"), ("🌙", "月亮"), ("🍋", "柠檬"), ("☕", "咖啡"),
        ("🍺", "啤酒"), ("🧋", "奶茶"), ("🎂", "蛋糕"), ("🎁", "礼物"),
        ("🧧", "红包"), ("🏆", "奖杯"), ("💣", "炸弹"), ("🎆", "烟花"),
        ("🎵", "音乐"), ("🏀", "篮球"), ("⚽", "足球"),
    ]

    static let more = catalog.dropFirst(common.count).map { $0.emoji }
    private static let byKey = Dictionary(uniqueKeysWithValues: catalog.map {
        ($0.emoji.replacingOccurrences(of: "\u{FE0F}", with: ""), $0.emoji)
    })

    static func canonical(_ e: String) -> String? {
        byKey[e.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{FE0F}", with: "")]
    }

    static func insertionRange(_ selection: NSRange?, in text: String) -> NSRange {
        if let selection, selection.location != NSNotFound, selection.location >= 0, selection.length >= 0,
           selection.location <= text.utf16.count, selection.length <= text.utf16.count - selection.location {
            let start = String.Index(utf16Offset: selection.location, in: text)
            let end = String.Index(utf16Offset: selection.location + selection.length, in: text)
            // Darwin 上 `Range(NSRange, in:)` 会放行代理对和 ZWJ 序列内部的 UTF-16 偏移，须用 `samePosition(in:)` 核对字素边界。
            if start.samePosition(in: text) != nil, end.samePosition(in: text) != nil {
                return selection
            }
        }
        return NSRange(location: text.utf16.count, length: 0)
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

    // 12-16 晚删掉「按 hint（正文开头）找本机那一行」（G2，设计稿 app-chat-pipeline §0.1）：
    // 本机打字改走 `cc.post` 以后本机行 id ＝ 服务端 id，bot 回点的表情只按 id 挂。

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
    /// 展开后网格几列。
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
