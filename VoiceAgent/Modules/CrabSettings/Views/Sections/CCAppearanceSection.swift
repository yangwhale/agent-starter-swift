import SwiftUI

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
