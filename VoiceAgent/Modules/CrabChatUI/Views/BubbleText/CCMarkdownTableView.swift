import SwiftUI

/// 气泡里的 Markdown 表格：表头浅底加粗、行间细分隔线、单元格内自动折行并保留行内格式；
/// 窄表贴合内容宽度，列多或超宽时整块横向滚动不截断。
struct CCMarkdownTableView: View {
    let table: CCMarkdownBlocks.Table
    let style: CCBubbleTextStyle

    static let headerFill = Color.ccAdaptive(light: Color.black.opacity(0.055), dark: Color.white.opacity(0.09))
    static let stripeFill = Color.ccAdaptive(light: Color.black.opacity(0.022), dark: Color.white.opacity(0.03))
    static let inlineCodeFill = Color.ccAdaptive(light: Color.black.opacity(0.06), dark: Color.white.opacity(0.11))
    static let colStroke = Color.ccAdaptive(light: Color.black.opacity(0.06), dark: Color.white.opacity(0.08))
    static let corner: CGFloat = CCCodeBlockView.corner
    static let dividerWidth: CGFloat = 0.5
    static let padH: CGFloat = 10
    static let padV: CGFloat = 7

    #if os(macOS)
        static let maxColumnWidth: CGFloat = 240
    #else
        static let maxColumnWidth: CGFloat = 190
    #endif
    static let minColumnWidth: CGFloat = 52

    private var fontSize: CGFloat { max(12, (style.size * 0.9).rounded()) }
    private var lineSpacing: CGFloat { max(2, (fontSize * 0.25).rounded()) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        ViewThatFits(in: .horizontal) {
            tableGrid
            scrollContainer
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(CCCodeBlockView.stroke, lineWidth: Self.dividerWidth))
    }

    @ViewBuilder
    private var scrollContainer: some View {
        let sv = ScrollView(.horizontal, showsIndicators: true) {
            tableGrid
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .fixedSize(horizontal: false, vertical: true)
        #if os(iOS)
            sv.scrollEdgeEffectHidden(true, for: .all)
        #else
            sv
        #endif
    }

    private var tableGrid: some View {
        let cols = table.headers.count
        let totalRows = 1 + table.rows.count
        return CCTableGridLayout(
            columns: cols,
            minColumnWidth: Self.minColumnWidth,
            maxColumnWidth: Self.maxColumnWidth,
            spacing: 0
        ) {
            ForEach(0 ..< cols, id: \.self) { c in
                cellView(
                    table.headers[c],
                    alignment: alignment(at: c),
                    isHeader: true,
                    background: Self.headerFill,
                    showTopDivider: false,
                    showLeadingDivider: c > 0
                )
            }
            ForEach(0 ..< table.rows.count, id: \.self) { rIdx in
                let row = table.rows[rIdx]
                let bg = rIdx % 2 == 1 ? Self.stripeFill : Color.clear
                ForEach(0 ..< cols, id: \.self) { c in
                    let value = c < row.count ? row[c] : ""
                    cellView(
                        value,
                        alignment: alignment(at: c),
                        isHeader: false,
                        background: bg,
                        showTopDivider: true,
                        showLeadingDivider: c > 0
                    )
                }
            }
        }
        #if os(macOS)
        .textSelection(.enabled)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "表格，\(totalRows) 行 \(cols) 列"))
    }

    private func cellView(
        _ raw: String,
        alignment: CCMarkdownBlocks.Alignment,
        isHeader: Bool,
        background: Color,
        showTopDivider: Bool,
        showLeadingDivider: Bool
    ) -> some View {
        Text(Self.attributedCell(raw, size: fontSize, isHeader: isHeader))
            .foregroundStyle(style.color)
            .lineSpacing(lineSpacing)
            .multilineTextAlignment(textAlignment(for: alignment))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Self.padH)
            .padding(.vertical, Self.padV)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment(for: alignment))
            .background(background)
            .overlay(alignment: .top) {
                if showTopDivider {
                    Rectangle().fill(CCCodeBlockView.stroke).frame(height: Self.dividerWidth)
                }
            }
            .overlay(alignment: .leading) {
                if showLeadingDivider {
                    Rectangle().fill(Self.colStroke).frame(width: Self.dividerWidth)
                }
            }
    }

    private func alignment(at index: Int) -> CCMarkdownBlocks.Alignment {
        index < table.alignments.count ? table.alignments[index] : .leading
    }

    private func frameAlignment(for a: CCMarkdownBlocks.Alignment) -> Alignment {
        switch a {
        case .leading: .topLeading
        case .center: .top
        case .trailing: .topTrailing
        }
    }

    private func textAlignment(for a: CCMarkdownBlocks.Alignment) -> TextAlignment {
        switch a {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private static func attributedCell(_ raw: String, size: CGFloat, isHeader: Bool) -> AttributedString {
        guard !raw.isEmpty else { return AttributedString(" ") }
        var a = CCChatType.markdownParsed(raw)
        let runs = Array(a.runs)
        let codeSize = max(11, (size * 0.92).rounded())
        for run in runs {
            let intent = run.inlinePresentationIntent ?? []
            let strong = isHeader || intent.contains(.stronglyEmphasized)
            let weight: Font.Weight = isHeader ? .semibold : (strong ? CCChatType.boldWeight : .regular)
            var f: Font = intent.contains(.code)
                ? .system(size: codeSize, weight: weight, design: .monospaced)
                : .system(size: size, weight: weight)
            if intent.contains(.emphasized) { f = f.italic() }
            a[run.range].inlinePresentationIntent = nil
            a[run.range].font = f
            if intent.contains(.code) { a[run.range].backgroundColor = inlineCodeFill }
            if intent.contains(.strikethrough) { a[run.range].strikethroughStyle = .single }
        }
        return a
    }
}

/// 等宽列、等高行的表格布局。每列在 `[minColumnWidth, maxColumnWidth]` 内按内容自然取宽并折行，
/// 摆放时向每个单元格传入整格精确宽高，避免 `GridRow.background` 只盖住文字矩形的留白。
private struct CCTableGridLayout: Layout {
    let columns: Int
    let minColumnWidth: CGFloat
    let maxColumnWidth: CGFloat
    let spacing: CGFloat

    struct Metrics {
        var colWidths: [CGFloat] = []
        var rowHeights: [CGFloat] = []
        var totalSize: CGSize = .zero
    }

    func makeCache(subviews _: Subviews) -> Metrics { Metrics() }

    func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache: inout Metrics) -> CGSize {
        guard columns > 0, !subviews.isEmpty else {
            cache = Metrics()
            return .zero
        }
        let rows = (subviews.count + columns - 1) / columns
        var colW = Array(repeating: minColumnWidth, count: columns)
        var rowH = Array(repeating: CGFloat(0), count: rows)
        for (idx, sub) in subviews.enumerated() {
            let c = idx % columns
            let ideal = sub.sizeThatFits(.unspecified)
            colW[c] = max(colW[c], min(ceil(ideal.width), maxColumnWidth))
        }
        for (idx, sub) in subviews.enumerated() {
            let r = idx / columns
            let c = idx % columns
            let measured = sub.sizeThatFits(ProposedViewSize(width: colW[c], height: nil))
            rowH[r] = max(rowH[r], ceil(measured.height))
        }
        let totalW = colW.reduce(0, +) + spacing * CGFloat(max(0, columns - 1))
        let totalH = rowH.reduce(0, +) + spacing * CGFloat(max(0, rows - 1))
        cache = Metrics(colWidths: colW, rowHeights: rowH, totalSize: CGSize(width: totalW, height: totalH))
        return cache.totalSize
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Metrics) {
        if cache.colWidths.count != columns {
            _ = sizeThatFits(proposal: .unspecified, subviews: subviews, cache: &cache)
        }
        guard columns > 0, !cache.colWidths.isEmpty else { return }
        var xs = Array(repeating: bounds.minX, count: columns)
        for c in 1 ..< columns {
            xs[c] = xs[c - 1] + cache.colWidths[c - 1] + spacing
        }
        var ys = Array(repeating: bounds.minY, count: cache.rowHeights.count)
        for r in 1 ..< cache.rowHeights.count {
            ys[r] = ys[r - 1] + cache.rowHeights[r - 1] + spacing
        }
        for (idx, sub) in subviews.enumerated() {
            let r = idx / columns
            let c = idx % columns
            guard r < ys.count else { break }
            sub.place(
                at: CGPoint(x: xs[c], y: ys[r]),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: cache.colWidths[c], height: cache.rowHeights[r])
            )
        }
    }
}
