import LiveKitComponents
import SwiftUI
#if os(iOS)
    import CoreText
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

#if os(iOS)

/// 输入行右边那个「＋」弹出的面板（微信那样一格一格的功能）。
///
/// Chris 2026-12-08 01:04：「聊天框右下角那个加号 …… 应该是微信的功能，挺好用的。」
/// 2026-12-14 附件第一期：「照片」「拍摄」点亮，加「文件」；剪贴板里有图时多一格「粘贴图片」。
/// 2026-12-14 22:57 去掉原来第一排的「重播」「静音」「独占音频」「换头像」（Chris：「都没有用，都不要了」）。
/// 这几样别处都还有入口：重播在气泡上；静音在会话列表左滑 / 长按、聊天页右上角「⋯」；
/// 独占音频在「⋯」；换头像在会话列表左滑 / 长按。
/// 点了只把选择交回去（`onPick`）并关掉面板 —— 系统相册 / 相机 / 文件界面由输入行在面板关完以后弹
/// （`ChatInputView` 的 `onDismiss`），两个 sheet 不能叠着弹。
struct CCPlusPanel: View {
    var onPick: (CCAttachPick) -> Void
    var onEmoji: () -> Void
    init(onPick: @escaping (CCAttachPick) -> Void = { _ in },
         onEmoji: @escaping () -> Void = {})
    {
        self.onPick = onPick
        self.onEmoji = onEmoji
    }

    static let height: CGFloat = 260

    @Environment(CCRoomSlot.self) private var slot
    @EnvironmentObject private var localMedia: LocalMedia
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            // 语音通话 ＝ 麦克风常开，跟语音助手实时对话（原来控制栏最左那颗）。
            if CCFeatures.voiceCall {
                item(localMedia.isMicrophoneEnabled ? "挂断通话" : "语音通话",
                     localMedia.isMicrophoneEnabled ? "phone.down.fill" : "phone.fill",
                     on: localMedia.isMicrophoneEnabled) {
                    Task { await localMedia.toggleMicrophone() }
                }
            }
            item("照片", "photo") {
                onPick(.photos)
                dismiss()
            }
            item("拍摄", "camera", enabled: CCCameraPicker.available) {
                onPick(.camera)
                dismiss()
            }
            item("文件", "folder") {
                onPick(.files)
                dismiss()
            }
            item("发送位置", "location.fill") {
                onPick(.location)
                dismiss()
            }
            // SF Symbols 的 face.smiling 在深色模式下会自动反转为实心圆；换用 .inverse 保持与旁侧图标一致的描边样式。
            item("表情", colorScheme == .dark ? "face.smiling.inverse" : "face.smiling") {
                onEmoji()
                dismiss()
            }
            .accessibilityLabel(Text(verbatim: "插入表情"))
            .accessibilityIdentifier("cc.emoji")
            // 剪贴板里有图（截图、别的 App 里拷的图）才出这一格。`hasImages` 不触发系统的「允许粘贴」询问，
            // 真去读 `images` 时才问 —— 那是用户自己点的，问一下合理。
            if UIPasteboard.general.hasImages {
                item("粘贴图片", "doc.on.clipboard") {
                    let datas = (UIPasteboard.general.images ?? []).compactMap { $0.jpegData(compressionQuality: 0.95) }
                    slot.attach.addImages(datas, prefix: "Pasted")
                    dismiss()
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(CCChatLook.background)
    }

    private func item(_ title: String, _ symbol: String, on: Bool = false, enabled: Bool = true,
                      _ action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 24))
                    .foregroundStyle(on ? Color.white : Color.fg0)
                    .frame(width: 60, height: 60)
                    .background(RoundedRectangle(cornerRadius: 14).fill(on ? CCChatLook.brand : CCChatLook.theirs))
                Text(verbatim: title)
                    .font(.system(size: 12))
                    .foregroundStyle(.fg2)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}

#endif

#if os(iOS) || os(macOS)

@MainActor
final class CCEmojiTarget {
    #if os(macOS)
        weak var editor: NSTextView?
    #else
        weak var editor: UITextView?
        private var selection: NSRange?

        func capture() {
            editor?.unmarkText()
            selection = editor?.selectedRange
        }

        func insert(_ emoji: String, fallback: String) -> String {
            guard let editor else { return fallback + emoji }
            editor.selectedRange = CCReactionRules.insertionRange(selection, in: editor.text)
            editor.insertText(emoji)
            editor.invalidateIntrinsicContentSize()
            return editor.text
        }
    #endif
}
#endif

#if os(iOS)
struct CCEmojiPicker: View {
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var category = 0
    @State private var section = 0

    // iOS 26 的基础字库覆盖 E16。更新的序列只在系统能排成一个非缺失字形时展示。
    private static let groups: [CCEmojiCatalog.Category] = {
        let frequent = CCEmojiCatalog.Section(title: "", items: CCReactionRules.catalog.map { $0.emoji })
        let font = UIFont.systemFont(ofSize: 30)
        let all = CCEmojiCatalog.categories { emoji in
            let text = NSAttributedString(string: emoji, attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(text)
            guard CTLineGetGlyphCount(line) == 1,
                  let runs = CTLineGetGlyphRuns(line) as? [CTRun], let run = runs.first else { return false }
            var glyph: CGGlyph = 0
            CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
            return glyph != 0
        }
        return [.init(title: "常用", sections: [frequent])] + all
    }()

    var body: some View {
        let group = Self.groups[category]
        VStack(spacing: 0) {
            HStack {
                Text("插入表情").font(.headline)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal)
            .frame(height: 44)
            tabs(Self.groups.map(\.title), selected: category) { i in
                section = 0
                category = i
            }
            if group.sections.count > 1 {
                tabs(group.sections.map(\.title), selected: section) { section = $0 }
            }
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 2)], spacing: 2) {
                    ForEach(group.sections[section].items, id: \.self) { emoji in
                        Button {
                            pick(emoji)
                            dismiss()
                        } label: {
                            Text(verbatim: emoji)
                                .font(.system(size: 30))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("cc.emoji.\(emoji)")
                    }
                }
                .padding(8)
            }
            .id(group.title + group.sections[section].title)
        }
    }

    private func tabs(_ titles: [String], selected: Int, choose: @escaping (Int) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(titles.indices, id: \.self) { i in
                    Button { choose(i) } label: {
                        Text(verbatim: titles[i])
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor.opacity(selected == i ? 0.16 : 0)))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected == i ? .isSelected : [])
                    .accessibilityIdentifier("cc.emoji.category.\(titles[i])")
                }
            }
            .padding(.horizontal, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
