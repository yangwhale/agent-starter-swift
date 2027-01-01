import SwiftUI

/// 画板正文视图：既用作无 `show` 卡段落的整屏「文字页」（含前言段），也用作分屏布局的侧栏/底栏。
/// 按段落整段显示当前 `fid` 对应的回复正文，不做按句高亮；直播态 `dur == nil` 仅显示已到达正文。
struct CCStageTranscriptView: View {
    let fid: String
    let text: String
    let isFullPage: Bool
    let isPreamble: Bool
    let totalCount: Int
    let isLive: Bool
    let isPlayingThisFid: Bool
    let topInset: CGFloat
    let bottomInset: CGFloat
    let onTap: () -> Void

    private static let panelBG = Color(red: 0x14 / 255.0, green: 0x15 / 255.0, blue: 0x17 / 255.0)
    private static let liveRed = Color(red: 0xEA / 255.0, green: 0x43 / 255.0, blue: 0x35 / 255.0)

    private var paragraphs: [CCStageTranscriptRules.Paragraph] {
        CCStageTranscriptRules.paragraphs(text)
    }

    var body: some View {
        ZStack {
            (isFullPage ? Color.black : Self.panelBG)
            if paragraphs.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: isFullPage ? 18 : 14) {
                            headerBadge
                            ForEach(paragraphs) { para in
                                paragraphRow(para.text)
                                    .id(para.id)
                            }
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: isFullPage ? 680 : .infinity, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, isFullPage ? 28 : 18)
                        .padding(.top, topInset)
                        .padding(.bottom, bottomInset)
                    }
                    #if os(iOS)
                    .scrollEdgeEffectHidden(true, for: .all)
                    #endif
                    .onChange(of: fid) { _, _ in
                        proxy.scrollTo(0, anchor: .top)
                    }
                    .onChange(of: paragraphs.count) { _, count in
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
            if isFullPage && isPlayingThisFid { return "正在讲解" }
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

    private func paragraphRow(_ s: String) -> some View {
        let fontSize: CGFloat = {
            #if os(macOS)
            return isFullPage ? 22 : 16
            #else
            return isFullPage ? 19 : 15
            #endif
        }()
        return renderedText(s)
            .font(.system(size: fontSize, weight: .regular))
            .lineSpacing(isFullPage ? 10 : 7)
            .foregroundStyle(Color.white.opacity(0.94))
            .frame(maxWidth: .infinity, alignment: .leading)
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
                .font(.system(size: isFullPage ? 34 : 24, weight: .light))
                .foregroundStyle(.white.opacity(0.65))
            Text(verbatim: emptyTitle)
                .font(.system(size: isFullPage ? 18 : 14, weight: .semibold))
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
