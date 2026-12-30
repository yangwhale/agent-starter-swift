import Foundation

/// 右侧 sidebar（Mac / iPad）的**纯逻辑**：tab 状态机、点链接 / 附件 / 步骤图标走哪条路、地址栏、
/// 链接文字冒充域名的检测、快捷键映射、后台任务分组、网页视图池的淘汰策略。离线可测（`Tests/CCSidebarRulesTests.swift`）。
///
/// 设计稿 `docs/sidebar-design.md`（Chris 12-14 拍板：Q1–Q12 全按推荐、iPhone 一次一页、sidebar 不限宽、能全屏）。
/// 分栏宽度规则不在这里，在 `CCMacColumns.split`（跟三栏同一处）。
///
/// 只依赖 Foundation；整个类型 `nonisolated`（工程默认 MainActor 隔离，这里的东西谁都能调）。
nonisolated enum CCSidebarRules {

    // MARK: - tab

    /// tab 是什么。去重键见 `Tab.key`（设计 §2 那张表）。
    enum Kind: Hashable, Sendable {
        /// 一轮的步骤（日志 id）。子助手在 tab 里面那排小 tab 切（`Tab.sub`），不各开一个 sidebar tab（Q4）。
        case steps(log: String)
        /// 后台任务（每个会话只有一个）。
        case tasks
        /// 附件（att id ＋ 卡片上的原文件名 ＋ mime）。
        case file(id: String, name: String, mime: String)
        /// 浏览器：每次新开都是新的，不按键去重；从聊天点同一个网址时按 `Tab.url` 聚焦（`open(…, dedupURL:)`）。
        case web
        /// 「＋」启动页（最多一个）。
        case launcher
    }

    struct Tab: Equatable, Sendable, Identifiable {
        /// 流水号，一个会话内唯一、不复用。视图身份、网页视图池都按它认。
        let id: Int
        var kind: Kind
        /// tab 上的字（步骤 / 后台任务的标题由界面按实时数据算，这里存的是兜底）。
        var title: String
        /// 最后一次被选中的时刻（秒，调用方给，测试里随便填）。
        var lastActive: Double
        /// 浏览器：当前网址（网页里跳转后由界面回写）。
        var url: String = ""
        /// 步骤：里面那排子助手 tab 选中谁（空 ＝ 主助手）。
        var sub: String = ""

        /// 去重键。同一个键再开一次 ＝ 聚焦已有的那个。
        var key: String {
            switch kind {
            case let .steps(log): "steps:" + log
            case .tasks: "tasks"
            case let .file(id, _, _): "file:" + id
            case .web: "web:\(id)"
            case .launcher: "launcher"
            }
        }

        var isWeb: Bool { if case .web = kind { return true } else { return false } }
        var isLauncher: Bool { kind == .launcher }
    }

    /// 一个会话的 sidebar。第一期只在内存里（Q11），App 运行期间切会话、切 tab 都不丢。
    struct State: Equatable, Sendable {
        var open = false
        var fullScreen = false
        var tabs: [Tab] = []
        var selected: Int?
        /// 刚关掉的（⌘⇧T 用），最新的在最后，最多 `maxClosed` 个。
        var closed: [Tab] = []
        var nextID = 1

        var selectedTab: Tab? { tabs.first { $0.id == selected } }
        func index(of id: Int) -> Int? { tabs.firstIndex { $0.id == id } }
        func tab(key: String) -> Tab? { tabs.first { $0.key == key } }
    }

    /// 一个会话最多几个 tab（设计 §4.3 ①，初始值，实测后再调）。超了关最久没看的那个（当前 tab 不关），进 `closed`。
    static let maxTabs = 20
    /// ⌘⇧T 最多记几个。
    static let maxClosed = 10

    /// 从 `closed` 里掉出去的 tab（界面拿它释放网页视图池里留着的状态）。
    struct Dropped: Equatable, Sendable { var ids: [Int] = [] }
}

// MARK: - 状态机

nonisolated extension CCSidebarRules.State {
    typealias R = CCSidebarRules

    /// 开一个 tab（或聚焦已有的），sidebar 跟着打开。返回 tab id。
    ///
    /// 12-14 22:55 起**没有预览 tab 了**（Chris：「每个文件点了以后，应该增加一个 tab 出来」）：
    /// - 同一个去重键已经开着 ⇒ 选中它（步骤 tab 顺带换到 `sub` 那个子助手），不新开；
    /// - 浏览器 `dedupURL` ⇒ 已有 tab 正开着这个网址就聚焦它（从聊天点同一个链接，设计 §2）；
    /// - 否则**新开一个，加在 tab 栏最后**并选中（理由见设计 §1「打开规则」：tab 顺序 ＝ 打开顺序，新的永远在最右）；
    /// - `replaceCurrent`（Mac 上 ⌥ 点附件）⇒ 不新开，**原位换掉当前 tab**（新 id；被换掉的进 `closed`，⌘⇧T 能找回）。
    ///   要开的已经开着时照旧只聚焦，不会把当前 tab 换成一个重复的；
    /// - 超过 `maxTabs` ⇒ 关掉最久没看的那个（不关刚开的、不关当前的），进 `closed`。
    @discardableResult
    mutating func open(_ kind: R.Kind, title: String, sub: String = "", url: String = "",
                       dedupURL: Bool = false, replaceCurrent: Bool = false, now: Double) -> Int {
        open = true
        if kind == .web {
            if dedupURL, !url.isEmpty, let t = tabs.first(where: { $0.isWeb && $0.url == url }) {
                focus(t.id, now: now)
                return t.id
            }
        } else if let i = tabs.firstIndex(where: { $0.kind.dedupKey == kind.dedupKey }) {
            if !sub.isEmpty { tabs[i].sub = sub }
            if tabs[i].title.isEmpty { tabs[i].title = title }
            focus(tabs[i].id, now: now)
            return tabs[i].id
        }
        let t = R.Tab(id: nextID, kind: kind, title: title, lastActive: now, url: url, sub: sub)
        nextID += 1
        if replaceCurrent, let i = selected.flatMap({ index(of: $0) }) {
            park(tabs[i])
            tabs[i] = t
        } else {
            tabs.append(t)
        }
        selected = t.id
        enforceLimit(keep: t.id)
        return t.id
    }

    /// 选中一个 tab（不改 open）。
    mutating func focus(_ id: Int, now: Double) {
        guard let i = index(of: id) else { return }
        tabs[i].lastActive = now
        selected = id
        open = true
    }

    /// 选中（点 tab 栏）。
    mutating func select(_ id: Int, now: Double) { focus(id, now: now) }

    /// 关一个 tab。关的是选中的 ⇒ 选右边那个，没有右边选左边；关掉最后一个 ⇒ sidebar 关、退出全屏。
    /// 启动页不进 `closed`（没什么可重开的）。返回掉出 `closed` 的那些 id。
    @discardableResult
    mutating func close(_ id: Int, now: Double) -> R.Dropped {
        guard let i = index(of: id) else { return R.Dropped() }
        let t = tabs.remove(at: i)
        let dropped = park(t)
        if tabs.isEmpty {
            selected = nil
            open = false
            fullScreen = false
            return dropped
        }
        if selected == id {
            let next = i < tabs.count ? tabs[i] : tabs[i - 1]
            focus(next.id, now: now)
        }
        return dropped
    }

    @discardableResult
    mutating func closeSelected(now: Double) -> R.Dropped {
        guard let s = selected else { return R.Dropped() }
        return close(s, now: now)
    }

    /// ⌘⇧T：重开刚关掉的那个（原来的 id，网页视图池里留着的状态还认得它）。键已经又开着了就只聚焦。
    mutating func reopenClosed(now: Double) {
        guard let t = closed.popLast() else { return }
        if t.kind != .web, let have = tabs.first(where: { $0.key == t.key }) {
            focus(have.id, now: now)
            return
        }
        var back = t
        back.lastActive = now
        tabs.append(back)
        selected = back.id
        open = true
        enforceLimit(keep: back.id)
    }

    /// ⌃Tab / ⌃⇧Tab：环形切换。
    mutating func cycle(_ delta: Int, now: Double) {
        guard !tabs.isEmpty else { return }
        let i = selected.flatMap { index(of: $0) } ?? 0
        let n = tabs.count
        focus(tabs[((i + delta) % n + n) % n].id, now: now)
    }

    /// 开关 sidebar（头部按钮、⌘⇧B、⌘\）。打开时一个 tab 都没有 ⇒ 先放一个启动页，不开一块空白。
    /// 关的时候顺带退出全屏（下次打开回到并排）。
    mutating func toggle(now: Double) {
        if open {
            open = false
            fullScreen = false
        } else {
            if tabs.isEmpty { openLauncher(now: now) }
            open = true
        }
    }

    /// 「＋」/ ⌘⌥T：启动页。已经有一个就聚焦它。
    @discardableResult
    mutating func openLauncher(now: Double) -> Int {
        open(.launcher, title: "新 tab", now: now)
    }

    /// 启动页里选了一项：**原位**换成那个 tab（Antigravity 也是这样）。要开的东西已经有 tab 了 ⇒ 关掉启动页、聚焦那个。
    /// 启动页不在了就当普通的 `open`。
    @discardableResult
    mutating func replaceLauncher(with kind: R.Kind, title: String, url: String = "", sub: String = "",
                                  now: Double) -> Int {
        guard let li = tabs.firstIndex(where: \.isLauncher) else {
            return open(kind, title: title, sub: sub, url: url, now: now)
        }
        if kind != .web, let have = tabs.first(where: { $0.kind.dedupKey == kind.dedupKey }) {
            tabs.remove(at: li)
            if !sub.isEmpty, let i = index(of: have.id) { tabs[i].sub = sub }
            focus(have.id, now: now)
            return have.id
        }
        let t = R.Tab(id: nextID, kind: kind, title: title, lastActive: now, url: url, sub: sub)
        nextID += 1
        tabs[li] = t
        selected = t.id
        open = true
        return t.id
    }

    /// 全屏（⤢ / ⌘⌥M）。sidebar 关着时按 ⇒ 打开并直接全屏。
    mutating func toggleFullScreen(now: Double) {
        if !open {
            if tabs.isEmpty { openLauncher(now: now) }
            open = true
            fullScreen = true
        } else {
            fullScreen.toggle()
        }
    }

    /// 浏览器 tab 的网页跳转了 / 标题变了。
    mutating func setWeb(_ id: Int, url: String? = nil, title: String? = nil) {
        guard let i = index(of: id) else { return }
        if let url { tabs[i].url = url }
        if let title, !title.isEmpty { tabs[i].title = title }
    }

    /// 步骤 tab 里换了子助手：记下来（切走再回来还在）。
    mutating func setSub(_ id: Int, _ sub: String) {
        guard let i = index(of: id), tabs[i].sub != sub else { return }
        tabs[i].sub = sub
    }

    /// 超上限：关最久没看的（`keep` 和选中的不关），进 `closed`。
    private mutating func enforceLimit(keep: Int) {
        while tabs.count > R.maxTabs {
            guard let victim = tabs.filter({ $0.id != keep && $0.id != selected })
                .min(by: { ($0.lastActive, $0.id) < ($1.lastActive, $1.id) }) else { return }
            tabs.removeAll { $0.id == victim.id }
            park(victim)
        }
    }

    /// 关掉的 tab 记进 `closed`（⌘⇧T 用；启动页不记），超过 `maxClosed` 掉最老的。返回掉出去的 id。
    @discardableResult
    private mutating func park(_ t: R.Tab) -> R.Dropped {
        var dropped = R.Dropped()
        guard !t.isLauncher else { return dropped }
        closed.append(t)
        if closed.count > R.maxClosed {
            dropped.ids = closed.prefix(closed.count - R.maxClosed).map(\.id)
            closed.removeFirst(closed.count - R.maxClosed)
        }
        return dropped
    }
}

nonisolated extension CCSidebarRules.Kind {
    /// 跟 `Tab.key` 同一套，但不需要 id（浏览器每个都不一样，返回 nil ＝ 不去重）。
    var dedupKey: String? {
        switch self {
        case let .steps(log): "steps:" + log
        case .tasks: "tasks"
        case let .file(id, _, _): "file:" + id
        case .web: nil
        case .launcher: "launcher"
        }
    }
}

// MARK: - 点了以后走哪条路（Mac / iPad / iPhone）

nonisolated extension CCSidebarRules {
    /// 这块屏按什么排。iPad 分屏窄到 compact 时按 `.phone`（外层已经换成手机布局，设计 §3.2）。
    enum Device: Sendable { case mac, pad, phone }

    /// 附件按怎么显示分四类。
    enum FileClass: Equatable, Sendable {
        /// md / json / 代码日志 / html：App 自己的查看器（`CCFileViewer`，禁 JS 禁外连）
        case viewer
        /// PDFKit
        case pdf
        case image
        /// Office、表格、音视频、认不出的：Mac 嵌 `QLPreviewView`，iOS 照旧模态 Quick Look
        case other
    }

    enum Dest: Equatable, Sendable {
        /// Mac / iPad：在 sidebar 开（或聚焦）一个 tab
        case sidebarTab
        /// iPhone：推入单独的全屏页（一次只有一个）
        case phonePage
        /// iOS：照旧模态 Quick Look
        case quickLookModal
        /// iPhone 看图：照旧全屏
        case imageFullScreen
        /// 交给系统（默认浏览器 / 电话 / 邮件 / 别的 App）
        case system
        /// 不处理（拦下）
        case ignore
    }

    /// 附件分类。`isImage` 是卡片的 kind 说是图（`CCAttachMeta.isImage` 且 mime 是图）；
    /// `viewerKind` 是 `CCFileViewerRules.kind` 判出来不走 Quick Look（md / json / 代码 / html / csv）。
    static func fileClass(name: String, mime: String, isImage: Bool, viewerKind: Bool) -> FileClass {
        if isImage { return .image }
        if viewerKind { return .viewer }
        let ext = (name as NSString).pathExtension.lowercased()
        let m = mime.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if ext == "pdf" || m == "application/pdf" { return .pdf }
        return .other
    }

    /// 点附件（设计 §2.3、§3.3、§5）。三端都不再弹 sheet。
    static func routeFile(_ c: FileClass, device: Device) -> Dest {
        switch device {
        case .mac:
            return .sidebarTab // Office 等用 QLPreviewView 嵌进 tab
        case .pad:
            return c == .other ? .quickLookModal : .sidebarTab
        case .phone:
            switch c {
            case .viewer, .pdf: return .phonePage
            case .image: return .imageFullScreen
            case .other: return .quickLookModal
            }
        }
    }

    /// 点聊天里的链接：
    /// - Mac：http / https 直接交给系统默认浏览器（Chris 2026-12-18 15:28：「点了直接跳到默认浏览器，在 App 自己的
    ///   浏览器里看不方便」——内部站点要用他 Chrome 里的登录态）；按着 ⌘ 点 ⇒ 反过来在 App 的 sidebar 浏览器 tab 里开。
    /// - iPad：sidebar 浏览器 tab；iPhone：推入浏览器页（只改了 Mac，15:29「说的是 MacBook 的 App，不是 iOS 的」）。
    /// 不是 http(s) 的（tel: mailto: App 跳转）照旧交给系统；`file:` `data:` `javascript:` 一律拦下（§6）。
    static func routeLink(_ url: URL?, device: Device, commandKey: Bool) -> Dest {
        guard let url, let scheme = url.scheme?.lowercased() else { return .ignore }
        if blockedSchemes.contains(scheme) { return .ignore }
        guard scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return .system }
        if device == .mac { return commandKey ? .sidebarTab : .system }
        return device == .phone ? .phonePage : .sidebarTab
    }

    /// 点回复下面的步骤图标 / 处理中卡片：Mac / iPad 开或聚焦步骤 tab（只聚焦、不收起，Q3），iPhone 推入步骤页。
    static func routeSteps(device: Device) -> Dest { device == .phone ? .phonePage : .sidebarTab }

    static let blockedSchemes: Set<String> = ["file", "data", "javascript", "vbscript", "blob"]
}

// MARK: - 浏览器：地址栏、能去哪

nonisolated extension CCSidebarRules {
    /// 地址栏输入 → 要打开的网址。像网址的补 https://；不像的用 Google 搜索；空的 nil。
    /// 敲进来的 `javascript:` `file:` `data:` 之类当搜索词（只允许 http / https / about:blank，§6）。
    static func addressURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.lowercased() == "about:blank" { return URL(string: "about:blank") }
        let lower = s.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            if let u = URL(string: s), u.host?.isEmpty == false, !s.contains(" ") { return u }
            return search(s)
        }
        if !s.contains(" "), looksLikeHost(s), let u = URL(string: "https://" + s), u.host?.isEmpty == false {
            return u
        }
        return search(s)
    }

    static func search(_ q: String) -> URL? {
        var c = URLComponents(string: "https://www.google.com/search")
        c?.queryItems = [URLQueryItem(name: "q", value: q)]
        return c?.url
    }

    /// 「example.com」「a.b.co/path?x」「localhost:8080」「192.168.1.2」这种看着像主机名的。
    static func looksLikeHost(_ s: String) -> Bool {
        let hostPart = s.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? s
        guard !hostPart.isEmpty, !hostPart.contains("@") else { return false }
        var host = hostPart
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return false }
            host = String(host[..<colon])
        }
        let h = host.lowercased()
        if h == "localhost" { return true }
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return false }
        if labels.count == 4, labels.allSatisfy({ $0.allSatisfy(\.isNumber) && (Int($0) ?? 999) <= 255 }) { return true }
        let ok = labels.allSatisfy { l in l.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }
        guard ok, let tld = labels.last, tld.count >= 2, tld.allSatisfy(\.isLetter) else { return false }
        return true
    }

    enum WebNav: Equatable, Sendable { case allow, openExternally, cancel }

    /// 浏览器 tab 里的一次跳转：http / https / about:blank 放行；tel: mailto: 等**用户点的**交给系统；
    /// file / data / javascript 一律拦；页面自己跳到别的协议也拦（防网页拉起别的 App）。
    ///
    /// `localRoot`（12-14 22:20）：这个 tab 是从文件查看器「在浏览器中打开」一个本地 HTML 开的，值是那个文件所在目录。
    /// 只有这种 tab 放行 `file:`，而且只放行这个目录里面的（`..` 先归一再比）。其余 tab 照旧一律拦 `file:`。
    static func webNavigation(_ url: URL?, userClicked: Bool, localRoot: String? = nil) -> WebNav {
        guard let url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if scheme == "http" || scheme == "https" { return .allow }
        if scheme == "file", let localRoot { return isInside(url, root: localRoot) ? .allow : .cancel }
        if scheme == "about" { return url.absoluteString.lowercased() == "about:blank" ? .allow : .cancel }
        if blockedSchemes.contains(scheme) { return .cancel }
        return userClicked ? .openExternally : .cancel
    }

    /// `url` 在 `root` 目录里面（不含 root 本身）。路径先归一（`..` / `.` / 符号链接），防 `root/../别处`。
    static func isInside(_ url: URL, root: String) -> Bool {
        guard url.isFileURL else { return false }
        // resolvingSymlinksInPath 同时去掉 Apple 平台的 `/private` 前缀（`/var` ↔ `/private/var`），两边口径一致。
        let p = url.resolvingSymlinksInPath().standardizedFileURL.path
        var r = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.path
        guard !r.isEmpty else { return false }
        if !r.hasSuffix("/") { r += "/" }
        return p.hasPrefix(r) && p.count > r.count
    }

    /// 地址栏：本地文件不显示主机名（没有），显示文件名。不是本地文件 nil。
    static func localFileLabel(_ url: URL?) -> String? {
        guard let url, url.isFileURL else { return nil }
        let n = url.lastPathComponent
        return n.isEmpty ? "本地文件" : n
    }

    /// 地址栏显示：主机名（小写，去掉 `www.`）＋ 是不是 https。主机名永远是真实的那个（§6 ①）。
    static func addressDisplay(_ url: URL?) -> (host: String, secure: Bool, rest: String) {
        guard let url, let host = url.host?.lowercased(), !host.isEmpty else {
            return (url?.absoluteString ?? "", false, "")
        }
        var rest = url.path
        if let q = url.query { rest += "?" + q }
        if rest == "/" { rest = "" }
        return (host, url.scheme?.lowercased() == "https", rest)
    }

    /// 浏览器 tab 的标题：网页标题，没有就用域名，再没有写「新 tab」。
    static func webTitle(_ title: String, url: String) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        if let h = URL(string: url)?.host, !h.isEmpty { return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        return "新 tab"
    }

    /// markdown 链接的显示文字**看起来是一个域名、实际却指向另一个域名**（`[google.com](https://evil.example)`）⇒
    /// 返回实际要去的主机名（打开前弹一次确认，§6 ③）；不像域名 / 是同一个域名（含它的子域名、www）⇒ nil。
    static func deceptiveLink(text: String, url: URL) -> String? {
        guard let real = url.host?.lowercased(), !real.isEmpty else { return nil }
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["https://", "http://"] where t.hasPrefix(p) { t.removeFirst(p.count) }
        guard !t.contains(" "), looksLikeHost(t) else { return nil }
        var shown = t.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? t
        if let c = shown.lastIndex(of: ":") { shown = String(shown[..<c]) }
        func bare(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        let a = bare(shown), b = bare(real)
        if a == b || b.hasSuffix("." + a) { return nil }
        return real
    }

    /// 冒充域名的链接在渲染时改写成这个（`ccwarn://open?u=<原网址>&h=<实际主机>`），点了先弹确认，确认后才按原网址走。
    static let warnScheme = "ccwarn"

    static func warnURL(_ url: URL, realHost: String) -> URL? {
        var c = URLComponents()
        c.scheme = warnScheme
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "u", value: url.absoluteString), URLQueryItem(name: "h", value: realHost)]
        return c.url
    }

    /// 认出改写过的链接，取回原网址和实际主机。不是 / 坏的 ⇒ nil。
    static func parseWarnURL(_ url: URL) -> (url: URL, host: String)? {
        guard url.scheme?.lowercased() == warnScheme,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let u = c.queryItems?.first(where: { $0.name == "u" })?.value.flatMap(URL.init(string:)),
              let h = c.queryItems?.first(where: { $0.name == "h" })?.value, !h.isEmpty else { return nil }
        return (u, h)
    }
}

// MARK: - 快捷键

nonisolated extension CCSidebarRules {
    /// 一个快捷键。`key` 用小写字母 / 符号，特殊键写 "esc" "tab"。
    struct Shortcut: Hashable, Sendable, CustomStringConvertible {
        var key: String
        var command = false
        var shift = false
        var option = false
        var control = false

        var description: String {
            (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
        }
    }

    enum KeyAction: Equatable, Sendable {
        case toggle, newTab, closeTab, reopenTab, nextTab, previousTab, fullScreen, escape
    }

    /// 解出来真正要做的事（看当前状态）。
    enum KeyEffect: Equatable, Sendable {
        case toggleSidebar, newTab, closeTab, reopenTab, nextTab, previousTab
        case toggleFullScreen, exitFullScreen, closeSidebar
        /// 焦点在浏览器地址栏：Esc 先退出地址栏编辑
        case endAddressEditing
        /// ⌘W 时 sidebar 关着：照旧关窗口
        case closeWindow
    }

    struct KeyContext: Equatable, Sendable {
        var open = false
        var fullScreen = false
        /// 窗口窄、sidebar 盖在聊天上
        var overlay = false
        var addressEditing = false
    }

    /// 设计 §1 快捷键表 ＋ Q2：⌘⇧B 开关（⌘\ 是别名）、⌘⌥T 新 tab（⌘T 留给字幕）、⌘W 关 tab（仅 sidebar 开着）、
    /// ⌘⇧T 重开、⌃Tab / ⌃⇧Tab 切换、⌘⌥M 全屏（⌘⇧M 是静音）、Esc。
    static let bindings: [(Shortcut, KeyAction)] = [
        (Shortcut(key: "b", command: true, shift: true), .toggle),
        (Shortcut(key: "\\", command: true), .toggle),
        (Shortcut(key: "t", command: true, option: true), .newTab),
        (Shortcut(key: "w", command: true), .closeTab),
        (Shortcut(key: "t", command: true, shift: true), .reopenTab),
        (Shortcut(key: "tab", control: true), .nextTab),
        (Shortcut(key: "tab", shift: true, control: true), .previousTab),
        (Shortcut(key: "m", command: true, option: true), .fullScreen),
        (Shortcut(key: "esc"), .escape),
    ]

    /// App 里已经被占用的（`CCMacCommands` / 系统）。sidebar 的键一个都不能撞（⌘W 是有意接管，单独处理）。
    static let takenElsewhere: [Shortcut] = [
        Shortcut(key: "t", command: true),                 // 字幕
        Shortcut(key: "d", command: true, option: true),   // 诊断
        Shortcut(key: "h", command: true, shift: true),    // 挂断全部
        Shortcut(key: "k", command: true),                 // 去哪个房间
        Shortcut(key: "m", command: true, shift: true),    // 静音
        Shortcut(key: "m", command: true),                 // 系统：最小化
        Shortcut(key: "f", command: true, control: true),  // 系统：窗口全屏
        Shortcut(key: "q", command: true),
        Shortcut(key: ",", command: true),
        Shortcut(key: "↑", option: true),
        Shortcut(key: "↓", option: true),
    ] + (1...9).map { Shortcut(key: "\($0)", command: true) }

    static func action(for s: Shortcut) -> KeyAction? { bindings.first { $0.0 == s }?.1 }

    /// 按下这个键此刻该做什么。nil ＝ 不归 sidebar 管（交给别人 / 系统）。
    static func effect(_ a: KeyAction, _ c: KeyContext) -> KeyEffect? {
        switch a {
        case .toggle: return .toggleSidebar
        case .newTab: return .newTab
        case .fullScreen: return .toggleFullScreen
        case .closeTab: return c.open ? .closeTab : .closeWindow
        case .reopenTab: return .reopenTab
        case .nextTab: return c.open ? .nextTab : nil
        case .previousTab: return c.open ? .previousTab : nil
        case .escape:
            guard c.open else { return nil }
            if c.addressEditing { return .endAddressEditing }
            if c.fullScreen { return .exitFullScreen }
            return .closeSidebar // 浮层：回聊天；并排：收起（跟原来步骤页的 ✕ / Esc 一样）
        }
    }

    static func effect(for s: Shortcut, _ c: KeyContext) -> KeyEffect? { action(for: s).flatMap { effect($0, c) } }
}

// MARK: - 后台任务 tab

nonisolated extension CCSidebarRules {
    /// 一条子助手 / 后台命令（从 `CCBotStatus.Job` 抄过来的那几格，免得测试拖进整个状态类）。
    struct TaskItem: Equatable, Sendable {
        var tu: String
        var sub: Bool
        var st: String
    }

    struct TaskGroups: Equatable, Sendable {
        var subsRunning: [String] = []
        var bgRunning: [String] = []
        /// 在等人点名的 swarm 成员（2026-12-30）：不折起来，也不算「在跑」
        var waiting: [String] = []
        /// 跑完的（含出错 / 中断 / 不明），最新的在前，折起来（照 Antigravity「See all」）
        var done: [String] = []
        var runningCount: Int { subsRunning.count + bgRunning.count }
    }

    /// 分组。「在跑」**只认此刻快照里 `st == running`**（跟步骤图标角标同一条：断线 / bot 重启后快照里没了就不算在跑）；
    /// 子助手和后台命令分两组（协议 `subs` 和 `bg` 是两组数）。`history` 是本机记着的全部（旧 → 新）。
    static func taskGroups(snapshot: [TaskItem]?, history: [TaskItem]) -> TaskGroups {
        var g = TaskGroups()
        var running = Set<String>()
        for t in snapshot ?? [] where t.st == "running" && !t.tu.isEmpty && !running.contains(t.tu) {
            running.insert(t.tu)
            if t.sub { g.subsRunning.append(t.tu) } else { g.bgRunning.append(t.tu) }
        }
        var seen = running
        for t in snapshot ?? [] where t.st == "waiting" && !t.tu.isEmpty && !seen.contains(t.tu) {
            seen.insert(t.tu)
            g.waiting.append(t.tu)
        }
        for t in history.reversed() where !t.tu.isEmpty && !seen.contains(t.tu) {
            seen.insert(t.tu)
            g.done.append(t.tu)
        }
        return g
    }

    /// 后台任务 tab 的标题：「后台任务 2」（数字是在跑的个数，0 不写）。
    static func tasksTitle(running: Int) -> String { running > 0 ? "后台任务 \(running)" : "后台任务" }

    // 步骤 tab 的标题 12-14 晚起是「这一轮在干什么」（`CCTurnTitle.short`，原来的 `stepsTitle`「第 N 轮 · 9 步」删了）。

    /// 派这个子助手的是哪一轮：本机记着的轮次里最后一个派过它的（`records` 旧 → 新）。没有 ⇒ nil（「这一轮的步骤不在本机」）。
    static func spawnLog(tu: String, records: [(log: String, subs: [String])]) -> String? {
        records.last { $0.subs.contains(tu) }?.log
    }

    /// 点这个子助手该打开哪一轮：本机认得就用本机的，不认得（重装 / 重开过 App）用服务端给的 `tasks[].log`（2026-12-30）。
    /// 两边都没有（老服务端没这个键、服务端也不知道时是空串）⇒ nil，照旧「这一轮的步骤不在本机」。
    static func openLog(local: String?, server: String?) -> String? {
        [local, server].compactMap { $0 }.first { !$0.isEmpty }
    }
}

// MARK: - 网页视图池（全 App 最多 3 个活着的浏览器 WKWebView）

nonisolated enum CCWebPoolRules {
    /// 初始值（设计 §4.3 ②），T4 实测内存后再调。
    static let maxAlive = 3

    struct Entry: Equatable, Sendable {
        var id: Int
        var lastActive: Double
        var alive: Bool
        /// 此刻正显示在屏上（选中的浏览器 tab）
        var visible: Bool
    }

    /// 超过上限时该休眠哪些（最久没看的先睡；正显示的永远不睡，哪怕显示的就超过上限）。返回顺序 ＝ 先睡谁。
    static func toSleep(_ entries: [Entry], maxAlive: Int = maxAlive) -> [Int] {
        let alive = entries.filter(\.alive)
        let visible = alive.filter(\.visible).count
        let others = alive.filter { !$0.visible }
            .sorted { ($0.lastActive, $0.id) > ($1.lastActive, $1.id) } // 新 → 旧
        let room = max(0, maxAlive - visible)
        return others.dropFirst(room).reversed().map(\.id)
    }

    /// 内存警告 / App 进后台：除了正显示的，全部休眠（§4.3 ④）。
    static func toSleepOnPressure(_ entries: [Entry]) -> [Int] {
        entries.filter { $0.alive && !$0.visible }.sorted { ($0.lastActive, $0.id) < ($1.lastActive, $1.id) }.map(\.id)
    }

    enum Wake: Equatable, Sendable {
        /// 活着、没出事：直接用
        case none
        /// 睡着了、有保存的状态：重建后恢复前进后退和网址
        case restore
        /// 网页进程被系统杀了：重新加载（§4.3 ⑤）
        case reload
        /// 从没加载过（新 tab）：按网址加载
        case load
    }

    static func wake(alive: Bool, crashed: Bool, hasSavedState: Bool) -> Wake {
        if crashed { return .reload }
        if alive { return .none }
        return hasSavedState ? .restore : .load
    }
}
