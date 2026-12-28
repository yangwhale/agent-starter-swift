import LiveKit
import SwiftUI

/// 「按住说话」长条 —— 控制栏正上方那一条。
///
/// ## 2026-12-07 起它是对讲机了
///
/// 原来这是**直播房间**的开麦键：按下去开麦、声音实时流给语音助手（Gemini Live），
/// 松手闭麦，所以那时界面上不许出现「发送」字样。
///
/// Chris 12-07 改了：「按住就录音，松手就发送，直接发给 bot。跟飞书直接推语音走同一条路。」
/// 现在按住＝本地录一段，松手＝把这段发给当前房间的 bot（`CCVoiceNote`，规则在
/// `CCVoiceNoteRules`）。**所以现在「松开发送」才是对的文案** —— 松手之前 bot 确实听不见。
///
/// Apple Watch 大按钮同样改成录一段发 bot（见 `CCWatchLink`）。⚠️ 只有 Mac 全局热键没改，
/// 仍走 `CCMicPolicy` 开 / 闭麦。
/// 它们按着的时候这条显示「松开结束」（`micHeld`）。
///
/// ## 为什么从「中间一大片」改成「底部一条」
///
/// 原来整个中间区域都是按住区，占了半个屏幕。问题是它用
/// `DragGesture(minimumDistance: 0)`，手指一落下就把手势吃掉了 ——
/// 而中间那片现在要用来左右滑动切 bot，两者在同一块区域上是互斥的。
///
/// 收成一条还有个附带好处：拇指够得着。半屏热区听着大方，实际按的时候
/// 手要往上抬，单手握持时很别扭。
///
/// ## 为什么用 DragGesture 而不是 onLongPressGesture
///
/// `onLongPressGesture` 的回调语义是「按够时长触发一次」+「按压状态变化」，
/// 想拿到干净的「按下→松开」两端其实很别扭，而且它自带一个最短时长，
/// 手快的时候会整个不触发 —— 表现是「我明明按了，怎么没反应」。
///
/// `DragGesture(minimumDistance: 0)` 的 `onChanged` 在手指落下那一刻就来，
/// `onEnded` 在抬起那一刻来，正好是我们要的两端，而且**零延迟**。
/// 手指按住后小幅滑动也不会中断。`onChanged` 会连着来很多次，
/// `CCVoiceNote.press` 只认第一次。
struct CCTalkBar: View {
    @EnvironmentObject private var localMedia: LocalMedia
    @Environment(CCMicPolicy.self) private var mic
    @Environment(CCRoomSlot.self) private var slot
    /// 微信输入行那种扁平样式：40pt 高、6pt 圆角、实色底，不用玻璃（手机聊天页输入行里用）。
    /// Chris 2026-12-08 07:12：「下边这一块严格对标微信的格式、大小、比例」。
    var flat = false

    private var note: CCVoiceNote { slot.voiceNote }

    /// 麦克风手动常开（不是热键 / 手表按住开的）。这时这条不录 —— 声音本来就在
    /// 实时流给语音助手，再录一段发 bot 等于一句话两边各答一次。
    private var isAlwaysOn: Bool { localMedia.isMicrophoneEnabled && !mic.isHolding }

    private var look: CCVoiceNoteRules.Look {
        #if os(iOS)
            // 外接麦模式（CCExternalMic）：待机写「外接麦：开麦即说」，开麦触发的那段写「关麦发送」。
            let ext = CCExternalMic.shared
            return CCVoiceNoteRules.look(phase: note.phase, micAlwaysOn: isAlwaysOn,
                                         micHeld: mic.isHolding, cancelArmed: note.cancelArmed,
                                         botName: CCBotName.display(slot.name),
                                         externalIdle: ext.idleLabel ?? CCHeadsetMute.shared.idleLabel, externalHeld: ext.holds(note))
        #else
            return CCVoiceNoteRules.look(phase: note.phase, micAlwaysOn: isAlwaysOn,
                                         micHeld: mic.isHolding, cancelArmed: note.cancelArmed,
                                         botName: CCBotName.display(slot.name))
        #endif
    }

    private var isLiveRecording: Bool { look.tone == .live && note.phase.isHeld }
    private var showNoVoice: Bool { isLiveRecording && note.noVoiceHint }

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: CC.Space.snug) {
                Image(systemName: look.icon)
                    .font(.system(size: showNoVoice ? 14 : 17, weight: .semibold))
                Text(verbatim: look.label)
                    .font(flat ? .system(size: showNoVoice ? 13.5 : 16, weight: .semibold) : CC.Font.title)
                    .lineLimit(1)
            }
            if showNoVoice {
                Text(verbatim: "没听到声音")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.84))
                    .lineLimit(1)
            }
        }
        .shadow(color: isLiveRecording ? .black.opacity(0.18) : .clear, radius: 1, y: 0.5)
        .foregroundStyle(foreground)
        .frame(maxWidth: .infinity)
        .frame(height: flat ? 40 : CC.Size.bar)
        .background {
            if isLiveRecording {
                CCVoiceWaveBackdrop(levels: note.meterLevels)
                    .padding(.horizontal, 6)
            }
        }
        // Liquid Glass 本体。`.interactive()` 让它在手指按下时自己产生
        // 折射和高光的形变 —— 这是系统按钮的那套反馈，自己用 scaleEffect
        // 模仿永远差一口气。
        //
        // ⚠️ **Mac 上换成纯色 ＋ 细线**（见 CCMacFlat）。状态还是靠颜色表达，
        //    只是从「玻璃染色」变成「填充色」—— 淡一点，因为 Mac 上
        //    一整条饱和色块会比手机上显得重得多。
        #if os(macOS)
            .clipShape(RoundedRectangle(cornerRadius: CC.Radius.bar, style: .continuous))
            .ccFlatBar(radius: CC.Radius.bar, tint: macTint)
            .overlay(alignment: .leading) { holdingPulse }
            .contentShape(.cc(CC.Radius.bar))
        #else
            .clipShape(RoundedRectangle(cornerRadius: flat ? 6 : CC.Radius.bar, style: .continuous))
            .modifier(TalkSurface(flat: flat, glass: glass, fill: flatFill))
            .overlay(alignment: .leading) { holdingPulse }
        #endif
        // 变黄 / 变绿**不做渐变**：这是「可以开口了」的信号，0.18 s 的淡入就是 0.18 s 的迟疑。
        // 其余状态（发送中、已发、取消…）照旧淡入淡出。
        .ccAnimation(look.tone == .live || look.tone == .warming ? nil : CC.Motion.fade, value: look)
        #if os(iOS)
        // 手指一接触就开录（UIKit touchesBegan，不等 SwiftUI 手势识别，理由见 CCTouchPad）。
        // 「可以开口了」那一记震动在 `CCVoiceNote` 里：录音机真的起来了才震。
        .overlay {
            CCTouchPad(
                began: { lag in note.press(micAlwaysOn: localMedia.isMicrophoneEnabled, touchLagMs: lag, onScreen: true) },
                // 上滑取消（像微信 / 飞书）：往上拖过 60 pt 变红「松开取消」，拖回来恢复。
                moved: { dy in note.drag(dy: dy) },
                ended: { note.release() }
            )
        }
        #else
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    note.press(micAlwaysOn: localMedia.isMicrophoneEnabled, onScreen: true)
                    note.drag(dy: Double(v.translation.height))
                }
                .onEnded { _ in note.release() }
        )
        #endif
        .accessibilityLabel(Text(verbatim: look.label))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("cc.ptt")   // 界面回归按它找按住说话（UITests/）
        // 下一台录音机先建好，按下只剩 record()。会话常驻与否跟控制栏上的「耳机控制」开关绑定
        // （CCAudioSessionPolicy.setHeadsetControl），这里不管。
        .onAppear {
            // 挪到下一轮再做：建录音机要碰音频子系统，放在出现这一帧里会拖慢点进聊天页时
            // 输入行那一截的首帧（Chris 2026-12-08 13:50：底下那截比上面晚出来）。
            Task { @MainActor in
                note.prepareNext()
                CCHaptics.pttPrepare()      // 第一下按下的震动不迟半拍
            }
        }
    }

    // MARK: - 样式

    /// 三个状态用**染色**区分，不用描边。
    ///
    /// 之前这里是一圈虚线框。虚线在 iOS 上有固定语义 —— 空占位、拖放目标、
    /// 未完成 —— 唯独不表示「可以按」。一个最主要的操作长得像占位符，
    /// 是这版界面最刺眼的一处。
    /// 待机那一档用 `.clear`，两个「开着麦」的状态仍然用 `.regular`。
    ///
    /// `.clear` 几乎只剩折射和边缘高光，背后的图能透过来 —— 这是这一条
    /// 大部分时间的样子，也是 Chris 说「玻璃效果不明显」指的那块。
    /// 但染色必须有底：`.clear.tint(.green)` 在亮背景上会淡到看不出，
    /// 而「麦还开着」是个漏了会尴尬的状态，不能为了好看牺牲它。
    private var glass: Glass {
        switch look.tone {
        case .warming:
            // 按下了但还没开始录。**用黄色不用淡绿** —— 淡绿和满绿在余光里
            // 分不出来，而这两档的含义正好相反（先别说 / 可以说）。
            .regular.tint(.yellow).interactive()
        case .live, .micOn, .ok:
            // ⚠️ 「麦克风常开」原来是 `.green.opacity(0.5)`。**跟 Mac 那边同一个错** ——
            //    「已经开着」是个**已达成**的状态，不该画成半透明。淡色留给中间态（上面那档黄）。
            .regular.tint(.green).interactive()
        case .busy:
            .regular.tint(.blue).interactive()
        case .warn:
            .regular.tint(.orange).interactive()
        case .cancel:
            .regular.tint(.red).interactive()
        case .idle:
            .clear.interactive()
        }
    }

    #if os(macOS)
        /// Mac 上那条的填充色。
        ///
        /// ## ⛔ 上一版的饱和度是错的，而且错在**语义**上不是好看不好看
        ///
        /// 我按「实色填充要比玻璃染色淡」把三档全调淡了（0.35 / 0.30 / **0.15**）。
        /// Chris 2026-09-21 一眼看出问题：
        ///
        /// > 这种比较模糊的，是**中间状态**该有的，也就是在开麦的过程中。
        /// > 一旦打开了，就是**完全饱和的绿色**。
        ///
        /// 他说的是一条**通用的视觉语法**，不是这个 app 的偏好：
        /// **淡 ＝ 未完成 / 过渡；饱和 ＝ 已达成。**
        /// 我把「已经开着」画成了最淡的一档（0.15），
        /// 于是最确定的状态看起来最不确定 —— 正好反过来。
        ///
        /// ⚠️ 而且它还带了个可读性 bug：0.15 的绿上面压**白字**，
        /// 基本读不出来（截图里就是这样）。
        /// **降饱和这件事不能只看填充，要连着前景色一起算对比度。**
        ///
        /// 现在的映射：
        ///   接通中   → 黄，中等饱和（**这一档才该是"模糊"的**）＋ 黑字
        ///   按住说话 → 饱和绿 ＋ 白字
        ///   麦克风常开 → 饱和绿 ＋ 白字（**跟按住同档** —— 两者都是"麦开着"，
        ///                区别由文案说，不由颜色说）
        private var macTint: Color? {
            switch look.tone {
            case .warming: .yellow.opacity(0.55)
            case .live, .micOn, .ok: .ccSpeaking
            case .busy: .blue
            case .warn: .orange
            case .cancel: .red
            case .idle: nil          // 待机＝系统控件底色
            }
        }
    #endif

    #if !os(macOS)
        /// 扁平样式的底色：待机跟输入框同色，其余跟玻璃那套同一组颜色（黄＝先别说，绿＝在录）。
        private var flatFill: Color {
            switch look.tone {
            case .warming: .yellow.opacity(0.7)
            case .live, .micOn, .ok: .ccSpeaking
            case .busy: .blue
            case .warn: .orange
            case .cancel: .red
            case .idle: CCChatLook.field
            }
        }

        private struct TalkSurface: ViewModifier {
            let flat: Bool
            let glass: Glass
            let fill: Color
            func body(content: Content) -> some View {
                if flat {
                    content
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill))
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    content
                        .glassEffect(glass, in: .cc(CC.Radius.bar))
                        .contentShape(.cc(CC.Radius.bar))
                }
            }
        }
    #endif

    private var foreground: Color {
        // 黄底上用黑字。白字在黄色上读不清，而这一档要传达的恰恰是
        // 「**先别说**」—— 看不清就等于没说。
        switch look.tone {
        case .warming: .black
        case .idle: .primary
        default: .white
        }
    }

    /// 录音中左边那颗静止白点（Chris 2026-12-28 15:25：录音开始后去掉点上的 `.symbolEffect(.pulse)`
    /// 与缩放过渡动画，绝不在点周围产生类似倒计时的转圈效果，保持干净稳定的实心白点）。
    @ViewBuilder
    private var holdingPulse: some View {
        if look.tone == .live {
            Circle()
                .fill(.white)
                .frame(width: 8, height: 8)
                .padding(.leading, CC.Space.regular)
        }
    }
}

/// iOS 系统「语音备忘录」风格实时音量波形背景：
/// 竖线按实时音量定高矮、从右往左滚动，静音时退成一排半透明白点，铺在绿色说话条底层，不遮挡前景文字与图标。
struct CCVoiceWaveBackdrop: View {
    let levels: [Float]
    var barWidth: CGFloat = 2.0
    var spacing: CGFloat = 2.5
    var maxBarFraction: CGFloat = 0.72
    var barOpacity: Double = 0.28
    var dotOpacity: Double = 0.20

    var body: some View {
        // 先提取为纯值再进入 Canvas 闭包，避免 Swift 6 默认 MainActor 隔离捕获 self。
        let samples = levels
        let bw = barWidth
        let sp = spacing
        let maxFrac = maxBarFraction
        let bAlpha = barOpacity
        let dAlpha = dotOpacity
        Canvas { ctx, size in
            let step = bw + sp
            guard step > 0, size.width > 0, size.height > 0 else { return }
            let slots = max(1, Int((size.width / step).rounded(.down)))
            let midY = size.height / 2
            let maxH = max(bw, size.height * maxFrac)
            let spanW = CGFloat(slots) * step - sp
            let rightEdge = (size.width + spanW) / 2 - bw
            let count = samples.count
            for i in 0 ..< slots {
                // i = 0 贴最右侧（最新样本），i 增大往左回溯 → 从右往左滚动
                let idx = count - 1 - i
                let v: Float = idx >= 0 ? samples[idx] : 0
                let clamped = CGFloat(min(max(v, 0), 1))
                let h = bw + clamped * (maxH - bw)
                let x = rightEdge - CGFloat(i) * step
                let rect = CGRect(x: x, y: midY - h / 2, width: bw, height: h)
                let alpha = clamped > 0.02 ? (bAlpha + Double(clamped) * 0.14) : dAlpha
                ctx.fill(
                    Path(roundedRect: rect, cornerRadius: bw / 2),
                    with: .color(.white.opacity(alpha))
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
