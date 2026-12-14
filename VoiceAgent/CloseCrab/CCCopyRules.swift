import Foundation

// 右边绿气泡（「我」说的话）「拷贝」取哪段字 —— 2026-12-15。
//
// Chris：「为啥不让我 select and copy 我这边发出的消息呢，包括文字、语音转文字，还有飞书转过来的。」
//
// 三种来源：
//   ① 打字 / 飞书同步来的 `ccu-` / 另一台设备打的字 `cca-` → 整条原文（`userBubble`）；
//   ② 本机按住说话的语音（`voiceBubble`）→ **只拷转写回来的字**，占位符（「没听到声音」「没识别出来」）不拷，
//      转写还没回来也没东西可拷；
//   ③ 另一台设备的语音 `ccv-`（`CCRemoteVoiceBubble`）→ 存盘那行去掉「🎤 」前缀后的转写。
//
// 只决定「拷什么」。界面怎么选：文字直接 `.textSelection(.enabled)`（同 bot 回复气泡）；
// 语音气泡整个是回放按钮，iOS 上靠长按菜单「拷贝」（取这里的字），Mac 上转写那段挪出按钮、可以拖选。
nonisolated enum CCCopyRules {
    /// 打字 / 飞书同步 / 另一台设备打的字：去掉首尾空白，空的不给菜单。
    static func text(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// 本机语音：转写成功且有字才拷。`transcriptLine` 显示的「没听到声音」「没识别出来」是占位符，不是我说的话。
    static func voice(_ t: CCVoiceNoteRules.Transcript?) -> String? {
        guard let t, t.status == .ok else { return nil }
        return text(t.text)
    }

    /// 另一台设备的语音：存盘行原文（可能带「🎤 」前缀）。
    static func remoteVoice(_ raw: String) -> String? {
        text(CCHistoryAudioRules.transcript(raw))
    }

    /// 菜单项的字（跟系统「拷贝」同名，Mac / iOS 中文系统菜单里都叫这个）。
    static let menuTitle = "拷贝"
}
