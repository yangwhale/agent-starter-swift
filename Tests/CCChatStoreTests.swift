// CCChatStore（设计稿 CloseCrab docs/app-chat-pipeline-design.md §4.6 / §4.7 / §4.9）的纯逻辑。
//
// 跑法：
//   mkdir -p /tmp/swtest-store && cp VoiceAgent/CloseCrab/{CCChatHistory,CCReactionRules,CCChatStore}.swift /tmp/swtest-store/
//   cp Tests/CCChatStoreTests.swift /tmp/swtest-store/main.swift
//   docker run --rm -v /tmp/swtest-store:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor *.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond { passed += 1 } else { failed += 1; print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")") }
}

func bot(_ id: String, _ text: String, o: Int, trev: Int? = nil, rrev: Int? = nil, r: [String]? = nil, log: String? = nil) -> CCServerLine {
    CCServerLine(id: id, side: .bot, text: text, reactions: r, log: log, oseq: o, trev: trev ?? o, rrev: rrev, ts: Double(o) / 1000)
}

// ① 合并交换律：同一批已确认行任意顺序到达，结果一样
do {
    let lines = [bot("ccr-a", "一", o: 100), bot("ccr-b", "二", o: 200), bot("ccr-c", "三", o: 300),
                 bot("ccr-b", "二二", o: 200, trev: 250), bot("ccr-a", "一", o: 100, rrev: 260, r: ["👍"])]
    var results = Set<String>()
    func perms(_ a: [CCServerLine]) -> [[CCServerLine]] {
        if a.count <= 1 { return [a] }
        return a.indices.flatMap { i -> [[CCServerLine]] in
            var rest = a; let x = rest.remove(at: i)
            return perms(rest).map { [x] + $0 }
        }
    }
    for p in perms(lines) {
        let s = CCChatStore()
        for l in p { s.apply(l) }
        results.insert(s.ids.map { "\($0)=\(s.item($0)!.text)|\(s.item($0)!.reactions ?? [])" }.joined(separator: ","))
    }
    check("120 种到达顺序结果相同", results.count == 1, "\(results)")
    check("结果对", results.first == "ccr-a=一|[\"👍\"],ccr-b=二二|[],ccr-c=三|[]", results.first ?? "")
}

// ② 旧版本不覆盖新版本；截短版不覆盖完整版；不带表情的数据不吃掉表情
do {
    let s = CCChatStore()
    s.apply(bot("ccr-x", "完整正文", o: 10, trev: 20))
    s.apply(bot("ccr-x", "旧", o: 10, trev: 15))
    check("旧 trev 不覆盖", s.item("ccr-x")?.text == "完整正文")
    var cut = bot("ccr-x", "完整", o: 10, trev: 20); cut.cut = true
    s.apply(cut)
    check("同 trev 截短版不覆盖完整版", s.item("ccr-x")?.text == "完整正文" && s.item("ccr-x")?.cut == false)
    s.applyReactions(id: "ccr-x", ["❤️"], rrev: 30)
    s.apply(bot("ccr-x", "完整正文更长", o: 10, trev: 40))
    check("正文更新不吃掉表情", s.item("ccr-x")?.reactions == ["❤️"] && s.item("ccr-x")?.text == "完整正文更长")
    s.applyReactions(id: "ccr-x", [], rrev: 25)
    check("旧 rrev 不覆盖表情", s.item("ccr-x")?.reactions == ["❤️"])
    s.applyReactions(id: "ccr-x", [], rrev: 50)
    check("新 rrev 能撤掉表情", s.item("ccr-x")?.reactions == nil)
}

// ③ 待发尾段：永远在已确认段下面；回执不挪位置；回执期间来了更大 oseq 的行，留在它下面
do {
    let s = CCChatStore()
    s.apply(bot("ccr-1", "a", o: 100))
    s.sendLocal(id: "cca-m1", text: "hi")
    s.sendLocal(id: "cca-m2", text: "hi")
    s.apply(bot("ccr-2", "b", o: 200))
    check("补来的行插在待发行上面", s.ids == ["ccr-1", "ccr-2", "cca-m1", "cca-m2"], "\(s.ids)")
    var got: [CCChatStore.Change] = []
    s.onChange = { got += $0 }
    s.apply(CCServerLine(id: "cca-m1", state: "received", oseq: 150, trev: 150, ts: 0.15))
    check("回执位置不变", s.ids == ["ccr-1", "ccr-2", "cca-m1", "cca-m2"], "\(s.ids)")
    check("回执只改一行、不改高度", got == [.update(id: "cca-m1", height: false)], "\(got)")
    check("回执后排序键 ≥ 已确认最大键 ＋ 1", (s.item("cca-m1")?.key ?? 0) == 201 && s.item("cca-m1")?.send == .sent)
    s.apply(CCServerLine(id: "cca-m2", state: "submitted", oseq: 160, trev: 160, ts: 0.16))
    check("第二条回执也在原位", s.ids == ["ccr-1", "ccr-2", "cca-m1", "cca-m2"])
    s.apply(CCServerLine(id: "cca-m2", state: "failed", trev: 170))
    check("状态 failed 改成失败、正文保留", s.item("cca-m2")?.send == .failed && s.item("cca-m2")?.text == "hi")
}

// ④ 来一条只动一行（铁律三）：插入只发一个 insert
do {
    let s = CCChatStore()
    for i in 0 ..< 200 { s.apply(bot("ccr-\(i)", "x\(i)", o: 1000 + i)) }
    var got: [CCChatStore.Change] = []
    s.onChange = { got += $0 }
    s.apply(bot("ccr-new", "新", o: 5000))
    check("新行只发一个 insert 到末尾", got == [.insert(id: "ccr-new", index: 200)], "\(got)")
    got = []
    s.apply(bot("ccr-mid", "补拉中间", o: 1100))
    check("中间插入按 oseq 落位", got == [.insert(id: "ccr-mid", index: 101)], "\(got)")
}

// ⑤ 待挂：附属物先到、行后到，行第一次出现就是完整的
do {
    let s = CCChatStore()
    s.applyReactions(id: "ccr-p", ["👍"], rrev: 9)
    s.applyAtts(id: "ccr-p", [CCAttachMeta(id: "a1", kind: "image", name: "x.png", mime: "image/png", size: 1)])
    check("没行时不上屏", s.ids.isEmpty && s.parked["ccr-p"] != nil)
    var got: [CCChatStore.Change] = []
    s.onChange = { got += $0 }
    s.apply(bot("ccr-p", "图", o: 5))
    check("行到时带着表情和附件、只发一个 insert", s.item("ccr-p")?.reactions == ["👍"] && s.item("ccr-p")?.hasAtts == true
        && got == [.insert(id: "ccr-p", index: 0)])
}

// ⑥ 只写一次：附件 / 引用 / log 不被后来的覆盖
do {
    let s = CCChatStore()
    s.apply(bot("ccr-l", "x", o: 1, log: "L1"))
    s.apply(bot("ccr-l", "xy", o: 1, trev: 5, log: "L2"))
    check("log 只写一次", s.item("ccr-l")?.turnLog == "L1" && s.item("ccr-l")?.text == "xy")
}

// ⑦ 墓碑、同号排序、设备时钟无关
do {
    let s = CCChatStore()
    s.apply(bot("ccr-b", "b", o: 7))
    s.apply(bot("ccr-a", "a", o: 7))
    check("同 oseq 按 id 排", s.ids == ["ccr-a", "ccr-b"])
    s.apply(CCServerLine(id: "ccr-a", state: "deleted"))
    check("deleted 移除", s.ids == ["ccr-b"])
}

// ⑧ 解析：影子行 / 实时属性
do {
    let d: [String: Any] = ["id": "ccv-C1", "ts": 1.5, "side": "user", "source": "voice", "text": "开灯", "voice_ref": "C1",
                            "seq": 9, "oseq": 7, "trev": 8, "rrev": 0, "state": "submitted", "reactions": ["👍": 2.0]]
    let l = CCServerLine.parse(d)
    check("影子行解析", l?.oseq == 7 && l?.trev == 8 && l?.side == .mine && l?.voiceRef == "C1" && l?.text == "🎤 开灯"
        && l?.reactions == ["👍"] && l?.state == "submitted")
    let v = CCServerLine.live(id: "ccr-1a-2b", text: " 你好 ", attributes: ["cc.oseq": "11", "cc.trev": "12", "cc.rrev": "0",
                                                                         "cc.ts": "1.25", "cc.log": "LOG"])
    check("实时属性解析", v.oseq == 11 && v.trev == 12 && v.rrev == 0 && v.ts == 1.25 && v.log == "LOG" && v.text == "你好" && v.side == .bot)
}

// ⑨ 持久化往返
do {
    let s = CCChatStore()
    s.apply(bot("ccr-1", "a", o: 1))
    s.sendLocal(id: "cca-z", text: "待发")
    s.headSeq = 42; s.ready = true
    let data = try! JSONEncoder().encode(s.snapshot())
    let t = CCChatStore()
    t.restore(try! JSONDecoder().decode(CCChatStore.Snapshot.self, from: data))
    check("往返后一致", t.ids == s.ids && t.item("cca-z")?.send == .pending && t.headSeq == 42 && t.ready)
}

// ⑩ 服务端永远不会有的本机行（没人声的语音、老服务端）：落定后不再钉在最底下（Chris 12-17 01:02）
do {
    let s = CCChatStore()
    s.apply(bot("ccr-1", "a", o: 1_000))
    s.sendLocal(id: "ccv-C1", text: "没听到声音", voiceRef: "C1", now: 2.0)
    s.apply(bot("ccr-2", "b", o: 3_000))
    check("没落定前在待发尾段", s.ids == ["ccr-1", "ccr-2", "ccv-C1"], "\(s.ids)")
    s.settleLocal("ccv-C1")
    check("落定后进已确认段、不在待发尾段", s.item("ccv-C1")?.key != nil && s.ids.last == "ccv-C1")
    s.apply(bot("ccr-3", "c", o: 9_000))
    check("之后来的行排在它下面（不再钉在最底下）", s.ids == ["ccr-1", "ccr-2", "ccv-C1", "ccr-3"], "\(s.ids)")
    s.sendLocal(id: "cca-p", text: "待发")
    s.apply(bot("ccr-4", "d", o: 10_000))
    check("真正待发的仍在尾段", s.ids.last == "cca-p")
}

// ⑩b 没发出去 / 已取消的本机行：按自己的时间归位，后来的消息排在它下面（Chris 12-21 22:05）
do {
    for bad in [CCChatItem.Send.failed, .cancelled] {
        let s = CCChatStore()
        s.apply(bot("ccr-1", "a", o: 1_000))
        s.sendLocal(id: "cca-x", text: "没发出去", now: 2.0)
        s.setSend("cca-x", bad, error: "没发出去（not_ready）")
        check("\(bad)：进已确认段（有排序键）", s.item("cca-x")?.key != nil)
        check("\(bad)：状态保留（重发键还在）", s.item("cca-x")?.send == bad)
        s.apply(bot("ccr-2", "b", o: 9_000))
        check("⭐ \(bad)：后来的 bot 回复排在它下面", s.ids == ["ccr-1", "cca-x", "ccr-2"], "\(s.ids)")
        s.sendLocal(id: "cca-y", text: "新的待发", now: 10.0)
        check("\(bad)：新的待发仍在尾段", s.ids.last == "cca-y")
        // 点重发成功：服务端那一行按 id 合并，位置不变
        s.setSend("cca-x", .pending)
        s.apply(CCServerLine(id: "cca-x", side: .mine, text: "没发出去", state: "done", oseq: 12_000, trev: 1, ts: 12))
        check("\(bad)：重发成功后位置不变", Array(s.ids.prefix(3)) == ["ccr-1", "cca-x", "ccr-2"], "\(s.ids)")
    }
    // 待发中、还没失败的不动
    let s = CCChatStore()
    s.sendLocal(id: "cca-p", text: "待发")
    s.setSend("cca-p", .unconfirmed)
    check("未确认的仍在待发尾段", s.item("cca-p")?.key == nil)
}

// ⑪ 只删本机：删掉后补拉再带回来也不上屏；删除表随快照往返
do {
    let s = CCChatStore()
    s.sendLocal(id: "ccv-OLD", text: "没听到声音", voiceRef: "OLD", now: 1.0)
    s.removeLocal("ccv-OLD")
    check("删掉后不在列表", s.item("ccv-OLD") == nil && !s.ids.contains("ccv-OLD"))
    s.apply(CCServerLine(id: "ccv-OLD", side: .mine, text: "🎤 （没听到声音）", oseq: 5, trev: 5, ts: 1))
    check("补拉带回来也不上屏", s.item("ccv-OLD") == nil)
    let t = CCChatStore()
    t.restore(try! JSONDecoder().decode(CCChatStore.Snapshot.self, from: try! JSONEncoder().encode(s.snapshot())))
    t.apply(CCServerLine(id: "ccv-OLD", side: .mine, text: "x", oseq: 5, trev: 5, ts: 1))
    check("删除表随快照往返", t.item("ccv-OLD") == nil)
    let old = #"{"v":1,"items":[],"parked":{},"headSeq":0,"ready":true,"localCounter":0}"#
    check("老快照（没有删除表）照样能读", (try? JSONDecoder().decode(CCChatStore.Snapshot.self, from: Data(old.utf8))) != nil)
}

// ⑯ 按住说话送达判定（Chris 12-17 13:54 / 14:55 / 14:56）
do {
    typealias D = CCVoiceDelivery
    check("阈值 5 秒、每秒问一次", D.deadline == 5 && D.pollEvery == 1)
    // 只有服务端明确 gone、且发完超过 5 秒才算没有送达
    check("gone 4.9 秒还在等", D.decide(.gone, age: 4.9, serverAcks: true, echoed: false, rejected: false) == .waitAgain)
    check("gone 5 秒没有送达", D.decide(.gone, age: 5, serverAcks: true, echoed: false, rejected: false) == .undelivered)
    // pending（在收 / 在转写）、问不到、影子没加载完：永远不判没有送达，只转圈；太久先不问
    for st in [D.Status.pending, .noAnswer, .unknown] {
        check("\(st) 60 秒只转圈", D.decide(st, age: 60, serverAcks: true, echoed: false, rejected: false) == .waitAgain)
        check("\(st) 超上限先不问（不判没有送达）", D.decide(st, age: 181, serverAcks: true, echoed: false, rejected: false) == .pauseAsking)
    }
    // 转写回传过 ＝ 服务端收到过：永远不判没有送达
    check("回传过：gone 也不判没有送达", D.decide(.gone, age: 100, serverAcks: true, echoed: true, rejected: false) == .settle)
    check("回传过：pending 等着", D.decide(.pending, age: 100, serverAcks: true, echoed: true, rejected: false) == .waitAgain)
    check("老「没听到声音」行 10 分钟以上清掉", D.decide(.gone, age: 601, serverAcks: true, echoed: true, rejected: true) == .remove)
    check("新的「没听到声音」行不清", D.decide(.gone, age: 30, serverAcks: true, echoed: true, rejected: true) == .settle)
    // 老服务端（没有 voiceack）：转写期间也回 gone，分不清 ⇒ 不报没有送达
    check("老服务端不报没有送达", D.decide(.gone, age: 100, serverAcks: false, echoed: false, rejected: false) == .settle)
    check("老服务端 5 秒内等", D.decide(.gone, age: 3, serverAcks: false, echoed: false, rejected: false) == .waitAgain)
    check("状态字认读", D.status("pending") == .pending && D.status("gone") == .gone
          && D.status("unknown") == .unknown && D.status(nil) == .noAnswer && D.status("line") == .noAnswer)

    // 14:55 的根因：转写完服务端推「已交给 bot」，本机那行还没序号 ⇒ 不能从转圈变成已发出（否则冒出删除入口）
    let p = CCChatStore()
    p.sendLocal(id: "ccv-P", text: "", voiceRef: "P", now: 1.0)
    p.apply(CCServerLine(id: "ccv-P", state: "submitted", trev: 10))
    check("没序号时状态推送不打断转圈", p.item("ccv-P")?.send == .pending)
    check("转圈时没有删除入口", CCChatItem.localDeleteLabel(p.item("ccv-P")!) == nil)
    p.apply(CCServerLine(id: "ccv-P", state: "queued", trev: 11))
    check("排队中照样推得进来", p.item("ccv-P")?.send == .queued)
    check("排队中没有删除入口", CCChatItem.localDeleteLabel(p.item("ccv-P")!) == nil)
    p.apply(CCServerLine(id: "ccv-P", side: .mine, text: "帮我看看", state: "submitted", oseq: 50, trev: 12, ts: 0.05))
    check("拿到那一行 ⇒ 已发出", p.item("ccv-P")?.send == .sent && p.item("ccv-P")?.key != nil)
    // 没序号、不在转圈、超过 1 分钟：老规则会出删除入口，新规则不出
    p.sendLocal(id: "ccv-Q", text: "", voiceRef: "Q", now: 0)
    p.setSend("ccv-Q", .none)
    check("没序号也不出删除入口（只认明确失败）", CCChatItem.localDeleteLabel(p.item("ccv-Q")!) == nil)

    // 删除入口文字
    var it = CCChatItem(id: "ccv-X", side: .mine, text: "（没听到声音）", ts: 0)
    it.send = .failed
    check("没听到声音 · 删除", CCChatItem.localDeleteLabel(it) == "没听到声音 · 删除")
    it.text = "（没识别出来）"
    check("没识别出来 · 删除", CCChatItem.localDeleteLabel(it) == "没识别出来 · 删除")
    it.error = D.undeliveredError
    check("语音没有送达", CCChatItem.localDeleteLabel(it) == "没有送达 · 删除")
    it.error = "没发出去"
    check("语音没发出去 ⇒ 没有送达", CCChatItem.localDeleteLabel(it) == "没有送达 · 删除")
    var t = CCChatItem(id: "cca-X", side: .mine, text: "打字", ts: 0)
    t.send = .failed
    check("打字失败 ⇒ 没有送达", CCChatItem.localDeleteLabel(t) == "没有送达 · 删除")
    t.send = .cancelled
    check("已取消不走这行（另有已取消 · 重发 · 删除）", CCChatItem.localDeleteLabel(t) == nil)
    t.send = .sent
    check("已发出不出", CCChatItem.localDeleteLabel(t) == nil)
    var b = CCChatItem(id: "ccr-X", side: .bot, text: "x", ts: 0)
    b.send = .failed
    check("bot 行不出", CCChatItem.localDeleteLabel(b) == nil)

    // 仓库：判了没有送达之后服务端其实有这一行（第一次只是慢 / 补发到了）⇒ 以服务端为准，变回已发出、错误清掉
    let s = CCChatStore()
    s.apply(CCServerLine(id: "ccr-1", side: .bot, text: "前面一条", oseq: 100, trev: 100, ts: 0.1))
    s.sendLocal(id: "ccv-A", text: "", voiceRef: "A", now: 1.0)
    s.setSend("ccv-A", .failed, error: D.undeliveredError)
    check("没有送达：失败、按自己的时间归位（12-21 起不再钉在待发尾段）", s.item("ccv-A")?.send == .failed
          && s.item("ccv-A")?.key != nil && s.item("ccv-A")?.oseq == nil && s.ids == ["ccr-1", "ccv-A"])
    s.apply(CCServerLine(id: "ccv-A", side: .mine, text: "帮我看下天气", state: "submitted", oseq: 200, trev: 200, ts: 0.2))
    check("服务端有这行 ⇒ 已发出、错误清掉", s.item("ccv-A")?.send == .sent && s.item("ccv-A")?.error == nil)
    check("拿到序号、位置不变", s.item("ccv-A")?.oseq == 200 && s.ids == ["ccr-1", "ccv-A"])
    // 排队中的语音：服务端推 queued ⇒ 语音行也是排队中（气泡出小时钟）
    s.sendLocal(id: "ccv-B", text: "", voiceRef: "B", now: 1.1)
    s.apply(CCServerLine(id: "ccv-B", side: .mine, text: "第二段", state: "queued", oseq: 300, trev: 300, ts: 0.3))
    check("语音行排队中", s.item("ccv-B")?.send == .queued)
    s.apply(CCServerLine(id: "ccv-B", state: "submitted", trev: 301))
    check("开跑后排队标记去掉", s.item("ccv-B")?.send == .sent)
    // 没人声：服务端记 rejected ⇒ 仍是失败（只给删除），不因为这条规则变成已发出
    s.sendLocal(id: "ccv-C", text: "", voiceRef: "C", now: 1.2)
    s.setSend("ccv-C", .failed, error: "没发出去")
    s.apply(CCServerLine(id: "ccv-C", side: .mine, text: "（没听到声音）", state: "rejected", oseq: 400, trev: 400, ts: 0.4))
    check("rejected 仍是失败", s.item("ccv-C")?.send == .failed)
    check("rejected 清掉本机的「没发出去」、入口写没听到声音", s.item("ccv-C")?.error == nil
          && CCChatItem.localDeleteLabel(s.item("ccv-C")!) == "没听到声音 · 删除")
    // 老服务端的行不带 state：判过没有送达的语音行拿到服务端那一行照样变已发出
    s.sendLocal(id: "ccv-E", text: "", voiceRef: "E", now: 1.3)
    s.setSend("ccv-E", .failed, error: D.undeliveredError)
    s.apply(CCServerLine(id: "ccv-E", side: .mine, text: "老服务端", oseq: 600, ts: 0.6))
    check("不带 state 也变已发出", s.item("ccv-E")?.send == .sent && s.item("ccv-E")?.error == nil)
}

// ⑰ Mac 列表的行数据带上行的值（Chris 12-17 15:46：Mac 上取消 / 重发后半天不变）
do {
    let s = CCChatStore()
    s.apply(CCServerLine(id: "ccr-1", side: .bot, text: "一", oseq: 100_000, trev: 1, ts: 100))
    s.apply(CCServerLine(id: "cca-2", side: .mine, text: "二", state: "queued", oseq: 200_000, trev: 2, ts: 200))
    s.apply(CCServerLine(id: "ccr-3", side: .bot, text: "三", oseq: 600_000, trev: 3, ts: 600))
    let a = s.displayRows()
    check("顺序与仓库一致", a.map(\.id) == s.ids)
    check("时间行：第一行有、隔 100 秒没有、隔 400 秒有", a.map(\.showTime) == [true, false, true])
    // 只改状态：行数据必须跟着变（ForEach 才会重画这一行）
    s.setSend("cca-2", .cancelled)
    let b = s.displayRows()
    check("取消后行数据变了", a != b && b[1].item.send == .cancelled && a[0] == b[0] && a[2] == b[2])
    s.apply(CCServerLine(id: "cca-2", state: "received", trev: 5))
    let c = s.displayRows()
    check("重发后（服务端改回 received）行数据又变了", c != b && c[1].item.send == .sent)
    s.apply(CCServerLine(id: "cca-2", state: "queued", trev: 6))
    check("再推排队中也变", s.displayRows() != c && s.displayRows()[1].item.send == .queued)
    check("没变化时两次一样（不白重画）", s.displayRows() == s.displayRows())
}

// ⑱ 气泡底下多出 / 少了一行 ⇒ 重量行高（Chris 12-17 15:57：iOS 上新出来的「重发 / 删除」被格子裁掉点不到）
do {
    let s = CCChatStore()
    s.apply(CCServerLine(id: "cca-h", side: .mine, text: "x", state: "queued", oseq: 1, trev: 1, ts: 0.001))
    var got: [CCChatStore.Change] = []
    s.onChange = { got += $0 }
    s.setSend("cca-h", .cancelled)
    check("取消 ⇒ 重量行高", got == [.update(id: "cca-h", height: true)], "\(got)")
    got = []
    s.apply(CCServerLine(id: "cca-h", state: "received", trev: 5))
    check("重发后服务端改回 received ⇒ 已取消那行没了，重量行高", got == [.update(id: "cca-h", height: true)], "\(got)")
    got = []
    s.apply(CCServerLine(id: "cca-h", state: "queued", trev: 6))
    check("已发出 → 排队中只换小时钟，不重量", got == [.update(id: "cca-h", height: false)], "\(got)")
    got = []
    s.apply(CCServerLine(id: "cca-h", state: "cancelled", trev: 7))
    check("状态推送 cancelled ⇒ 重量行高", got == [.update(id: "cca-h", height: true)], "\(got)")
    // 语音：没有送达 ⇒ 多出「没有送达 · 删除」
    s.sendLocal(id: "ccv-h", text: "", voiceRef: "h", now: 1)
    got = []
    s.setSend("ccv-h", .failed, error: CCVoiceDelivery.undeliveredError)
    check("没有送达 ⇒ 重量行高", got == [.update(id: "ccv-h", height: true)], "\(got)")
    got = []
    s.setSend("ccv-h", .pending)
    check("点重发回转圈 ⇒ 删除入口没了，重量行高", got == [.update(id: "ccv-h", height: true)], "\(got)")
}

// ⑲ 堆在底部的旧手势回答气泡（key > oseq）按服务端 oseq 归位，不丢不重，待发尾段保持不动（Chris 12-23 19:14）
do {
    let s = CCChatStore()
    s.apply(bot("ccr-q1", "题1", o: 1000))
    // 模拟旧 bug：本机插行后没核对 oseq，bot 回复先到，随后补拉回旧 oseq 时 key 被推到 maxKey+1
    s.sendLocal(id: "cca-g1", text: "选A1", now: 1.5)
    s.setSend("cca-g1", .sent)
    s.apply(bot("ccr-q2", "题2", o: 2000))
    s.sendLocal(id: "cca-g2", text: "选B2", now: 2.5)
    s.setSend("cca-g2", .sent)
    s.apply(bot("ccr-end", "结束", o: 3000))
    // 补拉返回服务端真实 oseq（1500、2500），但因晚到被 apply 推到底部（key=3001、3002）
    s.apply([
        CCServerLine(id: "cca-g1", side: .mine, text: "选A1", state: "submitted", oseq: 1500, trev: 1, ts: 1.5),
        CCServerLine(id: "cca-g2", side: .mine, text: "选B2", state: "submitted", oseq: 2500, trev: 1, ts: 2.5),
    ])
    // 再加一条真正的待发尾段
    s.sendLocal(id: "cca-pending", text: "正在发", now: 4.0)
    check("修复前两手势气泡堆在结束回复后面", s.ids == ["ccr-q1", "ccr-q2", "ccr-end", "cca-g1", "cca-g2", "cca-pending"], "\(s.ids)")

    var changes: [CCChatStore.Change] = []
    s.onChange = { changes += $0 }
    let fixed = s.realignToServerOrder()
    check("realignToServerOrder 归位 2 条", fixed == 2, "\(fixed)")
    check("归位后严格按服务端 oseq 排布、待发尾段仍在最底", s.ids == ["ccr-q1", "cca-g1", "ccr-q2", "cca-g2", "ccr-end", "cca-pending"], "\(s.ids)")
    check("归位后 key == oseq", s.item("cca-g1")?.key == 1500 && s.item("cca-g2")?.key == 2500)
    check("触发一次 reload 且不丢不重", changes == [.reload] && Set(s.ids).count == 6)
    check("再次调用幂等返回 0", s.realignToServerOrder() == 0)
}

// ⑮ A2UI 卡片行与普通消息共用列表与 (key, id) 排序，匹配服务端 ui 对象格式与 trev 原地替换
do {
    let s = CCChatStore()
    s.apply(bot("ccr-1", "第一条回复", o: 1000))
    let historyCard: [String: Any] = [
        "id": "cck-19b6a1f0c2d-1a2b3c4d",
        "side": "bot",
        "text": "[卡片] 这周先做哪几个？",
        "oseq": 1500,
        "trev": 1500,
        "ts": 1.5,
        "ui": [
            "v": 1,
            "sid": "ccui_demo_multi",
            "kind": "ask_form",
            "state": "open",
            "place": "inline",
            "msgs": [
                ["version": "1.0", "deleteSurface": ["surfaceId": "ccui_demo_multi"]],
                ["version": "1.0", "createSurface": ["surfaceId": "ccui_demo_multi"]],
            ],
        ] as [String: Any],
    ]
    let parsed = CCServerLine.parse(historyCard)
    check("CCServerLine.parse 解析服务端 ui 对象",
          parsed?.uiSid == "ccui_demo_multi" && parsed?.uiKind == "ask_form" && parsed?.uiState == "open"
              && parsed?.uiPlace == "inline" && (parsed?.uiPayload?.contains("createSurface") == true))
    if let parsed { s.apply(parsed) }
    s.apply(bot("ccr-2", "卡片之后的新回复", o: 2000))

    check("卡片按 oseq 夹在两条普通消息中间，不会沉底", s.ids == ["ccr-1", "cck-19b6a1f0c2d-1a2b3c4d", "ccr-2"], "\(s.ids)")

    // 同一行答完后新快照：trev 变大、oseq 不变，原地替换状态与 payload，位置不变
    s.apply(CCServerLine(id: "cck-19b6a1f0c2d-1a2b3c4d", oseq: 1500, trev: 2500,
                         uiSid: "ccui_demo_multi", uiKind: "ask_form", uiState: "answered",
                         uiPlace: "inline", uiPayload: "[{\"version\":\"1.0\"}]"))
    check("新 trev 原地更新状态与快照且不挪位",
          s.ids == ["ccr-1", "cck-19b6a1f0c2d-1a2b3c4d", "ccr-2"]
              && s.item("cck-19b6a1f0c2d-1a2b3c4d")?.uiState == "answered"
              && s.item("cck-19b6a1f0c2d-1a2b3c4d")?.trev == 2500)

    // 旧 trev 迟到包被丢弃
    s.apply(CCServerLine(id: "cck-19b6a1f0c2d-1a2b3c4d", oseq: 1500, trev: 1500,
                         uiSid: "ccui_demo_multi", uiState: "open", uiPayload: "stale"))
    check("旧 trev 快照被丢弃", s.item("cck-19b6a1f0c2d-1a2b3c4d")?.uiState == "answered")

    // 序列化快照后重启恢复，uiItems() 能完整取回供重建 Surface
    let data = try! JSONEncoder().encode(s.snapshot())
    let snap = try! JSONDecoder().decode(CCChatStore.Snapshot.self, from: data)
    let restored = CCChatStore()
    restored.restore(snap)
    let uiRows = restored.uiItems()
    check("重启恢复后卡片顺序和 ui 元数据完整保留",
          restored.ids == ["ccr-1", "cck-19b6a1f0c2d-1a2b3c4d", "ccr-2"]
              && uiRows.count == 1
              && uiRows[0].effectiveUISid == "ccui_demo_multi"
              && uiRows[0].uiKind == "ask_form"
              && uiRows[0].uiState == "answered"
              && uiRows[0].uiPlace == "inline")

    // 本机演示卡：同样落入已确认段按 key 排，之后新消息排到它后面；removeLocalTransient 删除后可再次加入
    restored.appendLocalCard(id: "cck-demo-1", uiSid: "ccui_demo_1", text: "[演示]", uiPayload: "[]", now: 3.0)
    restored.apply(bot("ccr-3", "演示卡后的新消息", o: 4000))
    check("本机卡片与新消息共用排序键，不沉底",
          restored.ids == ["ccr-1", "cck-19b6a1f0c2d-1a2b3c4d", "ccr-2", "cck-demo-1", "ccr-3"], "\(restored.ids)")
    restored.removeLocalTransient("cck-demo-1")
    check("removeLocalTransient 移出列表且不进 deletedLocal",
          restored.item("cck-demo-1") == nil && !restored.deletedLocal.contains("cck-demo-1"))
    // 场景卡 ui_card（带 template、advanced / submitted 状态）
    let sceneCard: [String: Any] = [
        "id": "cck-scene-lesson",
        "side": "bot",
        "text": "[讲课卡] 第 3 节",
        "oseq": 5000,
        "trev": 5000,
        "ts": 5.0,
        "ui": [
            "v": 1,
            "sid": "ccui_demo_lesson",
            "kind": "ui_card",
            "template": "lesson",
            "state": "open",
            "place": "inline",
            "msgs": [["version": "1.0"]],
        ] as [String: Any],
    ]
    if let p2 = CCServerLine.parse(sceneCard) {
        check("解析 ui_card 与 template 字段", p2.uiKind == "ui_card" && p2.uiTemplate == "lesson" && p2.uiState == "open")
        restored.apply(p2)
    }
    restored.apply(CCServerLine(id: "cck-scene-lesson", oseq: 5000, trev: 5100,
                                uiSid: "ccui_demo_lesson", uiKind: "ui_card",
                                uiState: "advanced", uiPlace: "inline", uiTemplate: "lesson",
                                uiPayload: "[{\"version\":\"1.0\"}]"))
    check("ui_card 状态推进至 advanced 并保留 template",
          restored.item("cck-scene-lesson")?.uiState == "advanced"
              && restored.item("cck-scene-lesson")?.uiTemplate == "lesson")
}

// 讲课投屏：卡里已经画了的附件，聊天里那一行不再显示（仓库里还在）
do {
    let id = "lsb73ffb074745ef6a2f62120b"
    let att = CCAttachMeta.parse(["id": id, "kind": "image", "name": "a.png", "mime": "image/png", "size": 10])!
    let other = CCAttachMeta.parse(["id": "f111", "kind": "image", "name": "b.png", "mime": "image/png", "size": 10])!
    func file(_ line: String, _ a: [CCAttachMeta], o: Int) -> CCServerLine {
        CCServerLine(id: line, side: .bot, text: "[图片]", atts: a, oseq: o, trev: o, ts: Double(o) / 1000)
    }
    func card(_ template: String, slash: String) -> CCServerLine {
        CCServerLine(id: "cck-show", side: .bot, text: "[投屏]", oseq: 2000, trev: 2000, ts: 2, uiSid: "s", uiKind: "ui_card",
                     uiState: "open", uiTemplate: template, uiPayload: "[{\"url\":\"cc-file:\(slash)\(slash)\(id)\"}]")
    }
    for slash in ["/", "\\/"] {
        for lines in [[card("show", slash: slash), file("ccf-1", [att], o: 2001)],
                      [file("ccf-1", [att], o: 2001), card("show", slash: slash)]] {
            let s = CCChatStore()
            s.apply(bot("ccr-1", "讲", o: 1000))
            for l in lines { s.apply(l) }
            s.apply(file("ccf-2", [other], o: 2002))
            s.apply(file("ccf-3", [att, other], o: 2003))
            check("投屏过的附件行折叠、别的附件不动", s.shownIDs() == ["ccr-1", "cck-show", "ccf-2", "ccf-3"], "\(s.shownIDs())")
            check("折叠的行仓库里还在", s.item("ccf-1") != nil && s.displayRows().count == 4)
        }
    }
    let s = CCChatStore()
    s.apply([card("lesson", slash: "/"), file("ccf-1", [att], o: 2001)])
    check("不是投屏卡就不折叠", s.shownIDs() == ["cck-show", "ccf-1"], "\(s.shownIDs())")
}

// 投屏卡晚到：排序位置比最新几行靠前，插到讲稿后面、不沉底；历史先带来过的同一行再到一次不重复
do {
    let s = CCChatStore()
    s.apply([bot("ccr-talk", "讲稿", o: 1000), bot("ccr-new", "后来的一行", o: 9000)])
    func card(_ id: String, _ o: Int) -> CCServerLine {
        CCServerLine(id: id, side: .bot, text: "", oseq: o, trev: o, ts: Double(o) / 1000, uiSid: "s-" + id, uiKind: "ui_card",
                     uiState: "open", uiTemplate: "show", uiPayload: "[]")
    }
    s.apply(card("cck-1", 1001))
    s.apply(card("cck-2", 1002))
    s.apply(card("cck-1", 1001))
    check("投屏卡按排序位置插入", s.ids == ["ccr-talk", "cck-1", "cck-2", "ccr-new"], "\(s.ids)")
}

do {
    let s = CCChatStore()
    let fullStage: [String: Any] = [
        "deck": "log1", "fid": "f1", "idx": 1, "total": 2, "kind": "table", "title": "表1",
        "table": ["columns": ["A"], "rows": [["1"]], "n_rows": 1, "n_cols": 1],
    ]
    let fullRow: [String: Any] = [
        "id": "cck-t1", "side": "bot", "text": "md", "log": "log1", "oseq": 100, "trev": 100, "ts": 1.0,
        "ui": ["sid": "t1", "kind": "ui_card", "state": "open", "template": "show", "msgs": [["a": 1]], "stage": fullStage],
    ]
    s.apply(CCServerLine.parse(fullRow)!)
    check("完整卡片写入 uiPayload 与 uiStage", s.item("cck-t1")?.uiPayload != nil && s.item("cck-t1")?.uiStage != nil && s.item("cck-t1")?.turnLog == "log1", "got=\(String(describing: s.item("cck-t1")))")

    let trimmedRow: [String: Any] = [
        "id": "cck-t1", "side": "bot", "text": "md", "log": "log1", "oseq": 100, "trev": 200, "ts": 1.0,
        "ui": ["sid": "t1", "kind": "ui_card", "state": "open", "template": "show", "ui_trimmed": true, "msgs": [["b": 2]],
               "stage": ["deck": "log1", "fid": "f1", "idx": 1, "total": 2, "kind": "table", "title": "表1", "table_cut": true]],
    ]
    s.apply(CCServerLine.parse(trimmedRow)!)
    let after = s.item("cck-t1")
    check("ui_trimmed 不覆盖已有完整 uiPayload", after?.uiPayload?.contains("\"a\"") == true && after?.uiTrimmed != true, "payload=\(after?.uiPayload ?? "nil") trimmed=\(String(describing: after?.uiTrimmed))")
    check("table_cut 不覆盖已有完整 stage.table", after?.uiStage?.contains("\"columns\"") == true && after?.uiStage?.contains("table_cut") == false, "stage=\(after?.uiStage ?? "nil")")

    let freshTrimmed: [String: Any] = [
        "id": "cck-t2", "side": "bot", "text": "降级文本", "log": "log1", "oseq": 101, "trev": 101, "ts": 1.0,
        "ui": ["sid": "t2", "kind": "ui_card", "state": "open", "template": "show", "ui_trimmed": true,
               "stage": ["deck": "log1", "fid": "f2", "idx": 2, "total": 2, "kind": "table", "title": "表2"]],
    ]
    s.apply(CCServerLine.parse(freshTrimmed)!)
    let ft = s.item("cck-t2")
    check("本地缺卡时 ui_trimmed 正常插入并保留 stage", ft?.uiTrimmed == true && ft?.uiPayload == nil && ft?.uiStage?.contains("表2") == true, "ft=\(String(describing: ft))")

    let emptyTextCard = CCServerLine(id: "cck-t3", side: .bot, text: nil, log: "log9", oseq: 102, trev: 102, ts: 1.0, uiSid: "t3", uiTemplate: "show", uiPayload: "[]")
    s.apply(emptyTextCard)
    check("无正文新卡片保留 turnLog", s.item("cck-t3")?.turnLog == "log9", "log=\(s.item("cck-t3")?.turnLog ?? "nil")")

    // MARK: 画板内嵌聊天栏过滤（stageOnly / isShownInLectureStage）
    let sf = CCChatStore()
    let rows: [[String: Any]] = [
        ["id": "cca-1", "side": "user", "source": "app", "text": "App 打字", "oseq": 1, "trev": 1, "ts": 1.0],
        ["id": "ccv-1", "side": "user", "source": "voice", "text": "App 语音", "oseq": 2, "trev": 1, "ts": 2.0],
        ["id": "ccu-v", "side": "user", "source": "voice", "text": "🎙️ 语音助手", "oseq": 3, "trev": 1, "ts": 3.0],
        ["id": "ccu-f", "side": "user", "source": "feishu", "text": "💬 飞书：你好", "oseq": 4, "trev": 1, "ts": 4.0],
        ["id": "ccu-i", "side": "user", "source": "inbox", "text": "📨 chris：hi", "oseq": 5, "trev": 1, "ts": 5.0],
        ["id": "ccr-v", "side": "bot", "source": "voice", "text": "要念的回复", "oseq": 6, "trev": 1, "ts": 6.0],
        ["id": "ccr-a", "side": "bot", "source": "app", "text": "App 回复", "oseq": 7, "trev": 1, "ts": 7.0],
        ["id": "ccr-i", "side": "bot", "source": "inbox", "text": "不该露出的 inbox 回复", "oseq": 8, "trev": 1, "ts": 8.0],
        ["id": "ccn-1", "side": "notice", "source": "inbox", "text": "📬 tommy 回报：✅ 任务完成", "oseq": 9, "trev": 1, "ts": 9.0],
        ["id": "ccm-1", "side": "bot", "source": "app", "text": "讲课模式：已开启", "oseq": 10, "trev": 1, "ts": 10.0],
        ["id": "ccf-1", "side": "bot", "source": "app", "text": "[文件] demo.pdf", "oseq": 11, "trev": 1, "ts": 11.0],
        ["id": "cck-show", "side": "bot", "source": "app", "text": "", "oseq": 12, "trev": 1, "ts": 12.0,
         "ui": ["sid": "s1", "kind": "ui_card", "state": "open", "template": "show", "msgs": []]],
        ["id": "cck-ask", "side": "bot", "source": "app", "text": "", "oseq": 13, "trev": 1, "ts": 13.0,
         "ui": ["sid": "s2", "kind": "ask_form", "state": "open", "msgs": []]],
        ["id": "cck-tbl", "side": "bot", "source": "app", "text": "", "oseq": 14, "trev": 1, "ts": 14.0,
         "ui": ["sid": "s3", "kind": "ui_card", "state": "open", "template": "table", "msgs": []]],
    ]
    for r in rows { sf.apply(CCServerLine.parse(r)!) }
    // 老缓存 / 实时推送未带 cc.source 的兼容路径
    sf.apply(CCServerLine.live(id: "cca-old", text: "老打字", attributes: ["cc.oseq": "15", "cc.trev": "1", "cc.ts": "15"]))
    sf.apply(CCServerLine.live(id: "ccu-old-f", text: "💬 飞书：旧", attributes: ["cc.oseq": "16", "cc.trev": "1", "cc.ts": "16"]))
    sf.apply(CCServerLine.live(id: "ccu-old-v", text: "🎙️ 旧语音", attributes: ["cc.oseq": "17", "cc.trev": "1", "cc.ts": "17"]))
    sf.apply(CCServerLine.live(id: "ccr-old", text: "实时回复", attributes: ["cc.oseq": "18", "cc.trev": "1", "cc.ts": "18"]))
    sf.apply(CCServerLine.live(id: "ccn-old", text: "📨 tommy：完成", attributes: ["cc.oseq": "19", "cc.trev": "1", "cc.ts": "19"]))
    // 实时推送带 cc.source 透传
    sf.apply(CCServerLine.live(id: "ccr-live-i", text: "实时 inbox", attributes: ["cc.oseq": "20", "cc.trev": "1", "cc.ts": "20", "cc.source": "inbox"]))

    let wantStage = ["cca-1", "ccv-1", "ccu-v", "ccr-v", "ccr-a", "cck-show", "cck-ask", "cca-old", "ccu-old-v", "ccr-old"]
    let gotStage = sf.shownIDs(stageOnly: true)
    check("stageOnly 仅保留用户 app/voice、ccr、show、ask_form 并过滤 inbox/notice/feishu/ccm/ccf/table",
          gotStage == wantStage, "got=\(gotStage)")
    check("主聊天页 shownIDs(stageOnly: false) 保持全部 20 行不变",
          sf.shownIDs().count == 20, "count=\(sf.shownIDs().count)")
    check("displayRows(stageOnly: true) 与 shownIDs 一致且保留时间分隔",
          sf.displayRows(stageOnly: true).map(\.id) == wantStage && sf.displayRows(stageOnly: true).first?.showTime == true,
          "got=\(sf.displayRows(stageOnly: true).map(\.id))")
    check("source 字段正确解析自 parse 与 live cc.source",
          sf.item("cca-1")?.source == "app" && sf.item("ccr-live-i")?.source == "inbox" && sf.item("ccr-old")?.source == nil,
          "a=\(sf.item("cca-1")?.source ?? "nil") i=\(sf.item("ccr-live-i")?.source ?? "nil")")

    // MARK: spoken 字段解析、合并与快照兼容（念/显示分离）
    let spParseTrue = CCServerLine.parse(["id": "ccr-sp1", "side": "bot", "text": "念了", "spoken": true, "oseq": 1])
    let spParseFalse = CCServerLine.parse(["id": "ccr-sp0", "side": "bot", "text": "没念", "spoken": false, "oseq": 2])
    let spParseNil = CCServerLine.parse(["id": "ccr-spn", "side": "bot", "text": "老行", "oseq": 3])
    let spParseBad = CCServerLine.parse(["id": "ccr-spb", "side": "bot", "text": "非布尔", "spoken": "1", "oseq": 4])
    check("parse 正确解析 spoken Bool（缺失与非 Bool 为 nil）",
          spParseTrue?.spoken == true && spParseFalse?.spoken == false && spParseNil?.spoken == nil && spParseBad?.spoken == nil,
          "t=\(String(describing: spParseTrue?.spoken)) f=\(String(describing: spParseFalse?.spoken)) n=\(String(describing: spParseNil?.spoken)) b=\(String(describing: spParseBad?.spoken))")

    let spLive1 = CCServerLine.live(id: "ccr-l1", text: "一", attributes: ["cc.spoken": "1", "cc.oseq": "10"])
    let spLive0 = CCServerLine.live(id: "ccr-l0", text: "零", attributes: ["cc.spoken": "0", "cc.oseq": "11"])
    let spLiveNil = CCServerLine.live(id: "ccr-ln", text: "无", attributes: ["cc.oseq": "12"])
    let spLiveOther = CCServerLine.live(id: "ccr-lo", text: "杂", attributes: ["cc.spoken": "true", "cc.oseq": "13"])
    check("live 正确解析 cc.spoken（1/0，其余 nil）",
          spLive1.spoken == true && spLive0.spoken == false && spLiveNil.spoken == nil && spLiveOther.spoken == nil,
          "1=\(String(describing: spLive1.spoken)) 0=\(String(describing: spLive0.spoken)) n=\(String(describing: spLiveNil.spoken)) o=\(String(describing: spLiveOther.spoken))")

    let spStore = CCChatStore()
    spStore.apply([spLive1, spLive0, spLiveNil])
    spStore.apply(CCServerLine.live(id: "ccr-ln2", text: "待补真", attributes: ["cc.oseq": "14"]))
    spStore.apply(CCServerLine(id: "cck-sp", side: .bot, text: nil, spoken: false, oseq: 15, trev: 15, ts: 15, uiSid: "u-sp", uiPayload: "[]"))
    check("新行（含无正文卡片行）正确写入 spoken",
          spStore.item("ccr-l1")?.spoken == true && spStore.item("ccr-l0")?.spoken == false
              && spStore.item("ccr-ln")?.spoken == nil && spStore.item("cck-sp")?.spoken == false)

    var spChanges: [CCChatStore.Change] = []
    spStore.onChange = { spChanges += $0 }
    spStore.apply(CCServerLine(id: "ccr-ln", spoken: false))
    check("已有行 spoken nil -> false 补写并置 height = true",
          spStore.item("ccr-ln")?.spoken == false && spChanges == [.update(id: "ccr-ln", height: true)],
          "sp=\(String(describing: spStore.item("ccr-ln")?.spoken)) ch=\(spChanges)")

    spChanges = []
    spStore.apply(CCServerLine(id: "ccr-ln2", spoken: true))
    check("已有行 spoken nil -> true 补写且不触发重量高",
          spStore.item("ccr-ln2")?.spoken == true && spChanges == [.update(id: "ccr-ln2", height: false)],
          "sp=\(String(describing: spStore.item("ccr-ln2")?.spoken)) ch=\(spChanges)")

    spChanges = []
    spStore.apply(CCServerLine(id: "ccr-ln", spoken: true))
    spStore.apply(CCServerLine(id: "ccr-ln", spoken: nil))
    check("已有行 spoken 写定后不被后续覆盖且无多余变更",
          spStore.item("ccr-ln")?.spoken == false && spChanges.isEmpty,
          "sp=\(String(describing: spStore.item("ccr-ln")?.spoken)) ch=\(spChanges)")

    let spSnap = try! JSONDecoder().decode(CCChatStore.Snapshot.self, from: try! JSONEncoder().encode(spStore.snapshot()))
    let spRestored = CCChatStore()
    spRestored.restore(spSnap)
    let legacyItemJSON = #"{"id":"ccr-leg","side":"bot","text":"旧","ts":1.0,"cut":false,"send":"none","trev":0,"rrev":0,"local":0}"#
    let legacyItem = try? JSONDecoder().decode(CCChatItem.self, from: Data(legacyItemJSON.utf8))
    let ccrUnspoken = CCChatItem(id: "ccr-u", side: .bot, text: "仅显示回复", source: "app", spoken: false, ts: 2.0)
    let ccmInbox = CCChatItem(id: "ccm-i", side: .bot, text: "收件箱汇报", source: "inbox", spoken: false, ts: 3.0)
    check("spoken 快照往返、老快照兼容 nil，且 isShownInLectureStage 不误藏 spoken=false 的 ccr-",
          spRestored.item("ccr-l1")?.spoken == true && spRestored.item("ccr-l0")?.spoken == false
              && legacyItem?.spoken == nil && ccrUnspoken.isShownInLectureStage && !ccmInbox.isShownInLectureStage)
}

print("CCChatStoreTests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
