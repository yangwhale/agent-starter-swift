// 按住说话带上输入框里的附件和字（`CCVoiceBundleRules`）。Chris 12-21 13:08：先把图拖进去、再按住说话，
// 一松手语音就单独出去了 —— 要图和语音一块发出去。
//
// 跑法：
//   mkdir -p /tmp/swtest-vbundle && cp VoiceAgent/CloseCrab/{CCChatHistory,CCChatText,CCAttachRules,CCVoiceBundleRules}.swift /tmp/swtest-vbundle/
//   cp Tests/CCVoiceBundleRulesTests.swift /tmp/swtest-vbundle/main.swift
//   docker run --rm -v /tmp/swtest-vbundle:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor *.swift -o t && ./t'

import Foundation

var passed = 0
var failed = 0
func check(_ label: String, _ cond: Bool, _ detail: String = "") {
    if cond { passed += 1 } else { failed += 1; print("  ✗ \(label)\(detail.isEmpty ? "" : ": \(detail)")") }
}

typealias R = CCVoiceBundleRules
typealias S = CCAttachRules.UploadState

func meta(_ id: String, image: Bool = true) -> CCAttachMeta {
    CCAttachMeta(id: id, kind: image ? "image" : "file", name: "\(id).jpg", mime: image ? "image/jpeg" : "text/plain",
                 size: 100, w: image ? 10 : nil, h: image ? 10 : nil)
}

// ① 没附件：行为完全不变（只有字也不带）
check("⭐ 托盘空 ⇒ none", R.decide(trayStates: [], text: "", serverSupports: true) == .none)
check("⭐ 托盘空、输入框有字 ⇒ 还是 none（没附件时行为不变）",
      R.decide(trayStates: [], text: "随便写点", serverSupports: true) == .none)
check("托盘空、老服务端 ⇒ none", R.decide(trayStates: [], text: "x", serverSupports: false) == .none)

// ② 老服务端：不带，托盘留着（退回两条）
for st in [[S.uploaded], [S.uploading], [S.preparing], [S.failed("x")]] {
    check("老服务端、托盘 \(st) ⇒ oldServer", R.decide(trayStates: st, text: "a", serverSupports: false) == .oldServer)
}

// ③ 还在压缩的：不带
check("有一个还在压缩 ⇒ notReady", R.decide(trayStates: [.uploaded, .preparing], text: "", serverSupports: true) == .notReady)
check("全在压缩 ⇒ notReady", R.decide(trayStates: [.preparing], text: "", serverSupports: true) == .notReady)

// ④ 能带：上传中 / 传完 / 失败过（会重传）都带；字有且不超长才带
check("⭐ 传完 ＋ 没字 ⇒ bundle 不带字", R.decide(trayStates: [.uploaded], text: "  \n ", serverSupports: true) == .bundle(includeText: false))
check("⭐ 传完 ＋ 有字 ⇒ bundle 带字", R.decide(trayStates: [.uploaded], text: " 看看 ", serverSupports: true) == .bundle(includeText: true))
check("还在上传 ⇒ 也带（服务端等它）", R.decide(trayStates: [.uploading, .uploaded], text: "", serverSupports: true) == .bundle(includeText: false))
check("上传失败过 ⇒ 也带（会重传）", R.decide(trayStates: [.failed("断了")], text: "", serverSupports: true) == .bundle(includeText: false))
let maxText = String(repeating: "字", count: CCAttachRules.maxTextChars)
check("字正好上限 ⇒ 带", R.decide(trayStates: [.uploaded], text: maxText, serverSupports: true) == .bundle(includeText: true))
check("字超上限 ⇒ 附件照带、字留在输入框", R.decide(trayStates: [.uploaded], text: maxText + "多", serverSupports: true) == .bundle(includeText: false))

// ⑤ caps
check("caps 有 voiceatts", R.supports(capsRaw: #"["quote","react","voiceatts"]"#))
check("caps 没有 voiceatts", !R.supports(capsRaw: #"["quote","react","resubmit"]"#))
check("没有 caps 属性（老服务端）", !R.supports(capsRaw: nil))
check("caps 解不出来", !R.supports(capsRaw: "voiceatts"))
check("caps 不是数组", !R.supports(capsRaw: #"{"voiceatts":true}"#))
check("能力名跟服务端对拍", R.capVoiceAtts == "voiceatts" && R.attsAttr == "cc.atts" && R.textAttr == "cc.text")

// ⑥ attributes
check("没 bundle ⇒ 空", R.attributes(nil).isEmpty)
check("没附件只有字 ⇒ 空", R.attributes(.init(atts: [], text: "x")).isEmpty)
let a = R.attributes(.init(atts: [meta("a1"), meta("b2", image: false)], text: "  说明 "))
let ids = (a["cc.atts"]?.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] }
check("⭐ cc.atts 是 id 的 JSON 数组、保序", ids == ["a1", "b2"], "\(String(describing: a["cc.atts"]))")
check("cc.text 去首尾空白", a["cc.text"] == "说明")
check("字空不写 cc.text", R.attributes(.init(atts: [meta("a1")], text: " ")).keys.sorted() == ["cc.atts"])
let tricky = R.attributes(.init(atts: [meta("x")], text: "引号\"和\n换行"))
check("字里有引号换行原样带（不是 JSON 拼的）", tricky["cc.text"] == "引号\"和\n换行")

// ⑦ 存盘往返
let b = R.Bundle(atts: [meta("a1"), meta("f", image: false)], text: "hi")
check("⭐ 存盘往返无损", R.encode(b).flatMap(R.decode) == b)
check("没附件的不算（读回 nil）", R.encode(.init(atts: [], text: "x")).flatMap(R.decode) == nil)
check("坏文件读回 nil", R.decode(Data("{oops".utf8)) == nil)

print("CCVoiceBundleRules: \(passed) 过，\(failed) 挂")
if failed > 0 { exit(1) }
