import SwiftUI

extension EnvironmentValues {
    /// 「完成」该做什么。设置 / 房间页放在手机底部标签里时，`dismiss()` 什么都不做
    /// （它不是弹出来的），这时由标签栏注入「切回聊天那一格」。nil ＝ 照常 dismiss。
    /// Chris 2026-12-08 11:25：「点了完成啥反应也没有，那啥意思呢？」
    @Entry var ccDone: (() -> Void)? = nil
    /// 设置页推进 / 退出二级页时报一声（true ＝ 在二级页里）。手机底部标签栏据此藏起来：
    /// iOS 设置类 App 进了二级页都不显示底栏；而且我们的底栏是 `safeAreaInset` 挂上去的自绘栏，
    /// 键盘一弹它会被顶到键盘上方、盖住正在编辑的输入框（Chris 2026-12-16 18:28）。nil ＝ 不在标签栏里。
    @Entry var ccSubpage: ((Bool) -> Void)? = nil
}
