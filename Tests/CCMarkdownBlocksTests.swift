// 气泡 markdown 代码块切分（`CCMarkdownBlocks`）—— 2026-12-19。
//
// 要钉住的：
//   ① 没有代码块 ⇒ 原样一段、一个字不动（含首尾空行、行内 ``` / 行中间的 ```）；
//   ② 围栏识别：``` 和 ~~~、≥3 个、行首最多 3 空格缩进（4 个不算）、语言标记取信息串第一个词；
//   ③ 反引号围栏的信息串里有反引号 ⇒ 不是围栏（一行里的 ```a``` 是行内代码）；
//   ④ 关围栏：同字符、个数 ≥ 开围栏、后面只能是空白；``` 不关 ~~~、``` 不关 ````、```python 不关 ```；
//   ⑤ 未闭合 ⇒ 到末尾都是代码，closed == false；
//   ⑥ 空代码块、代码里的空行原样、缩进围栏去掉同样多的行首空格；
//   ⑦ 文字段去首尾空行、全空的段丢掉；多个代码块顺序对；\r\n 也认；
//   ⑧ nonisolated（气泡、量高都会调）。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCMarkdownBlocks.swift /tmp/swtest/
//   cp Tests/CCMarkdownBlocksTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCMarkdownBlocks.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0

func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")")
    }
}

typealias M = CCMarkdownBlocks
typealias B = CCMarkdownBlocks.Block

func code(_ c: String, _ lang: String? = nil, closed: Bool = true) -> B {
    .code(.init(lang: lang, code: c, closed: closed))
}

func eq(_ label: String, _ src: String, _ want: [B]) {
    let got = M.split(src)
    check(label, got == want, "got \(got) want \(want)")
}

// MARK: - ① 没有代码块：原样

eq("纯文字", "你好 **世界**", [.text("你好 **世界**")])
eq("首尾空行原样", "\n\n你好\n\n", [.text("\n\n你好\n\n")])
eq("空串", "", [.text("")])
eq("行内 ``` 在句中", "用 ``` 包起来就是代码块", [.text("用 ``` 包起来就是代码块")])
eq("一行里 ```a``` 是行内", "```a```", [.text("```a```")])
eq("一行里 ```a``` 前有字", "看 ```x = 1``` 这行", [.text("看 ```x = 1``` 这行")])
eq("两个反引号不算", "``\nx\n``", [.text("``\nx\n``")])
eq("有围栏字符但没代码块：首尾空行原样", "\n说 ``` 号\n\n", [.text("\n说 ``` 号\n\n")])
eq("两个反引号不算（有 ``` 在别处）", "``\nx\n``\n说 ``` 号", [.text("``\nx\n``\n说 ``` 号")])
eq("两个波浪线不算（有 ~~~ 在别处）", "~~\nx\n~~\n说 ~~~ 号", [.text("~~\nx\n~~\n说 ~~~ 号")])
eq("行尾带 tab 的关围栏", "```\nx\n```\t", [code("x")])
eq("四格缩进不算围栏", "    ```\n    x\n    ```", [.text("    ```\n    x\n    ```")])
eq("~~删除线~~ 不算", "~~删掉~~ 了", [.text("~~删掉~~ 了")])
check("mayContainFence 无", !M.mayContainFence("abc `x` def"))
check("hasCode 行内", !M.hasCode("用 ``` 包起来"))

// MARK: - ② 围栏识别 / 语言标记

eq("最简", "```\nx = 1\n```", [code("x = 1")])
eq("语言", "```swift\nlet a = 1\n```", [code("let a = 1", "swift")])
eq("语言后空格再信息", "```python  title=a.py\nprint(1)\n```", [code("print(1)", "python")])
eq("围栏后空格再语言", "``` js\nf()\n```", [code("f()", "js")])
eq("波浪线", "~~~\nx\n~~~", [code("x")])
eq("波浪线带语言", "~~~bash\nls\n~~~", [code("ls", "bash")])
eq("波浪线信息串可含反引号", "~~~ a`b\nx\n~~~", [code("x", "a`b")])
eq("四个反引号", "````\nx\n````", [code("x")])
eq("缩进 3 格的围栏", "   ```\n   x\n     y\n   ```", [code("x\n  y")])
eq("缩进围栏：内容缩进不足的照留", "  ```\n x\nz\n  ```", [code("x\nz")])
eq("关围栏后有空白", "```\nx\n```   ", [code("x")])
check("hasCode", M.hasCode("前\n```\nx\n```"))

// MARK: - ③④ 嵌套反引号 / 关围栏规则

eq("四个包三个", "````md\n```\ninner\n```\n````", [code("```\ninner\n```", "md")])
eq("三个不关四个（未闭合）", "````\nx\n```", [code("x\n```", closed: false)])
eq("五个关三个", "```\nx\n`````", [code("x")])
eq("``` 不关 ~~~", "~~~\n```\nx\n~~~", [code("```\nx")])
eq("~~~ 不关 ```", "```\n~~~\n```", [code("~~~")])
eq("```python 不是关围栏", "```\n```python\n```", [code("```python")])
eq("关围栏后带字不算", "```\nx\n``` 结束\n```", [code("x\n``` 结束")])
eq("代码里行中间的 ``` 不算", "```\na ``` b\n```", [code("a ``` b")])

// MARK: - ⑤ 未闭合

eq("未闭合到末尾", "说明\n```swift\nlet a = 1\nlet b = 2", [.text("说明"), code("let a = 1\nlet b = 2", "swift", closed: false)])
eq("只有开围栏", "```", [code("", closed: false)])
eq("开围栏后一个空行", "```\n", [code("", closed: false)])

// MARK: - ⑥ 空代码块 / 空行

eq("空代码块", "```\n```", [code("")])
eq("空代码块带语言", "```js\n```", [code("", "js")])
eq("只有一个空行的代码块", "```\n\n```", [code("")])
eq("代码里的空行原样", "```\na\n\nb\n```", [code("a\n\nb")])
eq("代码首尾空行原样", "```\n\na\n\n```", [code("\na\n")])
eq("代码里的缩进原样", "```\nif x:\n    y\n```", [code("if x:\n    y")])
eq("代码里的 markdown 不动", "```\n- **a**\n```", [code("- **a**")])

// MARK: - ⑦ 文字段

eq("前后文字 + 空行去掉", "看这个：\n\n```\nx\n```\n\n就这样。",
   [.text("看这个："), code("x"), .text("就这样。")])
eq("围栏紧贴文字", "前\n```\nx\n```\n后", [.text("前"), code("x"), .text("后")])
eq("只有代码块、前后全是空行", "\n\n```\nx\n```\n\n", [code("x")])
eq("文字段里间空行保留", "a\n\nb\n```\nx\n```", [.text("a\n\nb"), code("x")])
eq("文字段首尾的空白行（只有空格）也去", "  \n前\n \t\n```\nx\n```", [.text("前"), code("x")])
eq("文字行首缩进保留", "  前\n```\nx\n```", [.text("  前"), code("x")])
eq("两个代码块", "a\n```\n1\n```\nb\n~~~py\n2\n~~~\nc",
   [.text("a"), code("1"), .text("b"), code("2", "py"), .text("c")])
eq("相邻两个代码块", "```\n1\n```\n```\n2\n```", [code("1"), code("2")])
eq("相邻两个代码块中间空行", "```\n1\n```\n\n```\n2\n```", [code("1"), code("2")])
eq("\\r\\n", "前\r\n```go\r\nx\r\n```\r\n后", [.text("前"), code("x", "go"), .text("后")])
eq("中文语言标记", "```中文\n字\n```", [code("字", "中文")])

// MARK: - 小函数

check("openFence 缩进 4 不算", M.openFence("    ```") == nil)
check("openFence 计数", M.openFence("````x")?.count == 4)
check("closeFence 少一个不算", !M.isCloseFence("``", char: "`", count: 3))
check("closeFence 缩进 4 不算", !M.isCloseFence("    ```", char: "`", count: 3))
check("dedent 不超过实际空格", M.dedent(" a", by: 3) == "a")
check("trimmedText 全空", M.trimmedText(["", "  "]) == nil)

// MARK: - ⑧ nonisolated：后台也能调

let t = Task.detached { M.split("```\nx\n```").count }
let n = await t.value
check("后台调用", n == 1)

// MARK: - ⑨ Markdown 表格

func table(_ headers: [String], _ alignments: [M.Alignment]? = nil, _ rows: [[String]]) -> B {
    .table(.init(headers: headers, alignments: alignments ?? Array(repeating: .leading, count: headers.count), rows: rows))
}

eq("正常表格", """
| 名称 | 状态 |
|---|---|
| tommy | **正常** |
| 大麦 | `ok` |
""", [table(["名称", "状态"], nil, [["tommy", "**正常**"], ["大麦", "`ok`"]])])

eq("省略首尾竖线", "a | b\n---|---\n1 | 2", [table(["a", "b"], nil, [["1", "2"]])])

eq("对齐标记", """
| 左 | 中 | 右 | 默认 |
|:---|:---:|---:|---|
| 1 | 2 | 3 | 4 |
""", [table(["左", "中", "右", "默认"], [.leading, .center, .trailing, .leading], [["1", "2", "3", "4"]])])

eq("最短分隔符与对齐", "| a | b | c |\n| - | :-: | -: |\n| 1 | 2 | 3 |",
   [table(["a", "b", "c"], [.leading, .center, .trailing], [["1", "2", "3"]])])

eq("单元格含转义竖线", """
| 表达式 | 结果 |
|---|---|
| `a \\| b` | x \\| y |
| c\\\\| d |
""", [table(["表达式", "结果"], nil, [["`a | b`", "x | y"], ["c\\\\", "d"]])])

eq("行尾转义竖线不当尾分隔符", "| a | b\\|\n|---|---|\n| 1 | 2\\|",
   [table(["a", "b|"], nil, [["1", "2|"]])])

eq("表格前后夹正文（空行）", "先看汇总：\n\n| 列A | 列B |\n|---|---|\n| 1 | 2 |\n\n以上。",
   [.text("先看汇总："), table(["列A", "列B"], nil, [["1", "2"]]), .text("以上。")])

eq("表格前后夹正文（紧贴无空行）", "前\n| 列A | 列B |\n|---|---|\n| 1 | 2 |\n后",
   [.text("前"), table(["列A", "列B"], nil, [["1", "2"]]), .text("后")])

eq("只有表头没分隔行不当表格", "| 名称 | 状态 |\n| tommy | ok |",
   [.text("| 名称 | 状态 |\n| tommy | ok |")])

eq("单行表头不当表格", "| 名称 | 状态 |", [.text("| 名称 | 状态 |")])

eq("分隔行列数不匹配不当表格", "| a | b |\n|---|\n| 1 | 2 |",
   [.text("| a | b |\n|---|\n| 1 | 2 |")])

eq("分隔行非法（双冒号/缺横线）", "| a | b |\n| :: | : |\n| 1 | 2 |",
   [.text("| a | b |\n| :: | : |\n| 1 | 2 |")])

eq("分隔行非法（含字母）", "| a | b |\n| --a | --- |\n| 1 | 2 |",
   [.text("| a | b |\n| --a | --- |\n| 1 | 2 |")])

eq("普通含竖线句子首尾空行原样", "\n\nA | B 选一个\n\n", [.text("\n\nA | B 选一个\n\n")])

eq("仅转义竖线加横线不当表格", "a \\| b\n---", [.text("a \\| b\n---")])

eq("只有表头与分隔行（空数据行）", "| a | b |\n|---|---|",
   [table(["a", "b"], nil, [])])

eq("缺列补空与多列截断", """
| a | b | c |
|---|---|---|
| 1 |
| 1 | 2 | 3 | 4 |
""", [table(["a", "b", "c"], nil, [["1", "", ""], ["1", "2", "3"]])])

eq("代码块里的表格不切", "```md\n| a | b |\n|---|---|\n| 1 | 2 |\n```",
   [code("| a | b |\n|---|---|\n| 1 | 2 |", "md")])

eq("四格缩进不当表格", "    | a | b |\n    |---|---|\n    | 1 | 2 |",
   [.text("    | a | b |\n    |---|---|\n    | 1 | 2 |")])

eq("表格与代码块混排", "说明\n| k | v |\n|---|---|\n| x | 1 |\n```sh\necho hi\n```\n完",
   [.text("说明"), table(["k", "v"], nil, [["x", "1"]]), code("echo hi", "sh"), .text("完")])

eq("相邻两张表（空行分隔）", "| a |\n|---|\n| 1 |\n\n| b | c |\n|---|---|\n| 2 | 3 |",
   [table(["a"], nil, [["1"]]), table(["b", "c"], nil, [["2", "3"]])])

eq("表格 CRLF", "前\r\n| a | b |\r\n|:---|---:|\r\n| 1 | 2 |\r\n后",
   [.text("前"), table(["a", "b"], [.leading, .trailing], [["1", "2"]]), .text("后")])

check("hasTable 真", M.hasTable("| a | b |\n|---|---|"))
check("hasTable 假", !M.hasTable("| a | b |"))
check("hasBlock 表格", M.hasBlock("| a | b |\n|---|---|"))
check("hasBlock 代码", M.hasBlock("```\nx\n```"))
check("hasBlock 纯文", !M.hasBlock("你好 | 世界"))
check("hasCode 纯表格为假", !M.hasCode("| a | b |\n|---|---|"))

let tt = Task.detached { M.split("| a | b |\n|---|---|\n| 1 | 2 |").first?.isTable == true }
check("表格后台调用", await tt.value)

print("\(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
