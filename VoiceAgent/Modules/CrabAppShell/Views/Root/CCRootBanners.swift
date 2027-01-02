import SwiftUI

#if os(iOS)
/// 音频会话激活失败退避重试期间仍未恢复时，顶部的可见提示条（避免静默哑掉）。
struct CCAudioRecoveryBanner: View {
    let title: String
    let detail: String?
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.slash.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button("重试", action: onRetry)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(.white))
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.gradient)
    }
}

/// 只有无喇叭蓝牙麦（如大疆 DJI Mic Mini 2）且没有其他耳机时的顶部轻提示（同一次连接只弹一次，可手动关闭）。
struct CCMicOnlyNoticeBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.slash.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Text(verbatim: message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.92).gradient)
    }
}
#endif
