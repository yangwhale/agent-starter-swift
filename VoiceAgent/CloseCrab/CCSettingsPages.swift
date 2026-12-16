import SwiftUI
#if os(iOS)
    import UIKit
#endif

// 设置页的各个分页。结构和文案照 `docs/settings-cleanup-design.md`（2026-12-16）。
//
// 文案规矩：名称精简；说明最多一句，大多数不写；长解释放 ⓘ 或二级页。
// 原来挂在 footer 里的那些「为什么」（Liquid Glass 折射、切换钟点、抖动缓冲……）
// 是写给维护者看的，挪进了下面各处的代码注释，不再给用户念。

// MARK: - 首页（iPhone / iPad / visionOS）

#if !os(macOS)
    struct CCSettingsHome: View {
        @Bindable private var config = CloseCrabConfig.shared

        var body: some View {
            Form {
                CCAppearanceSection()
                CCSoundSection()

                Section {
                    NavigationLink {
                        CCConnectionForm()
                            .navigationTitle(Text(verbatim: "服务器与密钥"))
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent {
                            CCConnectionStatus()
                        } label: {
                            Text(verbatim: "服务器与密钥")
                        }
                    }
                } header: {
                    Text(verbatim: "连接")
                }

                Section {
                    NavigationLink {
                        CCDeveloperForm()
                            .navigationTitle(Text(verbatim: "开发者选项"))
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Text(verbatim: "开发者选项")
                    }
                } header: {
                    Text(verbatim: "高级")
                } footer: {
                    Text(verbatim: CCAppVersion.text)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                }
            }
        }
    }
#endif

// MARK: - 外观

struct CCAppearanceSection: View {
    @Bindable private var config = CloseCrabConfig.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Section {
            #if os(macOS)
                // Mac 不用二级页，菜单直接选。
                Picker(selection: $config.backdrop) {
                    ForEach(CCBackdropChoice.allCases) { choice in
                        Text(verbatim: choice.label).tag(choice)
                    }
                } label: {
                    Text(verbatim: "背景")
                }
            #else
                NavigationLink {
                    CCBackdropPicker()
                        .navigationTitle(Text(verbatim: "背景"))
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    LabeledContent {
                        Text(verbatim: config.backdrop.label)
                    } label: {
                        Text(verbatim: "背景")
                    }
                }
            #endif

            Picker(selection: $config.appearance) {
                ForEach(CCAppearance.allCases) { mode in
                    Text(verbatim: mode.label).tag(mode)
                }
            } label: {
                Text(verbatim: "深浅色")
            }
            .pickerStyle(.segmented)

            // 手写体只作用在房间名和「没设过图标时显示的首字母」上；字库里没有中文，
            // 中文自动回退系统字。字体没加载上时**必须说出来**：Font.custom 找不到字体
            // 不报错、安静退回系统字，不说的话用户只看到一个拨了没反应的开关。
            Toggle(isOn: $config.handwritten) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "房间名手写体")
                    if !CCHandFont.isAvailable {
                        Text(verbatim: "字体没加载：\(CCHandFont.lastNote)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .disabled(!CCHandFont.isAvailable)
        } header: {
            Text(verbatim: "外观")
        } footer: {
            // 六张图都是暗调的，浅色模式下要让近黑的文字活下去就得提亮，提亮就吃掉对比 ——
            // 这是物理不是 bug。只在「浅色 ＋ 有图」时提一句，不然用户会以为设了没反应。
            if scheme == .light, config.backdrop != .off {
                Text(verbatim: "背景图在深色模式下效果最好。")
            }
        }
    }
}

// MARK: - 声音与触感

struct CCSoundSection: View {
    @Bindable private var config = CloseCrabConfig.shared

    var body: some View {
        Section {
            #if os(iOS)
                // 只给 iPhone：iPad 机身没有震动马达，开关拨了没反应。
                // 震动的分档（切房间轻、静音重、长按软、双击没连上的方块给一记「不行」）见 `CCHaptics`。
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Toggle(isOn: $config.haptics) {
                        Text(verbatim: "手势震动")
                    }
                }
            #endif
            Toggle(isOn: $config.faceChime) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "bot 提示音")
                    Text(verbatim: "等你回话、干完活时叮一声")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(verbatim: "声音与触感")
        }
    }
}

// MARK: - 背景（iPhone / iPad 的二级页）

#if !os(macOS)
    /// 缩略图单选。原来那段「Liquid Glass 折射的是它背后的东西，背后是纯色的话
    /// 所有玻璃都只是半透明灰块」是选「不要背景图」的代价，留在这条注释里；
    /// 切换钟点（05:00 / 08:00 / 16:30 / 19:30，固定时钟、不算真实日出，那样要定位权限）
    /// 见 `CCSky`。
    struct CCBackdropPicker: View {
        @Bindable private var config = CloseCrabConfig.shared

        private let columns = [GridItem(.adaptive(minimum: 76), spacing: 10)]

        var body: some View {
            Form {
                Section {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(CCBackdropChoice.allCases) { choice in
                            tile(choice)
                        }
                    }
                    .padding(.vertical, 6)
                } footer: {
                    Text(verbatim: footer)
                }
            }
        }

        private var footer: String {
            let hour = Calendar.current.component(.hour, from: Date())
            let now = CCSky.phase(hour: hour).label
            return "跟着时间走：清晨、白天、黄昏、夜里各换一张，现在是「\(now)」。"
        }

        private func tile(_ choice: CCBackdropChoice) -> some View {
            let selected = config.backdrop == choice
            let hour = Calendar.current.component(.hour, from: Date())
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            return Button {
                config.backdrop = choice
            } label: {
                VStack(spacing: 4) {
                    ZStack {
                        if let name = CCSky.asset(for: choice, hour: hour) {
                            Image(name)
                                .resizable()
                                .scaledToFill()
                        } else {
                            shape.fill(.quaternary)
                            Image(systemName: "nosign").foregroundStyle(.secondary)
                        }
                    }
                    .frame(height: 96)
                    .frame(maxWidth: .infinity)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(selected ? CCChatLook.brand : .clear, lineWidth: 2.5))
                    Text(verbatim: choice.label)
                        .font(.caption)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: choice.label))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
#endif

// MARK: - 连接

/// 首页「服务器与密钥」那一行右侧的状态。出了问题首页就看得见，不用写说明。
struct CCConnectionStatus: View {
    private var config: CloseCrabConfig { .shared }
    private var directory: CCRoomDirectory { .shared }

    var body: some View {
        if config.sharedSecret.isEmpty {
            Text(verbatim: "未填密钥").foregroundStyle(.red)
        } else if directory.lastError != nil {
            Text(verbatim: "用的缓存").foregroundStyle(.orange)
        } else if directory.rooms.isEmpty {
            Text(verbatim: "还没拉到名单")
        } else {
            Text(verbatim: "\(directory.rooms.count) 个房间")
        }
    }
}

/// 服务器、密钥、房间名单、信令。iPhone / iPad 是二级页，Mac 是「连接」pane。
struct CCConnectionForm: View {
    @Bindable private var config = CloseCrabConfig.shared
    private var directory: CCRoomDirectory { .shared }
    @State private var secretInfo = false

    var body: some View {
        Form {
            // 地址：会去请求 <地址>/api/token 和 /api/rooms。原生 app 没有浏览器的登录 cookie，
            // 所以必须是 /native 那条不走 IAP 的入口。
            Section {
                LabeledContent {
                    TextField(text: $config.baseURL, prompt: Text(verbatim: CCStore.defaultBaseURL)) {
                        Text(verbatim: "地址")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccURLField()
                } label: {
                    Text(verbatim: "地址")
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        SecureField(text: $config.sharedSecret, prompt: Text(verbatim: "必填")) {
                            Text(verbatim: "密钥")
                        }
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        Button { secretInfo = true } label: {
                            Image(systemName: "info.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text(verbatim: "密钥说明"))
                    }
                } label: {
                    Text(verbatim: "密钥")
                }
            } header: {
                Text(verbatim: "服务器")
            } footer: {
                // 存失败要让人看见，不然只会在下次重启后变成莫名其妙的 401。
                if let error = CCStore.sharedSecretSaveError, !config.sharedSecret.isEmpty {
                    Text(verbatim: error).foregroundStyle(.red)
                } else {
                    Text(verbatim: "密钥只存在本机钥匙串。")
                }
            }

            // 名单**不给编辑**：由服务端的 ALLOWED_ROOMS 说了算，跟换 token 用的是同一份白名单，
            // 所以不会出现「这里列得出、那里连不上」。这一段只是让人确认 app 看到的是什么。
            Section {
                if directory.rooms.isEmpty {
                    Text(verbatim: "还没拉到名单")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(directory.rooms) { room in
                        LabeledContent {
                            if room.name == config.room {
                                Text(verbatim: "当前")
                            }
                        } label: {
                            Text(verbatim: room.name)
                        }
                    }
                }

                Button {
                    Task { await directory.refresh() }
                } label: {
                    HStack {
                        Text(verbatim: "重新拉取")
                        Spacer()
                        if directory.isRefreshing {
                            ProgressView()
                                #if !os(macOS)
                                    .controlSize(.small)
                                #endif
                        }
                    }
                }
                .disabled(directory.isRefreshing)
            } header: {
                Text(verbatim: directory.rooms.isEmpty ? "房间" : "房间（\(directory.rooms.count)）")
            } footer: {
                if let error = directory.lastError {
                    Text(verbatim: "上次拉取失败，显示的是缓存：\(error)")
                        .foregroundStyle(.orange)
                }
            }

            // 服务端返回的 serverUrl 是给浏览器用的；手机连不上那个地址时在这里填 wss://… 直连 SFU。
            Section {
                LabeledContent {
                    TextField(text: $config.signalURL, prompt: Text(verbatim: "留空＝用服务端的")) {
                        Text(verbatim: "信令地址")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccURLField()
                } label: {
                    Text(verbatim: "信令地址")
                }
            } header: {
                Text(verbatim: "高级")
            }
        }
        .alert(Text(verbatim: "密钥"), isPresented: $secretInfo) {
            Button {} label: { Text(verbatim: "好") }
        } message: {
            Text(verbatim: "对应后端的 CC_NATIVE_SECRET，不上网：每次请求只发 HMAC 签名和时间戳。服务端只收 ±300 秒内的签名，所以设备时钟要准。不填会被拒（401）。")
        }
    }
}

private extension View {
    /// URL 输入框的键盘与自动更正。`textContentType(.URL)` 只在 iOS 上有 ——
    /// macOS 的 NSTextContentType 只有用户名 / 密码 / 验证码三种，写了过不了编译。
    func ccURLField() -> some View {
        #if os(iOS)
            self
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        #else
            self.autocorrectionDisabled()
        #endif
    }
}

// MARK: - 开发者选项

/// 排障用的开关。iPhone / iPad 是二级页，Mac 是「高级」pane。
struct CCDeveloperForm: View {
    @Bindable private var config = CloseCrabConfig.shared
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
    #else
        @State private var diagPresented = false
    #endif

    var body: some View {
        Form {
            Section {
                // 诊断盘的主入口仍在房间页工具栏（iPhone / iPad）和 ⌘⌥D（Mac）：
                // 「它不是设置，是仪表」，真出问题时要一点就到。这里只是多一个入口。
                Button {
                    #if os(macOS)
                        openWindow(id: CCWindowID.diagnostics)
                    #else
                        diagPresented = true
                    #endif
                } label: {
                    Text(verbatim: "打开诊断盘")
                }

                // 控制栏上方显示抖动缓冲深度和丢包率（`CCNetReadout`）。信号差时用来分辨
                // 「缓冲没涨上去」还是「整段断流」—— 听起来一样，处理方式相反。平时关着。
                Toggle(isOn: $config.netReadout) {
                    Text(verbatim: "显示网络读数")
                }
            } header: {
                Text(verbatim: "诊断")
            }

            Section {
                #if os(macOS)
                    CCVoiceProcessingPicker()
                #else
                    NavigationLink {
                        Form { CCVoiceProcessingPicker() }
                            .navigationTitle(Text(verbatim: "回声消除"))
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent {
                            Text(verbatim: config.voiceProcessing.ccShortLabel)
                        } label: {
                            Text(verbatim: "回声消除")
                        }
                    }
                #endif

                #if os(iOS) || os(visionOS)
                    // 原名「不说话时让出麦克风」（2026-12-16 改名）。它实际是整套自管音频会话的总闸：
                    // 关掉的话 `CCAudioSessionPolicy.install()` 整个不装，独占音频、连房不开麦
                    // （`CCRooms.connectsWithoutMic`）一起退回 SDK 默认 —— 只要这次连接里录过一次音，
                    // 麦克风就一直被占着直到断开。开着时闭麦期间别的 App（比如语音输入法）
                    // 能立刻拿到麦克风，代价是重新开口要等一下引擎重启。
                    Toggle(isOn: $config.releaseMicWhenIdle) {
                        Text(verbatim: "自管音频会话")
                    }
                #endif
            } header: {
                Text(verbatim: "音频")
            } footer: {
                #if os(iOS) || os(visionOS)
                    Text(verbatim: "关掉会退回 SDK 默认行为，独占音频也一起失效。重启后生效。")
                #endif
            }
        }
        #if !os(macOS)
        .sheet(isPresented: $diagPresented) {
            CCDiagnosticsView()
        }
        #endif
    }
}

/// 回声消除三档。**默认软件那档**：bot 的声音从扬声器出来又被麦克风收回去，
/// 实测 WebRTC 这套消得更干净；但它跑在 CPU 上、只在说话时启动，「一开口手机就热」多半是它。
/// 系统那档走专用芯片最省电；自动那档你不知道此刻用的是哪套，排查回声时别用它。
/// 改完立刻对所有房间生效，不用重连（经 `onVoiceProcessingChanged` 扇出去）。
///
/// ⚠️ 它只作用在 LiveKit 实时麦克风轨上；按住说话 2026-12-07 起走 `AVAudioRecorder`，不受它管。
struct CCVoiceProcessingPicker: View {
    @Bindable private var config = CloseCrabConfig.shared

    var body: some View {
        Picker(selection: $config.voiceProcessing) {
            row(.software, "软件（默认）", "回声消得最干净，费电")
            row(.platform, "系统", "最省电，回声可能多一点")
            row(.automatic, "自动", "系统优先，不行再用软件")
        } label: {
            Text(verbatim: "回声消除")
        }
        .pickerStyle(.inline)
    }

    private func row(_ mode: VoiceProcessingMode, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
            Text(verbatim: detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .tag(mode)
    }
}

extension VoiceProcessingMode {
    /// 首页那一行右侧显示的短名。
    var ccShortLabel: String {
        switch self {
        case .software: "软件"
        case .platform: "系统"
        case .automatic: "自动"
        }
    }
}

// MARK: - 版本

enum CCAppVersion {
    /// 页脚那行灰字：「CloseCrab 1.0 (1)」。
    static var text: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "CloseCrab \(short) (\(build))"
    }
}

// MARK: - Mac「外观」pane

#if os(macOS)
    struct CCAppearanceForm: View {
        var body: some View {
            Form {
                CCAppearanceSection()
                CCSoundSection()
            }
        }
    }
#endif
