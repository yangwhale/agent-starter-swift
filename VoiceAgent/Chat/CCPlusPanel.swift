import LiveKitComponents
import SwiftUI
#if os(iOS)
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
    init(onPick: @escaping (CCAttachPick) -> Void = { _ in }) {
        self.onPick = onPick
    }

    static let height: CGFloat = 260

    @Environment(CCRoomSlot.self) private var slot
    @EnvironmentObject private var localMedia: LocalMedia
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
    private var selection: NSRange?
    #if os(iOS)
        weak var editor: UITextView?
    #else
        weak var editor: NSTextView?
    #endif

    // 弹层会抢走焦点，先存原选区，不能等收键盘后再读。
    func capture() {
        editor?.unmarkText()
        #if os(iOS)
            selection = editor?.selectedRange
        #else
            selection = editor?.selectedRange()
        #endif
    }

    func insert(_ emoji: String, fallback: String) -> String {
        guard let editor else { return fallback + emoji }
        #if os(iOS)
            let range = CCReactionRules.insertionRange(selection, in: editor.text)
            editor.selectedRange = range
            editor.insertText(emoji)
            editor.invalidateIntrinsicContentSize()
            return editor.text
        #else
            let range = CCReactionRules.insertionRange(selection, in: editor.string)
            editor.insertText(emoji, replacementRange: range)
            return editor.string
        #endif
    }
}

struct CCEmojiPicker: View {
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("插入表情").font(.headline)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 50), spacing: 4)], spacing: 8) {
                    ForEach(CCReactionRules.catalog.indices, id: \.self) { index in
                        let item = CCReactionRules.catalog[index]
                        Button {
                            pick(item.emoji)
                            dismiss()
                        } label: {
                            VStack(spacing: 2) {
                                CCEmojiGlyph(emoji: item.emoji, size: 28, box: 34)
                                Text(verbatim: item.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: item.name))
                        .accessibilityIdentifier("cc.emoji.\(item.emoji)")
                    }
                }
                .padding(12)
            }
        }
    }
}

#endif
