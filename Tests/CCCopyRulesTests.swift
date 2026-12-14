// 右边绿气泡「拷贝」取哪段字（`CCCopyRules`）—— 2026-12-15。
//
// 要钉住的：
//   ① 打字 / 飞书同步 / 另一台设备打的字：整条原文，只去首尾空白；中间换行、markdown 符号原样；空的不给菜单；
//   ② 本机语音：只拷转写成功的字；**占位符「没听到声音」「没识别出来」不拷**（那是 App 自己写的，不是我说的话）；
//      转写没回来不拷；ok 但空（显示成「没听到声音」）也不拷；
//   ③ 另一台设备的语音：去掉存盘的「🎤 」前缀；只有前缀没有字不拷；
//   ④ 菜单名「拷贝」；nonisolated（Mac 菜单回调之外也可能从后台调）。
//
// 跑法见 Tests/README.md：
//
//   mkdir -p /tmp/swtest && cp VoiceAgent/CloseCrab/CCCopyRules.swift VoiceAgent/CloseCrab/CCVoiceNoteRules.swift \
//     VoiceAgent/CloseCrab/CCHistoryAudioRules.swift VoiceAgent/CloseCrab/CCChatSyncRules.swift \
//     VoiceAgent/CloseCrab/CCChatHistory.swift /tmp/swtest/
//   cp Tests/CCCopyRulesTests.swift /tmp/swtest/main.swift
//   docker run --rm -v /tmp/swtest:/w -w /w swift:6.2-noble \
//     bash -c 'swiftc -swift-version 6 -default-isolation MainActor \
//                CCCopyRules.swift CCVoiceNoteRules.swift CCHistoryAudioRules.swift CCChatSyncRules.swift \
//                CCChatHistory.swift main.swift -o t && ./t'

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

typealias C = CCCopyRules
typealias T = CCVoiceNoteRules.Transcript

// MARK: - ① 文字

check("打字原文照拷", C.text("今天跑一下 A5B") == "今天跑一下 A5B")
check("去首尾空白换行", C.text("  \n你好\n ") == "你好")
check("中间换行保留", C.text("第一行\n第二行") == "第一行\n第二行")
check("markdown 符号原样（拷的是我打的字，不是渲染后的）", C.text("**粗** `x`") == "**粗** `x`")
check("飞书同步的那行跟打字同一条规则", C.text("飞书里发的话") == "飞书里发的话")
check("空串不给菜单", C.text("") == nil)
check("全空白不给菜单", C.text(" \n\t ") == nil)

// MARK: - ② 本机语音

check("⭐ 转写成功拷转写", C.voice(T(id: "a", status: .ok, text: "帮我看一下日志")) == "帮我看一下日志")
check("⭐ 没听到声音不拷占位符", C.voice(T(id: "a", status: .noVoice, text: "")) == nil)
check("⭐ 没识别出来不拷占位符", C.voice(T(id: "a", status: .failed, text: "")) == nil)
check("⭐ 失败但 text 里有残字也不拷", C.voice(T(id: "a", status: .failed, text: "残字")) == nil)
check("转写还没回来不拷", C.voice(nil) == nil)
check("ok 但空（气泡上显示「没听到声音」）不拷", C.voice(T(id: "a", status: .ok, text: "")) == nil)
check("ok 去首尾空白", C.voice(T(id: "a", status: .ok, text: " 你好 ")) == "你好")
// 气泡上显示的那行 ≠ 拷的字：占位符状态下显示有字、拷贝为空。
for st in [CCVoiceNoteRules.TranscriptStatus.noVoice, .failed] {
    let t = T(id: "a", status: st, text: "")
    check("占位符状态 \(st)：气泡有字但不拷", CCVoiceNoteRules.transcriptLine(t) != nil && C.voice(t) == nil)
}

// MARK: - ③ 另一台设备的语音

check("⭐ 去掉「🎤 」前缀", C.remoteVoice("🎤 另一台手机说的") == "另一台手机说的")
check("没前缀照拷", C.remoteVoice("纯转写") == "纯转写")
check("只有前缀不拷", C.remoteVoice("🎤 ") == nil)
check("只有前缀无空格不拷", C.remoteVoice("🎤") == nil)
check("空不拷", C.remoteVoice("") == nil)
check("中间的 🎤 不动", C.remoteVoice("🎤 说了 🎤 两次") == "说了 🎤 两次")

// MARK: - ④ 杂项

check("菜单名「拷贝」", C.menuTitle == "拷贝")
// 编译期：从非隔离上下文能调（拿掉 nonisolated 这里会报隔离错误）。
nonisolated func offMain() -> String? { C.text("x") }
check("nonisolated 可调", offMain() == "x")

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
