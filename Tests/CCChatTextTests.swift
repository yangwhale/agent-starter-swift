// 聊天气泡显示前的纯文本处理（`CCChatText`）—— 2026-12-15。
//
// 要钉住的：
//   ① 附件标记：服务端（CloseCrab channels/feishu.py、discord.py）拼的三种原文逐字认出来；
//      富文本里的图一律「[图片]」、单发附件按扩展名分图 / 语音 / 视频 / 文件；**路径一个字都不能露**；
//      音视频后面那段给 bot 的 [NOTE: …] 一起吞掉；前后的正文、换行原样；多个标记各换各的；
//      没有标记时原样返回；
//   ② 列表圆点：行首「- 」「* 」「+ 」→「• 」，缩进保留；`---`、`-1`、`*粗*`、行中间的「 - 」不动；
//      ``` 代码块里不动；
//   ③ nonisolated（列表预览、气泡都会调）。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCChatText.swift /tmp/swtest/
//   cp Tests/CCChatTextTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor CCChatText.swift main.swift -o t && ./t'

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

func eq(_ label: String, _ got: String, _ want: String) {
    check(label, got == want, "got «\(got)» want «\(want)»")
}

typealias X = CCChatText

// MARK: - ① 附件标记（样本照服务端 f-string 拼）

func img(_ f: String, _ p: String) -> String { "[Attached image: \(f) (saved at \(p))]" }
func file(_ f: String, _ p: String) -> String { "[Attached file: \(f) (saved at \(p))]" }

// 截图里那条原样
let shot = "飞书：这里的数为啥不准\n[Attached image: img_v3_0218c_f9eb31f4-8e98-4b55-baff-53965617e34g.jpg (saved at /tmp/feishu_rdewfh_p.jpg)]"
eq("截图那条", X.attachments(shot), "飞书：这里的数为啥不准\n[图片]")
check("截图那条不露路径", !X.attachments(shot).contains("/tmp"))
check("截图那条不露文件名", !X.attachments(shot).contains("img_v3"))

eq("只有一张图", X.attachments(img("a.png", "/tmp/feishu_x.png")), "[图片]")
eq("富文本里的图不看扩展名", X.attachments(img("weird.bin", "/tmp/x")), "[图片]")
eq("两张图各换各的", X.attachments(img("a.jpg", "/tmp/a.jpg") + "\n" + img("b.jpg", "/tmp/b.jpg")), "[图片]\n[图片]")
eq("图夹在字中间", X.attachments("看这个 " + img("a.jpg", "/tmp/a.jpg") + " 对吗"), "看这个 [图片] 对吗")
eq("下载失败", X.attachments("[Failed to download image: img_v3_abc]"), "[图片（下载失败）]")
eq("失败＋成功混着", X.attachments("[Failed to download image: k1]\n" + img("a.jpg", "/tmp/a")),
   "[图片（下载失败）]\n[图片]")

// 单发附件按扩展名
eq("单发 jpg", X.attachments(file("photo.JPG", "/tmp/feishu_1.JPG")), "[图片]")
eq("单发 heic", X.attachments(file("IMG_1.heic", "/tmp/x.heic")), "[图片]")
eq("单发 ogg", X.attachments(file("voice.ogg", "/tmp/v.ogg")), "[语音]")
eq("单发 mp4", X.attachments(file("clip.mp4", "/tmp/c.mp4")), "[视频]")
eq("单发 pdf 留文件名", X.attachments(file("周报 v2.pdf", "/tmp/feishu_9.pdf")), "[文件] 周报 v2.pdf")
eq("没扩展名", X.attachments(file("README", "/tmp/r")), "[文件] README")
let note = file("clip.mp4", "/tmp/c.mp4")
    + " [NOTE: the current backbone model has no native audio/video understanding — do NOT call read_multimodal on this file; tell the user the backend must be switched to a Gemini model first.]"
eq("音视频后面的 NOTE 一起吞掉", X.attachments(note), "[视频]")
eq("NOTE 后面的字还在", X.attachments(note + "\n帮我看看"), "[视频]\n帮我看看")
eq("文件名里带括号", X.attachments(file("a (1).png", "/tmp/a (1).png")), "[图片]")
eq("文件名带括号的 pdf", X.attachments(file("报价 (终版).pdf", "/tmp/q.pdf")), "[文件] 报价 (终版).pdf")

// 不该动的
let plain = "Attached image 这几个英文词本身不算（没有方括号）"
eq("没有标记原样", X.attachments(plain), plain)
eq("空串", X.attachments(""), "")
let half = "[Attached image: a.jpg"
eq("半截标记不动", X.attachments(half), half)
eq("别的方括号不动", X.attachments("[图片] [x] [Attached]"), "[图片] [x] [Attached]")
// 一条标记跨行不认（服务端不会拼出跨行的；跨行说明不是它）
let multi = "[Attached image: a.jpg (saved at /tmp\n/a.jpg)]"
eq("跨行不认", X.attachments(multi), multi)

// MARK: - ② 列表圆点

eq("减号", X.bullets("- 范围：三种"), "• 范围：三种")
eq("星号", X.bullets("* a"), "• a")
eq("加号", X.bullets("+ a"), "• a")
eq("多行", X.bullets("标题\n- a\n- b\n\n正文"), "标题\n• a\n• b\n\n正文")
eq("缩进保留", X.bullets("- a\n  - b\n    * c"), "• a\n  • b\n    • c")
eq("符号后多个空格收成一个", X.bullets("-   a"), "• a")
eq("粗体打头的列表项", X.bullets("- **Mac**：能拖选"), "• **Mac**：能拖选")
eq("分隔线不动", X.bullets("---"), "---")
eq("负数不动", X.bullets("-1 度"), "-1 度")
eq("行内斜体不动", X.bullets("*强调* 一下"), "*强调* 一下")
eq("粗体不动", X.bullets("**粗** - 中间的减号"), "**粗** - 中间的减号")
eq("有序列表不动", X.bullets("1. 都正常\n2. 有问题"), "1. 都正常\n2. 有问题")
eq("代码块里不动", X.bullets("```\n- a\n```\n- b"), "```\n- a\n```\n• b")
eq("带语言的代码块", X.bullets("```bash\n- x\n```"), "```bash\n- x\n```")
let noList = "没有列表的一段话"
eq("没列表原样", X.bullets(noList), noList)
eq("空串", X.bullets(""), "")

// MARK: - ③ nonisolated：从非隔离上下文调得到（拿掉 nonisolated 这里编译报错）

nonisolated func offMain() -> String { X.attachments("[Attached image: a.jpg (saved at /tmp/a)]") + X.bullets("- a") }
eq("非隔离上下文可调", offMain(), "[图片]• a")

print("\(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
