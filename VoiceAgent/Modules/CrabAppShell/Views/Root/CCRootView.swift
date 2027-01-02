#if os(macOS)
    import AppKit
#endif
import LiveKit
import SwiftUI

/// 多房间和既有界面之间的**唯一接缝**，同时也是整屏的布局中枢。
///
/// ## 分层
///
/// ```
/// ┌─────────────────────────┐
/// │ 汉堡 + 房间名            │  常驻
/// │ ■ ■ ■  方块行            │  常驻
/// │      ╲╱  颈部            │  常驻，x 跟着当前方块走
/// │ ┌───────────────────┐   │
/// │ │   内容窗口         │   │  ← 只有这里分页，左右滑切 bot
/// │ └───────────────────┘   │
/// │ [   按住说话   ]         │  常驻
/// │ [ 控制栏 ]               │  常驻
/// └─────────────────────────┘
/// ```
///
/// **为什么 chrome 必须常驻**：原来方块行长在 `AppView` 里，而 `AppView` 挂着
/// `.id(slot.name)`，切房间时整棵子树销毁重建 —— 方块行自己都会闪一下，
/// 更不可能有「整体滑过去」的动画。要做滑动切换，先得把不该重建的东西拿出来。
///
/// ## 环境对象怎么给
///
/// 界面各处从环境里读 `Session` / `LocalMedia` / `CCMicPolicy` / `CCRoomSlot`，
/// 改多房间时**一处都没动**。这里保持那个契约：
///
/// - chrome（控制栏、说话条）拿的是**当前槽位**的那一份
/// - 每一页在自己子树里再注入**自己槽位**的那一份，就近覆盖外层
///
/// **两种注入方式并存，不是没统一**：`Session` / `LocalMedia` 是 LiveKit SDK
/// 的类型，仍然是 `ObservableObject`，只能走 `.environmentObject`；我们自己的
/// 类型全部是 `@Observable`，走 `.environment`。SDK 换代之前这条线就在这儿。
///
/// 所以页面里的 `AgentView` 读到的永远是本页那个房间，哪怕它此刻不是当前页。
struct CCRootView: View {
    let rooms: CCRooms


    /// 放在最外层而不是每页一个：`matchedGeometryEffect` 的两端如果落在
    /// 不同 namespace 里会直接崩（`namespace!` 强解包）。
    @Namespace private var namespace
    @Environment(\.horizontalSizeClass) private var rootSizeClass

    /// 手机竖屏（微信式两级界面）/ Mac 和 iPad 宽屏（微信 Mac 版两栏，Mac 2026-12-09、iPad 2026-12-11 起）。
    /// 那里每一页都是实色底，背景图根本露不出来。iOS 上已经没有哪种形态还露背景图（开屏选 bot 页也不出了），
    /// 所以整个 iOS 都换实色底。
    private var compactPhone: Bool {
        #if os(iOS) || os(macOS)
            return true
        #else
            return false
        #endif
    }

    var body: some View {
        Group {
            if let active = rooms.active {
                CCShell(rooms: rooms, active: active)
            } else {
                empty()
            }
        }
        .environment(rooms)
        .environment(\.namespace, namespace)
        // 背景垫在最底下。它是 Liquid Glass 的折射源 —— 没有它,
        // 上面所有玻璃都只是半透明灰块。详见 CCBackdrop。
        .background {
            // 手机上不再画背景图（Chris 2026-12-08 13:50）：微信式界面每一页都是实色底，
            // 背景图唯一露出来的时候，是点进聊天页时底部那截还没画出来的一瞬间 —— 露出来一块蓝天，
            // 正是他截图里那个毛病。改成跟聊天页同色的实色底：露也露不出东西，还省掉一张常驻大图。
            if compactPhone {
                CCChatLook.background.ignoresSafeArea()
            } else {
                CCBackdrop(tint: rooms.active.map { CCIdentityColor.color(for: $0.name) })
            }
        }
        #if os(macOS)
            // 全局热键 / 窗口内空格的按住说话已拿掉（Chris 2026-12-10）：空格要打字；而且它开的是实时麦克风推流，
            // 手机在同一个房间里会把这路声音当成别人说话放出来。按住说话只走聊天框里的麦克风按钮（录一段发给 bot）。
            // 说完了发个通知 —— Mac 上你问完就切去干别的了，
            // 答案说完散在空气里没人知道。只在不在前台时发，见 CCMacNotify。
            .onChange(of: rooms.active?.isSpeaking ?? false) { was, now in
                if was, !now, let name = rooms.active?.name {
                    CCMacNotify.spoke(room: name)
                }
            }
        #endif
    }

    /// 一个房间都没有。正常情况见不到 —— 名单空了才会（服务端 ALLOWED_ROOMS 没配）。
    /// 但不能白屏：白屏和崩溃在用户眼里是一回事。
    private func empty() -> some View {
        VStack(spacing: 4 * .grid) {
            Image(systemName: "person.2.slash")
                .font(.system(size: 40))
                .foregroundStyle(.fg3)
            Text(verbatim: "一个房间都没有")
                .font(.system(size: 17, weight: .medium))
            Text(verbatim: "检查服务端的 ALLOWED_ROOMS，或者下拉刷新房间列表")
                .font(.system(size: 13))
                .foregroundStyle(.fg3)
                .multilineTextAlignment(.center)
        }
        .padding(8 * .grid)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bg1)
    }
}

// MARK: -

/// 真正的布局。
///
/// 单独拆出来只为一件事：**用 `@ObservedObject` 订阅当前槽位**。
/// `CCRooms` 只在槽位增删、切换时发通知，当前这条连接连上没有是槽位自己的事 ——
/// 写在 `CCRootView` 里的话，连上之后启动页不会自己退下去。
struct CCShell: View {
    let rooms: CCRooms
    let active: CCRoomSlot

    /// 聊天（字幕）开关。**提到 chrome 这一层 = 跨房间共享**：
    /// 开着字幕滑到隔壁，字幕还开着。字幕是「我想看文字」这个偏好，
    /// 不是某个房间的属性，跟着房间走反而每次都要重开。
    @State var chat = false
    @State var roomsPresented = false
    /// 手机：当前点进去的那个 bot（nil ＝ 停在会话列表）。
    @State var openRoom: String?
    /// 手机聊天页右上角 ⋯ 弹出的控制面板。
    @State var controlsPresented = false
    /// iPad 两栏里点齿轮弹的设置页。Mac 开的是 ⌘, 那个设置窗口、手机是底部「设置」那一格，都不用它。
    @State var settingsPresented = false
    /// 手机底部标签当前选中哪个。「挂断」那一格不会被选中，点它只是挂断。
    @State var phoneTab = "chat"
    /// 手机「设置」那一格推进了二级页（服务器与密钥 / 背景 / 回声消除）。在二级页里不显示底部标签栏，见 `ccSubpage`。
    @State var settingsSubpage = false
    /// Mac / iPad 两栏：整块（图标栏 ＋ 列表 ＋ 聊天）现在多宽。三栏怎么排按它算（`CCMacColumns`）。0 ＝ 还没量到。
    @State var macLayoutWidth: CGFloat = 0
    /// 会话列表拖出来的宽度，存本机（窗口窄时实际画的可能比它窄，见 `CCMacColumns.layout`）。
    @AppStorage("cc.mac.listWidth") var macListWidth: Double = CCMacColumns.listDefault
    /// 拖列表右沿时，按下那一刻的宽度。
    @State var macListDragBase: Double?
    /// 单栏（窗口太窄、列表收起）时：正在看会话列表（点了聊天标题左边的「‹」）。
    @State var macSingleShowsList = false
    /// 右侧 sidebar 拖出来的宽度，存本机（没有上限，窗口窄时实际画的可能更窄，见 `CCMacColumns.split`）。
    @AppStorage("cc.mac.sidebarWidth") var macSidebarWidth: Double = CCMacColumns.sidebarDefault
    /// sidebar 现在是不是浮层（并排 ↔ 浮层的回差要知道现状）。
    @State var macSidebarOverlay = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @FocusState var keyboardFocus: Bool

    /// 屏幕亮着吗。**两端都要** —— 省电闸门（`CCRenderGate`）读它决定要不要画。
    ///
    /// ⚠️ 它 2026-09-22 之前被关在下面那个 `#if os(macOS)` 里，
    /// 跟两个 macOS 专用的窗口环境值挤在一块。省电那轮在**没有平台条件**的
    /// 代码里用了它 ⇒ **macOS 编得过、iOS 报「cannot find 'scenePhase' in scope」**。
    ///
    /// ⇒ 这是判据的一个新缺口：我们那条「改动行在不在平台块内」的行级判据，
    /// **管的是「我改的东西属于谁」，管不了「我改的东西依赖谁」。**
    @Environment(\.scenePhase) var scenePhase

    /// ⚠️ **不加平台条件是刻意的，而且是有实据的**：`VoiceInteractionView`
    /// 从来就无条件声明它，而那个文件**是编进 macOS 目标的**
    /// （`AppView.wideInteractions()` 用它）。所以它在 macOS 上编得过 ——
    /// 这不是推断，是这份工程已经在跑的事实。
    ///
    /// 但**它在 macOS 上返回什么，我没有验证过**，所以下面 `isWide`
    /// 仍然用 `#if os(macOS)` 直接给 `true`，不依赖它的取值。
    /// （见 [[feedback_verify-never-fabricate]]：编得过 ≠ 值是我以为的那个。）
    @Environment(\.horizontalSizeClass) var horizontalSizeClass

    /// 手机竖屏形态（走 `phoneLayout` 的那种）。
    var isPhone: Bool {
        #if os(iOS)
            return !isWide
        #else
            return false
        #endif
    }

    /// 走「会话列表 ＋ 聊天」那套微信式界面：手机竖屏，以及 Mac（Chris 2026-12-09 11:10：
    /// 「手机 App 上的改动都同步到 MacBook 上去」）。这些都不要开屏选 bot 页，启动自动连一次。
    ///
    /// iPad 2026-12-11 起也在内（宽屏走 Mac 那套两栏，分屏变窄走手机那套）。
    /// 不按 `isWide` 判：iPad 拖窄拖宽只换布局，不该在两种之间冒出开屏页、也不该重新触发自动连。
    /// iPhone 整机锁竖屏（工程里 `UISupportedInterfaceOrientations` 只有 Portrait），所以 iOS 一律为真。
    /// visionOS 不在内，照旧。
    var usesChatList: Bool {
        #if os(macOS) || os(iOS)
            return true
        #else
            return false
        #endif
    }

    /// 这次启动是不是已经自动连过了。静态的：`CCShell` 会随当前房间重建，不能靠 @State。
    static var autoConnected = false

    /// **这块屏按宽屏排还是按手机排。** 判据见 `CCLayout.swift`。
    var isWide: Bool {
        #if os(macOS)
            return true
        #else
            return horizontalSizeClass == .regular
        #endif
    }

    #if os(macOS)
        /// 工具栏那两颗要开独立场景。**名字不跟 SwiftUI 的环境键同名** ——
        /// 同名读起来像是覆盖了它。
        @Environment(\.openWindow) var openDiagWindow
        @Environment(\.openSettings) var openSettingsWindow
    #endif

    /// 方块本体的边长。**必须和 `CCRoomTile` 里那个 `side` 同源同缩放** ——
    /// 汉堡要对齐的是**方块本体的中线**，而方块会跟着系统字号长。
    /// 写死 54 的话，用户把字号调大，汉堡就会越偏越低。
    @ScaledMetric(relativeTo: .caption) var tileSide: CGFloat = CC.Size.tile
    /// 方块行自己的上内边距，抄自 `CCRoomTileRow`。汉堡要跟它对齐。
    static let tileRowInsetTop: CGFloat = 2 * .grid

    var body: some View {
        ZStack {
            // 手机不要开屏选 bot 那一页了（Chris 2026-12-08：「进去以后再选不也来得及吗」）：
            // 直接进会话列表，启动时自动把勾选的房间连上；挂断以后列表还在，点一行就重新连。
            if active.isConnected || usesChatList {
                connected()
            } else {
                StartView()
            }

            errors()
        }
        #if os(iOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let title = CCAudioSessionPolicy.shared.recoveryBannerTitle {
                        CCAudioRecoveryBanner(
                            title: title,
                            detail: CCAudioSessionPolicy.shared.recoveryBannerDetail
                        ) {
                            CCAudioSessionPolicy.shared.retryNow()
                        }
                    }
                    if let micOnly = CCAudioSessionPolicy.shared.micOnlyNotice {
                        CCMicOnlyNoticeBanner(message: micOnly) {
                            CCAudioSessionPolicy.shared.dismissMicOnlyNotice()
                        }
                    }
                    if CCMotionCapture.shared.isEnabled {
                        CCMotionCaptureBar()
                    }
                }
            }
        #endif
        .task {
            guard usesChatList, !Self.autoConnected else { return }
            Self.autoConnected = true          // 一次启动只自动连一次；用户挂断后不再自己连回去
            if !rooms.wantConnected { await rooms.startAll() }
        }
        // chrome 读当前槽位。每一页会在自己子树里覆盖成本页的。
        // `session` / `localMedia` 是 LiveKit SDK 的类型，还是 ObservableObject，
        // 只能走 `.environmentObject`。我们自己的一律走 `.environment`。
        .environmentObject(active.session)
        .environmentObject(active.localMedia)
        .environment(active.micPolicy)
        .environment(active)
        // ⭐ **「这是宽屏吗」在这里算一次，全子树共用。**
        //    `AppView` 要用它决定字幕和波形是并存还是二选一，而它拿不到
        //    `horizontalSizeClass`（那个环境值在 macOS 上的取值没验证过）。
        //    算一次往下发，也就顺手保证了外壳和内容**不会给出两个答案** ——
        //    改这轮之前它们给的正是两个答案，见 `CCLayout.swift` 那张表。
        .environment(\.ccWide, isWide)
        .ccAnimation(.default, value: active.isConnected)
        .ccAnimation(.default, value: chat)
        // 预热 Taptic Engine。不热身的话第一下手势会明显迟半拍 ——
        // 而第一下恰恰是「这 app 有没有震动」的全部印象。
        //
        // 用 `onAppear` 不用 `task`：要叫的是个**同步**的 MainActor 方法。
        // `task` 的闭包是 `@Sendable` 的，在里面直接同步调 MainActor 方法
        // 在 Swift 6 下未必过得了；`onAppear` 收的是普通同步闭包，
        // 在这个工程（默认 MainActor 隔离）下必然继承主 actor。
        // ⛔ **这一条必须挂在 body 上，不能挂在那颗汉堡上。**
        //
        //    它原来跟着 `menuButton()` 走 —— 而 `menuButton()` 只在
        //    `touchLayout()` 里。Mac 走的是 `macLayout()`，于是整个 sheet
        //    修饰符**根本不在视图树上**：⌘K 把 `roomsPresented` 置了真，
        //    但没有任何人在听它，表现是「按了没反应」。
        //    Chris 2026-09-21 报的「房间列表点不开」就是这个。
        //
        //    教训：**把「弹出什么」挂在「谁触发它」身上，是个耦合陷阱** ——
        //    触发者换了平台，弹出能力就一起没了，而且编译期完全无声。
        .sheet(isPresented: $roomsPresented) {
            CCRoomListView()
        }
        .onAppear { CCHaptics.warmUp() }
        #if os(iOS)
        // iPad 两栏的设置入口（图标栏齿轮 / 列表「⊕」菜单）。挂在 body 上，理由同上面那张房间 sheet。
        .ccSettingsSheet(isPresented: $settingsPresented)
        .sensoryFeedback(.impact, trigger: active.isConnected)
        // ⭐ **系统那张 Now Playing 卡片只有一张，得指定它属于谁。**
        //
        //    Chris 2026-09-22 23:39 要的是「捏一下 AirPods 暂停/继续」，
        //    而那条命令系统只会发给当前的 Now Playing app —— 五个房间
        //    必须先选出一个代表。选**当前房间**不选「正在说话的房间」：
        //    后者在两个 bot 交替说话时会来回跳，而你捏耳机想控制的
        //    永远是你正在听的那个。
        //
        //    ⚠️ **为什么挂在这儿而不是 `CCRooms.activate()` 里。**
        //    那个函数看起来才是「切房间」的正主，但它**第一次连上时不会被调**
        //    （`name == activeName` 直接早退）。挂在那儿等于第一次进 app
        //    耳机按键是死的，而那是最常见的一次使用。
        //
        //    这里用 `initial: true` 的复合 key，一处覆盖三种情况：
        //    首次出现 / 切房间 / 断开连接。断开时传 nil ⇒ 交还卡片，
        //    不赖在用户的锁屏上（我们占着它，他的音乐 app 就消失了）。
        .onChange(of: "\(active.name)|\(active.isConnected)", initial: true) { _, _ in
            CCNowPlaying.shared.attach(active.isConnected ? active.playback : nil,
                                       room: active.name, slot: active.isConnected ? active : nil)
            // 耳机捏一下 = 按住说话的开关（耳机控制开着时）
            let slot = active
            CCNowPlaying.shared.attachVoice(active.isConnected ? active.voiceNote : nil,
                                            micOn: { slot.localMedia.isMicrophoneEnabled })
            // 外接麦开麦 ＝ 按下当前房间的按住说话（同耳机按键那条，见 CCExternalMic）
            CCExternalMic.shared.attach(active.isConnected ? active.voiceNote : nil,
                                        micOn: { slot.localMedia.isMicrophoneEnabled })
            // 只戴 AirPods：耳机静音手势 ＝ 按住说话（见 CCHeadsetMute）
            CCHeadsetMute.shared.attach(active.isConnected ? active.voiceNote : nil,
                                        micOn: { slot.localMedia.isMicrophoneEnabled })
        }
        #endif
        #if os(macOS)
        // 把「打开房间抽屉」这个开关交给菜单（⌘K）。
        // **用 focusedSceneValue 而不是单例**：值跟着当前获得焦点的窗口走，
        // 将来一个房间一个窗口时才不会作用错对象。理由写在 CCMacCommands 里。
        .focusedSceneValue(\.ccRoomDrawer, $roomsPresented)
        // 「显示 / 隐藏字幕」（⌘T）不再发布：Mac 改成微信式两栏后右边一直是聊天，没有「收起字幕」这回事，
        // 不发布这个值菜单项就自己变灰（`CCMacCommands` 里 `.disabled(chat == nil)`）。
        #endif
    }

    // MARK: - 连上之后

    /// 连上之后的主体。**两种布局，不是一种布局的两个尺寸。**
    ///
    /// 手机竖着拿，横向是唯一的富余方向 —— 所以房间排成一排、靠滑动翻页，
    /// 内容一列到底。宽屏正好反过来：竖向有的是空间，横向是拿来放内容的。
    /// 所以宽屏走侧栏 ＋ 内容两栏，方块行和那截颈部整个不出现。
    ///
    /// ## ⚠️ 判据从 `#if os(macOS)` 换成了 `isWide`（2026-09-22）
    ///
    /// 老判据把 **iPad 判成了手机** —— 而 iPad 恰恰是唯一两种形态都有的设备：
    /// 全屏时是宽屏，拖成 Slide Over 时就该按手机排。
    /// `#if` 是**编译期**的，它看不见用户把窗口拖成了多宽。
    ///
    /// Chris 2026-09-22：「iPad 它还是能横过来的，更像是 macOS 的那个格式。」
    ///
    /// ⚠️ 拆成两个函数而不是在里面插 `#if`：`#if` **劈不开 `VStack {` 那对
    /// 花括号**（那不是合法 Swift）。这条坑 `VoiceAgentApp` 里也记过一次。
    /// 现在换成运行期的 `if` 之后这条限制本身没了，但两个函数仍然分开 ——
    /// 它们是两套布局，挤在一个函数里读不了。
    @ViewBuilder
    func connected() -> some View {
        Group {
            #if os(macOS)
                // Mac 2026-12-09 起走微信 Mac 版两栏（`macChatLayout`）。
                macChatLayout()
            #elseif os(iOS)
                // iPad 宽屏 2026-12-11 起也走这套两栏；分屏 / 侧拉变窄（compact）仍走手机那套。
                // 老的 `wideLayout`（侧栏 ＋ 分页）iOS 上不再用，visionOS 也不走它（`isWide` 恒假），先留着。
                if isWide {
                    macChatLayout()
                        // 两栏不要状态栏：留着的话 iPadOS 26 把时间 / 日期那一行画进我们窗口的顶上，
                        // 系统红黄绿就排到它下面，离窗口上沿一大截；把窗口挪开时钟也一样（Chris 12-11 实机照片）。
                        // 飞书 iPad 版窗口里没有这一行，红黄绿贴着上沿。
                        .statusBarHidden(true)
                } else {
                    touchLayout()
                }
            #else
                if isWide {
                    wideLayout()
                } else {
                    touchLayout()
                }
            #endif
        }
        // ⭐ **chrome 也要管。** 方块行不在分页里，它常驻在这一层 ——
        //    而每个方块各有一份 `CCVoiceBars`（＝ 一个音频渲染器 ＋ 一个 30fps 泵）。
        //    这里只判「屏幕亮着吗」；「是不是当前页」那一层在 `page()` 上，
        //    子树上的 `.ccRendering` 会覆盖这一层，两者是收紧关系不是冲突。
        .ccRendering(scenePhase == .active)
        // ⭐ **切后台立刻关麦，只留当前房间手动常开的那一路。** Chris 2026-09-22：
        //    「所有的房间，即使是开着麦的，切到后台的时候也马上就关上 ——
        //     别让它有『后台开麦』这一说。」
        //    2026-11-30 放开一个例外：手动常开的麦锁屏 / 切后台都保持（判断在
        //    `enforceGlobalMic` 里）。
        //
        //    ⚠️ 这跟上面那个渲染闸门**不是一回事**，别因为都读 `scenePhase`
        //    就把它们合并：渲染闸门管「画不画」，这条管「录不录」。
        //    合并的话以后想让后台继续画（比如画中画）就会顺手把麦也放开。
        .onChange(of: scenePhase, initial: true) { old, phase in
            #if os(iOS)
            // 播放状态轮询的前后台节奏（Chris 12-19 21:59：后台没在放时 10 秒一次，前台照旧每秒一次，见 CCPlaybackPollPolicy）。
            // 只记一个标记 ＋ 回前台时立刻刷、重开每秒轮询；休眠中什么都不动，所以放在闲置休眠前面不碍事 ——
            // 放后面的话，醒来时 `setIdleSuspended(false)` 刚开的轮询会被它再重开一遍，多拉一次。
            CCPlaybackRemote.setForeground(phase == .active, slots: rooms.slots)
            // ⭐ 闲置休眠**排在下面这些前后台处理的最前面**：回前台时先把音频会话要回来、房间连回去，下面那些（挂麦、踢重连）才有意义。
            //    进后台时从这一刻开始数（默认 30 分钟，见 CCIdleSleep / CCIdleSleepPolicy）。
            CCIdleSleep.shared.scene(active: phase == .active)
            CCPowerMeter.shared.mark("scene_\(phase == .active ? "active" : phase == .background ? "background" : "inactive")")
            #endif
            // 「用户在看 App」广播给别的设备（`cc.attention`，见 CCAttention）：前台时节流发，后台停。
            CCAttention.shared.setForeground(phase == .active)
            // 回前台拉一次房间名单：别的设备改过的头像 / 显示名在这时跟上（不做实时推送，Chris 12-20 20:30）。
            if phase == .active { CCBotProfileSync.shared.foreground() }
            #if os(macOS)
                if phase == .active { Task { await CCLocalStack.shared.probe() } }
            #endif
            rooms.enforceGlobalMic(foreground: phase == .active)
            // 探活间隔跟着前后台走（前台 30 秒、后台 2 分钟，见 CCReconnectPolicy「连着但不通」）。
            rooms.setForeground(phase == .active)
            #if os(iOS)
            // 往后台走的第一步（还算前台）就把麦挂上，后台手表 / 耳机才能按住说话（见 CCBackgroundMic）。
            CCBackgroundMic.shared.scene(from: old == .active, toActive: phase == .active,
                                         toInactive: phase == .inactive)
            #endif
            #if os(iOS)
            // 只记日志：前后台切换时会话 / 路由的样子（会话不跟前后台变，只跟「耳机控制」开关绑定）。
            CCAudioSessionPolicy.shared.setForeground(phase == .active)
            #endif
            // ⭐ 回前台立刻把断着的房间连回去。Chris 2026-10-05：
            //    「断开以后就不再连了 …… 就算点到 app 里边去，它也没声。」
            //    后台时 iOS 可能把 app 挂起，退避循环跟着睡死；回前台这一下必须主动踢。
            if phase == .active { rooms.kick(reason: "回前台") }
        }
    }
}
