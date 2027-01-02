import SwiftUI

/// 聊天页底部那行小灰字：`⏱ 45s · 📊 ctx 74% · 🔄 T40 · 👷 CC · 🧠 Opus 5.5`（Chris 2026-12-13）。
///
/// 只管「画一行字」，放哪由调用处定 —— 手机放输入栏下面的安全区上半截（`ChatInputView`），
/// Mac / iPad 宽屏放聊天页标题栏右侧（`CCMacChatHeader`）。字怎么拼在 `CCStatusLine`（离线测过）。
///
/// - **不能点**：`allowsHitTesting(false)`，手机上它压在安全区里，不能吃掉任何手势。
/// - **只在忙时每秒跳**：耗时由服务端给的开始时刻本地算；不忙时那行字跟时间无关，周期拉到一小时（＝停跳）。
///   看不见（`ccRendering` 假）也停跳。写法同 `CCBotStatusStrip.sampler`：一棵 `TimelineView` 只换周期，
///   不写成 `if 忙 { TimelineView } else { Text }` —— 两棵树切换时整块重建、闪一下。
struct CCStatusFootnote: View {
    let line: CCStatusLine
    let color: Color

    @Environment(\.ccRendering) private var rendering

    private var ticking: Bool { line.busy && line.startedAt != nil && rendering }

    var body: some View {
        TimelineView(.periodic(from: .now, by: ticking ? 1 : 3600)) { _ in
            // 用 `Date.now` 不用 context.date：`line` 从闲变忙时闭包会立刻重跑，
            // 那时 context.date 还是上一次（可能一小时前）的刻度。
            Text(verbatim: line.text(now: Date.now))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .allowsHitTesting(false)
        .accessibilityLabel(Text(verbatim: "状态：" + line.text(now: Date.now)))
    }
}
