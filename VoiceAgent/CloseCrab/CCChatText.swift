import Foundation

// 聊天气泡里的字「显示前」要做的两件纯文本处理 —— 2026-12-15。
//
// ① 附件标记换成占位（Chris：飞书转过来的带图消息，App 里露出了
//    「[Attached image: img_v3_xxx.jpg (saved at /tmp/feishu_xxx.jpg)]」）。
//
//    这串字是**服务端拼的**，给 bot 看的 —— CloseCrab `channels/feishu.py` 下载完附件后
//    写进用户消息正文（bot 要靠里面的路径去读图），同一份正文又经 `app_chat` 影子同步到 App。
//    所以服务端不能改（改了 bot 就看不见图），只在 App **显示时**认出来换掉。
//    服务端现在会拼出三种（`feishu.py` / `discord.py` 原文）：
//      [Attached image: <文件名> (saved at <路径>)]        富文本消息里的图
//      [Attached file: <文件名> (saved at <路径>)]         单发的图 / 文件 / 音视频；
//                                                          音视频后面可能再跟一段 [NOTE: …] 给 bot 的提示
//      [Failed to download image: <image_key>]             图没下下来
//
// ② 列表行首的「- 」「* 」「+ 」换成「• 」（飞书把 markdown 列表画成圆点；
//    我们只解析行内语法，原来行首的减号原样露着）。代码块（``` 围起来的）里不动。
//
// 只改显示：拷贝、存盘、发给服务端的都还是原文。
nonisolated enum CCChatText {
    // MARK: - ① 附件标记

    /// 图片占位。
    static let imageLabel = "[图片]"
    /// 图没下下来。
    static let imageFailedLabel = "[图片（下载失败）]"
    static let voiceLabel = "[语音]"
    static let videoLabel = "[视频]"
    /// 别的文件：「[文件] 报告.pdf」—— 文件名留着（它是用户自己发的东西，看得出是哪份），路径去掉。
    static let filePrefix = "[文件]"

    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff"]
    static let audioExts: Set<String> = ["ogg", "opus", "mp3", "wav", "m4a", "flac", "aac", "amr"]
    static let videoExts: Set<String> = ["mp4", "webm", "mov", "m4v", "avi", "mkv"]

    /// 「[Attached image|file: 名字 (saved at 路径)]」，后面可选跟一段「 [NOTE: …]」。
    /// 名字用非贪婪匹配，到最后那个「 (saved at 」为止；路径里不会有「)]」。
    private static let attached = try! NSRegularExpression(
        pattern: #"\[Attached (image|file):\s*(.*?)\s*\(saved at [^\n]*?\)\](?:[ \t]*\[NOTE:[^\]]*\])?"#
    )
    private static let failed = try! NSRegularExpression(pattern: #"\[Failed to download image:[^\]\n]*\]"#)

    /// 把正文里的附件标记换成占位。没有标记时原样返回（同一个字符串，不做任何别的改动）。
    static func attachments(_ s: String) -> String {
        guard s.contains("[Attached ") || s.contains("[Failed to download image") else { return s }
        var out = replace(failed, in: s) { _ in imageFailedLabel }
        out = replace(attached, in: out) { groups in
            let kind = groups[0]
            let name = groups[1]
            if kind == "image" { return imageLabel }
            return label(forFile: name)
        }
        return out
    }

    /// 单发附件按扩展名分：图 / 语音 / 视频 / 其他文件。
    static func label(forFile name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if imageExts.contains(ext) { return imageLabel }
        if audioExts.contains(ext) { return voiceLabel }
        if videoExts.contains(ext) { return videoLabel }
        let bare = (name as NSString).lastPathComponent
        return bare.isEmpty ? filePrefix : "\(filePrefix) \(bare)"
    }

    private static func replace(_ re: NSRegularExpression, in s: String,
                                with make: ([String]) -> String) -> String {
        let ns = s as NSString
        let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        var out = ""
        var cursor = 0
        for m in matches {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            var groups: [String] = []
            if m.numberOfRanges > 1 {
                for i in 1 ..< m.numberOfRanges {
                    let r = m.range(at: i)
                    groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
                }
            }
            out += make(groups)
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    // MARK: - ② 列表圆点

    static let bullet = "•"

    /// 行首（允许前面有缩进）的「- 」「* 」「+ 」换成「• 」。
    /// 只认「符号 ＋ 空格」：`---` 分隔线、`-1`、`*粗*` 都不动；``` 代码块里整段不动。
    static func bullets(_ s: String) -> String {
        guard s.contains("- ") || s.contains("* ") || s.contains("+ ") else { return s }
        var inFence = false
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                return String(line)
            }
            if inFence { return String(line) }
            guard let first = trimmed.first, first == "-" || first == "*" || first == "+" else {
                return String(line)
            }
            let after = trimmed.dropFirst()
            guard let sp = after.first, sp == " " || sp == "\t" else { return String(line) }
            let indent = line[line.startIndex ..< trimmed.startIndex]
            return String(indent) + bullet + " " + after.drop { $0 == " " || $0 == "\t" }
        }
        return lines.joined(separator: "\n")
    }
}
