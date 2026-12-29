import A2UICore
import A2UISwiftUI
import BasicCatalogSwiftUI
import SwiftUI

/// 聊天流里渲染一张官方 A2UI `Surface`（使用官方 `BasicCatalogImplementation.allCatalogs`，无自定义组件）。
/// 左侧对齐 bot 头像，宽度跟 bot 气泡 / 处理中卡片一致；提交动作时在底部展示轻量回执。
struct CCUISurfaceRow: View {
    let surfaceID: String
    @ObservedObject var viewModel: SurfaceViewModel
    let slot: CCRoomSlot
    let chatWidth: CGFloat

    @Environment(\.ccWide) private var wide

    private var cardWidth: CGFloat {
        CCChatRowView.bubbleOuterMax(chatWidth: chatWidth, wide: wide)
    }

    var body: some View {
        let store = slot.uiStore
        let _ = store.revision
        let status = store.actionStatus[surfaceID]
        let submitting = store.isSubmitting(surfaceID)

        HStack(alignment: .top, spacing: CCChatRowView.avatarGap) {
            CCChatRowView.botAvatarView(room: slot.name)
            VStack(alignment: .leading, spacing: 6) {
                Surface(
                    viewModel: viewModel,
                    catalogs: BasicCatalogImplementation.allCatalogs
                )
                .id(ObjectIdentifier(viewModel))
                .disabled(submitting)
                .opacity(submitting ? 0.65 : 1.0)

                if let status {
                    statusBar(status)
                }
            }
            .frame(width: cardWidth.isFinite && cardWidth > 0 ? cardWidth : nil, alignment: .leading)
            Spacer(minLength: CCChatRowView.trailingGap)
        }
        .padding(.horizontal, CCChatRowView.sideInset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cc.row.a2ui.\(surfaceID)")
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
