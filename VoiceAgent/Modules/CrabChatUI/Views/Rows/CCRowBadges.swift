import SwiftUI

/// 播放 / 暂停那颗按钮外面「已缓存到本地」的圆角方框（Chris 2026-12-14 22:23），加读屏文字和 Mac 悬停提示。
///
/// 外观、文字、淡入时长全在 `CCReplyCacheRules`（离线可测），这里只画。
/// 方框是 overlay：**不参与布局**，有没有框这一行都不挪；也不接点击（`allowsHitTesting(false)`）。
struct CCCachedFrame: ViewModifier {
    let look: CCReplyCacheRules.Look
    let tint: Color
    let size: CGSize
    let radius: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(tint.opacity(CCReplyCacheRules.strokeOpacity), lineWidth: CCReplyCacheRules.strokeWidth)
                    .frame(width: size.width, height: size.height)
                    .opacity(look.framed ? 1 : 0)
                    .animation(CCReplyCacheRules.fade(reduceMotion: reduceMotion).map { Animation.easeOut(duration: $0) },
                               value: look.framed)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // 读屏：「播放，已缓存到本地」/「播放，在线」—— 名字来自按钮自己的 Label，这里补后半句。
            .accessibilityValue(Text(verbatim: look.accessibilityValue))
        #if os(macOS)
            // ⚠️ `.help` 同时会被当成读屏的提示（hint）念出来；只在 Mac 上加，手机 / iPad 不念两遍。
            .help(Text(verbatim: look.tooltip))
        #endif
    }
}

extension View {
    /// 圆角气泡底 ＋ 侧边小尖角。
    func ccBubble(_ color: Color, tailLeft: Bool) -> some View {
        background(RoundedRectangle(cornerRadius: 6).fill(color))
            .background(alignment: tailLeft ? .topLeading : .topTrailing) {
                CCBubbleTail(pointsLeft: tailLeft)
                    .fill(color)
                    .frame(width: 6, height: 11)
                    .offset(x: tailLeft ? -5 : 5, y: 12)
            }
    }
}


/// 给子视图的宽度提议封顶，但尺寸仍跟着子视图走（短消息不会被撑到最大宽度）。
/// `.frame(maxWidth:)` 做不到这一点：它会把框撑到 maxWidth。`max` 取 `.infinity` 时原样透传，iOS 行为不变。
struct CCMaxWidth: Layout {
    let max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let w = proposal.width.map { Swift.min($0, max) } ?? (max.isFinite ? max : nil)
        return child.sizeThatFits(ProposedViewSize(width: w, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: bounds.origin, anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// 表情胶囊（12-16 第二期照飞书 / 微信重画，§13.7）：浅灰底圆角胶囊，表情在胶囊里上下左右居中，有人数时右边写数字。
///
/// - `mine == true`：bot 回复底部、你自己点的 —— 浅灰底 ＋ 一圈淡强调色细描边（不再是实心蓝底），点一下撤回；
/// - `mine == false`：你的消息下面、bot 点的（`<react/>`）—— 浅灰底、无描边，只能看。
/// 表情放进 `pillEmojiBox` 见方的框里居中（`CCEmojiGlyph`），不靠字形自己的基线和左右留白。
struct CCReactionPills: View {
    let emojis: [String]
    var mine: Bool = true
    var botName: String = ""
    let tap: ((String) -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(emojis, id: \.self) { e in
                if let tap {
                    Button { tap(e) } label: { pill(e) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: CCReactionRules.accessibilityLabel(e)))
                } else {
                    pill(e)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: CCReactionRules.botAccessibilityLabel(e, botName: botName)))
                }
            }
        }
    }

    private func pill(_ e: String, count: Int = 1) -> some View {
        HStack(spacing: CGFloat(CCReactionRules.pillCountGap)) {
            CCEmojiGlyph(emoji: e, size: CCReactionRules.pillEmojiSize, box: CCReactionRules.pillEmojiBox)
            if let n = CCReactionRules.pillCount(count) {
                Text(verbatim: n)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, CGFloat(CCReactionRules.pillPadH))
        .frame(height: CGFloat(CCReactionRules.pillHeight))
        .background(Capsule().fill(Color.primary.opacity(mine ? 0.06 : 0.08)))
        .overlay {
            if mine { Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1) }
        }
        .contentShape(Capsule())
    }
}

/// 一个表情字形，放进 `box` 见方的框里上下左右居中。
///
/// 直接 `Text(e).padding()` 会偏：emoji 字形坐在基线上、行框下面还留着下行部的空，左右留白也不对称 ——
/// 第一期胶囊和浮条选中圈「表情不居中」就是这个。`fixedSize` 先让字形按自然大小排好，再放进定宽定高的框居中；
/// 剩下的竖直偏差用 `CCReactionRules.emojiNudgeY` 修（真机截图量出来的，见 §13.7）。
struct CCEmojiGlyph: View {
    let emoji: String
    let size: Double
    let box: Double

    var body: some View {
        Text(verbatim: emoji)
            .font(.system(size: CGFloat(size)))
            .lineLimit(1)
            .fixedSize()
            .offset(y: CGFloat(CCReactionRules.emojiNudgeY(size: size)))
            .frame(width: CGFloat(box), height: CGFloat(box))
    }
}

/// 自己那条还在 bot 那边排队（前面还有一轮在跑）：气泡左边一个小时钟。点一下 / 长按 ⇒ 「取消发送」（`cc.line.cancel`，按行 id）。
/// 取消成功气泡变灰、写「已取消」；已经在跑 ⇒ 提示去长按「处理中」卡片停；已经处理完 ⇒ 提示。
struct CCQueuedBadge: View {
    let slot: CCRoomSlot
    let id: String
    @State private var asking = false
    @State private var note: String?
    @State private var busy = false

    var body: some View {
        Button { asking = true } label: {
            VStack(spacing: 1) {
                Image(systemName: busy ? "hourglass" : "clock")
                    .font(.system(size: 16))
                Text(verbatim: "排队中").font(.system(size: 9))
            }
            .foregroundStyle(.secondary)
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!slot.feed.serverSupportsCancel || busy)
        .accessibilityIdentifier("cc.row.queued")
        .accessibilityLabel(Text(verbatim: "排队中，点一下可以取消发送"))
        .contextMenu {
            if slot.feed.serverSupportsCancel {
                Button(role: .destructive) { cancel() } label: { Label("取消发送", systemImage: "xmark.circle") }
            }
        }
        .confirmationDialog("这条还在排队，取消发送？", isPresented: $asking, titleVisibility: .visible) {
            Button("取消发送", role: .destructive) { cancel() }
            Button("不取消", role: .cancel) {}
        } message: {
            Text(verbatim: "取消后 bot 不会收到这条；正在跑的那一轮不受影响。")
        }
        .overlay(alignment: .top) {
            if let note {
                Text(verbatim: note)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .fixedSize()
                    .offset(y: -16)
            }
        }
    }

    private func cancel() {
        guard !busy else { return }
        busy = true
        let feed = slot.feed, id = id
        Task { @MainActor in
            let r = await feed.cancelLine(id)
            busy = false
            switch r {
            case .cancelled: break
            case .running: show("这条正在处理，长按「处理中」卡片可以停")
            case .done: show("这条已经处理完了")
            case .unknown: show("服务刚重启过，这条已经不在队列里")
            case let .failed(why): show("没取消成功：\(why)")
            }
        }
    }

    private func show(_ s: String) {
        note = s
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if note == s { note = nil }
        }
    }
}


/// 「没有送达 · 删除」：点一下弹确认，长按直接出菜单。只删本机这一行（`CCChatStore.removeLocal`），服务端不动。
struct CCLocalDeleteLink: View {
    let slot: CCRoomSlot
    let id: String
    var label = "没有送达 · 删除"
    var message = "这条没有送达服务端，只从这台设备上删掉，bot 那边不受影响。"
    @State private var asking = false

    var body: some View {
        Button { asking = true } label: {
            Text(verbatim: label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .underline()
                .ccLinkHitArea()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cc.row.localDelete")
        .contextMenu {
            Button(role: .destructive) { slot.feed.store.removeLocal(id) } label: {
                Label("删除（只删本机）", systemImage: "trash")
            }
        }
        .confirmationDialog("删除这一行？", isPresented: $asking, titleVisibility: .visible) {
            Button("删除（只删本机）", role: .destructive) { slot.feed.store.removeLocal(id) }
            Button("不删", role: .cancel) {}
        } message: {
            Text(verbatim: message)
        }
    }
}


/// 取消了的那条下面一行：「已取消 · 重发 · 删除」（Chris 12-17 14:55）。
/// 重发 ＝ `cc.line.resubmit`，同一个编号重新交给 bot（位置不变）；服务端不支持就不出。删除只删本机。
struct CCCancelledLine: View {
    let slot: CCRoomSlot
    let id: String
    @State private var busy = false
    @State private var note: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: "已取消").foregroundStyle(.secondary)
                .accessibilityIdentifier("cc.row.cancelled")
            if slot.feed.serverSupportsResubmit {
                Text(verbatim: "·").foregroundStyle(.secondary)
                Button {
                    busy = true
                    Task { @MainActor in
                        let r = await slot.feed.resubmitLine(id)
                        busy = false
                        note = r
                    }
                } label: {
                    Text(verbatim: busy ? "重发中…" : "重发").underline()
                        .ccLinkHitArea()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(busy)
                .accessibilityIdentifier("cc.row.resubmit")
            }
            Text(verbatim: "·").foregroundStyle(.secondary)
            CCLocalDeleteLink(slot: slot, id: id, label: "删除",
                              message: "这条已取消、没有交给 bot，只从这台设备上删掉。")
        }
        .font(.system(size: 12))
        .alert(Text(verbatim: note ?? ""), isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
            Button("好", role: .cancel) {}
        }
    }
}
