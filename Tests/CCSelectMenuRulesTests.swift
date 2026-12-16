// 「长按 = 全选 + 系统选择菜单」的纯逻辑（`CCSelectMenuRules`），2026-12-16 三次返工（照飞书，docs/quote-design.md §12）。
//
// 要钉住的：
//   ① 整条（首尾空白不算）⇒ 引用 · 拷贝；一段 ⇒ 只有拷贝；没选 ⇒ 没菜单
//   ② 不能引的（没发出去）整条也只有拷贝
//   ③ 拷贝：整条拷原文，一段拷显示出来的那段
//   ④ UTF-16 下标：emoji、中文不错位
//   ⑤ Mac 右键：点在选区里保持，否则全选
//
// 跑法（同 Tests/README.md）：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCSelectMenuRules.swift /tmp/swtest/
//   cp Tests/CCSelectMenuRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCSelectMenuRules.swift main.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0

func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("FAIL \(label) \(detail)")
    }
}

typealias R = CCSelectMenuRules
func rg(_ a: Int, _ b: Int) -> NSRange { NSRange(location: a, length: b) }

// ① 整条 / 一段 / 没选
let s1 = "你好世界"
check("全选＝整条", R.isWhole(R.selectAllRange(s1), in: s1))
check("全选菜单＝引用·拷贝", R.items(R.selectAllRange(s1), in: s1, canQuote: true) == [.quote, .copy])
check("少选最后一个字＝一段", !R.isWhole(rg(0, 3), in: s1))
check("少选第一个字＝一段", !R.isWhole(rg(1, 3), in: s1))
check("一段菜单只有拷贝", R.items(rg(0, 3), in: s1, canQuote: true) == [.copy])
check("没选没菜单", R.items(rg(2, 0), in: s1, canQuote: true).isEmpty)
check("NSNotFound 没菜单", R.items(NSRange(location: NSNotFound, length: 0), in: s1, canQuote: true).isEmpty)
check("空串没菜单", R.items(rg(0, 0), in: "", canQuote: true).isEmpty)

// 首尾空白不算
let s2 = "\n  第一行\n第二行  \n"
let w2 = R.wholeRange(s2)
check("wholeRange 去首尾空白", (s2 as NSString).substring(with: w2) == "第一行\n第二行", "\(w2)")
check("只选到非空白两头也算整条", R.isWhole(w2, in: s2))
check("连首尾空白一起选也算整条", R.isWhole(R.selectAllRange(s2), in: s2))
check("中间少一个字不算", !R.isWhole(rg(w2.location, w2.length - 1), in: s2))
check("全角空格也算空白", R.wholeRange("\u{3000}字\u{3000}") == rg(1, 1))
check("全是空白：长度 0、不算整条", R.wholeRange("  \n ").length == 0 && !R.isWhole(rg(0, 4), in: "  \n "))
check("全是空白：选了也只给拷贝", R.items(rg(0, 2), in: "  \n ", canQuote: true) == [.copy])

// ② 不能引
check("不能引的整条只有拷贝", R.items(R.selectAllRange(s1), in: s1, canQuote: false) == [.copy])

// ③ 拷贝
check("整条拷原文", R.copyText(R.selectAllRange(s1), in: s1, whole: "**你好**世界") == "**你好**世界")
check("整条但原文空：拷显示的字", R.copyText(R.selectAllRange(s1), in: s1, whole: "") == "你好世界")
check("整条但没给原文：拷显示的字", R.copyText(R.selectAllRange(s1), in: s1, whole: nil) == "你好世界")
check("一段拷显示的那段", R.copyText(rg(1, 2), in: s1, whole: "**你好**世界") == "好世")
check("越界裁掉", R.selectedText(rg(2, 99), in: s1) == "世界")
check("起点越界 nil", R.selectedText(rg(9, 1), in: s1) == nil)

// ④ UTF-16：👍 占两个单元
let s3 = "👍好"
check("emoji 全选", R.selectAllRange(s3) == rg(0, 3))
check("emoji 整条", R.isWhole(rg(0, 3), in: s3))
check("只选 emoji 是一段", !R.isWhole(rg(0, 2), in: s3) && R.selectedText(rg(0, 2), in: s3) == "👍")
check("只选最后一个字", R.selectedText(rg(2, 1), in: s3) == "好")

// ⑤ Mac 右键
let s4 = "abcdefgh"
check("没选：右键全选", R.rightClick(rg(0, 0), click: 3, in: s4) == rg(0, 8))
check("点在选区里：保持", R.rightClick(rg(2, 3), click: 3, in: s4) == rg(2, 3))
check("点在选区起点：保持", R.rightClick(rg(2, 3), click: 2, in: s4) == rg(2, 3))
check("点在选区末端之后：全选（右开）", R.rightClick(rg(2, 3), click: 5, in: s4) == rg(0, 8))
check("点在选区前：全选", R.rightClick(rg(2, 3), click: 1, in: s4) == rg(0, 8))
check("点在字外面：全选", R.rightClick(rg(2, 3), click: NSNotFound, in: s4) == rg(0, 8))
check("已全选再右键：保持、仍有引用",
      R.items(R.rightClick(rg(0, 8), click: 4, in: s4), in: s4, canQuote: true) == [.quote, .copy])
check("拖选一段再右键：只有拷贝",
      R.items(R.rightClick(rg(1, 2), click: 2, in: s4), in: s4, canQuote: true) == [.copy])

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
