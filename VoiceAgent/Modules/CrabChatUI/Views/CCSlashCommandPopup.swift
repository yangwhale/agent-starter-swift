import SwiftUI

#if os(iOS) || os(macOS)

/// 轻量级提示条：点击不可用斜杠命令时显示服务端返回的 `reason`，不阻塞输入。
struct CCSlashUnavailableToast: View {
    let message: String?

    var body: some View {
        if let message, !message.isEmpty {
            Text(verbatim: message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.84)))
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
                .accessibilityIdentifier("cc.slash.toast")
        }
    }
}

/// 隔离 `@Observable` 订阅的斜杠命令补全浮层：仅当 `store` 支持且已拉取、输入以 `/` 开头、
/// 光标前无空白、未被当前前缀 Esc 关闭且至少命中一条时渲染。
struct CCSlashCommandPanel: View {
    let store: CCSlashCommandStore
    let text: String
    let cursorUTF16: Int?
    let isMac: Bool
    let dismissedPrefix: String?
    @Binding var selectedIndex: Int
    let onSelect: (CCSlashCommand) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if store.isSupported,
           store.hasLoaded,
           let prefix = CCSlashCommandRules.activePrefix(text: text, cursorUTF16: cursorUTF16),
           prefix != dismissedPrefix {
            let matches = CCSlashCommandRules.filter(store.commands, prefix: prefix)
            if !matches.isEmpty {
                CCSlashCommandListCard(
                    matches: matches,
                    isMac: isMac,
                    selectedIndex: isMac ? min(selectedIndex, matches.count - 1) : nil,
                    onHover: isMac ? { selectedIndex = $0 } : nil,
                    onSelect: onSelect
                )
                .padding(.horizontal, 8)
                .padding(.bottom, isMac ? 2 : 6)
                .transition(.opacity)
            }
        }
    }
}

private struct CCSlashCommandListCard: View {
    let matches: [CCSlashMatch]
    let isMac: Bool
    let selectedIndex: Int?
    let onHover: ((Int) -> Void)?
    let onSelect: (CCSlashCommand) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var contentHeight: CGFloat = 0

    private var maxHeight: CGFloat { isMac ? 260 : 240 }

    private var backgroundColor: Color {
        #if os(macOS)
            CCMacLook.composer
        #else
            CCChatLook.field
        #endif
    }

    private var borderColor: Color {
        #if os(macOS)
            CCMacLook.composerBorder
        #else
            CCChatLook.hairline
        #endif
    }

    private var primaryColor: Color {
        #if os(macOS)
            CCMacLook.primary
        #else
            Color.fg0
        #endif
    }

    private var secondaryColor: Color {
        #if os(macOS)
            CCMacLook.secondary
        #else
            CCChatLook.timestamp
        #endif
    }

    private var dividerColor: Color {
        #if os(macOS)
            CCMacLook.separator
        #else
            CCChatLook.hairline
        #endif
    }

    var body: some View {
        let fallback = CGFloat(matches.count) * (isMac ? 48 : 54) + 8
        let targetHeight = min(max(1, contentHeight > 0 ? contentHeight : fallback), maxHeight)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: contentHeight > maxHeight + 1) {
                rowsView
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        if h > 0, abs(contentHeight - h) > 0.5 { contentHeight = h }
                    }
            }
            .frame(height: targetHeight)
            .onChange(of: selectedIndex) { _, idx in
                guard let idx, matches.indices.contains(idx) else { return }
                proxy.scrollTo(matches[idx].id, anchor: nil)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(backgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isMac ? 1 : 0.5)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.12), radius: 10, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cc.slash.popup")
    }

    private var rowsView: some View {
        VStack(spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { idx, match in
                rowButton(match: match, index: idx)
                    .id(match.id)
                if idx + 1 < matches.count {
                    Rectangle()
                        .fill(dividerColor)
                        .frame(height: 0.5)
                        .padding(.horizontal, 12)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func rowButton(match: CCSlashMatch, index: Int) -> some View {
        let cmd = match.command
        let highlighted = selectedIndex == index
        let highlightFill = highlighted
            ? CCChatLook.brand.opacity(colorScheme == .dark ? 0.22 : 0.12)
            : Color.clear
        return Button {
            onSelect(cmd)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: cmd.name)
                        .font(.system(size: isMac ? 13 : 14.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(cmd.available ? primaryColor : secondaryColor)
                        .lineLimit(1)
                    if !cmd.args.isEmpty {
                        Text(verbatim: cmd.args)
                            .font(.system(size: isMac ? 12 : 13, design: .monospaced))
                            .foregroundStyle(secondaryColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: CCSlashCommandRules.subtitle(for: cmd))
                        .font(.system(size: isMac ? 11.5 : 12))
                        .foregroundStyle(secondaryColor)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let alias = match.matchedAlias {
                        Text(verbatim: "别名 \(alias)")
                            .font(.system(size: isMac ? 10.5 : 11))
                            .foregroundStyle(secondaryColor.opacity(0.8))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 0)
                }
            }
            .opacity(cmd.available ? 1 : 0.55)
            .padding(.horizontal, 12)
            .padding(.vertical, isMac ? 6 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(highlightFill).padding(.horizontal, 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
            .onHover { hovering in
                if hovering { onHover?(index) }
            }
        #endif
        .accessibilityIdentifier("cc.slash.row.\(cmd.name.dropFirst())")
    }
}

#endif
