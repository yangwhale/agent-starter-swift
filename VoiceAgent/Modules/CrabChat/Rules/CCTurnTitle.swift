import Foundation

// 步骤页 / sidebar 步骤 tab / iPhone 导航栏的标题：「这一轮在干什么」＋ 开始时刻 —— 2026-12-14 晚。
//
// Chris 21:55：「一直不太理解你这个页面上面放的这个什么这一轮一步、这一轮两步，这有什么用呢？看不出任何信息。」
// 原来标题是「这一轮 · N 步」/「第 N 轮 · N 步」，步数跟下面信息卡片重复，「这一轮」三个字什么也没说。
// 现在标题是从这一轮用户说的话里提炼的一句短话（页面约 16 个汉字、tab 约 9 个），右边是开始时刻；
// 步数只留在信息卡片里，完整原话还在「任务」那一行。
//
// 12-14 晚起服务端每轮调 Haiku 生成一个 4–10 字的概括式标题（`title`，「装 App 73992c3」），有就用它（`pick`）；
// 下面的截断规则只在没有时兜底（老服务端、模型还没回来、生成失败）。
//
// 提炼规则（`short`）：
//   1. 认出两种「不是人说的话」：CLI 注入的 `<task-notification>`、或者这一轮已经结束却没有任务 ⇒「后台汇报」；
//      `[系统事件]` 自重启续接留言 ⇒「重启后续接」。还没结束、任务还没到 ⇒「这一轮」（占位，任务一到就换）。
//   2. 去掉通道标记（`[channel: …]` `[当前时间: …]` `[from: …]` `[来自 …]`，同 `CCTurnSteps.pureTask`，
//      服务端 a4d84eb 起已经去过，这里兜老服务端）、inbox 合并包装（`[本轮有 N 件任务…]`、`【1/2 · 来自 x】`）、
//      `[系统事件]`；附件标记换成「[图片]」「[文件] 名」（`CCChatText.attachments`）。
//      inbox 的 `[from: Inbox · tommy]` 记下发件人，正文不是以它开头时标题前面加「tommy：」。
//   3. 取第一行非空的，再取第一句（。！？!?；; 和英文句点后跟空格）；去掉开头的 markdown 标记和
//      语音转写里一两个字的口头语（「啊,」「好,」「来,」）。
//   4. 按显示宽度截断（中文两格），超了加「…」；英文尽量断在空格上。
nonisolated enum CCTurnTitle {
    /// 页面标题（iPhone 导航栏、Mac / iPad 步骤页顶上）：约 16 个汉字。
    static let pageColumns = 32
    /// sidebar 步骤 tab 上：约 9 个汉字。
    static let tabColumns = 18

    static let background = "后台汇报"
    static let restart = "重启后续接"
    static let placeholder = "这一轮"

    /// 服务端给的概括式短标题（`cc.bot.state.title` / `cc.turn.steps.title`）最多多宽：服务端自己卡在 26 格，
    /// 这里只防一手异常长的（老服务端不会给、新服务端不该给）。tab 上**不再按 `tabColumns` 截** —— 它本来就够短。
    static let serverColumns = 26

    /// 标题：服务端给了概括式短标题（Haiku 生成，「装 App 73992c3」）就用它；没给（老服务端、模型还没回来、
    /// 生成失败）用 `short` 的截断规则兜底。12-14 晚，Chris 22:07：「这标题也不够短呢」。
    static func pick(title: String?, task: String, settled: Bool, columns: Int = pageColumns) -> String {
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return clip(t, columns: max(columns, serverColumns)) }
        return short(task: task, settled: settled, columns: columns)
    }

    /// 这一轮的短标题（截断规则，服务端没给概括式标题时的兜底）。
    /// - task: 这一轮的任务（用户那句话，可能带标记）。
    /// - settled: 任务已经是定论了（这一轮结束了 / 拿到服务端完整版了）—— 这时还没有任务才算「后台汇报」。
    static func short(task: String, settled: Bool, columns: Int = pageColumns) -> String {
        if task.contains("<task-notification") { return background }
        if task.contains("[系统事件]"), task.contains("触发了重启") { return clip(restart, columns: columns) }
        let sender = inboxSender(task)
        let body = firstSentence(clean(task))
        guard !body.isEmpty else { return settled ? background : placeholder }
        var text = body
        if let s = sender, !text.hasPrefix(s) { text = "\(s)：\(text)" }
        return clip(text, columns: columns)
    }

    // MARK: - 去包装

    /// `[from: Inbox · tommy]` ⇒ tommy。
    static func inboxSender(_ s: String) -> String? {
        guard let m = s.firstMatch(of: #/\[from:\s*Inbox\s*·\s*([^\]\n]+?)\s*\]/#) else { return nil }
        let name = String(m.1).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// 去掉通道标记、inbox 合并包装、系统事件标记，附件标记换成占位。
    static func clean(_ s: String) -> String {
        var t = CCTurnSteps.pureTask(s)
        t = t.replacing(#/\[本轮有[^\]\n]*\]/#, with: "")
        t = t.replacing(#/【\d+/\d+\s*·\s*来自[^】\n]*】/#, with: "")
        t = t.replacing(#/\[系统事件\]\s*/#, with: "")
        t = CCChatText.attachments(t)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 第一行非空的里的第一句，去掉开头的 markdown 标记和一两个字的口头语。
    static func firstSentence(_ s: String) -> String {
        guard let line = s.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .map(stripMarkdown)
            .first(where: { !$0.isEmpty }) else { return "" }
        let it = Array(stripFiller(line))
        var out = ""
        var i = 0
        while i < it.count {
            let ch = it[i]
            if "。！？!?；;".contains(ch) { break }
            // 英文句点：后面是空格或者到头才算一句结束（「v1.2」「a.b」不算）
            if ch == ".", i + 1 == it.count || it[i + 1] == " " { break }
            out.append(ch)
            i += 1
        }
        let t = out.trimmingCharacters(in: .whitespaces)
        // 第一句全是标点（比如「？？」）就退回整行
        return t.isEmpty ? line : t
    }

    private static func stripMarkdown(_ s: String) -> String {
        s.replacing(#/^(?:#{1,6}\s+|>\s*|[-*+•]\s+|\d+[.)]\s+)+/#, with: "")
            .replacing("**", with: "")
            .replacing("`", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    /// 「啊,」「好，」「来, 」这种开头的口头语（逗号前最多两个字、后面还有正文）去掉。
    private static func stripFiller(_ s: String) -> String {
        guard let m = s.firstMatch(of: #/^(\p{Han}{1,2})[,，、]\s*/#), m.range.upperBound < s.endIndex,
              fillers.contains(String(m.1)) else { return s }
        return String(s[m.range.upperBound...])
    }

    static let fillers: Set<String> = ["啊", "嗯", "哦", "噢", "呃", "额", "哎", "唉", "诶", "好", "来", "那", "对", "行",
                                       "好的", "那个", "然后", "就是", "所以", "对了", "另外", "嗯嗯", "好吧"]

    // MARK: - 截断

    /// 按显示宽度截断（中文两格），超了留「…」；断在英文单词中间时退到前一个空格（不退超过 10 格）。
    static func clip(_ s: String, columns: Int) -> String {
        let collapsed = s.replacing(#/\s+/#, with: " ")
        guard CCTermLines.width(collapsed) > columns else { return collapsed }
        var out: [Character] = []
        var w = 0
        let chars = Array(collapsed)
        for ch in chars {
            let cw = CCTermLines.width(ch)
            if w + cw > columns - 1 { break }
            out.append(ch)
            w += cw
        }
        // 断在一个英文单词中间：退到前一个空格
        if let last = out.last, isWordChar(last), chars.count > out.count, isWordChar(chars[out.count]),
           let sp = out.lastIndex(of: " "), out.count - sp <= 10, sp > 0 {
            out.removeSubrange(sp...)
        }
        while out.last == " " || out.last.map({ ",，、:：".contains($0) }) == true { out.removeLast() }
        return String(out) + "…"
    }

    private static func isWordChar(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }

    // MARK: - 开始时刻

    /// 「21:51」；昨天的「昨天 21:51」；今年更早的「12-13 21:51」；更早的年份「2025-12-13 21:51」。
    /// 时间在未来（手机时钟慢）按今天算。日历 / 时区由调用方给（App 里用系统当前的）。
    static func startText(_ start: Date, now: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: start)
        let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        if calendar.isDate(start, inSameDayAs: now) || start > now { return hm }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(start, inSameDayAs: y) {
            return "昨天 \(hm)"
        }
        let md = String(format: "%02d-%02d", c.month ?? 0, c.day ?? 0)
        if calendar.component(.year, from: now) == c.year { return "\(md) \(hm)" }
        return "\(c.year ?? 0)-\(md) \(hm)"
    }
}
