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
private struct CCShell: View {
    let rooms: CCRooms
    let active: CCRoomSlot

    /// 聊天（字幕）开关。**提到 chrome 这一层 = 跨房间共享**：
    /// 开着字幕滑到隔壁，字幕还开着。字幕是「我想看文字」这个偏好，
    /// 不是某个房间的属性，跟着房间走反而每次都要重开。
    @State private var chat = false
    @State private var roomsPresented = false
    /// 手机：当前点进去的那个 bot（nil ＝ 停在会话列表）。
    @State private var openRoom: String?
    /// 手机聊天页右上角 ⋯ 弹出的控制面板。
    @State private var controlsPresented = false
    /// iPad 两栏里点齿轮弹的设置页。Mac 开的是 ⌘, 那个设置窗口、手机是底部「设置」那一格，都不用它。
    @State private var settingsPresented = false
    /// 手机底部标签当前选中哪个。「挂断」那一格不会被选中，点它只是挂断。
    @State private var phoneTab = "chat"
    /// 手机「设置」那一格推进了二级页（服务器与密钥 / 背景 / 回声消除）。在二级页里不显示底部标签栏，见 `ccSubpage`。
    @State private var settingsSubpage = false
    /// Mac / iPad 两栏：整块（图标栏 ＋ 列表 ＋ 聊天）现在多宽。三栏怎么排按它算（`CCMacColumns`）。0 ＝ 还没量到。
    @State private var macLayoutWidth: CGFloat = 0
    /// 会话列表拖出来的宽度，存本机（窗口窄时实际画的可能比它窄，见 `CCMacColumns.layout`）。
    @AppStorage("cc.mac.listWidth") private var macListWidth: Double = CCMacColumns.listDefault
    /// 拖列表右沿时，按下那一刻的宽度。
    @State private var macListDragBase: Double?
    /// 单栏（窗口太窄、列表收起）时：正在看会话列表（点了聊天标题左边的「‹」）。
    @State private var macSingleShowsList = false
    /// 右侧 sidebar 拖出来的宽度，存本机（没有上限，窗口窄时实际画的可能更窄，见 `CCMacColumns.split`）。
    @AppStorage("cc.mac.sidebarWidth") private var macSidebarWidth: Double = CCMacColumns.sidebarDefault
    /// sidebar 现在是不是浮层（并排 ↔ 浮层的回差要知道现状）。
    @State private var macSidebarOverlay = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var keyboardFocus: Bool

    /// 屏幕亮着吗。**两端都要** —— 省电闸门（`CCRenderGate`）读它决定要不要画。
    ///
    /// ⚠️ 它 2026-09-22 之前被关在下面那个 `#if os(macOS)` 里，
    /// 跟两个 macOS 专用的窗口环境值挤在一块。省电那轮在**没有平台条件**的
    /// 代码里用了它 ⇒ **macOS 编得过、iOS 报「cannot find 'scenePhase' in scope」**。
    ///
    /// ⇒ 这是判据的一个新缺口：我们那条「改动行在不在平台块内」的行级判据，
    /// **管的是「我改的东西属于谁」，管不了「我改的东西依赖谁」。**
    @Environment(\.scenePhase) private var scenePhase

    /// ⚠️ **不加平台条件是刻意的，而且是有实据的**：`VoiceInteractionView`
    /// 从来就无条件声明它，而那个文件**是编进 macOS 目标的**
    /// （`AppView.wideInteractions()` 用它）。所以它在 macOS 上编得过 ——
    /// 这不是推断，是这份工程已经在跑的事实。
    ///
    /// 但**它在 macOS 上返回什么，我没有验证过**，所以下面 `isWide`
    /// 仍然用 `#if os(macOS)` 直接给 `true`，不依赖它的取值。
    /// （见 [[feedback_verify-never-fabricate]]：编得过 ≠ 值是我以为的那个。）
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// 手机竖屏形态（走 `phoneLayout` 的那种）。
    private var isPhone: Bool {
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
    private var usesChatList: Bool {
        #if os(macOS) || os(iOS)
            return true
        #else
            return false
        #endif
    }

    /// 这次启动是不是已经自动连过了。静态的：`CCShell` 会随当前房间重建，不能靠 @State。
    private static var autoConnected = false

    /// **这块屏按宽屏排还是按手机排。** 判据见 `CCLayout.swift`。
    private var isWide: Bool {
        #if os(macOS)
            return true
        #elseif os(visionOS)
            // visionOS 有自己那条 `VisionInteractionView`，不趟这套。
            return false
        #else
            return horizontalSizeClass == .regular
        #endif
    }

    #if os(macOS)
        /// 工具栏那两颗要开独立场景。**名字不跟 SwiftUI 的环境键同名** ——
        /// 同名读起来像是覆盖了它。
        @Environment(\.openWindow) private var openDiagWindow
        @Environment(\.openSettings) private var openSettingsWindow
    #endif

    /// 方块本体的边长。**必须和 `CCRoomTile` 里那个 `side` 同源同缩放** ——
    /// 汉堡要对齐的是**方块本体的中线**，而方块会跟着系统字号长。
    /// 写死 54 的话，用户把字号调大，汉堡就会越偏越低。
    @ScaledMetric(relativeTo: .caption) private var tileSide: CGFloat = CC.Size.tile
    /// 方块行自己的上内边距，抄自 `CCRoomTileRow`。汉堡要跟它对齐。
    private static let tileRowInsetTop: CGFloat = 2 * .grid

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
    private func connected() -> some View {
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
            #if os(iOS) || os(visionOS)
            // 只记日志：前后台切换时会话 / 路由的样子（会话不跟前后台变，只跟「耳机控制」开关绑定）。
            CCAudioSessionPolicy.shared.setForeground(phase == .active)
            #endif
            // ⭐ 回前台立刻把断着的房间连回去。Chris 2026-10-05：
            //    「断开以后就不再连了 …… 就算点到 app 里边去，它也没声。」
            //    后台时 iOS 可能把 app 挂起，退避循环跟着睡死；回前台这一下必须主动踢。
            if phase == .active { rooms.kick(reason: "回前台") }
        }
    }

    /// 宽屏：左边房间侧栏，右边这个房间的全部。原来 Mac 和 iPad 共用；
    /// Mac 2026-12-09、iPad 2026-12-11 起都改走 `macChatLayout`，这里眼下没人走，留着备查。
    ///
    /// ## 横竖屏不用我们管
    ///
    /// Chris 要的「iPad 能横过来」这件事，`NavigationSplitView` 自己就做了：
    /// 横屏时两栏并排，竖屏时侧栏收起、留一颗系统给的开关把它拉出来。
    /// **我们不去读设备方向** —— 读方向就得自己处理分屏、外接屏、
    /// 台前调度这些情况，而系统那套本来就把它们全考虑过了。
    ///
    /// ⇒ 一般化：**「横屏还是竖屏」几乎从来不是真正的问题，
    /// 「现在有多宽」才是。** 前者是设备的属性，后者才是布局要的信息。
    ///
    /// ## 换掉 `touchLayout()` 之前逐条点过它的职责
    ///
    /// （侧栏文件里那条教训的直接应用：拿 B 换 A 要列清单，不能只看主用途。）
    ///
    /// | `touchLayout()` 提供的 | 宽屏这边谁接 |
    /// |---|---|
    /// | 方块行切房间 | 侧栏单击 ✅ |
    /// | 方块行看谁在说话 | 侧栏行的状态文字，**信息更多** ✅ |
    /// | 汉堡 → 管理房间抽屉 | 侧栏底部「管理房间…」✅ |
    /// | 抽屉里的齿轮 → 设置 | 同上，路径没变 ✅ |
    /// | 底部说话条 ＋ 控制栏 | 原样保留 ✅ |
    /// | **横滑切房间** | **没了** ⚠️ —— Mac 本来就没有；iPad 上用侧栏 |
    /// | 颈部装饰 | 不需要（它是缝合方块行和窗口的，两者都没了）|
    @ViewBuilder
    private func wideLayout() -> some View {
        NavigationSplitView {
            CCRoomList(rooms: rooms, roomsPresented: $roomsPresented)
        } detail: {
            pager()
                // 说话条 ＋ 控制栏仍然在底部。
                //
                // **没有跟着挪进工具栏**：说话条是这个 app 里按得最频繁的
                // 东西，而且全局热键（右 Option）读的就是它那套状态 ——
                // 把它挪到窗口顶上，手和眼睛都要多跑一趟。
                // 静音 / 字幕 / 挂断那几个是候选，等侧栏落地之后再说。
                .safeAreaInset(edge: .bottom) {
                    if !keyboardFocus { bottomBar() }
                }
                #if os(iOS)
                // ⭐ **iPad 上必须给个标题。**
                //
                //    `NavigationSplitView` 在 iPad 竖屏时把侧栏收起来，
                //    那颗「拉出侧栏」的开关是系统放进**导航栏**的 ——
                //    没有导航栏就没有那颗开关，侧栏收起来就再也拉不出来了。
                //
                //    而导航栏一旦存在就必须有内容，否则是一条顶在屏幕上的空白带。
                //    放房间名正好：它是这块屏此刻在讲谁，跟 Mac 的窗口标题同义。
                //
                //    ⚠️ 这不是「顺手加个标题」，是**那颗开关的载体**。
                //    删它之前先确认侧栏还有别的出路。
                .navigationTitle(CCBotName.display(active.name))   // 只改显示（Chris 12-09 09:17）
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if os(macOS)
                // ⭐ **齿轮在右上角工具栏 —— 这是 Mac 的位置。**
                //
                //    Chris 2026-09-21 指着飞书 Mac 版：setting 按钮的摆放
                //    也要学。看那张图，右上角一排图标按钮，齿轮在最右 ——
                //    几乎每个 Mac 应用都是这个位置，它已经是肌肉记忆。
                //
                //    这三颗跟菜单里那三条是**同一批动作**，不是新功能。
                //    菜单负责「不用鼠标怎么做 ＋ 让人知道有」，
                //    工具栏负责「手在鼠标上时一下点到」。两者都要有。
                //
                //    ⚠️ **iPad 上没有这三颗，是刻意的**：`openWindow` /
                //    `openSettings` 都是 macOS 的场景 API，iPad 没有对应物；
                //    而这三件事在 iPad 上**已经有路** —— 侧栏底部「管理房间…」
                //    弹出的抽屉里就有齿轮。再加一排是同一件事说两遍。
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        macToolbarButtons()
                    }
                }
                #endif
        }
        #if os(iOS)
        // 侧栏拉出来时**挤占**内容宽度，不是盖在上面。
        //
        // iPad mini 竖屏逻辑宽约 744pt，减去 220pt 侧栏还剩 520 出头 ——
        // 正好在 `CC.Size.contentMax`（560）附近，内容不会被压变形。
        // 用 `.prominentDetail` 的话侧栏是浮层，看着更像手机上的抽屉，
        // 而 Chris 要的是「像 macOS 那个格式」。
        .navigationSplitViewStyle(.balanced)
        #endif
    }

    #if os(macOS)
        /// 右上角那三颗：管理房间 / 诊断 / 设置。只剩留着的 `wideLayout` 用（Mac 现行 `macChatLayout` 没有标题栏，这三样挪到图标栏和 ⋯ 菜单）。
        @ViewBuilder
        private func macToolbarButtons() -> some View {
            Button {
                roomsPresented = true
            } label: {
                Image(systemName: "person.2")
            }
            .help(Text(verbatim: "管理房间（⌘K）"))

            Button {
                openDiagWindow(id: CCWindowID.diagnostics)
            } label: {
                Image(systemName: "waveform.badge.magnifyingglass")
            }
            .help(Text(verbatim: "诊断（⌘⌥D）"))

            Button {
                openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
            }
            .help(Text(verbatim: "设置（⌘,）"))
        }
    #endif

    #if os(macOS) || os(iOS)
        /// 两栏里的「设置」：Mac 开 ⌘, 那个设置窗口（`Settings {}` 场景）；iPad 没有 `openSettings`，
        /// 弹设置 sheet（`settingsPresented` → body 上的 `ccSettingsSheet`）。
        private func openChatSettings() {
            #if os(macOS)
                openSettingsWindow()
            #else
                settingsPresented = true
            #endif
        }

        /// Mac：**照微信 Mac 版截图三栏**（Chris 2026-12-09 否掉上一版两栏后，指着截图逐项重做）：
        ///
        /// 最左一条 60pt 图标栏（红黄绿在它顶上；我的头像、聊天 / 房间 / 设置，底部挂断·连接）
        /// ｜ 会话列表（默认 250pt、右沿可拖 180–380，浅灰底、选中行整行绿；窗口窄时先变窄、再窄收起）｜ 聊天页（标题栏只有 bot 名 ＋ 两颗小图标，
        /// 气泡、每条回复五颗播放键、处理中卡片、用时行、时移积压条，底部一整块大输入框）。
        /// 各块的实现都在 `CCMacChatLayout.swift`。
        ///
        /// - 点左边一行 ＝ `rooms.activate`（跟手机点进聊天页同一条路）；挂断着点进来顺手把勾选的房间连上。
        /// - 标题栏藏起来了（`VoiceAgentApp` 里 `.windowStyle(.hiddenTitleBar)`），所以这里不挂 toolbar；
        ///   原来右上角那三颗：管理房间 → 图标栏「房间」/ ⌘K，设置 → 图标栏齿轮 / ⌘,，诊断 → ⋯ 菜单 / ⌘⌥D。
        /// - 全局热键（右 Option / 空格）不依赖任何一栏，照旧能用。
        ///
        /// ## iPad（2026-12-11 起，宽屏才走这里）
        ///
        /// - 不 `ignoresSafeArea`：顶上是状态栏不是红黄绿，内容留在安全区里，三栏底色自己伸进状态栏底下。
        /// - 不设最小尺寸：iPad 窗口多宽由系统给，窄到 compact 时外面已经换成手机布局了（`isWide` 判的）；
        ///   还是 regular 但不到 612 宽时，这里先走单栏（图标栏 ＋ 聊天，「‹」回列表），再窄才换手机布局。
        /// - 设置走 sheet（`openChatSettings`）；管理房间跟 Mac 同一张 sheet。
        /// - 聊天页底部是手机那条输入行，不是 Mac 的大输入框（理由见 `CCMacChatLayout.swift` 顶部）。
        private func macChatLayout() -> some View {
            // 三栏随窗口宽度怎么排（Chris 2026-12-14 下午：照微信 Mac 版，窗口能缩很小、布局动态切换），规则在 `CCMacColumns`：
            // 宽 ⇒ 列表照拖出来的宽度；中 ⇒ 先保聊天区 ≥ 360、再压列表（到 180 为止）；
            // 窄（Mac < 600、iPad < 612）⇒ 单栏：列表收起，聊天标题左边出「‹」，点了列表盖满聊天区，选一个会话再回聊天。
            //
            // 右侧 sidebar（2026-12-14 晚第一期，`CCMacColumns.split`）：不限宽、聊天至少 360；窗口窄了先压 sidebar 到 320、
            // 再压 / 收会话列表、最后盖在聊天页上（浮层）；全屏盖住整个窗口（连图标栏，Q12）。
            // ⚠️ sidebar 面板在并排 / 浮层 / 全屏三种状态下是 **ZStack 里同一个位置上的同一个视图**，只改宽度：
            //    切换时不重建，浏览器 tab 的网页不重载（设计 §4.3 ⑥，风险 R2）。
            let rail = CCMacLook.railWidth
            let room = active.name
            let sb = CCSidebarStore.shared.state(room)
            let split = CCMacColumns.split(total: Double(macLayoutWidth), rail: Double(rail), preferredList: macListWidth,
                                           open: sb.open, fullScreen: sb.fullScreen,
                                           preferredSidebar: macSidebarWidth, wasOverlay: macSidebarOverlay)
            #if os(macOS)
                let device = CCSidebarRules.Device.mac
            #else
                let device = CCSidebarRules.Device.pad
            #endif
            return ZStack(alignment: .topTrailing) {
                HStack(spacing: 0) {
                    CCMacRail(
                        rooms: rooms,
                        onRooms: { roomsPresented = true },
                        onSettings: { openChatSettings() }
                    )
                    if !split.single {
                        macChatList()
                            .frame(width: CGFloat(split.list))
                            .clipped()
                            .overlay(alignment: .trailing) { macListResizeHandle(current: split.list) }
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    // ⚠️ 聊天页在两种模式下是**同一个位置上的同一个视图**（上面的列表是条件分支，不改它的结构身份）：
                    //    单栏 ↔ 两栏切换时聊天页不重建，滚动位置、输入框草稿都在。单栏看列表时列表盖在它上面。
                    macChatPage(active, sidebarButton: split.mode == .closed,
                                onBack: split.single ? { setMacSingleShowsList(true) } : nil)
                        .overlay {
                            if split.single && macSingleShowsList {
                                macChatList(onPicked: { setMacSingleShowsList(false) })
                                    .transition(.opacity)
                            }
                        }
                    // 并排时给 sidebar 让出位置（面板本身画在 ZStack 上层，见下）。
                    Color.clear.frame(width: split.mode == .inline ? CGFloat(split.sidebar) : 0)
                }
                if split.mode != .closed {
                    CCSidebarPanel(slot: active, mode: split.mode, device: device)
                        .frame(width: CGFloat(split.sidebar))
                        .frame(maxHeight: .infinity)
                        .overlay(alignment: .leading) {
                            if split.mode == .inline {
                                CCSidebarSplitHandle(current: split.sidebar, page: split.chat + split.sidebar,
                                                     device: device) { macSidebarWidth = $0 }
                            }
                        }
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            // 聊天里点步骤图标 / 附件 / 链接：开或聚焦 sidebar 的 tab（Mac / iPad，规则见 `CCSidebarRules.route*`）、
            // 冒充域名确认框、快捷键。拆成一个修饰器（`CCSidebarWiring`）：这条链太长，编译器类型检查可能超时。
            .modifier(CCSidebarWiring(room: room, device: device, overlay: split.mode == .overlay))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { macLayoutWidth = $0 }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: split.single)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: split.mode)
            .onChange(of: split.single) { _, single in
                // 回到两栏：列表又常驻了，下次再窄下来先给聊天页
                if !single { macSingleShowsList = false }
            }
            .onChange(of: split.mode) { _, m in macSidebarOverlay = m == .overlay }
            #if os(macOS)
            // 菜单里的 sidebar 命令（⌘⇧B / ⌘⌥T / ⌘W …）跟着焦点窗口走；值是「现在是不是浮层」，nil ＝ 主窗口不在前台。
            .focusedSceneValue(\.ccSidebarOverlay, split.mode == .overlay)
            // 标题栏藏起来以后内容顶到窗口最上沿，红黄绿浮在图标栏顶上（截图那样）。
            .ignoresSafeArea(.container, edges: .top)
            // 窗口最小尺寸：原来照微信写死 900 × 600；12-14 下午起能缩到「图标栏 ＋ 最窄聊天」420 宽、500 高
            // （`windowResizability(.contentMinSize)` 读这个）。500 高：标题栏 52 ＋ 底部大输入框约 1/4 ＋ 至少几条气泡。
            .frame(minWidth: CGFloat(CCMacColumns.minWindowWidth(rail: Double(rail))), minHeight: 500)
            #endif
        }

        private func setMacSingleShowsList(_ v: Bool) {
            if reduceMotion {
                macSingleShowsList = v
            } else {
                withAnimation(.easeInOut(duration: 0.18)) { macSingleShowsList = v }
            }
        }

        /// 会话列表。`onPicked`：单栏时选了一个会话 ⇒ 收起列表回聊天。
        private func macChatList(onPicked: (() -> Void)? = nil) -> some View {
            CCMacChatList(
                rooms: rooms,
                selected: rooms.activeName,
                onOpen: { name in
                    rooms.activate(name)
                    if !rooms.wantConnected { Task { await rooms.startAll() } }
                    onPicked?()
                },
                onRooms: { roomsPresented = true },
                onSettings: { openChatSettings() }
            )
        }

        /// 列表右沿一条 6pt 宽的拖把，拖列表宽度（180–380，存本机）。
        /// 用全局坐标算位移：拖把跟着列表右沿一起动，用自己的坐标会抖。
        private func macListResizeHandle(current: Double) -> some View {
            Color.clear
                .frame(width: 6)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { v in
                            let base = macListDragBase ?? current
                            if macListDragBase == nil { macListDragBase = current }
                            macListWidth = CCMacColumns.clampList(base + Double(v.translation.width))
                        }
                        .onEnded { _ in macListDragBase = nil }
                )
                #if os(macOS)
                .onHover { inside in
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                #endif
                .offset(x: 3)
        }

        private func macChatPage(_ slot: CCRoomSlot, sidebarButton: Bool, onBack: (() -> Void)?) -> some View {
            // 步骤详情页 12-14 晚起是右侧 sidebar 的步骤 tab（`macChatLayout` 排版，原来是系统 inspector 包在这里）。
            VStack(spacing: 0) {
                CCMacChatHeader(rooms: rooms, slot: slot, localMedia: slot.localMedia, onBack: onBack,
                                sidebarButton: sidebarButton)
                page(slot, chat: true, showStatusStrip: false,
                     inlineQuickReply: rooms.presence(for: slot))
                    .environment(\.ccAttachDropOuter, true)
            }
            // 文件 / 图片拖到右侧聊天页任何地方（标题栏、聊天列表、输入框）都进托盘、整块亮「松开添加」。
            .modifier(CCAttachDropTarget(sender: slot.attach, botName: CCBotName.display(slot.name)))
            // 换 bot 时整页重建：`ChatView` 的进度轮询挂号（onAppear / onDisappear）、滚动位置、输入框草稿都按房间来。
            .id(slot.name)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            #if os(macOS)
            .background(CCMacLook.chat)
            #else
            // iPad 跟 Mac 同一个近白底，对方气泡也换成 Mac 的浅灰（`ChatView.theirs`）。
            // 原来用手机的浅灰底，跟左边会话列表一个颜色，两栏分不开（Chris 2026-12-11）。
            .background(CCMacLook.chat)
            #endif
        }
    #endif

    @ViewBuilder
    private func touchLayout() -> some View {
        #if os(iOS)
            phoneLayout()
        #else
            tileLayout()
        #endif
    }

    #if os(iOS)
        /// 手机：**微信式两级** —— 首页会话列表，点一个 bot 推进它的全屏聊天。
        ///
        /// Chris 2026-12-07 23:17 定的（示意图确认后先做第一步）。原来那套方块行 ＋ 横滑分页 ＋
        /// 底部说话条 ＋ 控制栏（`tileLayout`）手机上不再用；visionOS 仍走它。
        ///
        /// - 点进去先 `rooms.activate`：麦克风、Now Playing、耳机按键都跟着「当前房间」走，
        ///   跟原来横滑切过去是同一条路。
        /// - 聊天页底部只剩输入那一行（打字 / 按住说话切换），快捷回复排在它上面；
        ///   原来控制栏上的开关先收进右上角 ⋯（第二步再拆成正式菜单）。
        /// - 返回就是回列表，房间不断。
        private func phoneLayout() -> some View {
            // 底部四格：聊天 / 房间 / 设置 / 挂断（连接）。
            //
            // ⚠️ 2026-12-08 13:08 起**不用系统 TabView**：iOS 26 的 TabView 是一条浮起来的 Liquid Glass 胶囊，
            // 跟微信那条贴底的扁平标签栏质感差很远（Chris：「做成一模一样的」）。改成自己画：
            // 三页叠在一起只切显示（各自的导航状态不丢），底下一条 #F7F7F7 扁平条 ＋ 顶上一根细线。
            // 「挂断」那格不是一页：点了就挂断全部 / 重新连上，选中的格不变。
            // ⚠️ 标签栏**挂在每一页自己的底部**（safeAreaInset），不放在外层 VStack 里跟着
            // openRoom 显示 / 隐藏。原来那样：点进聊天页的那一刻外层先拿掉标签栏、整块重新排版，
            // 聊天页底下那截要等这次重排才到位 —— Chris 12-08 13:50 / 14:13 说的「下边那条晚出来」。
            // 挂在列表页上，推进聊天页时它就跟着列表一起滑走（微信也是这样），聊天页从头就是完整的。
            ZStack {
                    NavigationStack {
                        CCChatListView(
                            rooms: rooms,
                            onOpen: { name in
                                rooms.activate(name)
                                openRoom = name
                                // 挂断着点进来：顺手把勾选的房间重新连上。
                                if !rooms.wantConnected { Task { await rooms.startAll() } }
                            },
                            onSettings: { phoneTab = "settings" },
                            onRooms: { phoneTab = "rooms" }
                        )
                        .safeAreaInset(edge: .bottom, spacing: 0) { phoneTabBar() }
                        .navigationDestination(item: $openRoom) { name in
                            if let slot = rooms.slots.first(where: { $0.name == name }) {
                                chatScreen(slot)
                            }
                        }
                    }
                    .opacity(phoneTab == "chat" ? 1 : 0)
                    .allowsHitTesting(phoneTab == "chat")

                    if phoneTab == "rooms" {
                        CCRoomListView()
                            .environment(\.ccDone, { phoneTab = "chat" })
                            .safeAreaInset(edge: .bottom, spacing: 0) { phoneTabBar() }
                    }
                    if phoneTab == "settings" {
                        CloseCrabSettingsView()
                            .environment(\.ccDone, { phoneTab = "chat" })
                            .environment(\.ccSubpage, { settingsSubpage = $0 })
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                if !settingsSubpage { phoneTabBar() }
                            }
                    }
            }
            .tint(CCChatLook.brand)
        }

        /// 微信那样的扁平标签栏：图标 ＋ 小字，选中的用品牌绿，其余深灰。
        private func phoneTabBar() -> some View {
            HStack(spacing: 0) {
                tabItem("chat", "聊天", "bubble.left.and.bubble.right", "bubble.left.and.bubble.right.fill")
                tabItem("rooms", "房间", "person.2", "person.2.fill")
                tabItem("settings", "设置", "gearshape", "gearshape.fill")
                Button {
                    if rooms.wantConnected {
                        Task { await rooms.endAll() }
                    } else {
                        Task { await rooms.startAll() }
                    }
                } label: {
                    // Chris 12-09 09:17：图标保持红色，文字跟其他三格一样的颜色（原来连字一起红，太抢眼）。
                    tabLabel(rooms.wantConnected ? "挂断" : "连接",
                             rooms.wantConnected ? "phone.down" : "phone",
                             tint: CCChatLook.primaryText,
                             iconTint: rooms.wantConnected ? Color.red : CCChatLook.primaryText)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 7)
            .padding(.bottom, 2)
            .background(CCChatLook.tabBar.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) {
                Rectangle().fill(CCChatLook.separator).frame(height: 0.5)
            }
        }

        private func tabItem(_ tag: String, _ title: String, _ icon: String, _ selectedIcon: String) -> some View {
            let on = phoneTab == tag
            return Button {
                phoneTab = tag
            } label: {
                tabLabel(title, on ? selectedIcon : icon, tint: on ? CCChatLook.brand : CCChatLook.primaryText)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
        }

        /// `iconTint` 不给就跟文字同色；「挂断」那格图标单独染红。
        private func tabLabel(_ title: String, _ icon: String, tint: Color, iconTint: Color? = nil) -> some View {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .regular))
                    .frame(height: 26)
                    .foregroundStyle(iconTint ?? tint)
                Text(verbatim: title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(tint)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }

        private func chatScreen(_ slot: CCRoomSlot) -> some View {
            page(slot, chat: true, showStatusStrip: false,
                 inlineQuickReply: rooms.presence(for: slot))
                // 步骤 / 文件 / 浏览器单页：在同一个导航栈里再推一层（会话列表 → 聊天 → 单页），边缘右滑回来。
                // 一次只有一个页面，页里再点开别的就替换（2026-12-14 sidebar 第一期，拍板「iPhone 一次一页」）。
                .modifier(CCPhonePageHost(slot: slot))
                .background(CCChatLook.background)
                .navigationBarTitleDisplayMode(.inline)
                // 导航栏实色、跟底下输入行同一个底色，上下对称（微信那样），不透出、不模糊。
                .toolbarBackground(CCChatLook.inputBar, for: .navigationBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        CCChatHeader(rooms: rooms, active: slot) { name in
                            rooms.activate(name)
                            openRoom = name
                        }
                    }
                    // 照微信：右上角就是一个黑色「⋯」，不带玻璃圆底、不染绿（Chris 2026-12-08 10:12）。
                    // 点开就在按钮那儿往下弹一个菜单（正常的「⋯」逻辑），不再从底下弹面板。
                    // Chris 2026-12-08 10:23。
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 12) {
                            if CCChatPipeline.enabled {
                                CCOpenStageToolbarButton(slot: slot)
                            }
                            CCChatMenu(rooms: rooms, slot: slot, localMedia: slot.localMedia)
                        }
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        }

        private struct CCOpenStageToolbarButton: View {
            let slot: CCRoomSlot
            @Environment(\.self) private var environment

            var body: some View {
                Button {
                    CCPhoneProjector.openRoomStage(slot: slot, environment: environment)
                } label: {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.fg0)
                }
                .accessibilityLabel(Text(verbatim: "打开讲课画板"))
            }
        }
    #endif

    /// 方块行 ＋ 横滑分页 ＋ 底部说话条 ＋ 控制栏。手机 2026-12-07 起改走 `phoneLayout`，这里只剩 visionOS 用。
    @ViewBuilder
    private func tileLayout() -> some View {
        VStack(spacing: 0) {
            // 方块行 + 颈部。绑在一起是因为颈部要读方块的位置：
            // preference 只能从子树往上冒，overlay 必须挂在**包住方块行**的那一层。
            VStack(spacing: 0) {
                // ⭐ 汉堡和方块**共享第一行**（Chris 2026-09-20）。
                //    原来汉堡自己占一整行摆在左上角，方块行在它下面 ——
                //    等于为一颗图标付掉一整行高度，而那一行剩下全是空白。
                //
                //    汉堡放右边不是随意选的：左边要给方块行让位，而方块行是
                //    **可以横向滚的**，右边这颗必须钉死不动，否则房间一多
                //    它就跟着滚出屏幕了。滚动区域是 HStack 里的弹性一方，
                //    这颗按钮是固定一方，宽度自动让出来。
                //    ⚠️ **对齐的是方块本体的中线，不是整行的中线。**
                //    方块底下还挂着一行名字，按整行居中的话汉堡会低约 13pt ——
                //    Chris 2026-09-20 第一眼就看出来了：「它有点低了，应该往上点」。
                //    做法：整个 HStack 顶对齐，汉堡自己占一格**和方块等高**的区域，
                //    在那一格里居中 → 圆心正好落在方块中线上，而且跟着字号一起长。
                HStack(alignment: .top, spacing: 0) {
                    CCRoomTileRow()
                    menuButton()
                        .frame(height: tileSide)
                        .padding(.top, Self.tileRowInsetTop)
                }
                Color.clear.frame(height: CCTileConnector.height)
            }
            .overlayPreferenceValue(CCTileAnchorKey.self) { anchors in
                CCTileNeckView(
                    anchors: anchors,
                    activeName: rooms.activeName,
                    stroke: Self.cardStroke,
                    fill: Self.cardFill
                )
                .frame(height: CCTileConnector.height)
                .frame(maxHeight: .infinity, alignment: .bottom)
                // 颈部是画上去的装饰，不能挡住方块的点击。
                .allowsHitTesting(false)
            }

            pager()
        }
        #if os(visionOS)
        // visionOS 的控制栏是挂在窗口外面的 ornament，不占布局空间。
        .ornament(attachmentAnchor: .scene(.bottom)) {
            bottomBar()
                .glassBackgroundEffect()
        }
        #else
        .safeAreaInset(edge: .bottom) {
                if !keyboardFocus {
                    bottomBar()
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
            }
        #endif
    }

    /// 右上角那颗汉堡 —— 房间列表的入口。
    ///
    /// ## 为什么只有三条杠，名字去掉了
    ///
    /// Chris 2026-09-20：「那个字不要了，就只要三个横杠，那就省地方。」
    ///
    /// 名字**没有丢**：它就写在下面每个方块底下，当前那个还额外有玻璃材质
    /// 和颈部指着它。房间条上再写一遍是同一件事说两遍，而它占掉的是
    /// 这一行里最贵的横向空间 —— 方块行要往右滚的那部分。
    ///
    /// ⚠️ **但读屏用户会丢。** 他们看不到「哪个方块是选中的」那套视觉语言，
    /// 原来那行文字是他们唯一知道当前房间的地方。所以名字挪进
    /// `accessibilityValue` —— 屏幕上省掉，读屏里留着。
    /// （去掉可见文字＝同时去掉读屏内容，这一步很容易漏。）
    private func menuButton() -> some View {
        Button {
            roomsPresented = true
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.fg0)
                // 11 × 4 = 44pt，正好是 Apple 给的最小点击目标。
                // 图标本身只有 17pt，剩下的是「摸得着」的余量。
                .frame(width: 11 * .grid, height: 11 * .grid)
                // 跟控制栏那排按钮同一种材质。
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("房间列表"))
        .accessibilityValue(Text(rooms.activeName))
        .padding(.trailing, 4 * .grid)
    }

    /// 内容窗口。**只有这一块分页**。
    ///
    /// 窗口框是静止的，换的是里面的内容 —— 跟浏览器标签页一样：
    /// 标签移过去了，窗口还在原地。整个框跟着一起飞反而会让人以为换了个界面。
    private func pager() -> some View {
        pages()
            .background(
                RoundedRectangle(cornerRadius: CC.Radius.card, style: .continuous)
                    .fill(Self.cardFill)
            )
            .clipShape(RoundedRectangle(cornerRadius: CC.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CC.Radius.card, style: .continuous)
                    .strokeBorder(Self.cardStroke, lineWidth: Self.cardLine)
            )
            // iPad 上限宽居中，iPhone 上比屏还宽所以是空操作。见 CC.Size.contentMax。
            .frame(maxWidth: CC.Size.contentMax)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, CC.Space.screen)
            // ⚠️ **这里一点都不留。** 窗口是 VStack 里唯一会伸缩的一块，
            //    所以这一格每减一点都直接变成窗口变高。
            //    Chris 2026-09-20：「照比下面那个按住说话中间有个缝……
            //    把这两个缝给我弄没有。我给你省出来的地方不是让你留缝的，
            //    是让你把中间的框变大的。」
            //
            //    说话条本身是一块玻璃、有自己的形状，窗口是实心圆角卡片 ——
            //    两者直接相邻不会糊在一起。真要是看着贴太紧，
            //    加回 `CC.Space.hairline`（2pt）就够，别加回 10。
    }

    @ViewBuilder
    private func pages() -> some View {
        #if os(iOS)
            if isWide {
                // ⭐ **宽屏不分页。**
                //
                //    不只是「侧栏已经能切了，分页多余」—— 分页样式的
                //    `TabView` 要吃掉整块区域的**水平拖动**，而
                //    `NavigationSplitView` 在 iPad 竖屏时正是靠从左边缘
                //    往右拖来拉出侧栏的。两个手势抢同一个方向，
                //    结果不是「都能用」，是**其中一个静默失灵**。
                //
                //    ⚠️ 这条是推断，不是实测 —— 手上没有能装 iPad 的路子。
                //    但即使手势不打架，宽屏本来也不该有横滑（Mac 就没有），
                //    所以两个理由指向同一个做法，先按这个来。
                page(active)
            } else {
                touchPages()
            }
        #else
            // macOS / visionOS 没有分页样式，也没有横滑的意义 —— 直接显示当前房间。
            page(active)
        #endif
    }

    #if os(iOS)
        /// 手机上那个横滑分页器。
        @ViewBuilder
        private func touchPages() -> some View {
            // 页序和方块行一致，走 TabView 的标准分页方向：
            // 手指往左划 = 数组里的下一个 = 右边那个方块。
            //
            // 中间试过倒过来（把内容当一排实体按键、往左划取左边那个），
            // 真机上手后还是标准方向顺手 —— 它和系统相册、日历、
            // 所有分页界面是同一套肌肉记忆，独树一帜的代价比收益大。
            TabView(selection: pageSelection) {
                ForEach(rooms.slots) { slot in
                    page(slot)
                        .tag(slot.name)
                }
            }
            // 不要那排小圆点：方块行已经是更好的索引器，
            // 再来一排点就是同一件事说两遍，还占掉窗口底部一条。
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    #endif

    private func page(_ slot: CCRoomSlot, chat: Bool? = nil, showStatusStrip: Bool = true,
                      inlineQuickReply: CCPresenceDot? = nil) -> some View {
        AppView(chat: chat ?? self.chat, keyboardFocus: $keyboardFocus,
                showStatusStrip: showStatusStrip, inlineQuickReply: inlineQuickReply)
            .environmentObject(slot.session)
            .environmentObject(slot.localMedia)
            .environment(slot.micPolicy)
            // ⭐ 给这一页的几何动画 id 分区。**不分区的话相邻页会抢同一个 id** ——
            //    理由写在 `EnvironmentValues.geoScope` 上，那条是承重的。
            .environment(\.geoScope, slot.name)
            // ⭐ 把**槽位本身**注入这一页。界面读它的 @Observable 镜像属性，
            //    不再 `@EnvironmentObject` 订阅 LiveKit 那个 Session ——
            //    后者是老式对象，**读它任何一个属性就等于订阅它全部变化**。
            .environment(slot)
            // ⭐ **看不见就不画。** 三个条件里这里管前两个：
            //    是不是当前页 ＋ 场景在不在前台。
            //
            //    ⚠️ `TabView` 的分页样式为了滑动跟手，**相邻页是同时活着的** ——
            //    不挂这个闸门的话，五个房间就是五份 30fps 的柱子泵
            //    ＋ 五个每 10ms 回调一次的音频渲染器，全在画没人看的东西。
            //
            //    ⚠️ 它**只关「画」不关「听」** —— 音频照收照放，
            //    `UIBackgroundModes: audio` 就是为这个开的。
            .ccRendering(slot.name == rooms.activeName && scenePhase == .active)
    }

    /// 分页选中项。
    ///
    /// **不能直接 `$rooms.activeName`** —— 那样只改了个字符串，
    /// `activate()` 里「把旧房间的麦克风关掉、同步 config.room」全跳过了。
    /// 全进程只有一个采集设备，漏掉关麦就是两个房间同时开着麦。
    private var pageSelection: Binding<String> {
        Binding(
            get: { rooms.activeName },
            set: { rooms.activate($0) }
        )
    }

    /// 说话条 + 控制栏。键盘起来时整块让位。
    private func bottomBar() -> some View {
        // 两条同属一个玻璃容器：靠得近时系统会让两块玻璃的形状互相影响，
        // 出现/消失时也能互相融进融出，而不是各弹各的。
        VStack(spacing: CC.Space.tight) {
            GlassEffectContainer(spacing: CC.Space.snug) {
                VStack(spacing: CC.Space.snug) {
                    // bot「等你回话」时浮出两颗快捷回复（iOS 竖屏和 Mac / iPad 宽屏共用这条底栏）。
                    // 放进同一个玻璃容器：出现 / 消失时跟说话条融进融出。
                    CCQuickReplyBar(slot: active, presence: rooms.presence(for: active))
                    // 开着文字框时说话条并进输入框那一行（左边一个键切打字 / 语音，像微信），
                    // 这里不再单独占一层。Chris 2026-12-07：底部输入框、说话条、控制栏三层太厚。
                    #if os(visionOS)
                        CCTalkBar()
                    #else
                        if !chat { CCTalkBar() }
                    #endif
                    ControlBar(chat: $chat)
                }
            }
        }
        .frame(maxWidth: CC.Size.contentMax)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CC.Space.screen)
        .padding(.bottom, CC.Space.tight)
    }

    // MARK: -

    /// 错误条。
    ///
    /// ## 两个坑，14:22 那张截图上同时中了
    ///
    /// **一、它盖在柱状图正中间。** 原来整组挂在 `ZStack` 里不给对齐，
    /// 默认居中 —— 而屏幕正中间正好是可视化那块。一条「连接超时」把
    /// 唯一在动的东西整个遮住，人会以为界面死了。挪到顶上去。
    ///
    /// **二、连接恢复了它还赖着不走。** `session.error` 是粘性的，只有点叉才消。
    /// 于是一次瞬时的连接超时（同时连四个房间，其中一个慢了）会在屏幕上
    /// 留一条红色的「Connection failed」，而那个房间其实早就连上了 ——
    /// 截图里 jarvis 的方块是亮的、状态写着「在听,说吧」，红条却还在。
    ///
    /// 修法是：**连上了就自动把连接类的错误清掉**。判据用「现在连着」
    /// 而不是「过了多久」—— 后者只是把问题推迟，前者是问题本身没了。
    ///
    /// 媒体错误（麦克风拿不到）不自动清：那个不会自己好。
    @ViewBuilder
    private func errors() -> some View {
        #if !os(visionOS)
            VStack(spacing: CC.Space.tight) {
                // 断线后 app 在自己重试（`CCRooms.retryStatus`）：前几次只显示一行安静的
                // 「正在重连」，试了一阵还不行才亮红条（`CCReconnectPolicy.showsError`）。
                if !active.isConnected, let retry = rooms.retryStatus[active.name] {
                    if CCReconnectPolicy.showsError(failures: retry.failures), let error = active.connectionError {
                        ErrorView(error: error, room: active.name,
                                  retryNote: reconnectLine(retry, prefix: "还在自动重试")) {
                            active.session.dismissError()
                        }
                    } else {
                        reconnectingPill(retry)
                    }
                } else if let error = active.connectionError, !active.isConnected {
                    ErrorView(error: error, room: active.name) {
                        active.clearConnectFailure()
                        active.session.dismissError()
                    }
                }

                if let agentError = active.agentError, !active.isConnected {
                    ErrorView(error: agentError, room: active.name) { Task { await active.session.end() }}
                }

                if let mediaError = active.localMedia.error {
                    ErrorView(error: mediaError) { active.localMedia.dismissError() }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            // 连上那一刻红条要滑走，不要「啪」地消失 —— 突然消失会让人
            // 怀疑自己看错了，滑走才读得出「刚才那个问题解决了」。
            .ccAnimation(CC.Motion.snap, value: active.isConnected)
        #endif
    }

    /// 「第 N 次，X 秒后」。倒计时靠外面那层 `TimelineView` 每秒重算。
    private func reconnectLine(_ r: (failures: Int, nextAt: Date), prefix: String, now: Date = .now) -> String {
        let left = max(0, Int(r.nextAt.timeIntervalSince(now).rounded(.up)))
        return left > 0 ? "\(prefix)：第 \(r.failures + 1) 次，\(left) 秒后" : "\(prefix)：第 \(r.failures + 1) 次，正在连…"
    }

    /// 安静的重连提示：一行小字加转圈，不用红色 —— 这是「正在处理」，不是「出事了」。
    private func reconnectingPill(_ r: (failures: Int, nextAt: Date)) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: CC.Space.tight) {
                ProgressView()
                    #if !os(macOS)
                        .controlSize(.small)
                    #endif
                Text(verbatim: "\(CCBotName.display(active.name)) " + reconnectLine(r, prefix: "正在重连", now: ctx.date))
                    .font(.system(size: 13))
                    .foregroundStyle(.fg2)
            }
            .padding(.horizontal, 3 * .grid)
            .padding(.vertical, 1.5 * .grid)
            .background(.bg2, in: Capsule())
            .safeAreaPadding(4 * .grid)
        }
    }

    // MARK: - 样式

    /// 窗口和颈部共用同一套描边/填充，接缝处才不会露馅。
    ///
    /// ## 填充从「不透明白」换成了材质
    ///
    /// 原来是 `Color.bg2` —— 浅色模式下那是**纯白、不透明**。而这块窗口占了
    /// 屏幕六成以上，于是加了背景图之后整屏只剩四边一圈能看见图，
    /// 中间最大的一块还是一张白纸。Chris 装上第一版的反应是「跟之前没啥变化」，
    /// 根因一半在这儿（另一半是那层雾压太狠，见 `CCBackdrop.scrim`）。
    ///
    /// **Liquid Glass 的价值在于背后有东西可折射 —— 前提是它自己得是透的。**
    /// 一个不透明的大白块盖在背景图上，等于把折射源挡掉，剩下的玻璃
    /// （说话条、控制栏、方块）只能折射到边角那一点点图。
    ///
    /// 换成系统材质：它自带模糊和对环境色的采样，底下的图能透出来，
    /// 同时文字仍然坐在一层材质上，可读性不靠背景买单。
    ///
    /// ## 为什么颈部也得跟着换，而且必须是同一个
    ///
    /// 颈部是把方块和窗口缝成一体的那截带子。两边材质只要有一点差别，
    /// 接缝处就会出现一道边 —— 而那道边正好在最显眼的位置上。
    /// 所以 `CCTileNeckView.fill` 的类型从 `Color` 放宽成 `AnyShapeStyle`，
    /// 就是为了让它能收下同一个材质。
    #if os(macOS)
        /// Mac 上用系统分隔线色。**跟旁边系统控件颜色差一点点，
        /// 恰恰是最容易被看出来不原生的地方** —— 所以不自己调十六进制。
        private static let cardStroke = CCMacSurface.separator
        private static let cardLine: CGFloat = 1
    #else
        private static let cardStroke = Color.separator1
        private static let cardLine: CGFloat = 1.5
    #endif

    /// 窗口/颈部的填充。**四版下来只调这一个值，历史全在这儿。**
    ///
    /// | 版本 | 值 | 为什么换掉 |
    /// |---|---|---|
    /// | ① | `Color.bg2`（不透明白） | 占屏六成的大白块把折射源挡死，等于没加背景图 |
    /// | ② | `.ultraThinMaterial` × 0.62 | 反过来透过头：面板几乎不存在，文字直接压在云上 |
    /// | ③ | `.regularMaterial` × 0.88 | 还是偏透，中间态 |
    /// | ④ | **`.thickMaterial`，不乘透明度** | 现行 |
    ///
    /// 第四版是对比小米之家那套定的：**他们的卡片基本是实心的** ——
    /// 背景透不过来，卡片是「贴在」背景上的实体，不是「融进」背景。
    ///
    /// `.thickMaterial` 仍然会模糊、会采样环境色（Liquid Glass 的折射还在），
    /// 但面板本身是一块看得见、立得住的东西。
    ///
    /// ⛔ **不要再往上乘透明度了。** ②③ 两版都试过这条路，
    /// 结论是玻璃的实体感靠材质厚度，不靠把它调淡 ——
    /// 乘出来的只是「一层没擦干净的膜」，不是玻璃。
    #if os(macOS)
        /// ⚠️ **Mac 上不能用材质。** `.thickMaterial` 是半透明的 ——
        /// 它假设背后有东西（背景图）值得透出来。去掉背景图之后，
        /// 半透明只会让这块面板跟窗口底色糊在一起，边界消失。
        /// 换成实心的系统面板色，面板边界靠那 1px 线说清楚。
        private static let cardFill = AnyShapeStyle(CCMacSurface.panel)
    #else
        private static let cardFill = AnyShapeStyle(.thickMaterial)
    #endif
}

#if os(iOS)
/// 音频会话激活失败退避重试期间仍未恢复时，顶部的可见提示条（避免静默哑掉）。
private struct CCAudioRecoveryBanner: View {
    let title: String
    let detail: String?
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.slash.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button("重试", action: onRetry)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(.white))
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.gradient)
    }
}

/// 只有无喇叭蓝牙麦（如大疆 DJI Mic Mini 2）且没有其他耳机时的顶部轻提示（同一次连接只弹一次，可手动关闭）。
private struct CCMicOnlyNoticeBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.slash.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Text(verbatim: message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.92).gradient)
    }
}
#endif
