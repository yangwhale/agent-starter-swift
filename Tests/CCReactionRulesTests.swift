// 表情回应第一期的纯逻辑（`CCReactionRules` ＋ 菜单项 `CCSelectMenuRules.items(canReact:)` ＋ 聊天记录 / 补拉里的 `reactions`），
// 2026-12-16，设计见 docs/quote-design.md §13。
//
// 要钉住的：
//   ⑦ 第三轮（§13.7）：数据包 by/hint、resolveMine、补拉里 bot 点的、胶囊数字 / 宽度 / 选中圈
//   ① 白名单两张表跟服务端 `app_react.COMMON / MORE` 逐字一样；❤ 带不带 U+FE0F 都认；卡片那一排 ＝ 编辑菜单第一页
//   ② 只有 bot 的行能点（ccr- / ccm- / ccf-）
//   ③ 点 / 撤回；RPC 入参、回包、数据包 `cc.line.react` 解析（样本照服务端紧凑 JSON 抄）、按 ts 排
//   ④ 菜单：整条 ＋ 能点 ⇒ 引用 · 表情回应 · 拷贝；一段只有拷贝；老调用不受影响
//   ⑤ 补拉：bot 行缺 `reactions` ＝ []（撤光了），user 行 nil；聊天记录合并时实时那条（nil）不冲掉表情、[] 能撤
//
// 跑法（同 Tests/README.md）：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/{CCReactionRules,CCSelectMenuRules,CCMessageMenuRules,CCChatSyncRules,CCChatHistory}.swift /tmp/swtest/
//   cp Tests/CCReactionRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//     CCReactionRules.swift CCSelectMenuRules.swift CCMessageMenuRules.swift CCChatSyncRules.swift CCChatHistory.swift main.swift -o t && ./t'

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

typealias R = CCReactionRules

// ① 白名单（照 CloseCrab voice/app_react.py 抄）
check("常用 7 个（第二期加 ✅）", R.common == ["👍", "✅", "❤️", "😂", "🎉", "❓", "❌"])
check("旧表情仍可用", R.more[6..<18].elementsEqual(["🤔", "👌", "👏", "🙏", "🔥", "💯", "👀", "😅", "😮", "😢", "👎", "💪"]))
check("首行热门", R.more.prefix(6).elementsEqual(["😏", "😎", "🤦", "🤭", "🍉", "🐶"]))
check("表情不重复且顺序一致", Set(R.common + R.more).count == 103 && R.common + R.more == R.catalog.map { $0.emoji })
check("选择器每格一个字符", R.catalog.allSatisfy { $0.emoji.count == 1 && !$0.name.isEmpty && R.canonical($0.emoji) == $0.emoji })
let draft = "前🤦后"
func inserting(_ selection: NSRange?) -> String {
    (draft as NSString).replacingCharacters(in: R.insertionRange(selection, in: draft), with: "😏")
}
check("光标插入不吞字", inserting(NSRange(location: 3, length: 0)) == "前🤦😏后")
check("选区替换", inserting(NSRange(location: 1, length: 2)) == "前😏后")
check("不切开代理对", inserting(NSRange(location: 2, length: 0)) == "前🤦后😏")
check("失效选区回退到尾部", inserting(NSRange(location: NSNotFound, length: 1)) == draft + "😏" && inserting(nil) == draft + "😏")
let drawn = NSMutableAttributedString(string: "前\u{FFFC}\u{FFFC}中\u{FFFC}后")
drawn.addAttribute(CCSelectMenuRules.originalEmoji, value: "😏", range: NSRange(location: 1, length: 2))
drawn.addAttribute(CCSelectMenuRules.originalEmoji, value: "🐶", range: NSRange(location: 4, length: 1))
check("选中连续原创表情和混排文字", CCSelectMenuRules.copyText(NSRange(location: 1, length: 4), rendered: drawn, whole: "原文") == "😏😏中🐶")
check("选中半段含重复表情", CCSelectMenuRules.copyText(NSRange(location: 2, length: 2), rendered: drawn, whole: nil) == "😏中")
check("全选仍取原文", CCSelectMenuRules.copyText(NSRange(location: 0, length: 6), rendered: drawn, whole: "原文") == "原文")
check("卡片那一排 ＝ 编辑菜单第一页", CCMessageMenuRules.reactions == R.common)
check("❤ 不带变体符也认", R.canonical("\u{2764}") == "❤️")
check("❤️ 原样", R.canonical("❤️") == "❤️")
check("不在表里", R.canonical("💩") == nil && R.canonical("") == nil)
check("协议名", R.rpcMethod == "cc.react" && R.lineTopic == "cc.line.react")

// ② 谁能点
check("ccr 能点", R.canReact(lineID: "ccr-1a2b"))
check("ccm 能点", R.canReact(lineID: "ccm-19ab"))
check("ccf 能点", R.canReact(lineID: "ccf-19ab"))
for id in ["cca-1", "ccv-x", "ccu-1", "ccn-1", "cct-1", "B1C2-UUID"] {
    check("\(id) 不能点", !R.canReact(lineID: id))
}

// ③ 点 / 撤回、协议
check("点", R.toggled([], "👍") == (["👍"], true))
check("再点一个加在后面", R.toggled(["👍"], "❤️") == (["👍", "❤️"], true))
check("再点一下撤回", R.toggled(["👍", "❤️"], "👍") == (["❤️"], false))
if let d = R.request(id: "ccr-1a", emoji: "👍", on: false).data(using: .utf8),
   let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
    check("入参键", o["v"] as? Int == 1 && o["id"] as? String == "ccr-1a" && o["emoji"] as? String == "👍"
        && o["on"] as? Bool == false)
} else { check("入参是 JSON", false) }
// 服务端 `line_payload` / RPC 回包的紧凑 JSON（ensure_ascii=False）
let pkt = #"{"v":1,"id":"ccr-1a","reactions":{"❤️":1765870000.5,"👍":1765860000.0,"💩":1}}"#
if let l = R.parseLine(Data(pkt.utf8)) {
    check("数据包 id", l.id == "ccr-1a")
    check("按 ts 排、丢不认识的", l.reactions == ["👍", "❤️"])
} else { check("数据包能解", false) }
check("数据包全撤", R.parseLine(Data(#"{"v":1,"id":"ccr-1a","reactions":{}}"#.utf8))?.reactions == [])
check("数据包版本不对", R.parseLine(Data(#"{"v":2,"id":"ccr-1a","reactions":{}}"#.utf8)) == nil)
check("数据包没 reactions", R.parseLine(Data(#"{"v":1,"id":"ccr-1a"}"#.utf8)) == nil)
check("回包 ok", R.parseReply(#"{"ok":true,"id":"ccr-1a","reactions":{"👍":1.0}}"#) == ["👍"])
check("回包 ok 全撤", R.parseReply(#"{"ok":true,"id":"ccr-1a","reactions":{}}"#) == [])
check("回包失败", R.parseReply(#"{"ok":false,"id":"ccr-1a","error":"not_found"}"#) == nil)
check("回包看不懂", R.parseReply("x") == nil)
check("不是字典 ⇒ nil（不冲掉本地）", R.parse("x") == nil && R.parse(nil) == nil)

// ④ 菜单
typealias M = CCSelectMenuRules
let s = "方案 B 的显存估算"
let all = M.selectAllRange(s)
check("整条 ＋ 能点", M.items(all, in: s, canQuote: true, canReact: true) == [.quote, .react, .copy])
check("整条不能引但能点", M.items(all, in: s, canQuote: false, canReact: true) == [.react, .copy])
check("一段只有拷贝", M.items(NSRange(location: 0, length: 2), in: s, canQuote: true, canReact: true) == [.copy])
check("老调用不变", M.items(all, in: s, canQuote: true) == [.quote, .copy])
check("没选没菜单", M.items(NSRange(location: 0, length: 0), in: s, canQuote: true, canReact: true).isEmpty)

// ⑤ 补拉 ＋ 聊天记录
let page = #"{"ok":true,"lines":[{"id":"ccr-a","ts":100.0,"side":"bot","source":"voice","text":"回复","voice_ref":"","seq":5,"reactions":{"👍":1.0}},{"id":"ccr-b","ts":101.0,"side":"bot","source":"voice","text":"回复 B","voice_ref":"","seq":6},{"id":"ccu-c","ts":102.0,"side":"user","source":"feishu","text":"我","voice_ref":"","seq":7}],"more":false,"last_seq":7,"head_seq":7}"#
if let p = CCChatSyncRules.parse(page) {
    check("影子行带表情", p.rows[0].reactions == ["👍"])
    check("bot 行缺键 ＝ 撤光了", p.rows[1].reactions == [])
    check("user 行 nil", p.rows[2].reactions == nil)
    let lines = CCChatSyncRules.lines(from: p.rows, local: [], clipIDs: [])
    check("补拉成行带上表情", lines.first { $0.id == "ccr-a" }?.reactions == ["👍"])
} else { check("回包能解", false) }

let h = CCChatHistory.shared
let room = "test-react-\(UUID().uuidString)"
let d0 = Date(timeIntervalSince1970: 100)
h.record(room: room, [.init(id: "ccr-a", date: d0, agent: true, text: "回复")])
check("本地有这行才改", h.setReactions(room: room, id: "ccr-a", ["👍"]))
check("没这行 false", !h.setReactions(room: room, id: "ccr-zz", ["👍"]))
h.record(room: room, [.init(id: "ccr-a", date: d0, agent: true, text: "回复")])   // 实时那条：不带表情
check("实时那条不冲掉表情", h.lines(room: room).first?.reactions == ["👍"])
h.record(room: room, [.init(id: "ccr-a", date: d0, agent: true, text: "回复", reactions: [])])   // 补拉：撤光
check("补拉的 [] 能撤", h.lines(room: room).first?.reactions == [])
let enc = JSONEncoder()
let dec = JSONDecoder()
if let data = try? enc.encode([CCChatHistory.Line(id: "ccr-x", date: d0, agent: true, text: "t", reactions: ["🎉"])]),
   let back = try? dec.decode([CCChatHistory.Line].self, from: data) {
    check("存盘往返", back.first?.reactions == ["🎉"])
}
let allEmoji = R.common + R.more
let mixed = "好呀" + allEmoji.joined() + "！"
let line = CCChatHistory.Line(id: "cca-emoji", date: d0, agent: false, text: mixed, reactions: allEmoji)
let saved = try enc.encode(line)
let restored = try dec.decode(CCChatHistory.Line.self, from: saved)
check("全库混排及回应存盘往返", restored.text == mixed && restored.reactions == allEmoji)
let old = #"[{"id":"ccr-o","date":100,"agent":true,"text":"老"}]"#
let dec2 = JSONDecoder()
dec2.dateDecodingStrategy = .secondsSince1970
check("老数据能读", (try? dec2.decode([CCChatHistory.Line].self, from: Data(old.utf8)))?.first?.reactions == nil)

// ⑥ 横排表情浮条（§13.6）
check("浮条宽：一排 7 ＋「+」正好放下", R.barWidth(container: 1200) == 346.0)   // 8×40 ＋ 7×2 ＋ 2×6
check("浮条宽：窄容器收到容器减边距", R.barWidth(container: 300) == 284)
check("浮条宽：不为负", R.barWidth(container: 10) == 0)
check("网格 16 行", R.more.count % R.gridColumns == 0 && R.more.count / R.gridColumns == 16)
check("已点画选中", R.isOn("👍", reacted: ["🎉", "👍"]))
check("没点不选中", !R.isOn("👍", reacted: ["🎉"]))
check("❤ 不带 FE0F 也认成已点", R.isOn("❤️", reacted: ["❤"]) && R.isOn("❤", reacted: ["❤️"]))
check("白名单外不选中", !R.isOn("💩", reacted: ["💩"]))
check("读屏：没点 ⇒ 回应", R.barLabel("👍", on: false) == "回应 👍")
check("读屏：点过 ⇒ 撤回", R.barLabel("👍", on: true) == "撤回 👍")
let undo = R.toggled(["👍"], "👍")
check("浮条上点已点的 ⇒ 撤回（on=false）", undo.list.isEmpty && !undo.on)
// 闪退根因的那条判断：菜单还开着（点的是菜单本身）不取消选择
check("菜单开着不取消", !M.clearsOnOutsideTap(menuShown: true))
check("菜单收了才取消", M.clearsOnOutsideTap(menuShown: false))

// ⑦ 第三轮（§13.7）：bot 回点、胶囊
let botPkt = #"{"v":1,"id":"cca-TS_1","reactions":{"❤️":1.0},"by":"bot","hint":"你真棒"}"#
if let l = R.parseLine(Data(botPkt.utf8)) {
    check("bot 点的：byBot", l.byBot && l.hint == "你真棒" && l.reactions == ["❤️"] && l.id == "cca-TS_1")
} else { check("bot 数据包能解", false) }
check("App 点的那包：不是 byBot、没 hint", R.parseLine(Data(pkt.utf8)).map { !$0.byBot && $0.hint == nil } == true)
check("hint 空串当没有", R.parseLine(Data(#"{"v":1,"id":"x","reactions":{},"by":"bot","hint":"  "}"#.utf8))?.hint == nil)
// resolveMine / botReactionsOnMine（按 hint 猜本机那一行）12-16 晚删掉（G2）；补拉行上的表情按 id 进行字段：
let page2 = #"{"ok":true,"lines":[{"id":"cca-TS_9","ts":100.0,"side":"user","source":"app","text":"  你真棒  ","voice_ref":"","seq":5,"reactions":{"❤️":1.0}},{"id":"ccr-z","ts":102.0,"side":"bot","source":"voice","text":"回复","voice_ref":"","seq":7,"reactions":{"👍":1.0}}],"more":false,"last_seq":7,"head_seq":7}"#
if let p = CCChatSyncRules.parse(page2) {
    check("补拉：user 行上 bot 点的表情就在这一行上", p.rows.first { $0.id == "cca-TS_9" }?.reactions == ["❤️"])
} else { check("回包 2 能解", false) }
check("胶囊：一个人不写数字", R.pillCount(1) == nil && R.pillCount(0) == nil)
check("胶囊：两个以上写数字", R.pillCount(3) == "3")
check("胶囊宽：没数字", R.pillWidth(count: 1) == 2 * R.pillPadH + R.pillEmojiBox)
check("胶囊宽：两位数", R.pillWidth(count: 12, digitWidth: 7) == 2 * R.pillPadH + R.pillEmojiBox + R.pillCountGap + 14)
check("表情框比字号大（居中有余量）", R.pillEmojiBox > R.pillEmojiSize && R.pillEmojiBox < R.pillHeight)
check("浮条选中圈比格子小一圈", R.barSelectedDiameter() == R.barCell - 6)
check("竖直修正先是 0", R.emojiNudgeY(size: 24) == 0)
check("读屏：bot 回应", R.botAccessibilityLabel("❤️", botName: "jarvis") == "jarvis 回应了 ❤️")

// nonisolated 编译期断言：数据包回调在 SDK 后台任务里解析
nonisolated func parseFromBackground(_ d: Data) -> Int { CCReactionRules.parseLine(d)?.reactions.count ?? -1 }
check("能从 nonisolated 上下文解析（编译过就算过）", parseFromBackground(Data(pkt.utf8)) == 2)

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
