import Observation
import SwiftUI
#if os(iOS)
    import PhotosUI
    import UIKit
#endif
#if os(macOS)
    import AppKit
    import UniformTypeIdentifiers
#endif

/// 每个房间的小图标 —— 一个 emoji 而已。
///
/// ## emoji 以服务端为准（2026-12-20 起）
///
/// bot 房间的 emoji 存在服务端（`bots/{bot}.avatar`，随 `/api/rooms` 下发），这里的 `map` 只是缓存：
/// 用户在这台改了 → `set` 写缓存并交给 `CCBotProfileSync` 推上去；拉到名单 → `applyServer` 跟上服务端。
/// Chris 12-20 20:27「在一端选了，另一端都不变化，这不对」。**图片和活脸仍只在本机**（20:30 只做 emoji）。
/// 成员牌子（键 `"房间|角色"`）和「我的头像」不是 bot，照旧只存本机。
///
/// ## emoji 为主，也能传自己的图
///
/// 方块只有 52pt，**那么小的地方 emoji 的辨识度通常比人脸照片高** ——
/// 照片缩到这个尺寸容易糊成一团色块。所以默认给 emoji，但 Chris 2026-09-18
/// 要求也能传图：有些房间就是有一张标志性的图，比照什么 emoji 都准。
///
/// 传的图**存在本机**（Application Support，不进 UserDefaults —— 那是给小配置
/// 用的，塞图片会把整个 plist 撑大、每次读写都全量反序列化）。
/// 跨设备一致要服务端下发，等「换台设备又要重设一遍」真的开始烦了再搬。
///
/// ## 没设过图标的显示名字首字母，不给通用机器人图标
///
/// 六个一模一样的机器人头，等于没有图标。首字母至少能区分。
@MainActor
@Observable
final class CCRoomIcons {
    static let shared = CCRoomIcons()

    /// 键是房间名。**整份替换而不是逐键改** ——
    /// 观察是挂在 `map` 这个属性上的，逐键改动不保证被看见。
    private(set) var map: [String: String]

    /// 传过图的房间 → 那张图。**跟 emoji 分开两份**，因为它们的取舍不同：
    /// emoji 轻、可以整份塞 UserDefaults；图片重、只能落盘，而且要能缓存。
    private(set) var images: [String: Image] = [:]

    /// 选了活脸的房间 → 皮肤。真身在 `CCStore`（按房间各存一份），这里是给界面订阅的镜像，
    /// 跟 `map` 一样**整份替换**。
    private(set) var faceSkins: [String: CCFaceSkin]

    private static let key = "cc.roomIcons"

    private init() {
        map = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        faceSkins = CCStore.allFaceSkins()
        loadImagesFromDisk()
    }

    // MARK: - 活脸

    func faceSkin(for room: String) -> CCFaceSkin? { faceSkins[room] }

    /// 选一套活脸（传 nil ＝ 关掉，回到 emoji / 照片 / 首字母）。
    ///
    /// ⚠️ **选活脸要把 emoji 和照片清掉**，反过来选 emoji / 传照片也会清掉活脸 ——
    /// 跟「选 emoji 清图片」同一个理由：方块一次只画一样，留着另一样 = 用户以为换了、
    /// 其实被盖住，关掉活脸时又突然冒出一个早忘了的 emoji。
    /// 清理写在这一层而不是选择器里：入口不止一个（方块、侧栏），**不靠调用方自觉**。
    func setFaceSkin(_ skin: CCFaceSkin?, for room: String) {
        var next = faceSkins
        if let skin {
            next[room] = skin
            setLocal("", for: room)     // 空串＝清 emoji，不会反过来清活脸。只清本机，不推服务端（活脸只在本机）
            setImage(nil, for: room)    // nil＝清图片，同上
        } else {
            next.removeValue(forKey: room)
        }
        faceSkins = next
        CCStore.setFaceSkin(skin, room: room)
    }

    /// emoji / 照片换上来时清掉活脸。只在真的有活脸时才写 —— 无脑写会白发一轮变更通知。
    private func dropFaceSkin(_ room: String) {
        guard faceSkins[room] != nil else { return }
        var next = faceSkins
        next.removeValue(forKey: room)
        faceSkins = next
        CCStore.setFaceSkin(nil, room: room)
    }

    // MARK: - 自定义图片

    private static var imageDir: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("cc-room-icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 房间名直接当文件名是危险的（`../` 能写到别处），而且房间名里可能有
    /// 中文和空格。用哈希，**不做字符替换** —— 替换之后两个不同的房间
    /// 可能落到同一个文件上，那比报错难查得多。
    private static func fileName(for room: String) -> String {
        var h: UInt64 = 5381
        for b in Array(room.utf8) { h = h &* 33 &+ UInt64(b) }
        return String(h, radix: 36) + ".png"
    }

    private func loadImagesFromDisk() {
        guard let dir = Self.imageDir else { return }
        var next: [String: Image] = [:]
        for room in (UserDefaults.standard.stringArray(forKey: Self.key + ".images") ?? []) {
            let url = dir.appendingPathComponent(Self.fileName(for: room))
            #if os(iOS)
                if let d = try? Data(contentsOf: url), let ui = UIImage(data: d) {
                    next[room] = Image(uiImage: ui)
                }
            #elseif os(macOS)
                if let d = try? Data(contentsOf: url), let ns = NSImage(data: d) {
                    next[room] = Image(nsImage: ns)
                }
            #endif
        }
        images = next
    }

    /// 传一张图当这个房间的方块。传 nil = 删掉，回到 emoji / 首字母。
    ///
    /// ⚠️ **落盘和内存缓存要一起更新**，而且内存那份要整份替换 ——
    /// SwiftUI 对字典逐键变更不保证发通知（跟上面 `map` 同一个原因）。
    func setImage(_ data: Data?, for room: String) {
        guard let dir = Self.imageDir else { return }
        let url = dir.appendingPathComponent(Self.fileName(for: room))
        var rooms = Set(UserDefaults.standard.stringArray(forKey: Self.key + ".images") ?? [])
        var next = images
        if let data {
            #if os(iOS)
                // 存成方形缩略图：原图可能几 MB，而这里只画 52pt。
                // 不缩的话每次进这个界面都要解一张大图。
                guard let ui = UIImage(data: data), let small = ui.ccSquareThumb(256),
                      let png = small.pngData() else { return }
                try? png.write(to: url, options: .atomic)
                next[room] = Image(uiImage: small)
                rooms.insert(room)
                dropFaceSkin(room)       // 换成照片了，活脸让位（见 setFaceSkin）
            #elseif os(macOS)
                // Mac 以前这里是空的：选了图什么都不发生（Chris 12-09 11:41「点了换头像也没换」）。
                guard let png = Self.macSquareThumbPNG(data, side: 256), let ns = NSImage(data: png) else { return }
                try? png.write(to: url, options: .atomic)
                next[room] = Image(nsImage: ns)
                rooms.insert(room)
                dropFaceSkin(room)
            #endif
        } else {
            try? FileManager.default.removeItem(at: url)
            next.removeValue(forKey: room)
            rooms.remove(room)
        }
        images = next
        UserDefaults.standard.set(Array(rooms), forKey: Self.key + ".images")
    }

    func image(for room: String) -> Image? { images[room] }

    #if os(macOS)
        /// 居中裁成正方形、缩到 `side` 像素、编成 PNG（对应 iOS 的 `ccSquareThumb`）。
        static func macSquareThumbPNG(_ data: Data, side: Int) -> Data? {
            guard let src = NSBitmapImageRep(data: data), let cg = src.cgImage else { return nil }
            let w = cg.width, h = cg.height, edge = min(w, h)
            guard edge > 0, let crop = cg.cropping(to: CGRect(x: (w - edge) / 2, y: (h - edge) / 2,
                                                              width: edge, height: edge)),
                let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
            guard let out = ctx.makeImage() else { return nil }
            return NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
        }
    #endif

    #if os(iOS)
        /// 锁屏 / 控制中心那张「封面」用的图。**跟房间方块是同一张脸。**
        ///
        /// Chris 2026-09-24 指着锁屏卡片那块大空白问「这个屏幕上怎么显示内容」——
        /// 那是系统留给封面图的位置，我们一直没给。
        ///
        /// 设过图片就用那张（从磁盘读原图，不用内存里那份 SwiftUI `Image`，
        /// 后者转不回 `UIImage`）；没设就把 emoji / 首字母画在它的身份色上 ——
        /// 跟方块、侧栏一个约定，锁屏上一眼认出是谁在说话。
        func artwork(for room: String, side: CGFloat = 600) -> UIImage? {
            if images[room] != nil, let dir = Self.imageDir,
               let d = try? Data(contentsOf: dir.appendingPathComponent(Self.fileName(for: room))),
               let ui = UIImage(data: d)
            {
                return ui
            }
            let size = CGSize(width: side, height: side)
            let bg = UIColor(CCIdentityColor.color(for: room))
            let glyph = icon(for: room)
            return UIGraphicsImageRenderer(size: size).image { _ in
                bg.withAlphaComponent(0.35).setFill()
                UIRectFill(CGRect(origin: .zero, size: size))
                let font = UIFont.systemFont(ofSize: side * 0.45, weight: .semibold)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
                let t = glyph as NSString
                let ts = t.size(withAttributes: attrs)
                t.draw(at: CGPoint(x: (side - ts.width) / 2, y: (side - ts.height) / 2), withAttributes: attrs)
            }
        }
    #endif

    /// 显示用的字符：设过就用设的，没设过退回名字首字母（大写）。
    func icon(for room: String) -> String {
        if let custom = map[room], !custom.isEmpty { return custom }
        return String(CCBotName.display(room).prefix(1))
    }

    func hasCustomIcon(_ room: String) -> Bool {
        !(map[room] ?? "").isEmpty
    }

    /// 这个房间有没有任何自定义外观（图或 emoji）。
    func hasCustomLook(_ room: String) -> Bool {
        images[room] != nil || hasCustomIcon(room)
    }

    /// 用户设一个图标。传空串 = 恢复默认（首字母）。bot 房间的会推到服务端（`CCBotProfileSync`），别的设备下次拉名单时跟上。
    func set(_ icon: String, for room: String) {
        setLocal(icon, for: room)
        CCBotProfileSync.shared.userSet(icon, for: room)
    }

    /// 服务端的值来了（`CCBotProfileSync`）：只改缓存，**不动活脸**（活脸是这台设备自己的选择）。
    func applyServer(_ icon: String, for room: String) {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (map[room] ?? "") != trimmed else { return }
        var next = map
        if trimmed.isEmpty { next.removeValue(forKey: room) } else { next[room] = trimmed }
        map = next
        UserDefaults.standard.set(next, forKey: Self.key)
        #if os(iOS) && canImport(WatchConnectivity)
            CCWatchLink.shared.notifyAvatarsChanged()
        #endif
    }

    private func setLocal(_ icon: String, for room: String) {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { dropFaceSkin(room) }   // 换成 emoji 了，活脸让位
        guard (map[room] ?? "") != trimmed else { return }
        var next = map
        if trimmed.isEmpty { next.removeValue(forKey: room) } else { next[room] = trimmed }
        map = next
        UserDefaults.standard.set(next, forKey: Self.key)
        #if os(iOS) && canImport(WatchConnectivity)
            CCWatchLink.shared.notifyAvatarsChanged()
        #endif
    }
}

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

#if os(iOS)
    extension UIImage {
        /// 居中裁成正方形再缩到 `side`。方块本来就是方的，
        /// 不裁的话长图缩完两边全是空白。
        func ccSquareThumb(_ side: CGFloat) -> UIImage? {
            let m = min(size.width, size.height)
            let rect = CGRect(x: (size.width - m) / 2, y: (size.height - m) / 2,
                              width: m, height: m)
            guard let cg = cgImage?.cropping(to: rect) else { return nil }
            let square = UIImage(cgImage: cg, scale: scale, orientation: imageOrientation)
            let fmt = UIGraphicsImageRendererFormat.default()
            fmt.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side),
                                           format: fmt).image { _ in
                square.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            }
        }
    }
#endif
