import SwiftUI

/// 按所属画板模型身份比较的切页动作，避免闭包环境值在每次父视图更新时触发全部聊天气泡重绘。
struct CCStageSlideSelector: Equatable {
    let owner: ObjectIdentifier
    let call: (String, String) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.owner == rhs.owner }
    func callAsFunction(_ lineID: String, _ surfaceID: String) { call(lineID, surfaceID) }
}

extension EnvironmentValues {
    /// 仅在讲课画板内嵌的聊天流中注入：驱动正在念的那条气泡按 `pos / dur` 估算高亮。
    @Entry var ccStageHighlight: CCStageHighlight? = nil
    /// 仅在讲课画板内嵌的聊天流中注入：将 `show` 卡收窄为紧凑标题/缩略图条，点击后在画板切到该页。
    @Entry var ccStageSelectSlide: CCStageSlideSelector? = nil
}

/// 聊天流里正在念的那条气泡正文：在 `dur` 已知时按字符权重 × `pos / dur` 高亮当前句，
/// 直播态 `dur == nil` 保持整段正常对比度，不编造高亮；保持与 `CCBubbleText` 一致的字号行距避免裁切。
struct CCStageHighlightedBubbleText: View {
    let highlight: CCStageHighlight
    let text: String
    let size: CGFloat
    let lineSpacing: CGFloat
    let color: Color

    var body: some View {
        let chunks = CCStageTranscriptRules.split(text)
        let activeIdx = CCStageTranscriptRules.estimatedIndex(chunks: chunks, pos: highlight.pos, dur: highlight.dur)
        Text(buildAttributed(chunks: chunks, activeIndex: activeIdx))
            .font(.system(size: size))
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func buildAttributed(chunks: [CCStageTranscriptRules.Chunk], activeIndex: Int?) -> AttributedString {
        guard !chunks.isEmpty else { return AttributedString(text) }
        var result = AttributedString()
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let highlightBG = Color.accentColor.opacity(0.22)
        for (i, chunk) in chunks.enumerated() {
            if i > 0 {
                if chunk.isParagraphBreak {
                    result.append(AttributedString("\n\n"))
                } else if let prevLast = chunks[i - 1].text.last, prevLast.isASCII,
                          let nextFirst = chunk.text.first, nextFirst.isASCII {
                    result.append(AttributedString(" "))
                }
            }
            var piece = (try? AttributedString(markdown: chunk.text, options: opts)) ?? AttributedString(chunk.text)
            if let activeIndex {
                if i == activeIndex {
                    piece.foregroundColor = color
                    piece.backgroundColor = highlightBG
                } else {
                    piece.foregroundColor = color.opacity(0.56)
                }
            } else {
                piece.foregroundColor = color
            }
            result.append(piece)
        }
        return result
    }
}

/// 默认仅图布局下，无 `show` 卡段落的整屏「文字页」（含前言段）。
/// `dur` 已知且正在播当前段时按字符权重 × `pos / dur` 做估算式温和高亮并自动滚动居中；
/// 直播态 `dur == nil` 原样显示已到达正文，不编造高亮。
struct CCStageTranscriptView: View {
    let fid: String
    let text: String
    let isPreamble: Bool
    let totalCount: Int
    let isLive: Bool
    let isPlayingThisFid: Bool
    let pos: Double
    let dur: Double?
    let topInset: CGFloat
    let bottomInset: CGFloat
    let onTap: () -> Void

    private static let accent = Color(red: 0x4C / 255.0, green: 0x8B / 255.0, blue: 0xF5 / 255.0)
    private static let liveRed = Color(red: 0xEA / 255.0, green: 0x43 / 255.0, blue: 0x35 / 255.0)

    private var chunks: [CCStageTranscriptRules.Chunk] {
        CCStageTranscriptRules.split(text)
    }

    private var activeIndex: Int? {
        guard isPlayingThisFid else { return nil }
        return CCStageTranscriptRules.estimatedIndex(chunks: chunks, pos: pos, dur: dur)
    }

    var body: some View {
        ZStack {
            Color.black
            if chunks.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 14) {
                            headerBadge
                            ForEach(chunks) { chunk in
                                chunkRow(chunk, highlighted: activeIndex == chunk.id, dimmed: activeIndex != nil && activeIndex != chunk.id)
                                    .id(chunk.id)
                                    .padding(.top, chunk.isParagraphBreak ? 12 : 0)
                            }
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: 680, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, 28)
                        .padding(.top, topInset)
                        .padding(.bottom, bottomInset)
                    }
                    #if os(iOS)
                    .scrollEdgeEffectHidden(true, for: .all)
                    #endif
                    .onChange(of: fid) { _, _ in
                        proxy.scrollTo(0, anchor: .top)
                    }
                    .onChange(of: activeIndex) { _, idx in
                        guard let idx else { return }
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(idx, anchor: .center)
                        }
                    }
                    .onChange(of: chunks.count) { _, count in
                        guard isLive && isPlayingThisFid && count > 0 else { return }
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo(count - 1, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
    }

    @ViewBuilder
    private var headerBadge: some View {
        let label: String? = {
            if isPreamble { return "本轮导语 · 即将进入第 1/\(max(1, totalCount)) 节" }
            if isLive { return "LIVE · 正在生成" }
            if isPlayingThisFid { return "正在讲解" }
            return nil
        }()
        if let label {
            HStack(spacing: 6) {
                if isLive {
                    Circle().fill(Self.liveRed).frame(width: 6, height: 6)
                }
                Text(verbatim: label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(.bottom, 4)
        }
    }

    private func chunkRow(_ chunk: CCStageTranscriptRules.Chunk, highlighted: Bool, dimmed: Bool) -> some View {
        let fontSize: CGFloat = {
            #if os(macOS)
            return 22
            #else
            return 19
            #endif
        }()
        return renderedText(chunk.text)
            .font(.system(size: fontSize, weight: highlighted ? .medium : .regular))
            .lineSpacing(9)
            .foregroundStyle(highlighted ? Color.white : (dimmed ? Color.white.opacity(0.58) : Color.white.opacity(0.92)))
            .padding(.leading, highlighted ? 10 : 0)
            .padding(.vertical, highlighted ? 4 : 0)
            .overlay(alignment: .leading) {
                if highlighted {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Self.accent)
                        .frame(width: 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeOut(duration: 0.2), value: highlighted)
    }

    private func renderedText(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attr = try? AttributedString(markdown: s, options: opts) {
            return Text(attr)
        }
        return Text(verbatim: s)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: isPreamble ? "waveform" : "text.alignleft")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.white.opacity(0.65))
            Text(verbatim: emptyTitle)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center)
            if isPreamble {
                Text(verbatim: "讲解进入第一节时将自动翻页")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.62))
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if isPreamble { return "本轮导语 · 即将进入第 1/\(max(1, totalCount)) 节" }
        if isLive && isPlayingThisFid { return "正在生成文字…" }
        if isPlayingThisFid { return "正在播放这一段…" }
        return "暂无这一段的文字内容"
    }
}
