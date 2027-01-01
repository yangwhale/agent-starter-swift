#if os(iOS)
    import A2UICore
    import A2UISwiftUI
    import BasicCatalogSwiftUI
    import SwiftUI

    /// 看图 / 看表格的界面跟着手机横竖转，App 其余部分照旧锁竖屏（Chris 12-29 22:18）。
    ///
    /// iPhone 整个 App 只声明了竖屏（`UISupportedInterfaceOrientations`）。不去放开系统旋转：场景一转，底下的聊天页也会按横屏
    /// 重排（Pro Max 横过来还会切成宽屏布局），看图界面跟着被拆掉。这里只听设备方向，把自己这一层内容转 90°、宽高对调。
    /// 控制中心锁了方向时系统不报方向变化，就不转。iPad 本来就支持横屏，这里什么都不做。
    struct CCRotating<Content: View>: UIViewControllerRepresentable {
        /// 参数是转过以后四边要让开的距离（刘海 / 灵动岛、底部横条）。
        @ViewBuilder let content: (EdgeInsets) -> Content

        func makeUIViewController(context _: Context) -> CCRotatingController { CCRotatingController() }

        func updateUIViewController(_ vc: CCRotatingController, context: Context) {
            let env = context.environment
            let content = content
            vc.make = { AnyView(content($0).environment(\.self, env)) }
        }
    }

    final class CCRotatingController: UIViewController {
        var make: ((EdgeInsets) -> AnyView)? { didSet { refresh() } }

        private let host = UIHostingController(rootView: AnyView(EmptyView()))
        private var quarter = 0   // 1 ＝ 顺时针转 90°，-1 ＝ 逆时针
        private var insets = EdgeInsets()

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            addChild(host)
            view.addSubview(host.view)
            host.didMove(toParent: self)
            guard UIDevice.current.userInterfaceIdiom == .phone else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(turned), name: UIDevice.orientationDidChangeNotification, object: nil)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard UIDevice.current.userInterfaceIdiom == .phone else { return }
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            if let q = Self.quarter(UIDevice.current.orientation) { quarter = q }   // 横着拿时打开，直接就是横的
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            guard UIDevice.current.userInterfaceIdiom == .phone else { return }
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            place()
        }

        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            place()
        }

        /// 平放、朝下、不知道 ⇒ nil（保持原样）。
        private static func quarter(_ o: UIDeviceOrientation) -> Int? {
            switch o {
            case .landscapeLeft: 1      // 手机顶边朝左：内容顺时针转
            case .landscapeRight: -1
            case .portrait: 0
            default: nil
            }
        }

        @objc private func turned() {
            guard let q = Self.quarter(UIDevice.current.orientation), q != quarter else { return }
            quarter = q
            CCDiagLog.log("CCZoom", "看图方向 → \(q == 0 ? "竖" : q > 0 ? "横（顶边朝左）" : "横（顶边朝右）")")
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut]) {
                self.place()
                self.host.view.layoutIfNeeded()
            }
        }

        private func place() {
            let s = view.bounds.size
            guard s.width > 1, s.height > 1 else { return }
            host.view.bounds = CGRect(origin: .zero, size: quarter == 0 ? s : CGSize(width: s.height, height: s.width))
            host.view.center = CGPoint(x: s.width / 2, y: s.height / 2)
            host.view.transform = CGAffineTransform(rotationAngle: CGFloat(quarter) * .pi / 2)
            let a = view.window?.safeAreaInsets ?? view.safeAreaInsets
            // 顺时针转：内容的左边是手机顶边、上边是手机右边
            let next = switch quarter {
            case 1: EdgeInsets(top: a.right, leading: a.top, bottom: a.left, trailing: a.bottom)
            case -1: EdgeInsets(top: a.left, leading: a.bottom, bottom: a.right, trailing: a.top)
            default: EdgeInsets(top: a.top, leading: a.left, bottom: a.bottom, trailing: a.right)
            }
            if next != insets {
                insets = next
                refresh()
            }
        }

        private func refresh() {
            guard let make else { return }
            host.rootView = make(insets)
        }
    }

    /// iPhone / iPad 上投屏卡「放大看」：全屏打开动态讲课画板（自动跟播 / 手动翻页 / 缩放 / 表格全量）。
    enum CCPhoneProjector {
        /// 服务端 `show` 模板里「放大看」的内容节点（`docs/a2ui-app-handoff.md` §13.1）。
        static func open(_ content: Node, environment: EnvironmentValues) -> Bool {
            guard content.id == "z_col", let top = topController() else { return false }
            if let slot = environment.ccA2UISlot,
               let sid = environment.ccA2UISurfaceID,
               let model = CCLectureStageView.makeModel(slot: slot, surfaceID: sid, fallbackNode: content) {
                return presentStage(model, fallbackNode: content, environment: environment, over: top)
            }
            let box = Box()
            let host = UIHostingController(rootView: CCPhoneProjectorView(content: content, environment: environment) { box.vc?.dismiss(animated: true) })
            box.vc = host
            host.modalPresentationStyle = .fullScreen
            top.present(host, animated: true)
            return true
        }

        @discardableResult
        static func openStage(
            slot: CCRoomSlot,
            surfaceID: String?,
            lineID: String? = nil,
            fallbackFileID: String? = nil,
            fallbackTitle: String? = nil,
            environment: EnvironmentValues
        ) -> Bool {
            guard let top = topController(),
                  let model = CCLectureStageView.makeModel(
                      slot: slot, surfaceID: surfaceID, lineID: lineID,
                      fallbackFileID: fallbackFileID, fallbackTitle: fallbackTitle
                  ) else { return false }
            return presentStage(model, fallbackNode: nil, environment: environment, over: top)
        }

        @discardableResult
        static func openRoomStage(slot: CCRoomSlot, environment: EnvironmentValues) -> Bool {
            guard let top = topController() else { return false }
            let model = CCLectureStageView.makeRoomModel(slot: slot)
            return presentStage(model, fallbackNode: nil, environment: environment, over: top)
        }

        private static weak var activeHost: UIHostingController<AnyView>?

        private static func presentStage(
            _ model: CCLectureStageModel,
            fallbackNode: Node?,
            environment: EnvironmentValues,
            over top: UIViewController
        ) -> Bool {
            if let existing = activeHost, !existing.isBeingDismissed, existing.presentingViewController != nil {
                existing.rootView = makeStageRoot(model, fallbackNode: fallbackNode, environment: environment) {
                    existing.dismiss(animated: true)
                    if activeHost === existing { activeHost = nil }
                }
                return true
            }
            let box = Box()
            let root = makeStageRoot(model, fallbackNode: fallbackNode, environment: environment) {
                box.vc?.dismiss(animated: true)
                if activeHost === box.vc { activeHost = nil }
            }
            let host = UIHostingController(rootView: root)
            box.vc = host
            activeHost = host
            host.modalPresentationStyle = .fullScreen
            host.view.backgroundColor = .black
            top.present(host, animated: true)
            return true
        }

        private static func makeStageRoot(
            _ model: CCLectureStageModel,
            fallbackNode: Node?,
            environment: EnvironmentValues,
            onClose: @escaping () -> Void
        ) -> AnyView {
            AnyView(
                CCRotating { insets in
                    CCLectureStageView(model: model, fallbackNode: fallbackNode, safeInsets: insets, onClose: onClose)
                        .id(ObjectIdentifier(model))
                        .environment(\.self, environment)
                }
                .ignoresSafeArea()
                .background(Color.black.ignoresSafeArea())
            )
        }

        private final class Box { weak var vc: UIViewController? }

        private static func topController() -> UIViewController? {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            var vc = (scene?.keyWindow ?? scene?.windows.first)?.rootViewController
            while let p = vc?.presentedViewController, !p.isBeingDismissed { vc = p }
            return vc
        }
    }

    private struct CCPhoneProjectorView: View {
        let content: Node
        let environment: EnvironmentValues
        let close: () -> Void

        private var children: [Node] { content.children(for: "children") }
        private var title: String {
            (children.first { $0.id == "z_title" }?.string(for: "text") ?? "").replacingOccurrences(of: "**", with: "")
        }

        private func file(_ type: String) -> String? {
            children.lazy.filter { $0.type == type }.compactMap { CCA2UICatalogs.fileID($0.string(for: "url")) }.first
        }

        var body: some View {
            if let id = file("Image") {
                CCFileMediaView(id: id, large: true) { url in
                    CCAttachViewer(item: CCAttachViewerItem(url: url, name: url.lastPathComponent, thumbOnly: false), title: title, onClose: close)
                }
                .environment(\.ccA2UISlot, environment.ccA2UISlot)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
                .overlay(alignment: .topLeading) {
                    // 图还没取到时也要能关
                    if environment.ccA2UISlot.flatMap({ CCFileStore.shared.fullURL(room: $0.name, id: id) }) == nil {
                        closeButton.foregroundStyle(.white).padding(8)
                    }
                }
            } else {
                CCRotating { insets in
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            closeButton
                            Text(verbatim: title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 44)
                        if let id = file("Video") {
                            CCFileMediaView(id: id, large: true) { CCLoopingVideo(url: $0, large: true) }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView(.vertical) {
                                ComponentNodeView(node: content)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(16)
                            }
                            .scrollEdgeEffectHidden(true, for: .all)   // 同 `CCZoomScrollView`：转过来以后会糊住内容
                        }
                    }
                    .padding(insets)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
                    .environment(\.self, environment)
                }
                .ignoresSafeArea()
            }
        }

        private var closeButton: some View {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "关闭"))
        }
    }
#endif
