// 步骤页标题（`CCTurnTitle`，2026-12-14 晚，Chris 21:55：「这一轮一步、这一轮两步，这有什么用呢？看不出任何信息」）。
//
// 要钉住的：
//   ① 标题是这一轮在干什么：去通道标记 / inbox 包装 / 系统事件标记，取第一行第一句，按显示宽度截断加「…」；
//   ② 不是人说的话：`<task-notification>`、结束了还没任务 ⇒「后台汇报」；没结束、任务没到 ⇒「这一轮」；
//      自重启续接留言 ⇒「重启后续接」；
//   ③ 标题里没有步数（「N 步」只留在信息卡片）；
//   ⑤ 服务端给了概括式标题（`title`）就用它，tab 上也不再截；没有（老服务端 / 还没回来 / 失败）才用截断兜底；
//   ④ 开始时刻：今天「21:51」、昨天「昨天 21:51」、今年「12-13 21:51」、往年带年份；跨零点按日历日算。
//
// 样本照 jarvis 12-14 的 Firestore 日志 `user` 原文抄（带标记的老格式）。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCTurnTitle.swift VoiceAgent/CloseCrab/CCTurnSteps.swift \
//     VoiceAgent/CloseCrab/CCTermLines.swift VoiceAgent/CloseCrab/CCChatText.swift /tmp/swtest/
//   cp Tests/CCTurnTitleTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor *.swift -o t && ./t'

import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var total = 0
func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if cond { print("✓ \(name)") } else { failures += 1; print("✗ \(name) \(detail())") }
}

typealias T = CCTurnTitle
func page(_ s: String, settled: Bool = true) -> String { T.short(task: s, settled: settled) }
func tab(_ s: String, settled: Bool = true) -> String { T.short(task: s, settled: settled, columns: T.tabColumns) }

// MARK: ① 真实样本

let chris2155 = "[from: 飞书私聊]\n[channel: voice]\n[当前时间: 2026-12-14 21:55 HKT]\n[from: CloseCrab App · 按住说话]\n一直不太理解你这个页面上面放的这个什么这一轮一部,这一轮两部,这有什么用呢?看不出任何的信息,能放点有用的东西吗?"
let p1 = page(chris2155)
check("21:55 那句：去前缀、截到 15 个汉字＋「…」（共 31 格）", p1 == "一直不太理解你这个页面上面放的…", p1)
check("页面标题不超过 32 格", CCTermLines.width(p1) <= T.pageColumns, "\(CCTermLines.width(p1))")
let t1 = tab(chris2155)
check("tab 更短（约 9 个汉字）", t1 == "一直不太理解你这…" && CCTermLines.width(t1) <= T.tabColumns, t1)

check("短句整句保留、去掉句末问号",
      page("[from: 飞书私聊]\n[channel: voice]\n[当前时间: 2026-12-14 19:29 HKT]\n[from: CloseCrab App · 按住说话]\n当前的任务干得怎么样了呢?")
          == "当前的任务干得怎么样了呢")
check("第一句到句号为止",
      page("[from: CloseCrab App · 按住说话]\n不过你这个文件虽然能打开,但是你的文件浏览器搞得不对,你的 MD 文件就当纯文本打开了。")
          == "不过你这个文件虽然能打开,但是你…", page("[from: x]\n不过你这个文件虽然能打开,但是你的文件浏览器搞得不对,你的 MD 文件就当纯文本打开了。"))
check("口头语「啊,」去掉",
      page("[from: CloseCrab App · 按住说话]\n啊,你再提几个字 agent ,我看看。") == "你再提几个字 agent ,我看看")
check("口头语「好,」去掉", page("[from: x]\n好,再启动下一批 sub agent ,我看两批能不能共存。").hasPrefix("再启动下一批"))
check("不是口头语的两字开头不动（「研究」）", page("[from: x]\n研究,一下这个。") == "研究,一下这个")
check("只有口头语时不吃掉", page("好,") == "好,")

// 双层标记（飞书转 App 的文字）＋ 多行：取第一行
let multi = "[channel: voice]\n[当前时间: 2026-12-14 21:40 HKT]\n[from: 飞书私聊]\n[channel: text]\n[当前时间: 2026-12-14 21:40 HKT]\n[from: CloseCrab App · 图片 1 张]\n你的这个浏览器比较粗糙，没有任何所谓的 language 识别（比如 JSON 的识别）和配色（比如 Python 等）。\n\n我理解这个东西可能不用你自己手搓"
check("双层标记、多行：第一行第一句", page(multi) == "你的这个浏览器比较粗糙，没有任…", page(multi))

// 只有一张图
let img = "[channel: text]\n[当前时间: 2026-12-14 21:44 HKT]\n[from: CloseCrab App · 图片 1 张]\n[Attached image: IMG_20261214_214453_2.jpg (saved at /home/chrisya/.closecrab/app-files/a/IMG.jpg)]"
check("只有图片 ⇒「[图片]」，路径不露", page(img) == "[图片]", page(img))
check("话在前、图在后：取话",
      page("[channel: voice]\n这里的数为啥不准\n[Attached image: img_v3.jpg (saved at /tmp/feishu_rdewfh_p.jpg)]") == "这里的数为啥不准")

// inbox
let inbox = "[channel: text]\n[from: Inbox · tommy]\ntommy 已自重启完成，当前已加载 CloseCrab 提交 94eabf9（含 94eabf9 文字碎片合并），启动和 LiveKit 正常。"
check("inbox：正文以发件人开头就不重复加", page(inbox).hasPrefix("tommy 已自重启完成"), page(inbox))
let inbox2 = "[channel: text]\n[from: Inbox · hulk]\nChris 授权修复北京 Cloudtop 的安全漏洞工单。请通过 ssh 登录处理"
check("inbox：前面加「hulk：」", page(inbox2).hasPrefix("hulk：Chris 授权修复"), page(inbox2))
let merged = "[channel: text]\n[from: Inbox · tommy]\n[本轮有 2 件任务同时到期，合并在一次处理]\n\n【1/2 · 来自 tommy】\n装好了 fe00ce2\n\n【2/2 · 来自 hulk】\n漏洞修完了"
check("inbox 合并包装去掉、取第一件", page(merged) == "tommy：装好了 fe00ce2", page(merged))

// 系统事件
let sys = "[channel: voice]\n[当前时间: 2026-12-14 18:06 HKT]\n[from: 飞书私聊]\n[系统事件] 你刚刚【自己触发了重启】并已恢复，session 健在。下面是你重启前留给自己的续接留言。"
check("自重启续接 ⇒「重启后续接」", page(sys) == "重启后续接" && tab(sys) == "重启后续接", page(sys))
check("别的系统事件：去标记取正文", page("[系统事件] 定时任务到点：看一下卡") == "定时任务到点：看一下卡")

// 服务端已经去过前缀的（新服务端 a4d84eb 起 record.task 就是这样）
check("已经干净的照样处理（「sidebar」后的空格不留在省略号前）", page("12 条都按推荐来，开工 sidebar 第一期") == "12 条都按推荐来，开工 sidebar…",
      page("12 条都按推荐来，开工 sidebar 第一期"))
check("短的原样", page("看到了") == "看到了" && page("大帽山") == "大帽山")

// MARK: 纯英文
check("英文：句点后跟空格才断句", page("Fix the v1.2 build. Then deploy it.") == "Fix the v1.2 build")
let en = page("Please investigate why the websocket reconnect loop keeps spinning forever on iPad")
check("英文太长：断在空格上、不切半个单词", en == "Please investigate why the…", en)
check("英文宽度不超", CCTermLines.width(en) <= T.pageColumns)
check("英文 tab", tab("Hello hello hello hello.") == "Hello hello hello…", tab("Hello hello hello hello."))
check("一个超长英文单词：硬切", page(String(repeating: "a", count: 50)) == String(repeating: "a", count: 31) + "…")

// MARK: markdown / 空白
check("开头的 markdown 标记去掉", page("## 修一下\n内容") == "修一下" && page("- 第一条\n- 第二条") == "第一条")
check("行内反引号和粗体去掉", page("看看 `CCStepsView` 的**标题**") == "看看 CCStepsView 的标题")
check("连续空白压成一个", page("a    b\tc") == "a b c")
check("截断时不留尾巴逗号", page("一二三四五六七八九十一二三四，五六七八九十") == "一二三四五六七八九十一二三四…",
      page("一二三四五六七八九十一二三四，五六七八九十"))

// MARK: ② 后台 / 占位
check("空的、已结束 ⇒ 后台汇报", page("", settled: true) == "后台汇报")
check("空的、还没结束 ⇒ 这一轮（占位）", page("", settled: false) == "这一轮")
check("只有标记、已结束 ⇒ 后台汇报", page("[channel: text]\n[from: 飞书私聊]\n  ", settled: true) == "后台汇报")
check("task-notification ⇒ 后台汇报（没结束也是）",
      page("<task-notification>\n<task-id>abc</task-id>\n<status>completed</status>", settled: false) == "后台汇报")
check("只有问号：退回整行", page("？？") == "？？")

// MARK: ③ 标题里没有步数
for s in [chris2155, multi, inbox, merged, "", "看到了"] {
    let x = page(s)
    check("没有「N 步」/「这一轮 ·」：\(x)", x.range(of: #"\d+ 步"#, options: .regularExpression) == nil && !x.contains("·"))
}

// MARK: ④ 开始时刻
var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
func hk(_ s: String) -> Date {
    let f = DateFormatter()
    f.calendar = cal
    f.timeZone = cal.timeZone
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}
let now = hk("2026-12-14 21:58")
check("今天", T.startText(hk("2026-12-14 21:51"), now: now, calendar: cal) == "21:51")
check("今天零点", T.startText(hk("2026-12-14 00:00"), now: now, calendar: cal) == "00:00")
check("昨天", T.startText(hk("2026-12-13 23:59"), now: now, calendar: cal) == "昨天 23:59")
check("昨天零点", T.startText(hk("2026-12-13 00:01"), now: now, calendar: cal) == "昨天 00:01")
check("前天：月-日", T.startText(hk("2026-12-12 09:05"), now: now, calendar: cal) == "12-12 09:05")
check("跨年：带年份", T.startText(hk("2025-12-31 23:00"), now: hk("2026-01-02 08:00"), calendar: cal) == "2025-12-31 23:00")
check("跨年的昨天", T.startText(hk("2025-12-31 23:00"), now: hk("2026-01-01 00:10"), calendar: cal) == "昨天 23:00")
check("跨零点：00:05 看 23:50 开始的是昨天", T.startText(hk("2026-12-13 23:50"), now: hk("2026-12-14 00:05"), calendar: cal) == "昨天 23:50")
check("手机时钟慢（开始在未来）按今天", T.startText(hk("2026-12-14 22:00"), now: now, calendar: cal) == "22:00")
check("手机时钟慢、开始在「明天」也只写时刻", T.startText(hk("2026-12-15 00:01"), now: hk("2026-12-14 23:59"), calendar: cal) == "00:01")
check("时区跟着日历走（UTC 下是 13:51）", {
    var u = Calendar(identifier: .gregorian); u.timeZone = TimeZone(identifier: "UTC")!
    return T.startText(hk("2026-12-14 21:51"), now: now, calendar: u) == "13:51"
}())

// MARK: ⑤ 服务端概括式标题优先（12-14 晚，Chris 22:07「这标题也不够短呢」）

let tommy2204 = "[channel: text]\n[from: Inbox · jarvis]\n请安装 CloseCrab App（仓库 ~/agent-starter-swift，main 分支，提交 73992c3：步骤页标题改成「这一轮在干什么」"
check("有 title 用 title", T.pick(title: "装 App 73992c3", task: tommy2204, settled: false) == "装 App 73992c3")
check("tab 上也用 title、不再截到 9 个汉字",
      T.pick(title: "允许选中复制发出的消息", task: tommy2204, settled: true, columns: T.tabColumns) == "允许选中复制发出的消息")
check("title 前后空白去掉", T.pick(title: "  修语音暂停 bug \n", task: "x", settled: true) == "修语音暂停 bug")
let fb = T.pick(title: nil, task: tommy2204, settled: false)
check("没 title（老服务端）⇒ 截断兜底", fb == T.short(task: tommy2204, settled: false) && fb.hasPrefix("jarvis：请安装"), fb)
check("title 空串（模型还没回来 / 失败）⇒ 截断兜底", T.pick(title: "", task: tommy2204, settled: false) == fb)
check("title 只有空白 ⇒ 兜底", T.pick(title: "   ", task: "看到了", settled: true) == "看到了")
check("没 title、没任务、结束了 ⇒ 后台汇报", T.pick(title: nil, task: "", settled: true) == "后台汇报")
check("服务端标题「后台汇报」照用", T.pick(title: "后台汇报", task: "<task-notification>", settled: false) == "后台汇报")
let weird = T.pick(title: String(repeating: "长", count: 30), task: "x", settled: true, columns: T.tabColumns)
check("异常长的 title 也兜一手（26 格）", CCTermLines.width(weird) <= T.serverColumns && weird.hasSuffix("…"), weird)

// Record：标题跟任务同一套「说的是这一轮才收」
typealias R = CCTurnSteps.Record
var rec = R.begin(log: "L2", startedAt: nil, stateLog: "L1", stateTask: "上一句", stateTitle: "上一轮的标题")
check("开始时快照是上一轮的：不抄它的 title", rec.title == "" && rec.task == "")
rec.noteState(log: "L2", task: "请安装 CloseCrab App", title: "")
check("快照到了、title 还没生成：空", rec.title == "" && rec.task == "请安装 CloseCrab App")
rec.noteState(log: "L2", task: "请安装 CloseCrab App", title: "装 App 73992c3")
check("title 晚到：记下", rec.title == "装 App 73992c3")
rec.noteState(log: "L2", task: "请安装 CloseCrab App", title: nil)
check("后面的快照不带 title（老字段缺键）：不清掉", rec.title == "装 App 73992c3")
rec.noteState(log: "L9", task: "别的", title: "别的轮")
check("说的不是这一轮：不收", rec.title == "装 App 73992c3")
let same = R.begin(log: "L3", startedAt: nil, stateLog: "L3", stateTask: "这一句", stateTitle: "查卡预定情况")
check("开始时快照就是这一轮：抄它的 title", same.title == "查卡预定情况")

// cc.turn.steps 回包带 title（历史轮次）
let pj = #"{"ok":true,"log":"L4","src":"db","status":"done","total":1,"steps":["a"],"more":false,"next":1,"task":"请装","title":"装 App 6168635"}"#
if let pg = CCTurnSteps.Page.parse(pj) {
    check("Page 解出 title", pg.title == "装 App 6168635")
    var r4 = R(log: "L4")
    r4.replace(steps: pg.steps, subs: pg.subs, spawns: pg.spawns, meta: pg)
    check("完整版替换带上 title", r4.title == "装 App 6168635" && r4.task == "请装")
    var r5 = R(log: "L4")
    r5.title = "已有的"
    let old = CCTurnSteps.Page.parse(#"{"ok":true,"log":"L4","steps":[],"total":0,"next":0}"#)!
    check("老服务端回包没 title：Page.title 为 nil", old.title == nil)
    r5.replace(steps: [], subs: nil, spawns: nil, meta: old)
    check("老回包不清掉已有的 title", r5.title == "已有的")
} else {
    check("Page 解析", false)
}

// nonisolated 编译期断言：从非隔离上下文调用
nonisolated func offMain() -> String { CCTurnTitle.short(task: "x", settled: true) + CCTurnTitle.startText(.now, now: .now) }
check("nonisolated", !offMain().isEmpty)

print("\n\(total - failures)/\(total) 通过")
exit(failures == 0 ? 0 : 1)
