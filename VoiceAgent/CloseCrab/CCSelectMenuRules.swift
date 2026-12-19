import Foundation

/// 气泡里「长按 = 全选 + 系统选择菜单」的纯逻辑（12-16 三次返工，照飞书；设计见 docs/quote-design.md §12）。
///
/// Chris 12-16 12:37 原话：「长按就做成跟飞书一模一样的：Select all，就是把那条消息的所有内容都选中，
/// 然后弹出一个选择的框框……你拖拽那个选择范围的时候，弹出的按钮里引用就消失了，变成复制。」
///
/// 所以菜单只看一件事：**选区是不是整条**。
///   - 整条 ⇒ 引用 · 拷贝（「引用」打头，照飞书「回复」打头）；
///   - 一段 ⇒ 只有拷贝（「引用」只针对整条消息，选一段不能引）；
///   - 没选 ⇒ 不出菜单。
/// 系统自带的「查询」「翻译」「共享」由调用处接在后面，不归这里管。
///
/// 「整条」按显示出来的字算（markdown 的 `**` 已经去掉、行首「- 」已经换成圆点），
/// 首尾的空白不算：选区盖住了第一个非空白字到最后一个非空白字，就是整条。
/// 区间一律是 UTF-16 下标（`NSRange`，跟 `UITextView.selectedRange` / `NSTextView.selectedRange()` 同一套）。
nonisolated enum CCSelectMenuRules {
    enum Item: Equatable {
        case quote
        /// 「表情回应」（2026-12-16，§13）：只有整条、bot 回复、服务端支持时才有。
        /// 第二期起是普通动作：点了菜单收起、在气泡上方弹横排表情浮条（§13.6），不再是子菜单。
        case react
        case copy
    }

    /// 整条的范围：去掉首尾空白（含换行）后的那一段。全是空白 ⇒ 长度 0。
    static func wholeRange(_ s: String) -> NSRange {
        let u = Array(s.utf16)
        var lo = 0
        var hi = u.count
        while lo < hi, isSpace(u[lo]) { lo += 1 }
        while hi > lo, isSpace(u[hi - 1]) { hi -= 1 }
        return NSRange(location: lo, length: hi - lo)
    }

    /// 长按 / 右键时要选中的范围：整条（连首尾空白一起选，手柄落在字的两头）。
    static func selectAllRange(_ s: String) -> NSRange {
        NSRange(location: 0, length: s.utf16.count)
    }

    /// 选区算不算整条：盖住了 `wholeRange`。空选区、文字全是空白 ⇒ false。
    static func isWhole(_ sel: NSRange, in s: String) -> Bool {
        let w = wholeRange(s)
        guard sel.length > 0, w.length > 0, sel.location != NSNotFound else { return false }
        return sel.location <= w.location && NSMaxRange(sel) >= NSMaxRange(w)
    }

    /// 菜单里我们自己的那几项（顺序就是显示顺序）。`canQuote` 为 false（没发出去的、不能引的）时整条也只有拷贝。
    /// `canReact`（bot 回复且服务端 `cc.caps` 有 react）：整条时在「引用」后面加「表情回应」；一段照样只有拷贝。
    static func items(_ sel: NSRange, in s: String, canQuote: Bool, canReact: Bool = false) -> [Item] {
        guard let _ = selectedText(sel, in: s) else { return [] }
        guard isWhole(sel, in: s) else { return [.copy] }
        return (canQuote ? [.quote] : []) + (canReact ? [.react] : []) + [.copy]
    }

    /// 选中的那段字（越界的部分裁掉）。空选区、裁完是空的 ⇒ nil。
    static func selectedText(_ sel: NSRange, in s: String) -> String? {
        let n = s.utf16.count
        guard sel.location != NSNotFound, sel.length > 0, sel.location < n else { return nil }
        let r = NSRange(location: sel.location, length: min(sel.length, n - sel.location))
        let t = (s as NSString).substring(with: r)
        return t.isEmpty ? nil : t
    }

    static let originalEmoji = NSAttributedString.Key("cc.originalEmoji")

    static func copyText(_ sel: NSRange, rendered: NSAttributedString, whole: String?) -> String? {
        let display = rendered.string
        if isWhole(sel, in: display), let whole, !whole.isEmpty { return whole }
        guard let part = selectedText(sel, in: display) else { return nil }
        guard part.contains("\u{FFFC}") else { return part }
        let text = display as NSString
        var restored = ""
        let range = NSRange(location: sel.location, length: part.utf16.count)
        rendered.enumerateAttribute(originalEmoji, in: range) { value, run, _ in
            if let emoji = value as? String {
                restored += String(repeating: emoji, count: run.length)
            } else {
                restored += text.substring(with: run)
            }
        }
        return restored
    }

    /// 「拷贝」拷什么：整条 ⇒ `whole`（消息原文，跟原来长按「拷贝」同一份，见 `CCCopyRules`）；
    /// 一段 ⇒ 显示出来的那段字（就是你看见、选中的东西）。
    static func copyText(_ sel: NSRange, in s: String, whole: String?) -> String? {
        if isWhole(sel, in: s), let whole, !whole.isEmpty { return whole }
        return selectedText(sel, in: s)
    }

    /// Mac 右键：点在现有选区里面（选了一段再右键）⇒ 保持那段（菜单只有拷贝）；
    /// 没选、或者点在选区外面 ⇒ 全选（菜单有引用）。照飞书 Mac「右键整条 / 拖选一段再右键只有复制」。
    /// `click` 是鼠标下面那个字的下标；点在字外面（气泡边距）传 `NSNotFound`。
    static func rightClick(_ sel: NSRange, click: Int, in s: String) -> NSRange {
        if sel.length > 0, sel.location != NSNotFound, click != NSNotFound,
           click >= sel.location, click < NSMaxRange(sel) {
            return sel
        }
        return selectAllRange(s)
    }

    /// iOS「点别处取消选择」：点按挂在整个窗口上，点在编辑菜单上（翻页箭头、子菜单）也会收到。
    /// 延迟一拍后编辑菜单还开着 ⇒ 点的是菜单本身，不取消；菜单已经收了（点在外面系统会收）⇒ 取消。
    /// 第一期漏了这个判断，iPhone / iPad 上点「表情回应 ›」或翻页箭头菜单闪一下就没（§13.6）。
    static func clearsOnOutsideTap(menuShown: Bool) -> Bool { !menuShown }

    private static func isSpace(_ c: UInt16) -> Bool {
        // 空格、制表、换行、回车、全角空格、不换行空格
        c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x3000 || c == 0xA0
    }
}
