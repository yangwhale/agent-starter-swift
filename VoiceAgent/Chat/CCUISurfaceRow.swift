import A2UICore
import A2UISwiftUI
import SwiftUI

/// 聊天流里渲染一张官方 A2UI `Surface`（官方 Basic 清单，见 `CCA2UICatalogs`，无自定义组件）。
/// 左侧对齐 bot 头像，宽度跟 bot 气泡 / 处理中卡片一致；提交动作时在底部展示轻量回执。
struct CCUISurfaceRow: View {
    let surfaceID: String
    let viewModel: SurfaceViewModel
    let slot: CCRoomSlot
    let chatWidth: CGFloat

    @Environment(\.ccWide) private var wide

    private var cardWidth: CGFloat {
        CCChatRowView.bubbleOuterMax(chatWidth: chatWidth, wide: wide)
    }

    var body: some View {
        let store = slot.uiStore
        let status = store.actionStatus[surfaceID]
        let submitting = store.isSubmitting(surfaceID)
        let resolvedWidth = cardWidth.isFinite && cardWidth > 0 ? cardWidth.rounded() : 0

        HStack(alignment: .top, spacing: CCChatRowView.avatarGap) {
            CCChatRowView.botAvatarView(room: slot.name)
            VStack(alignment: .leading, spacing: 6) {
                CCUISurfaceCardBody(surfaceID: surfaceID, viewModel: viewModel, slot: slot, submitting: submitting)
                    .equatable()
                    .overlay {
                        // 刚到达：描一圈边再淡掉，提示「讲到这张了」
                        RoundedRectangle(cornerRadius: CCA2UICardStyle.cornerRadius, style: .continuous)
                            .strokeBorder(CCA2UIPalette.brandBlue, lineWidth: 2.5)
                            .opacity(store.highlighted == surfaceID ? 1 : 0)
                            .animation(.easeOut(duration: store.highlighted == surfaceID ? 0.15 : 0.7), value: store.highlighted == surfaceID)
                            .allowsHitTesting(false)
                    }

                if let status {
                    statusBar(status)
                }
            }
            .frame(width: resolvedWidth > 0 ? resolvedWidth : nil, alignment: .leading)
            Spacer(minLength: CCChatRowView.trailingGap)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cc.row.a2ui.\(surfaceID)")
    }

    /// 隔离 `Surface` 子树：只要 `viewModel` 实例与提交态未变，外层列表或兄弟行刷新时直接跳过整棵卡片 diff。
    private struct CCUISurfaceCardBody: View, Equatable {
        let surfaceID: String
        let viewModel: SurfaceViewModel
        let slot: CCRoomSlot
        let submitting: Bool

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.surfaceID == rhs.surfaceID && lhs.viewModel === rhs.viewModel && lhs.slot === rhs.slot && lhs.submitting == rhs.submitting
        }

        var body: some View {
            Surface(
                viewModel: viewModel,
                catalogs: CCA2UICatalogs.all
            )
            .ccA2UIStyling(slot: slot)
            .environment(\.ccA2UISurfaceID, surfaceID)
            .id(ObjectIdentifier(viewModel))
            .disabled(submitting)
            .opacity(submitting ? 0.65 : 1.0)
        }
    }

    @ViewBuilder
    private func statusBar(_ status: CCUISurfaceStore.ActionStatus) -> some View {
        HStack(spacing: 6) {
            switch status {
            case .submitting:
                ProgressView()
                    .controlSize(.small)
                Text(verbatim: "正在提交…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            case .submitted(let message):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
                Text(verbatim: message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                Text(verbatim: message)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 6)
    }
}
