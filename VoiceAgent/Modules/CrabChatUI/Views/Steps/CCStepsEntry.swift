import SwiftUI

/// 步骤页的标题：这一轮在干什么 ＋ 状态点 ＋ 开始时刻（12-14 晚，Chris：「这一轮一步、这一轮两步……看不出任何信息」）。
/// 步数不进标题（信息卡片里有）。iPhone 导航栏、Mac / iPad 步骤 tab 顶上那行、sidebar tab 上都用它。
@MainActor
struct CCTurnHeading {
    let title: String
    let dot: CCStepsTabs.Dot
    let start: Date?

    init(slot: CCRoomSlot, log: String, columns: Int = CCTurnTitle.pageColumns) {
        let status = slot.botStatus
        let r = status.records[log]
        let snap = status.snap
        let live = status.currentLog == log && snap?.on == true
        // 任务跟信息卡片「任务」那行同一个来源：按日志 id 认的那份为准，没有时才看说的是这一轮的快照。
        let liveTask = snap?.log == log ? (snap?.task ?? "") : ""
        let task = (r?.task.isEmpty == false ? r?.task : nil) ?? liveTask
        let settled = !live && (r?.complete == true || r?.endedAt != nil)
        // 服务端的概括式短标题优先（`Record.title`，按日志 id 记的；还没记上时看说的是这一轮的快照），没有就截断兜底。
        let liveTitle = snap?.log == log ? snap?.title : nil
        let serverTitle = (r?.title.isEmpty == false ? r?.title : nil) ?? liveTitle
        title = CCTurnTitle.pick(title: serverTitle, task: task, settled: settled, columns: columns)
        dot = r == nil && !live ? .unknown : CCStepsTabs.mainDot(status: r?.status ?? "", live: live)
        start = r?.startedAt
    }

    var startText: String? { start.map { CCTurnTitle.startText($0, now: .now) } }

    /// 读屏 / 悬停提示：「研究一下这个，在跑，21:51 开始」。
    var a11y: String {
        var p = [title, CCStepsLook.dotText(dot)]
        if let t = startText { p.append("\(t) 开始") }
        return p.joined(separator: "，")
    }
}

/// 标题前的状态点：在跑蓝点＋外圈呼吸（跟回复气泡步骤图标的角标同一个蓝、同一套呼吸；「减少动态效果」开着不呼吸），
/// 完成绿、出错红、被打断橘、不明灰。
struct CCTurnDot: View {
    let dot: CCStepsTabs.Dot
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ccRendering) private var rendering

    var body: some View {
        let color = CCStepsLook.dotColor(dot)
        ZStack {
            if dot == .running && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !rendering)) { ctx in
                    let b = CCStepsTabs.breath(at: ctx.date.timeIntervalSinceReferenceDate)
                    Circle()
                        .fill(color)
                        .frame(width: size * 1.8, height: size * 1.8)
                        .scaleEffect(b.scale)
                        .opacity(b.opacity)
                }
            }
            Circle().fill(color).frame(width: size, height: size)
        }
        .frame(width: size * 2.4, height: size * 2.4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 标题一行。`stacked`：iPhone 导航栏里排两行（标题 / 时刻），宽屏排一行（时刻靠右）。
struct CCTurnTitleLine: View {
    let heading: CCTurnHeading
    var stacked = false

    var body: some View {
        Group {
            if stacked {
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        CCTurnDot(dot: heading.dot)
                        Text(verbatim: heading.title)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            // 服务端标题晚到 1 秒左右：原地换字，不淡入淡出
                            .transaction { $0.animation = nil }
                    }
                    if let t = heading.startText {
                        Text(verbatim: t)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(CCStepsLook.secondary)
                    }
                }
            } else {
                HStack(spacing: 4) {
                    CCTurnDot(dot: heading.dot)
                    Text(verbatim: heading.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CCStepsLook.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .transaction { $0.animation = nil }
                    Spacer(minLength: 8)
                    if let t = heading.startText {
                        Text(verbatim: t)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(CCStepsLook.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .help(Text(verbatim: heading.a11y))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: heading.a11y))
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - 回复气泡上的入口

/// 回复气泡播放控制那排最右：一颗「列表」图标（12-14 起，原来是「18 步 · 1分12秒 ›」文字）。只有调过工具的轮次才有（没有过程可看就不挂）。
/// Mac 上跟播放控制一样平时压淡、鼠标移上去才亮。
struct CCStepsEntry: View {
    let slot: CCRoomSlot
    let turn: CCTurnSteps.TurnRef
    var hovering = false
    @Environment(\.ccOpenSteps) private var openSteps

    var body: some View {
        if let openSteps {
            let r = slot.botStatus.records[turn.log]
            let tools = r?.complete == true ? (r?.totalTools ?? turn.tools) : turn.tools
            let dur = r?.duration ?? turn.duration
            // 这一轮（按这条回复对应的日志 id，不是最新那一轮）还有几个子助手在跑（2026-12-15）。
            // 主助手还在跑、拿不到这一轮的记录 ⇒ 什么都不画（规则见 `CCStepsTabs.entryBadge`）。
            let badge = slot.botStatus.entryBadge(log: turn.log)
            Button {
                openSteps(CCStepsRoute(log: turn.log, sub: "", title: "这一轮"))
            } label: {
                // 只放一颗图标，跟左边播放控制同大小同点击区。原来写「18 步 · 1分12秒 ›」，
                // 手机上气泡窄，排在五颗播放键后面被截成「1 步 · 1…」（Chris 2026-12-14 截图）。
                // 步数和耗时进详情页顶上的信息条看；Mac 悬停提示、读屏标签里也带着。
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(badge.busy ? CCStepsLook.blue : Self.tint)
                    .overlay(alignment: .topTrailing) {
                        CCStepsEntryBadge(badge: badge)
                            .offset(x: 7, y: -6)
                    }
                    .frame(width: CCHitRules.Reply.entry.width, height: CCHitRules.Reply.entry.height)
                    // 往左吃掉跟重播键之间空隙的一半（不留死区、不抢重播的点），手机上下再补到 44（`CCHitRules.Reply`）。
                    .ccHitOutset(CCHitRules.Reply.entryOutset(CCHitRules.current))
            }
            .buttonStyle(.plain)
            // Mac 上平时压淡；有子助手在跑 / 有红点时不压，不然角标也跟着淡得看不见。
            .opacity(Self.dimsWhenIdle && !hovering && !badge.busy && !badge.redDot ? 0.3 : 1)
            .help(Text(verbatim: badge.busy
                    ? "\(badge.running) 个子助手还在跑 · " + CCTurnSteps.entryLabel(tools: tools, duration: dur)
                    : CCTurnSteps.entryLabel(tools: tools, duration: dur)))
            .accessibilityLabel(Text(verbatim: CCStepsTabs.entryA11y(
                badge, idle: "查看这一轮的过程，\(tools) 步，\(CCTurnSteps.durationText(dur))")))
            .accessibilityHint(Text(verbatim: badge.busy || badge.redDot
                    ? "\(tools) 步，\(CCTurnSteps.durationText(dur))" : ""))
        }
    }

    #if os(macOS)
        private static let dimsWhenIdle = true
        private static let tint: Color = CCMacLook.icon
    #else
        private static let dimsWhenIdle = false
        private static let tint: Color = .fg2
    #endif
}

/// 步骤图标右上角：还有子助手在跑 ⇒ 蓝底白字的个数（跟 tab 栏「在跑」点同一个蓝）＋外面一圈呼吸；
/// 全部跑完但有出错 / 中断、还没点开看过 ⇒ 静态小红点；其余什么都不画。
///
/// 呼吸只在「减少动态效果」关着、而且这块在屏上（`ccRendering`）时走；开着就只画静态角标。
/// 输入栏「在跑的任务」按钮（`CCActiveTurnsButton`）也用它，数字换成在跑的轮次数。
struct CCStepsEntryBadge: View {
    let badge: CCStepsTabs.EntryBadge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ccRendering) private var rendering

    private static let size: CGFloat = 15

    var body: some View {
        if badge.busy {
            ZStack {
                if !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !rendering)) { ctx in
                        let b = CCStepsTabs.breath(at: ctx.date.timeIntervalSinceReferenceDate)
                        Circle()
                            .fill(CCStepsLook.blue)
                            .frame(width: Self.size, height: Self.size)
                            .scaleEffect(b.scale)
                            .opacity(b.opacity)
                    }
                }
                Text(verbatim: badge.countText)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 3.5)
                    .frame(minWidth: Self.size, minHeight: Self.size)
                    .background(Capsule().fill(CCStepsLook.blue))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else if badge.redDot {
            Circle()
                .fill(CCStepsLook.red)
                .frame(width: 8, height: 8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
