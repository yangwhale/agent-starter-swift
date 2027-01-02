import SwiftUI

/// bot 名字的**显示**写法：服务端注册的显示名（`bots/{bot}.display_name`，随 `/api/rooms` 下发），
/// 没有就首字母大写（bunny → Bunny）。
///
/// Chris 12-09 09:17 定首字母大写；12-15 23:29 要中文名；12-20 20:26 改成「注册在 Firestore、App 去读」，
/// 原来写死的中文对照表删了（过渡期垫底见 `CCBotProfileRules.legacySeed`）。规则在 `CCBotProfileRules.display`。
/// 只改显示，房间名本身（连 LiveKit、存本地、发消息用的）一律不动。
/// **所有显示 bot 名字的地方都走这里**（列表、标题、通知、锁屏卡片、手表）。
enum CCBotName {
    static func display(_ room: String) -> String {
        #if os(macOS)
            if let local = CCLocalStack.shared.displayName(for: room) { return local }
        #endif
        return CCBotProfileRules.display(room, names: CCRoomDirectory.shared.displayNames)
    }
}

/// 头像方块的浅色底：每个 bot 一个稳定的柔和底色。
///
/// Chris 12-09 09:17：微信头像是一块带底色的圆角方块，emoji 直接摆在灰底上显得「没做完」。
/// 按房间名哈希挑一组预设浅色（跟 `CCIdentityColor` 同一个 djb2 哈希，**不用数组下标** ——
/// 下标会随服务端名单顺序变，今天是桃色明天变蓝）。深色模式换成同色相压暗的一档，
/// 不然一块亮粉色在深色页面上很扎眼。
enum CCAvatarTint {
    static func color(for room: String) -> Color {
        let p = CCWatchProtocol.avatarTint(for: room)
        return Color.ccAdaptive(light: Color(hex: p.light), dark: Color(hex: p.dark))
    }
}

/// 圆角正方形头像（会话列表那一行、聊天页顶上的小头像共用）。
///
/// Chris 12-09 09:17：照微信比例 —— 48pt 方块配 6pt 圆角（＝边长 1/8，其他尺寸按比例），
/// 方块里铺一层这个 bot 的浅色底，emoji 居中、字号约边长的 60%；传过图片就铺满方块。
/// 掉线 / 没连上：整块去色 ＋ 半透明（`offline`），在线什么都不标 —— 右下角那颗绿点去掉了。
/// 外圈（在说话的绿光、当前那个的品牌色框）由调用方叠，圆角用 `cornerRadius(for:)` 对齐。
struct CCSquareAvatar: View {
    let room: String
    let side: CGFloat
    var offline: Bool = false

    private var icons: CCRoomIcons { .shared }

    static func cornerRadius(for side: CGFloat) -> CGFloat { side / 8 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius(for: side), style: .continuous)
        Group {
            if let img = icons.image(for: room) {
                img.resizable().scaledToFill()
            } else {
                // 没设过 emoji 时这里是名字首字母，用深一点的正文色压在浅底上。
                Text(verbatim: icons.icon(for: room))
                    .font(.system(size: (side * 0.6).rounded(), weight: icons.hasCustomIcon(room) ? .regular : .medium))
                    .foregroundStyle(CCChatLook.primaryText.opacity(0.8))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
        }
        .frame(width: side, height: side)
        .background(shape.fill(CCAvatarTint.color(for: room)))
        .clipShape(shape)
        .saturation(offline ? 0 : 1)
        .opacity(offline ? 0.5 : 1)
    }
}


// MARK: - 我的头像

/// 「我」的头像：设过图就用图，没设过是灰底人形方块。
/// 存在 `CCRoomIcons` 里，键是 `CCMyAvatar.key` —— 它只把键当字符串用，房间方块的选图 / 存图整套复用，只存本机。
struct CCMyAvatar: View {
    static let key = "__me__"
    let side: CGFloat

    var body: some View {
        Group {
            if let img = CCRoomIcons.shared.image(for: Self.key) {
                img.resizable().scaledToFill()
            } else if let emoji = CCRoomIcons.shared.map[Self.key], !emoji.isEmpty {
                // 选的是 emoji 时以前这里不画，方块一直是灰的（Chris 2026-12-10「怎么换都没换过来」）。
                Text(verbatim: emoji)
                    .font(.system(size: side * 0.62))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.92))
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: side * 0.5))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.3))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: CCSquareAvatar.cornerRadius(for: side), style: .continuous))
        .accessibilityLabel(Text(verbatim: "我"))
    }
}
