import A2UICore
import A2UISwiftUI
import SwiftUI

/// Renders a contiguous run of uniform Basic Catalog `Row` nodes (with optional `Divider`s)
/// as a column-aligned table that adapts to container width and scrolls horizontally when narrow.
struct A2UITableGrid: View {
  struct TableRow: Identifiable {
    let id: String
    let cells: [Node]
  }

  let rows: [TableRow]
  let columnCount: Int

  private var headerWeights: [Double?] {
    guard let first = rows.first else { return Array(repeating: nil, count: columnCount) }
    let firstWeights = first.cells.map { Self.weight(for: $0) }
    if firstWeights.contains(where: { $0 != nil }) {
      return firstWeights
    }
    for row in rows.dropFirst() {
      let ws = row.cells.map { Self.weight(for: $0) }
      if ws.contains(where: { $0 != nil }) {
        return ws
      }
    }
    return Array(repeating: nil, count: columnCount)
  }

  private static func weight(for node: Node) -> Double? {
    let value = node.double(for: "weight") ?? node.int(for: "weight").map(Double.init)
    guard let value, value.isFinite, value > 0 else { return nil }
    return value
  }

  var body: some View {
    let weights = headerWeights
    ViewThatFits(in: .horizontal) {
      gridCard(weights: weights)
      ScrollView(.horizontal) {
        gridCard(weights: weights)
      }
      .scrollIndicators(.visible, axes: .horizontal)
    }
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .stroke(Color.primary.opacity(0.09), lineWidth: 1)
    )
  }

  private func gridCard(weights: [Double?]) -> some View {
    A2UITableGridLayout(rowCount: rows.count, colCount: columnCount, weights: weights) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { rowIndex, row in
        let isHeader = rowIndex == 0
        // Background bar for header / subtle row separator placed as full-width layer
        Rectangle()
          .fill(isHeader ? Color.primary.opacity(0.045) : Color.clear)
          .overlay(alignment: .bottom) {
            if rowIndex < rows.count - 1 {
              Rectangle()
                .fill(Color.primary.opacity(isHeader ? 0.12 : 0.06))
                .frame(height: 1)
            }
          }
          .layoutValue(key: A2UITableGridLayout.RowBackgroundKey.self, value: rowIndex)

        ForEach(Array(row.cells.enumerated()), id: \.element.id) { colIndex, cellNode in
          ComponentNodeView(node: cellNode)
            .fontWeight(isHeader ? .semibold : nil)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, isHeader ? 8 : 7)
            .layoutValue(
              key: A2UITableGridLayout.CellCoordKey.self,
              value: A2UITableGridLayout.CellCoord(row: rowIndex, col: colIndex)
            )
        }
      }
    }
  }
}

private struct A2UITableGridLayout: Layout {
  struct CellCoord: Equatable {
    let row: Int
    let col: Int
  }

  enum CellCoordKey: LayoutValueKey {
    static let defaultValue: CellCoord? = nil
  }

  enum RowBackgroundKey: LayoutValueKey {
    static let defaultValue: Int? = nil
  }

  let rowCount: Int
  let colCount: Int
  let weights: [Double?]

  private struct ComputedMetrics {
    let colWidths: [CGFloat]
    let rowHeights: [CGFloat]
    let totalWidth: CGFloat
    let totalHeight: CGFloat
  }

  private func compute(proposalWidth: CGFloat?, subviews: Subviews) -> ComputedMetrics {
    guard rowCount > 0, colCount > 0 else {
      return ComputedMetrics(colWidths: [], rowHeights: [], totalWidth: 0, totalHeight: 0)
    }

    // 1. Measure natural single-line width for each column across all rows.
    var natural = Array(repeating: CGFloat(0), count: colCount)
    for subview in subviews {
      guard let coord = subview[CellCoordKey.self], coord.col < colCount else { continue }
      let w = subview.sizeThatFits(ProposedViewSize(width: nil, height: nil)).width
      if w.isFinite, w > natural[coord.col] {
        natural[coord.col] = w
      }
    }

    // Minimum readable column width prevents awkward 1-char vertical wrapping on narrow viewports.
    var minCol = Array(repeating: CGFloat(0), count: colCount)
    for c in 0..<colCount {
      let padded = natural[c].rounded(.up) + 2
      if c == 0 {
        minCol[c] = min(max(padded, 44), 184)
      } else {
        minCol[c] = min(max(padded, 44), 144)
      }
    }

    // Widest layout that fits wins: declared weights, then an adaptive first column with the rest
    // sharing by weight, then each column at its own content width. Only when even that is wider
    // than the proposal does the caller fall back to horizontal scrolling.
    let ws = (0..<colCount).map { i -> CGFloat in
      if i < weights.count, let w = weights[i], w > 0 { return CGFloat(w) }
      return 1
    }
    func shared(_ range: Range<Int>, _ width: CGFloat) -> [CGFloat] {
      let sum = range.reduce(CGFloat(0)) { $0 + ws[$1] }
      return range.map { (width * ws[$0] / max(sum, 0.0001)).rounded(.down) }
    }
    func fits(_ widths: [CGFloat]) -> Bool { zip(widths, minCol).allSatisfy { $0 >= $1 } }

    let contentTotal = minCol.reduce(0, +)
    let allWeighted = weights.count == colCount && weights.allSatisfy { ($0 ?? 0) > 0 }
    var colWidths = minCol
    if let target = proposalWidth, target.isFinite, target >= contentTotal {
      let equal = shared(0..<colCount, target)
      let adaptive = [minCol[0]] + shared(1..<colCount, target - minCol[0])
      if allWeighted, fits(equal) {
        colWidths = equal
      } else if fits(adaptive) {
        colWidths = adaptive
      } else {
        let extra = ((target - contentTotal) / CGFloat(colCount)).rounded(.down)
        colWidths = minCol.map { $0 + extra }
      }
    }

    let totalWidth = colWidths.reduce(0, +)

    // 2. Measure row heights at resolved column widths so wrapping cells never clip.
    var rowHeights = Array(repeating: CGFloat(0), count: rowCount)
    for subview in subviews {
      guard let coord = subview[CellCoordKey.self], coord.row < rowCount, coord.col < colCount else {
        continue
      }
      let h = subview.sizeThatFits(ProposedViewSize(width: colWidths[coord.col], height: nil)).height
      if h.isFinite, h > rowHeights[coord.row] {
        rowHeights[coord.row] = h
      }
    }

    let totalHeight = rowHeights.reduce(0, +)
    return ComputedMetrics(
      colWidths: colWidths,
      rowHeights: rowHeights,
      totalWidth: totalWidth,
      totalHeight: totalHeight
    )
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let m = compute(proposalWidth: proposal.width, subviews: subviews)
    return CGSize(width: m.totalWidth, height: m.totalHeight)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    let proposedW: CGFloat? = proposal.width.flatMap { $0.isFinite ? bounds.width : nil }
    let m = compute(proposalWidth: proposedW, subviews: subviews)
    guard !m.colWidths.isEmpty, !m.rowHeights.isEmpty else { return }

    var colOffsets = Array(repeating: CGFloat(0), count: colCount)
    var x: CGFloat = bounds.minX
    for c in 0..<colCount {
      colOffsets[c] = x
      x += m.colWidths[c]
    }

    var rowOffsets = Array(repeating: CGFloat(0), count: rowCount)
    var y: CGFloat = bounds.minY
    for r in 0..<rowCount {
      rowOffsets[r] = y
      y += m.rowHeights[r]
    }

    for subview in subviews {
      if let bgRow = subview[RowBackgroundKey.self], bgRow < rowCount {
        subview.place(
          at: CGPoint(x: bounds.minX, y: rowOffsets[bgRow]),
          anchor: .topLeading,
          proposal: ProposedViewSize(width: m.totalWidth, height: m.rowHeights[bgRow])
        )
      } else if let coord = subview[CellCoordKey.self],
        coord.row < rowCount, coord.col < colCount
      {
        subview.place(
          at: CGPoint(x: colOffsets[coord.col], y: rowOffsets[coord.row]),
          anchor: .topLeading,
          proposal: ProposedViewSize(
            width: m.colWidths[coord.col],
            height: m.rowHeights[coord.row]
          )
        )
      }
    }
  }
}
