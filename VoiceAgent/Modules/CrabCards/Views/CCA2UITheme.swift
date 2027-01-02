import A2UISwiftUI
import BasicCatalogSwiftUI
import SwiftUI

/// CloseCrab 统一点缀色（与附件按钮 / 品牌蓝一致：浅色 #3370F2，深色略提亮保证对比度）。
enum CCA2UIPalette {
    static let brandBlue = Color.ccAdaptive(
        light: Color(red: 0.20, green: 0.44, blue: 0.95),
        dark: Color(red: 0.34, green: 0.57, blue: 1.00)
    )
}

/// CloseCrab 现代卡片外观（通过官方 `A2UICardStyle` 入口，不改动组件内部逻辑）：
/// 白底 / 深灰底与聊天气泡一致，12pt continuous 圆角、0.5pt 细描边与克制投影，对齐 macOS 原生设置页观感。
struct CCA2UICardStyle: A2UICardStyle {
    static let cornerRadius: CGFloat = 12
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        configuration.content
            .padding(16)
            .background(shape.fill(CCChatLook.theirs))
            .clipShape(shape)
            .overlay(shape.stroke(CCChatLook.hairline, lineWidth: 0.75))
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.05),
                radius: 4,
                x: 0,
                y: 1
            )
    }
}

/// CloseCrab 现代按钮外观（通过官方 `A2UIButtonStyle` 入口）：
/// 所有 variant（primary / standard / borderless）使用完全一致的尺寸、内边距与圆角，
/// 主次仅靠填充色与文字色区分，彻底消除同一行按钮一大一小以及 macOS 44pt 砖头主按钮的问题。
struct CCA2UIButtonStyle: A2UIButtonStyle {
    @Environment(\.a2uiTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let primaryColor: Color =
            if let hex = theme?["primaryColor"]?.stringValue, !hex.isEmpty {
                Color(hex: hex)
            } else {
                CCA2UIPalette.brandBlue
            }
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        configuration.label
            .font(.system(size: 13, weight: .medium))
            .fontWeight(.medium)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(minHeight: 28)
            .foregroundStyle(foregroundColor(for: configuration.variant, primary: primaryColor))
            .background(shape.fill(backgroundColor(for: configuration.variant, primary: primaryColor)))
            .overlay(
                shape.stroke(
                    borderColor(for: configuration.variant, primary: primaryColor),
                    lineWidth: configuration.variant == .primary ? 0 : 0.75
                )
            )
            .contentShape(shape)
            .opacity(opacity(for: configuration))
    }

    @MainActor
    private func backgroundColor(for variant: Configuration.Variant, primary: Color) -> Color {
        switch variant {
        case .primary:
            return primary
        case .standard:
            return colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.045)
        case .borderless:
            return primary.opacity(colorScheme == .dark ? 0.16 : 0.09)
        }
    }

    @MainActor
    private func foregroundColor(for variant: Configuration.Variant, primary: Color) -> Color {
        switch variant {
        case .primary:
            return .white
        case .standard:
            return CCChatLook.primaryText
        case .borderless:
            return primary
        }
    }

    @MainActor
    private func borderColor(for variant: Configuration.Variant, primary: Color) -> Color {
        switch variant {
        case .primary:
            return .clear
        case .standard:
            return CCChatLook.hairline
        case .borderless:
            return primary.opacity(colorScheme == .dark ? 0.28 : 0.22)
        }
    }

    @MainActor
    private func opacity(for configuration: Configuration) -> Double {
        if configuration.isDisabled { return 0.45 }
        return configuration.isPressed ? 0.76 : 1.0
    }
}

/// CloseCrab 现代输入框外观（通过官方 `A2UITextFieldStyle` 入口）。
struct CCA2UITextFieldStyle: A2UITextFieldStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 5) {
            if let label = configuration.label {
                label
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(configuration.hasError ? Color.red : CCChatLook.secondaryText)
            }

            configuration.field
                .textFieldStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(shape.fill(CCChatLook.field))
                .clipShape(shape)
                .overlay(
                    shape.stroke(
                        configuration.hasError ? Color.red : CCChatLook.hairline,
                        lineWidth: configuration.hasError ? 1.5 : 0.75
                    )
                )

            configuration.checkMessage
        }
    }
}

extension View {
    /// 统一为聊天流及确认弹层里的官方 A2UI Surface 注入 CloseCrab 原生风格与聊天行内联行为。
    func ccA2UIStyling(slot: CCRoomSlot? = nil) -> some View {
        self
            .environment(\.ccA2UISlot, slot)
            .a2uiCardStyle(CCA2UICardStyle())
            .a2uiButtonStyle(CCA2UIButtonStyle())
            .a2uiTextFieldStyle(CCA2UITextFieldStyle())
            .a2uiInlineVerticalList(true)
            .a2uiAlignRowGrid(true)
            .a2uiCaptionItalic(false)
            .a2uiLazyMediaLoading(true)
            .tint(CCA2UIPalette.brandBlue)
            .controlSize(.regular)
    }
}
