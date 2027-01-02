import SwiftUI

// 右侧 sidebar / iPhone 单页的环境值（2026-12-14 sidebar 第一期）。不加平台条件：附件卡片、聊天气泡这些
// 读它们的视图 visionOS 也编，那边环境里没有 ⇒ nil ⇒ 照老路（sheet / 系统浏览器）。

extension EnvironmentValues {
    /// 这块屏按什么排（决定点附件 / 链接走哪条路，规则见 `CCSidebarRules.routeFile` / `routeLink`）。
    /// nil ＝ 这套布局没有 sidebar 也没有单页（visionOS）。
    @Entry var ccSidebarDevice: CCSidebarRules.Device? = nil

    /// 点附件：sidebar 开 tab（Mac / iPad）或推入单页（iPhone）。返回 false ＝ 这一类不归它管
    /// （iOS 的 Office / 表格照旧模态 Quick Look、iPhone 看图照旧全屏），卡片自己走老路。nil ＝ 全走老路。
    @Entry var ccOpenAttachment: ((CCAttachMeta) -> Bool)? = nil

    /// 文件查看器「在浏览器中打开」一个本地 HTML（用户已确认会执行脚本，12-14 22:20）：Mac / iPad 开 sidebar 浏览器 tab，
    /// iPhone 推入浏览器单页。两边都是开 JS 的浏览器网页视图，`loadFileURL` 读权限只给文件所在目录。
    /// nil ＝ 这里没有 App 内浏览器（sheet 老路 / visionOS）：Mac 退回交给系统默认浏览器，iOS 不显示这个入口。
    @Entry var ccOpenLocalPage: ((URL) -> Void)? = nil
}
