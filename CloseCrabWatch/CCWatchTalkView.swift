import SwiftUI

/// 一颗大圆按钮。四种样子，全照手机回报的状态画：
///
/// - 不能用（手机没连上 / 没有房间）：暗灰 + 一句提示，按了不发
/// - 没按：蓝，「按住说话」
/// - 按着、还没通：灰 + 转圈，「连接中」—— **先别说话**
/// - 按着、通了：绿，「说吧」（变绿那一下手表会震）
struct CCWatchTalkView: View {
    let model: CCWatchModel

    private var isLive: Bool { model.pressing && model.phase == .live }
    private var isWarming: Bool { model.pressing && model.phase != .live }

    private var color: Color {
        if !model.canTalk { return .gray.opacity(0.35) }
        if isLive { return .green }
        if isWarming { return .gray }
        return .blue
    }

    private var title: String {
        if !model.reachable { return "手机没连上" }
        if model.phase == .noRoom { return "没有房间" }
        if isLive { return "说吧" }
        if isWarming { return "连接中" }
        return "按住说话"
    }

    private var hint: String {
        if !model.reachable { return "打开手机上的 CloseCrab" }
        if model.phase == .noRoom { return "先在手机上连一个房间" }
        return model.room
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(color)
                    .scaleEffect(model.pressing ? 0.94 : 1)
                    .animation(.easeOut(duration: 0.12), value: model.pressing)
                VStack(spacing: 4) {
                    if isWarming {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: isLive ? "waveform" : "mic.fill")
                            .font(.system(size: 30, weight: .semibold))
                    }
                    Text(title)
                        .font(.headline)
                }
                .foregroundStyle(.white)
            }
            .aspectRatio(1, contentMode: .fit)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in model.press() }
                    .onEnded { _ in model.release() }
            )
            .sensoryFeedback(.impact, trigger: model.pressing) { _, now in !now }

            Text(hint)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
    }
}
