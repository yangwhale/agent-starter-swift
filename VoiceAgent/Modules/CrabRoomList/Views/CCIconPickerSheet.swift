import SwiftUI
#if os(iOS)
    import PhotosUI
    import UIKit
#endif
#if os(macOS)
    import AppKit
    import UniformTypeIdentifiers
#endif

/// 长按方块弹出来的图标选择器。
struct CCIconPickerSheet: View {
    /// 这套图标的键。房间方块传房间名；成员牌子传 `"房间|角色"`。
    ///
    /// ⚠️ 参数名仍叫 `room` 是**故意不改的** —— 改名要动所有调用点，
    /// 而这个类型从头到尾只把它当一个字符串键用（`map[room]` / `images[room]`），
    /// 换个键进来它一行都不用改。这正是「键就是个字符串」带来的复用。
    let room: String

    /// 选了图片之后交给谁。
    ///
    /// - `nil`（房间方块）→ 存本地（`CCRoomIcons.setImage`），只影响这台设备。
    /// - 非 nil（成员牌子）→ 交给调用方，它会**传到服务端**当数字人的形象图。
    ///
    /// 为什么要分开：这两张图是两个东西。房间方块那张是**本机的一个标签**；
    /// 成员牌子那张是**数字人真正拿去生成脸的素材**，必须上服务端。
    /// emoji 两边都只存本地 —— 数字人用不了 emoji。
    var onPickImage: ((Data) -> Void)?

    private var icons: CCRoomIcons { .shared }
    @Environment(\.dismiss) private var dismiss

    /// 分组，不是一长条。
    ///
    /// 原来只有 24 个，Chris 2026-09-18 说太少、要多几页。但**「多」不等于
    /// 「全量 emoji 键盘」** —— 那等于把选择困难原样甩回给用户。
    /// 分组的作用是把一次 200 选 1 变成先选一类、再在几十个里挑，
    /// 每一步都还在人能扫一眼看完的量级。
    ///
    /// 第一组特意叫「常用」并放了原来那 24 个：老用户上来还是熟悉的那一屏，
    /// 不会因为「变丰富了」反而找不到自己一直在用的那个。
    static let groups: [(name: String, items: [String])] = [
        ("常用", ["🐰", "🤖", "🦀", "🧠", "🐙", "🦊", "🐼", "🦉",
                "⚡️", "🔧", "📊", "🧪", "🚀", "🛰", "📡", "🗂",
                "🎙", "💡", "🔍", "🧩", "🌊", "🔥", "🌙", "⭐️"]),
        ("动物", ["🐶", "🐱", "🐭", "🐹", "🐯", "🦁", "🐮", "🐷",
                "🐸", "🐵", "🦝", "🐺", "🦄", "🐝", "🦋", "🐢",
                "🐬", "🐳", "🦈", "🐊", "🦕", "🦖", "🐧", "🦜",
                "🦚", "🦩", "🐘", "🦒", "🦔", "🐨", "🐻", "🐻‍❄️"]),
        ("表情", ["😀", "😅", "🤣", "🙂", "😉", "😍", "🤩", "🤔",
                "🤨", "😐", "🙄", "😴", "🥳", "😎", "🤓", "🧐",
                "😤", "🥺", "😱", "🤖", "👻", "💀", "👾", "🤡",
                "😺", "🙈", "🙉", "🙊", "💩", "🫠", "🫡", "🥸"]),
        ("科技", ["💻", "🖥", "⌨️", "🖱", "💾", "💿", "📀", "🧮",
                "📱", "☎️", "📞", "📟", "📠", "🔋", "🔌", "💡",
                "🔭", "🔬", "⚙️", "🛠", "⚗️", "🧲", "🧰", "🪛",
                "🛜", "📶", "🔗", "🗜", "⏱", "⏳", "🔒", "🔑"]),
        ("交通", ["🚗", "🚕", "🚌", "🚑", "🚒", "🚜", "🏎", "🛻",
                "🚲", "🛵", "🏍", "✈️", "🚀", "🛸", "🚁", "⛵️",
                "🚤", "🛥", "🚢", "🚂", "🚄", "🚇", "🛺", "🛴"]),
        ("自然", ["🌞", "🌝", "🌛", "⭐️", "🌟", "✨", "⚡️", "🔥",
                "🌈", "☁️", "🌧", "❄️", "🌊", "🌋", "🏔", "🌵",
                "🌲", "🌳", "🍀", "🌸", "🌻", "🌹", "🍁", "🌍"]),
        ("食物", ["🍎", "🍊", "🍋", "🍌", "🍉", "🍇", "🍓", "🥝",
                "🍅", "🥑", "🌽", "🥕", "🍞", "🧀", "🍖", "🍗",
                "🍔", "🍟", "🍕", "🌮", "🍣", "🍜", "🍚", "🍰",
                "🍩", "🍪", "☕️", "🍵", "🧋", "🍺", "🍷", "🥤"]),
        ("符号", ["❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍",
                "✅", "❌", "⭕️", "❗️", "❓", "💯", "🔔", "🎯",
                "🎲", "🧩", "🏆", "🥇", "🎁", "🎈", "🎉", "🗝",
                "🔴", "🟠", "🟡", "🟢", "🔵", "🟣", "⚫️", "⚪️"]),
    ]

    @State private var groupIndex = 0
    #if os(iOS)
        @State private var pick: PhotosPickerItem?
    #endif

    private let columns = [GridItem(.adaptive(minimum: 54), spacing: 12)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                uploadRow
                faceRow
                groupTabs
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(Self.groups[groupIndex].items, id: \.self) { emoji in
                            emojiButton(emoji)
                        }
                    }
                    .padding()

                    Button {
                        icons.set("", for: room)
                        icons.setImage(nil, for: room)
                        icons.setFaceSkin(nil, for: room)
                        dismiss()
                    } label: {
                        Text(verbatim: room == CCMyAvatar.key ? "恢复默认" : "恢复默认（显示首字母 \(String(CCBotName.display(room).prefix(1)))）")
                            .font(.system(size: 14))
                    }
                    .padding(.bottom)
                }
            }
            .navigationTitle(Text(verbatim: room == CCMyAvatar.key ? "我的头像" : "\(CCBotName.display(room)) 的图标"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: { Text(verbatim: "完成") }
                    }
                }
        }
        // popover 要自己定尺寸 —— sheet 靠 detents，popover 靠内容固有大小。
        // 不给的话它会撑到一个很怪的宽度。
        .frame(minWidth: 300, idealWidth: 320, minHeight: 440, idealHeight: 520)
    }

    // MARK: - 传自己的图

    /// 放在**最上面**，不是折在某个「更多」里。
    /// Chris 明确要这个功能，藏起来等于没做。
    @ViewBuilder
    private var uploadRow: some View {
        #if os(iOS)
            // ⚠️ **先在 body 里把值取出来，别在 PhotosPicker 的 label 闭包里读
            //    `icons`。** 那个闭包是 `@Sendable` + nonisolated 的，而 `icons`
            //    是 MainActor 隔离的 —— 在里面读它现在是 warning，
            //    Swift 6 语言模式收紧之后会变成 error。
            //
            //    同一个方法里第 `if icons.image(...)` 那处没告警，因为它在 body
            //    的 MainActor 上下文里。**区别只在「在不在闭包里」**，
            //    肉眼看几乎一样，所以这里留个记号。
            let current = icons.image(for: room)
            HStack(spacing: 10) {
                ZStack {
                    if let img = current {
                        img.resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.secondary.opacity(0.3)))

                PhotosPicker(selection: $pick, matching: .images, photoLibrary: .shared()) {
                    Text(verbatim: current == nil ? "用自己的图片" : "换一张")
                        .font(.system(size: 15, weight: .medium))
                }
                Spacer()
                if current != nil {
                    Button(role: .destructive) {
                        icons.setImage(nil, for: room)
                    } label: {
                        Text(verbatim: "移除").font(.system(size: 14))
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task {
                    // 拿原始字节交给 store 去缩 —— 缩图那一步要在一个地方做，
                    // 分散到调用点迟早会出现「有的缩了有的没缩」。
                    let data = try? await item.loadTransferable(type: Data.self)
                    await MainActor.run {
                        if let data {
                            if let onPickImage {
                                onPickImage(data)          // 成员牌子：上服务端
                            } else {
                                icons.setImage(data, for: room)   // 房间方块：存本地
                            }
                        }
                        pick = nil
                    }
                }
            }
            Divider().padding(.top, 8)
        #elseif os(macOS)
            // ⚠️ **只在有外部处理方时才给这一行。**
            //    `CCRoomIcons.setImage` 的图片解码那段是 `#if os(iOS)` 的 ——
            //    Mac 上它是个空实现。所以房间方块在 Mac 上仍然只有 emoji，
            //    给个点了没反应的按钮比没有按钮糟。
            //    成员牌子那条走 `onPickImage`（上服务端），跟本地存储无关，
            //    所以它在 Mac 上是通的。
            if let onPickImage {
                HStack(spacing: 10) {
                    Button {
                        // `NSOpenPanel` 是 Mac 的选图方式。iOS 那套 `PhotosPicker`
                        // 在 Mac 上不存在 —— 这不是「同一个 API 两个平台默认不同」，
                        // 是**真的没有这个 API**，编译器会喊，所以不会静默出错。
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.image]
                        panel.allowsMultipleSelection = false
                        panel.canChooseDirectories = false
                        guard panel.runModal() == .OK,
                              let url = panel.url,
                              let data = try? Data(contentsOf: url) else { return }
                        onPickImage(data)
                        dismiss()
                    } label: {
                        Label {
                            Text(verbatim: "用自己的图片…")
                        } icon: {
                            Image(systemName: "photo")
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.top, 8)
                Divider().padding(.top, 8)
            }
        #else
            EmptyView()
        #endif
    }

    // MARK: - 活脸

    /// 「活脸」一栏：跟 emoji、照片并列的第三种图标。**默认不选**（Chris 2026-10-05）。
    ///
    /// 只给房间方块 / 侧栏（`onPickImage == nil`）。成员牌子那条复用同一个选择器，
    /// 但它的图片是要上服务端给数字人当素材的，活脸对它没有意义。
    ///
    /// 点一下＝选上并关掉选择器（跟点 emoji 一样）；点已选中的那个＝关掉活脸、留在这里 ——
    /// 关掉之后多半要接着挑别的，不该把人弹出去。
    @ViewBuilder
    private var faceRow: some View {
        if onPickImage == nil {
            let current = icons.faceSkin(for: room)
            let tint = CCIdentityColor.color(for: room)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "活脸")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(CCFaceSkin.allCases, id: \.self) { skin in
                            faceButton(skin, selected: current == skin, tint: tint)
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.top, 10)
            Divider().padding(.top, 8)
        }
    }

    private func faceButton(_ skin: CCFaceSkin, selected: Bool, tint: Color) -> some View {
        Button {
            if selected {
                icons.setFaceSkin(nil, for: room)
            } else {
                icons.setFaceSkin(skin, for: room)
                dismiss()
            }
        } label: {
            VStack(spacing: 3) {
                CCFacePreview(skin: skin, tint: tint, side: 40)
                    .frame(width: 54, height: 54)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2)
                    )
                Text(verbatim: skin.title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "活脸：\(skin.title)"))
        .accessibilityAddTraits(faceTraits(selected))
    }

    /// 写开不写三目 —— 理由同 `CCRoomTile.tileTraits`（OptionSet 字面量推断，离线查不出来）。
    private func faceTraits(_ selected: Bool) -> AccessibilityTraits {
        var traits: AccessibilityTraits = .isButton
        if selected { traits.formUnion(.isSelected) }
        return traits
    }

    // MARK: - 分组

    /// 横向一排分类。**不用 TabView 的 page 样式** —— 那个只能左右滑，
    /// 想直接跳到「符号」得滑七下；一排可点的标签是常数次操作。
    private var groupTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(Self.groups.enumerated()), id: \.offset) { i, g in
                    Button {
                        groupIndex = i
                    } label: {
                        Text(verbatim: g.name)
                            .font(.system(size: 13, weight: groupIndex == i ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(groupIndex == i
                                ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
    }

    private func emojiButton(_ emoji: String) -> some View {
        Button {
            icons.set(emoji, for: room)
            // ⚠️ 选 emoji 要把图片清掉。两者同时存在时方块只能画一个，
            //    留着另一个 = 用户以为换了、其实被另一层盖住，
            //    而且「移除图片」之后会突然冒出一个他早忘了的 emoji。
            icons.setImage(nil, for: room)
            dismiss()
        } label: {
            Text(verbatim: emoji)
                .font(.system(size: 30))
                .frame(width: 54, height: 54)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(icons.map[room] == emoji ? Color.accentColor.opacity(0.25) : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(icons.map[room] == emoji ? Color.accentColor : .clear,
                                      lineWidth: 2)
                )
        }
        .buttonStyle(.plain)
    }
}
