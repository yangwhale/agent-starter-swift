import SwiftUI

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
