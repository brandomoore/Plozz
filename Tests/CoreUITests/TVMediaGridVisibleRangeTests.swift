#if os(tvOS)
import UIKit
import XCTest
@testable import CoreUI

@MainActor
final class TVMediaGridVisibleRangeTests: XCTestCase {
    private final class Source: NSObject, UICollectionViewDataSource {
        let total: Int
        init(total: Int) { self.total = total }
        func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { total }
        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            view.dequeueReusableCell(withReuseIdentifier: "poster", for: path)
        }
    }

    func testVisibleTitlesAreTheOnesTheLayoutPutsOnScreen() {
        for (columns, total) in [(1, 9), (4, 41), (7, 7), (7, 400), (10, 3_001), (5, 0)] {
            let layout = UICollectionViewFlowLayout()
            layout.minimumInteritemSpacing = 30
            layout.minimumLineSpacing = 30
            layout.sectionInset = UIEdgeInsets(top: 24, left: 80, bottom: 60, right: 96)
            layout.headerReferenceSize = CGSize(width: 1_920, height: 211)
            let usable = 1_920 - 80 - 96 - CGFloat(columns - 1) * 30
            layout.itemSize = CGSize(width: floor(usable / CGFloat(columns)), height: 473.5)
            let view = UICollectionView(frame: CGRect(x: 0, y: 0, width: 1_920, height: 1_080), collectionViewLayout: layout)
            view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "poster")
            let source = Source(total: total)
            view.dataSource = source
            view.layoutIfNeeded()
            var offset: CGFloat = -1_200
            while offset < min(layout.collectionViewContentSize.height + 200, 12_000) {
                let bounds = CGRect(x: 0, y: offset, width: 1_920, height: 1_080)
                let expected = (layout.layoutAttributesForElements(in: bounds) ?? [])
                    .filter { $0.representedElementCategory == .cell && $0.frame.intersects(bounds) }
                    .map(\.indexPath.item)
                let range = TVMediaGridView.visibleRange(of: total, in: layout, showing: bounds)
                XCTAssertEqual(range?.lowerBound, expected.min(), "\(columns) across, \(total) titles, scrolled \(offset)")
                XCTAssertEqual(range?.upperBound, expected.max(), "\(columns) across, \(total) titles, scrolled \(offset)")
                offset += 37.25
            }
        }
    }
}
#endif
