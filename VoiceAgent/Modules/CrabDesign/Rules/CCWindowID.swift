import Foundation

/// 主窗口 id。`openWindow(id:)` 要靠它把关掉的窗口叫回来。
///
/// **放在 `#if` 外面**：`VoiceAgentApp` 里 `WindowGroup(id:)` 是全平台共用的
/// —— `#if` 不能把 `WindowGroup {` 的花括号劈开，所以 id 也不能只给 macOS。
enum CCWindowID {
    static let main = "cc.main"
    /// 诊断窗口。**Mac 上它是独立窗口不是 sheet** —— 仪表盘的用法是
    /// 「一边看它一边操作主窗口」，盖成一张纸就只能二选一。
    static let diagnostics = "cc.diagnostics"
}
