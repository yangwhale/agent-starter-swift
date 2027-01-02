#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import SwiftUI

/// 聊天页 / 会话列表的配色，照微信（Chris 2026-12-07 23:29 发的参考图），**跟系统深浅色走**：
/// 深色＝中性深灰底、灰气泡、暗绿气泡；浅色＝浅灰底、白气泡、微信那种亮绿。自己气泡一律深色字。
///
/// ⚠️ 12-08 06:53 截图：第一版只写了深色值，手机在浅色模式下名字用的是自适应前景色（变成深色），
/// 叠在写死的深灰底上几乎看不见。底色和前景必须同一套深浅判断。
enum CCChatLook {
    static let background = Color.ccAdaptive(light: Color(white: 0.93), dark: Color(white: 0.07))
    static let theirs = Color.ccAdaptive(light: .white, dark: Color(white: 0.17))
    static let mine = Color.ccAdaptive(light: Color(red: 149 / 255, green: 236 / 255, blue: 105 / 255),
                                       dark: Color(red: 0.24, green: 0.71, blue: 0.41))
    /// 自己气泡（绿底）上的字：照飞书正文色 #1F2329（2026-12-15，原来是黑色 88% ≈ #1F1F1F 偏黑）。气泡绿不动。
    static let onMine = CCChatType.inkLight
    /// 微信的品牌绿 #07C160：标签栏选中、开关、当前头像框用它。气泡那个浅绿（#95EC69）只用在气泡上 ——
    /// Chris 2026-12-08 11:25：「这个绿也太浅了，跟微信那个绿的色号不一样」（标签栏染的是气泡色）。
    static let brand = Color(red: 7 / 255, green: 193 / 255, blue: 96 / 255)
    static let timestamp = Color.ccAdaptive(light: Color(white: 0.55), dark: Color(white: 0.45))
    /// 输入行底条（比聊天底略浅 / 略深一档）和输入框底色。
    static let inputBar = Color.ccAdaptive(light: Color(white: 0.97), dark: Color(white: 0.11))
    static let field = Color.ccAdaptive(light: .white, dark: Color(white: 0.19))
    static let hairline = Color.ccAdaptive(light: Color(white: 0.85), dark: Color(white: 0.2))
    // 会话列表 / 标签栏，照微信首页（Chris 2026-12-08 13:08「做成一模一样的」）：
    // 顶部和搜索区灰底 #EDEDED，列表行白底，次要字 #B2B2B2，分隔线 #E5E5E5，标签栏 #F7F7F7。
    static let page = Color.ccAdaptive(light: Color(red: 237 / 255, green: 237 / 255, blue: 237 / 255),
                                       dark: Color(white: 0.07))
    static let row = Color.ccAdaptive(light: .white, dark: Color(white: 0.1))
    /// Mac 左栏里右边正打开着的那一行（微信 Mac 版的选中灰）。手机不用。
    static let selectedRow = Color.ccAdaptive(light: Color(white: 0.87), dark: Color(white: 0.2))
    /// 次要字（列表时间 / 预览）。2026-12-15 照飞书移动端 #8F959E（原来微信的 #B2B2B2，见 `CCChatType.mutedLight`）。
    static let secondaryText = Color.ccAdaptive(light: CCChatType.mutedLight, dark: Color(white: 0.42))
    /// 名字 / 标题。2026-12-15 照飞书 #1F2329（原来 #191919，见 `CCChatType.inkLight`）。
    static let primaryText = Color.ccAdaptive(light: CCChatType.inkLight, dark: Color(white: 0.9))
    /// 手机 bot 回复正文：浅色照飞书 #1F2329（原来 `.fg0` 带紫调的 #14152B），深色维持 `.fg0` 的深色值。
    static let body = Color.ccAdaptive(light: CCChatType.inkLight,
                                       dark: Color(red: 0.949, green: 0.953, blue: 0.980))
    static let separator = Color.ccAdaptive(light: Color(red: 229 / 255, green: 229 / 255, blue: 229 / 255),
                                            dark: Color(white: 0.17))
    static let tabBar = Color.ccAdaptive(light: Color(red: 247 / 255, green: 247 / 255, blue: 247 / 255),
                                         dark: Color(white: 0.09))
}

extension Color {
    /// 一个跟系统深浅色走的颜色。
    static func ccAdaptive(light: Color, dark: Color) -> Color {
        #if os(macOS)
            Color(NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
            })
        #else
            Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #endif
    }
}

/// 气泡侧边那个小尖角（微信那种），尖朝 `pointsLeft` 那边。
/// `nonisolated`：工程默认 MainActor 隔离，`Shape.path(in:)` 是非隔离要求（同 `CCTileNeckShape`）。
nonisolated struct CCBubbleTail: Shape {
    var pointsLeft: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if pointsLeft {
            p.move(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        }
        p.closeSubpath()
        return p
    }
}
