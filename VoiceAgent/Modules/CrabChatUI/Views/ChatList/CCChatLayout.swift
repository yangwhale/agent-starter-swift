#if os(iOS)
    import SwiftUI
    import UIKit

    // MARK: - 布局：高度全部已知，帧直接算

    final class CCChatLayout: UICollectionViewLayout {
        private(set) var ids: [String] = []
        private var heights: [Double] = []
        private var ys: [Double] = []
        private var contentHeight: Double = 0
        private var lastWidth: CGFloat = 0
        static let spacing: Double = 12
        static let pad: Double = 8

        func update(ids: [String], heights: [String: CGFloat], spacings: [Double]) {
            self.ids = ids
            self.heights = ids.map { Double(heights[$0] ?? 44) }
            let r = CCChatListRules.origins(heights: self.heights, spacings: spacings, pad: Self.pad)
            ys = r.ys
            contentHeight = r.contentHeight
            invalidateLayout()
        }

        func frame(of id: String) -> CGRect? {
            guard let i = ids.firstIndex(of: id) else { return nil }
            return frame(at: i)
        }

        func frame(at i: Int) -> CGRect {
            CGRect(x: 0, y: ys[i], width: collectionView?.bounds.width ?? 0, height: heights[i])
        }

        func visibleRange(top: CGFloat, bottom: CGFloat) -> ClosedRange<Int>? {
            CCChatListRules.visibleRange(ys: ys, heights: heights, top: Double(top), bottom: Double(bottom))
        }

        var height: CGFloat { CGFloat(contentHeight) }

        override var collectionViewContentSize: CGSize {
            CGSize(width: collectionView?.bounds.width ?? 0, height: CGFloat(contentHeight))
        }

        override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
            guard let range = visibleRange(top: rect.minY, bottom: rect.maxY) else { return [] }
            return range.map { attrs(at: $0) }
        }

        override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
            guard indexPath.item < ids.count else { return nil }
            return attrs(at: indexPath.item)
        }

        private func attrs(at i: Int) -> UICollectionViewLayoutAttributes {
            let a = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: 0))
            a.frame = frame(at: i)
            return a
        }

        /// 批量更新收尾时集合视图问「偏移该停在哪」：有我们算好的就用它（第 0 步 r1 的教训）。
        var desiredOffsetY: CGFloat?

        override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
            if let y = desiredOffsetY { return CGPoint(x: proposedContentOffset.x, y: y) }
            return super.targetContentOffset(forProposedContentOffset: proposedContentOffset)
        }

        override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
            defer { lastWidth = newBounds.width }
            return newBounds.width != lastWidth
        }
    }

#endif
