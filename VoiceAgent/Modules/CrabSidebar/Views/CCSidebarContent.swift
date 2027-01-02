#if os(macOS) || os(iOS)
import PDFKit
import SwiftUI
import WebKit
#if os(macOS)
    import AppKit
    import Quartz // QLPreviewView（Quick Look UI）
#else
    import QuickLook
    import UIKit
#endif

// sidebar 里文件 tab 和浏览器 tab 的内容，以及 iPhone 的单页（一次只有一个，设计 §3.3）。
//
// 系统 API（部署目标 iOS / macOS 26，全部满足）：
//   PDFKit PDFView / PDFDocument(url:)          iOS 11 / macOS 10.4
//   QLPreviewView(frame:style:)、previewItem、close()   macOS 10.7（Quick Look UI，Mac 才有）
//   .quickLookPreview(_:)                       iOS 14 / macOS 11
//   navigationDestination(item:)                iOS 17 / macOS 14

// MARK: - 文件 tab

/// 本地有原件就直接显示；没有就 `cc.file.get`（tab 里转圈）；过期了写「原文件已过期」，图片还有缩略图就显示缩略图。
/// 按类型分：md / json / 代码 / html 走 `CCFileViewer`（禁 JS 禁外连）、PDF 走 PDFKit、图片带全屏按钮、
/// 其余 Mac 嵌 `QLPreviewView`，iOS 放一张卡片和「预览」按钮走模态 Quick Look（iOS 的 Office 点附件时本来就直接弹，
/// 这里只在启动页「打开文件…」选到时才会出现）。
struct CCSidebarFileView: View {
    let slot: CCRoomSlot
    let id: String
    let name: String
    let mime: String
    /// iPhone 推入单页（`CCPhoneFilePage`）时导航栏右上角已自带系统分享按钮，避免内容区顶部再重复一颗。
    var navHasShare: Bool = false

    @State private var url: URL?
    @State private var thumbOnly = false
    @State private var attempt = 0
    #if os(iOS)
        @State private var preview: CCQuickLookItem?
    #endif

    private var store: CCSidebarStore { .shared }
    private var meta: CCAttachMeta? { store.meta(slot.name, id: id) }

    var body: some View {
        Group {
            if let url {
                content(url)
            } else {
                waiting
            }
        }
        .task(id: "\(id)#\(attempt)") { await resolve() }
    }

    @ViewBuilder
    private var waiting: some View {
        let status = CCFileStore.shared.status(room: slot.name, id: id, variant: .full)
        VStack(spacing: 12) {
            Image(systemName: CCAttachRules.fileSymbol(name: name, mime: mime))
                .font(.system(size: 36))
                .foregroundStyle(CCStepsLook.tertiary)
            Text(verbatim: name).font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
            switch status {
            case .expired:
                Text(verbatim: "原文件已过期").font(.system(size: 12)).foregroundStyle(CCStepsLook.secondary)
            case .failed:
                Text(verbatim: "没取到原文件").font(.system(size: 12)).foregroundStyle(CCStepsLook.secondary)
                Button { attempt += 1 } label: { Text(verbatim: "重试") }
            default:
                ProgressView()
                Text(verbatim: "正在取文件…").font(.system(size: 12)).foregroundStyle(CCStepsLook.secondary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resolve() async {
        let fs = CCFileStore.shared
        if let u = store.localFile(slot.name, id: id) ?? slot.attach.localFile(id) ?? fs.fullURL(room: slot.name, id: id) {
            fs.touch(u)
            url = u
            return
        }
        if let u = await fs.fetch(slot, id: id, variant: .full, sizeHint: meta?.size ?? 0) {
            url = u
        } else if fs.status(room: slot.name, id: id, variant: .full) == .expired, isImage,
                  let t = fs.thumbURL(room: slot.name, id: id) {
            thumbOnly = true
            url = t
        }
    }

    private var isImage: Bool {
        if let meta { return meta.isImage && (meta.mime.isEmpty || meta.mime.lowercased().hasPrefix("image/")) }
        return mime.lowercased().hasPrefix("image/")
    }

    @ViewBuilder
    private func content(_ u: URL) -> some View {
        let viewerKind = CCFileViewerRules.kind(name: name, mime: mime)
        switch CCSidebarRules.fileClass(name: name, mime: mime, isImage: isImage, viewerKind: viewerKind != .quickLook) {
        case .viewer:
            CCFileViewer(
                item: CCFileViewerItem(url: u, name: name, kind: viewerKind, mime: mime),
                embedded: true,
                hideShare: navHasShare
            )
        case .pdf:
            if navHasShare {
                CCPDFKitView(url: u)
            } else {
                VStack(spacing: 0) {
                    fileActionBar(url: u)
                    CCPDFKitView(url: u)
                }
            }
        case .image:
            CCSidebarImageView(url: u, name: name, mime: mime, thumbOnly: thumbOnly, hideShare: navHasShare)
        case .other:
            #if os(macOS)
                VStack(spacing: 0) {
                    fileActionBar(url: u)
                    CCQuickLookView(url: CCFileShare.prepareURL(sourceURL: u, originalName: name, mime: mime))
                }
            #else
                VStack(spacing: 12) {
                    Image(systemName: CCAttachRules.fileSymbol(name: name, mime: mime))
                        .font(.system(size: 40)).foregroundStyle(CCStepsLook.accent)
                    Text(verbatim: name).font(.system(size: 14, weight: .medium)).lineLimit(2)
                    HStack(spacing: 12) {
                        Button { preview = CCQuickLookItem(url: u, name: name, mime: mime) } label: { Text(verbatim: "预览") }
                            .buttonStyle(.borderedProminent)
                            .tint(CCStepsLook.accent)
                        Button { CCFileShare.present(url: u, name: name, mime: mime) } label: {
                            Label { Text(verbatim: "分享") } icon: { Image(systemName: "square.and.arrow.up") }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ccQuickLookPreview($preview)
            #endif
        }
    }

    /// sidebar 文件 tab 顶部细工具栏（PDF / Mac Quick Look）：文件名 ＋ 右上角分享 / 存储为 / 用默认应用打开。
    private func fileActionBar(url u: URL) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: name)
                .font(.system(size: 12))
                .foregroundStyle(CCStepsLook.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            #if os(macOS)
                let namedURL = CCFileShare.prepareURL(sourceURL: u, originalName: name, mime: mime)
                Button { CCAttachMac.saveAs(namedURL, name: name) } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 13))
                        .foregroundStyle(CCStepsLook.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(Text(verbatim: "存储为…"))
            #endif
            CCShareButton(url: u, name: name, mime: mime, compact: true)
            #if os(macOS)
                Button {
                    let namedURL = CCFileShare.prepareURL(sourceURL: u, originalName: name, mime: mime)
                    NSWorkspace.shared.open(namedURL)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 13))
                        .foregroundStyle(CCStepsLook.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(Text(verbatim: "用默认应用打开"))
            #endif
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .overlay(alignment: .bottom) { Rectangle().fill(CCStepsLook.separator).frame(height: 0.5) }
    }
}

// MARK: PDF

#if os(macOS)
    struct CCPDFKitView: NSViewRepresentable {
        let url: URL
        func makeNSView(context: Context) -> PDFView {
            let v = PDFView()
            v.autoScales = true
            v.displayMode = .singlePageContinuous
            v.document = PDFDocument(url: url)
            return v
        }

        func updateNSView(_ v: PDFView, context: Context) {
            if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
        }
    }

    /// Office / 表格 / Keynote / 音视频：AppKit 的 Quick Look 视图嵌进 tab（「可以嵌进视图层级的 Quick Look 预览」）。
    struct CCQuickLookView: NSViewRepresentable {
        let url: URL
        func makeNSView(context: Context) -> QLPreviewView {
            let v: QLPreviewView = QLPreviewView(frame: .zero, style: .normal)
            v.autostarts = false
            v.previewItem = url as NSURL
            return v
        }

        func updateNSView(_ v: QLPreviewView, context: Context) {
            if (v.previewItem as? NSURL) as URL? != url { v.previewItem = url as NSURL }
        }

        static func dismantleNSView(_ v: QLPreviewView, coordinator: ()) { v.close() }
    }
#else
    struct CCPDFKitView: UIViewRepresentable {
        let url: URL
        func makeUIView(context: Context) -> PDFView {
            let v = PDFView()
            v.autoScales = true
            v.displayMode = .singlePageContinuous
            v.document = PDFDocument(url: url)
            return v
        }

        func updateUIView(_ v: PDFView, context: Context) {
            if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
        }
    }
#endif

// MARK: 图片

/// 适配宽度显示，双指 / ⌘± 缩放，右上角「全屏」走现在的全屏看图（`CCAttachViewer`）。
private struct CCSidebarImageView: View {
    let url: URL
    let name: String
    var mime: String = ""
    let thumbOnly: Bool
    var hideShare: Bool = false
    @State private var image: CCPlatformImage?
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var full: CCAttachViewerItem?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(verbatim: thumbOnly ? "原文件已过期，只剩缩略图" : name)
                    .font(.system(size: 12))
                    .foregroundStyle(CCStepsLook.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                tool("minus.magnifyingglass", "缩小（⌘−）") { scale = max(0.25, scale / 1.25) }
                    .keyboardShortcut("-", modifiers: .command)
                tool("plus.magnifyingglass", "放大（⌘+）") { scale = min(8, scale * 1.25) }
                    .keyboardShortcut("=", modifiers: .command)
                tool("arrow.up.left.and.down.right.magnifyingglass", "适合宽度") { scale = 1 }
                tool("arrow.up.left.and.arrow.down.right", "全屏看图") {
                    full = CCAttachViewerItem(url: url, name: name, thumbOnly: thumbOnly, mime: mime)
                }
                if !thumbOnly && !hideShare {
                    CCShareButton(url: url, name: name, mime: mime, compact: true)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .overlay(alignment: .bottom) { Rectangle().fill(CCStepsLook.separator).frame(height: 0.5) }
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    if let image {
                        Image(ccPlatform: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: max(40, (geo.size.width - 24) * scale))
                            .padding(12)
                    } else {
                        ProgressView().frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .gesture(MagnifyGesture()
                    .onChanged { v in scale = min(8, max(0.25, base * v.magnification)) }
                    .onEnded { _ in base = scale })
            }
        }
        .task(id: url) {
            #if os(macOS)
                image = NSImage(contentsOf: url)
            #else
                image = UIImage(contentsOfFile: url.path)
            #endif
        }
        #if os(macOS)
        .sheet(item: $full) { item in
            CCAttachViewer(item: item).frame(minWidth: 720, idealWidth: 960, minHeight: 540, idealHeight: 720)
        }
        #else
        .fullScreenCover(item: $full) { item in CCAttachViewer(item: item) }
        #endif
    }

    private func tool(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(CCStepsLook.secondary)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(Text(verbatim: help))
        .accessibilityLabel(Text(verbatim: help))
    }
}

// MARK: - 浏览器 tab

/// 同一个 WKWebView 挪进新的容器，不重建（换布局、切 tab 再切回来都不重载）。
#if os(macOS)
    struct CCWebTabView: NSViewRepresentable {
        let tab: CCWebTab
        func makeNSView(context: Context) -> NSView {
            let host = NSView()
            attach(host)
            return host
        }

        func updateNSView(_ host: NSView, context: Context) { attach(host) }

        private func attach(_ host: NSView) {
            let wv = tab.ensureWebView()
            guard wv.superview !== host else { return }
            wv.removeFromSuperview()
            wv.frame = host.bounds
            wv.autoresizingMask = [.width, .height]
            host.addSubview(wv)
        }
    }
#else
    struct CCWebTabView: UIViewRepresentable {
        let tab: CCWebTab
        func makeUIView(context: Context) -> UIView {
            let host = UIView()
            attach(host)
            return host
        }

        func updateUIView(_ host: UIView, context: Context) { attach(host) }

        private func attach(_ host: UIView) {
            let wv = tab.ensureWebView()
            guard wv.superview !== host else { return }
            wv.removeFromSuperview()
            wv.frame = host.bounds
            wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(wv)
        }
    }
#endif

/// 浏览器：‹ › ⟳ ＋ 地址栏 ＋ ⋯（在默认浏览器打开 / 在 Chrome 中打开（Mac）/ 拷贝链接 / 分享），下面 2pt 珊瑚色进度条。
/// 地址栏不在编辑时永远显示真实主机名（加粗）、非 https 写「不安全」（§6 ①）；输入不像网址就用 Google 搜索。
/// `phone`：iPhone 单页 —— 工具栏放底部（单手够得着），标题和 ⋯ 在导航栏。
struct CCSidebarWebView: View {
    let room: String
    let tabID: Int
    let initialURL: String
    let phone: Bool

    @State private var field = ""
    @FocusState private var focused: Bool

    #if os(iOS)
        static let isIOS = true
    #else
        static let isIOS = false
    #endif

    private var store: CCSidebarStore { .shared }
    private var key: CCWebKey { CCWebKey(room: room, id: tabID) }

    var body: some View {
        let tab = CCWebPool.shared.tab(key, url: initialURL)
        VStack(spacing: 0) {
            if !phone { toolbar(tab) }
            progress(tab)
            ZStack(alignment: .top) {
                CCWebTabView(tab: tab)
                if tab.restoring, let img = tab.snapshot {
                    Image(ccPlatform: img).resizable().scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .clipped()
                        .allowsHitTesting(false)
                }
                if let n = tab.notice { banner(n, tab) }
            }
            if phone { toolbar(tab).background(CCStepsLook.page) }
        }
        .background(CCStepsLook.page)
        .onAppear {
            wire(tab)
            CCWebPool.shared.setVisible(key, true)
            if store.focusAddress == tabID || initialURL.isEmpty {
                focused = true
                store.focusAddress = nil
            }
        }
        .onDisappear {
            CCWebPool.shared.setVisible(key, false)
            if focused { store.addressEditing = false }
        }
        .onChange(of: focused) { _, f in
            store.addressEditing = f
            if f { field = tab.url?.absoluteString ?? "" }
        }
        .onChange(of: store.blurAddressTick) { _, _ in focused = false }
        #if os(iOS)
        .navigationTitle(Text(verbatim: phone ? CCSidebarRules.webTitle(tab.title, url: tab.url?.absoluteString ?? "") : ""))
        .toolbar { ToolbarItem(placement: .primaryAction) { if phone { menu(tab) } } }
        #endif
    }

    private func wire(_ tab: CCWebTab) {
        let room = room, id = tabID
        tab.onChange = { u, t in
            CCSidebarStore.shared.update(room) {
                $0.setWeb(id, url: u?.absoluteString, title: CCSidebarRules.webTitle(t, url: u?.absoluteString ?? ""))
            }
        }
        tab.onOpenInNewTab = { u in
            if room == CCPhoneWebKey.room {
                tab.load(u) // iPhone 一次一页：新窗口就在本页打开
            } else {
                CCSidebarStore.shared.update(room) {
                    $0.open(.web, title: CCSidebarRules.webTitle("", url: u.absoluteString), url: u.absoluteString,
                            now: CCSidebarStore.now)
                }
            }
        }
    }

    private func toolbar(_ tab: CCWebTab) -> some View {
        HStack(spacing: 4) {
            navButton("chevron.left", "后退（⌘[）", enabled: tab.canGoBack) { tab.webView?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
            navButton("chevron.right", "前进（⌘]）", enabled: tab.canGoForward) { tab.webView?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
            navButton(tab.loading ? "xmark" : "arrow.clockwise", tab.loading ? "停止" : "刷新", enabled: true) {
                if tab.loading { tab.webView?.stopLoading() } else { tab.webView?.reload() }
            }
            address(tab)
            if !phone { menu(tab) }
        }
        .padding(.horizontal, 8)
        .frame(height: phone ? 48 : 40)
        .overlay(alignment: .bottom) { if !phone { Rectangle().fill(CCStepsLook.separator).frame(height: 0.5) } }
    }

    private func address(_ tab: CCWebTab) -> some View {
        let d = CCSidebarRules.addressDisplay(tab.url)
        return ZStack(alignment: .leading) {
            TextField(text: $field) { Text(verbatim: "搜索或输入网址") }
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit {
                    if let u = CCSidebarRules.addressURL(field) { tab.load(u) }
                    focused = false
                }
                #if os(iOS)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .opacity(focused ? 1 : 0)
            if !focused {
                Button { focused = true } label: {
                    HStack(spacing: 4) {
                        if let file = CCSidebarRules.localFileLabel(tab.url) {
                            // 本地 HTML（文件查看器「在浏览器中打开」）：没有主机名，写文件名 ＋「本地文件」。
                            Image(systemName: "doc").font(.system(size: 10)).foregroundStyle(CCStepsLook.tertiary)
                            Text("\(Text(verbatim: file).fontWeight(.semibold).foregroundStyle(CCStepsLook.primary))\(Text(verbatim: " · 本地文件").foregroundStyle(CCStepsLook.tertiary))")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else if d.host.isEmpty {
                            Text(verbatim: "搜索或输入网址").foregroundStyle(CCStepsLook.tertiary)
                        } else {
                            if d.secure {
                                Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(CCStepsLook.tertiary)
                            } else {
                                Text(verbatim: "不安全").font(.system(size: 11, weight: .medium)).foregroundStyle(CCStepsLook.red)
                            }
                            // 主机名加粗、路径压淡（Text 的 `+` 在 26 SDK 里已弃用，用插值拼）
                            Text("\(Text(verbatim: d.host).fontWeight(.semibold).foregroundStyle(CCStepsLook.primary))\(Text(verbatim: d.rest).foregroundStyle(CCStepsLook.tertiary))")
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: tab.url?.absoluteString ?? ""))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CCStepsLook.group))
    }

    private func menu(_ tab: CCWebTab) -> some View {
        Menu {
            if let u = tab.url {
                // iOS 交不出本地文件给 Safari（UIApplication.open 不收别的 App 沙盒里的 file:）—— 本地页只留分享。
                if !(CCSidebarWebView.isIOS && u.isFileURL) {
                    Button { CCSidebarOpen.system(u) } label: {
                        Label { Text(verbatim: phone ? "在 Safari 打开" : "在默认浏览器打开") } icon: { Image(systemName: "safari") }
                    }
                }
                #if os(macOS)
                    if CCSidebarOpen.chromeURL != nil {
                        Button { CCSidebarOpen.chrome(u) } label: {
                            Label { Text(verbatim: "在 Chrome 中打开") } icon: { Image(systemName: "globe") }
                        }
                    }
                #endif
                Button { CCStepsLook.copy(u.absoluteString) } label: {
                    Label { Text(verbatim: "拷贝链接") } icon: { Image(systemName: "link") }
                }
                ShareLink(item: u) {
                    Label { Text(verbatim: "分享…") } icon: { Image(systemName: "square.and.arrow.up") }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(CCStepsLook.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .help(Text(verbatim: "更多"))
    }

    @ViewBuilder
    private func progress(_ tab: CCWebTab) -> some View {
        GeometryReader { g in
            Rectangle().fill(CCStepsLook.accent)
                .frame(width: g.size.width * (tab.loading ? max(0.05, tab.progress) : 0), height: 2)
                .animation(.easeOut(duration: 0.2), value: tab.progress)
        }
        .frame(height: 2)
        .opacity(tab.loading ? 1 : 0)
    }

    private func banner(_ text: String, _ tab: CCWebTab) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
            Text(verbatim: text).font(.system(size: 12)).lineLimit(3)
            Spacer(minLength: 0)
            Button { tab.notice = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain)
        }
        .foregroundStyle(CCStepsLook.primary)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CCStepsLook.noticeBg))
        .padding(8)
    }

    private func navButton(_ symbol: String, _ help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(enabled ? CCStepsLook.secondary : CCStepsLook.separator)
                .frame(width: phone ? 40 : 26, height: phone ? 40 : 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(Text(verbatim: help))
        .accessibilityLabel(Text(verbatim: help))
    }
}

// MARK: - iPhone：一次只显示一个页面（已拍板）

/// iPhone 单页用的网页视图池房间名（不跟任何会话撞）。
enum CCPhoneWebKey {
    static let room = "~phone"
}

/// iPhone 推入的那一页。导航路径的长度永远是 0 或 1：在页里再点开别的东西，**替换**当前页、不往上叠。
enum CCPhonePage: Hashable, Identifiable {
    case steps(CCStepsRoute)
    case file(CCAttachMeta)
    /// 网址 ＋ 流水号（每次点开都是新的一页）
    case web(URL, Int)

    var id: String {
        switch self {
        case let .steps(r): "s:" + r.id
        case let .file(m): "f:" + m.id
        case let .web(u, n): "w:\(n):" + u.absoluteString
        }
    }
}

/// 挂在手机聊天页上（原来的 `CCStepsPhoneHost` 扩成三种页）：注入「打开步骤 / 附件 / 链接」，推进一层。
/// 返回后页面就释放，不记状态（文件在缓存里，下次很快）。
struct CCPhonePageHost: ViewModifier {
    let slot: CCRoomSlot
    @State private var page: CCPhonePage?
    @State private var serial = 0

    func body(content: Content) -> some View {
        content
            .modifier(CCPhonePageEnv(slot: slot, show: show))
            .navigationDestination(item: $page) { p in
                destination(p)
                    // 页里再点开别的（步骤页里点了链接）：同一个推入位置换内容。
                    .modifier(CCPhonePageEnv(slot: slot, show: show))
            }
    }

    private func show(_ p: CCPhonePage) {
        if case let .web(u, _) = p {
            serial += 1
            page = .web(u, serial)
        } else {
            page = p
        }
    }

    @ViewBuilder
    private func destination(_ p: CCPhonePage) -> some View {
        switch p {
        case let .steps(r):
            CCStepsPhonePage(slot: slot, route: r)
        case let .file(m):
            CCPhoneFilePage(slot: slot, meta: m)
        case let .web(u, n):
            CCPhoneWebPage(url: u, serial: n)
        }
    }
}

private struct CCPhonePageEnv: ViewModifier {
    let slot: CCRoomSlot
    let show: (CCPhonePage) -> Void

    func body(content: Content) -> some View {
        let show = show
        content
            .environment(\.ccSidebarDevice, .phone)
            .environment(\.ccOpenSteps, { show(.steps($0)) })
            .environment(\.ccOpenAttachment, { meta in
                guard CCSidebarRules.routeFile(CCSidebarLinks.fileClass(meta), device: .phone) == .phonePage else { return false }
                CCSidebarStore.shared.remember(slot.name, meta)
                show(.file(meta))
                return true
            })
            .environment(\.openURL, CCSidebarLinks.action(room: slot.name, device: .phone, phone: { show(.web($0, 0)) }))
            // 文件页「在浏览器中打开」本地 HTML：同一个推入位置换成浏览器单页（一次一页，返回回到聊天）。
            .environment(\.ccOpenLocalPage, { show(.web($0, 0)) })
            .modifier(CCSidebarLinkConfirm(phone: { show(.web($0, 0)) }))
    }
}

private struct CCPhoneFilePage: View {
    let slot: CCRoomSlot
    let meta: CCAttachMeta

    var body: some View {
        CCSidebarFileView(slot: slot, id: meta.id, name: meta.name, mime: meta.mime, navHasShare: true)
            .navigationTitle(Text(verbatim: meta.name))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CCStepsLook.page, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        CCFileShare.fetchAndPresent(slot: slot, meta: meta)
                    } label: {
                        Label { Text(verbatim: "分享") } icon: { Image(systemName: "square.and.arrow.up") }
                    }
                    .accessibilityLabel(Text(verbatim: "分享"))
                }
            }
            #endif
    }
}

private struct CCPhoneWebPage: View {
    let url: URL
    let serial: Int

    var body: some View {
        CCSidebarWebView(room: CCPhoneWebKey.room, tabID: serial, initialURL: url.absoluteString, phone: true)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CCStepsLook.page, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            #endif
            // 返回就释放，不记状态（§3.3）。
            .onDisappear { CCWebPool.shared.purge(CCWebKey(room: CCPhoneWebKey.room, id: serial)) }
    }
}
#endif
