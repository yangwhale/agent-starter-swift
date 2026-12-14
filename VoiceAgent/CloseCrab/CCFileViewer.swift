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

// MARK: - 读文件 ＋ Markdown → HTML（后台线程）

nonisolated enum CCFileViewerLoader {
    struct Loaded: Sendable {
        /// 解码后的原文（超过 2 MB 的只留前 2 MB）。
        var text: String
        /// Markdown：marked 产出的 HTML 片段；JSON：格式化后的文本。没有 / 失败为 nil。
        var rendered: String?
        var truncated: Bool
        var totalBytes: Int
        /// 打不开 / 排版失败的说明（显示在页顶）。
        var problem: String?
    }

    static func load(_ url: URL, kind: CCFileViewerRules.Kind) -> Loaded {
        let total = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let data: Data
        do {
            let h = try FileHandle(forReadingFrom: url)
            defer { try? h.close() }
            // 多读几个字节：恰好在 2 MB 处切开的那个字由 clip 往前退。
            data = try h.read(upToCount: CCFileViewerRules.maxBytes + 4) ?? Data()
        } catch {
            return Loaded(text: "", rendered: nil, truncated: false, totalBytes: total,
                          problem: "读不出这个文件：\(error.localizedDescription)")
        }
        let (clipped, cut) = CCFileViewerRules.clip(data)
        let text = CCFileViewerRules.decodeText(clipped)
        var out = Loaded(text: text, rendered: nil, truncated: cut, totalBytes: max(total, data.count), problem: nil)
        switch kind {
        case .markdown:
            out.rendered = markdownHTML(text)
            if out.rendered == nil { out.problem = "排版失败，下面显示的是源文件。" }
        case .json:
            out.rendered = cut ? nil : CCFileViewerRules.prettyJSON(text)
            if out.rendered == nil, !cut { out.problem = "不是合法的 JSON，下面按原文显示。" }
        default:
            break
        }
        return out
    }

    /// 打包进 App 的 marked 在 JavaScriptCore 里跑（每次新开一个上下文，互不影响；不碰网络、不碰网页视图）。
    static func markdownHTML(_ md: String) -> String? {
        #if canImport(JavaScriptCore)
            guard let ctx = JSContext() else { return nil }
            var failure: String?
            ctx.exceptionHandler = { _, e in failure = e?.toString() ?? "unknown" }
            ctx.evaluateScript(CCMarkedJS.source)
            ctx.setObject(md, forKeyedSubscript: "__ccSrc" as NSString)
            let v = ctx.evaluateScript("marked.parse(__ccSrc, {gfm: true, breaks: false, async: false})")
            if let failure {
                print("[CCFileViewer] marked 失败：\(failure)")
                return nil
            }
            guard let v, v.isString else { return nil }
            return v.toString()
        #else
            return nil
        #endif
    }
}

// MARK: - 查看页

/// 顶栏：关闭 / 文件名 /（Markdown、HTML、JSON）切源文件 /（等宽页）自动换行 / 存储 / 分享。
/// iOS 用 NavigationStack 的顶栏；Mac 在 sheet 里自己画一条（Mac sheet 里的 toolbar 会跑到底部）。
struct CCFileViewer: View {
    let item: CCFileViewerItem
    /// 嵌在 sidebar 文件 tab / iPhone 单页里（2026-12-14 sidebar 第一期）：不画 sheet 外壳，顶栏的「源文件 / 换行 / 存储 /
    /// 分享」挪到内容区顶上的一条细工具栏；网页里点的链接交给环境里的 openURL（sidebar 浏览器 tab 或系统）。
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var bodySize = CCChatType.bodySize
    @State private var loaded: CCFileViewerLoader.Loaded?
    @State private var showSource = false
    @State private var wrap: Bool
    #if !os(macOS)
        @State private var exporting = false
    #endif

    init(item: CCFileViewerItem, embedded: Bool = false) {
        self.item = item
        self.embedded = embedded
        switch item.kind {
        case let .text(w): _wrap = State(initialValue: w)
        case .markdown: _wrap = State(initialValue: true)
        default: _wrap = State(initialValue: false)
        }
    }

    private var style: CCFileViewerRules.Style {
        .init(bodySize: Double(bodySize), lineRatio: Double(CCChatType.bodyLineRatio))
    }

    /// 能在「排版 / 格式化」和「源文件 / 原文」之间切。
    private var canToggleSource: Bool {
        guard let loaded else { return false }
        switch item.kind {
        case .markdown, .json: return loaded.rendered != nil
        case .html: return true
        default: return false
        }
    }

    /// 当前显示的是等宽原文页（才有「自动换行」可切）。
    private var isMonoPage: Bool {
        switch item.kind {
        case .text, .json, .quickLook: return true
        case .markdown: return showSource || loaded?.rendered == nil
        case .html: return showSource
        }
    }

    private var sourceLabel: String {
        if item.kind == .json { return showSource ? "格式化" : "原文" }
        return showSource ? "查看排版" : "查看源文件"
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
        switch item.kind {
        case .markdown:
            if !showSource, let body = l.rendered { return R.page(body: body, style: style, note: note) }
            return R.sourcePage(l.text, wrap: wrap, style: style, note: note)
        case .html:
            if showSource { return R.sourcePage(l.text, wrap: wrap, style: style, note: note) }
            return R.sandboxHTML(l.text)
        case .json:
            let t = (!showSource ? l.rendered : nil) ?? l.text
            return R.sourcePage(t, wrap: wrap, style: style, note: note)
        case .text, .quickLook:
            return R.sourcePage(l.text, wrap: wrap, style: style, note: note)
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
                CCExportPicker(url: item.url).ignoresSafeArea()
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
                CCExportPicker(url: item.url).ignoresSafeArea()
            }
        #endif
    }

    @ViewBuilder private var content: some View {
        if let html {
            CCWebPage(html: html, onLink: embedded ? { openURL($0) } : nil)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task(id: item.url) {
                    let url = item.url, kind = item.kind
                    loaded = await Task.detached(priority: .userInitiated) {
                        CCFileViewerLoader.load(url, kind: kind)
                    }.value
                }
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
        if isMonoPage {
            Button { wrap.toggle() } label: {
                Label { Text(verbatim: wrap ? "不换行" : "自动换行") } icon: {
                    Image(systemName: wrap ? "arrow.left.and.right" : "text.justify.left")
                }
            }
            .help(Text(verbatim: wrap ? "不换行（横向滚动）" : "自动换行"))
        }
        Button {
            #if os(macOS)
                CCAttachMac.saveAs(item.url, name: item.name)
            #else
                exporting = true
            #endif
        } label: {
            Label { Text(verbatim: "存储") } icon: { Image(systemName: "square.and.arrow.down") }
        }
        .help(Text(verbatim: "存储为…"))
        ShareLink(item: item.url) {
            Label { Text(verbatim: "分享") } icon: { Image(systemName: "square.and.arrow.up") }
        }
        .help(Text(verbatim: "分享"))
        #if os(macOS)
            Button { NSWorkspace.shared.open(item.url) } label: {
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
        var onLink: ((URL) -> Void)? = nil
        func makeCoordinator() -> CCWebPageCoordinator { CCWebPageCoordinator() }
        func makeUIView(context: Context) -> WKWebView {
            let wv = CCWebPageCoordinator.makeWebView(context.coordinator)
            wv.isOpaque = false
            wv.backgroundColor = .clear
            wv.allowsLinkPreview = false // 长按预览会去加载链接 = 外连
            context.coordinator.onLink = onLink
            context.coordinator.load(html, in: wv)
            return wv
        }

        func updateUIView(_ wv: WKWebView, context: Context) {
            context.coordinator.onLink = onLink
            context.coordinator.load(html, in: wv)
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
