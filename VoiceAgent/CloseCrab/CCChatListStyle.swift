import SwiftUI

// 会话列表照微信精修用到的几样小件：显示名、时间文案、头像底色、圆角方块头像。
//
// Chris 12-09 09:17 拿微信首页截图逐项对比后定的「全部照改」。
// 单独一个文件、不包 `#if os(iOS)`：显示名在 iPad / Mac 的标题和重连提示里也用。

/// bot 名字的**显示**写法：首字母大写（bunny → Bunny、xiaoaitongxue → Xiaoaitongxue）。
///
/// Chris 12-09 09:17。只改显示，房间名本身（连 LiveKit、存本地、发消息用的）一律不动。
/// 只动第一个字符，不用 `capitalized` —— 那个会把 `cc-tw` 变成 `Cc-Tw`、把后面的大写压成小写。
enum CCBotName {
    /// 有中文名的 bot 直接显示中文（Chris 12-15 23:29「天猫精灵、小爱同学、铁木为啥不能用中文显示」）。
    /// 只改显示；其余照旧首字母大写。
    static let chinese: [String: String] = [
        "tianmaojingling": "天猫精灵",
        "xiaoaitongxue": "小爱同学",
        "tiemu": "铁木",
        "xiaodingdang": "小叮当",      // Chris 12-20 20:25，新 Mac 上的 bot
    ]

    static func display(_ room: String) -> String {
        if let zh = chinese[room.lowercased()] { return zh }
        guard let first = room.first else { return room }
        return first.uppercased() + room.dropFirst()
    }
}

/// 会话列表右上角的时间，照微信的中文写法。
///
/// Chris 12-09 09:17：今天「上午 9:06 / 下午 3:20 / 晚上 11:37 / 早上 7:27」，昨天「昨天 晚上 8:37」，
/// 一周内「星期三」，更早「12月3日」，跨年「2025年12月3日」。
/// 时段照微信：凌晨 0–5、早上 5–8、上午 8–12、中午 12–13、下午 13–18、晚上 18–24。
/// 钟点是 12 小时制但不补零（下午 3:20），中午 12 点写 12、凌晨 0 点写 0。
///
/// 不用 `DateFormatter` 拼：系统语言是英文时它会吐 AM/PM 和英文星期，这里要的是固定中文。
enum CCChatTime {
    /// `twentyFourHour`：钟点写成「21:27」而不是「晚上 9:27」。Mac 会话列表用（微信 Mac 版就是 24 小时制，
    /// 两张截图里「21:27」「昨天 15:46」），手机照旧（默认 false）。
    static func label(_ d: Date, now: Date = .now, calendar cal: Calendar = .current,
                      twentyFourHour: Bool = false) -> String {
        // 按「隔了几个自然日」分档，不按 24 小时算 —— 昨晚 11 点的消息今早 8 点看是「昨天」。
        let day = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0
        let hm = twentyFourHour ? clock24(d, cal) : clock(d, cal)
        if day == 0 { return hm }
        if day == 1 { return "昨天 " + hm }
        if day > 1, day < 7 {
            let names = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
            let w = cal.component(.weekday, from: d)   // 1＝星期日
            return names[(w - 1 + 7) % 7]
        }
        let c = cal.dateComponents([.year, .month, .day], from: d)
        let md = "\(c.month ?? 0)月\(c.day ?? 0)日"
        return c.year == cal.component(.year, from: now) ? md : "\(c.year ?? 0)年" + md
    }

    /// 「09:06」「21:27」这样的 24 小时钟点（小时补零，同微信 Mac 版）。
    static func clock24(_ d: Date, _ cal: Calendar) -> String {
        let h = cal.component(.hour, from: d)
        let m = cal.component(.minute, from: d)
        return (h < 10 ? "0\(h)" : "\(h)") + ":" + (m < 10 ? "0\(m)" : "\(m)")
    }

    /// 「上午 9:06」这样的钟点。
    private static func clock(_ d: Date, _ cal: Calendar) -> String {
        let h = cal.component(.hour, from: d)
        let m = cal.component(.minute, from: d)
        let period: String
        switch h {
        case 0 ..< 5: period = "凌晨"
        case 5 ..< 8: period = "早上"
        case 8 ..< 12: period = "上午"
        case 12 ..< 13: period = "中午"
        case 13 ..< 18: period = "下午"
        default: period = "晚上"
        }
        let h12 = h > 12 ? h - 12 : h
        return "\(period) \(h12):" + (m < 10 ? "0\(m)" : "\(m)")
    }
}

/// 头像方块的浅色底：每个 bot 一个稳定的柔和底色。
///
/// Chris 12-09 09:17：微信头像是一块带底色的圆角方块，emoji 直接摆在灰底上显得「没做完」。
/// 按房间名哈希挑一组预设浅色（跟 `CCIdentityColor` 同一个 djb2 哈希，**不用数组下标** ——
/// 下标会随服务端名单顺序变，今天是桃色明天变蓝）。深色模式换成同色相压暗的一档，
/// 不然一块亮粉色在深色页面上很扎眼。
enum CCAvatarTint {
    private static let palette: [(light: UInt32, dark: UInt32)] = [
        (0xFDE7D6, 0x4A3528), // 桃
        (0xDFF0E3, 0x24402D), // 薄荷
        (0xDCEBFA, 0x233A52), // 天蓝
        (0xEDE3F7, 0x3A2D4D), // 薰衣草
        (0xFBE3EC, 0x4D2A37), // 樱粉
        (0xFBF1CF, 0x4A4126), // 奶油黄
        (0xDDF2F1, 0x1F4442), // 青
    ]

    static func color(for room: String) -> Color {
        var hash: UInt64 = 5381
        for byte in room.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        let p = palette[Int(hash % UInt64(palette.count))]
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

/// 点一下就弹换头像（Chris 12-09 11:37：「我点我自己的头像，你也不给我换照片」）。
/// 自带弹窗状态，放在哪都能用：Mac 图标栏顶上、聊天里「我」的气泡旁边。
struct CCMyAvatarButton: View {
    let side: CGFloat
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: { CCMyAvatar(side: side) }
            .buttonStyle(.plain)
            .sheet(isPresented: $editing) {
                CCIconPickerSheet(room: CCMyAvatar.key)
                #if os(iOS)
                    .presentationDetents([.medium])
                #endif
            }
    }
}


// MARK: - 功能开关

/// 暂时下线的功能。Chris 12-09 17:2x：Gemini Live 语音助手归档（不好用，等新版再说），
/// 「语音通话」按钮点了没人接，先藏起来。恢复：改成 true，并把服务端 lk-gemini-agent 重新启用。
enum CCFeatures {
    nonisolated static let voiceCall = false
}
