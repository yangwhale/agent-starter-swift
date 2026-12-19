import Foundation

// 气泡里的 markdown 代码块：显示前先按围栏把一条消息切成「普通文字段」和「代码块段」—— 2026-12-19。
//
// Chris 12-19 20:28：bot 回复里 ``` 包起来的一段，飞书里是灰框，App 里显示不出来。
// 根因：气泡的 markdown 只解析行内语法（`CCChatType.markdownParsed` 用 `.inlineOnlyPreservingWhitespace`），
// 块级的围栏代码块根本不认，``` 原样露着、代码当普通字折行。
//
// 做法：不换解析器（行内那套 12-16 三次返工才对齐了 SwiftUI / UIKit 两条路径），只在它前面加一刀：
// 普通文字段照旧走行内解析；代码块段由气泡单独画成等宽字、浅灰底圆角框、右上角「复制」（`CCBubbleText`）。
//
// 围栏规则照 CommonMark 0.31 §4.5 的子集：
//   - 开围栏：行首最多 3 个空格缩进，然后 ≥3 个 ` 或 ≥3 个 ~；后面是信息串，第一个词当语言标记。
//     反引号围栏的信息串里不能再有反引号 —— 所以一行里的 ```a``` 不是围栏（行内代码）。
//   - 关围栏：同一种字符、个数 ≥ 开围栏、行首最多 3 个空格，后面只能是空白。
//     所以 ```` 四个围起来的块里，``` 那行是内容（嵌套反引号）；块里的 ```python 也是内容（关围栏不带信息串）。
//   - 块里的每一行去掉跟开围栏一样多的行首空格（最多去这么多）。
//   - 没有关围栏 ⇒ 一直到消息末尾都是代码（CommonMark 同此；流式回复写到一半时也就能先画出框来），`closed == false`。
//   - 行中间出现的 ``` 不算（围栏只认行首）。
//
// 切出来的文字段去掉首尾空行（代码框上下自己有间距，原文里围栏前后的空行再画就是一截空白），全空的段丢掉。
// **整条里没有代码块时原样返回一段，一个字不动** —— 没有代码块的消息显示跟以前逐字一样。
// 代码内容原样保留（不去首尾空行），「复制」拷的就是它（不含围栏）。
//
// 纯 Foundation、nonisolated，离线可测（`Tests/CCMarkdownBlocksTests.swift`）。
nonisolated enum CCMarkdownBlocks {
    struct Code: Equatable {
        /// 信息串的第一个词（```swift ⇒ "swift"）；没写 ⇒ nil。
        var lang: String?
        /// 两道围栏之间的原文（不含围栏、不含最后那个换行）。
        var code: String
        /// 有没有关围栏。
        var closed: Bool
    }

    enum Block: Equatable {
        case text(String)
        case code(Code)

        var isCode: Bool {
            if case .code = self { return true }
            return false
        }
    }

    /// 快速判断：连围栏字符都没有就不用切。
    static func mayContainFence(_ s: String) -> Bool {
        s.contains("```") || s.contains("~~~")
    }

    /// 有没有至少一个代码块。
    static func hasCode(_ s: String) -> Bool {
        split(s).contains { $0.isCode }
    }

    /// 开围栏：(字符, 个数, 缩进, 语言)。不是开围栏 ⇒ nil。
    static func openFence(_ line: Substring) -> (char: Character, count: Int, indent: Int, lang: String?)? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        guard let c = rest.first, c == "`" || c == "~" else { return nil }
        let n = rest.prefix { $0 == c }.count
        guard n >= 3 else { return nil }
        let info = rest.dropFirst(n)
        if c == "`", info.contains("`") { return nil }
        let word = info.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
        return (c, n, indent, word)
    }

    /// 关围栏：同字符、个数 ≥ `count`、缩进 ≤ 3、后面只有空白。
    static func isCloseFence(_ line: Substring, char: Character, count: Int) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return false }
        let rest = line.dropFirst(indent)
        let n = rest.prefix { $0 == char }.count
        guard n >= count else { return false }
        return rest.dropFirst(n).allSatisfy { $0 == " " || $0 == "\t" }
    }

    static func split(_ s: String) -> [Block] {
        guard mayContainFence(s) else { return [.text(s)] }
        let src = s.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = src.split(separator: "\n", omittingEmptySubsequences: false)
        var out: [Block] = []
        var text: [Substring] = []
        var i = 0
        func flushText() {
            if let t = trimmedText(text) { out.append(.text(t)) }
            text = []
        }
        while i < lines.count {
            guard let f = openFence(lines[i]) else {
                text.append(lines[i])
                i += 1
                continue
            }
            flushText()
            var body: [String] = []
            var closed = false
            i += 1
            while i < lines.count {
                if isCloseFence(lines[i], char: f.char, count: f.count) {
                    closed = true
                    i += 1
                    break
                }
                body.append(dedent(lines[i], by: f.indent))
                i += 1
            }
            out.append(.code(Code(lang: f.lang, code: body.joined(separator: "\n"), closed: closed)))
        }
        flushText()
        // 没有切出代码块：原样一段（连首尾空行都不动，跟以前逐字一样）
        guard out.contains(where: { $0.isCode }) else { return [.text(s)] }
        return out
    }

    /// 去掉首尾的空行（只含空白的行）；全空 ⇒ nil。
    static func trimmedText(_ lines: [Substring]) -> String? {
        func blank(_ l: Substring) -> Bool { l.allSatisfy { $0 == " " || $0 == "\t" } }
        guard let a = lines.firstIndex(where: { !blank($0) }),
              let b = lines.lastIndex(where: { !blank($0) }) else { return nil }
        return lines[a ... b].joined(separator: "\n")
    }

    /// 去掉最多 `n` 个行首空格。
    static func dedent(_ line: Substring, by n: Int) -> String {
        guard n > 0 else { return String(line) }
        let k = min(n, line.prefix { $0 == " " }.count)
        return String(line.dropFirst(k))
    }
}
