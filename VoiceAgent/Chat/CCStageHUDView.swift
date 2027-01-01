import SwiftUI

/// 动态讲课画板全屏 HUD：高对比度纯色深底（#202124，不用 iOS 26 易糊的半透明模糊），
/// 支持横屏紧凑胶囊、直播态 `dur == nil` 无分母条、以及 `Browsing` 态常驻「回到当前」胶囊。
struct CCStageHUDView: View {
    let model: CCLectureStageModel
    let visible: Bool
    let isCompactLandscape: Bool
    var compactTitle: Bool = false
    var isSideBySide: Bool = true
    let safeInsets: EdgeInsets
    @Binding var isScrubbing: Bool
    var zoom: CCImageZoom?
    var showsZoom: Bool
    let onInteract: () -> Void
    let onClose: () -> Void

    @State private var captionExpanded = false
    @State private var scrubValue: Double = 0

    private static let barFill = Color(red: 0x20 / 255.0, green: 0x21 / 255.0, blue: 0x24 / 255.0)
    private static let accent = Color(red: 0x4C / 255.0, green: 0x8B / 255.0, blue: 0xF5 / 255.0)
    private static let liveRed = Color(red: 0xEA / 255.0, green: 0x43 / 255.0, blue: 0x35 / 255.0)

    private var titleText: String {
        if model.isTextPage {
            return model.isPreamble ? "本轮导语" : (model.deckActive ? "文字讲解" : "文字讲稿")
        }
        if model.visibleSlide?.kind == "text" {
            return model.deckActive ? "文字讲解" : "文字讲稿"
        }
        let t = model.visibleSlide?.title ?? ""
        return t.isEmpty ? "放大看" : t
    }

    private var captionText: String? {
        guard !model.isTextPage else { return nil }
        let c = model.visibleSlide?.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return c.isEmpty ? nil : c
    }

    private var statusBadge: (text: String, dot: Color) {
        switch model.mode {
        case .following: ("跟播中", Color(red: 0x34 / 255.0, green: 0xA8 / 255.0, blue: 0x53 / 255.0))
        case .browsing: ("自由浏览", Color.orange)
        case .historyIdle: ("历史回看", Color.gray)
        }
    }

    private var returnLabel: String {
        let total = max(1, model.totalCount)
        if let k = model.playingIndex, model.slides.indices.contains(k) {
            return "回到当前 · \(model.slides[k].idx)/\(total)"
        }
        return "回到当前"
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
                Spacer(minLength: 0)
                if model.mode == .browsing && model.roomActive {
                    browsingBar
                        .padding(.bottom, visible ? 10 : 12)
                }
                if visible {
                    bottomBar
                        .transition(.opacity)
                }
            }
            .padding(safeInsets)
            .animation(.easeOut(duration: CCLectureStageRules.hudFadeDuration), value: visible)
        }
        .foregroundStyle(.white)
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Self.barFill))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "关闭"))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verbatim: titleText)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    if model.totalCount > 1, let s = model.visibleSlide {
                        Text(verbatim: "\(s.idx)/\(model.totalCount)")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    HStack(spacing: 5) {
                        Circle().fill(statusBadge.dot).frame(width: 6, height: 6)
                        Text(verbatim: statusBadge.text).font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                if let cap = captionText, !isCompactLandscape {
                    Text(verbatim: cap)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(captionExpanded ? 8 : 2)
                        .onTapGesture {
                            onInteract()
                            captionExpanded.toggle()
                        }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.barFill))

            Spacer(minLength: 8)

            layoutButton

            #if os(macOS)
            if showsZoom, let zoom {
                macZoomBar(zoom)
            }
            #endif
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    private var layoutButton: some View {
        let isSplit = model.layout == .split
        let splitIcon = isSideBySide ? "rectangle.split.2x1" : "rectangle.split.1x2"
        let symbol = isSplit ? "\(splitIcon).fill" : splitIcon
        return Button {
            onInteract()
            model.toggleLayout()
        } label: {
            Group {
                if compactTitle {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(isSplit ? Self.accent : Self.barFill))
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .semibold))
                        Text(verbatim: isSplit ? "布局：分屏" : "布局：仅图")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 36)
                    .background(Capsule().fill(isSplit ? Self.accent : Self.barFill))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help(Text(verbatim: isSplit ? "切换布局：仅图（T）" : "切换布局：分屏（T）"))
        #endif
        .accessibilityLabel(Text(verbatim: isSplit ? "布局：分屏，切换为仅图" : "布局：仅图，切换为分屏"))
    }

    #if os(macOS)
    private func macZoomBar(_ zoom: CCImageZoom) -> some View {
        HStack(spacing: 6) {
            Button { onInteract(); zoom.step(1 / 1.25) } label: { Image(systemName: "minus.magnifyingglass").frame(width: 26, height: 26) }
                .buttonStyle(.plain).help(Text(verbatim: "缩小（⌘−）"))
            Text(verbatim: "\(zoom.percent)%")
                .font(.system(size: 12).monospacedDigit())
                .frame(width: 42)
            Button { onInteract(); zoom.step(1.25) } label: { Image(systemName: "plus.magnifyingglass").frame(width: 26, height: 26) }
                .buttonStyle(.plain).help(Text(verbatim: "放大（⌘+）"))
            Button { onInteract(); zoom.fit() } label: { Text(verbatim: "适应窗口").font(.system(size: 12)) }
                .buttonStyle(.plain).padding(.horizontal, 6).help(Text(verbatim: "⌘0"))
            Button { onInteract(); zoom.actual() } label: { Text(verbatim: "1:1").font(.system(size: 12)) }
                .buttonStyle(.plain).padding(.horizontal, 6)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Self.barFill))
    }
    #endif

    private var browsingBar: some View {
        HStack(spacing: 10) {
            Button {
                onInteract()
                model.backToCurrent()
            } label: {
                Label { Text(verbatim: returnLabel) } icon: { Image(systemName: "arrow.uturn.backward") }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Self.barFill))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
            }
            .buttonStyle(.plain)

            if visible, let s = model.visibleSlide, !s.fid.isEmpty {
                Button {
                    onInteract()
                    model.listenThisSection()
                } label: {
                    Label { Text(verbatim: "听这一节") } icon: { Image(systemName: "play.fill") }
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Self.accent))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
    }

    private var bottomBar: some View {
        VStack(spacing: isCompactLandscape ? 6 : 10) {
            if model.totalCount > 1 {
                dotMatrix
            }
            if model.hasAnyAudioBinding {
                progressRow
                transportRow
            }
        }
        .padding(.horizontal, isCompactLandscape ? 16 : 18)
        .padding(.vertical, isCompactLandscape ? 8 : 12)
        .frame(maxWidth: isCompactLandscape ? 520 : 680)
        .background(RoundedRectangle(cornerRadius: isCompactLandscape ? 20 : 16, style: .continuous).fill(Self.barFill))
        .padding(.horizontal, 12)
        .padding(.bottom, isCompactLandscape ? 8 : 14)
    }

    @ViewBuilder
    private var dotMatrix: some View {
        let total = max(1, model.totalCount)
        let visibleIdx = model.visibleSlide?.idx ?? 1
        if total <= 12 {
            let arrivedByIdx = Set(model.slides.map(\.idx))
            let playingIdx = model.playingIndex.flatMap { model.slides.indices.contains($0) ? model.slides[$0].idx : nil }
            HStack(spacing: 6) {
                ForEach(1 ... total, id: \.self) { n in
                    let isPlaying = (n == playingIdx)
                    let isVisible = (n == visibleIdx)
                    let arrived = arrivedByIdx.contains(n)
                    Circle()
                        .fill(isPlaying ? Self.accent : (isVisible ? Color.white : (arrived ? Color.white.opacity(0.48) : Color.clear)))
                        .overlay(Circle().strokeBorder(isPlaying ? Self.accent : Color.white.opacity(arrived ? 0.8 : 0.35), lineWidth: 1))
                        .frame(width: isVisible || isPlaying ? 8 : 6, height: isVisible || isPlaying ? 8 : 6)
                }
            }
        } else {
            Text(verbatim: "第 \(visibleIdx) / \(total) 页")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
        }
    }

    private var progressRow: some View {
        let shownPos = isScrubbing ? scrubValue : model.playPos
        let info = CCStageHUDRules.timeLabel(pos: shownPos, dur: model.deckActive ? model.playDur : nil)
        return HStack(spacing: 10) {
            if info.isLive && model.deckActive {
                HStack(spacing: 5) {
                    Circle().fill(Self.liveRed).frame(width: 6, height: 6)
                    Text(verbatim: info.text).font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(.white.opacity(0.92))
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Self.accent.opacity(0.85)).frame(width: 72, height: 4)
                    }
                    .clipped()
            } else if model.deckActive, let dur = model.playDur, dur > 0 {
                Slider(
                    value: Binding(
                        get: { isScrubbing ? scrubValue : min(max(0, model.playPos), dur) },
                        set: { scrubValue = $0 }
                    ),
                    in: 0 ... dur,
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing {
                            model.seek(to: scrubValue)
                            onInteract()
                        }
                    }
                )
                .tint(Self.accent)
                .controlSize(.small)
                Text(verbatim: info.text)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(minWidth: 74, alignment: .trailing)
            } else {
                Capsule().fill(Color.white.opacity(0.18)).frame(height: 4)
                Text(verbatim: model.mode == .historyIdle ? "已结束" : "等待播放")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
    }

    private var transportRow: some View {
        let showSkip = model.totalCount > 1
        let canPrev = (model.visibleIndex ?? 0) > 0 && CCStageHUDRules.prevAction(visibleIndex: model.visibleIndex, slides: model.slides) != .none
        let canNext = CCStageHUDRules.nextAction(deckActive: model.deckActive, visibleIndex: model.visibleIndex, slides: model.slides, playingFid: model.playingFid) != .none
        let canSeek = model.deckActive && model.playStatus != .idle
        let canSeekForward = canSeek && model.playDur != nil
        let isPlayingNow = model.mode != .browsing && model.playStatus == .playing
        let primaryIcon = model.mode == .browsing ? "play.fill" : (isPlayingNow ? "pause.fill" : "play.fill")
        let primaryLabel = model.mode == .browsing ? "听这一节" : (isPlayingNow ? "暂停" : "播放")

        return HStack(spacing: isCompactLandscape ? 16 : 22) {
            if showSkip {
                hudIcon("backward.end.fill", label: "上一节", disabled: !canPrev) { model.prev() }
            }
            hudIcon("gobackward.10", label: "后退 10 秒", disabled: !canSeek) { model.seek(delta: -10) }
            Button {
                onInteract()
                model.primaryPlayPause()
            } label: {
                Image(systemName: primaryIcon)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Color.black)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Color.white))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: primaryLabel))
            hudIcon("goforward.10", label: "前进 10 秒", disabled: !canSeekForward) { model.seek(delta: 10) }
            if showSkip {
                hudIcon("forward.end.fill", label: "下一节", disabled: !canNext) { model.next() }
            }
            // P1 按住说话按钮预留槽位（P0 不启用麦克风，仅占位保持布局对齐）
            if !isCompactLandscape {
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
    }

    private func hudIcon(_ systemName: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            onInteract()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(Text(verbatim: label))
    }
}

/// 分屏布局下遇到无 `show` 卡的段落时：不重复画文字页、不留空图区，由聊天控件占满整窗，顶部仅留这条精简栏。
struct CCStageSplitTextBar: View {
    let model: CCLectureStageModel
    let isSideBySide: Bool
    let safeInsets: EdgeInsets
    let onClose: () -> Void

    private static let barBG = Color(red: 0x20 / 255.0, green: 0x21 / 255.0, blue: 0x24 / 255.0)
    private static let accent = Color(red: 0x4C / 255.0, green: 0x8B / 255.0, blue: 0xF5 / 255.0)

    var body: some View {
        let isPlaying = model.playStatus == .playing && model.deckActive
        let title = model.isPreamble ? "本轮导语" : (model.deckActive ? "文字讲解 · 等待下一张图" : "文字讲稿")
        let splitIcon = isSideBySide ? "rectangle.split.2x1.fill" : "rectangle.split.1x2.fill"
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "关闭"))

            Text(verbatim: title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)

            Spacer(minLength: 8)

            if model.hasAnyAudioBinding {
                Button { model.primaryPlayPause() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: isPlaying ? "暂停" : "播放"))
            }

            Button { model.toggleLayout() } label: {
                HStack(spacing: 4) {
                    Image(systemName: splitIcon).font(.system(size: 12, weight: .semibold))
                    Text(verbatim: "布局：分屏").font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Capsule().fill(Self.accent))
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .help(Text(verbatim: "切换布局：仅图（T）"))
            #endif
            .accessibilityLabel(Text(verbatim: "布局：分屏，切换为仅图"))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .padding(.top, safeInsets.top)
        .padding(.leading, safeInsets.leading)
        .padding(.trailing, safeInsets.trailing)
        .background(Self.barBG)
    }
}
