// App「引用」第一期的纯逻辑（`CCQuoteRules` ＋ `CCQuoteRef` ＋ 补拉行 / 聊天记录带 `quote`），2026-12-15。
//
// 设计稿 docs/quote-design.md（R1–R16，Chris 12-15 23:25 拍板全按推荐）。要钉住的：
//   ① 生成：bot 回复 / 自己的话 / 提示行 / 另一台设备的语音 / 本机语音 / 附件 / 选区；「用时 · 步数」和空说明不能引；
//      带引用的行（飞书前缀）只引正文不套娃
//   ② 发：截 1500（头 ＋「…」＋ 尾 400）、payload 键齐全、语音 attribute 整条 200 / 选段 1500、cc.caps 判定
//   ③ 标题行逐字对齐服务端 `app_quote.title`
//   ④ 降级：折进正文 ≤ 2000、引用先截、正文超长返回 nil
//   ⑤ 认前缀：飞书原生 `[引用消息]`、带来源标签、降级写法（含文件）、认不出不拆
//   ⑥ 显示：「谁：内容」、去 markdown
//   ⑦ 数据包 / 影子行解析；CCChatSyncRules 带上 quote、本机 cca- 纯文字也跳过；聊天记录合并不丢 quote
//   ⑧ 跳回：按 id、按开头 40 字（只限自己打的字）
//
// 跑法（同 Tests/README.md）：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/{CCQuoteRules,CCChatHistory,CCChatSyncRules,CCAttachRules,CCChatText}.swift /tmp/swtest/
//   cp Tests/CCQuoteRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCQuoteRules.swift CCChatHistory.swift CCChatSyncRules.swift CCAttachRules.swift CCChatText.swift \
//                main.swift -o t && ./t'
//   Mac 上：同样五份 ＋ main.swift，`xcrun swiftc -swift-version 6 -default-isolation MainActor … -o t && ./t`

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

typealias Q = CCQuoteRules
typealias L = CCChatHistory.Line
let t0 = Date(timeIntervalSince1970: 1_797_300_000)

// ① 生成
let reply = L(id: "ccr-1a27375d56c", date: t0, agent: true, text: "方案 B 的显存估算是 92 GB")
let qr = Q.make(line: reply, botName: "jarvis")
check("bot 回复 → from bot、名字用房间名、kind text、整条",
      qr == CCQuoteRef(id: "ccr-1a27375d56c", from: "bot", name: "jarvis", kind: "text", part: nil,
                       text: "方案 B 的显存估算是 92 GB", att: nil))
let mineLine = L(id: "cca-x", date: t0, agent: false, text: "  这个很好  ")
let qm = Q.make(line: mineLine, botName: "jarvis")
check("自己的字 → from me、名字「我」、去首尾空白", qm?.from == "me" && qm?.name == "我" && qm?.body == "这个很好")
let notice = L(id: "ccn-1", date: t0, agent: true, text: "📨 tommy：编好了", kind: L.noticeKind)
check("提示行 → from notice、名字「提示」", Q.make(line: notice, botName: "jarvis")?.from == "notice"
          && Q.make(line: notice, botName: "jarvis")?.name == "提示")
let remoteVoice = L(id: "ccv-CLIP", date: t0, agent: false, text: "🎤 帮我看下天气", voiceRef: "CLIP")
let qv = Q.make(line: remoteVoice, botName: "jarvis")
check("另一台设备的语音 → kind voice、去掉「🎤 」", qv?.kind == "voice" && qv?.body == "帮我看下天气")
check("「用时 · 步数」不能引", Q.make(line: L(id: "cct-1", date: t0, agent: true, text: "用时 3 秒", kind: L.tallyKind),
                                   botName: "j") == nil)
check("空文字不能引", Q.make(line: L(id: "ccr-2", date: t0, agent: true, text: "   "), botName: "j") == nil)
let feishuQuoted = L(id: "ccu-1", date: t0, agent: false, text: "💬 飞书：[引用消息]\n> 原来那句\n\n这个再改改")
check("带引用的行只引它自己的正文（不套娃）", Q.make(line: feishuQuoted, botName: "j")?.body == "💬 飞书：这个再改改")
let capLine = L(id: "cca-c1", date: t0, agent: false, text: "[图片] ×2 看这个",
                atts: [CCAttachMeta(id: "a1", kind: "image", name: "a.jpg", mime: "image/jpeg", size: 1)])
check("附件行引说明（caption 参数）", Q.make(line: capLine, botName: "j", caption: "看这个")?.body == "看这个")
check("本机语音：有转写才能引、id 是 ccv-<clip>",
      Q.make(clipID: "C1", transcript: "你好")?.id == "ccv-C1" && Q.make(clipID: "C1", transcript: nil) == nil
          && Q.make(clipID: "C1", transcript: "  ") == nil)
let att = CCAttachMeta(id: "f-1", kind: "file", name: "report.md", mime: "text/markdown", size: 120_000)
let qf = Q.make(att: att, lineID: "ccf-9", agent: true, botName: "jarvis")
check("附件 → kind file、带 att、没有 text",
      qf.kind == "file" && qf.att == .init(id: "f-1", kind: "file", name: "report.md") && qf.text == nil && qf.from == "bot")
let img = CCAttachMeta(id: "i-1", kind: "image", name: "IMG.jpg", mime: "image/jpeg", size: 1)
check("自己发的图 → from me、kind image", Q.make(att: img, lineID: "cca-c1", agent: false, botName: "j").kind == "image"
          && Q.make(att: img, lineID: "cca-c1", agent: false, botName: "j").from == "me")
let longReply = CCQuoteRef(id: "ccr-1", from: "bot", name: "jarvis", kind: "text", text: "第一句。第二句。第三句。")
check("选了一段 → part true", Q.selection(longReply, selected: "第二句。")?.isPart == true
          && Q.selection(longReply, selected: "第二句。")?.body == "第二句。")
check("选了全文 → 整条", Q.selection(longReply, selected: " 第一句。第二句。第三句。\n")?.part == nil)
check("选区空 / 附件 → nil", Q.selection(longReply, selected: "  ") == nil && Q.selection(qf, selected: "x") == nil)

// ② 发
let s3000 = String(repeating: "头", count: 1500) + String(repeating: "中", count: 1100) + String(repeating: "尾", count: 400)
let c = Q.clip(s3000)
check("截 1500：总长 1500、尾 400 原样、中间一个「…」", c.count == 1500 && c.hasSuffix(String(repeating: "尾", count: 400))
          && c.contains("…") && c.hasPrefix(String(repeating: "头", count: 1099)))
check("不超不截", Q.clip("短") == "短")
let p = Q.payload(qr!)
check("payload 键齐全", p["v"] as? Int == 1 && p["id"] as? String == "ccr-1a27375d56c" && p["from"] as? String == "bot"
          && p["name"] as? String == "jarvis" && p["kind"] as? String == "text" && p["part"] as? Bool == false
          && p["text"] as? String == "方案 B 的显存估算是 92 GB" && p["att"] == nil)
let pf = Q.payload(qf)
check("文件 payload 带 att、不带 text", (pf["att"] as? [String: String]) == ["id": "f-1", "kind": "file", "name": "report.md"]
          && pf["text"] == nil)
let bigQ = CCQuoteRef(id: "ccr-1", from: "bot", name: "j", kind: "text", text: s3000)
let va = Q.voiceAttribute(bigQ)
let vo = (try? JSONSerialization.jsonObject(with: Data(va.utf8))) as? [String: Any]
check("语音 attribute：整条只送 200 字", (vo?["text"] as? String)?.count == 200)
let partQ = CCQuoteRef(id: "ccr-1", from: "bot", name: "j", kind: "text", part: true, text: s3000)
let vp = (try? JSONSerialization.jsonObject(with: Data(Q.voiceAttribute(partQ).utf8))) as? [String: Any]
check("语音 attribute：选中的一段送 1500", (vp?["text"] as? String)?.count == 1500 && vp?["part"] as? Bool == true)
check("语音 attribute 1500 中文字也在 5 KB 内（T4 要测的量级）", Q.voiceAttribute(partQ).utf8.count < 5000)
check("cc.caps 有 quote", Q.supportsQuote(capsRaw: #"["quote"]"#) && Q.supportsQuote(capsRaw: #"["x","quote"]"#))
check("cc.caps 没有 / 坏的 / 老服务端 → false", !Q.supportsQuote(capsRaw: nil) && !Q.supportsQuote(capsRaw: "[]")
          && !Q.supportsQuote(capsRaw: "quote") && !Q.supportsQuote(capsRaw: #"{"quote":1}"#))
let postReq = CCAttachRules.postRequest(cid: "c1", text: " 这个很好 ", atts: [], quote: Q.payload(qr!))
let po = (try? JSONSerialization.jsonObject(with: Data(postReq.utf8))) as? [String: Any]
check("cc.post 带 quote 字段", (po?["quote"] as? [String: Any])?["id"] as? String == "ccr-1a27375d56c"
          && po?["text"] as? String == "这个很好" && (po?["atts"] as? [Any])?.isEmpty == true)
check("cc.post 不带引用时没有 quote 键（老格式不变）",
      CCAttachRules.postRequest(cid: "c1", text: "x", atts: ["a"]) == #"{"atts":["a"],"cid":"c1","text":"x"}"#)

// ③ 标题行
func T(_ from: String, _ kind: String, part: Bool = false) -> String {
    Q.title(CCQuoteRef(id: "i", from: from, name: "", kind: kind, part: part ? true : nil, text: "x",
                       att: (kind == "file" || kind == "image") ? .init(id: "a", kind: kind, name: "n") : nil))
}
check("标题：你的回复 / 一段", T("bot", "text") == "[引用消息 · 你的回复]" && T("bot", "text", part: true) == "[引用消息 · 你的回复中的一段]")
check("标题：我说的 / 语音转写", T("me", "text") == "[引用消息 · 我说的]" && T("me", "voice") == "[引用消息 · 我说的（语音转写）]")
check("标题：提示", T("notice", "text") == "[引用消息 · 提示]")
check("标题：文件 / 图片 × 你 / 我", T("bot", "file") == "[引用消息 · 你发的文件]" && T("bot", "image") == "[引用消息 · 你发的图片]"
          && T("me", "file") == "[引用消息 · 我发的文件]" && T("me", "image") == "[引用消息 · 我发的图片]")
check("> 块：空行写 >", Q.quoteLines("a\n\nb") == "> a\n>\n> b")

// ④ 降级
let folded = Q.fold(CCQuoteRef(id: "ccr-1", from: "bot", name: "j", kind: "text", text: "第一行\n第二行"), body: "这个很好")
check("折进正文：飞书格式", folded == "[引用消息 · 你的回复]\n> 第一行\n> 第二行\n\n这个很好")
let longBody = String(repeating: "正", count: 1500)
let f2 = Q.fold(bigQ, body: longBody)
check("折进正文：整条 ≤ 2000、正文一字不少、引用被截", f2 != nil && f2!.count <= 2000 && f2!.hasSuffix("\n\n" + longBody)
          && f2!.hasPrefix("[引用消息 · 你的回复]\n> 头"))
check("正文本身超 2000 → nil", Q.fold(qr!, body: String(repeating: "x", count: 2001)) == nil)
check("文件折进正文写名字", Q.fold(qf, body: "第三节展开") == "[引用消息 · 你发的文件 report.md]\n\n第三节展开")
let full2000 = String(repeating: "满", count: 1990)
let f3 = Q.fold(qr!, body: full2000)
check("正文快满：引用截没了也要发得出去", f3 != nil && f3!.count <= 2000 && f3!.hasSuffix(full2000))

// ⑤ 认前缀
let sp = Q.splitPrefixed("[引用消息]\n> 原来那句\n> 第二行\n\n这个再改改")
check("飞书原生：拆出引用 ＋ 正文、当 bot 的文字、没 id", sp?.body == "这个再改改" && sp?.quote.body == "原来那句\n第二行"
          && sp?.quote.from == "bot" && sp?.quote.id == "" && sp?.quote.kind == "text")
let sp2 = Q.splitPrefixed("💬 飞书：[引用消息]\n> 原来\n\n改")
check("带来源标签：标签留在正文前", sp2?.body == "💬 飞书：改" && sp2?.quote.body == "原来")
let sp3 = Q.splitPrefixed(folded!)
check("降级写法往返：from / kind / 正文都对", sp3?.body == "这个很好" && sp3?.quote.from == "bot"
          && sp3?.quote.body == "第一行\n第二行")
let sp4 = Q.splitPrefixed("[引用消息 · 我说的（语音转写）]\n> 嗯\n\n好")
check("降级写法：我说的语音", sp4?.quote.from == "me" && sp4?.quote.kind == "voice" && sp4?.quote.name == "我")
let sp5 = Q.splitPrefixed("[引用消息 · 你发的文件 report.md]\n\n第三节展开")
check("降级写法：文件名拆得出来", sp5?.quote.kind == "file" && sp5?.quote.att?.name == "report.md" && sp5?.body == "第三节展开")
check("正文中间提到不拆", Q.splitPrefixed("我说过 [引用消息] 要这样写\n> x\n\ny") == nil)
check("没有引用块不拆", Q.splitPrefixed("[引用消息]\n\n正文") == nil && Q.splitPrefixed("普通一句") == nil)
let sp6 = Q.splitPrefixed("[引用消息 · 你的回复中的一段]\n> 片段\n>\n> 下段\n\n正文")
check("选段标题 → part；空引用行还原成空行", sp6?.quote.isPart == true && sp6?.quote.body == "片段\n\n下段")

// ⑥ 显示
check("预览：bot 文字去 markdown", Q.preview(CCQuoteRef(id: "i", from: "bot", name: "jarvis", kind: "text",
                                                     text: "**结论**：用 `FSDP`\n- 第一\n- 第二")) == "jarvis：结论：用 FSDP 第一 第二")
check("预览：我 / 语音", Q.preview(qv!) == "我：[语音] 帮我看下天气")
check("预览：文件 / 图片", Q.preview(qf) == "jarvis：📄 report.md"
          && Q.preview(Q.make(att: img, lineID: "x", agent: false, botName: "j")) == "我：[图片]")
check("预览：飞书前缀拆出来的没名字写「引用」", Q.preview(sp!.quote) == "引用：原来那句 第二行")
check("链接只留字", Q.plain("看 [文档](https://x/y) 吧") == "看 文档 吧")

// ⑥b 12-16 返工：引用条 / 引用块的字先截短，长按预览截短且不露半截 markdown
let hugeText = String(repeating: "很长的回复内容", count: 500)
let longQ = CCQuoteRef(id: "i", from: "bot", name: "jarvis", kind: "text", text: hugeText)
let pv = Q.preview(longQ)
check("预览：长回复截到 120 字、末尾「…」、开头仍是「谁：」", pv.count == Q.previewMax && pv.hasSuffix("…") && pv.hasPrefix("jarvis：很长"))
check("预览：短的不加「…」", !Q.preview(qv!).hasSuffix("…"))
check("snip：正好 limit 字不截", Q.snip("一二三", limit: 3) == "一二三" && Q.snip("一二三四", limit: 3) == "一二…")
check("snip：去首尾空白", Q.snip("  一二  \n", limit: 10) == "一二")
check("长按预览：短文原样（保留换行）", Q.menuPreview("第一行\n第二行") == "第一行\n第二行")
let mp = Q.menuPreview(hugeText)
check("长按预览：长文截到 300 字加「…」", mp.count == Q.menuPreviewMax && mp.hasSuffix("…"))
let cut = Q.menuPreview(String(repeating: "字", count: 290) + "**粗体在截断点上很长很长很长很长很长**", limit: 300)
check("长按预览：截在 ** 中间时去掉落单的 **", cut.components(separatedBy: "**").count % 2 == 1 && cut.hasSuffix("…"))
let cut2 = Q.menuPreview("前面 **完整粗体** " + String(repeating: "字", count: 400))
check("长按预览：成对的 ** 不动", cut2.components(separatedBy: "**").count == 3)

// ⑦ 数据包 / 影子行 / 聊天记录
let pkt = Data(#"{"v":1,"id":"cca-q1","quote":{"id":"ccr-1","from":"bot","name":"jarvis","kind":"text","text":"预览"}}"#.utf8)
check("cc.line.quote 解析", Q.parseLine(pkt)?.id == "cca-q1" && Q.parseLine(pkt)?.quote.body == "预览")
check("cc.line.quote 坏包 → nil", Q.parseLine(Data(#"{"id":"x","quote":{"id":"a","from":"x","kind":"text","text":"t"}}"#.utf8)) == nil
          && Q.parseLine(Data("nope".utf8)) == nil)
check("影子行 quote：图片没 att 不认、文字没 text 不认",
      CCQuoteRef.parse(["id": "a", "from": "me", "kind": "image"]) == nil
          && CCQuoteRef.parse(["id": "a", "from": "me", "kind": "text"]) == nil
          && CCQuoteRef.parse(["id": "a", "from": "me", "kind": "file", "att": ["id": "f-1", "name": "r"]])?.att?.name == "r")
check("part 只有 true 才记", CCQuoteRef.parse(["id": "a", "from": "bot", "kind": "text", "text": "t", "part": false])?.part == nil)
let page = CCChatSyncRules.parse(#"{"ok":true,"lines":[{"id":"cca-q1","ts":1797300000,"side":"user","source":"app","text":"这个很好","voice_ref":"","seq":1,"quote":{"id":"ccr-1","from":"bot","name":"jarvis","kind":"text","text":"预览"}},{"id":"ccv-C9","ts":1797300001,"side":"user","source":"voice","text":"再改改","voice_ref":"C9","seq":2,"quote":{"id":"ccr-2","from":"bot","name":"jarvis","kind":"text","text":"x"}},{"id":"cca-mine","ts":1797300002,"side":"user","source":"app","text":"我本机发的","voice_ref":"","seq":3,"quote":{"id":"ccr-3","from":"bot","name":"j","kind":"text","text":"y"}}],"more":false,"last_seq":3,"head_seq":3}"#)
check("补拉行解析 quote", page?.rows.map { $0.quote?.id } == ["ccr-1", "ccr-2", "ccr-3"])
let got = CCChatSyncRules.lines(from: page?.rows ?? [], local: [], clipIDs: [], ownCIDs: ["mine"])
check("补拉行 → 聊天行带 quote（文字、另一台设备语音）", got.map(\.id) == ["cca-q1", "ccv-C9"]
          && got[0].quote?.id == "ccr-1" && got[1].quote?.id == "ccr-2")
check("本机 cc.post 发的纯文字（cca-<cid>，没附件）也跳过", !got.contains { $0.id == "cca-mine" })

// 聊天记录合并：实时那条（没 quote）不冲掉本机记下的
let hist = CCChatHistory.shared
let room = "quote-test-\(UUID().uuidString.prefix(6))"
hist.record(room: room, [L(id: "cca-k", date: t0, agent: false, text: "这个很好", quote: qr)])
hist.record(room: room, [L(id: "cca-k", date: t0, agent: false, text: "这个很好")])
check("实时那条没 quote，不冲掉本机那份", hist.lines(room: room).first?.quote == qr)
hist.record(room: room, [L(id: "cca-k", date: t0, agent: false, text: "这个很好", quote: qv)])
check("后来知道的 quote 不一样就覆盖", hist.lines(room: room).first?.quote == qv)
let roundTrip = try? JSONDecoder().decode(L.self, from: JSONEncoder().encode(L(id: "a", date: t0, agent: false, text: "t", quote: qf)))
check("Line 带 quote 存盘往返不丢", roundTrip?.quote == qf)
let oldJSON = #"{"id":"a","date":0,"agent":false,"text":"t"}"#
check("老数据没有 quote 键照样能读", (try? JSONDecoder().decode(L.self, from: Data(oldJSON.utf8)))?.quote == nil)

// ⑧ 跳回
let rows: [Q.Candidate] = [
    .init(rowID: "m-ccr-1a27375d56c", lineID: "ccr-1a27375d56c", mine: false, text: "方案 B 的显存估算是 92 GB"),
    .init(rowID: "m-UUID-LOCAL", lineID: "UUID-LOCAL", mine: true, text: "我打的字，开头四十个字以内都要对得上，后面随便"),
    .init(rowID: "c-CLIP", lineID: "ccv-CLIP", mine: true, text: "语音"),
]
check("按 id 找", Q.target(qr!, in: rows) == "m-ccr-1a27375d56c")
check("本机语音按 ccv-<clip> 找到 c- 行", Q.target(Q.make(clipID: "CLIP", transcript: "语音")!, in: rows) == "c-CLIP")
let myTyped = CCQuoteRef(id: "cca-SERVER-STREAM", from: "me", name: "我", kind: "text", text: "我打的字，开头四十个字以内都要对得上，后面随便")
check("自己打的字 id 对不上 → 按开头 40 字找", Q.target(myTyped, in: rows) == "m-UUID-LOCAL")
let botMiss = CCQuoteRef(id: "ccr-gone", from: "bot", name: "j", kind: "text", text: "方案 B 的显存估算是 92 GB")
check("bot 回复 id 找不到 → nil（不按字猜，弹「原消息不在本机」）", Q.target(botMiss, in: rows) == nil)
check("没 id 的（飞书前缀）→ nil", Q.target(sp!.quote, in: rows) == nil)

// nonisolated：数据包在 RoomDelegate 回调（nonisolated）里分流，topic 和解析要能从那边读（编译期断言）
nonisolated func fromNonisolated() -> String {
    Q.lineTopic + (Q.parseLine(pkt)?.id ?? "") + String(Q.supportsQuote(capsRaw: #"["quote"]"#))
}
check("从 nonisolated 上下文能读 topic / 解析", fromNonisolated() == "cc.line.quotecca-q1true")

print("CCQuoteRules: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
