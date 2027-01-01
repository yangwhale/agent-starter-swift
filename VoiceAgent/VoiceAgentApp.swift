import LiveKit
import SwiftUI

@main
struct VoiceAgentApp: App {
    #if os(iOS)
        /// 只为界面回归的「系统键盘对照」（`-ccUITestSystemKeyboard YES` 时不许第三方键盘），平时什么都不做。见 `CCUITestAppDelegate`。
        @UIApplicationDelegateAdaptor(CCUITestAppDelegate.self) private var uiTestDelegate
    #endif
    /// 多房间连接层。连接、本地媒体、音频选项、麦克风策略现在**每个房间各一份**，
    /// 由 `CCRoomSlot` 持有 —— 上游 starter 在这里各建一个，那是单房间时代的写法。
    private let rooms: CCRooms

    /// 深浅色三档。要订阅 —— 在设置里拨了开关得立刻翻过来。
    ///
    /// 用 `@StateObject` 而不是 `@ObservedObject`：`App` 不像 View 那样会被
    /// 反复重建，`@ObservedObject` 在这一层的行为没有被文档明确保证。
    /// 包的是单例，`wrappedValue` 那个 autoclosure 只求值一次也无所谓。
    private var config: CloseCrabConfig { .shared }

    init() {
        // 诊断日志落盘（`CCDiagLog`，Chris 12-21）：最先起，后面各模块启动时打的行才落得下来。
        CCDiagBoot.start()
        let rooms = CCRooms()
        self.rooms = rooms
        #if os(iOS) && canImport(ActivityKit)
        // 锁屏 / 灵动岛实时活动：连上开、挂断关，跟着当前房间走。规则在 `CCLiveActivityPolicy`。
        CCLiveActivity.shared.attach(rooms: rooms)
        #endif
        #if os(iOS)
        // bot 举手问问题 → 本地通知（带回答按钮）。后台约 20 秒后系统就不收卡片更新了，问题不能只靠卡片。
        // 要在这里接：通知点击的 delegate 必须在启动完成前装好（见 `CCAskNotifier.attach`）。
        CCAskNotifier.shared.attach(rooms: rooms)
        #endif
        // 「用户在看 App」的全局联动（`cc.attention`）：发（Mac 键鼠 / iOS 前台）＋ 收（手机闲置计时）。
        CCAttention.shared.attach(rooms: rooms)
        // bot 名片（显示名 ＋ 头像 emoji）以服务端为准：启动拉一次名单、升级后迁移本机 emoji（见 CCBotProfileSync）。
        CCBotProfileSync.shared.attach(rooms: rooms)
        #if os(iOS)
        // 后台闲置休眠（默认 30 分钟，`CCIdleSleep`）。只在 iPhone / iPad。
        CCIdleSleep.shared.attach(rooms: rooms)
        // 耗电对照测试的每分钟打点（Debug 构建 + `-ccPowerTest YES` 才启动，见 CCPowerTest / CCPowerMeter）。
        CCPowerMeter.shared.startIfEnabled(rooms: rooms)
        #endif
        #if os(iOS) && canImport(WatchConnectivity)
        // 手表按住说话。启动就激活：手表发消息会在后台把 app 叫起来，那时候 delegate 得已经装好。
        CCWatchLink.shared.attach(rooms: rooms)
        #endif

        // ⭐ **要在连任何房间之前。** SDK 文档明确说
        //    `isAutomaticConfigurationEnabled` 得在连接前设；而且连上的那一刻
        //    就会开一次麦（见 CCAudioSessionPolicy 的类文档），晚一步就晚了。
        #if os(iOS) || os(visionOS)
        // 两件事，**故意分开装**：
        //   install()         接管音频会话（受设置里那个开关控制，可以关掉）
        //   installRecovery() 被打断之后自己爬起来（**永远装**）
        // 它们治的是两个毛病：一个是「别占着麦」，一个是「别哑掉」。
        // 绑在一个开关上的话，关掉前者会顺手把后者也关了。
        CCAudioSessionPolicy.shared.install()
        CCAudioSessionPolicy.shared.installRecovery()
        #endif
        #if os(iOS)
        // 外接麦静音键 ＝ 按住说话（`CCExternalMic`）：开机就插着的话这里进模式；之后跟着路由变化走。
        CCExternalMic.shared.start()
        // 只戴 AirPods、独占开着：耳机静音手势 ＝ 按住说话（`CCHeadsetMute`，Chris 12-22 17:46）。
        CCHeadsetMute.shared.start()
        // 外设输入事件日志（Chris 12-22，WorkBuddy 小键盘）：键盘码 / 媒体键 / 音量 / 路由 / 配件只记不动，见 CCInputProbe。
        CCInputProbe.shared.start(rooms: rooms)
        // AirPods 点头 / 摇头识别原型（Chris 12-22 21:17）：只打 [CCHeadGesture] 诊断日志，不触发任何动作。
        HeadGestureDetector.shared.start(rooms: rooms)
        // 运动采集模式（Chris 12-24 21:11）：注册 cc.label RPC，开关开着才采集，默认关不耗电。
        CCMotionCapture.shared.start(rooms: rooms)
        #endif
        #if os(iOS) || os(macOS)
        // 自动粗略位置上报（cc.loc，Chris 12-23）：省电粗定位，只传区+地点名和时区，不传坐标。
        CCLocationManager.shared.start(rooms: rooms)
        // 诊断日志远程上传（cc.diag.upload RPC + cc.diag 字节流，Chris 12-24 19:20）。
        CCDiagUploader.shared.start(rooms: rooms)
        #endif
    }

    var body: some Scene {
        // 带 id：macOS 上窗口被关掉之后，菜单栏那条 `openWindow(id:)`
        // 才叫得回来（匿名 WindowGroup 叫不回）。
        // 全平台统一给 id —— `#if` 不能把 `WindowGroup {` 的花括号劈成两半，
        // 那不是合法 Swift，而两边写两份又要维护两遍。
        WindowGroup(id: CCWindowID.main) {
            // 第 0 步原型（iOS 上 `-ccSpike YES` 才出现，见 `Chat/Spike/`）；平时就是 `CCRootView`。
            CCLaunchRoot(rooms: rooms)
                // 挂在 WindowGroup 的根上而不是 CCRootView 内部：
                // sheet 是另起一棵视图树的，挂在里层的话设置页、房间抽屉、
                // 诊断页**不会跟着变** —— 主界面深色、弹出来的表单浅色。
                .preferredColorScheme(config.appearance.colorScheme)
                // 只要说和听。
                // 摄像头和屏幕共享关掉：我们的 agent 是 Gemini Live 的语音链路，
                // 收到视频轨也没人看，留着只会在控制栏上多两个按错就要重连的按钮。
                .environment(\.voiceEnabled, true)
                .environment(\.videoEnabled, false)
                // 文字这一路留着 —— 它同时是**字幕**：控制栏上那个聊天按钮打开的
                // 就是转写记录，出问题时想知道「它到底听成了什么」全靠它。
                .environment(\.textEnabled, true)
                #if os(macOS)
                // 红黄绿挤紧收进图标栏（`CCMacWindowControls.swift`）。
                .ccCompactWindowControls()
                // 打开 closecrab://pair 链接时优先复用已有主窗口，不额外弹出第二个窗口。
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
                .onOpenURL { url in
                    _ = CloseCrabConfig.shared.handleIncomingURL(url)
                }
                .alert(
                    Text(verbatim: "设备配对"),
                    isPresented: Binding(
                        get: { config.pendingPairFeedback != nil },
                        set: { if !$0 { config.pendingPairFeedback = nil } }
                    )
                ) {
                    Button {} label: { Text(verbatim: "好") }
                } message: {
                    Text(verbatim: config.pendingPairFeedback?.message ?? "")
                }
        }
        #if os(macOS)
        // ⛔ 原来是 `900 × 900`。**正方形窗口在 Mac 上是个信号** ——
        //    它说明这个尺寸不是按内容排出来的，是随手写的。
        //    1100 × 720 大致是 3:2，跟 MacBook 屏幕一族同向，
        //    而且刚好放得下「侧栏 ＋ 内容」这个两栏结构。
        .defaultSize(width: 1100, height: 720)
        // 照微信 Mac 版：不要系统标题栏，内容顶到最上沿，红黄绿浮在最左那条图标栏顶上
        // （Chris 2026-12-09 截图）。拖窗口靠图标栏 / 搜索行 / 聊天标题栏上的 `WindowDragGesture`。
        .windowStyle(.hiddenTitleBar)
        // 内容有最大宽度（`CC.Size.contentMax`），窗口拉太宽会变成
        // 中间一条、两边全是背景图。给个下限免得被压扁，上限交给用户。
        .windowResizability(.contentMinSize)
        .commands {
            // 「房间」菜单：⌘K 去哪个房间、⌘⇧M 静音、⌘1…⌘9 直切。
            // 包一层 View 才订阅得到 —— 直接在这里读 `rooms.slots`，
            // 菜单只会在 App 构建那一刻取一次值，房间列表加载完不会刷新。
            CommandMenu("房间") { CCRoomMenuCommands(rooms: rooms) }
            // 「通话」菜单：⌘T 字幕、⌘⌥D 诊断、⌘⇧H 挂断全部。
            CommandMenu("通话") { CCCallMenuCommands(rooms: rooms) }
            // 右侧 sidebar（2026-12-14）：⌘⇧B / ⌘⌥T / ⌘⇧T / ⌃Tab / ⌘⌥M；⌘W 在 sidebar 开着时关 tab、关着时照旧关窗口。
            CommandMenu("sidebar") { CCSidebarMenuCommands(rooms: rooms) }
            CommandGroup(replacing: .saveItem) { CCCloseCommand(rooms: rooms) }
        }
        #endif
        #if os(visionOS)
        .windowStyle(.plain)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1500, height: 500)
        #endif

        #if os(macOS)
            // ⌘, —— **Mac 用户的肌肉记忆里，设置就在这个键上。**
            //
            // 原来设置只有一个入口：房间抽屉里往下翻，点一下，弹一张 sheet。
            // 那是手机的路子。Mac 上 `Settings {}` 是一个**独立窗口** ——
            // 它跟主窗口平级，可以一直开着，也不会挡住你正在看的东西。
            //
            // ⚠️ 这个场景**必须挂在 App 这一层**。写在 View 里是没有的 ——
            //    `Settings` 是 Scene 不是 View，SwiftUI 靠它自动接上
            //    「App 菜单 › 设置…」那一条和 ⌘, 这个快捷键。
            Settings {
                CloseCrabSettingsView()
                    // 跟主窗口同一套深浅色。不加的话设置窗口会跟系统走，
                    // 出现「主界面深色、设置浅色」那种拼接感。
                    .preferredColorScheme(config.appearance.colorScheme)
            }

            // 诊断盘 —— **独立窗口，⌘⌥D**。
            //
            // 它在 iOS 上是 sheet，因为手机只有一块屏。Mac 上盖成一张纸是错的：
            // 仪表盘的用法本来就是「一边盯着它、一边在主窗口里操作」，
            // 而 sheet 恰恰把这两件事变成二选一。
            //
            // `Window` 场景自动出现在「窗口」菜单里，`.keyboardShortcut`
            // 挂的就是那一条 —— 快捷键最大的问题从来不是不好用，是没人发现它存在。
            Window("诊断", id: CCWindowID.diagnostics) {
                CCDiagnosticsView()
                    // ⚠️ 独立场景**不继承主窗口的环境**，`rooms` 要自己注入。
                    //    漏了是运行时 trap 不是编译错误。
                    .environment(rooms)
                    .preferredColorScheme(config.appearance.colorScheme)
            }
            .defaultSize(width: 720, height: 600)
            .keyboardShortcut("d", modifiers: [.command, .option])

            // 菜单栏常驻。Mac 的模型是「它一直在那儿」，不是「打开→用→退出」——
            // 窗口该能关掉而助手还活着。详见 CCMenuBar.swift。
            MenuBarExtra {
                CCMenuBarContent(rooms: rooms)
            } label: {
                CCMenuBarLabel(rooms: rooms)
            }
        #endif
    }
}
