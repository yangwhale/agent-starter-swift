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
        // 四个角是播放遥控（Chris 2026-12-08 14:32）：左上倒退、右上前进、左下暂停 / 继续、右下重播。
        // 用系统工具栏的四个角位：watchOS 自己会画成玻璃小圆钮、避开右上角的时间，不用手摆坐标。
        NavigationStack {
            talkButton
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        corner("gobackward.10", "倒退 10 秒", CCWatchProtocol.seekBack)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        corner("goforward.10", "前进 10 秒", CCWatchProtocol.seekFwd)
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        corner("playpause.fill", "暂停 / 继续", CCWatchProtocol.playToggle)
                        Spacer()
                        corner("arrow.counterclockwise", "重播", CCWatchProtocol.replay)
                    }
                }
        }
    }

    private func corner(_ symbol: String, _ label: String, _ kind: String) -> some View {
        Button {
            model.remote(kind)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
        }
        .accessibilityLabel(Text(verbatim: label))
    }

    /// 中间的大按钮。质感（Chris：「现在有点土」）：径向渐变打底（上亮下暗，像一颗凸起的按钮）、
    /// 顶上一圈细高光、外面一层同色光晕；按下时微缩、光晕收紧。
    private var talkButton: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(colors: [color.opacity(0.95), color.opacity(0.75), color.opacity(0.55)],
                                       center: UnitPoint(x: 0.5, y: 0.3), startRadius: 4, endRadius: 80)
                    )
                Circle()
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1.5
                    )
                VStack(spacing: 3) {
                    if spinning {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: look.icon)
                            .font(.system(size: 26, weight: .semibold))
                    }
                    Text(look.title)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                .padding(.horizontal, 6)
            }
            .shadow(color: color.opacity(model.pressing ? 0.35 : 0.6), radius: model.pressing ? 6 : 12)
            .scaleEffect(model.pressing ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: model.pressing)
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
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
    }
}
