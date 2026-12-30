#if os(macOS) || os(iOS)
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

// 右侧 sidebar 的外壳（2026-12-14 第一期，设计稿 `docs/sidebar-design.md`）：tab 栏、分隔条、快捷键、链接拦截、
// 启动页、后台任务 tab。四种内容（步骤 / 后台任务 / 文件 / 浏览器）各自的视图在这里和 `CCSidebarContent.swift`。
//
// 布局（并排 / 浮层 / 全屏）不在这里定：`CCRootView.macChatLayout` 按 `CCMacColumns.split` 算好宽度，把
// **同一个** `CCSidebarPanel` 放在同一个位置，只改它的宽度 —— 三种状态之间切换时它不重建，网页不重载（风险 R2）。
// 换掉的是原来的系统 `.inspector`（`CCStepsInspectorHost`，理由见设计 §3.0：不限宽、记宽度、全屏它都做不到）。
//
// ```
//  [≣ 第12轮 ×][⚙ 后台任务 2 ×][📄 x.md ×]        ＋  ⤢  ◨    ← tab 栏，高 52，跟聊天标题栏齐平
//  ─────────────────────────────────────────────
//   当前 tab 的内容
// ```

// MARK: - 面板

struct CCSidebarPanel: View {
    let slot: CCRoomSlot
    let mode: CCMacColumns.SidebarMode
    let device: CCSidebarRules.Device

    @Environment(\.ccRendering) private var rendering
    private var store: CCSidebarStore { .shared }
    private var room: String { slot.name }

    var body: some View {
        let st = store.state(room)
        VStack(spacing: 0) {
            CCSidebarTabBar(slot: slot, state: st, mode: mode, device: device)
            ZStack {
                ForEach(st.tabs) { t in
                    let on = t.id == st.selected
                    content(t, selected: on)
                        .opacity(on ? 1 : 0)
                        .allowsHitTesting(on)
                        .accessibilityHidden(!on)
                        .environment(\.ccRendering, rendering && on)
                        .zIndex(on ? 1 : 0)
                }
            }
            // tab id 只在一个会话里唯一：换会话整块重建，不让两个会话的同号 tab 共用视图状态。
            .id(room)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(CCStepsLook.page)
        #if os(macOS)
        // 窗口藏了标题栏、三栏顶到最上沿，这一栏也一样：tab 栏跟聊天标题栏齐平。
        .ignoresSafeArea(.container, edges: .top)
        #endif
    }

    /// 步骤 / 后台任务 tab 切走只是藏起来（终端滚动位置、展开状态都在）；文件和浏览器 tab 只画选中的那个 ——
    /// 文件查看器的网页视图只留当前显示的一个（§4.3 ③），浏览器的网页视图在池子里，挪回来不重载。
    @ViewBuilder
    private func content(_ t: CCSidebarRules.Tab, selected: Bool) -> some View {
        switch t.kind {
        case let .steps(log):
            CCSidebarStepsTab(slot: slot, tabID: t.id, log: log, sub: t.sub)
        case .tasks:
            CCSidebarTasksView(slot: slot)
        case let .file(id, name, mime):
            if selected { CCSidebarFileView(slot: slot, id: id, name: name, mime: mime) } else { Color.clear }
        case .web:
            if selected { CCSidebarWebView(room: room, tabID: t.id, initialURL: t.url, phone: false) } else { Color.clear }
        case .launcher:
            if selected { CCSidebarLauncher(slot: slot, device: device) } else { Color.clear }
        }
    }
}

// MARK: - tab 栏

private struct CCSidebarTabBar: View {
    let slot: CCRoomSlot
    let state: CCSidebarRules.State
    let mode: CCMacColumns.SidebarMode
    let device: CCSidebarRules.Device

    private var store: CCSidebarStore { .shared }

    var body: some View {
        HStack(spacing: 4) {
            #if os(macOS)
            // 全屏 / 浮层盖住了图标栏，红黄绿浮在这块左上角：给它们让出位置（挤紧后约 60pt，`CCMacWindowControls`）。
            if mode == .fullScreen { Color.clear.frame(width: 64, height: 1) }
            #endif
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(state.tabs) { t in
                            CCSidebarTabChip(slot: slot, tab: t, selected: t.id == state.selected, device: device)
                                .id(t.id)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .onChange(of: state.selected) { _, s in
                    if let s { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(s) } }
                }
            }
            barButton("plus", help: "新 tab（⌘⌥T）") {
                store.update(slot.name) { $0.openLauncher(now: CCSidebarStore.now) }
            }
            barButton(mode == .fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                      help: mode == .fullScreen ? "退出全屏（⌘⌥M / Esc）" : "全屏（⌘⌥M）") {
                store.update(slot.name) { $0.toggleFullScreen(now: CCSidebarStore.now) }
            }
            barButton("sidebar.right", help: "隐藏 sidebar（⌘⇧B）") {
                store.update(slot.name) { $0.toggle(now: CCSidebarStore.now) }
            }
            .padding(.trailing, 6)
        }
        .frame(height: CCSidebarLook.barHeight)
        .background { CCWindowDragArea() }
        .overlay(alignment: .bottom) { Rectangle().fill(CCStepsLook.separator).frame(height: 0.5) }
    }

    private func barButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(CCStepsLook.secondary)
                // 尺寸原来就够（Mac 28 / iPad 44）；补上悬停底色，跟聊天标题栏那几颗（⋯、sidebar 开关）一个样。
                .ccHitArea(CCSidebarLook.hit(device), min: CCSidebarLook.hit(device), hover: true)
        }
        .buttonStyle(.borderless)
        .help(Text(verbatim: help))
        .accessibilityLabel(Text(verbatim: help))
    }
}

enum CCSidebarLook {
    static let barHeight: CGFloat = 52
    /// tab 标题宽度上下限：短名字（「a.md」）也不缩成一粒，长名字中间截断、不把别的 tab 挤出去。
    static let tabTitleMin: CGFloat = 36
    static let tabTitleMax: CGFloat = 170
    /// 点按区域：Mac 28，iPad 44（触屏，§3.2）。
    static func hit(_ d: CCSidebarRules.Device) -> CGFloat { d == .mac ? 28 : 44 }
}

/// 一个 tab：图标 ＋ 标题 ＋ ×。单击选中；右键 / 长按：复制步骤、在默认浏览器打开、关闭。
/// 12-14 22:55 起没有预览 tab（不斜体、不原位替换、不用「固定」），每个 tab 都是普通 tab。
/// 标题宽度有上下限（`CCSidebarLook.tabTitleMin/Max`），太长中间截断；tab 多了 tab 栏横向滚动。
/// × 在 Mac 上平时压淡、悬停或选中才实；iPad 一直显示（点按区域 44pt）。
private struct CCSidebarTabChip: View {
    let slot: CCRoomSlot
    let tab: CCSidebarRules.Tab
    let selected: Bool
    let device: CCSidebarRules.Device
    @State private var hover = false

    private var store: CCSidebarStore { .shared }
    private var room: String { slot.name }

    var body: some View {
        let info = CCSidebarTabInfo.of(tab, slot: slot)
        HStack(spacing: 5) {
            if let d = info.dot {
                CCTurnDot(dot: d, size: 7).frame(width: 14, height: 14)
            } else if info.spinning {
                ProgressView().controlSize(.mini).frame(width: 14, height: 14)
            } else {
                Image(systemName: info.icon)
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? CCStepsLook.accent : CCStepsLook.secondary)
                    .frame(width: 14)
            }
            Text(verbatim: info.title)
                .font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? CCStepsLook.primary : CCStepsLook.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: CCSidebarLook.tabTitleMin, maxWidth: CCSidebarLook.tabTitleMax, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Button {
                store.update(room) { $0.close(tab.id, now: CCSidebarStore.now) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(CCStepsLook.secondary)
                    .frame(width: device == .mac ? 16 : 30, height: device == .mac ? 16 : 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(device != .mac || hover || selected ? 1 : 0.25)
            .help(Text(verbatim: "关闭 tab（⌘W）"))
            .accessibilityLabel(Text(verbatim: "关闭 \(info.title)"))
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(selected ? CCStepsLook.group : (hover ? CCStepsLook.group.opacity(0.5) : Color.clear)))
        .contentShape(Rectangle())
        .onTapGesture { store.update(room) { $0.select(tab.id, now: CCSidebarStore.now) } }
        .onHover { hover = $0 }
        .contextMenu {
            if case let .steps(log) = tab.kind {
                Button { CCStepsLook.copy(slot.botStatus.records[log]?.copyText(sub: tab.sub) ?? "") } label: {
                    Label { Text(verbatim: "复制当前子助手的全部步骤") } icon: { Image(systemName: "doc.on.doc") }
                }
            }
            if tab.isWeb, let u = URL(string: tab.url) {
                Button { CCSidebarOpen.system(u) } label: {
                    Label { Text(verbatim: "在默认浏览器打开") } icon: { Image(systemName: "safari") }
                }
            }
            Button(role: .destructive) { store.update(room) { $0.close(tab.id, now: CCSidebarStore.now) } } label: {
                Label { Text(verbatim: "关闭") } icon: { Image(systemName: "xmark") }
            }
        }
        .help(Text(verbatim: info.help))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// tab 上的图标和字（步骤 / 后台任务按实时数据算）。
@MainActor
enum CCSidebarTabInfo {
    /// `dot`：步骤 tab 画状态点代替图标（在跑蓝点呼吸 / 完成绿 / 出错红 / 被打断橘）；`help`：悬停提示（步骤 tab 带完整标题和开始时刻）。
    static func of(_ t: CCSidebarRules.Tab, slot: CCRoomSlot)
        -> (icon: String, title: String, spinning: Bool, dot: CCStepsTabs.Dot?, help: String) {
        let status = slot.botStatus
        switch t.kind {
        case let .steps(log):
            // 标题＝这一轮在干什么（12-14 晚起，原来「第 N 轮 · 9 步」），tab 窄，比页面标题更短（约 9 个汉字）。
            let short = CCTurnHeading(slot: slot, log: log, columns: CCTurnTitle.tabColumns)
            let full = CCTurnHeading(slot: slot, log: log)
            return ("list.bullet.rectangle", short.title, false, short.dot, full.a11y)
        case .tasks:
            let title = CCSidebarRules.tasksTitle(running: CCSidebarTasks.groups(status).runningCount)
            return ("square.stack.3d.up", title, false, nil, title)
        case let .file(_, name, mime):
            return (CCAttachRules.fileSymbol(name: name, mime: mime), name, false, nil, name)
        case .web:
            let title = CCSidebarRules.webTitle(t.title, url: t.url)
            return ("globe", title, false, nil, title)
        case .launcher:
            return ("plus", "新 tab", false, nil, "新 tab")
        }
    }
}

// MARK: - 分隔条

/// sidebar 左沿：Mac 6pt 宽的拖把（悬停换左右箭头光标），iPad 热区放宽到 20pt（§3.2），都只画一条细线。
/// 拖动：起点宽度 ＋ 往左拖了多少，夹到 [320, 聊天页宽 − 360]（`CCMacColumns.clampSidebarDrag`），没有上限。
/// 读屏：可调（左右各 40pt）。照会话列表那个拖把（`CCRootView.macListResizeHandle`）写：全局坐标算位移，不抖。
struct CCSidebarSplitHandle: View {
    /// 现在画多宽
    let current: Double
    /// 聊天 ＋ sidebar 那块多宽
    let page: Double
    let device: CCSidebarRules.Device
    let onChange: (Double) -> Void
    @State private var base: Double?

    var body: some View {
        let hot: CGFloat = device == .mac ? 6 : 20
        ZStack {
            Rectangle().fill(CCStepsLook.separator).frame(width: 0.5)
            Color.clear.frame(width: hot).contentShape(Rectangle())
        }
        .frame(width: hot)
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let b = base ?? current
                    if base == nil { base = current }
                    onChange(CCMacColumns.clampSidebarDrag(b - Double(v.translation.width), page: page))
                }
                .onEnded { _ in base = nil }
        )
        #if os(macOS)
        .onHover { inside in
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        #endif
        .offset(x: -hot / 2)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "sidebar 宽度"))
        .accessibilityValue(Text(verbatim: "\(Int(current)) 点"))
        .accessibilityAdjustableAction { dir in
            let step = CCMacColumns.sidebarA11yStep
            switch dir {
            case .increment: onChange(CCMacColumns.clampSidebarDrag(current + step, page: page))
            case .decrement: onChange(CCMacColumns.clampSidebarDrag(current - step, page: page))
            @unknown default: break
            }
        }
    }
}

// MARK: - 快捷键（界面里的那几个）

/// 藏起来的按钮挂快捷键。Mac 上主要的键在菜单里（`CCSidebarMenuCommands`，菜单栏是 Mac App 的 API），
/// 这里只补 **⌘\（别名）和 Esc**；iPad 没有我们的菜单，全部挂这里（外接键盘）。
/// 只在「此刻有事可做」时挂上（`CCSidebarRules.effect` 不是 nil），免得 sidebar 关着时吃掉 Esc。
struct CCSidebarKeyCatcher: View {
    let room: String
    let overlay: Bool
    /// 菜单里已经有的键也挂（iPad）
    let allKeys: Bool

    private var store: CCSidebarStore { .shared }

    var body: some View {
        let ctx = store.keyContext(room: room, overlay: overlay)
        ZStack {
            ForEach(Array(CCSidebarRules.bindings.enumerated()), id: \.offset) { _, b in
                let s = b.0
                let a = b.1
                if allKeys || s.key == "\\" || s.key == "esc",
                   let e = CCSidebarRules.effect(a, ctx), e != .closeWindow {
                    Button("") { store.perform(e, room: room) }
                        .keyboardShortcut(Self.equivalent(s), modifiers: Self.modifiers(s))
                }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    static func equivalent(_ s: CCSidebarRules.Shortcut) -> KeyEquivalent {
        switch s.key {
        case "esc": .escape
        case "tab": .tab
        default: KeyEquivalent(Character(s.key))
        }
    }

    static func modifiers(_ s: CCSidebarRules.Shortcut) -> EventModifiers {
        var m: EventModifiers = []
        if s.command { m.insert(.command) }
        if s.shift { m.insert(.shift) }
        if s.option { m.insert(.option) }
        if s.control { m.insert(.control) }
        return m
    }
}

// MARK: - 聊天标题栏上的开关

/// sidebar 关着时在聊天标题栏最右（⋯ 的右边）：`sidebar.right`。有子助手在跑时挂蓝色数字角标（跟步骤图标同一个样式），
/// 点角标直接开后台任务 tab。sidebar 开着时这颗挪到 tab 栏最右（`CCSidebarTabBar`）。
struct CCSidebarToggleButton: View {
    let slot: CCRoomSlot

    private var store: CCSidebarStore { .shared }

    var body: some View {
        let running = CCSidebarTasks.groups(slot.botStatus).subsRunning.count
        Button {
            store.update(slot.name) { $0.toggle(now: CCSidebarStore.now) }
        } label: {
            Image(systemName: "sidebar.right")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(CCStepsLook.secondary)
                .ccHitArea(CCHitRules.Header.layout, hover: true)
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: "显示 sidebar（⌘⇧B）"))
        .accessibilityLabel(Text(verbatim: running > 0 ? "显示 sidebar，\(running) 个子助手在跑" : "显示 sidebar"))
        .overlay(alignment: .topTrailing) {
            if running > 0 {
                Button {
                    store.update(slot.name) { $0.open(.tasks, title: "后台任务", now: CCSidebarStore.now) }
                } label: {
                    Text(verbatim: running > 9 ? "9+" : "\(running)")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3.5)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Capsule().fill(CCStepsLook.blue))
                }
                .buttonStyle(.plain)
                .offset(x: 8, y: -6)
                .help(Text(verbatim: "\(running) 个子助手在跑 · 打开后台任务"))
            }
        }
    }
}

// MARK: - 聊天里点链接 / 附件 / 步骤图标

@MainActor
enum CCSidebarLinks {
    /// 根上挂的 `OpenURLAction`：聊天气泡 markdown 里的链接也走它（Apple 文档：Text 里的链接用环境里的 openURL）。
    /// `phone`：iPhone 推入浏览器单页。
    static func action(room: String, device: CCSidebarRules.Device, phone: ((URL) -> Void)? = nil) -> OpenURLAction {
        OpenURLAction { url in
            if let w = CCSidebarRules.parseWarnURL(url) {
                CCSidebarStore.shared.pendingLink = .init(room: room, url: w.url, realHost: w.host, device: device)
                return .handled
            }
            switch route(url, room: room, device: device, phone: phone) {
            case .sidebarTab, .phonePage: return .handled
            case .ignore: return .discarded
            default: return .systemAction
            }
        }
    }

    /// 按规则走：开 sidebar 浏览器 tab / 推 iPhone 浏览器单页，返回实际走了哪条（`.system` 由调用方交给系统）。
    @discardableResult
    static func route(_ url: URL, room: String, device: CCSidebarRules.Device,
                      phone: ((URL) -> Void)?) -> CCSidebarRules.Dest {
        #if os(macOS)
            let cmd = NSEvent.modifierFlags.contains(.command)
        #else
            let cmd = false
        #endif
        let dest = CCSidebarRules.routeLink(url, device: device, commandKey: cmd)
        switch dest {
        case .sidebarTab:
            CCSidebarStore.shared.openURL(room, url)
        case .phonePage:
            guard let phone else { return .system }
            phone(url)
        default:
            break
        }
        return dest
    }

    /// 附件分类（界面层：补上 UTType 判 md / json / 代码 / html）。
    static func fileClass(_ m: CCAttachMeta) -> CCSidebarRules.FileClass {
        let img = m.isImage && (m.mime.isEmpty || m.mime.lowercased().hasPrefix("image/"))
        return CCSidebarRules.fileClass(name: m.name, mime: m.mime, isImage: img,
                                        viewerKind: CCFileViewerRules.kind(name: m.name, mime: m.mime) != .quickLook)
    }

    /// Mac / iPad 点附件：归 sidebar 的开 tab（没开过就新开、开过就聚焦），返回 true；不归的（iOS Office 等）返回 false，卡片走老路。
    /// Mac 上按着 ⌥ 点 ⇒ 原位换掉当前 tab、不新开（iPad 不看修饰键）。
    static func openAttachment(room: String, device: CCSidebarRules.Device) -> (CCAttachMeta) -> Bool {
        { meta in
            guard CCSidebarRules.routeFile(fileClass(meta), device: device) == .sidebarTab else { return false }
            #if os(macOS)
                let option = device == .mac && NSEvent.modifierFlags.contains(.option)
            #else
                let option = false
            #endif
            CCSidebarStore.shared.openAttachment(room, meta, replaceCurrent: option)
            return true
        }
    }
}

/// 宽屏（Mac / iPad）根上那几样：点步骤 / 附件 / 链接的去向、冒充域名确认框、快捷键。
struct CCSidebarWiring: ViewModifier {
    let room: String
    let device: CCSidebarRules.Device
    let overlay: Bool

    func body(content: Content) -> some View {
        let room = room
        content
            .environment(\.ccSidebarDevice, device)
            .environment(\.ccOpenSteps, { CCSidebarStore.shared.openSteps(room, $0) })
            .environment(\.ccOpenAttachment, CCSidebarLinks.openAttachment(room: room, device: device))
            .environment(\.ccOpenLocalPage, { CCSidebarStore.shared.openLocalPage(room, $0) })
            .environment(\.openURL, CCSidebarLinks.action(room: room, device: device))
            .modifier(CCSidebarLinkConfirm())
            .background { CCSidebarKeyCatcher(room: room, overlay: overlay, allKeys: device == .pad) }
    }
}

/// 链接文字冒充域名时，打开前确认一次（§6 ③）。
struct CCSidebarLinkConfirm: ViewModifier {
    var phone: ((URL) -> Void)? = nil
    private var store: CCSidebarStore { .shared }

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: "链接实际要去：\(store.pendingLink?.realHost ?? "")"),
            isPresented: Binding(get: { store.pendingLink != nil }, set: { if !$0 { store.pendingLink = nil } }),
            presenting: store.pendingLink
        ) { p in
            Button(role: .cancel) { store.pendingLink = nil } label: { Text(verbatim: "取消") }
            Button {
                store.pendingLink = nil
                // 确认框里没有环境 openURL 可交还：要交给系统的自己开。
                if CCSidebarLinks.route(p.url, room: p.room, device: p.device, phone: phone) == .system {
                    CCSidebarOpen.system(p.url)
                }
            } label: { Text(verbatim: "仍然打开") }
        } message: { p in
            Text(verbatim: "这条消息里的链接文字看起来是另一个网址，实际要打开的是 \(p.realHost)。确认是你要去的地方再打开。")
        }
    }
}

// MARK: - 步骤 tab

/// 现在的步骤页原样搬进来（信息条、子助手那排小 tab、终端、「↓ N 条新步骤」）；标题挪到 tab 上，
/// 「复制当前 tab」放进 tab 的右键菜单和内容区右上角一颗小按钮，✕ 交给 tab 的 × 和 sidebar 开关（设计 §2.1）。
/// 选中哪个子助手记在 sidebar 状态里（切 tab 回来还在）。
private struct CCSidebarStepsTab: View {
    let slot: CCRoomSlot
    let tabID: Int
    let log: String
    let sub: String

    private var store: CCSidebarStore { .shared }

    var body: some View {
        let room = slot.name
        let binding = Binding<String>(
            get: { store.state(room).tabs.first { $0.id == tabID }?.sub ?? "" },
            set: { v in store.update(room) { $0.setSub(tabID, v) } }
        )
        // 顶上一行：状态点 ＋ 这一轮在干什么 ＋ 开始时刻 ＋ 复制（12-14 晚起；原来复制键浮在信息卡片右上角，标题只在 tab 上写「第 N 轮 · 9 步」）。
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                CCTurnTitleLine(heading: CCTurnHeading(slot: slot, log: log))
                Button {
                    CCStepsLook.copy(slot.botStatus.records[log]?.copyText(sub: binding.wrappedValue) ?? "")
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CCStepsLook.tertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(Text(verbatim: "复制当前子助手的全部步骤"))
                .accessibilityLabel(Text(verbatim: "复制当前子助手的全部步骤"))
            }
            .padding(.leading, CCStepsPage.inset)
            .padding(.trailing, CCStepsPage.inset - 4)
            .padding(.top, 10)
            CCStepsPage(slot: slot, route: CCStepsRoute(log: log, sub: sub, title: "这一轮"), tab: binding)
        }
        .background(CCStepsLook.page)
    }
}

// MARK: - 后台任务 tab

@MainActor
enum CCSidebarTasks {
    static func groups(_ s: CCBotStatus) -> CCSidebarRules.TaskGroups {
        let snap = s.snap?.tasks.map { CCSidebarRules.TaskItem(tu: $0.tu ?? $0.id, sub: $0.sub, st: $0.st) }
        let hist = s.jobsInOrder.map { CCSidebarRules.TaskItem(tu: $0.tu ?? $0.id, sub: $0.sub, st: $0.st) }
        return CCSidebarRules.taskGroups(snapshot: snap, history: hist)
    }

    /// 派它的那一轮（本机有的才算）。
    static func spawnLog(_ s: CCBotStatus, tu: String) -> String? {
        let recs = s.records.values
            .sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
            .map { (log: $0.log, subs: $0.spawns.map(\.sub)) }
        return CCSidebarRules.spawnLog(tu: tu, records: recs)
    }

    static func openLog(_ s: CCBotStatus, job: CCBotStatus.Job) -> String? {
        CCSidebarRules.openLog(local: spawnLog(s, tu: job.tu ?? job.id), server: job.log)
    }

    /// 打开派它的那一轮的步骤 tab，并直接选中这个子助手。本机没有那一轮就边开边拉。
    static func open(_ slot: CCRoomSlot, job: CCBotStatus.Job) -> Bool {
        let tu = job.tu ?? job.id
        guard let log = openLog(slot.botStatus, job: job) else { return false }
        if spawnLog(slot.botStatus, tu: tu) == nil {
            Task { @MainActor in await slot.botStatus.adopt(job, log: log) }
        }
        CCSidebarStore.shared.openSteps(slot.name, CCStepsRoute(log: log, sub: tu, title: "这一轮"))
        return true
    }
}

/// 这个会话正在跑的子助手和后台命令（分两组，协议 `subs` / `bg` 本来就分开），跑完的折起来（照 Antigravity「See all」）。
/// 点一行 ⇒ 派它的那一轮的步骤 tab ＋ 选中它。第一期没有停止按钮（服务端没有接口，Q9 放第三期）。
struct CCSidebarTasksView: View {
    let slot: CCRoomSlot
    var compact = false
    @State private var showDone = false

    private var status: CCBotStatus { slot.botStatus }

    var body: some View {
        let g = CCSidebarTasks.groups(status)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                section("子助手 · \(g.subsRunning.count) 在跑", g.subsRunning)
                section("后台命令 · \(g.bgRunning.count) 在跑", g.bgRunning)
                section("在等人点名 · \(g.waiting.count)", g.waiting)
                if !g.done.isEmpty, !compact {
                    Button { withAnimation(.easeOut(duration: 0.15)) { showDone.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: "已完成（\(g.done.count)）")
                            Image(systemName: showDone ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(CCStepsLook.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showDone { rows(g.done) }
                }
                if g.runningCount == 0, g.waiting.isEmpty, g.done.isEmpty {
                    Text(verbatim: "这个会话现在没有后台任务。bot 派出子助手或者跑后台命令时，会列在这里。")
                        .font(.system(size: 13))
                        .foregroundStyle(CCStepsLook.tertiary)
                        .padding(.top, 20)
                }
            }
            .padding(compact ? 0 : CCStepsPage.inset)
        }
        .scrollDisabled(compact)
    }

    @ViewBuilder
    private func section(_ name: String, _ tus: [String]) -> some View {
        if !tus.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CCStepsLook.secondary)
                rows(tus)
            }
        }
    }

    private func rows(_ tus: [String]) -> some View {
        VStack(spacing: 0) {
            ForEach(tus, id: \.self) { tu in
                if let job = status.jobsByTu[tu] ?? status.snap?.tasks.first(where: { ($0.tu ?? $0.id) == tu }) {
                    CCSidebarTaskRow(slot: slot, job: job, now: status.snap?.tasks.first { ($0.tu ?? $0.id) == tu }?.st)
                    if tu != tus.last { Rectangle().fill(CCStepsLook.separator).frame(height: 0.5).padding(.leading, 26) }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CCStepsLook.group))
    }
}

private struct CCSidebarTaskRow: View {
    let slot: CCRoomSlot
    let job: CCBotStatus.Job
    /// 此刻快照里它的状态；快照里没有它 ⇒ nil（记着的「在跑」「在等」都不能信）
    let now: String?
    @State private var missing = false

    private var running: Bool { now == "running" }
    private var waiting: Bool { now == "waiting" }

    var body: some View {
        let canOpen = job.sub && CCSidebarTasks.openLog(slot.botStatus, job: job) != nil
        Button {
            if !canOpen || !CCSidebarTasks.open(slot, job: job) { missing = true }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                CCStepsDot(color: color, hollow: waiting).frame(width: 7, height: 7).padding(.top, 5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: job.what.isEmpty ? (job.kind.isEmpty ? "子助手" : job.kind) : job.what)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(CCStepsLook.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(verbatim: CCTurnSteps.durationText(job.sec))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(CCStepsLook.secondary)
                    }
                    Text(verbatim: meta)
                        .font(.system(size: 11))
                        .foregroundStyle(CCStepsLook.secondary)
                        .lineLimit(1)
                    let last = (job.last?.isEmpty == false ? job.last : nil) ?? job.act
                    if !last.isEmpty {
                        Text(verbatim: "⎿ " + last)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(CCStepsLook.tertiary)
                            .lineLimit(1)
                    }
                    if missing && !canOpen {
                        Text(verbatim: "这一轮的步骤不在本机")
                            .font(.system(size: 11))
                            .foregroundStyle(CCStepsLook.tertiary)
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(canOpen ? CCStepsLook.tertiary : CCStepsLook.separator)
                    .padding(.top, 3)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: canOpen ? "打开派它的那一轮的步骤" : "这一轮的步骤不在本机"))
    }

    private var meta: String {
        var p: [String] = []
        if !job.kind.isEmpty { p.append(job.kind) }
        if let n = job.n { p.append("\(n) 步") }
        if job.bg == true { p.append("后台") }
        if waiting {
            p.append("在等")
        } else if !running {
            switch job.st {
            case "completed": p.append("完成")
            case "failed": p.append("出错")
            case "running", "waiting": p.append("状态不明")
            default: p.append(job.st)
            }
        }
        return p.joined(separator: " · ")
    }

    private var color: Color {
        if running { return CCStepsLook.blue }
        if waiting { return CCStepsLook.waiting }
        switch job.st {
        case "completed": return CCStepsLook.green
        case "failed": return CCStepsLook.red
        default: return CCStepsLook.tertiary
        }
    }
}

// MARK: - 启动页（「＋」）

/// 地址栏（网址 / Google 搜索）＋ 四个入口（后台任务、打开文件…、浏览器、步骤）＋ 下面直接列正在跑的后台任务（截图那样）。
/// 选了哪一项就原位换成那个 tab（`replaceLauncher`）。
private struct CCSidebarLauncher: View {
    let slot: CCRoomSlot
    let device: CCSidebarRules.Device
    @State private var field = ""
    @State private var showFiles = false
    @State private var showSteps = false
    @State private var importing = false
    @FocusState private var focused: Bool

    private var store: CCSidebarStore { .shared }
    private var room: String { slot.name }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(CCStepsLook.tertiary)
                    TextField(text: $field) { Text(verbatim: "搜索或输入网址") }
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .focused($focused)
                        .onSubmit(go)
                        #if os(iOS)
                        .keyboardType(.webSearch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CCStepsLook.group))
                .padding(.bottom, 8)

                row("square.stack.3d.up", "后台任务") {
                    store.update(room) { $0.replaceLauncher(with: .tasks, title: "后台任务", now: CCSidebarStore.now) }
                }
                row("doc", "打开文件…", chevron: showFiles ? "chevron.up" : "chevron.down") { showFiles.toggle() }
                if showFiles { files }
                row("globe", "浏览器") {
                    let id = store.update(room) { $0.replaceLauncher(with: .web, title: "新 tab", url: "", now: CCSidebarStore.now) }
                    store.focusAddress = id
                }
                row("list.bullet.rectangle", "步骤", chevron: showSteps ? "chevron.up" : "chevron.down") { showSteps.toggle() }
                if showSteps { turns }

                let g = CCSidebarTasks.groups(slot.botStatus)
                if g.runningCount > 0 || !g.waiting.isEmpty {
                    Rectangle().fill(CCStepsLook.separator).frame(height: 0.5).padding(.vertical, 8)
                    CCSidebarTasksView(slot: slot, compact: true)
                }
            }
            .padding(CCStepsPage.inset)
        }
        .onAppear { focused = device == .mac }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            if case let .success(u) = result { store.openLocalFile(room, picked: u) }
        }
    }

    private func go() {
        guard let u = CCSidebarRules.addressURL(field) else { return }
        store.update(room) {
            $0.replaceLauncher(with: .web, title: CCSidebarRules.webTitle("", url: u.absoluteString),
                               url: u.absoluteString, now: CCSidebarStore.now)
        }
    }

    private func row(_ icon: String, _ title: String, chevron: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(CCStepsLook.accent)
                Text(verbatim: title).foregroundStyle(CCStepsLook.primary)
                Spacer(minLength: 0)
                if let chevron { Image(systemName: chevron).font(.system(size: 10, weight: .semibold)).foregroundStyle(CCStepsLook.tertiary) }
            }
            .font(.system(size: 14))
            .padding(.horizontal, 8)
            .frame(height: device == .mac ? 32 : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 本会话收到 / 发出的附件（新的在前）＋「从本机选…」（只看不发）。
    private var files: some View {
        let metas = Self.sessionAttachments(room)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(metas.prefix(30)) { m in
                Button {
                    store.remember(room, m)
                    store.update(room) {
                        $0.replaceLauncher(with: .file(id: m.id, name: m.name, mime: m.mime), title: m.name, now: CCSidebarStore.now)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: m.isImage ? "photo" : CCAttachRules.fileSymbol(name: m.name, mime: m.mime))
                            .frame(width: 18).foregroundStyle(CCStepsLook.secondary)
                        Text(verbatim: m.name).lineLimit(1).truncationMode(.middle).foregroundStyle(CCStepsLook.primary)
                        Spacer(minLength: 0)
                        if m.size > 0 { Text(verbatim: CCAttachRules.byteLabel(m.size)).foregroundStyle(CCStepsLook.tertiary) }
                    }
                    .font(.system(size: 12))
                    .padding(.leading, 36).padding(.trailing, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if metas.isEmpty {
                Text(verbatim: "这个会话还没有收发过文件").font(.system(size: 12)).foregroundStyle(CCStepsLook.tertiary)
                    .padding(.leading, 36).frame(height: 28)
            }
            Button { importing = true } label: {
                Label { Text(verbatim: "从本机选…") } icon: { Image(systemName: "folder") }
                    .font(.system(size: 12))
                    .foregroundStyle(CCStepsLook.link)
                    .padding(.leading, 36)
                    .frame(height: 28)
            }
            .buttonStyle(.plain)
        }
    }

    /// 最近 20 轮（调过工具的），点一行开那一轮。
    private var turns: some View {
        let refs = Array(slot.botStatus.turnRefs.filter { $0.tools > 0 }.suffix(20).reversed())
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(refs, id: \.log) { r in
                Button {
                    store.update(room) { $0.replaceLauncher(with: .steps(log: r.log), title: "这一轮", now: CCSidebarStore.now) }
                } label: {
                    HStack(spacing: 8) {
                        Text(verbatim: r.start.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                            .foregroundStyle(CCStepsLook.secondary)
                        Text(verbatim: CCTurnSteps.entryLabel(tools: r.tools, duration: r.duration)).foregroundStyle(CCStepsLook.primary)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 12))
                    .padding(.leading, 36)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if refs.isEmpty {
                Text(verbatim: "最近没有调过工具的轮次").font(.system(size: 12)).foregroundStyle(CCStepsLook.tertiary)
                    .padding(.leading, 36).frame(height: 28)
            }
        }
    }

    static func sessionAttachments(_ room: String) -> [CCAttachMeta] {
        var seen = Set<String>()
        var out: [CCAttachMeta] = []
        // 新聊天页：附件在仓库里（每行自己的字段）
        if CCChatPipeline.enabled, let store = CCChatFeed.store(room: room) {
            for id in store.ids.reversed() {
                for m in store.item(id)?.atts ?? [] where !seen.contains(m.id) {
                    seen.insert(m.id)
                    out.append(m)
                }
            }
        }
        for l in CCChatHistory.shared.lines(room: room).reversed() {
            for m in l.atts ?? [] where !seen.contains(m.id) {
                seen.insert(m.id)
                out.append(m)
            }
        }
        return out
    }
}
#endif
