// Copyright 2024 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import A2UICore
import A2UISwiftUI
import BasicCatalog
import OrderedJSON
import SwiftUI

// MARK: - Component Implementation

@MainActor
extension BasicCatalogImplementation {
  public static let column = ComponentImplementation(api: BasicCatalogComponents.column) { node in
    A2UIColumn(node: node)
  }
}

// MARK: - View

/// SwiftUI component view for the A2UI Basic Catalog `Column` layout component.
public struct A2UIColumn: View {
  public let node: Node

  @Environment(\.a2uiWeightedRowChildID) private var weightedRowChildID
  @Environment(\.a2uiCatalogs) private var catalogs
  @Environment(\.a2uiDefaultCatalogID) private var defaultCatalogID
  @Environment(\.a2uiAlignRowGrid) private var alignRowGrid

  public init(node: Node) {
    self.node = node
  }

  private var children: [Node] {
    node.renderedChildren(for: "children", in: catalogs, defaultCatalogID: defaultCatalogID)
  }

  private var align: String {
    node.string(for: "align") ?? "stretch"
  }

  private var justify: String {
    node.string(for: "justify") ?? "start"
  }

  private var isDistributed: Bool {
    justify == "spaceBetween" || justify == "spaceAround" || justify == "spaceEvenly"
  }

  private enum ColumnSegment: Identifiable {
    case node(Node)
    case table(id: String, rows: [A2UITableGrid.TableRow], columnCount: Int)

    var id: String {
      switch self {
      case .node(let n): n.id
      case .table(let id, _, _): id
      }
    }
  }

  private func segmentChildren(_ nodes: [Node]) -> [ColumnSegment] {
    guard alignRowGrid else { return nodes.map { .node($0) } }
    var segments: [ColumnSegment] = []
    var i = 0
    while i < nodes.count {
      guard nodes[i].type == "Row" else {
        segments.append(.node(nodes[i]))
        i += 1
        continue
      }
      let firstCells = nodes[i].renderedChildren(
        for: "children", in: catalogs, defaultCatalogID: defaultCatalogID)
      guard firstCells.count >= 2 else {
        segments.append(.node(nodes[i]))
        i += 1
        continue
      }
      let colCount = firstCells.count
      var tableRows: [A2UITableGrid.TableRow] = [
        A2UITableGrid.TableRow(id: nodes[i].id, cells: firstCells)
      ]
      var j = i + 1
      var lastRowIndex = i
      while j < nodes.count {
        let candidate = nodes[j]
        if candidate.type == "Divider" {
          j += 1
          continue
        }
        if candidate.type == "Row" {
          let cells = candidate.renderedChildren(
            for: "children", in: catalogs, defaultCatalogID: defaultCatalogID)
          if cells.count == colCount {
            tableRows.append(A2UITableGrid.TableRow(id: candidate.id, cells: cells))
            lastRowIndex = j
            j += 1
            continue
          }
        }
        break
      }
      if tableRows.count >= 2 {
        segments.append(
          .table(id: "table-\(nodes[i].id)", rows: tableRows, columnCount: colCount))
        i = lastRowIndex + 1
      } else {
        segments.append(.node(nodes[i]))
        i += 1
      }
    }
    return segments
  }

  public var body: some View {
    let renderedChildren = children
    let segments = segmentChildren(renderedChildren)
    VStack(alignment: horizontalAlignment, spacing: spacing) {
      if justify == "end" || justify == "center" || justify == "spaceAround"
        || justify == "spaceEvenly"
      {
        Spacer(minLength: 0)
      }

      ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
        switch segment {
        case .node(let childNode):
          ComponentNodeView(node: childNode)
            .frame(maxWidth: align == "stretch" ? .infinity : nil, alignment: childAlignment)
        case .table(_, let tableRows, let columnCount):
          A2UITableGrid(rows: tableRows, columnCount: columnCount)
            .frame(maxWidth: align == "stretch" ? .infinity : nil, alignment: childAlignment)
        }

        if isDistributed, index < segments.count - 1 {
          Spacer(minLength: 0)
        }
      }

      if justify == "center" || justify == "spaceAround" || justify == "spaceEvenly" {
        Spacer(minLength: 0)
      }
    }
    .frame(
      maxWidth: (align == "stretch" || weightedRowChildID == node.identity) ? .infinity : nil,
      alignment: frameAlignment
    )
    .a2uiAccessibilityElement(for: node, children: .contain)
  }

  private var horizontalAlignment: HorizontalAlignment {
    switch align {
    case "start", "stretch": return .leading
    case "end": return .trailing
    case "center": return .center
    default: return .leading
    }
  }

  private var frameAlignment: Alignment {
    switch align {
    case "start", "stretch": return .leading
    case "end": return .trailing
    case "center": return .center
    default: return .leading
    }
  }

  private var childAlignment: Alignment {
    switch align {
    case "start", "stretch": return .leading
    case "end": return .trailing
    case "center": return .center
    default: return .leading
    }
  }

  private var spacing: CGFloat? {
    if isDistributed {
      return 0
    }
    return 8
  }
}
