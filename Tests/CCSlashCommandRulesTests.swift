// 斜杠命令补全纯逻辑测试（CCSlashCommandRules）。
// 跑法：python3 tools/run-offline-tests.py CCSlashCommandRulesTests
// deps: CCContract.swift CCSlashCommandRules.swift

import Foundation

var passed = 0
var failed = 0

func check(_ name: String, _ cond: Bool, _ detail: String = "") {
    if cond {
        passed += 1
    } else {
        failed += 1
        print("FAIL: \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

typealias R = CCSlashCommandRules

// 1. caps 判定
check("caps 含 commands", R.supportsCommands(capsRaw: #"["quote","commands","react"]"#))
check("caps 缺 commands", !R.supportsCommands(capsRaw: #"["quote","react"]"#))
check("caps 大小写不对", !R.supportsCommands(capsRaw: #"["Commands"]"#))
check("caps nil", !R.supportsCommands(capsRaw: nil))
check("caps 空串", !R.supportsCommands(capsRaw: ""))
check("caps 非法 JSON", !R.supportsCommands(capsRaw: "commands"))
check("caps 非数组", !R.supportsCommands(capsRaw: #"{"commands":true}"#))
check("caps 非字符串元素", !R.supportsCommands(capsRaw: #"[1,true,null]"#))

// 2. 回包解析（含未知字段容忍）
let sampleJSON = #"""
{
  "ok": true,
  "extra_top": "ignored",
  "commands": [
    {"name": "/stop", "desc": "中断这一轮", "args": "", "aliases": [], "available": true, "future_field": 123},
    {"name": "/lkon", "desc": "连接房间", "args": "", "aliases": [], "available": true},
    {"name": "/lkoff", "desc": "断开房间", "args": "", "aliases": [], "available": false, "reason": "没连飞书，拒绝执行"},
    {"name": "/model", "desc": "切换模型", "args": "<简写或全名>", "aliases": [], "available": true},
    {"name": "/voice-on", "desc": "打开语音模式", "args": "", "aliases": ["/voice-mode-on", "/von"], "available": true},
    {"name": "/low", "desc": "低思考", "args": "", "aliases": [], "available": true}
  ]
}
"""#
let cmds = R.parse(Data(sampleJSON.utf8)) ?? []
check("解析条数正确", cmds.count == 6, "\(cmds.count)")
check("解析保留服务端顺序", cmds.map(\.name) == ["/stop", "/lkon", "/lkoff", "/model", "/voice-on", "/low"])
check("解析 args 与 reason", cmds[3].args == "<简写或全名>" && cmds[2].available == false && cmds[2].reason == "没连飞书，拒绝执行")
check("ok=false 返回 nil", R.parse(Data(#"{"ok":false,"error":"not_app"}"#.utf8)) == nil)
check("缺 commands 返回 nil", R.parse(Data(#"{"ok":true}"#.utf8)) == nil)
check("坏 JSON 返回 nil", R.parse(Data("not json".utf8)) == nil)
check("空命令列表有效", R.parse(Data(#"{"ok":true,"commands":[]}"#.utf8)) == [])

// 3. activePrefix
check("单斜杠触发", R.activePrefix(text: "/") == "/")
check("小写化前缀", R.activePrefix(text: "/LK") == "/lk")
check("空串不触发", R.activePrefix(text: "") == nil)
check("非斜杠开头不触发", R.activePrefix(text: "hi /lk") == nil)
check("含空格不触发", R.activePrefix(text: "/lk ") == nil)
check("带参数不触发", R.activePrefix(text: "/model pro") == nil)
check("含换行不触发", R.activePrefix(text: "/lk\n") == nil)
check("光标在斜杠前不触发", R.activePrefix(text: "/lk", cursorUTF16: 0) == nil)
check("光标在参数前触发前缀", R.activePrefix(text: "/lk foo", cursorUTF16: 3) == "/lk")
check("光标在空格后不触发", R.activePrefix(text: "/lk foo", cursorUTF16: 4) == nil)
check("光标在中间", R.activePrefix(text: "/lkon", cursorUTF16: 2) == "/l")
check("中文顿号不触发", R.activePrefix(text: "、lk") == nil)

// 4. 过滤与保序
let allMatches = R.filter(cmds, prefix: "/")
check("/ 返回全部且保序", allMatches.map(\.command.name) == cmds.map(\.name))
check("/ 命中均不标别名", allMatches.allSatisfy { $0.matchedAlias == nil })

let lMatches = R.filter(cmds, prefix: "/l")
check("/l 保持原顺序（不按字母排）", lMatches.map(\.command.name) == ["/lkon", "/lkoff", "/low"])

let lkMatches = R.filter(cmds, prefix: "/LK")
check("/LK 大小写不敏感", lkMatches.map(\.command.name) == ["/lkon", "/lkoff"])

let aliasMatches = R.filter(cmds, prefix: "/voice-m")
check("别名命中返回主名", aliasMatches.count == 1 && aliasMatches[0].command.name == "/voice-on")
check("别名命中记录 matchedAlias", aliasMatches[0].matchedAlias == "/voice-mode-on")

let alias2 = R.filter(cmds, prefix: "/vo")
check("主名和别名都命中时优先主名不标别名", alias2.count == 1 && alias2[0].matchedAlias == nil)

let alias3 = R.filter(cmds, prefix: "/von")
check("第二别名命中", alias3.count == 1 && alias3[0].matchedAlias == "/von")

check("无命中返回空", R.filter(cmds, prefix: "/zzz").isEmpty)
check("非斜杠前缀返回空", R.filter(cmds, prefix: "lk").isEmpty)

// 5. 补全替换
let c1 = R.applyCompletion(text: "/mod", command: cmds[3])
check("替换并补空格", c1 == R.CompletionResult(text: "/model ", cursorUTF16: 7), "\(c1)")

let c2 = R.applyCompletion(text: "/von", command: cmds[4])
check("别名替换为主名+空格", c2 == R.CompletionResult(text: "/voice-on ", cursorUTF16: 10), "\(c2)")

let c3 = R.applyCompletion(text: "/m pro", cursorUTF16: 2, command: cmds[3])
check("后方已有空格不重复补", c3 == R.CompletionResult(text: "/model pro", cursorUTF16: 7), "\(c3)")

let c4 = R.applyCompletion(text: "/m", cursorUTF16: 2, command: cmds[0])
check("无参命令也补空格", c4 == R.CompletionResult(text: "/stop ", cursorUTF16: 6), "\(c4)")

// 6. 方向键循环移动
check("向下移动", R.moveSelection(current: 0, delta: 1, count: 3) == 1)
check("向下回绕", R.moveSelection(current: 2, delta: 1, count: 3) == 0)
check("向上回绕", R.moveSelection(current: 0, delta: -1, count: 3) == 2)
check("空列表返回 0", R.moveSelection(current: 0, delta: 1, count: 0) == 0)

// 7. 不可用文案
check("不可用第二行显示 reason", R.subtitle(for: cmds[2]) == "没连飞书，拒绝执行")
check("可用第二行显示 desc", R.subtitle(for: cmds[1]) == "连接房间")
let noReason = CCSlashCommand(name: "/x", desc: "说明", args: "", aliases: [], available: false, reason: nil)
check("不可用缺 reason 回退 desc", R.subtitle(for: noReason) == "说明")
check("不可用缺 reason 提示兜底", R.unavailableMessage(for: noReason) == R.fallbackUnavailableReason)
check("不可用有 reason 提示原句", R.unavailableMessage(for: cmds[2]) == "没连飞书，拒绝执行")

print("CCSlashCommandRulesTests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
