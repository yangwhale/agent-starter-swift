import LiveKitComponents
import SwiftUI

#if os(iOS)

/// 输入行右边那个「＋」弹出的面板（微信那样一格一格的功能）。
///
/// Chris 2026-12-08 01:04：「聊天框右下角那个加号 …… 应该是微信的功能，挺好用的。」
/// 先放眼下就能用的几样；照片 / 拍摄要服务端收图，先占位灰着。
struct CCPlusPanel: View {
    @Environment(CCRoomSlot.self) private var slot
    @Environment(CCRooms.self) private var rooms
    @EnvironmentObject private var localMedia: LocalMedia
    @Environment(\.dismiss) private var dismiss

    @State private var iconEditing: CCRoomRef?
    /// 读一次当前值画开关；点了以后自己翻（策略对象本身不是给界面订阅的）。
    @State private var exclusive = CCAudioSessionPolicy.shared.headsetControl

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
            item("重播", "arrow.counterclockwise", enabled: slot.playback.canReplay) {
                Task { await slot.playback.replay() }
                dismiss()
            }
            item(slot.isMuted ? "取消静音" : "静音", slot.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill",
                 on: slot.isMuted) {
                CCHaptics.toggleMute()
                rooms.toggleMute(slot.name)
            }
            item("独占音频", exclusive ? "play.circle.fill" : "play.circle", on: exclusive) {
                exclusive.toggle()
                CCAudioSessionPolicy.shared.setHeadsetControl(exclusive)
            }
            item("换头像", "photo.on.rectangle") {
                iconEditing = CCRoomRef(id: slot.name)
            }
            item("照片", "photo", enabled: false) {}
            item("拍摄", "camera", enabled: false) {}
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(CCChatLook.background)
        .sheet(item: $iconEditing) { ref in
            CCIconPickerSheet(room: ref.id)
                .presentationDetents([.medium])
        }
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

/// 常用短句（输入行加号左边那颗）。点一句就直接发给 bot，跟打字发出去走同一条路。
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
