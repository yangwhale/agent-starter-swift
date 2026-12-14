import LiveKitComponents
import SwiftUI
#if os(iOS)
    import UIKit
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
    /// 点了「常用短句」：面板先关，输入行在面板关完以后弹短句 sheet（同 `onPick`）。
    var onPhrases: () -> Void

    /// 显式写出来：下面有 `private` 的环境属性，自动生成的逐成员构造器出不了本文件。
    init(onPick: @escaping (CCAttachPick) -> Void = { _ in }, onPhrases: @escaping () -> Void = {}) {
        self.onPick = onPick
        self.onPhrases = onPhrases
    }

    /// 两行格子的高度。12-14 22:57 去掉第一排四格后最多 6 格（语音通话开关打开时 ＋ 照片 / 拍摄 / 文件 /
    /// 常用短句 / 粘贴图片），平时 4–5 格，一律两行以内；两行一直是 260（三行时是 360）。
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
            // 原来在输入行「＋」左边那颗，2026-12-14 22:28 让位给「在跑的任务」（Chris：「从来都没用过，还占着一个好位置」）。
            item("常用短句", "text.bubble") {
                onPhrases()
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

/// 常用短句（「＋」面板里那一格；2026-12-14 22:28 前是输入行加号左边那颗，Mac 在回形针右边）。点一句就直接发给 bot，跟打字发出去走同一条路。
///
/// Chris 2026-12-08 07:38：微信表情那个位置放「常用短句」。默认几句，左滑删，底下能加，存在本机。
struct CCPhrasesSheet: View {
    @Environment(CCRoomSlot.self) private var slot
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cc.phrases") private var stored = ""
    @State private var draft = ""

    static let defaults = ["继续", "好，就这么办", "先停一下", "现在进展怎么样？",
                           "简短总结一下", "讲大白话", "展开讲讲", "没听懂，换个说法"]

    private var phrases: [String] {
        stored.isEmpty ? Self.defaults : stored.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    private func save(_ list: [String]) { stored = list.joined(separator: "\n") }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(phrases, id: \.self) { p in
                        #if os(macOS)
                        // Mac 的 List 没有左滑删除 / 编辑模式：每行右边一颗垃圾桶。
                        HStack {
                            phraseButton(p)
                            Spacer()
                            Button {
                                save(phrases.filter { $0 != p })
                            } label: {
                                Image(systemName: "trash").foregroundStyle(.fg3)
                            }
                            .buttonStyle(.plain)
                            .help(Text(verbatim: "删掉这句"))
                        }
                        #else
                        phraseButton(p)
                        #endif
                    }
                    .onDelete { idx in
                        var l = phrases
                        l.remove(atOffsets: idx)
                        save(l)
                    }
                    .onMove { from, to in
                        var l = phrases
                        l.move(fromOffsets: from, toOffset: to)
                        save(l)
                    }
                }
                Section {
                    HStack {
                        TextField("加一句常用的话", text: $draft)
                            .submitLabel(.done)
                            .onSubmit(add)
                        Button("添加", action: add)
                            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .navigationTitle(Text(verbatim: "常用短句"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { EditButton() }
            #else
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            #endif
        }
    }

    private func phraseButton(_ p: String) -> some View {
        Button {
            Task { await CCSendFeedback.send(.choice) { await slot.session.send(text: p) != nil } }
            dismiss()
        } label: {
            Text(verbatim: p).foregroundStyle(.fg0)
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
    }

    private func add() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !phrases.contains(t) else { return }
        save(phrases + [t])
        draft = ""
    }
}

#endif
