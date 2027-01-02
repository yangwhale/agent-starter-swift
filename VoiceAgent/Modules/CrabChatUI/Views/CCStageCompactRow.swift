import SwiftUI

/// 画板分屏聊天流里的紧凑 `show` 卡行：去掉重复大图、「放大看」按钮与独立小播放器，
/// 只留一张小缩略图（或类型图标）与单行标题，点击在画板侧切到对应页。
struct CCStageCompactShowRow: View {
    let item: CCChatItem
    let surfaceID: String
    let slot: CCRoomSlot
    let chatWidth: CGFloat
    let onSelect: () -> Void

    @Environment(\.ccWide) private var wide

    private var resolved: (kind: String, title: String, fileID: String?) {
        var meta = CCStageMeta.parse(item.uiStage)
        if meta == nil, let payload = item.uiPayload,
           let sj = CCLectureStageRules.stageJSONFromLive(msgsJSON: payload, deck: item.turnLog ?? "",
                                                          fid: "", idx: nil, total: nil, allowEmptyAttrs: true) {
            meta = CCStageMeta.parse(sj)
        }
        let kind = meta?.kind ?? "image"
        let rawTitle = meta?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawSection = meta?.section?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = kind == "video" ? "动画" : (kind == "table" ? "表格" : "插图")
        let title = (!rawTitle.isEmpty ? rawTitle : (!rawSection.isEmpty ? rawSection : fallback))
            .replacingOccurrences(of: "**", with: "")
        return (kind, title, meta?.fileID)
    }

    var body: some View {
        let info = resolved
        let maxW = CCChatRowView.bubbleOuterMax(chatWidth: chatWidth, wide: wide)
        HStack(spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    CCStageMiniThumb(room: slot.name, kind: info.kind, fileID: info.fileID)
                    Text(verbatim: info.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: maxW.isFinite && maxW > 0 ? maxW : nil, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.leading, CCChatRowView.avatarSide + CCChatRowView.avatarGap)
            Spacer(minLength: CCChatRowView.trailingGap)
        }
        .accessibilityLabel(Text(verbatim: "画板卡片：\(info.title)"))
        .accessibilityIdentifier("cc.row.stageCompact.\(surfaceID)")
    }
}

private struct CCStageMiniThumb: View {
    let room: String
    let kind: String
    let fileID: String?
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                let icon = kind == "video" ? "film" : (kind == "table" ? "tablecells" : "photo")
                ZStack {
                    Color.primary.opacity(0.06)
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 34, height: 24)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .task(id: "\(room)#\(fileID ?? "")") {
            guard kind != "video", kind != "table", let id = fileID, !id.isEmpty else {
                image = nil
                return
            }
            let url = CCFileStore.shared.thumbURL(room: room, id: id)
                ?? CCFileStore.shared.fullURL(room: room, id: id)
            guard let url else { return }
            if let cached = CCFileImageCache.get(url, 96) {
                image = cached
                return
            }
            image = await CCFileImageCache.decode(url, 96)
        }
    }
}

#if os(iOS) || os(macOS)
/// `ui_trimmed: true` 且本地没有完整 `Surface` 的降级 `show` 卡行：提供直接打开画板入口。
struct CCTrimmedStageButton: View {
    let slot: CCRoomSlot
    let lineID: String
    let surfaceID: String
    @Environment(\.self) private var environment

    var body: some View {
        Button {
            #if os(macOS)
            CCProjector.shared.openStage(slot: slot, lineID: lineID, surfaceID: surfaceID, environment: environment)
            #else
            CCPhoneProjector.openStage(slot: slot, surfaceID: surfaceID, lineID: lineID, environment: environment)
            #endif
        } label: {
            Label { Text(verbatim: "打开讲课画板") } icon: { Image(systemName: "play.rectangle") }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}
#endif
