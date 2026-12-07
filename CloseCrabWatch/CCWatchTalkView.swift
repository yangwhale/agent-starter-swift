import SwiftUI

/// 一颗大圆按钮。文案 / 图标 / 色调全走 `CCWatchProtocol.watchLook`（纯函数，有单测），
/// 跟手机说话条同一套阶段（`CCVoiceNotePhase`）：
///
/// - 不能用（手机没连上 / 没有房间）：暗灰 + 一句提示，按了不录
/// - 没按：蓝，「按住说话」
/// - 按下（手指一接触）就变绿「松开发送」并震一下，不等录音机起来（跟手机一致）
/// - 在录：绿，「松开发送」（变绿那一下手表会震）
/// - 发送中：蓝 + 转圈；发出去：绿「已发给 jarvis」；太短 / 失败：橙，下面一行写原因
struct CCWatchTalkView: View {
    let model: CCWatchModel

    private var look: (title: String, hint: String, icon: String, tone: CCVoiceNoteRules.Tone) {
        CCWatchProtocol.watchLook(reachable: model.reachable, phonePhase: model.phase,
                                  note: model.note, cancelArmed: model.cancelArmed,
                                  room: model.note == .sent ? model.sentRoom : model.room)
    }

    private var color: Color {
        switch look.tone {
        case .idle: model.canTalk ? .blue : .gray.opacity(0.35)
        case .warming: .gray
        case .live, .ok, .micOn: .green
        case .busy: .blue
        case .warn: .orange
        case .cancel: .red
        }
    }

    private var spinning: Bool { look.tone == .warming || look.tone == .busy }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(color)
                    .scaleEffect(model.pressing ? 0.94 : 1)
                    .animation(.easeOut(duration: 0.12), value: model.pressing)
                VStack(spacing: 4) {
                    if spinning {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: look.icon)
                            .font(.system(size: 30, weight: .semibold))
                    }
                    Text(look.title)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
            }
            .aspectRatio(1, contentMode: .fit)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        model.press()
                        // 上滑取消：往上拖过 1/4 屏高变红「松开取消」，拖回来恢复。
                        model.drag(dy: Double(v.translation.height))
                    }
                    .onEnded { _ in model.release() }
            )
            .sensoryFeedback(.impact, trigger: model.pressing) { _, now in !now }

            Text(look.hint)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
    }
}
