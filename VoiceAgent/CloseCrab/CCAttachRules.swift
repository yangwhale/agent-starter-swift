import Foundation

/// App 收发图片和文件（附件第一期，2026-12-14 Chris 拍板）的**纯规则** —— 只依赖 Foundation，
/// 离线可测（`Tests/CCAttachRulesTests.swift`）。协议以 `docs/attachments-design.md` 为准：
///
/// | 名字 | 类型 | 方向 |
/// |---|---|---|
/// | `cc.file.up` | 字节流（流 id ＝ att id，attributes `kind` / `w` / `h` / `orig`） | App → `<房间>-speaker` |
/// | `cc.file.ack` | reliable 数据包 `{v, id, status, size?}` | bot → 发送方 |
/// | `cc.post` | RPC `{cid, text?, atts:[id…]}` → `{ok, id:"cca-<cid>"}` / `{ok:false, error, ids?}` | App → bot |
/// | `cc.line.atts` | reliable 数据包 `{v, id:<段 id>, atts:[…]}`，紧挨在 `lk.transcription` 之前 | bot → App |
/// | `cc.file` | 字节流，attributes `id` / `variant`＝`thumb`/`full` | bot → App |
/// | `cc.file.get` | RPC `{id, variant}` → `{ok, id, variant, mime, bytes}` / `{ok:false, error:"expired"\|"bad_request"}` | App → bot |
///
/// 界面、LiveKit、ImageIO 都不在这里：上传在 `CCAttachSender`，收和缓存在 `CCFileStore`，
/// 压图在 `CCAttachImage`，气泡在 `CCAttachViews`。
///
/// 整个类型 `nonisolated`：数据包 / 字节流回调和压图都在后台线程调这里（工程默认 MainActor 隔离）。
nonisolated enum CCAttachRules {
    // MARK: - 协议名（逐字对齐设计文档 §2.1 / §2.2）

    static let upTopic = "cc.file.up"
    static let ackTopic = "cc.file.ack"
    static let postRPC = "cc.post"
    static let lineAttsTopic = "cc.line.atts"
    static let fileTopic = "cc.file"
    static let getRPC = "cc.file.get"

    // MARK: - 上限

    /// 一条消息最多几个附件（`cc.post` 的 `atts ≤ 9`；第 5 条「一次最多 9 张」）。图片和文件合计。
    static let maxPerMessage = 9
    /// 文件上限 50 MB（拍板第 2 条）。**按 10^6 算**：服务端不管按 MB 还是 MiB 判，App 都不会放过一个服务端要拒的。
    static let maxFileBytes = 50_000_000
    /// 图片（压过之后 / GIF 原样）上限 20 MB（协议 `cc.file.up` 那一行），同样按 10^6。
    static let maxImageBytes = 20_000_000
    /// 说明文字上限（`cc.post` 的 `text ≤ 2000 字`，同服务端 `_CHAT_MAX_CHARS`）。
    static let maxTextChars = 2000
    /// `cc.post` 回包超时：服务端最多等附件 30 秒，App 等 40 秒（协议原文）。
    static let postTimeout: TimeInterval = 40
    /// `cc.file.get` 回执超时（同 `cc.audio`）。
    static let getTimeout: TimeInterval = 10
    /// 字节流发完以后等 `cc.file.ack` 多久。等不到不算失败 —— `cc.post` 才是最终裁判（服务端会回 missing）。
    static let ackWait: TimeInterval = 15

    // MARK: - 图片处理（拍板第 3 条）

    /// 长边上限：Claude 4.7+ 的原生分辨率上限（设计 §1 第 7 行）。
    static let longEdge = 2576
    static let jpegQuality = 0.85
    /// 托盘 / 气泡缩略图的长边（服务端也是 512px）。
    static let thumbEdge = 512
    static let thumbQuality = 0.7

    /// 缩到长边 `longEdge` 以内的目标像素尺寸（不放大）。宽高 ≤ 0 → nil。
    static func targetSize(width: Int, height: Int, longEdge: Int = longEdge) -> (w: Int, h: Int)? {
        guard width > 0, height > 0, longEdge > 0 else { return nil }
        let long = max(width, height)
        guard long > longEdge else { return (width, height) }
        let s = Double(longEdge) / Double(long)
        let w = width >= height ? longEdge : max(1, Int((Double(width) * s).rounded()))
        let h = height > width ? longEdge : max(1, Int((Double(height) * s).rounded()))
        return (w, h)
    }

    /// EXIF 方向 5–8 是转了 90°：转正以后宽高对调。
    static func orientedSize(width: Int, height: Int, orientation: Int) -> (w: Int, h: Int) {
        (5 ... 8).contains(orientation) ? (height, width) : (width, height)
    }

    /// 写出 JPEG 时带哪些元数据：**白名单**，只留拍摄时间，方向固定为 1（像素已经按方向转正）。
    ///
    /// GPS（`{GPS}`）、IPTC 里的城市 / 国家、XMP、厂商私有块（`{MakerApple}` 等）、机型一律不带 ——
    /// 用黑名单的话，下一版系统多出一个带位置的块就漏了（拍板第 3 条「去掉 GPS 等位置信息」）。
    /// 键名就是 ImageIO 常量的字符串值：`kCGImagePropertyExifDictionary` ＝ "{Exif}"、
    /// `kCGImagePropertyOrientation` ＝ "Orientation"、`kCGImagePropertyTIFFDictionary` ＝ "{TIFF}"。
    static func sanitizedImageProperties(_ props: [String: Any]) -> [String: Any] {
        var out: [String: Any] = ["Orientation": 1]
        if let exif = props["{Exif}"] as? [String: Any] {
            var keep: [String: Any] = [:]
            for k in exifKeep { if let v = exif[k] { keep[k] = v } }
            if !keep.isEmpty { out["{Exif}"] = keep }
        }
        out["{TIFF}"] = ["Orientation": 1]
        return out
    }

    static let exifKeep = ["DateTimeOriginal", "OffsetTimeOriginal"]

    /// 一个文件该怎么处理（按扩展名）：重新编码成 JPEG 的图 / 原样发的图（GIF，Claude 只取第一帧）/ 普通文件。
    enum Route: Equatable { case reencode, rawImage, file }

    static let reencodeExts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "webp"]

    static func route(fileName: String) -> Route {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == "gif" { return .rawImage }
        return reencodeExts.contains(ext) ? .reencode : .file
    }

    /// 压成 JPEG 以后的名字：扩展名换成 .jpg（没有扩展名就加上）。
    static func jpegName(_ name: String) -> String {
        let base = (safeFileName(name) as NSString).deletingPathExtension
        return (base.isEmpty ? "image" : base) + ".jpg"
    }

    /// 相册 / 拍照 / 粘贴来的图没有文件名：`IMG_20261214_163100_1.jpg` 这种（时间按 `timeZone`）。
    static func generatedName(prefix: String, date: Date, index: Int, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let stamp = String(format: "%04d%02d%02d_%02d%02d%02d",
                           c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return "\(prefix)_\(stamp)_\(index).jpg"
    }

    /// 存本地用的文件名：去掉路径分隔符、控制字符、开头的点，最长 120 个字符（保住扩展名），空了叫 `file`。
    static func safeFileName(_ name: String) -> String {
        var s = String(name.unicodeScalars.filter { $0.value >= 0x20 && $0 != "/" && $0 != "\\" && $0 != ":" && $0.value != 0x7F }
            .map(Character.init))
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.count > 120 {
            let ext = (s as NSString).pathExtension
            let keep = ext.isEmpty || ext.count > 10 ? 120 : 119 - ext.count
            s = String(s.prefix(keep)) + (ext.isEmpty || ext.count > 10 ? "" : "." + ext)
        }
        return s.isEmpty ? "file" : s
    }

    // MARK: - 数量和大小校验（拍板第 2 / 5 条）

    /// 托盘里已经有 `existing` 个，又来 `incoming` 个：收几个、丢几个。
    static func admitCount(existing: Int, incoming: Int) -> (take: Int, dropped: Int) {
        let room = max(0, maxPerMessage - max(0, existing))
        let take = min(room, max(0, incoming))
        return (take, max(0, incoming) - take)
    }

    enum Rejection: Equatable {
        case tooMany(dropped: Int)
        case tooLarge(name: String, bytes: Int, limit: Int, image: Bool)
        case empty(name: String)
        case unreadable(name: String)
    }

    /// 准备好的附件（图片按压过之后的大小）能不能发。nil ＝ 能。
    static func sizeCheck(name: String, bytes: Int, image: Bool) -> Rejection? {
        if bytes <= 0 { return .empty(name: name) }
        let limit = image ? maxImageBytes : maxFileBytes
        return bytes > limit ? .tooLarge(name: name, bytes: bytes, limit: limit, image: image) : nil
    }

    /// 托盘上方那行提示。
    static func message(_ r: Rejection) -> String {
        switch r {
        case let .tooMany(n): "一次最多发 \(maxPerMessage) 个，多出的 \(n) 个没加进来"
        case let .tooLarge(name, bytes, limit, image):
            "「\(name)」\(image ? "压缩后仍有" : "有") \(byteLabel(bytes))，超过 \(byteLabel(limit)) 上限"
        case let .empty(name): "「\(name)」是空文件"
        case let .unreadable(name): "「\(name)」读不出来"
        }
    }

    /// 说明文字能不能发。nil ＝ 能。
    static func captionError(_ text: String) -> String? {
        text.count > maxTextChars ? "说明太长（\(text.count) 字），最多 \(maxTextChars) 字" : nil
    }

    // MARK: - 托盘和消息状态

    enum UploadState: Equatable, Sendable {
        /// 正在读 / 压缩（还没有可发的文件）。
        case preparing
        case uploading
        /// 字节流发完了（收到 ack ok，或者等不到 ack —— 交给 `cc.post` 裁判）。
        case uploaded
        case failed(String)
    }

    /// 发送键亮不亮：托盘不空、而且没有还在压缩的。上传中、上传失败都能点（发送时会等 / 重传）。
    static func canSend(states: [UploadState]) -> Bool {
        !states.isEmpty && !states.contains(.preparing)
    }

    enum SendState: String, Codable, Sendable {
        case sending, sent, failed
    }

    // MARK: - 上行：cc.file.up 的 attributes、ack、cc.post

    static func upAttributes(image: Bool, w: Int?, h: Int?) -> [String: String] {
        var a = ["kind": image ? "image" : "file", "orig": "0"]
        if image, let w, let h, w > 0, h > 0 {
            a["w"] = String(w)
            a["h"] = String(h)
        }
        return a
    }

    struct Ack: Equatable, Sendable {
        let id: String
        let status: String
        let size: Int?
    }

    static func parseAck(_ data: Data) -> Ack? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = o["id"] as? String, CCAttachMeta.validID(id),
              let status = o["status"] as? String, !status.isEmpty
        else { return nil }
        return Ack(id: id, status: status, size: (o["size"] as? NSNumber)?.intValue)
    }

    /// ack 的状态 → 失败原因。nil ＝ ok。
    static func ackFailure(_ status: String) -> String? {
        switch status {
        case "ok": nil
        case "too_big": "文件太大，服务端没收"
        case "bad_sender": "服务端不认这台设备"
        default: "服务端没存下"
        }
    }

    /// 字节流发送超时：按 150 KB/s 的保守速率算，夹在 30–600 秒（50 MB ≈ 363 秒）。
    static func uploadTimeout(bytes: Int) -> TimeInterval {
        min(600, max(30, 30 + Double(max(0, bytes)) / 150_000))
    }

    /// `cc.post` 入参。text 去首尾空白，空的不带这个键。
    /// `quote`：引用（`CCQuoteRules.payload` 的输出，App 引用第一期 2026-12-15）；nil 不带这个键，老格式逐字不变。
    static func postRequest(cid: String, text: String, atts: [String], quote: [String: Any]? = nil) -> String {
        var obj: [String: Any] = ["cid": cid, "atts": atts]
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { obj["text"] = t }
        if let quote { obj["quote"] = quote }
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    struct PostReply: Equatable, Sendable {
        let ok: Bool
        let id: String
        let error: String
        let ids: [String]
    }

    static func parsePost(_ json: String) -> PostReply? {
        guard let data = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ok = o["ok"] as? Bool
        else { return nil }
        return PostReply(ok: ok, id: o["id"] as? String ?? "", error: o["error"] as? String ?? "",
                         ids: (o["ids"] as? [String] ?? []).filter(CCAttachMeta.validID))
    }

    enum PostOutcome: Equatable, Sendable {
        case sent(lineID: String)
        /// 服务端说缺这几个：重传它们再发一次 `cc.post`。只在第一次（attempt 0）给。
        case reupload([String])
        case failed(String)
    }

    static func outcome(_ reply: PostReply?, attempt: Int) -> PostOutcome {
        guard let reply else { return .failed("服务端回包看不懂") }
        if reply.ok { return .sent(lineID: reply.id) }
        switch reply.error {
        case "missing":
            if attempt == 0, !reply.ids.isEmpty { return .reupload(reply.ids) }
            return .failed("服务端没收齐附件")
        case "too_many": return .failed("一次最多 \(maxPerMessage) 个附件")
        case "not_ready": return .failed("bot 还没准备好，稍后再试")
        case "": return .failed("发送失败")
        default: return .failed("发送失败：\(reply.error)")
        }
    }

    /// RPC 本身失败（SDK 抛的 `RpcError`）→ 气泡旁那行原因。`code` 取不到传 nil。
    static func rpcFailure(code: Int?, message: String) -> String {
        switch code {
        case 1400: "服务端还不支持收附件（等服务端更新）"
        case 1401: "bot 不在房间里"
        case 1501, 1502: "发送超时"
        case 1503: "bot 断开了"
        default: message.isEmpty ? "发送失败" : message
        }
    }

    /// 本机发出去的那条在影子 / 其他设备上的段 id（`cca-<cid>`）。
    static func lineID(cid: String) -> String { "cca-\(cid)" }

    /// 段 id 是不是本机自己发的某一条（本机已经画了自己那份）。
    static func isOwnLine(_ id: String, ownCIDs: Set<String>) -> Bool {
        id.hasPrefix("cca-") && ownCIDs.contains(String(id.dropFirst(4)))
    }

    // MARK: - 下行：cc.line.atts、cc.file、cc.file.get

    /// `cc.line.atts` 数据包 → (段 id, 附件)。看不懂 / 没有附件 → nil。
    static func parseLineAtts(_ data: Data) -> (id: String, atts: [CCAttachMeta])? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = o["id"] as? String, !id.isEmpty,
              let atts = CCAttachMeta.parseList(o["atts"])
        else { return nil }
        return (id, atts)
    }

    enum Variant: String, Sendable, CaseIterable {
        case thumb, full
    }

    static func getRequest(id: String, variant: Variant) -> String {
        let obj: [String: String] = ["id": id, "variant": variant.rawValue]
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    struct GetReply: Equatable, Sendable {
        let ok: Bool
        let id: String
        let variant: String
        let mime: String
        let bytes: Int
        let error: String
    }

    static func parseGet(_ json: String) -> GetReply? {
        guard let data = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return GetReply(ok: o["ok"] as? Bool ?? false, id: o["id"] as? String ?? "",
                        variant: o["variant"] as? String ?? "", mime: o["mime"] as? String ?? "",
                        bytes: (o["bytes"] as? NSNumber)?.intValue ?? 0, error: o["error"] as? String ?? "")
    }

    /// 取回状态。界面只对 fetching / expired / failed 有反应（同 `CCHistoryAudioRules.Status`）。
    enum FetchStatus: Equatable, Sendable {
        case idle, fetching
        /// 服务端说没了（30 天 / 5 GiB 裁掉了）—— 不自动重试。
        case expired
        /// 没取到（断线、超时）—— 点一下再试。
        case failed
    }

    static func fetchStatus(after reply: GetReply?) -> FetchStatus {
        guard let reply else { return .failed }
        if reply.ok { return .fetching }
        return reply.error == "expired" ? .expired : .failed
    }

    static func fetchLabel(_ s: FetchStatus, image: Bool) -> String? {
        switch s {
        case .idle: nil
        case .fetching: image ? "正在取图片…" : "正在取文件…"
        case .expired: "原文件已过期"
        case .failed: "没取到，点一下再试"
        }
    }

    /// 回执 ok 之后等字节流最多多久：按 150 KB/s 算，夹在 15–400 秒。
    static func streamWait(bytes: Int) -> TimeInterval {
        min(400, max(15, Double(max(0, bytes)) / 150_000 + 15))
    }

    // MARK: - 显示

    /// 「1.2 MB」「820 KB」「512 B」—— 按 10^3 进位，跟 Finder / 飞书一样。
    static func byteLabel(_ bytes: Int) -> String {
        let b = max(0, bytes)
        if b < 1000 { return "\(b) B" }
        if b < 1_000_000 { return "\(Int((Double(b) / 1000).rounded())) KB" }
        if b < 1_000_000_000 {
            let mb = Double(b) / 1_000_000
            return mb < 10 ? String(format: "%.1f MB", mb) : "\(Int(mb.rounded())) MB"
        }
        return String(format: "%.1f GB", Double(b) / 1_000_000_000)
    }

    /// 文件卡片左边的 SF Symbol（设计 §4.4：doc.richtext / tablecells / doc.text / film / archivebox / doc）。
    static func fileSymbol(name: String, mime: String = "") -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf", "doc", "docx", "pages", "rtf", "ppt", "pptx", "key", "odt": return "doc.richtext"
        case "xls", "xlsx", "csv", "tsv", "numbers", "ods": return "tablecells"
        // Markdown / 代码 / 纯文本分开画（2026-12-14，查看页上线时一起分的）：一眼知道点开是排版页还是等宽页。
        case "md", "markdown", "mdown", "mkd", "mkdn": return "text.alignleft"
        case "json", "jsonl", "ndjson", "yaml", "yml", "xml", "html", "htm", "py", "swift", "js", "ts", "tsx", "jsx",
             "c", "cc", "cpp", "h", "hpp", "go", "rs", "java", "kt", "rb", "toml", "ini", "sql", "css", "proto":
            return "chevron.left.forwardslash.chevron.right"
        case "sh", "bash", "zsh": return "terminal"
        case "txt", "log", "out", "err": return "doc.plaintext"
        case "mp4", "mov", "m4v", "webm", "avi", "mkv": return "film"
        case "mp3", "m4a", "wav", "ogg", "opus", "flac", "aac": return "waveform"
        case "zip", "tar", "gz", "tgz", "7z", "rar", "bz2", "xz": return "archivebox"
        case "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp": return "photo"
        default: break
        }
        if mime == "text/markdown" || mime == "text/x-markdown" { return "text.alignleft" }
        if mime.hasPrefix("text/") { return "doc.text" }
        if mime.hasPrefix("video/") { return "film" }
        if mime.hasPrefix("audio/") { return "waveform" }
        if mime.hasPrefix("image/") { return "photo" }
        return "doc"
    }

    /// 图片气泡最大尺寸（设计 §4.4）：iPhone 220×300，Mac 280×360。
    static let bubbleMaxPhone = (w: 220.0, h: 300.0)
    static let bubbleMaxMac = (w: 280.0, h: 360.0)
    /// 最短边不小于它（太细长的图裁成填满，不画成一条线）。
    static let bubbleMinSide = 60.0

    /// 图片气泡画多大：按宽高比缩进 `maxW × maxH`，不放大到超过原图（太小的拉到 `minSide`），
    /// 太细长的两边各自夹在 [minSide, max] 里（画的时候 scaledToFill 裁掉）。宽高不知道 → 4:3 占满宽。
    static func bubbleSize(w: Int?, h: Int?, maxW: Double, maxH: Double,
                           minSide: Double = bubbleMinSide) -> (w: Double, h: Double) {
        guard let w, let h, w > 0, h > 0 else { return (maxW, (maxW * 0.75).rounded()) }
        let s = min(maxW / Double(w), maxH / Double(h), 1)
        let bw = min(maxW, max(minSide, (Double(w) * s).rounded()))
        let bh = min(maxH, max(minSide, (Double(h) * s).rounded()))
        return (bw, bh)
    }

    // MARK: - 一行怎么画（图片 / 文件 / 占位）

    enum Piece: Equatable, Identifiable {
        case image(CCAttachMeta)
        case file(CCAttachMeta)
        var id: String {
            switch self {
            case let .image(m): "i-\(m.id)"
            case let .file(m): "f-\(m.id)"
            }
        }
    }

    struct Display: Equatable {
        /// 一个附件一个气泡（第一期不做九宫格），按服务端给的顺序。
        let pieces: [Piece]
        /// 附件下面那个文字气泡。nil ＝ 不画。
        let caption: String?
        /// 没有附件元数据 ⇒ 整行是普通文字（附件标记已换成「[图片]」占位，`CCChatText`）。
        var isPlaceholderOnly: Bool { pieces.isEmpty }
    }

    /// 一行聊天该怎么画：
    /// - 有 `atts`：每项一个气泡（`kind == image` 且 mime 是 `image/*` → 图片，其余 → 文件卡片），
    ///   `text` 去掉兜底的「[图片] ×3」「[文件] 名」之后剩下的才当说明；
    /// - 没有：照原来画文字，附件标记换「[图片]」占位（`CCChatText.attachments`，飞书老行、老服务端）。
    static func display(text: String, atts: [CCAttachMeta]?) -> Display {
        guard let atts, !atts.isEmpty else {
            let t = CCChatText.attachments(text)
            return Display(pieces: [], caption: t.isEmpty ? nil : t)
        }
        let pieces = atts.map { m -> Piece in
            m.isImage && (m.mime.isEmpty || m.mime.lowercased().hasPrefix("image/")) ? .image(m) : .file(m)
        }
        let cap = stripLabels(text, atts: atts)
        return Display(pieces: pieces, caption: cap.isEmpty ? nil : cap)
    }

    private static let labelToken = try! NSRegularExpression(
        pattern: #"\[(图片|文件|视频|语音|图片（下载失败）)\](?:[ \t]*[×xX][ \t]*\d+)?"#)

    /// 兜底字里去掉附件标签，剩下用户 / bot 自己的话。
    ///
    /// 服务端给老 App 写的兜底字形如「[图片] ×3 帮我看看」「[图片] chart.png」「[文件] 报告.pdf」
    /// （设计 §2.2 / §3.3）；飞书原始标记先换成占位再去。按附件名精确去「[图片] 名」「[文件] 名」，
    /// 再去裸的「[图片]」「[图片] ×N」，最后每行收拢多余空白、去掉首尾空行。
    static func stripLabels(_ text: String, atts: [CCAttachMeta]) -> String {
        var s = CCChatText.attachments(text)
        for m in atts where !m.name.isEmpty {
            for tag in ["[图片]", "[文件]", "[视频]", "[语音]", "📎"] {
                s = s.replacingOccurrences(of: "\(tag) \(m.name)", with: "")
            }
        }
        let ns = s as NSString
        s = labelToken.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var l = String(line)
            while l.contains("  ") { l = l.replacingOccurrences(of: "  ", with: " ") }
            return l.trimmingCharacters(in: .whitespaces)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 本机发出去那条记进聊天记录时的兜底字（会话列表预览、拷贝都用它）：
    /// 「[图片] ×2 说明」「[文件] 报告.pdf 说明」，单张图「[图片] 说明」。
    static func fallbackText(atts: [CCAttachMeta], text: String) -> String {
        let images = atts.filter(\.isImage).count
        let files = atts.filter { !$0.isImage }
        var parts: [String] = []
        if images == 1 { parts.append(CCChatText.imageLabel) }
        if images > 1 { parts.append("\(CCChatText.imageLabel) ×\(images)") }
        if files.count == 1 { parts.append("\(CCChatText.filePrefix) \(files[0].name)") }
        if files.count > 1 { parts.append("\(CCChatText.filePrefix) ×\(files.count)") }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { parts.append(t) }
        return parts.joined(separator: " ")
    }

    // MARK: - Mac ⌘V 粘贴（设计 §4.1）

    enum PasteAction: Equatable { case files, image, text }

    /// 剪贴板里有 Finder 拷的文件 → 进托盘；只有图片（截图）→ 转 JPEG 进托盘；有文字 → 照旧粘贴文字
    /// （网页里连图带字拷的那种按文字粘，不吞掉用户要的字）。
    static func pasteAction(hasFileURLs: Bool, hasImage: Bool, hasText: Bool) -> PasteAction {
        if hasFileURLs { return .files }
        if hasImage && !hasText { return .image }
        return .text
    }

    // MARK: - 剪贴板 / 拖放内容怎么认（12-14 18:35 Chris：「还不能贴剪切板里 copy 的图片，或者直接拖一个文件过来」）

    /// 能直接当图片字节读的类型，**按偏好排**：先无损的 PNG，再原始压缩格式，最后 TIFF（截图 / 系统给的通用位图，
    /// 体积大、最后才用）。后两个是 AppKit 老名字（有的 app 只写这两种）。
    static let pasteImageTypes = [
        "public.png", "public.jpeg", "public.heic", "public.heif", "com.compuserve.gif", "org.webmproject.webp",
        "public.tiff", "Apple PNG pasteboard type", "NSTIFFPboardType",
    ]

    /// 剪贴板 / 拖放里能读的那种图片类型（`pasteImageTypes` 里排最前的），没有就 nil。
    static func preferredImageType(_ types: [String]) -> String? {
        pasteImageTypes.first { types.contains($0) }
    }

    /// 整段字只是一个网址（浏览器「拷贝图片」会顺手放一份图片地址当文字）。
    static func isLoneURL(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace) else { return false }
        let lower = t.lowercased()
        return ["http://", "https://", "file://", "data:image/"].contains { lower.hasPrefix($0) }
    }

    /// 一次 ⌘V / 长按「粘贴」/ 拖到输入框上，按剪贴板（拖放板）里**实际有的类型**判：
    /// - 有本地文件地址（Finder 拷的、拖来的）→ 文件进托盘（Finder 还会顺手放文件名当文字、文件图标当 TIFF，都不算）；
    /// - 有图且没有正经文字 → 图进托盘。「正经文字」不含**只有一个网址**的那种（浏览器拷图片附带的图片地址）；
    /// - 其余 → 照常粘文字（网页 / 文档里连图带字拷的，按文字粘，不吞掉要的字）。
    /// `types`：剪贴板类型标识（UTI 或 AppKit 老名字）；`fileURLCount`：读到的本地文件个数；`text`：纯文字内容。
    static func pasteAction(types: [String], fileURLCount: Int, text: String?) -> PasteAction {
        pasteAction(hasImage: preferredImageType(types) != nil, fileURLCount: fileURLCount, text: text)
    }

    /// 同上，图片有没有由调用方判（iOS 用 `UIPasteboard.hasImages`：有的 app 只放 UIKit 自己的图片类型，按 UTI 认不全）。
    static func pasteAction(hasImage: Bool, fileURLCount: Int, text: String?) -> PasteAction {
        let t = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let realText = !t.isEmpty && !(hasImage && isLoneURL(t))
        return pasteAction(hasFileURLs: fileURLCount > 0, hasImage: hasImage, hasText: realText)
    }

    /// 输入框「粘贴」菜单该不该亮：剪贴板里有文字时本来就亮；**只有图片 / 文件时也要亮**
    /// （不然 Mac 截图后 ⌘V、iPhone 拷图后长按，菜单是灰的，粘贴的代码根本走不到 —— 第一版就栽在这）。
    static func pasteEnabled(types: [String], hasFileURL: Bool) -> Bool {
        hasFileURL || preferredImageType(types) != nil
    }

    /// 拖进聊天区的一项怎么读（`NSItemProvider`）。
    enum DropPlan: Equatable {
        /// Mac：Finder 拖来的文件，直接拿文件地址（拖放自带沙箱授权）。
        case fileURL
        /// 只有图片字节（网页、「照片」拖来的图）：按这个类型取数据。
        case imageData(String)
        /// 文件（iPad「文件」App、Mac 上别的 app 给的文件）：按这个类型取一份临时副本、当场拷走。
        case fileCopy(String)
        /// 不是附件（拖来一段字、一个网址）：不接，交给输入框照常插字。
        case ignore
    }

    /// 只描述「放的是什么」、不代表内容的类型：拿它们去取文件取不到东西。
    static let dropSkipTypes: Set<String> = [
        "public.file-url", "public.url", "com.apple.pasteboard.promised-file-url",
        "com.apple.NSFilePromiseItemMetaData", "com.apple.pasteboard.promised-file-content-type",
    ]

    /// 纯文字 / 网址类：没带文件名时当「拖来一段字」，不当附件。
    static let dropTextTypes: Set<String> = [
        "public.plain-text", "public.utf8-plain-text", "public.utf16-plain-text", "public.text",
        "public.rtf", "public.html", "public.url", "public.file-url", "com.apple.webarchive",
        "com.apple.flat-rtfd", "public.utf16-external-plain-text", "public.url-name",
    ]

    /// 一项拖放怎么读。`types`＝`registeredTypeIdentifiers`（顺序＝提供方的偏好）；`hasName`＝带 `suggestedName`
    /// （「文件」App 拖来的都带；拖一段字不带）；`isMac`：只有 Mac 认文件地址；`isImage`：这个类型是不是图片
    /// （App 里用 `UTType.conforms(to: .image)`，测试里传假的）。
    static func dropPlan(types: [String], hasName: Bool, isMac: Bool, isImage: (String) -> Bool) -> DropPlan {
        let hasFileURL = types.contains("public.file-url")
        if isMac, hasFileURL { return .fileURL }
        // 只有图片数据（没有文件地址）→ 按图片取字节。
        if !hasFileURL, let t = types.first(where: isImage) { return .imageData(t) }
        let content = types.filter { !dropSkipTypes.contains($0) && !$0.hasPrefix("dyn.") }
        // 全是文字类、又没文件名 ＝ 拖来一段字：不是附件。
        if !hasName, content.allSatisfy({ dropTextTypes.contains($0) }) { return .ignore }
        guard let t = content.first else { return .ignore }
        return .fileCopy(t)
    }

    // MARK: - 本地缓存（拍板第 7 条：缩略图 200 MB ＋ 原件 1 GB，LRU）

    static let thumbBudget = 200_000_000
    static let fullBudget = 1_000_000_000

    /// LRU：按最后使用时间从新到旧留，累计不超过 `budget`；第一个装不下的和比它更旧的全删，返回要删的。
    /// **最新的那一个永远留**（哪怕它自己就超了 —— 刚取回来就删等于白取）；
    /// 时间一样按名字排，结果稳定。
    static func evict(_ entries: [(name: String, bytes: Int, lastUsed: Date)], budget: Int) -> [String] {
        let sorted = entries.sorted { a, b in
            a.lastUsed != b.lastUsed ? a.lastUsed > b.lastUsed : a.name < b.name
        }
        var total = 0
        var full = false
        var drop: [String] = []
        for (i, e) in sorted.enumerated() {
            let b = max(0, e.bytes)
            if i == 0 || (!full && total + b <= budget) {
                total += b
            } else {
                full = true             // 一旦装不下，更旧的全删（严格 LRU，不拿小的旧文件去填空）
                drop.append(e.name)
            }
        }
        return drop
    }
}
