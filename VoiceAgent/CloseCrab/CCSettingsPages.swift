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
        var body: some View {
            Form {
                CCAppearanceSection()
                CCSoundSection()
                #if os(iOS)
                    CCIdleSleepSection()
                #endif

                Section {
                    NavigationLink(value: CCSettingsRoute.connection) {
                        LabeledContent {
                            CCConnectionStatus()
                        } label: {
                            Text(verbatim: "服务器与密钥")
                        }
                    }
                } header: {
                    Text(verbatim: "连接")
                }

                CCAdvancedSection()
            }
        }
    }
#endif

#if !os(macOS)
    /// 设置的二级页。值导航，好让 `CloseCrabSettingsView` 知道现在在不在二级页（见 `ccSubpage`）。
    enum CCSettingsRoute: Hashable {
        case connection
        case backdrop

        @ViewBuilder
        var page: some View {
            switch self {
            case .connection:
                CCConnectionForm()
                    .navigationTitle(Text(verbatim: "服务器与密钥"))
                    .navigationBarTitleDisplayMode(.inline)
            case .backdrop:
                CCBackdropPicker()
                    .navigationTitle(Text(verbatim: "背景"))
                    .navigationBarTitleDisplayMode(.inline)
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
                NavigationLink(value: CCSettingsRoute.backdrop) {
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
            #if os(iOS)
                CCVoiceModeControl()
                    .padding(.vertical, 4)
                Toggle(isOn: $config.headGestureRequireDouble) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "手势需连做两次")
                        Text(verbatim: "点头连点两下、摇头左右两次才触发，减少误触")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $config.motionCaptureMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "运动采集模式")
                        Text(verbatim: "50Hz 记录耳机与手机原始运动数据并打标签，关掉即停止省电")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            #elseif os(macOS)
                CCVoiceModeControl()
                    .padding(.vertical, 2)
            #endif
        } header: {
            Text(verbatim: "声音与触感")
        }
    }
}

/// 三档语音模式选择器（默认模式 / 语音常开 / 头部控制）+ 一行动态说明 + 头部控制四手势独立勾选。
/// 设置页「声音与触感」与聊天页右上角弹出层（`CCChatMenu`）共用同一份视图，点击选项当场刷新状态且不自动收起。
struct CCVoiceModeControl: View {
    var body: some View {
        #if os(iOS)
            let audioPolicy = CCAudioSessionPolicy.shared
            VStack(alignment: .leading, spacing: 10) {
                Picker(selection: Binding(
                    get: { audioPolicy.voiceMode },
                    set: { audioPolicy.setVoiceMode($0) }
                )) {
                    ForEach(CCVoiceMode.allCases) { mode in
                        Text(verbatim: mode.label).tag(mode)
                    }
                } label: {
                    Text(verbatim: "语音模式")
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(verbatim: audioPolicy.voiceMode.shortNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if audioPolicy.voiceMode == .headControl {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        CCGestureCheckChip(
                            title: "点头",
                            subtitle: "说话 / 发送",
                            isOn: audioPolicy.headGestureNod
                        ) {
                            audioPolicy.setHeadGesture(nod: !audioPolicy.headGestureNod)
                        }
                        CCGestureCheckChip(
                            title: "摇头",
                            subtitle: "跳过音频",
                            isOn: audioPolicy.headGestureShake
                        ) {
                            audioPolicy.setHeadGesture(shake: !audioPolicy.headGestureShake)
                        }
                        CCGestureCheckChip(
                            title: "摆头",
                            subtitle: "选推荐项",
                            isOn: audioPolicy.headGestureWobble
                        ) {
                            audioPolicy.setHeadGesture(wobble: !audioPolicy.headGestureWobble)
                        }
                        CCGestureCheckChip(
                            title: "画圈",
                            subtitle: "重播",
                            isOn: audioPolicy.headGestureCircle
                        ) {
                            audioPolicy.setHeadGesture(circle: !audioPolicy.headGestureCircle)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: audioPolicy.voiceMode)
        #elseif os(macOS)
            // Mac 没有外接麦物理静音键和耳机头部姿态接口，只展示实际可用的「默认模式」并一行说明原因。
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: "语音模式")
                    Spacer()
                    Text(verbatim: CCVoiceMode.defaultMode.label)
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: "按住按钮说话；语音常开与头部控制仅支持 iPhone / iPad")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        #endif
    }
}

#if os(iOS)
    /// 「头部控制」档下的单个可勾选手势按钮（点击即独立开关并持久化）。
    private struct CCGestureCheckChip: View {
        let title: String
        let subtitle: String
        let isOn: Bool
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isOn ? CCChatLook.brand : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(verbatim: subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isOn ? CCChatLook.brand.opacity(0.12) : Color.secondary.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isOn ? CCChatLook.brand.opacity(0.55) : Color.secondary.opacity(0.22), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(title)（\(subtitle)）"))
            .accessibilityValue(Text(verbatim: isOn ? "已勾选" : "未勾选"))
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }
#endif

// MARK: - 省电：后台闲置休眠（iPhone / iPad）

#if os(iOS)
    /// 后台闲置多久让 App 休眠（`CCIdleSleep`，Chris 12-19）。规则在 `CCIdleSleepPolicy`：
    /// 只算用户的动作（任何一台 App 上的操作都算，见 `CCAttentionRules`），bot 忙不忙不管；
    /// 休眠后断开所有房间、交还音频，回到 App 自动重连并补回消息。
    struct CCIdleSleepSection: View {
        @Bindable private var config = CloseCrabConfig.shared

        var body: some View {
            Section {
                Picker(selection: $config.idleSleep) {
                    ForEach(CCIdleSleepPolicy.Choice.allCases) { c in
                        Text(verbatim: c.label).tag(c)
                    }
                } label: {
                    Text(verbatim: "后台闲置后休眠")
                }
            } header: {
                Text(verbatim: "省电")
            } footer: {
                Text(verbatim: "在后台这么久没有操作（任何一台设备上的都算），就断开连接让手机休眠；打开 App 自动重连、补回消息。休眠期间收不到提醒。")
            }
        }
    }
#endif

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

/// 服务器、密钥、信令、房间名单。iPhone / iPad 是二级页，Mac 是「连接」pane。
struct CCConnectionForm: View {
    @Bindable private var config = CloseCrabConfig.shared
    private var directory: CCRoomDirectory { .shared }
    @State private var secretInfo = false

    /// 哪个输入框在编辑。变了就把那一行滚到屏幕中间 —— 不靠 Form 自己躲键盘，
    /// 那条路被外面挂的东西一挡就失效（Chris 2026-12-16 18:28：信令地址被盖住只露半行）。
    private enum Field: Hashable { case address, secret, signal }
    @FocusState private var focus: Field?

    var body: some View {
        ScrollViewReader { proxy in
            form
                .onChange(of: focus) { _, field in
                    guard let field else { return }
                    // 等键盘升起、可视区缩小之后再滚，不然滚的是键盘出来之前的位置。
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        withAnimation { proxy.scrollTo(field, anchor: .center) }
                    }
                }
        }
    }

    private var form: some View {
        Form {
            // 地址：会去请求 <地址>/api/token 和 /api/rooms。原生 app 没有浏览器的登录 cookie，
            // 所以必须是 /native 那条不走 IAP 的入口。
            //
            // 信令地址并进这一组（原来在页底单独一组「高级」，跟设置首页的「高级」重名，
            // 而且放在页底一编辑就被键盘挡）。服务端返回的 serverUrl 是给浏览器用的；
            // 手机连不上那个地址时在这里填 wss://… 直连 SFU，平时留空。
            Section {
                LabeledContent {
                    TextField(text: $config.baseURL, prompt: Text(verbatim: CCStore.defaultBaseURL)) {
                        Text(verbatim: "地址")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccURLField()
                    .focused($focus, equals: .address)
                } label: {
                    Text(verbatim: "地址")
                }
                .id(Field.address)

                LabeledContent {
                    HStack(spacing: 8) {
                        SecureField(text: $config.sharedSecret, prompt: Text(verbatim: "必填")) {
                            Text(verbatim: "密钥")
                        }
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .focused($focus, equals: .secret)
                        Button { secretInfo = true } label: {
                            Image(systemName: "info.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text(verbatim: "密钥说明"))
                    }
                } label: {
                    Text(verbatim: "密钥")
                }
                .id(Field.secret)

                LabeledContent {
                    TextField(text: $config.signalURL, prompt: Text(verbatim: "一般不用填")) {
                        Text(verbatim: "信令地址")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccURLField()
                    .focused($focus, equals: .signal)
                } label: {
                    Text(verbatim: "信令地址")
                }
                .id(Field.signal)
            } header: {
                Text(verbatim: "服务器")
            } footer: {
                // 存失败要让人看见，不然只会在下次重启后变成莫名其妙的 401。
                if let error = CCStore.sharedSecretSaveError, !config.sharedSecret.isEmpty {
                    Text(verbatim: error).foregroundStyle(.red)
                } else {
                    Text(verbatim: "密钥只存在本机钥匙串。信令地址留空＝用服务端给的。")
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
                            Text(verbatim: CCBotName.display(room.name))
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
        }
        #if !os(macOS)
        // 列表往下拖就收键盘，跟系统设置一样。
        .scrollDismissesKeyboard(.interactively)
        #endif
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

// MARK: - 高级

/// 首页最底下的「高级」组。原设计是「高级 › 开发者选项」二级页，Chris 2026-12-16 18:17
/// 删掉网络读数和「不说话时让出麦克风」两个开关之后，那页只剩回声消除一项，就直接并进这一组了。
/// Mac 上它是「高级」pane 的内容（`CCAdvancedForm`）。
struct CCAdvancedSection: View {
    @Bindable private var config = CloseCrabConfig.shared
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
    #else
        @State private var diagPresented = false
    #endif

    var body: some View {
        Section {
            // 「回声消除」三档开关 12-21 10:26 从设置页拿掉（Chris）：它只作用于 LiveKit 实时麦克风轨，
            // 只有已归档的「语音常开」用得到；按住说话走 AVAudioRecorder 不受它管，且按下即暂停播放、没有回声可消。
            // 配置值 `CloseCrabConfig.voiceProcessing` 保留（沿用已存的选择 / 默认值），哪天捡回语音常开再把开关放出来。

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
        } header: {
            Text(verbatim: "高级")
        } footer: {
            #if !os(macOS)
                Text(verbatim: CCAppVersion.text)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            #endif
        }
        #if !os(macOS)
        .sheet(isPresented: $diagPresented) {
            CCDiagnosticsView()
        }
        #endif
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

// MARK: - Mac 的「外观」「高级」pane

#if os(macOS)
    struct CCAdvancedForm: View {
        var body: some View {
            Form {
                CCAdvancedSection()
                Section {
                    LabeledContent {
                        Text(verbatim: CCAppVersion.text)
                    } label: {
                        Text(verbatim: "版本")
                    }
                }
            }
        }
    }

    struct CCAppearanceForm: View {
        var body: some View {
            Form {
                CCAppearanceSection()
                CCSoundSection()
            }
        }
    }
#endif
