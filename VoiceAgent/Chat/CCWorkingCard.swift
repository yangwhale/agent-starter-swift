import SwiftUI

/// 聊天窗口最底下那张「bot 正在干活」卡片的**内容**。头像和气泡底由 `ChatView` 套 ——
/// 跟普通 bot 回复同一套 `ccBubble`，看上去就是 bot 那边弹出来的一条。
///
/// Chris 12-09 08:2x：「现在 CloseCrab 聊天窗口里缺少一种一发消息就能看到服务器正在干活的感受，
/// 像飞书那样一传话就弹出一个卡片，卡片里的内容其实没啥用我也不怎么看，但它一直在那刷刷刷刷着，
/// 看着就很舒服。」
///
/// ```
///  ◌ 处理中 · 12 秒
///    在读 CCBotStatus.swift
///    在跑 git status
///    在搜 ccBubble          ← 新的一条从底下推上来，最旧的往上淡出
/// ```
///
/// - **忙不忙看 `snap.on`**（协议：主 turn 在不在跑）。在等人（`wait` 非空）时卡片不收，
///   转圈换成橘色举手、「处理中」换成等什么 —— 这一轮还没完，收起来再弹出来反而闹。
/// - **计时取 `CCBotStatus.busySince`**（按协议 `sec` 倒推的起点），不从卡片出现那一刻起算 ——
///   退出聊天页再进来不归零。秒数本地每秒走（协议第七节第 1 条：属性限频、没变不发，不本地补时就停住）。
/// - 流水是 `cc.bot.step`（`CCBotStatus.steps`，只留最近 4 条）。还没来过就显示这一轮的任务 / 此刻动作，
///   规则同 `CCBotStatusStrip.mainSummary`。
struct CCWorkingCard: View {
    var status: CCBotStatus
    /// 整张能点开步骤详情页（2026-12-14）。真的话顶上那行最右画一个「›」，告诉人这里能点。
    var openable = false

    /// 定时器起点。**存下来，不每次写 `.now`** —— 理由见 `CCBotStatusStrip.epoch`。
    @State private var epoch = Date.now
    /// 看不见就别每秒重算 —— 见 `CCRenderGate`。
    @Environment(\.ccRendering) private var rendering

    private static let shown = 4

    /// 一条流水。id 用全局序号（`stepSeq` 倒推），**不能用文字** —— 同一句「在跑 git status」会重复出现。
    private struct StepRow: Identifiable {
        let id: Int
        let text: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2 * .grid) {
            header
            lines
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var waiting: String { status.snap?.wait ?? "" }

    // MARK: - 顶上那行：转圈 ＋「处理中 · 12 秒」

    private var header: some View {
        HStack(spacing: 2 * .grid) {
            if waiting.isEmpty {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
            }
            // 看不见时周期拉到一小时（等于停跳）—— 跟 `CCBotStatusStrip.sampler` 同一个写法和理由。
            TimelineView(.periodic(from: epoch, by: rendering ? 1 : 3600)) { ctx in
                Text(verbatim: headline(at: max(ctx.date, Date.now)))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(waiting.isEmpty ? Color.fg1 : Color.orange)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            if openable {
                Spacer(minLength: 2 * .grid)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CCChatLook.timestamp)
            }
        }
    }

    /// `max(ctx.date, .now)`：快照一来 `busySince` 会按新的 `sec` 重新对一次，那一下重算时
    /// `ctx.date` 还是上一跳的时刻（最多旧一秒），直接用会让秒数往回跳一格。
    private func headline(at now: Date) -> String {
        let label = waiting.isEmpty ? "处理中" : waiting
        guard let since = status.busySince else { return label }
        return "\(label) · " + CCBotStatus.durationText(now.timeIntervalSince(since))
    }

    // MARK: - 下面那几行流水

    private var recent: [StepRow] {
        let tail = status.steps.suffix(Self.shown)
        let base = status.stepSeq - tail.count
        return tail.enumerated().map { StepRow(id: base + $0.offset, text: $0.element) }
    }

    /// 还没有流水时的兜底：跑着看任务（用户原话），没有就看此刻在调什么工具。
    private var fallback: [String] {
        guard let s = status.snap else { return ["…"] }
        let out = [s.task, s.act].filter { !$0.isEmpty }
        return out.isEmpty ? ["…"] : out
    }

    @ViewBuilder
    private var lines: some View {
        let rows = recent
        if rows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                // 按位置当 id：任务和动作可能是同一句，拿文字当 id 会撞。
                ForEach(Array(fallback.enumerated()), id: \.offset) { stepText($0.element) }
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(rows) { r in
                    stepText(r.text)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)))
                }
            }
            .clipped()
            .ccAnimation(.easeOut(duration: 0.3), value: status.stepSeq)
        }
    }

    private func stepText(_ s: String) -> some View {
        Text(verbatim: s)
            .font(.system(size: 12))
            .foregroundStyle(CCChatLook.timestamp)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
