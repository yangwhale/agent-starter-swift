// App 收发图片和文件，第一期（`CCAttachRules` ＋ `CCAttachMeta` ＋ `CCChatSyncRules` 的 atts 部分）—— 2026-12-14。
//
// 协议以 docs/attachments-design.md 为准（§2.1 / §2.2 / §3.3 / §7 拍板 12 条）。要钉住的：
//   ① 协议名、入参、回包、数据包字段跟设计文档逐字对齐（样本照文档里的紧凑 JSON 抄）；
//   ② 压缩：长边 2576 不放大、宽高比、EXIF 方向 5–8 对调；JPEG 0.85；
//   ③ EXIF：白名单 —— GPS / IPTC / XMP / 厂商块 / 机型一律不带，方向写 1，只留拍摄时间；
//   ④ 数量 ≤ 9（图片文件合计）、文件 ≤ 50 MB、图片 ≤ 20 MB（按 10^6，开闭边界）、说明 ≤ 2000 字；
//   ⑤ cc.post 结果：ok / missing 只重传一次 / too_many / not_ready / RPC 错误码；
//   ⑥ 缓存 LRU：新的留、最新的一个永远留、第一个装不下之后全删、同时刻按名字稳定；
//   ⑦ 一行怎么画：图片 / 文件 / 占位三种；兜底字去标签后才当说明；本机发的 cca-<cid> 不重画；
//   ⑧ 影子行 atts 往返、存盘往返（老数据无 atts 照读）、record 不让后来没带 atts 的版本把图冲掉；
//   ⑨ nonisolated 编译期断言。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cd ~/agent-starter-swift
//   cp VoiceAgent/CloseCrab/{CCAttachRules,CCChatHistory,CCChatText,CCChatSyncRules}.swift /tmp/swtest/
//   cp Tests/CCAttachRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCAttachRules.swift CCChatHistory.swift CCChatText.swift CCChatSyncRules.swift main.swift -o t && ./t'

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

typealias R = CCAttachRules

func json(_ s: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]) ?? [:]
}

// MARK: - ① 协议名

check("⭐ 上行字节流 topic", R.upTopic == "cc.file.up")
check("⭐ ack 数据包 topic", R.ackTopic == "cc.file.ack")
check("⭐ 发消息 RPC", R.postRPC == "cc.post")
check("⭐ 行附件数据包 topic", R.lineAttsTopic == "cc.line.atts")
check("⭐ 下行字节流 topic", R.fileTopic == "cc.file")
check("⭐ 取文件 RPC", R.getRPC == "cc.file.get")
check("cc.post 回包超时 40 秒（服务端等 30 秒，比 SDK 默认 10 秒长）", R.postTimeout == 40)
check("六个名字互不相同（同一 topic 两种用途会串）",
      Set([R.upTopic, R.ackTopic, R.postRPC, R.lineAttsTopic, R.fileTopic]).count == 5 && R.getRPC != R.postRPC)

// cc.file.up attributes
let upImg = R.upAttributes(image: true, w: 2576, h: 1932)
check("⭐ 图片 attributes：kind=image w h orig=0", upImg == ["kind": "image", "w": "2576", "h": "1932", "orig": "0"], "\(upImg)")
check("文件 attributes：kind=file orig=0，不带 w/h", R.upAttributes(image: false, w: 10, h: 10) == ["kind": "file", "orig": "0"])
check("图片宽高不知道就不带 w/h", R.upAttributes(image: true, w: nil, h: 5) == ["kind": "image", "orig": "0"])
check("这一期 orig 恒为 0（拍板第 3 条：不做原图开关）", upImg["orig"] == "0")

// cc.file.ack
let ackOK = R.parseAck(Data(#"{"v":1,"id":"a1b2","status":"ok","size":123456}"#.utf8))
check("⭐ ack ok 解析", ackOK == R.Ack(id: "a1b2", status: "ok", size: 123456), "\(String(describing: ackOK))")
check("ack 不带 size 也认", R.parseAck(Data(#"{"v":1,"id":"x","status":"too_big"}"#.utf8))?.size == nil)
check("ack id 不合法（路径穿越）不认", R.parseAck(Data(#"{"v":1,"id":"../x","status":"ok"}"#.utf8)) == nil)
check("ack 没有 status 不认", R.parseAck(Data(#"{"v":1,"id":"x"}"#.utf8)) == nil)
check("ack 不是 JSON 不认", R.parseAck(Data("ok".utf8)) == nil)
check("⭐ ack ok → 不算失败", R.ackFailure("ok") == nil)
for st in ["too_big", "bad_sender", "failed", "whatever"] {
    check("ack \(st) → 失败且有原因", !(R.ackFailure(st) ?? "").isEmpty)
}
check("too_big 和 bad_sender 原因不同", R.ackFailure("too_big") != R.ackFailure("bad_sender"))

// cc.post 入参
let post = json(R.postRequest(cid: "c1", text: "  帮我看看这个报错 \n", atts: ["a1", "a2"]))
check("⭐ cc.post 入参 cid", post["cid"] as? String == "c1")
check("⭐ cc.post 入参 atts 保序", post["atts"] as? [String] == ["a1", "a2"])
check("⭐ cc.post 入参 text 去首尾空白", post["text"] as? String == "帮我看看这个报错")
check("cc.post 只有附件时不带 text 键", json(R.postRequest(cid: "c", text: "  ", atts: ["a"]))["text"] == nil)
check("cc.post 入参只有这三个键", Set(post.keys) == ["cid", "text", "atts"])
check("cc.post 入参是紧凑有序 JSON（服务端日志好比对）",
      R.postRequest(cid: "c", text: "", atts: ["a"]) == #"{"atts":["a"],"cid":"c"}"#)

// cc.post 回包（样本照设计文档 §2.1 协议表抄）
check("⭐ 回包 ok", R.parsePost(#"{"ok":true,"id":"cca-c1"}"#) == R.PostReply(ok: true, id: "cca-c1", error: "", ids: []))
check("⭐ 回包 missing 带 ids", R.parsePost(#"{"ok":false,"error":"missing","ids":["a2"]}"#)?.ids == ["a2"])
check("回包 missing 里不合法的 id 丢掉", R.parsePost(#"{"ok":false,"error":"missing","ids":["a2","../etc"]}"#)?.ids == ["a2"])
check("回包没有 ok 键 → 看不懂", R.parsePost(#"{"id":"cca-c1"}"#) == nil)
check("回包不是 JSON → 看不懂", R.parsePost("ok") == nil)

// cc.line.atts（样本照 §2.2 协议表抄）
let lineAtts = R.parseLineAtts(Data(#"{"v":1,"id":"ccf-b1","atts":[{"id":"a1","kind":"image","name":"chart.png","mime":"image/png","size":48213,"w":1200,"h":800,"cap":"本周 MFU 曲线"},{"id":"a2","kind":"file","name":"报告.pdf","mime":"application/pdf","size":1234567}]}"#.utf8))
check("⭐ cc.line.atts 段 id", lineAtts?.id == "ccf-b1")
check("⭐ cc.line.atts 两项全解", lineAtts?.atts.count == 2)
check("⭐ cc.line.atts 图片字段齐", lineAtts?.atts.first == CCAttachMeta(id: "a1", kind: "image", name: "chart.png", mime: "image/png", size: 48213, w: 1200, h: 800, cap: "本周 MFU 曲线"))
check("cc.line.atts 文件没有 w/h/cap", lineAtts?.atts.last?.w == nil && lineAtts?.atts.last?.cap == nil)
check("cc.line.atts 没有 atts → nil", R.parseLineAtts(Data(#"{"v":1,"id":"ccf-b1"}"#.utf8)) == nil)
check("cc.line.atts atts 空数组 → nil", R.parseLineAtts(Data(#"{"v":1,"id":"ccf-b1","atts":[]}"#.utf8)) == nil)
check("cc.line.atts 没有段 id → nil", R.parseLineAtts(Data(#"{"v":1,"atts":[{"id":"a"}]}"#.utf8)) == nil)

// 单项容错
check("一项缺 id → 这一项丢、别的留",
      CCAttachMeta.parseList([["kind": "image"], ["id": "ok1", "kind": "file"]])?.map(\.id) == ["ok1"])
check("一项 id 带斜杠 → 丢", CCAttachMeta.parse(["id": "a/b"]) == nil)
check("一项 id 65 字符 → 丢；64 → 留",
      CCAttachMeta.parse(["id": String(repeating: "a", count: 65)]) == nil
          && CCAttachMeta.parse(["id": String(repeating: "a", count: 64)]) != nil)
let sparse = CCAttachMeta.parse(["id": "z"])
check("只有 id：kind 当 file、名字用 id、mime octet-stream、size 0",
      sparse == CCAttachMeta(id: "z", kind: "file", name: "z", mime: "application/octet-stream", size: 0))
check("w/h 是 0 或负数当没有", CCAttachMeta.parse(["id": "z", "w": 0, "h": -3])?.w == nil)
check("w 是布尔不当数字", CCAttachMeta.parse(["id": "z", "w": true])?.w == nil)
check("cap 全空白当没有", CCAttachMeta.parse(["id": "z", "cap": "  \n"])?.cap == nil)
check("小数 size 取整", CCAttachMeta.parse(["id": "z", "size": 12.7])?.size == 12)

// cc.file.get
let get = json(R.getRequest(id: "a1", variant: .full))
check("⭐ cc.file.get 入参", get as NSDictionary == ["id": "a1", "variant": "full"] as NSDictionary)
check("⭐ variant 只有 thumb / full", R.Variant.allCases.map(\.rawValue) == ["thumb", "full"])
let gr = R.parseGet(#"{"ok":true,"id":"a1","variant":"full","mime":"image/jpeg","bytes":812345}"#)
check("⭐ cc.file.get 回执 ok", gr == R.GetReply(ok: true, id: "a1", variant: "full", mime: "image/jpeg", bytes: 812345, error: ""))
check("⭐ 回执 ok → 等字节流", R.fetchStatus(after: gr) == .fetching)
check("⭐ 回执 expired → 过期（不自动重试）", R.fetchStatus(after: R.parseGet(#"{"ok":false,"error":"expired"}"#)) == .expired)
check("回执 bad_request → 失败", R.fetchStatus(after: R.parseGet(#"{"ok":false,"error":"bad_request"}"#)) == .failed)
check("回执看不懂 → 失败", R.fetchStatus(after: nil) == .failed)
check("过期 ≠ 失败的文案", R.fetchLabel(.expired, image: true) != R.fetchLabel(.failed, image: true))
check("过期文案「原文件已过期」（设计 §4.4）", R.fetchLabel(.expired, image: false) == "原文件已过期")
check("idle 不显示", R.fetchLabel(.idle, image: true) == nil)

// MARK: - ② 压缩尺寸

func ts(_ w: Int, _ h: Int) -> String { R.targetSize(width: w, height: h).map { "\($0.w)x\($0.h)" } ?? "nil" }
check("⭐ 12 MP 横图 4032×3024 → 2576×1932", ts(4032, 3024) == "2576x1932", ts(4032, 3024))
check("⭐ 竖图 3024×4032 → 1932×2576", ts(3024, 4032) == "1932x2576", ts(3024, 4032))
check("⭐ 不放大：1170×2532 原样", ts(1170, 2532) == "1170x2532")
check("恰好 2576 原样（边界）", ts(2576, 100) == "2576x100")
check("2577 要缩", ts(2577, 2577) == "2576x2576")
check("方图 5000×5000 → 2576×2576", ts(5000, 5000) == "2576x2576")
check("全景 16000×2000 → 2576×322", ts(16000, 2000) == "2576x322", ts(16000, 2000))
check("极细 1×10000 → 宽至少 1", ts(1, 10000) == "1x2576", ts(1, 10000))
check("宽高 0 / 负 → nil", ts(0, 100) == "nil" && ts(100, -1) == "nil")
var maxRatioErr = 0.0
for w in stride(from: 100, through: 9000, by: 377) {
    for h in stride(from: 100, through: 9000, by: 411) {
        guard let t = R.targetSize(width: w, height: h) else { continue }
        if max(t.w, t.h) > R.longEdge { check("长边超 2576 \(w)x\(h)", false) }
        if t.w > w || t.h > h { check("放大了 \(w)x\(h)", false) }
        if min(t.w, t.h) >= 50 {
            maxRatioErr = max(maxRatioErr, abs(Double(t.w) / Double(t.h) - Double(w) / Double(h)) / (Double(w) / Double(h)))
        }
    }
}
check("⭐ 576 种宽高：长边 ≤ 2576、不放大、宽高比误差 < 2%", maxRatioErr < 0.02, "\(maxRatioErr)")
check("长边常量 2576、质量 0.85（拍板第 3 条）", R.longEdge == 2576 && R.jpegQuality == 0.85)
for o in 1 ... 8 {
    let s = R.orientedSize(width: 4032, height: 3024, orientation: o)
    let swapped = (5 ... 8).contains(o)
    check("EXIF 方向 \(o) \(swapped ? "对调" : "不变")", swapped ? (s.w == 3024 && s.h == 4032) : (s.w == 4032 && s.h == 3024))
}

// 路由和名字
check("⭐ HEIC → 重新编码", R.route(fileName: "IMG_0001.HEIC") == .reencode)
check("PNG 截图 → 重新编码", R.route(fileName: "Screenshot 2026-12-14.png") == .reencode)
check("⭐ GIF → 原样（Claude 只取第一帧）", R.route(fileName: "a.gif") == .rawImage)
check("PDF → 文件", R.route(fileName: "report.pdf") == .file)
check("没扩展名 → 文件", R.route(fileName: "Makefile") == .file)
check("⭐ HEIC 改名 .jpg", R.jpegName("IMG_0001.HEIC") == "IMG_0001.jpg")
check("没扩展名加 .jpg", R.jpegName("photo") == "photo.jpg")
check("只有扩展名 / 只有点：名字不空、以 .jpg 结尾", R.jpegName(".png").hasSuffix(".jpg") && R.jpegName(".png").count > 4)
let utc = TimeZone(identifier: "UTC")!
check("生成的名字带时间和序号",
      R.generatedName(prefix: "IMG", date: Date(timeIntervalSince1970: 1_797_000_000), index: 3, timeZone: utc)
          == "IMG_20261211_144000_3.jpg",
      R.generatedName(prefix: "IMG", date: Date(timeIntervalSince1970: 1_797_000_000), index: 3, timeZone: utc))
check("名字去路径分隔符", R.safeFileName("../../etc/passwd") == "etcpasswd", R.safeFileName("../../etc/passwd"))
check("名字去开头的点（不做隐藏文件）", R.safeFileName(".env") == "env")
check("名字去控制字符", R.safeFileName("a\u{0}b\nc.txt") == "abc.txt")
check("空名字 → file", R.safeFileName("  ") == "file" && R.safeFileName("/") == "file")
let longName = String(repeating: "长", count: 200) + ".pdf"
check("超长名字截到 120 且保住扩展名",
      R.safeFileName(longName).count == 120 && R.safeFileName(longName).hasSuffix(".pdf"))
check("中文名原样", R.safeFileName("周报 第3版.xlsx") == "周报 第3版.xlsx")

// MARK: - ③ EXIF 白名单

let rawProps: [String: Any] = [
    "PixelWidth": 4032, "PixelHeight": 3024, "Orientation": 6,
    "{GPS}": ["Latitude": 22.3, "LatitudeRef": "N", "Longitude": 114.2, "LongitudeRef": "E"],
    "{Exif}": ["DateTimeOriginal": "2026:12:14 16:31:00", "OffsetTimeOriginal": "+08:00",
               "SubjectArea": [1, 2, 3, 4], "LensModel": "iPhone 17 Pro back camera"],
    "{TIFF}": ["Make": "Apple", "Model": "iPhone 17 Pro", "Orientation": 6, "Software": "26.2"],
    "{IPTC}": ["City": "Hong Kong", "Country/PrimaryLocationName": "China"],
    "{MakerApple}": ["1": 2],
    "{ExifAux}": ["SerialNumber": "X"],
]
let clean = R.sanitizedImageProperties(rawProps)
check("⭐ GPS 块不带", clean["{GPS}"] == nil)
check("⭐ IPTC（城市 / 国家）不带", clean["{IPTC}"] == nil)
check("⭐ 厂商私有块 / 序列号不带", clean["{MakerApple}"] == nil && clean["{ExifAux}"] == nil)
check("⭐ 方向写成 1（像素已转正）", clean["Orientation"] as? Int == 1)
check("TIFF 只剩方向 1：机型 / 软件不带", (clean["{TIFF}"] as? [String: Any]).map { $0.count == 1 && $0["Orientation"] as? Int == 1 } == true)
let exifOut = clean["{Exif}"] as? [String: Any] ?? [:]
check("⭐ 拍摄时间留着", exifOut["DateTimeOriginal"] as? String == "2026:12:14 16:31:00")
check("Exif 只剩白名单两项（镜头 / 区域不带）", Set(exifOut.keys) == ["DateTimeOriginal", "OffsetTimeOriginal"])
check("输出的顶层键只有三个（白名单，不是黑名单）", Set(clean.keys) == ["Orientation", "{Exif}", "{TIFF}"], "\(clean.keys)")
let noExif = R.sanitizedImageProperties(["{GPS}": ["Latitude": 1.0]])
check("原图没 Exif：输出不带空 Exif 块", noExif["{Exif}"] == nil && noExif["{GPS}"] == nil)
// 随便塞什么顶层键都出不去
var junk = rawProps
for i in 0 ..< 50 { junk["{Loc\(i)}"] = ["City": "X"] }
check("任意新块都出不去", Set(R.sanitizedImageProperties(junk).keys) == ["Orientation", "{Exif}", "{TIFF}"])

// MARK: - ④ 数量和大小

check("⭐ 空托盘来 12 张：收 9 丢 3", R.admitCount(existing: 0, incoming: 12) == (9, 3))
check("已有 7 来 2：全收", R.admitCount(existing: 7, incoming: 2) == (2, 0))
check("⭐ 已有 7 来 3：收 2 丢 1", R.admitCount(existing: 7, incoming: 3) == (2, 1))
check("已满 9：一个都不收", R.admitCount(existing: 9, incoming: 1) == (0, 1))
check("异常：已有超过 9 / 负数", R.admitCount(existing: 12, incoming: 2) == (0, 2) && R.admitCount(existing: -1, incoming: 3) == (3, 0))
for e in 0 ... 12 { for n in 0 ... 12 {
    let a = R.admitCount(existing: e, incoming: n)
    if a.take + a.dropped != n || min(e, 9) + a.take > 9 { check("数量守恒 e=\(e) n=\(n)", false) }
} }
check("⭐ 上限 9 个（图片文件合计）", R.maxPerMessage == 9)

check("⭐ 文件 50 000 000 字节放（闭）", R.sizeCheck(name: "a.zip", bytes: 50_000_000, image: false) == nil)
check("⭐ 文件 50 000 001 字节拒", R.sizeCheck(name: "a.zip", bytes: 50_000_001, image: false)
          == .tooLarge(name: "a.zip", bytes: 50_000_001, limit: 50_000_000, image: false))
check("文件 50 MiB（52 428 800）拒 —— 按 10^6 判才不会放过服务端要拒的", R.sizeCheck(name: "a", bytes: 52_428_800, image: false) != nil)
check("⭐ 图片 20 000 000 放、20 000 001 拒",
      R.sizeCheck(name: "a.gif", bytes: 20_000_000, image: true) == nil
          && R.sizeCheck(name: "a.gif", bytes: 20_000_001, image: true) != nil)
check("30 MB 的文件当文件能发、当图片不能", R.sizeCheck(name: "x", bytes: 30_000_000, image: false) == nil
          && R.sizeCheck(name: "x", bytes: 30_000_000, image: true) != nil)
check("空文件拒", R.sizeCheck(name: "e.txt", bytes: 0, image: false) == .empty(name: "e.txt"))
check("超限提示写清名字、大小、上限",
      R.message(.tooLarge(name: "录屏.mov", bytes: 63_200_000, limit: 50_000_000, image: false)) == "「录屏.mov」有 63 MB，超过 50 MB 上限",
      R.message(.tooLarge(name: "录屏.mov", bytes: 63_200_000, limit: 50_000_000, image: false)))
check("图片超限提示说「压缩后」", R.message(.tooLarge(name: "a.gif", bytes: 25_000_000, limit: 20_000_000, image: true)).contains("压缩后"))
check("数量提示", R.message(.tooMany(dropped: 3)) == "一次最多发 9 个，多出的 3 个没加进来")
check("说明 2000 字放、2001 拒", R.captionError(String(repeating: "字", count: 2000)) == nil
          && R.captionError(String(repeating: "字", count: 2001)) != nil)

// 托盘
check("⭐ 空托盘不能发", !R.canSend(states: []))
check("⭐ 还在压缩的不能发", !R.canSend(states: [.uploaded, .preparing]))
check("上传中能发（发送时等它）", R.canSend(states: [.uploading, .uploaded]))
check("上传失败能发（发送时重传）", R.canSend(states: [.failed("x")]))

// 超时
check("上传超时下限 30 秒", R.uploadTimeout(bytes: 0) == 30)
check("⭐ 50 MB 上传超时 ≥ 实测最慢 17 秒的 10 倍", R.uploadTimeout(bytes: 50_000_000) >= 170)
check("上传超时封顶 600 秒", R.uploadTimeout(bytes: 10_000_000_000) == 600)
check("取原件等待随大小单调", R.streamWait(bytes: 1_000_000) <= R.streamWait(bytes: 50_000_000))
check("取原件等待夹在 15–400", R.streamWait(bytes: 0) == 15 && R.streamWait(bytes: Int.max / 2) == 400)

// MARK: - ⑤ cc.post 结果

check("⭐ ok → 已发出，带段 id", R.outcome(R.PostReply(ok: true, id: "cca-c1", error: "", ids: []), attempt: 0) == .sent(lineID: "cca-c1"))
let missing = R.PostReply(ok: false, id: "", error: "missing", ids: ["a2"])
check("⭐ 第一次 missing → 重传这几个", R.outcome(missing, attempt: 0) == .reupload(["a2"]))
check("⭐ 第二次 missing → 失败（不无限重传）", { if case .failed = R.outcome(missing, attempt: 1) { return true }; return false }())
check("missing 但没给 ids → 失败", { if case .failed = R.outcome(R.PostReply(ok: false, id: "", error: "missing", ids: []), attempt: 0) { return true }; return false }())
check("too_many → 失败", R.outcome(R.PostReply(ok: false, id: "", error: "too_many", ids: []), attempt: 0) == .failed("一次最多 9 个附件"))
check("not_ready → 失败且说稍后再试", R.outcome(R.PostReply(ok: false, id: "", error: "not_ready", ids: []), attempt: 0) == .failed("bot 还没准备好，稍后再试"))
check("看不懂 → 失败", R.outcome(nil, attempt: 0) == .failed("服务端回包看不懂"))
check("⭐ RPC 1400（老服务端没注册 cc.post）→ 说清是服务端没更新", R.rpcFailure(code: 1400, message: "Method not supported at destination").contains("服务端还不支持"))
check("RPC 1502 → 发送超时", R.rpcFailure(code: 1502, message: "Response timeout") == "发送超时")
check("别的错误照原文", R.rpcFailure(code: nil, message: "boom") == "boom")

check("⭐ 本机那条的段 id 是 cca-<cid>", R.lineID(cid: "c1") == "cca-c1")
check("⭐ 本机发的 cca- 认出来", R.isOwnLine("cca-c1", ownCIDs: ["c1"]))
check("另一台设备的 cca- 不认", !R.isOwnLine("cca-c9", ownCIDs: ["c1"]))
check("ccf- / ccu- 不认", !R.isOwnLine("ccf-c1", ownCIDs: ["c1"]) && !R.isOwnLine("ccu-c1", ownCIDs: ["c1"]))

// MARK: - ⑥ 缓存 LRU

let t0 = Date(timeIntervalSince1970: 1_000_000)
func e(_ n: String, _ mb: Int, _ age: Double) -> (name: String, bytes: Int, lastUsed: Date) {
    (n, mb * 1_000_000, t0.addingTimeInterval(-age))
}
check("⭐ 没超不删", R.evict([e("a", 50, 1), e("b", 50, 2)], budget: 200_000_000).isEmpty)
check("⭐ 超了删最旧的", Set(R.evict([e("new", 90, 1), e("mid", 90, 2), e("old", 90, 3)], budget: 200_000_000)) == ["old"])
check("⭐ 刚用过的老文件不删（按最后使用不按创建）",
      R.evict([e("a", 90, 10), e("b", 90, 1), e("c", 90, 5)], budget: 200_000_000) == ["a"])
check("⭐ 最新的一个永远留（哪怕自己就超了）", R.evict([e("big", 300, 0), e("x", 1, 1)], budget: 200_000_000) == ["x"])
check("⭐ 严格 LRU：第一个装不下之后更旧的小文件也删",
      Set(R.evict([e("n", 150, 1), e("m", 100, 2), e("tiny", 1, 3)], budget: 200_000_000)) == ["m", "tiny"])
check("恰好等于预算不删（闭）", R.evict([e("a", 100, 1), e("b", 100, 2)], budget: 200_000_000).isEmpty)
check("同一时刻按名字稳定", R.evict([e("b", 150, 1), e("a", 150, 1)], budget: 200_000_000) == ["b"])
check("入参顺序无关", Set(R.evict([e("old", 90, 3), e("new", 90, 1), e("mid", 90, 2)], budget: 200_000_000))
          == Set(R.evict([e("new", 90, 1), e("mid", 90, 2), e("old", 90, 3)], budget: 200_000_000)))
check("空的不崩", R.evict([], budget: 1).isEmpty)
check("⭐ 预算：缩略图 200 MB、原件 1 GB（拍板第 7 条）", R.thumbBudget == 200_000_000 && R.fullBudget == 1_000_000_000)
// 随机：留下的总量 ≤ 预算（除了只剩最新一个的情形），且留下的都比删掉的新
var rng = SystemRandomNumberGenerator()
var lruOK = true
for _ in 0 ..< 300 {
    let n = Int.random(in: 1 ... 30, using: &rng)
    let es = (0 ..< n).map { i in (name: "f\(i)", bytes: Int.random(in: 0 ... 80_000_000, using: &rng),
                                    lastUsed: t0.addingTimeInterval(-Double(Int.random(in: 0 ... 1000, using: &rng)))) }
    let drop = Set(R.evict(es, budget: 200_000_000))
    let kept = es.filter { !drop.contains($0.name) }
    let total = kept.reduce(0) { $0 + $1.bytes }
    if kept.isEmpty || (kept.count > 1 && total > 200_000_000) { lruOK = false }
    if let newestDropped = es.filter({ drop.contains($0.name) }).map(\.lastUsed).max(),
       let oldestKept = kept.map(\.lastUsed).min(), newestDropped > oldestKept { lruOK = false }
}
check("⭐ 300 组随机：至少留一个、总量 ≤ 预算、留下的都不比删掉的旧", lruOK)

// MARK: - ⑦ 一行怎么画

let img = CCAttachMeta(id: "a1", kind: "image", name: "chart.png", mime: "image/png", size: 48213, w: 1200, h: 800)
let pdf = CCAttachMeta(id: "a2", kind: "file", name: "报告.pdf", mime: "application/pdf", size: 1_234_567)
let d1 = R.display(text: "[图片] chart.png", atts: [img])
check("⭐ 图片行 → 一个图片气泡", d1.pieces == [.image(img)])
check("⭐ bot 发图的兜底字「[图片] chart.png」不当说明", d1.caption == nil, "\(String(describing: d1.caption))")
let d2 = R.display(text: "[图片] ×2 [文件] 报告.pdf 帮我看看这个报错", atts: [img, img, pdf])
check("⭐ 多附件 → 每个一个气泡、保序", d2.pieces.count == 3 && d2.pieces.last == .file(pdf))
check("⭐ 兜底前缀去掉，剩下的才是说明", d2.caption == "帮我看看这个报错", "\(String(describing: d2.caption))")
check("⭐ 文件行 → 文件卡片", R.display(text: "[文件] 报告.pdf", atts: [pdf]).pieces == [.file(pdf)])
let d3 = R.display(text: "[Attached image: img_v3.jpg (saved at /tmp/feishu_x.jpg)]\n看这个", atts: nil)
check("⭐ 没有元数据（飞书老行）→ 占位文字、不露路径", d3.isPlaceholderOnly && d3.caption == "[图片]\n看这个", "\(String(describing: d3.caption))")
check("没有元数据的普通文字原样", R.display(text: "你好", atts: nil).caption == "你好")
check("atts 空数组当没有", R.display(text: "[图片]", atts: []).isPlaceholderOnly)
let gifAsImage = CCAttachMeta(id: "g", kind: "image", name: "a.gif", mime: "image/gif", size: 10)
check("GIF 当图片", R.display(text: "", atts: [gifAsImage]).pieces == [.image(gifAsImage)])
let weird = CCAttachMeta(id: "w", kind: "image", name: "a.pdf", mime: "application/pdf", size: 10)
check("kind=image 但 mime 不是图片 → 文件卡片（不拿 PDF 去解图）", R.display(text: "", atts: [weird]).pieces == [.file(weird)])
let vid = CCAttachMeta(id: "v", kind: "video", name: "a.mp4", mime: "video/mp4", size: 10)
check("认不出的 kind → 文件卡片", R.display(text: "", atts: [vid]).pieces == [.file(vid)])
check("飞书富文本「看这个 [图片] 和这个 [图片]」去掉标签后收拢空白",
      R.display(text: "看这个 [图片] 和这个 [图片]", atts: [img, img]).caption == "看这个 和这个")
check("飞书原始标记也去（服务端没换时）",
      R.display(text: "[Attached image: chart.png (saved at /tmp/feishu_1.jpg)]\n帮我看", atts: [img]).caption == "帮我看")
check("多行说明保留换行", R.display(text: "[图片]\n第一行\n第二行", atts: [img]).caption == "第一行\n第二行")
check("只有标签 → 没有说明", R.display(text: "[图片] ×3", atts: [img, img, img]).caption == nil)
check("📎 名字也去", R.display(text: "📎 报告.pdf", atts: [pdf]).caption == nil)

// 兜底字
check("⭐ 本机发 1 图 + 说明的兜底字", R.fallbackText(atts: [img], text: " 看这个 ") == "[图片] 看这个")
check("2 图 1 文件", R.fallbackText(atts: [img, img, pdf], text: "") == "[图片] ×2 [文件] 报告.pdf")
check("2 文件", R.fallbackText(atts: [pdf, pdf], text: "x") == "[文件] ×2 x")
for (atts, text) in [([img], "看这个"), ([img, img, pdf], "帮我看"), ([pdf], ""), ([img, img, img], "多行\n说明")] {
    let fb = R.fallbackText(atts: atts, text: text)
    check("⭐ 兜底字往返：去标签后回到原说明「\(text)」", R.stripLabels(fb, atts: atts) == text, R.stripLabels(fb, atts: atts))
}

// 字节数
check("⭐ 1.2 MB", R.byteLabel(1_234_567) == "1.2 MB")
check("820 KB", R.byteLabel(820_000) == "820 KB")
check("512 B", R.byteLabel(512) == "512 B")
check("999 B / 1 KB 边界", R.byteLabel(999) == "999 B" && R.byteLabel(1000) == "1 KB")
check("50 MB", R.byteLabel(50_000_000) == "50 MB")
check("负数当 0", R.byteLabel(-5) == "0 B")

// 图标
check("PDF → doc.richtext", R.fileSymbol(name: "a.PDF") == "doc.richtext")
check("CSV → tablecells", R.fileSymbol(name: "a.csv") == "tablecells")
check("日志 → doc.plaintext", R.fileSymbol(name: "train.log") == "doc.plaintext")
check("Markdown → text.alignleft（跟纯文本、代码分开）", R.fileSymbol(name: "hk-quiz.MD") == "text.alignleft")
check("Markdown 没扩展名看 mime", R.fileSymbol(name: "x", mime: "text/markdown") == "text.alignleft")
check("代码 → </>", R.fileSymbol(name: "a.py") == "chevron.left.forwardslash.chevron.right"
      && R.fileSymbol(name: "a.json") == "chevron.left.forwardslash.chevron.right")
check("脚本 → terminal", R.fileSymbol(name: "run.sh") == "terminal")
check("视频 → film", R.fileSymbol(name: "a.mov") == "film")
check("压缩包 → archivebox", R.fileSymbol(name: "a.tar.gz") == "archivebox")
check("没扩展名看 mime", R.fileSymbol(name: "x", mime: "text/plain") == "doc.text")
check("都认不出 → doc", R.fileSymbol(name: "x.bin", mime: "application/octet-stream") == "doc")

// 气泡尺寸
let phone = R.bubbleMaxPhone
func bs(_ w: Int?, _ h: Int?) -> (w: Double, h: Double) { R.bubbleSize(w: w, h: h, maxW: phone.w, maxH: phone.h) }
check("⭐ 横图 1200×800 → 220×147", bs(1200, 800) == (220, 147), "\(bs(1200, 800))")
check("⭐ 竖图 1170×2532 → 宽按高 300 缩", bs(1170, 2532) == (139, 300), "\(bs(1170, 2532))")
check("小图不放大", bs(100, 80) == (100, 80))
check("极小图拉到最小边 60", bs(20, 20) == (60, 60))
check("极细长图两边夹住（画时裁切）", bs(100, 5000) == (60, 300), "\(bs(100, 5000))")
check("不知道宽高 → 4:3 占满宽", bs(nil, nil) == (220, 165))
check("Mac 最大 280×360", R.bubbleMaxMac == (280, 360))
var sizeOK = true
for w in stride(from: 1, through: 6000, by: 223) { for h in stride(from: 1, through: 6000, by: 197) {
    let s = bs(w, h)
    if s.w > phone.w || s.h > phone.h || s.w < 60 || s.h < 60 { sizeOK = false }
} }
check("⭐ 729 种宽高：气泡从不超过上限、不小于 60", sizeOK)

// 粘贴
check("⭐ Finder 拷的文件 → 进托盘", R.pasteAction(hasFileURLs: true, hasImage: true, hasText: true) == .files)
check("⭐ 截图（只有图）→ 转 JPEG 进托盘", R.pasteAction(hasFileURLs: false, hasImage: true, hasText: false) == .image)
check("⭐ 纯文字照旧粘贴", R.pasteAction(hasFileURLs: false, hasImage: false, hasText: true) == .text)
check("连图带字（网页）→ 按文字粘，不吞字", R.pasteAction(hasFileURLs: false, hasImage: true, hasText: true) == .text)

// 按剪贴板里实际有的类型判（12-14 18:35「还不能贴剪切板里 copy 的图片，或者直接拖一个文件过来」）
// 样本：Mac 截图（⌃⇧⌘4）只有 png / tiff；Finder 拷文件＝文件地址＋文件名文字＋图标 TIFF；
// Safari「拷贝图像」＝ tiff ＋图片地址；iPhone「照片」拷图＝ jpeg / png，无文字。
let shot = ["public.png", "public.tiff"]
let finder = ["public.file-url", "NSFilenamesPboardType", "public.utf8-plain-text", "public.tiff"]
let safari = ["public.tiff", "public.url", "public.utf8-plain-text"]
let pageCopy = ["public.html", "public.utf8-plain-text", "public.tiff"]
check("⭐ 截图（只有 png / tiff）→ 图", R.pasteAction(types: shot, fileURLCount: 0, text: nil) == .image)
check("⭐ Finder 拷文件（文件名当文字、图标当 TIFF 都不算）→ 文件", R.pasteAction(types: finder, fileURLCount: 1, text: "报告.pdf") == .files)
check("⭐ 浏览器拷图片（附带的文字只是图片地址）→ 图",
      R.pasteAction(types: safari, fileURLCount: 0, text: " https://example.com/a.png\n") == .image)
check("⭐ 纯文字照常粘", R.pasteAction(types: ["public.utf8-plain-text"], fileURLCount: 0, text: "你好") == .text)
check("⭐ 只有一个网址、没有图 → 照常粘网址", R.pasteAction(types: ["public.utf8-plain-text"], fileURLCount: 0, text: "https://a.b") == .text)
check("网页连图带字 → 按文字粘", R.pasteAction(types: pageCopy, fileURLCount: 0, text: "一段话 https://a.b") == .text)
check("图 ＋ 只有空白的文字 → 图", R.pasteAction(types: shot, fileURLCount: 0, text: "  \n") == .image)
check("文字是两个网址 → 按文字粘", R.pasteAction(types: safari, fileURLCount: 0, text: "https://a.b https://c.d") == .text)
check("jpeg / heic / gif / webp 都认作图", ["public.jpeg", "public.heic", "com.compuserve.gif", "org.webmproject.webp"]
      .allSatisfy { R.pasteAction(types: [$0], fileURLCount: 0, text: nil) == .image })
check("AppKit 老名字也认", R.pasteAction(types: ["NSTIFFPboardType"], fileURLCount: 0, text: nil) == .image)
check("什么都没有 → 文字（交给系统，什么都不粘）", R.pasteAction(types: [], fileURLCount: 0, text: nil) == .text)
check("⭐ iPhone 拷图（hasImages、没文字）→ 图", R.pasteAction(hasImage: true, fileURLCount: 0, text: nil) == .image)
check("⭐ iPhone Safari 拷图（文字只是图片地址）→ 图", R.pasteAction(hasImage: true, fileURLCount: 0, text: "https://x.y/z.jpg") == .image)
check("iPhone 拷了一段字 → 照常粘", R.pasteAction(hasImage: false, fileURLCount: 0, text: "hello") == .text)
check("iPhone 图 ＋ 正经文字 → 按文字粘", R.pasteAction(hasImage: true, fileURLCount: 0, text: "看这张") == .text)
check("偏好：有 png 不用 tiff", R.preferredImageType(["public.tiff", "public.png"]) == "public.png")
check("偏好：jpeg 先于 tiff", R.preferredImageType(["public.tiff", "public.jpeg"]) == "public.jpeg")
check("没图 → nil", R.preferredImageType(["public.utf8-plain-text"]) == nil)
check("网址判定：大小写不敏感、data:image 也算", R.isLoneURL("HTTPS://A.B/x") && R.isLoneURL("data:image/png;base64,AAAA"))
check("网址判定：带字 / 空 / 非网址都不算", !R.isLoneURL("看 https://a.b") && !R.isLoneURL("") && !R.isLoneURL("ftp-ish"))
check("⭐ 粘贴菜单：只有截图也要亮", R.pasteEnabled(types: shot, hasFileURL: false))
check("⭐ 粘贴菜单：只有文件地址也要亮", R.pasteEnabled(types: ["public.file-url"], hasFileURL: true))
check("粘贴菜单：纯文字由系统自己判（这里不额外点亮）", !R.pasteEnabled(types: ["public.utf8-plain-text"], hasFileURL: false))

// 拖放一项怎么读
let imageUTIs: Set<String> = ["public.png", "public.jpeg", "public.heic", "public.tiff", "public.image"]
func plan(_ t: [String], name: Bool = false, mac: Bool) -> R.DropPlan {
    R.dropPlan(types: t, hasName: name, isMac: mac, isImage: { imageUTIs.contains($0) })
}
check("⭐ Mac：Finder 拖文件 → 文件地址", plan(["public.file-url", "public.utf8-plain-text"], mac: true) == .fileURL)
check("⭐ Mac：Finder 拖图片文件也走文件地址（保留原名原图）", plan(["public.file-url", "public.jpeg"], mac: true) == .fileURL)
check("⭐ 网页拖图（无文件地址）→ 图片字节", plan(["public.url", "public.png"], mac: true) == .imageData("public.png"))
check("⭐ iPad「照片」拖图 → 图片字节（取第一个图片类型）", plan(["public.heic", "public.jpeg"], name: true, mac: false) == .imageData("public.heic"))
check("⭐ iPad「文件」拖 PDF → 拷临时副本", plan(["com.adobe.pdf"], name: true, mac: false) == .fileCopy("com.adobe.pdf"))
check("iPad 带文件地址的图片 → 拷副本（不拿 file-url 去取）",
      plan(["public.file-url", "public.jpeg"], name: true, mac: false) == .fileCopy("public.jpeg"))
check("⭐ 拖一段字（没文件名）→ 不当附件", plan(["public.utf8-plain-text", "public.html"], mac: false) == .ignore)
check("拖一个网址 → 不当附件", plan(["public.url"], mac: true) == .ignore)
check("「文件」App 拖 .txt（带文件名）→ 当文件", plan(["public.plain-text"], name: true, mac: false) == .fileCopy("public.plain-text"))
check("动态类型和占位类型跳过", plan(["com.apple.pasteboard.promised-file-url", "dyn.ah62d4", "public.mpeg-4"], name: true, mac: true)
      == .fileCopy("public.mpeg-4"))
check("只有占位类型 → 不接", plan(["com.apple.pasteboard.promised-file-url"], name: true, mac: true) == .ignore)
check("空 → 不接", plan([], mac: false) == .ignore)

// MARK: - ⑧ 影子行 atts、存盘、record

let page = CCChatSyncRules.parse(#"{"ok":true,"lines":[{"id":"cca-c1","ts":1797000000,"side":"user","source":"app","text":"[图片] ×2 帮我看看这个报错","seq":5,"atts":[{"id":"a1","kind":"image","name":"IMG_1.jpg","mime":"image/jpeg","size":812345,"w":2576,"h":1932},{"id":"a2","kind":"image","name":"IMG_2.jpg","mime":"image/jpeg","size":700000,"w":1932,"h":2576}]},{"id":"ccf-b1","ts":1797000010,"side":"bot","source":"app","text":"[图片] chart.png","seq":6,"atts":[{"id":"a3","kind":"image","name":"chart.png","mime":"image/png","size":48213,"w":1200,"h":800,"cap":"本周 MFU 曲线"}]},{"id":"ccr-f1","ts":1797000011,"side":"bot","source":"app","text":"图里能看到…","seq":7}],"more":false,"last_seq":7}"#)
check("⭐ 影子行 atts 解出来", page?.rows.first?.atts?.count == 2)
check("没带 atts 的行 → nil", page?.rows.last?.atts == nil)
let lines = CCChatSyncRules.lines(from: page?.rows ?? [], local: [], clipIDs: [])
check("⭐ 三行都并进来", lines.count == 3)
check("⭐ 用户发图行画右边、带 atts", lines.first.map { !$0.agent && $0.atts?.count == 2 } == true)
check("⭐ bot 发图行画左边、带 atts 和 cap", lines.dropFirst().first.map { $0.agent && $0.atts?.first?.cap == "本周 MFU 曲线" } == true)
let ownSkipped = CCChatSyncRules.lines(from: page?.rows ?? [], local: [], clipIDs: [], ownCIDs: ["c1"])
check("⭐ 本机自己发的 cca-<cid> 补拉回来不重画", ownSkipped.map(\.id) == ["ccf-b1", "ccr-f1"])
// App 打字的去重（同一句话 10 分钟内）不能把带附件的行吞掉
let localSame = [CCChatHistory.Line(id: "uuid-x", date: Date(timeIntervalSince1970: 1_797_000_000), agent: false,
                                     text: "[图片] ×2 帮我看看这个报错")]
check("带附件的行不走打字去重", CCChatSyncRules.lines(from: page?.rows ?? [], local: localSame, clipIDs: []).count == 3)
// 只有附件、text 空也不丢
let emptyText = CCChatSyncRules.parse(#"{"ok":true,"lines":[{"id":"ccf-z","ts":1,"side":"bot","text":"","seq":1,"atts":[{"id":"q","kind":"file","name":"a.txt","mime":"text/plain","size":3}]}],"more":false,"last_seq":1}"#)
check("text 空但有附件的行不丢", CCChatSyncRules.lines(from: emptyText?.rows ?? [], local: [], clipIDs: []).count == 1)
// 老服务端（没有 atts）照旧
let old = CCChatSyncRules.parse(#"{"ok":true,"lines":[{"id":"ccu-1","ts":1,"side":"user","source":"feishu","text":"[Attached image: a.jpg (saved at /tmp/feishu_a.jpg)]","seq":1}],"more":false,"last_seq":1}"#)
check("老服务端行照旧并进来（显示时占位）", CCChatSyncRules.lines(from: old?.rows ?? [], local: [], clipIDs: []).first?.atts == nil)

// 存盘往返
let enc = JSONEncoder()
enc.dateEncodingStrategy = .secondsSince1970
let dec = JSONDecoder()
dec.dateDecodingStrategy = .secondsSince1970
let withAtts = CCChatHistory.Line(id: "cca-c1", date: Date(timeIntervalSince1970: 5), agent: false, text: "[图片]", atts: [img, pdf])
let back = (try? enc.encode([withAtts])).flatMap { try? dec.decode([CCChatHistory.Line].self, from: $0) }
check("⭐ 带附件的行存盘往返不丢", back?.first == withAtts)
let legacy = Data(#"[{"id":"x","date":5,"agent":true,"text":"hi"}]"#.utf8)
check("⭐ 老数据（没有 atts 键）照读", (try? dec.decode([CCChatHistory.Line].self, from: legacy))?.first?.atts == nil)

// record：后来那版没带 atts，不能把图冲掉
let room = "cc-attach-test-\(UUID().uuidString)"
let h = CCChatHistory.shared
h.record(room: room, [withAtts])
h.record(room: room, [CCChatHistory.Line(id: "cca-c1", date: Date(timeIntervalSince1970: 5), agent: false, text: "[图片] 服务端版")])
let merged = h.lines(room: room).first
check("⭐ 实时那版没带 atts：沿用存下的附件", merged?.atts == [img, pdf], "\(String(describing: merged?.atts))")
check("文字照样更新", merged?.text == "[图片] 服务端版")
h.record(room: room, [CCChatHistory.Line(id: "ccf-only", date: Date(timeIntervalSince1970: 6), agent: true, text: "", atts: [pdf])])
check("⭐ 只有附件、没有字的行也记", h.lines(room: room).contains { $0.id == "ccf-only" })
h.record(room: room, [CCChatHistory.Line(id: "empty", date: Date(timeIntervalSince1970: 7), agent: true, text: "")])
check("没字也没附件的行照旧不记", !h.lines(room: room).contains { $0.id == "empty" })
// 清理测试写的文件
if let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
    try? FileManager.default.removeItem(at: base.appendingPathComponent("chat-history/\(room).json"))
}

// MARK: - ⑨ nonisolated（编译过就算过）

nonisolated func readFromNonisolatedContext() -> Int {
    let a = R.parseAck(Data(#"{"id":"a","status":"ok"}"#.utf8))
    let l = R.parseLineAtts(Data(#"{"id":"x","atts":[{"id":"a"}]}"#.utf8))
    let m = CCAttachMeta.parse(["id": "a"])
    _ = R.sanitizedImageProperties([:])
    _ = R.targetSize(width: 1, height: 1)
    _ = R.safeFileName("a")
    _ = R.evict([], budget: 1)
    _ = R.Variant(rawValue: "thumb")
    _ = R.pasteAction(types: [], fileURLCount: 0, text: nil)
    _ = R.dropPlan(types: [], hasName: false, isMac: false, isImage: { _ in false })
    _ = R.fileTopic + R.upTopic + R.ackTopic + R.lineAttsTopic
    return (a == nil ? 0 : 1) + (l == nil ? 0 : 1) + (m == nil ? 0 : 1)
}
check("后台回调里用得到的规则能从 nonisolated 上下文调", readFromNonisolatedContext() == 3)

print("\(failed == 0 ? "✅" : "❌") CCAttachRules: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
