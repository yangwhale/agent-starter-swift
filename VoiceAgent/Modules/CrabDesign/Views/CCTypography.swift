import SwiftUI

/// 房间方块上的两处字。
///
/// 原来这里有一套「房间名用手写体」（Patrick Hand，OFL），Chris 2026-12-16 18:17：
/// 「从来没用过」—— 开关、字体文件、运行时注册一起删了，房间名统一用系统字。
///
/// ## ⚠️ 为什么用 `size:` 而不是文本样式
///
/// 收到的 `size` **是调用方已经按动态字号缩放好的值**（`@ScaledMetric`）：
/// 字和承载它的方块用同一个系数长，辅助功能字号下名字不会被挤成「J…」。
/// `Font.system(size:)` 本身不跟系统字号，正好不会再缩放一遍。
nonisolated enum CCType {
    /// 方块底下那行房间名。`size` 须为已缩放值。
    static func roomName(_ size: CGFloat) -> Font {
        .system(size: size, weight: .medium, design: .rounded)
    }

    /// 方块中间那个字 —— 没设过自定义图标时显示的名字首字母。
    static func roomInitial(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold)
    }
}
