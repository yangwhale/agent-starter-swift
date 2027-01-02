import SwiftUI
import UniformTypeIdentifiers
import WebKit
#if canImport(JavaScriptCore)
    import JavaScriptCore
#endif
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

// 文件卡片点开后的「自己的」查看页（2026-12-14）：Markdown 排版、JSON 格式化、代码 / 日志等宽可横滚、
// HTML 渲染（禁脚本禁外连）。其余类型仍走系统 Quick Look。选哪个、怎么拼页全在 `CCFileViewerRules`。
// 2026-12-14 晚：代码按语言配色（highlight.js，行号可开关）、Markdown 代码块配色、日志按级别上色、
// JSON 可折叠树、CSV / TSV 表格 —— 纯逻辑在 `CCFileViewerSyntax.swift`。
//
// 系统 API 的版本要求（部署目标 iOS / macOS 26，全部满足）：
//   WKWebpagePreferences.allowsContentJavaScript   iOS 14 / macOS 11
//   WKNavigationDelegate 的 async decidePolicyFor  iOS 15 / macOS 12
//   JSContext                                      iOS 7 / macOS 10.9
//   UIDocumentPickerViewController(forExporting:asCopy:) iOS 14
//   presentationSizing(.page)                      iOS 18 / macOS 15

struct CCFileViewerItem: Identifiable, Equatable {
    let url: URL
    let name: String
    let kind: CCFileViewerRules.Kind
    var mime: String = ""
    var id: String { url.path }
}

extension CCFileViewerRules {
    /// 界面层入口：补上 UTType（标识符连同全部父类型），再交给纯逻辑的 `kind(name:mime:utis:)`。
    static func kind(name: String, mime: String) -> Kind {
        var ids: [String] = []
        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, let t = UTType(filenameExtension: ext) {
            ids.append(t.identifier)
            ids.append(contentsOf: t.supertypes.map(\.identifier))
        }
        if !mime.isEmpty, let t = UTType(mimeType: mime) {
            ids.append(t.identifier)
            ids.append(contentsOf: t.supertypes.map(\.identifier))
        }
        return kind(name: name, mime: mime, utis: ids)
    }
}

// MARK: - 读文件 ＋ 排版 / 配色（后台线程）

nonisolated enum CCFileViewerLoader {
    struct Loaded: Sendable {
        /// 解码后的原文（超过 2 MB 的只留前 2 MB；`\r\n` 已换成 `\n`）。
        var text: String
        /// Markdown：marked 产出的 HTML 片段；JSON：可折叠树的 HTML 片段。没有 / 失败为 nil。
        var rendered: String?
        /// JSON 太大不建树时：格式化后的文本（不配色）。
        var pretty: String?
        /// 等宽页的行（代码 / 日志 / txt 是正文；md、html、json、表格是「源文件 / 原文」那页）。
        var lines: [CCFileViewerRules.CodeLine] = []
        /// CSV / TSV 解析出的行（第一行是表头）。
        var table: [[String]]?
        var tableClipped = false
        var truncated: Bool
        var totalBytes: Int
        /// 打不开 / 排版失败 / 太大没配色的说明（显示在页顶）。
        var problem: String?
    }

    static func load(_ url: URL, name: String, kind: CCFileViewerRules.Kind) -> Loaded {
        typealias R = CCFileViewerRules
        let total = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let data: Data
        do {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            // 多读几个字节：恰好在 2 MB 处切开的那个字由 clip 往前退。
            data = try h.read(upToCount: R.maxBytes + 4) ?? Data()
        } catch {
            return Loaded(text: "", rendered: nil, truncated: false, totalBytes: total,
                          problem: "读不出这个文件：\(error.localizedDescription)")
        }
        let (clipped, cut) = R.clip(data)
        var text = R.decodeText(clipped)
        if text.contains("\r\n") { text = text.replacingOccurrences(of: "\r\n", with: "\n") }
        let bytes = clipped.count
        var out = Loaded(text: text, rendered: nil, truncated: cut, totalBytes: max(total, data.count), problem: nil)
        var notes: [String] = []
        let js = CCJSRunner()

        // 等宽那一页（正文或「源文件」）
        switch R.plan(R.syntax(name: name, kind: kind), bytes: bytes) {
        case let .highlight(lang):
            if let h = js.highlight(text, language: lang) { out.lines = R.splitHighlightedLines(h).map { .init(html: $0) } }
        case .auto:
            if let (h, _) = js.highlightAuto(text, subset: R.autoSubset, minRelevance: R.autoMinRelevance) {
                out.lines = R.splitHighlightedLines(h).map { .init(html: $0) }
            }
        case .log:
            out.lines = R.logLines(text)
        case let .plain(note):
            if let note, kind != .json { notes.append(note) }
        }
        if out.lines.isEmpty { out.lines = R.plainLines(text) }

        switch kind {
        case .markdown:
            out.rendered = js.markdownHTML(text)
            if out.rendered == nil { notes.append("排版失败，下面显示的是源文件。") }
        case .json where !cut:
            if bytes <= R.highlightMaxBytes, let tree = R.jsonTreeHTML(text) {
                out.rendered = tree
            } else if let p = R.prettyJSON(text) {
                out.pretty = p
                if bytes > R.highlightMaxBytes { notes.append("文件超过 512 KB，为了不卡没有配色、不能折叠。") }
            } else {
                notes.append("不是合法的 JSON，下面按原文显示。")
            }
        case let .table(tsv):
            let sep = R.sniffSeparator(text, tsv: tsv)
            let (rows, more) = R.parseDelimited(text, separator: sep)
            out.table = rows.isEmpty ? nil : rows
            out.tableClipped = more || cut
            if out.tableClipped {
                notes.append("表格只显示前 \(max(0, rows.count - 1)) 行。完整内容请「存储」或「分享」后用其他应用打开。")
            }
        default:
            break
        }
        out.problem = notes.isEmpty ? nil : notes.joined(separator: " ")
        return out
    }
}

/// 打包进 App 的 marked / highlight.js 在 JavaScriptCore 里跑：每次打开文件新开一个上下文（互不影响），
/// 用到哪个才 evaluate 哪个。不碰网络、不碰网页视图 —— 网页视图里脚本是关着的，这里产出的只是带 class 的 HTML。
nonisolated final class CCJSRunner {
    #if canImport(JavaScriptCore)
        private var ctx: JSContext?
        private var hasMarked = false
        private var hasHL = false
        private var failure: String?

        private func context() -> JSContext? {
            if ctx == nil {
                ctx = JSContext()
                ctx?.exceptionHandler = { [weak self] _, e in self?.failure = e?.toString() ?? "unknown" }
            }
            return ctx
        }

        private func ensureHL() -> JSContext? {
            guard let c = context() else { return nil }
            if !hasHL {
                c.evaluateScript(CCHighlightJS.source)
                c.evaluateScript(Self.glue)
                hasHL = failure == nil
            }
            return hasHL ? c : nil
        }

        private func call(_ fn: String, _ args: [Any]) -> JSValue? {
            guard let c = ensureHL(), let f = c.objectForKeyedSubscript(fn) else { return nil }
            failure = nil
            let v = f.call(withArguments: args)
            if let failure {
                print("[CCFileViewer] \(fn) 失败：\(failure)")
                return nil
            }
            return v
        }
    #endif

    /// 指定语言配色 → 带 `hljs-*` class 的 HTML（已转义）。
    func highlight(_ text: String, language: String) -> String? {
        #if canImport(JavaScriptCore)
            guard let v = call("__ccHighlight", [text, language]), v.isString else { return nil }
            return v.toString()
        #else
            return nil
        #endif
    }

    /// 自动检测：只在 `subset` 里挑，把握低于 `minRelevance` 当认不出（返回 nil，按纯文本显示）。
    func highlightAuto(_ text: String, subset: [String], minRelevance: Int) -> (String, String)? {
        #if canImport(JavaScriptCore)
            guard let v = call("__ccAuto", [text, subset]), v.isObject,
                  let html = v.objectForKeyedSubscript("value")?.toString(),
                  let lang = v.objectForKeyedSubscript("language")?.toString(),
                  let rel = v.objectForKeyedSubscript("relevance")?.toInt32(),
                  Int(rel) >= minRelevance, !lang.isEmpty, lang != "undefined" else { return nil }
            return (html, lang)
        #else
            return nil
        #endif
    }

    /// Markdown → HTML 片段，``` 代码块按标记的语言配色（没标 / 认不出的只转义不配色）。
    func markdownHTML(_ md: String) -> String? {
        #if canImport(JavaScriptCore)
            guard let c = ensureHL() else { return nil }
            if !hasMarked {
                c.evaluateScript(CCMarkedJS.source)
                hasMarked = failure == nil
                if !hasMarked { print("[CCFileViewer] marked 加载失败：\(failure ?? "")"); return nil }
            }
            guard let v = call("__ccMarkdown", [md]), v.isString else { return nil }
            return v.toString()
        #else
            return nil
        #endif
    }

    /// 胶水：跟 node 里验证过的同一份（见提交说明）。`ignoreIllegals` 让语法不完整的片段也照样出结果。
    static let glue = #"""
    var __ccHL = (function () {
      function esc(s) {
        return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
                .replace(/"/g, "&quot;").replace(/'/g, "&#39;");
      }
      function block(text, lang) {
        var l = (lang || "").trim().split(/\s+/)[0].toLowerCase();
        if (l && hljs.getLanguage(l)) {
          try {
            return '<pre><code class="hljs language-' + esc(l) + '">' +
              hljs.highlight(text, { language: l, ignoreIllegals: true }).value + "</code></pre>\n";
          } catch (e) {}
        }
        return "<pre><code>" + esc(text) + "</code></pre>\n";
      }
      return { esc: esc, block: block };
    })();
    function __ccMarkdown(src) {
      var m = new marked.Marked({ gfm: true, breaks: false, async: false });
      m.use({ renderer: { code: function (t) { return __ccHL.block(t.text, t.lang); } } });
      return m.parse(src);
    }
    function __ccHighlight(src, lang) {
      return hljs.highlight(src, { language: lang, ignoreIllegals: true }).value;
    }
    function __ccAuto(src, subset) {
      var r = hljs.highlightAuto(src, subset);
      return { value: r.value, language: r.language || "", relevance: r.relevance || 0 };
    }
    """#
}

// MARK: - 查看页

/// 顶栏：关闭 / 文件名 /（Markdown、HTML、JSON）切源文件 /（等宽页）自动换行 / 存储 / 分享。
/// iOS 用 NavigationStack 的顶栏；Mac 在 sheet 里自己画一条（Mac sheet 里的 toolbar 会跑到底部）。
struct CCFileViewer: View {
    let item: CCFileViewerItem
    /// 嵌在 sidebar 文件 tab / iPhone 单页里（2026-12-14 sidebar 第一期）：不画 sheet 外壳，顶栏的「源文件 / 换行 / 存储 /
    /// 分享」挪到内容区顶上的一条细工具栏；网页里点的链接交给环境里的 openURL（sidebar 浏览器 tab 或系统）。
    var embedded = false
    /// 外层导航栏已有分享按钮（如 iPhone `CCPhoneFilePage`）时隐藏工具栏里的重复分享按钮。
    var hideShare = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.ccOpenLocalPage) private var openLocalPage
    @ScaledMetric(relativeTo: .body) private var bodySize = CCChatType.bodySize
    @State private var loaded: CCFileViewerLoader.Loaded?
    @State private var showSource = false
    @State private var wrap: Bool
    /// 代码页显示行号（全局记住，默认开）。
    @AppStorage("ccFileViewer.lineNumbers") private var lineNumbers = true
    #if !os(macOS)
        @State private var exporting = false
    #endif
    /// 「在浏览器中打开」前的确认框（会执行脚本、可能联网）。
    @State private var confirmBrowser = false

    init(item: CCFileViewerItem, embedded: Bool = false, hideShare: Bool = false) {
        self.item = item
        self.embedded = embedded
        self.hideShare = hideShare
        switch item.kind {
        case let .text(w): _wrap = State(initialValue: w)
        case .markdown: _wrap = State(initialValue: true)
        default: _wrap = State(initialValue: false)
        }
    }

    /// 这一页按网页原样（HTML 渲染页）还是我们自己的主题（其余）。
    private var look: CCFileViewerRules.Look {
        CCFileViewerRules.look(kind: item.kind, showSource: showSource)
    }

    /// 这一端能「在浏览器中打开」：有 App 内浏览器（sidebar tab / iPhone 单页），或者 Mac 上交给系统默认浏览器。
    private var canOpenInBrowser: Bool {
        guard item.kind == .html else { return false }
        #if os(macOS)
            return true
        #else
            return openLocalPage != nil
        #endif
    }

    private func openInBrowser() {
        if let openLocalPage {
            openLocalPage(item.url)
        } else {
            #if os(macOS)
                NSWorkspace.shared.open(item.url)
            #endif
        }
    }

    private var style: CCFileViewerRules.Style {
        .init(bodySize: Double(bodySize), lineRatio: Double(CCChatType.bodyLineRatio))
    }

    /// 能在「排版 / 格式化」和「源文件 / 原文」之间切。
    private var canToggleSource: Bool {
        guard let loaded else { return false }
        switch item.kind {
        case .markdown: return loaded.rendered != nil
        case .json: return loaded.rendered != nil || loaded.pretty != nil
        case .table: return loaded.table != nil
        case .html: return true
        default: return false
        }
    }

    /// 当前显示的是一行一块的等宽页（才有「行号」可切）。
    private var isLinePage: Bool {
        guard let loaded else { return false }
        switch item.kind {
        case .text, .quickLook: return true
        case .markdown: return showSource || loaded.rendered == nil
        case .html: return showSource
        case .json: return showSource || (loaded.rendered == nil && loaded.pretty == nil)
        case .table: return showSource || loaded.table == nil
        }
    }

    /// 「自动换行」可切：等宽页、JSON 格式化文本页、表格（格子里折不折行）。JSON 折叠树本来就折行。
    private var canWrap: Bool {
        if isLinePage { return true }
        switch item.kind {
        case .json: return loaded?.rendered == nil
        case .table: return true
        default: return false
        }
    }

    private var sourceLabel: String {
        switch item.kind {
        case .json: return showSource ? "格式化" : "原文"
        case .table: return showSource ? "表格" : "原文"
        default: return showSource ? "查看排版" : "查看源文件"
        }
    }

    private var note: String? {
        guard let loaded else { return nil }
        var parts: [String] = []
        if let p = loaded.problem { parts.append(p) }
        if loaded.truncated {
            parts.append("文件共 \(CCAttachRules.byteLabel(loaded.totalBytes))，这里只显示前 "
                + "\(CCAttachRules.byteLabel(CCFileViewerRules.maxBytes))。完整内容请「存储」或「分享」后用其他应用打开。")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var html: String? {
        guard let l = loaded else { return nil }
        typealias R = CCFileViewerRules
        var lines: String { R.codePage(l.lines, lineNumbers: lineNumbers, wrap: wrap, style: style, note: note) }
        switch item.kind {
        case .markdown:
            if !showSource, let body = l.rendered { return R.page(body: body, style: style, note: note) }
            return lines
        case .html:
            if showSource { return lines }
            return R.sandboxHTML(l.text)
        case .json:
            if !showSource, let tree = l.rendered { return R.jsonTreePage(tree, style: style, note: note) }
            if !showSource, let p = l.pretty { return R.sourcePage(p, wrap: wrap, style: style, note: note) }
            return lines
        case .table:
            if !showSource, let rows = l.table { return R.tablePage(rows, wrap: wrap, style: style, note: note) }
            return lines
        case .text, .quickLook:
            return lines
        }
    }

    var body: some View {
        if embedded {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    actions
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .font(.system(size: 13))
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                Divider()
                content
            }
            #if !os(macOS)
            .sheet(isPresented: $exporting) {
                CCExportPicker(url: CCFileShare.prepareURL(sourceURL: item.url, originalName: item.name, mime: item.mime)).ignoresSafeArea()
            }
            #endif
        } else {
            sheetBody
        }
    }

    @ViewBuilder private var sheetBody: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                            .frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(Text(verbatim: "关闭"))
                    Text(verbatim: item.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    actions
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                Divider()
                content
            }
            .frame(minWidth: 560, idealWidth: 820, minHeight: 420, idealHeight: 720)
        #else
            NavigationStack {
                content
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(Text(verbatim: item.name))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { dismiss() } label: { Text(verbatim: "完成") }
                        }
                        ToolbarItemGroup(placement: .primaryAction) { actions }
                    }
            }
            .sheet(isPresented: $exporting) {
                CCExportPicker(url: CCFileShare.prepareURL(sourceURL: item.url, originalName: item.name, mime: item.mime)).ignoresSafeArea()
            }
        #endif
    }

    @ViewBuilder private var content: some View {
        if let html {
            VStack(spacing: 0) {
                if let bar = CCFileViewerRules.sandboxBar(look, openable: canOpenInBrowser) { sandboxBar(bar) }
                CCWebPage(html: html, opaque: CCFileViewerRules.opaque(look), onLink: embedded ? { openURL($0) } : nil)
            }
            .alert(Text(verbatim: CCFileViewerRules.openInBrowserConfirm), isPresented: $confirmBrowser) {
                Button(role: .cancel) {} label: { Text(verbatim: "取消") }
                Button { openInBrowser() } label: { Text(verbatim: "打开") }
            } message: {
                Text(verbatim: "文件查看器里为了安全不执行脚本、不加载外部资源；浏览器里会照常执行。")
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: item.url) {
                    let url = item.url, kind = item.kind, name = item.name
                    loaded = await Task.detached(priority: .userInitiated) {
                        CCFileViewerLoader.load(url, name: name, kind: kind)
                    }.value
                }
        }
    }

    /// 网页原样那页顶上一行很淡的提示；能「在浏览器中打开」时整行可点。
    @ViewBuilder private func sandboxBar(_ text: String) -> some View {
        let row = HStack(spacing: 5) {
            Image(systemName: "lock.shield").font(.system(size: 10))
            Text(verbatim: text).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        if canOpenInBrowser {
            Button { confirmBrowser = true } label: { row }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: text))
                .accessibilityHint(Text(verbatim: CCFileViewerRules.openInBrowser))
        } else {
            row
        }
    }

    @ViewBuilder private var actions: some View {
        if canToggleSource {
            Button { showSource.toggle() } label: {
                Label { Text(verbatim: sourceLabel) } icon: {
                    Image(systemName: showSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                }
            }
            .help(Text(verbatim: sourceLabel))
        }
        if canOpenInBrowser {
            Button { confirmBrowser = true } label: {
                Label { Text(verbatim: CCFileViewerRules.openInBrowser) } icon: { Image(systemName: "safari") }
            }
            .help(Text(verbatim: CCFileViewerRules.openInBrowser))
        }
        if isLinePage {
            Button { lineNumbers.toggle() } label: {
                Label { Text(verbatim: lineNumbers ? "隐藏行号" : "显示行号") } icon: {
                    Image(systemName: "list.number")
                }
            }
            .help(Text(verbatim: lineNumbers ? "隐藏行号" : "显示行号"))
        }
        if canWrap {
            Button { wrap.toggle() } label: {
                Label { Text(verbatim: wrap ? "不换行" : "自动换行") } icon: {
                    Image(systemName: wrap ? "arrow.left.and.right" : "text.justify.left")
                }
            }
            .help(Text(verbatim: wrap ? "不换行（横向滚动）" : "自动换行"))
        }
        Button {
            #if os(macOS)
                let namedURL = CCFileShare.prepareURL(sourceURL: item.url, originalName: item.name, mime: item.mime)
                CCAttachMac.saveAs(namedURL, name: item.name)
            #else
                exporting = true
            #endif
        } label: {
            Label { Text(verbatim: "存储") } icon: { Image(systemName: "square.and.arrow.down") }
        }
        .help(Text(verbatim: "存储为…"))
        if !hideShare {
            #if os(iOS) || os(macOS)
                CCShareButton(url: item.url, name: item.name, mime: item.mime, compact: embedded)
            #else
                ShareLink(item: item.url) {
                    Label { Text(verbatim: "分享") } icon: { Image(systemName: "square.and.arrow.up") }
                }
                .help(Text(verbatim: "分享"))
            #endif
        }
        #if os(macOS)
            Button {
                let namedURL = CCFileShare.prepareURL(sourceURL: item.url, originalName: item.name, mime: item.mime)
                NSWorkspace.shared.open(namedURL)
            } label: {
                Label { Text(verbatim: "用默认应用打开") } icon: { Image(systemName: "arrow.up.forward.app") }
            }
            .help(Text(verbatim: "用默认应用打开"))
        #endif
    }
}

// MARK: - 网页视图（禁脚本、禁外连、链接交给系统）

#if os(macOS)
    struct CCWebPage: NSViewRepresentable {
        let html: String
        /// Mac 的网页视图本来就不透明（默认白底，页面声明深色时 WebKit 自己画深底），这里不用管；参数跟 iOS 对齐。
        var opaque = false
        var onLink: ((URL) -> Void)? = nil
        func makeCoordinator() -> CCWebPageCoordinator { CCWebPageCoordinator() }
        func makeNSView(context: Context) -> WKWebView {
            let wv = CCWebPageCoordinator.makeWebView(context.coordinator)
            context.coordinator.onLink = onLink
            context.coordinator.load(html, in: wv)
            return wv
        }

        func updateNSView(_ wv: WKWebView, context: Context) {
            context.coordinator.onLink = onLink
            context.coordinator.load(html, in: wv)
        }
    }
#else
    struct CCWebPage: UIViewRepresentable {
        let html: String
        /// true ＝ 网页原样（bot 发来的 HTML）：不透明，WebKit 自己画页面底色（默认白、页面声明深色就深）。
        /// false ＝ 我们排的页：透明，底色由页里的样式按深浅模式画。12-14 22:20 之前 HTML 也是透明的 ⇒
        /// 没给 body 设颜色的网页在深色模式下成了「黑字落在 App 黑底上」。
        var opaque = false
        var onLink: ((URL) -> Void)? = nil
        func makeCoordinator() -> CCWebPageCoordinator { CCWebPageCoordinator() }
        func makeUIView(context: Context) -> WKWebView {
            let wv = CCWebPageCoordinator.makeWebView(context.coordinator)
            wv.allowsLinkPreview = false // 长按预览会去加载链接 = 外连
            Self.applyOpaque(opaque, wv)
            context.coordinator.onLink = onLink
            context.coordinator.load(html, in: wv)
            return wv
        }

        func updateUIView(_ wv: WKWebView, context: Context) {
            Self.applyOpaque(opaque, wv) // 「查看源文件」来回切：同一个网页视图
            context.coordinator.onLink = onLink
            context.coordinator.load(html, in: wv)
        }

        private static func applyOpaque(_ on: Bool, _ wv: WKWebView) {
            guard wv.isOpaque != on else { return }
            wv.isOpaque = on
            wv.backgroundColor = on ? .white : .clear
        }
    }
#endif

final class CCWebPageCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var shown: String?
    /// 嵌在 sidebar 里时：点了的链接交给它（sidebar 浏览器 tab / 系统）。nil ＝ 直接交给系统。
    var onLink: ((URL) -> Void)?

    static func makeWebView(_ c: CCWebPageCoordinator) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = c
        wv.uiDelegate = c
        return wv
    }

    func load(_ html: String, in wv: WKWebView) {
        guard html != shown else { return }
        shown = html
        wv.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = action.request.url
        switch CCFileViewerRules.navigation(url: url, userClicked: action.navigationType == .linkActivated) {
        case .allow:
            return .allow
        case .openExternally:
            if let url, let onLink {
                onLink(url)
            } else if let url {
                #if os(macOS)
                    NSWorkspace.shared.open(url)
                #else
                    _ = await UIApplication.shared.open(url)
                #endif
            }
            return .cancel
        case .cancel:
            return .cancel
        }
    }

    /// `target="_blank"` 的链接：不开新网页视图（decidePolicyFor 已经交给系统了）。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }
}

#if !os(macOS)
    /// 「存储到『文件』」：系统导出面板，拷一份出去（原件留在缓存里）。
    struct CCExportPicker: UIViewControllerRepresentable {
        let url: URL
        func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
            UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        }

        func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    }
#endif
