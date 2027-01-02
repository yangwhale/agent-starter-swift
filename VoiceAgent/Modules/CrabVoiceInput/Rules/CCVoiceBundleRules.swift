import Foundation

/// 按住说话带上输入框里的附件和字，合成一条发（Chris 2026-12-21 13:08：「我先把图拖进去，然后输入语音，
/// 一松手语音就出去了，我希望这个时候把图和语音一块发出去」）。纯 Foundation，离线可测（`Tests/CCVoiceBundleRulesTests.swift`）。
///
/// ## 原来为什么是两条
///
/// 托盘（`CCAttachSender.tray`）只有点「发送」才走 `cc.post`；按住说话（`CCVoiceNote`）松手只发 `cc.voice`
/// 字节流，根本不看托盘 —— 语音先单独一轮，托盘还挂在输入框里，再按发送又是一轮。
///
/// ## 现在
///
/// 松手那一刻（录音判为可发之后）看托盘：有附件、服务端 `cc.caps` 有 `voiceatts`、没有还在压缩的 ⇒
/// 托盘整组拿走（附件照旧各自走 `cc.file.up`，托盘一出现就在传），`cc.voice` 字节流 attributes 带上
/// `cc.atts`（att id 的 JSON 数组）和 `cc.text`（输入框里打的字）。服务端转写完、等附件到齐，合成**一条**交给 bot。
/// 托盘空 ⇒ 跟原来完全一样（输入框里只有字也不带：没附件时行为不变）。
/// 老服务端（没有 `voiceatts`）/ 托盘里还有在压缩的 ⇒ 不带，退回原来的两条，托盘留着。
nonisolated enum CCVoiceBundleRules {
    /// `cc.caps` 里这一项 ⇒ 服务端认 `cc.atts` / `cc.text`。
    static let capVoiceAtts = "voiceatts"
    static let attsAttr = "cc.atts"
    static let textAttr = "cc.text"

    /// 跟语音一起走的那几样。存在语音那段（`CCVoiceClips.Clip.bundle`）上：补发时原样再带。
    struct Bundle: Codable, Equatable, Sendable {
        var atts: [CCAttachMeta]
        var text: String
    }

    enum Decision: Equatable, Sendable {
        /// 托盘空：跟原来一样，语音单独发。
        case none
        /// 服务端不认（老服务端）：语音单独发，托盘留在输入框里。
        case oldServer
        /// 托盘里还有在读 / 压缩的（还没有可传的文件）：语音单独发，托盘留着。
        case notReady
        /// 托盘整组随语音走；`includeText` ＝ 输入框里的字也带上（有字且不超长）。
        case bundle(includeText: Bool)
    }

    /// 松手发语音时该怎么处理托盘和输入框。上传失败过的照样带（`CCAttachSender` 会重传，服务端等它）。
    static func decide(trayStates: [CCAttachRules.UploadState], text: String, serverSupports: Bool) -> Decision {
        guard !trayStates.isEmpty else { return .none }
        guard serverSupports else { return .oldServer }
        guard CCAttachRules.canSend(states: trayStates) else { return .notReady }
        let t = trimmed(text)
        return .bundle(includeText: !t.isEmpty && CCAttachRules.captionError(t) == nil)
    }

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `cc.caps` 属性原文里有没有 `voiceatts`。没有这个属性 / 解不出来 ⇒ false。
    static func supports(capsRaw: String?) -> Bool {
        guard let raw = capsRaw, let d = raw.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] else { return false }
        return arr.contains { ($0 as? String) == capVoiceAtts }
    }

    /// 字节流 attributes 里多出来的键。没附件 ⇒ 空（只有字不单独带，见 `decide`）。字空就不写 `cc.text`。
    static func attributes(_ b: Bundle?) -> [String: String] {
        guard let b, !b.atts.isEmpty else { return [:] }
        let ids = b.atts.map(\.id)
        guard let d = try? JSONSerialization.data(withJSONObject: ids), let s = String(data: d, encoding: .utf8) else {
            return [:]
        }
        var out = [attsAttr: s]
        let t = trimmed(b.text)
        if !t.isEmpty { out[textAttr] = t }
        return out
    }

    // MARK: - 存盘（语音那段旁边一个 `<id>.bundle.json`）

    static func encode(_ b: Bundle) -> Data? { try? JSONEncoder().encode(b) }
    static func decode(_ d: Data) -> Bundle? {
        guard let b = try? JSONDecoder().decode(Bundle.self, from: d), !b.atts.isEmpty else { return nil }
        return b
    }
}
