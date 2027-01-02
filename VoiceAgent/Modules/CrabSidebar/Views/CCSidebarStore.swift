#if os(macOS) || os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import WebKit
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

// 右侧 sidebar 的状态（每个会话一份，第一期只在内存里，Q8 / Q11）和浏览器 tab 的网页视图池（全 App 最多 3 个活着的
// WKWebView，超出的先存状态再休眠，设计 §4.3）。规则全在 `CCSidebarRules` / `CCWebPoolRules`（纯逻辑，离线测过），
// 这里只管存、调系统 API。
//
// 为什么是单例、不放 `CCShell` 的 @State：`CCShell` 随当前房间重建，聊天页也按房间 `.id(slot.name)` 重建；
// sidebar 要「切会话、切回来 tab 还在」，只能放在它们外面。多窗口时会有两个窗口共用一份，等真做多窗口再按窗口分。
//
// 系统 API（部署目标 iOS / macOS 26，全部满足）：
//   WKWebView.interactionState                         iOS 15 / macOS 12
//   WKNavigationDelegate.webViewWebContentProcessDidTerminate  iOS 9 / macOS 10.11
//   WKWebView.takeSnapshot(with:completionHandler:)    iOS 11 / macOS 10.13
//   WKUIDelegate requestMediaCapturePermissionFor      iOS 15 / macOS 12
//   WKPreferences.isFraudulentWebsiteWarningEnabled    iOS 13 / macOS 10.15
//   NSWorkspace.urlForApplication(withBundleIdentifier:) / open(_:withApplicationAt:configuration:) macOS 10.15

@MainActor
@Observable
final class CCSidebarStore {
    static let shared = CCSidebarStore()

    typealias State = CCSidebarRules.State

    private(set) var states: [String: State] = [:]
    /// 焦点在浏览器地址栏（Esc 先退出地址栏编辑，再按一次才退出全屏）。
    var addressEditing = false
    /// 请某个浏览器 tab 的地址栏拿焦点（启动页「浏览器」新开空白页时）。地址栏拿到后清掉。
    var focusAddress: Int?
    /// 让地址栏放弃焦点（Esc）。
    private(set) var blurAddressTick = 0
    /// 打开前要确认的链接（显示文字像一个域名、实际去另一个，§6 ③）。
    var pendingLink: PendingLink?

    struct PendingLink: Identifiable {
        let id = UUID()
        let room: String
        let url: URL
        let realHost: String
        let device: CCSidebarRules.Device
    }

    /// 文件 tab 要的附件元数据（大小、宽高给取文件用）。按「房间|att id」。
    @ObservationIgnored private var metas: [String: CCAttachMeta] = [:]
    /// 启动页「从本机选…」拷进来的文件（只看不发）。按「房间|id」。
    @ObservationIgnored private var localFiles: [String: URL] = [:]

    static var now: Double { Date().timeIntervalSinceReferenceDate }

    func state(_ room: String) -> State { states[room] ?? State() }

    /// 改一个会话的 sidebar。改完对一遍网页视图池：关掉的浏览器 tab 先休眠（⌘⇧T 还能恢复），
    /// 从「最近关闭」里也掉出去的彻底释放。
    @discardableResult
    func update<T>(_ room: String, _ f: (inout State) -> T) -> T {
        var s = state(room)
        let before = s
        let r = f(&s)
        states[room] = s
        let alive = Set(s.tabs.map(\.id))
        let parked = Set(s.closed.map(\.id))
        for t in before.tabs + before.closed where t.isWeb && !alive.contains(t.id) {
            let key = CCWebKey(room: room, id: t.id)
            if parked.contains(t.id) { CCWebPool.shared.sleep(key) } else { CCWebPool.shared.purge(key) }
        }
        return r
    }

    // MARK: 入口

    /// 点步骤图标 / 处理中卡片 / 后台任务一行：这一轮已经有 tab 就聚焦，没有就在最后新开一个；sidebar 关着就打开。
    /// **只聚焦、不收起**（Q3）。
    func openSteps(_ room: String, _ route: CCStepsRoute) {
        update(room) { $0.open(.steps(log: route.log), title: route.title, sub: route.sub, now: Self.now) }
    }

    /// 点附件：这个附件已经开着就聚焦，没有就在最后新开一个 tab（12-14 22:55 起不再替换「预览 tab」）。
    /// `replaceCurrent`：Mac 上按着 ⌥ 点 ⇒ 原位换掉当前 tab，不新开（被换掉的 ⌘⇧T 能找回）。
    func openAttachment(_ room: String, _ meta: CCAttachMeta, replaceCurrent: Bool = false) {
        metas[room + "|" + meta.id] = meta
        update(room) {
            $0.open(.file(id: meta.id, name: meta.name, mime: meta.mime), title: meta.name,
                    replaceCurrent: replaceCurrent, now: Self.now)
        }
    }

    /// 文件查看器「在浏览器中打开」一个本地 HTML（用户已确认会执行脚本）：开浏览器 tab，读权限只给文件所在目录
    /// （`CCWebTab.localRoot`）。同一个文件已经开着就聚焦。
    func openLocalPage(_ room: String, _ file: URL) {
        update(room) { $0.open(.web, title: file.lastPathComponent, url: file.absoluteString, dedupURL: true, now: Self.now) }
    }

    /// 点链接：开浏览器 tab；已经有 tab 开着同一个网址就聚焦它。
    func openURL(_ room: String, _ url: URL) {
        let title = CCSidebarRules.webTitle("", url: url.absoluteString)
        update(room) { $0.open(.web, title: title, url: url.absoluteString, dedupURL: true, now: Self.now) }
    }

    /// 启动页「打开文件…」选了一个附件：先记下元数据（取文件要大小）。
    func remember(_ room: String, _ meta: CCAttachMeta) { metas[room + "|" + meta.id] = meta }

    func meta(_ room: String, id: String) -> CCAttachMeta? { metas[room + "|" + id] }
    func localFile(_ room: String, id: String) -> URL? { localFiles[room + "|" + id] }

    /// 启动页「从本机选…」：拷一份进临时目录（不用一直拿着安全作用域），原位换成文件 tab。
    func openLocalFile(_ room: String, picked: URL) {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let id = "local-" + UUID().uuidString.prefix(8).lowercased()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cc-sidebar/\(id)", isDirectory: true)
        let dest = dir.appendingPathComponent(picked.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: picked, to: dest)
        } catch {
            print("[CCSidebar] 拷本机文件失败：\(error.localizedDescription)")
            return
        }
        localFiles[room + "|" + id] = dest
        let mime = UTType(filenameExtension: picked.pathExtension)?.preferredMIMEType ?? ""
        update(room) {
            $0.replaceLauncher(with: .file(id: id, name: picked.lastPathComponent, mime: mime),
                               title: picked.lastPathComponent, now: Self.now)
        }
    }

    // MARK: 快捷键

    /// 按 `CCSidebarRules.effect` 解出来的那件事。`overlay`：现在是不是浮层（界面按布局算好传进来）。
    func perform(_ effect: CCSidebarRules.KeyEffect, room: String) {
        let now = Self.now
        switch effect {
        case .toggleSidebar: update(room) { $0.toggle(now: now) }
        case .newTab: update(room) { $0.openLauncher(now: now) }
        case .closeTab: update(room) { $0.closeSelected(now: now) }
        case .reopenTab: update(room) { $0.reopenClosed(now: now) }
        case .nextTab: update(room) { $0.cycle(1, now: now) }
        case .previousTab: update(room) { $0.cycle(-1, now: now) }
        case .toggleFullScreen: update(room) { $0.toggleFullScreen(now: now) }
        case .exitFullScreen: update(room) { $0.fullScreen = false }
        case .closeSidebar: update(room) { $0.open = false; $0.fullScreen = false }
        case .endAddressEditing:
            addressEditing = false
            blurAddressTick &+= 1
        case .closeWindow:
            #if os(macOS)
                NSApp.keyWindow?.performClose(nil)
            #else
                break
            #endif
        }
    }

    func keyContext(room: String, overlay: Bool) -> CCSidebarRules.KeyContext {
        let s = state(room)
        return .init(open: s.open, fullScreen: s.fullScreen, overlay: overlay, addressEditing: addressEditing)
    }
}

// MARK: - 浏览器 tab 的网页视图池

/// 一个浏览器 tab（哪个会话的哪个 tab id）。iPhone 单页用房间名 `~phone`。
struct CCWebKey: Hashable, Sendable {
    let room: String
    let id: Int
}

/// 全 App 的浏览器网页视图。**同一个 tab 永远只有一个 WKWebView**：并排 / 浮层 / 全屏切换、切 tab 再切回来，
/// 界面那层只是把同一个 WKWebView 挪进新的容器（`CCWebTabView`），不重建、网页不重载（风险 R2）。
@MainActor
final class CCWebPool {
    static let shared = CCWebPool()

    private var tabs: [CCWebKey: CCWebTab] = [:]
    #if os(macOS)
        private var pressure: DispatchSourceMemoryPressure?
    #endif

    private init() {
        #if os(iOS)
            // 内存警告 / 进后台：除了正显示的全部休眠（§4.3 ④）。
            for name in [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification] {
                _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { CCWebPool.shared.relieve() }
                }
            }
        #else
            let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            src.setEventHandler { MainActor.assumeIsolated { CCWebPool.shared.relieve() } }
            src.resume()
            pressure = src
        #endif
    }

    /// 拿（没有就建）这个 tab 的模型。不建网页视图 —— 显示的时候才建（`CCWebTab.ensureWebView`）。
    func tab(_ key: CCWebKey, url: String) -> CCWebTab {
        if let t = tabs[key] { return t }
        let t = CCWebTab(key: key, url: URL(string: url))
        tabs[key] = t
        return t
    }

    func existing(_ key: CCWebKey) -> CCWebTab? { tabs[key] }

    /// 显示 / 不显示。显示时刷新「最后看过」并按上限休眠最久没看的。
    func setVisible(_ key: CCWebKey, _ on: Bool) {
        guard let t = tabs[key] else { return }
        t.visible = on
        if on { t.lastActive = CCSidebarStore.now }
        enforce()
    }

    /// 活着的超过 `CCWebPoolRules.maxAlive` ⇒ 最久没看的先休眠。
    func enforce() {
        let keys = Array(tabs.keys)
        let entries = keys.enumerated().map { i, k in
            CCWebPoolRules.Entry(id: i, lastActive: tabs[k]!.lastActive, alive: tabs[k]!.webView != nil, visible: tabs[k]!.visible)
        }
        for i in CCWebPoolRules.toSleep(entries) { tabs[keys[i]]?.sleep() }
    }

    func relieve() {
        let keys = Array(tabs.keys)
        let entries = keys.enumerated().map { i, k in
            CCWebPoolRules.Entry(id: i, lastActive: tabs[k]!.lastActive, alive: tabs[k]!.webView != nil, visible: tabs[k]!.visible)
        }
        for i in CCWebPoolRules.toSleepOnPressure(entries) { tabs[keys[i]]?.sleep() }
    }

    /// 关掉的 tab：先休眠（留着网址和前进后退，⌘⇧T 重开能恢复）。
    func sleep(_ key: CCWebKey) {
        guard let t = tabs[key] else { return }
        t.visible = false
        t.sleep()
    }

    /// 彻底不要了。
    func purge(_ key: CCWebKey) {
        tabs[key]?.teardown()
        tabs[key]?.savedState = nil
        tabs[key] = nil
    }

    /// 活着的网页视图个数（诊断用）。
    var aliveCount: Int { tabs.values.filter { $0.webView != nil }.count }
}

/// 一个浏览器 tab 的网页视图和它的状态。**配置跟文件查看器完全分开**（§6）：这里开 JS、持久存储（登录状态保得住），
/// 文件查看器（`CCWebPageCoordinator`）禁 JS、非持久、CSP 禁外连。两边不共享任何 `WKWebViewConfiguration`。
@MainActor
@Observable
final class CCWebTab: NSObject, WKNavigationDelegate, WKUIDelegate {
    let key: CCWebKey
    private(set) var webView: WKWebView? = nil
    /// 当前网址（还没建网页视图时是要加载的网址）。
    var url: URL? = nil
    var title = ""
    var progress = 0.0
    var loading = false
    var canGoBack = false
    var canGoForward = false
    /// 一条提示（进程被回收、拦了下载 / 摄像头）。
    var notice: String? = nil
    /// 休眠前截的图：恢复期间先垫着，不闪白。
    var snapshot: CCPlatformImage? = nil
    var restoring = false
    var visible = false
    var lastActive: Double = 0
    /// 网页进程被系统杀掉了，还没重新加载。
    var crashed = false
    /// 从文件查看器「在浏览器中打开」的本地 HTML：那个文件所在目录。只有它里面的 `file:` 能加载 / 跳转
    /// （`loadFileURL(_:allowingReadAccessTo:)` 的读权限也只给它）。普通浏览器 tab 是 nil，`file:` 一律拦。
    let localRoot: URL?

    @ObservationIgnored var savedState: Any?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    /// `target=_blank` / `window.open`：在 sidebar 里新开一个浏览器 tab。
    @ObservationIgnored var onOpenInNewTab: ((URL) -> Void)?
    /// 网址 / 标题变了：回写 sidebar 状态（tab 标题、去重用的网址）。
    @ObservationIgnored var onChange: ((URL?, String) -> Void)?

    init(key: CCWebKey, url: URL?) {
        self.key = key
        localRoot = url?.isFileURL == true ? url?.deletingLastPathComponent() : nil
        super.init()
        self.url = url
    }

    /// 浏览器 tab 的配置：每个网页视图新建一份，绝不跟文件查看器共用。
    private static func makeConfiguration() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .default()
        c.defaultWebpagePreferences.allowsContentJavaScript = true
        c.preferences.isFraudulentWebsiteWarningEnabled = true
        #if os(iOS)
            c.allowsInlineMediaPlayback = true
        #endif
        return c
    }

    /// 要显示了：活着就直接用；睡着了按保存的状态恢复；被杀过就重载；新的按网址加载（`CCWebPoolRules.wake`）。
    func ensureWebView() -> WKWebView {
        var wake = CCWebPoolRules.wake(alive: webView != nil, crashed: crashed, hasSavedState: savedState != nil)
        // 本地文件：读权限（沙盒扩展）跟着那次 loadFileURL 走，按 interactionState 恢复 / 进程被杀后 reload 不一定还读得到 ⇒ 重新 loadFileURL。
        if localRoot != nil, wake == .restore { wake = .load }
        if let wv = webView {
            if wake == .reload {
                crashed = false
                reloadPage(wv)
            }
            return wv
        }
        let wv = WKWebView(frame: .zero, configuration: Self.makeConfiguration())
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        #if os(macOS)
            wv.allowsMagnification = true
        #endif
        observers = [
            wv.observe(\.estimatedProgress) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
            wv.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
            wv.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
            wv.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
            wv.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
            wv.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } },
        ]
        webView = wv
        switch wake {
        case .restore:
            restoring = true
            wv.interactionState = savedState
        case .reload, .load, .none:
            crashed = false
            if let url, url.absoluteString != "about:blank", !url.absoluteString.isEmpty {
                start(url, in: wv)
            }
        }
        savedState = nil
        return wv
    }

    func load(_ u: URL) {
        url = u
        if let wv = webView { start(u, in: wv) }
    }

    /// 本地文件走 `loadFileURL`，读权限只给 `localRoot`（文件所在目录）；目录外的 / 普通 tab 的 `file:` 不加载。
    private func start(_ u: URL, in wv: WKWebView) {
        if u.isFileURL {
            guard let root = localRoot, CCSidebarRules.isInside(u, root: root.path) else { return }
            wv.loadFileURL(u, allowingReadAccessTo: root)
        } else {
            wv.load(URLRequest(url: u))
        }
    }

    private func reloadPage(_ wv: WKWebView) {
        if localRoot != nil, let u = wv.url ?? url, u.isFileURL { start(u, in: wv) } else { wv.reload() }
    }

    /// 休眠：存下前进后退和网址（`interactionState`）、截一张图，然后销毁网页视图（进程跟着回收）。
    func sleep() {
        guard let wv = webView, !visible else { return }
        savedState = wv.interactionState
        let wid = ObjectIdentifier(wv)
        wv.takeSnapshot(with: nil) { [weak self] img, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let img { self.snapshot = img }
                // 截图期间又被切回来显示了（或者已经换了一个网页视图）就不销毁。
                guard !self.visible, self.webView.map(ObjectIdentifier.init) == wid else { return }
                self.teardown()
            }
        }
    }

    func teardown() {
        observers = []
        guard let wv = webView else { return }
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.removeFromSuperview()
        webView = nil
        loading = false
    }

    private func sync() {
        guard let wv = webView else { return }
        progress = wv.estimatedProgress
        loading = wv.isLoading
        canGoBack = wv.canGoBack
        canGoForward = wv.canGoForward
        let t = wv.title ?? ""
        let changed = wv.url != url || t != title
        if let u = wv.url { url = u }
        title = t
        if changed { onChange?(url, title) }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let u = action.request.url
        switch CCSidebarRules.webNavigation(u, userClicked: action.navigationType == .linkActivated, localRoot: localRoot?.path) {
        case .allow: return .allow
        case .cancel: return .cancel
        case .openExternally:
            if let u { CCSidebarOpen.system(u) }
            return .cancel
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // 下载：第一期一律拒绝，提示用外部浏览器（§2.4）。
        if response.isForMainFrame, !response.canShowMIMEType {
            notice = "这是一个下载链接。第一期不支持在 App 里下载，请用 ⋯ 菜单在外部浏览器打开。"
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        notice = crashed ? notice : nil
        sync()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        restoring = false
        snapshot = nil
        sync()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        restoring = false
        sync()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        restoring = false
        let ns = error as NSError
        if ns.code != NSURLErrorCancelled { notice = "打不开：\(error.localizedDescription)" }
        sync()
    }

    /// 网页进程被系统杀了（§4.3 ⑤）：正显示着就马上重载；没显示就记着，切回来时重载（`ensureWebView`）。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        notice = "页面被系统回收了，已重新加载。"
        if visible {
            reloadPage(webView)
        } else {
            crashed = true
        }
    }

    // MARK: WKUIDelegate

    /// `target=_blank` / `window.open`：不在这个网页视图里开，交给 sidebar 新开一个浏览器 tab。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = navigationAction.request.url,
           CCSidebarRules.webNavigation(u, userClicked: true, localRoot: localRoot?.path) == .allow {
            onOpenInNewTab?(u)
        }
        return nil
    }

    /// 摄像头 / 麦克风：第一期一律拒绝（§2.4）。
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        notice = "这个网页想用摄像头或麦克风，第一期一律拒绝。需要的话请在外部浏览器打开。"
        return .deny
    }
}

/// 交给系统 / 别的浏览器打开。
@MainActor
enum CCSidebarOpen {
    static func system(_ u: URL) {
        #if os(macOS)
            NSWorkspace.shared.open(u)
        #else
            UIApplication.shared.open(u)
        #endif
    }

    #if os(macOS)
        static let chromeID = "com.google.Chrome"

        /// 装了 Chrome 才有「在 Chrome 中打开」。
        static var chromeURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID) }

        static func chrome(_ u: URL) {
            guard let app = chromeURL else { return system(u) }
            NSWorkspace.shared.open([u], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, err in
                if let err { print("[CCSidebar] Chrome 打开失败：\(err.localizedDescription)") }
            }
        }
    #endif
}
#endif
