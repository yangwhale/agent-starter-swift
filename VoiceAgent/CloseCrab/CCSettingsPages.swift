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
        var onOpenDiagnostics: () -> Void = {}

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

                CCAdvancedSection(onOpenDiagnostics: onOpenDiagnostics)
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
                        Text(verbatim: "低灵敏度")
                        Text(verbatim: "开：点头、摇头、摆头要一去一回做完整才算，先往哪边都行，不容易误触；关：半个动作就触发，更灵敏但容易误触")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(CCAudioSessionPolicy.shared.voiceMode != .headControl)
                Toggle(isOn: $config.headGestureDebugBubble) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "显示头部动作调试信息")
                        Text(verbatim: "识别到头部动作时在聊天框写一条本地调试气泡；关掉不影响诊断日志")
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

/// 三档语音模式菜单与设置卡片的自适应配色（深色 / 浅色双端一致）。
///
/// 设计原则（Chris 2026-12-27 19:38）：
/// - popover 底层不透明（彻底挡住身后绿色语音气泡、白色文件卡片与蓝点，杜绝透色造成「未选中行看起来发绿」的误判）；
/// - 绿色只给「当前选中」那一行及「头部控制」下已勾选的手势用，未选中项一律中性灰；
/// - 非「头部控制」档下的四格手势保持置灰不可点，绝不叠加双重降透明度（旧版 `.secondary` + `.opacity(0.48)` 仅 ~24%），
///   保证标题、说明与已勾/未勾状态在深浅色下都清晰可辨。
enum CCVoiceModePalette {
    /// popover 实心面板底色（完全不透身后气泡与卡片）。
    static let popoverSurface = Color.ccAdaptive(
        light: Color(white: 0.975),
        dark: Color(white: 0.115)
    )

    static let selectedFill = Color.ccAdaptive(
        light: CCChatLook.brand.opacity(0.14),
        dark: CCChatLook.brand.opacity(0.20)
    )
    static let selectedStroke = Color.ccAdaptive(
        light: CCChatLook.brand.opacity(0.80),
        dark: CCChatLook.brand.opacity(0.85)
    )
    static let unselectedFill = Color.ccAdaptive(
        light: Color(white: 0.925),
        dark: Color(white: 0.185)
    )
    static let unselectedStroke = Color.ccAdaptive(
        light: Color(white: 0.82),
        dark: Color(white: 0.30)
    )
    static let failedFill = Color.ccAdaptive(
        light: Color.orange.opacity(0.14),
        dark: Color.orange.opacity(0.20)
    )

    static let rowTitleSelected = Color.ccAdaptive(
        light: Color(white: 0.08),
        dark: Color(white: 0.97)
    )
    static let rowTitleUnselected = Color.ccAdaptive(
        light: Color(white: 0.15),
        dark: Color(white: 0.90)
    )
    static let rowSubtitle = Color.ccAdaptive(
        light: Color(white: 0.38),
        dark: Color(white: 0.70)
    )
    static let radioUnselected = Color.ccAdaptive(
        light: Color(white: 0.50),
        dark: Color(white: 0.58)
    )

    static let chipActiveCheckedFill = Color.ccAdaptive(
        light: CCChatLook.brand.opacity(0.13),
        dark: CCChatLook.brand.opacity(0.20)
    )
    static let chipActiveCheckedStroke = Color.ccAdaptive(
        light: CCChatLook.brand.opacity(0.70),
        dark: CCChatLook.brand.opacity(0.78)
    )
    static let chipActiveUncheckedFill = Color.ccAdaptive(
        light: Color(white: 0.925),
        dark: Color(white: 0.185)
    )
    static let chipActiveUncheckedStroke = Color.ccAdaptive(
        light: Color(white: 0.82),
        dark: Color(white: 0.30)
    )

    /// 未启用态（非「头部控制」档）：保持灰色不可点，但不叠 `.opacity(...)`，拉高文字与勾选图标对比度。
    static let chipDisabledFill = Color.ccAdaptive(
        light: Color(white: 0.935),
        dark: Color(white: 0.165)
    )
    static let chipDisabledCheckedStroke = Color.ccAdaptive(
        light: Color(white: 0.72),
        dark: Color(white: 0.38)
    )
    static let chipDisabledUncheckedStroke = Color.ccAdaptive(
        light: Color(white: 0.84),
        dark: Color(white: 0.27)
    )
    static let chipDisabledCheckedIcon = Color.ccAdaptive(
        light: Color(white: 0.40),
        dark: Color(white: 0.68)
    )
    static let chipDisabledUncheckedIcon = Color.ccAdaptive(
        light: Color(white: 0.66),
        dark: Color(white: 0.42)
    )
    static let chipDisabledTitle = Color.ccAdaptive(
        light: Color(white: 0.32),
        dark: Color(white: 0.78)
    )
    static let chipDisabledSubtitle = Color.ccAdaptive(
        light: Color(white: 0.42),
        dark: Color(white: 0.62)
    )
}

/// 竖排三档语音模式选择器（默认 / 语音常开 / 头部控制）+ 固定常驻的四手势独立勾选。
///
/// 设计要点（Chris 2026-12-27 17:55）：
/// - 三档一行一档竖排，选中行高亮，其余两行普通样式；
/// - 四个手势（点头 / 摇头 / 摆头 / 画圈）固定展示在「头部控制」下方，不随档位展开/收起；
///   选「头部控制」时可勾选，选另两档时置灰不可点但保留原勾选状态可见；
/// - 切档过程按真实音频路由 / `CCHeadsetMute` / 常开引擎状态显示转圈、已接通 ✓ / 已断开 ✓（1s）、或切换失败点此重试；
/// - 设置页「声音与触感」与聊天页右上角持久 popover 共用同一份视图。
struct CCVoiceModeControl: View {
    var body: some View {
        #if os(iOS)
            let audioPolicy = CCAudioSessionPolicy.shared
            let headControlOn = audioPolicy.voiceMode == .headControl
            VStack(alignment: .leading, spacing: 8) {
                ForEach(CCVoiceMode.allCases) { mode in
                    CCVoiceModeRow(
                        mode: mode,
                        isSelected: audioPolicy.voiceMode == mode,
                        transition: audioPolicy.transitionPhase,
                        yieldedHint: (audioPolicy.voiceMode == mode) ? audioPolicy.yieldedHint : nil
                    ) {
                        audioPolicy.setVoiceMode(mode)
                    }

                    // 四个手势勾选框固定放在「头部控制」下方，永不折叠，非头部控制档置灰保留原勾选状态。
                    if mode == .headControl {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                            spacing: 8
                        ) {
                            CCGestureCheckChip(
                                title: "点头",
                                subtitle: "说话 / 发送",
                                isOn: audioPolicy.headGestureNod,
                                enabled: headControlOn
                            ) {
                                audioPolicy.setHeadGesture(nod: !audioPolicy.headGestureNod)
                            }
                            CCGestureCheckChip(
                                title: "摇头",
                                subtitle: "跳过音频",
                                isOn: audioPolicy.headGestureShake,
                                enabled: headControlOn
                            ) {
                                audioPolicy.setHeadGesture(shake: !audioPolicy.headGestureShake)
                            }
                            CCGestureCheckChip(
                                title: "摆头",
                                subtitle: "选推荐项",
                                isOn: audioPolicy.headGestureWobble,
                                enabled: headControlOn
                            ) {
                                audioPolicy.setHeadGesture(wobble: !audioPolicy.headGestureWobble)
                            }
                            CCGestureCheckChip(
                                title: "画圈",
                                subtitle: "重播",
                                isOn: audioPolicy.headGestureCircle,
                                enabled: headControlOn
                            ) {
                                audioPolicy.setHeadGesture(circle: !audioPolicy.headGestureCircle)
                            }
                        }
                        .padding(.leading, 8)
                        .padding(.top, 2)
                    }
                }
            }
        #elseif os(macOS)
            // Mac 没有 HFP 耳机静音手势与外接麦静音键，只展示实际可用的「默认」档并一行说明原因。
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CCChatLook.brand)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: CCVoiceMode.defaultMode.rowTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(CCVoiceModePalette.rowTitleSelected)
                        Text(verbatim: "按住按钮说话；语音常开与头部控制仅支持 iPhone / iPad")
                            .font(.caption)
                            .foregroundStyle(CCVoiceModePalette.rowSubtitle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(CCVoiceModePalette.selectedFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(CCVoiceModePalette.selectedStroke, lineWidth: 1.3)
                )
            }
        #endif
    }
}

#if os(iOS)
    /// 竖排三档里的单行按钮：选中行用品牌绿高亮，未选中行保持纯中性灰，右侧按真实音频切档状态显示转圈、已接通/已断开或失败重试。
    private struct CCVoiceModeRow: View {
        let mode: CCVoiceMode
        let isSelected: Bool
        let transition: CCAudioRecoveryRules.VoiceModeTransition.Phase
        let yieldedHint: String?
        let action: () -> Void

        private var isFailedHere: Bool {
            if case let .failed(_, target, _, _) = transition { return target == mode }
            return false
        }

        private var strokeColor: Color {
            if isFailedHere { return .orange }
            return isSelected ? CCVoiceModePalette.selectedStroke : CCVoiceModePalette.unselectedStroke
        }

        private var fillColor: Color {
            if isFailedHere { return CCVoiceModePalette.failedFill }
            return isSelected ? CCVoiceModePalette.selectedFill : CCVoiceModePalette.unselectedFill
        }

        var body: some View {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(
                                isFailedHere
                                    ? Color.orange
                                    : (isSelected ? CCChatLook.brand : CCVoiceModePalette.radioUnselected)
                            )
                        Text(verbatim: mode.rowTitle)
                            .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? CCVoiceModePalette.rowTitleSelected : CCVoiceModePalette.rowTitleUnselected)
                        Spacer(minLength: 8)
                        statusBadge
                    }
                    Text(verbatim: yieldedHint ?? mode.shortNote)
                        .font(.caption)
                        .foregroundStyle(yieldedHint != nil ? CCVoiceModePalette.rowSubtitle : CCVoiceModePalette.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 24)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(fillColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(strokeColor, lineWidth: isSelected || isFailedHere ? 1.4 : 0.8)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(mode.rowTitle)：\(mode.shortNote)"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }

        @ViewBuilder
        private var statusBadge: some View {
            switch transition {
            case let .switching(_, _, target, label, _) where target == mode:
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(verbatim: label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(CCChatLook.brand)
                }
            case let .succeeded(_, target, label, _) where target == mode:
                Text(verbatim: label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(CCChatLook.brand)
            case let .failed(_, target, _, _) where target == mode:
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                    Text(verbatim: "切换失败，点此重试")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.orange)
            default:
                if yieldedHint != nil {
                    Text(verbatim: "已让出")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(CCVoiceModePalette.rowSubtitle)
                } else {
                    EmptyView()
                }
            }
        }
    }

    /// 「头部控制」档下的单个可勾选手势按钮（固定常驻；非头部控制档置灰不可点，高对比保留原勾选显示）。
    private struct CCGestureCheckChip: View {
        let title: String
        let subtitle: String
        let isOn: Bool
        let enabled: Bool
        let action: () -> Void

        private var iconColor: Color {
            if enabled {
                return isOn ? CCChatLook.brand : CCVoiceModePalette.radioUnselected
            }
            return isOn ? CCVoiceModePalette.chipDisabledCheckedIcon : CCVoiceModePalette.chipDisabledUncheckedIcon
        }

        private var titleColor: Color {
            if enabled {
                return isOn ? CCVoiceModePalette.rowTitleSelected : CCVoiceModePalette.rowTitleUnselected
            }
            return CCVoiceModePalette.chipDisabledTitle
        }

        private var subtitleColor: Color {
            enabled ? CCVoiceModePalette.rowSubtitle : CCVoiceModePalette.chipDisabledSubtitle
        }

        private var fillColor: Color {
            if enabled {
                return isOn ? CCVoiceModePalette.chipActiveCheckedFill : CCVoiceModePalette.chipActiveUncheckedFill
            }
            return CCVoiceModePalette.chipDisabledFill
        }

        private var strokeColor: Color {
            if enabled {
                return isOn ? CCVoiceModePalette.chipActiveCheckedStroke : CCVoiceModePalette.chipActiveUncheckedStroke
            }
            return isOn ? CCVoiceModePalette.chipDisabledCheckedStroke : CCVoiceModePalette.chipDisabledUncheckedStroke
        }

        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(iconColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(titleColor)
                        Text(verbatim: subtitle)
                            .font(.caption2)
                            .foregroundStyle(subtitleColor)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(fillColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(strokeColor, lineWidth: (enabled && isOn) ? 1.2 : 1.0)
                )
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel(Text(verbatim: "\(title)（\(subtitle)）"))
            .accessibilityValue(Text(verbatim: isOn ? (enabled ? "已勾选" : "已勾选（仅头部控制生效）") : "未勾选"))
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
        if !config.isDevicePaired, config.sharedSecret.isEmpty {
            Text(verbatim: "未配对").foregroundStyle(.red)
        } else if directory.lastErrorRequiresRepairing {
            Text(verbatim: "请重新配对").foregroundStyle(.red)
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
    @State private var confirmUnpair = false
    @State private var showLegacySecret = false
    @State private var manualDeviceID = ""
    @State private var manualDeviceSecret = ""
    @State private var showManualPairing = false
    @State private var pairFeedback: CloseCrabConfig.PairFeedback?
    #if os(iOS)
        @State private var scannerPresented = false
        @State private var pendingScanAlert: CloseCrabConfig.PairFeedback?
        @State private var scanAlert: CloseCrabConfig.PairFeedback?
    #endif

    /// 哪个输入框在编辑。变了就把那一行滚到屏幕中间 —— 不靠 Form 自己躲键盘，
    /// 那条路被外面挂的东西一挡就失效（Chris 2026-12-16 18:28：信令地址被盖住只露半行）。
    private enum Field: Hashable { case deviceID, deviceSecret, address, secret, signal }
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
        .onAppear {
            #if !os(iOS)
                if !config.isDevicePaired { showManualPairing = true }
            #endif
        }
        #if os(iOS)
            // 挂在 Form 外层，避免 Section 懒加载复用把弹层立刻收起；alert 等 dismiss 结束后再弹，避免撞 UIKit 转场。
            .fullScreenCover(isPresented: $scannerPresented, onDismiss: {
                if let pending = pendingScanAlert {
                    pendingScanAlert = nil
                    scanAlert = pending
                }
            }) {
                CCPairQRScannerSheet { feedback in
                    pairFeedback = feedback
                    pendingScanAlert = feedback
                }
            }
            .alert(
                Text(verbatim: scanAlert?.isError == true ? "配对失败" : "配对成功"),
                isPresented: Binding(
                    get: { scanAlert != nil },
                    set: { if !$0 { scanAlert = nil } }
                )
            ) {
                Button {} label: { Text(verbatim: "好") }
            } message: {
                Text(verbatim: scanAlert?.message ?? "")
            }
        #endif
    }

    private var form: some View {
        Form {
            pairingSection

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

                if config.isDevicePaired {
                    DisclosureGroup(isExpanded: $showLegacySecret) {
                        legacySecretRow
                    } label: {
                        Text(verbatim: "旧共享密钥（过渡期）")
                    }
                    .onChange(of: showLegacySecret) { _, expanded in
                        if expanded { config.loadSharedSecretIfNeeded() }
                    }
                } else {
                    legacySecretRow
                }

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

            #if os(macOS)
                CCLocalStackSection()
            #endif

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
            Text(verbatim: "优先使用上方「配对设备」的按设备密钥。此处对应后端旧的 CC_NATIVE_SECRET，仅作过渡期保留；每次请求只发 HMAC 签名和时间戳（±300 秒内，请保持设备时钟准确）。")
        }
        .alert(Text(verbatim: "取消设备配对？"), isPresented: $confirmUnpair) {
            Button(role: .destructive) {
                config.clearDevicePairing()
                pairFeedback = CloseCrabConfig.PairFeedback(message: "已取消配对", isError: false)
            } label: {
                Text(verbatim: "取消配对")
            }
            Button(role: .cancel) {} label: { Text(verbatim: "保留") }
        } message: {
            Text(verbatim: "将从本机钥匙串移除设备密钥。过渡期内若保留了旧共享密钥会自动退回，否则无法取票。")
        }
    }

    private var legacySecretRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                SecureField(
                    text: $config.sharedSecret,
                    prompt: Text(verbatim: config.isDevicePaired ? "过渡期保留" : "必填")
                ) {
                    Text(verbatim: "共享密钥")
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
            Text(verbatim: config.isDevicePaired ? "共享密钥" : "共享密钥（旧）")
        }
        .id(Field.secret)
    }

    private var pairingSection: some View {
        Section {
            LabeledContent {
                if config.isDevicePaired {
                    Text(verbatim: config.deviceID)
                        .foregroundStyle(.green)
                } else {
                    Text(verbatim: "未配对")
                        .foregroundStyle(.secondary)
                }
            } label: {
                Text(verbatim: "当前设备")
            }

            #if os(iOS)
                Button {
                    scannerPresented = true
                } label: {
                    Label {
                        Text(verbatim: config.isDevicePaired ? "重新扫码配对" : "扫码配对")
                    } icon: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                }
            #endif

            DisclosureGroup(isExpanded: $showManualPairing) {
                LabeledContent {
                    TextField(text: $manualDeviceID, prompt: Text(verbatim: "1–64 位字母数字 _ -")) {
                        Text(verbatim: "设备 ID")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccCodeField()
                    .focused($focus, equals: .deviceID)
                } label: {
                    Text(verbatim: "设备 ID")
                }
                .id(Field.deviceID)

                LabeledContent {
                    SecureField(text: $manualDeviceSecret, prompt: Text(verbatim: "64 位小写 hex")) {
                        Text(verbatim: "设备密钥")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccCodeField()
                    .focused($focus, equals: .deviceSecret)
                } label: {
                    Text(verbatim: "设备密钥")
                }
                .id(Field.deviceSecret)

                Button {
                    if let err = config.pairDevice(deviceID: manualDeviceID, secret: manualDeviceSecret) {
                        pairFeedback = CloseCrabConfig.PairFeedback(message: err, isError: true)
                    } else {
                        pairFeedback = CloseCrabConfig.PairFeedback(message: "已配对设备 \(config.deviceID)", isError: false)
                        manualDeviceID = ""
                        manualDeviceSecret = ""
                        showManualPairing = false
                    }
                } label: {
                    Text(verbatim: "保存设备凭据")
                }
                .disabled(
                    manualDeviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || manualDeviceSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            } label: {
                Text(verbatim: "手动填写设备 ID 与密钥")
            }

            if config.isDevicePaired {
                Button(role: .destructive) {
                    confirmUnpair = true
                } label: {
                    Text(verbatim: "取消配对")
                }
            }
        } header: {
            Text(verbatim: "配对设备")
        } footer: {
            if let feedback = pairFeedback {
                Text(verbatim: feedback.message)
                    .foregroundStyle(feedback.isError ? .red : .green)
            } else {
                #if os(iOS)
                    Text(verbatim: "密钥仅存本机钥匙串，不经 iCloud 同步。请使用「扫码配对」扫描终端二维码，或手动填写。")
                #else
                    Text(verbatim: "密钥仅存本机钥匙串，不经 iCloud 同步。请在本机运行 show-secret 后手动填写设备 ID 与密钥。")
                #endif
            }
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

    func ccCodeField() -> some View {
        #if os(iOS) || os(visionOS)
            self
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
        var onOpenDiagnostics: () -> Void = {}
    #endif

    var body: some View {
        Section {
            Toggle(isOn: $config.forceRelay) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "强制走中继（TURN）")
                    Text(verbatim: "不试 UDP 直连，媒体经 TURN 中继（默认关）。切换后需重连房间生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // 「回声消除」三档开关 12-21 10:26 从设置页拿掉（Chris）：它只作用于 LiveKit 实时麦克风轨，
            // 只有已归档的「语音常开」用得到；按住说话走 AVAudioRecorder 不受它管，且按下即暂停播放、没有回声可消。
            // 配置值 `CloseCrabConfig.voiceProcessing` 保留（沿用已存的选择 / 默认值），哪天捡回语音常开再把开关放出来。

            // 诊断盘的主入口仍在房间页工具栏（iPhone / iPad）和 ⌘⌥D（Mac）：
            // 「它不是设置，是仪表」，真出问题时要一点就到。这里只是多一个入口。
            // ⚠️ `.sheet` 绝不能挂在 Form 内的 Section 上（懒加载/复用会导致首次弹出立刻被收起），
            //    已统一提到外层 `CloseCrabSettingsView` 的 `NavigationStack`，这里只负责回调置位。
            Button {
                #if os(macOS)
                    openWindow(id: CCWindowID.diagnostics)
                #else
                    onOpenDiagnostics()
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

    private struct CCLocalStackSection: View {
        @Bindable private var local = CCLocalStack.shared

        var body: some View {
            Section {
                LabeledContent {
                    if let info = local.info {
                        Text(verbatim: local.nameCollision
                             ? "与线上同名冲突（\(info.room)）"
                             : "\(info.displayName)（\(info.tokenBaseUrl)）")
                            .foregroundStyle(local.nameCollision ? Color.orange : Color.primary)
                    } else {
                        Text(verbatim: "未检测到")
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Text(verbatim: "状态")
                }

                LabeledContent {
                    switch local.secretSource {
                    case .file:
                        Text(verbatim: "已从文件读取")
                            .foregroundStyle(.secondary)
                    case .manual:
                        Text(verbatim: "使用手动粘贴")
                            .foregroundStyle(.secondary)
                    case let .missing(reason):
                        Text(verbatim: reason == nil ? "未读取" : "读取失败")
                            .foregroundStyle(local.info == nil ? Color.secondary : Color.orange)
                    }
                } label: {
                    Text(verbatim: "密钥来源")
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        SecureField(text: $local.manualSecret, prompt: Text(verbatim: "留空优先读文件")) {
                            Text(verbatim: "兜底密钥")
                        }
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        if !local.manualSecret.isEmpty {
                            Button {
                                local.manualSecret = ""
                            } label: {
                                Text(verbatim: "清除")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } label: {
                    Text(verbatim: "兜底密钥")
                }

                Button {
                    Task {
                        await local.probe()
                        local.onSecretChanged?()
                    }
                } label: {
                    HStack {
                        Text(verbatim: "重新探测")
                        Spacer()
                        if local.isProbing {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(local.isProbing)
            } header: {
                Text(verbatim: "本机服务")
            } footer: {
                if let saveErr = CCStore.localSecretSaveError, !local.manualSecret.isEmpty {
                    Text(verbatim: saveErr).foregroundStyle(.red)
                } else if let err = local.lastError {
                    Text(verbatim: err).foregroundStyle(.orange)
                } else {
                    Text(verbatim: "探测 http://127.0.0.1:17880/api/local/info。默认自动读取 secretFile；若沙箱无法读取，可粘贴 scripts/local-stack.sh secret 的输出。")
                }
            }
        }
    }
#endif
