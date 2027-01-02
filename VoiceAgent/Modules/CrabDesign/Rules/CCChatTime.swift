import Foundation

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
