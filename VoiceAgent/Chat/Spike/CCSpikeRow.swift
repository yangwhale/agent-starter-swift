import SwiftUI

// 第 0 步原型里 iOS（UIKit 列表）和 Mac（SwiftUI 列表）共用的行：尺寸常量、显示状态、计数器、行视图。
// 行视图只读控制器 / 提交器提交的 `CCSpikeLook`，尺寸全部用 `CCSpikeMetrics` 画成固定值，所以「算出的高 ＝ 渲染的高」。

#if os(iOS) || os(macOS)
    // MARK: - 尺寸常量（行视图用同一套画固定尺寸，所以「算出的高 ＝ 渲染的高」）

    enum CCSpikeMetrics {
        static let sideInset: CGFloat = 12
        static let avatar: CGFloat = 36
        static let gap: CGFloat = 8
        static let spacerMin: CGFloat = 48
        static let status: CGFloat = 20
        static let timeRow: CGFloat = 20
        static let timeBelow: CGFloat = 6
        static let pillRow: CGFloat = 24
        static let pillAbove: CGFloat = 6
        static let rowSpacing: CGFloat = 12
        static let pad: CGFloat = 8
        static let fontSize: CGFloat = 16

        static func style(mine: Bool) -> CCBubbleTextStyle {
            CCBubbleTextStyle(size: fontSize, lineSpacing: CCChatType.lineSpacing(for: fontSize),
                              color: mine ? .white : .primary, markdown: !mine)
        }

        /// 气泡正文最宽多少（一行里扣掉边距、头像、间距、另一侧的留白、状态标记、气泡内边距）。
        static func contentMax(rowWidth: CGFloat) -> CGFloat {
            max(40, rowWidth - 2 * sideInset - avatar - gap - spacerMin - status - 2 * CCChatType.bubblePadH)
        }

        static func bubbleBox(_ text: CGSize) -> CGSize {
            CGSize(width: text.width + 2 * CCChatType.bubblePadH, height: text.height + 2 * CCChatType.bubblePadV)
        }

        static func rowHeight(_ look: CCSpikeLook) -> CGFloat {
            let main = max(avatar, bubbleBox(look.text).height)
            return (look.neighbors.showsTime ? timeRow + timeBelow : 0) + main
                + (look.reactions.isEmpty ? 0 : pillAbove + pillRow)
        }
    }

    // MARK: - 显示状态（控制器提交的那一份）

    struct CCSpikeLook: Equatable {
        var id: String
        var mine: Bool
        var body: String
        var sending: Bool
        var reactions: [String]
        var neighbors: CCChatListRules.Neighbors
        var ts: Double
        /// 正文排版尺寸（量字器量的，宽 ≤ `contentMax`）。
        var text: CGSize
        var flash: Bool = false
    }

    /// 测试计数（S11）：行视图 `body` 求值次数、格子配置次数。
    @MainActor
    enum CCSpikeCounters {
        static var rowBodies: [String: Int] = [:]
        static var cellConfigs = 0
        static func reset() { rowBodies = [:]; cellConfigs = 0 }
        static func tick(_ id: String) { rowBodies[id, default: 0] += 1 }
    }

    // MARK: - 行视图（只读 `CCSpikeLook`）

    struct CCSpikeRow: View {
        let look: CCSpikeLook

        var body: some View {
            let _ = CCSpikeCounters.tick(look.id)
            let box = CCSpikeMetrics.bubbleBox(look.text)
            let mainH = max(CCSpikeMetrics.avatar, box.height)
            VStack(spacing: 0) {
                if look.neighbors.showsTime {
                    Text(verbatim: Self.stamp(look.ts))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: CCSpikeMetrics.timeRow)
                    Color.clear.frame(height: CCSpikeMetrics.timeBelow)
                }
                HStack(alignment: .top, spacing: CCSpikeMetrics.gap) {
                    if look.mine {
                        Spacer(minLength: 0)
                        Group {
                            if look.sending { ProgressView().controlSize(.mini) } else { Color.clear }
                        }
                        .frame(width: CCSpikeMetrics.status, height: CCSpikeMetrics.avatar)
                        bubble(box)
                        avatar(Color.green.opacity(0.6))
                    } else {
                        avatar(Color.gray.opacity(0.4))
                        bubble(box)
                        Spacer(minLength: 0)
                    }
                }
                .frame(height: mainH, alignment: .top)
                if !look.reactions.isEmpty {
                    Color.clear.frame(height: CCSpikeMetrics.pillAbove)
                    HStack(spacing: 6) {
                        if look.mine { Spacer(minLength: 0) }
                        ForEach(look.reactions, id: \.self) { e in
                            Text(verbatim: e).font(.system(size: 14))
                                .padding(.horizontal, 7)
                                .frame(height: CCSpikeMetrics.pillRow)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                        if !look.mine { Spacer(minLength: 0) }
                    }
                    .padding(.horizontal, CCSpikeMetrics.avatar + CCSpikeMetrics.gap)
                    .frame(height: CCSpikeMetrics.pillRow)
                }
            }
            .padding(.horizontal, CCSpikeMetrics.sideInset)
            .frame(height: CCSpikeMetrics.rowHeight(look), alignment: .top)
            .background(Color.yellow.opacity(look.flash ? 0.25 : 0))
            .accessibilityIdentifier(look.id)
        }

        private func bubble(_ box: CGSize) -> some View {
            CCBubbleText(text: look.body, style: CCSpikeMetrics.style(mine: look.mine), copyAll: nil, quote: nil)
                .frame(width: look.text.width, height: look.text.height, alignment: .topLeading)
                .padding(.horizontal, CCChatType.bubblePadH)
                .padding(.vertical, CCChatType.bubblePadV)
                .frame(width: box.width, height: box.height)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(look.mine ? Color.green : Color.gray.opacity(0.18)))
        }

        private func avatar(_ c: Color) -> some View {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(c)
                .frame(width: CCSpikeMetrics.avatar, height: CCSpikeMetrics.avatar)
        }

        private static func stamp(_ ts: Double) -> String {
            let f = DateFormatter()
            f.dateFormat = "M月d日 HH:mm"
            return f.string(from: Date(timeIntervalSince1970: ts))
        }
    }

#endif
