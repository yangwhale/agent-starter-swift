import SwiftUI

/// 聊天列表最后一行那张「bot 正在干活」卡片：顶上一条飞书同款的浅青绿标题条，下面是流水区（浅灰底）。
/// 底色和圆角卡片自己画（标题条要跟着卡片上边两个圆角走）；宽度和左对齐由外面定 ——
/// 新聊天页是 `CCWorkingRow`（列表里的一行，bot 头像 ＋ 卡片，卡片固定取 bot 气泡最大宽 `CCChatRowView.bubbleOuterMax`），
/// 老界面是 `ChatView.workingCard`（头像右边，同一个气泡上限）。两边都在列表里、跟消息一起滚（Chris 12-19 22:02）。
///
/// Chris 12-09 08:2x：「现在 CloseCrab 聊天窗口里缺少一种一发消息就能看到服务器正在干活的感受，
/// 像飞书那样一传话就弹出一个卡片，卡片里的内容其实没啥用我也不怎么看，但它一直在那刷刷刷刷着，
/// 看着就很舒服。」
///
/// ```
/// ╭──────────────────────────────────────────╮
/// │ 💦🦀💨 正在用十亿参数帮你想...      12 秒 › │ ← 浅青绿标题条（12-19 21:47），螃蟹 5 秒一帧、2 帧换一句
/// ├──────────────────────────────────────────┤
///    在读 CCBotStatus.swift
///    在跑 git status
///    在搜 ccBubble          ← 新的一条从底下推上来，最旧的往上淡出
/// ```
///
/// - **忙不忙看 `snap.on`**（协议：主 turn 在不在跑）。在等人（`wait` 非空）时卡片不收，
///   螃蟹和俏皮话换成橘色举手和等什么 —— 这一轮还没完，收起来再弹出来反而闹。
/// - **计时取 `CCBotStatus.busySince`**（按协议 `sec` 倒推的起点），不从卡片出现那一刻起算 ——
///   退出聊天页再进来不归零。秒数本地每秒走（协议第七节第 1 条：属性限频、没变不发，不本地补时就停住）。
/// - 流水是 `cc.bot.step`（`CCBotStatus.steps`，只留最近 4 条）。还没来过就显示这一轮的任务 / 此刻动作，
///   规则同 `CCBotStatusStrip.mainSummary`。
/// - **高度从出现那一刻起固定**（Chris 12-19 21:35）：流水区永远占 `CCWorkingCardRules.reservedLines`（4）行，
///   没满的行留空；螃蟹 / 举手那一行固定 `indicatorSide` 高，换帧换图不改行高。一轮里卡片只在出现和消失时改一次高度，
///   它是列表里的一行，高度不变 ⇒ 换步骤时上面的消息一动不动（iOS 的行高只量一次，见 `CCChatListController.measure`）。
///   规则在 `CCWorkingCardRules`（离线测过）。
/// - **标题条**（Chris 12-19 21:47「上边螃蟹跑的那个条条，应该跟飞书一样的背景色」）：顶行撑满卡片宽，
///   底色是飞书进度卡片 `turquoise` 模板那种浅青绿（在等人时浅橘），标题字深青绿 / 深橘，秒数和「›」灰。
///   上下内边距 `CCWorkingCardRules.headerPadV` 是常数、顶行本身固定 `indicatorSide` 高 —— 卡片总高仍是固定值。
struct CCWorkingCard: View {
    var status: CCBotStatus
    /// 整张能点开步骤详情页（2026-12-14）。真的话顶上那行最右画一个「›」，告诉人这里能点。
    var openable = false
    /// 左上角画气泡那样的小三角、指向左边的头像（12-19 22:02 卡片前面加了头像）。三角落在标题条那一段
    /// （标题条 32pt 高，三角在 12…23pt），颜色取标题条左端的底色，看起来是标题条伸出去的一角。
    var showsTail = false

    /// 定时器起点。**存下来，不每次写 `.now`** —— 理由见 `CCBotStatusStrip.epoch`。
    @State private var epoch = Date.now
    /// 俏皮话的随机种子，卡片出现时掷一次（飞书是卡片出现时 `random.randint` 挑第一句）。
    @State private var tipSeed = UInt64.random(in: .min ... .max)
    /// 看不见就别每秒重算 —— 见 `CCRenderGate`。
    @Environment(\.ccRendering) private var rendering

    /// 顶上那行的固定高度：螃蟹帧和举手都放进这么高的框，换帧 / 换图不改这一行的高度。
    private static let indicatorSide: CGFloat = 18
    /// 卡片圆角。`CCWorkingRow` 的「正在停止…」遮罩用同一个数。
    static let cornerRadius: CGFloat = 10
    private static let padH: CGFloat = 3 * .grid

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, Self.padH)
                .padding(.vertical, CGFloat(CCWorkingCardRules.headerPadV))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(headerFill)
            lines
                .padding(.horizontal, Self.padH)
                .padding(.vertical, 2 * .grid)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05))
        // 标题条的上边两个角跟着卡片圆角走：整张一起裁
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        // 三角挂在裁剪外面（不然被圆角裁掉）；尺寸和位置跟 `ccBubble` 的尾巴同一组数
        .background(alignment: .topLeading) {
            if showsTail {
                CCBubbleTail(pointsLeft: true)
                    .fill(tint(\.start))
                    .frame(width: 6, height: 11)
                    .offset(x: -5, y: 12)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var waiting: String { status.snap?.wait ?? "" }

    /// 当前状态的标题条配色（明暗两份由系统按外观挑）。在等人用浅橘，在忙用飞书 turquoise 那种浅青绿。
    private func tint(_ pick: (CCWorkingCardRules.HeaderTint) -> UInt32) -> Color {
        let w = !waiting.isEmpty
        return Color(light: Color(hex: pick(CCWorkingCardRules.headerTint(waiting: w, dark: false))),
                     dark: Color(hex: pick(CCWorkingCardRules.headerTint(waiting: w, dark: true))))
    }

    /// 标题条底：从左到右轻微渐变（飞书 header 的观感）。
    private var headerFill: some View {
        LinearGradient(colors: [tint(\.start), tint(\.end)], startPoint: .leading, endPoint: .trailing)
    }

    // MARK: - 顶上那行：冒汗螃蟹 ＋ 俏皮话 ……… 12 秒（在等人时：举手 ＋「等什么 · 12 秒」）

    private var header: some View {
        HStack(spacing: 2 * .grid) {
            // 看不见时周期拉到一小时（等于停跳）—— 跟 `CCBotStatusStrip.sampler` 同一个写法和理由。
            // 螃蟹帧 5 秒一换、秒数 1 秒一走，同一棵 TimelineView 都管了，不另起定时器。
            TimelineView(.periodic(from: epoch, by: rendering ? 1 : 3600)) { ctx in
                let now = max(ctx.date, Date.now)
                if waiting.isEmpty {
                    busyHeader(at: now)
                } else {
                    waitingHeader(at: now)
                }
            }
            if openable {
                Spacer(minLength: 2 * .grid)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint(\.secondary))
            }
        }
    }

    /// 在忙：飞书进度卡片同款标题（Chris 12-19 21:40「换成跟飞书一样的……小螃蟹冒汗跑来跑去，后面是骚话列表」）。
    /// 帧和句子的挑法在 `CCWittyTipsRules`，内容由 `tools/generate-witty-tips.py` 从 feishu.py 生成。
    /// 螃蟹代替原来的转圈表示「在忙」，放进跟举手同高（`indicatorSide`）的框，这一行高度不随换帧变；
    /// 俏皮话一行截断；用时挪到最右、小一号灰字，长句子先截俏皮话、不挤掉秒数。
    private func busyHeader(at now: Date) -> some View {
        let elapsed = now.timeIntervalSince(epoch)
        return HStack(spacing: 1.5 * .grid) {
            Text(verbatim: CCWittyTipsRules.crab(elapsed: elapsed))
                .font(.system(size: 14))
                .lineLimit(1)
                .fixedSize()
                .frame(height: Self.indicatorSide)
            Text(verbatim: CCWittyTipsRules.tip(seed: tipSeed, elapsed: elapsed))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint(\.title))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            elapsedText(at: now)
        }
        .frame(height: Self.indicatorSide)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: headline(label: "处理中", at: now)))
    }

    /// 在等人：橘色举手 ＋ 等什么（深橘标题字，一行截断）……… 秒数挪到最右、灰字（跟在忙那行同一个排法）。
    private func waitingHeader(at now: Date) -> some View {
        HStack(spacing: 1.5 * .grid) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 13))
                .foregroundStyle(tint(\.title))
                .frame(width: Self.indicatorSide, height: Self.indicatorSide)
            Text(verbatim: waiting)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint(\.title))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            elapsedText(at: now)
        }
        .frame(height: Self.indicatorSide)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: headline(label: waiting, at: now)))
    }

    /// 标题条最右的用时：小一号灰字，不截断（长句子先截标题）。
    @ViewBuilder
    private func elapsedText(at now: Date) -> some View {
        if let since = status.busySince {
            Text(verbatim: CCBotStatus.durationText(now.timeIntervalSince(since)))
                .font(.system(size: 12))
                .foregroundStyle(tint(\.secondary))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
    }

    /// `max(ctx.date, .now)`：快照一来 `busySince` 会按新的 `sec` 重新对一次，那一下重算时
    /// `ctx.date` 还是上一跳的时刻（最多旧一秒），直接用会让秒数往回跳一格。
    private func headline(label: String, at now: Date) -> String {
        guard let since = status.busySince else { return label }
        return "\(label) · " + CCBotStatus.durationText(now.timeIntervalSince(since))
    }

    // MARK: - 下面那几行流水

    private var recent: [CCWorkingCardRules.StepRow] {
        CCWorkingCardRules.recentRows(steps: status.steps, stepSeq: status.stepSeq)
    }

    private var fallback: [String] {
        let s = status.snap
        return CCWorkingCardRules.fallbackLines(hasSnapshot: s != nil, task: s?.task ?? "", act: s?.act ?? "")
    }

    /// 流水区：**先用 `reservedLines` 行看不见的占位撑出固定高度**，真正的流水叠在上面、从上往下排。
    /// 占位跟真流水同一个字号和行距，所以「固定高度」跟着动态字号一起变，不写死点数。
    /// 真流水那层 `.clipped()`：换行动画那一下进出的两行同时在场，也只在固定框里滑，不把卡片撑高。
    private var lines: some View {
        VStack(alignment: .leading, spacing: Self.lineSpacing) {
            ForEach(0 ..< CCWorkingCardRules.reservedLines, id: \.self) { _ in stepText("…") }
        }
        .hidden()
        .accessibilityHidden(true)
        .overlay(alignment: .topLeading) { liveLines }
        .clipped()
    }

    private static let lineSpacing: CGFloat = 3

    @ViewBuilder
    private var liveLines: some View {
        let rows = recent
        if rows.isEmpty {
            VStack(alignment: .leading, spacing: Self.lineSpacing) {
                // 按位置当 id：任务和动作可能是同一句，拿文字当 id 会撞。
                ForEach(Array(fallback.enumerated()), id: \.offset) { stepText($0.element) }
            }
        } else {
            VStack(alignment: .leading, spacing: Self.lineSpacing) {
                ForEach(rows) { r in
                    stepText(r.text)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)))
                }
            }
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
