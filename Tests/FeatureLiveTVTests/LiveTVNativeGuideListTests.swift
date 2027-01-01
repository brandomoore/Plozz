#if DEBUG && os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV

@MainActor
final class LiveTVNativeGuideListTests: XCTestCase {
    private typealias Guide = LiveTVNativeGuideList<Int, Text, Text>

    private func list(rows: [LiveTVGuideRowID], scroll: LiveTVGuideScrollController,
                      initialOffset: CGFloat = 0, render: @escaping (LiveTVGuideRowID) -> Text) -> Guide {
        Guide(rows: rows, scrollController: scroll, scrolled: { _, _ in }, revision: { _ in 0 },
              timelineWidth: 5_000, pinnedWidth: 140, initialTimelineOffset: initialOffset,
              stationaryContent: render, scrollingContent: { _ in Text("Programme") })
    }

    func testOversizedPressStepsToEitherEndWithoutPassingIt() {
        for rtl in [false, true] {
            let geometry = PrototypeGuideHorizontalGeometry(width: 900, pinnedWidth: 150, timelineWidth: 4_500, isRTL: rtl)
            let range: ClosedRange<CGFloat> = 200...2_000
            XCTAssertEqual(geometry.reveal(range, at: 0, forward: true), 200)
            XCTAssertEqual(geometry.oversizedStep(for: range, at: 200, forward: true), 950)
            XCTAssertEqual(geometry.oversizedStep(for: range, at: 950, forward: true), 1_250)
            XCTAssertNil(geometry.oversizedStep(for: range, at: 1_250, forward: true))
            XCTAssertEqual(geometry.oversizedStep(for: range, at: 1_250, forward: false), 500)
            XCTAssertEqual(geometry.oversizedStep(for: range, at: 500, forward: false), 200)
            XCTAssertNil(geometry.oversizedStep(for: range, at: 200, forward: false))
            XCTAssertEqual(geometry.reveal(range, at: 1_450, forward: false), 1_250)
            XCTAssertNil(geometry.oversizedStep(for: 2_000...2_400, at: 1_250, forward: true))
            XCTAssertEqual(geometry.reveal(2_000...2_400, at: 1_250, forward: true), 1_650)
            XCTAssertEqual(geometry.reveal(2_000...2_400, at: 1_250, forward: true,
                                           leavingViewportSizedItem: true), 2_000)
            XCTAssertEqual(geometry.reveal(0...180, at: 200, forward: false), 0)
            XCTAssertEqual(geometry.reveal(1_400...1_800, at: 1_250, forward: true), 1_250)
            XCTAssertEqual(geometry.reveal(1_700...2_700, at: 1_250, forward: true), 1_950)
            XCTAssertEqual(geometry.reveal(1_700...2_700, at: 2_250, forward: false), 1_700)
            XCTAssertEqual(geometry.reveal(2_900...3_800, at: 1_250, forward: true), 2_000)
            for logical: CGFloat in [0, 950, 1_250, geometry.maximumOffset] {
                XCTAssertEqual(geometry.logical(geometry.physical(logical)), logical)
            }
        }
    }

    func testNativeJumpKeepsStationaryContentPinnedAndProgrammeGeometryFixed() throws {
        for rtl in [false, true] {
            let rows = (0..<200).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
            let scroll = LiveTVGuideScrollController()
            let controller = Guide.Controller()
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1_920, height: 720))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                Guide.dismantleUIViewController(controller, coordinator: ())
            }
            controller.view.frame = window.bounds
            var environment = EnvironmentValues()
            environment.layoutDirection = rtl ? .rightToLeft : .leftToRight
            controller.update(list(rows: rows, scroll: scroll, initialOffset: 240) { Text($0.channelID) },
                              environment: environment)
            controller.view.layoutIfNeeded()
            let collection = try XCTUnwrap(controller.collectionView)
            let layout = try XCTUnwrap(collection.collectionViewLayout as? LiveTVGuideCollectionLayout)
            let geometry = layout.horizontal
            XCTAssertEqual(collection.contentOffset.x, geometry.physical(240), accuracy: 1)
            scroll.scrollTo(rows[100], anchor: .center)
            controller.view.layoutIfNeeded()
            let y = collection.contentOffset.y
            let path = IndexPath(item: 100, section: 0)
            let cell = try XCTUnwrap(collection.cellForItem(at: path) as? Guide.Cell)
            for offset: CGFloat in [500, 1_900, -100, 10_000] {
                scroll.jump(toTimelineOffset: offset)
                controller.view.layoutIfNeeded()
                let x = geometry.physical(offset)
                XCTAssertEqual(collection.contentOffset.x, x, accuracy: 1)
                XCTAssertEqual(collection.contentOffset.y, y, accuracy: 1)
                XCTAssertTrue(collection.cellForItem(at: path) === cell)
                let station = try XCTUnwrap(cell.stationaryHost?.view)
                let programme = try XCTUnwrap(cell.scrollingHost?.view)
                XCTAssertEqual(station.convert(station.bounds, to: collection).minX, x, accuracy: 1)
                let programmeFrame = programme.convert(programme.bounds, to: collection)
                XCTAssertEqual(programmeFrame.minX, rtl ? 0 : 140, accuracy: 1)
                XCTAssertEqual(programmeFrame.width, 5_000, accuracy: 1)
                let clip = cell.scrollingClip.convert(cell.scrollingClip.bounds, to: collection)
                if rtl { XCTAssertEqual(clip.maxX, x + geometry.viewport, accuracy: 1) }
                else { XCTAssertEqual(clip.minX, x + geometry.pinnedWidth, accuracy: 1) }
                XCTAssertLessThan(controller.children.count, 100)
            }
            // Native focus's implicit scroll requests may carry an x as well as y.
            let finalX = collection.contentOffset.x
            collection.contentOffset = CGPoint(x: geometry.physical(1_000), y: y + 60)
            XCTAssertEqual(collection.contentOffset.x, finalX, accuracy: 1)
            XCTAssertEqual(collection.contentOffset.y, y + 60, accuracy: 1)
        }
    }

    /// A timeline shift only moves the hosts and the clip; it must not render every visible row's SwiftUI content inside
    /// the shift's own layout pass (that was a 100-160 ms main-thread block at the start of each shift).
    func testATimelineShiftMovesHostsWithoutRenderingThemAgain() throws {
        let rows = (0..<200).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1_920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list(rows: rows, scroll: scroll, initialOffset: 240) { Text($0.channelID) },
                          environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let collection = try XCTUnwrap(controller.collectionView)
        let visible = collection.visibleCells.compactMap { $0 as? Guide.Cell }
        XCTAssertFalse(visible.isEmpty)
        XCTAssertTrue(visible.allSatisfy { $0.hostRenderCount >= 1 }, "a new row renders in its first layout pass")
        let rendered = visible.map(\.hostRenderCount)
        let geometry = try XCTUnwrap(collection.collectionViewLayout as? LiveTVGuideCollectionLayout).horizontal
        for offset: CGFloat in [500, 1_900, 700] {
            scroll.jump(toTimelineOffset: offset)
            controller.view.layoutIfNeeded()
            XCTAssertEqual(collection.contentOffset.x, geometry.physical(offset), accuracy: 1)
            for (cell, count) in zip(visible, rendered) {
                XCTAssertEqual(cell.hostRenderCount, count, "a shift to \(offset) must not re-render a hosted row")
                let station = try XCTUnwrap(cell.stationaryHost?.view)
                XCTAssertEqual(station.convert(station.bounds, to: collection).minX, collection.contentOffset.x, accuracy: 1)
            }
        }
    }

    func testLayoutIncludesSectionHeadersAndReturnsVisibleRowsPlusOneBufferRow() throws {
        let layout = LiveTVGuideCollectionLayout()
        let collection = UICollectionView(
            frame: CGRect(x: 0, y: 0, width: 1_400, height: 720), collectionViewLayout: layout)
        layout.update(rowCount: 100_000, rowHeight: 144, sectionHeight: 68, sectionStarts: [2, 5])
        let expectedHeights: [CGFloat] = [144, 144, 212, 144, 144, 212, 144]
        var y = LiveTVLayout.guideLead
        for (index, height) in expectedHeights.enumerated() {
            let attributes = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)))
            XCTAssertEqual(attributes.frame, CGRect(x: 0, y: y, width: 1_400, height: height))
            // One row is kept built beyond each edge, so a move never builds the row it reveals.
            XCTAssertEqual(
                layout.layoutAttributesForElements(in: attributes.frame)?.map(\.indexPath.item),
                Array(max(0, index - 1)...(index + 1)))
            y += height
        }
        let target = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 99_900, section: 0)))
        let visible = try XCTUnwrap(layout.layoutAttributesForElements(in: CGRect(
            x: 0, y: target.frame.minY, width: 1_400, height: 720)))
        XCTAssertEqual(visible.map(\.indexPath.item), Array(99_899...99_905))
        // The content ends at the last row's bottom edge (no gap under it), so the end is a whole number of rows.
        XCTAssertEqual(layout.collectionViewContentSize.height, LiveTVLayout.guideLead + 100_000 * 144 + 2 * 68 - LiveTVLayout.rowGap)
        XCTAssertEqual(layout.collectionViewContentSize.width, collection.bounds.width)
        XCTAssertNil(layout.layoutAttributesForItem(at: IndexPath(item: 100_000, section: 0)))
        XCTAssertTrue(try XCTUnwrap(layout.layoutAttributesForElements(in: CGRect(x: 0, y: -1_000, width: 100, height: 10))).isEmpty)
    }

    func testLayoutAdaptsToScaledHeightsWidthAndCatalogRemoval() throws {
        let layout = LiveTVGuideCollectionLayout()
        let collection = UICollectionView(
            frame: CGRect(x: 0, y: 0, width: 1_400, height: 720), collectionViewLayout: layout)
        layout.update(rowCount: 30, rowHeight: 288, sectionHeight: 100, sectionStarts: [2, 5])
        let section = try XCTUnwrap(layout.layoutAttributesForItem(at: IndexPath(item: 5, section: 0)))
        XCTAssertEqual(section.frame.height, 388)
        XCTAssertEqual(section.frame.minY, LiveTVLayout.guideLead + 5 * 288 + 100)
        XCTAssertTrue(layout.shouldInvalidateLayout(forBoundsChange: CGRect(x: 0, y: 0, width: 600, height: 720)))
        XCTAssertFalse(layout.shouldInvalidateLayout(forBoundsChange: collection.bounds.offsetBy(dx: 0, dy: 288)))
        collection.bounds.size.width = 600
        XCTAssertEqual(layout.layoutAttributesForItem(at: section.indexPath)?.frame.width, 600)
        layout.update(rowCount: 0, rowHeight: 288, sectionHeight: 100, sectionStarts: [])
        XCTAssertNil(layout.layoutAttributesForItem(at: section.indexPath))
        XCTAssertTrue(try XCTUnwrap(layout.layoutAttributesForElements(in: collection.bounds)).isEmpty)
        XCTAssertEqual(layout.collectionViewContentSize.height, LiveTVLayout.guideLead)
    }

    func testColdRestorationIntoHundredThousandRowsRemainsBounded() {
        let rows = (0..<100_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        var renders = 0
        let list = list(rows: rows, scroll: scroll) { row in
            renders += 1
            return Text(row.channelID)
        }
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list, environment: EnvironmentValues())
        let started = ContinuousClock.now
        scroll.scrollTo(rows[99_900], anchor: .center)
        controller.view.layoutIfNeeded()
        let elapsed = started.duration(to: .now)
        print("Guide cold restoration: rows=100000 elapsed=\(elapsed) rendered=\(renders)")
        XCTAssertLessThan(elapsed, .milliseconds(500), "Restoration must not synchronously lay out the entire catalog")
        XCTAssertLessThan(renders, 100)
        XCTAssertTrue(controller.collectionView.indexPathsForVisibleItems.contains { $0.item == 99_900 })
        for (index, anchor) in [(0, UnitPoint.top), (99_999, .center), (50_000, .top)] {
            scroll.scrollTo(rows[index], anchor: anchor)
            controller.view.layoutIfNeeded()
            XCTAssertTrue(controller.collectionView.indexPathsForVisibleItems.contains { $0.item == index })
        }
    }

    /// Regression: rows UIKit prepared near a position the guide had jumped away from were never reused, so each jump kept
    /// about nine more of them, drawn.
    func testFarJumpsReuseTheRowsPreparedAtTheOldPosition() throws {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list(rows: rows, scroll: scroll) { Text($0.channelID) }, environment: EnvironmentValues())
        let collection: UICollectionView = try XCTUnwrap(controller.collectionView)
        final class Seen { let cells = NSHashTable<UICollectionViewCell>.weakObjects() }
        let seen = Seen()
        for jump in 0..<60 {
            // As between events in the app: an autoreleased list of subviews would keep its cells until the test ends.
            autoreleasepool {
                scroll.scrollTo(rows[(jump * 337 + 337) % 4_900], anchor: .center)
                controller.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                for case let cell as UICollectionViewCell in collection.subviews { seen.cells.add(cell) }
            }
        }
        XCTAssertTrue(collection.isPrefetchingEnabled)
        let held = autoreleasepool { seen.cells.allObjects.count }
        print("Guide far jumps: cells held=\(held) visible=\(collection.visibleCells.count)")
        XCTAssertLessThan(held, 60)
    }

    /// Regression: an earlier row-edge snap rewrote the guide's own scroll requests (focus restoration, the heading's
    /// Down), so the row they scrolled to was not where focus was sent and Down/Right stopped working. Requests must
    /// land exactly where they ask, and resting on a row edge must never move the list while focus is elsewhere.
    func testScrollRequestsLandExactlyAndRowEdgeSettlingLeavesThemAlone() throws {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let list = list(rows: rows, scroll: scroll) { Text($0.channelID) }
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 723))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let collection: UICollectionView = try XCTUnwrap(controller.collectionView)
        for (index, anchor) in [(2_258, UnitPoint.center), (1_000, .top), (37, .center)] {
            scroll.scrollTo(rows[index], anchor: anchor)
            controller.view.layoutIfNeeded()
            let frame = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame)
            // UIKit rests the offset on a display pixel, so a request that falls between two (an odd-height window's centre)
            // lands on the nearer one.
            let pixel = max(1, collection.traitCollection.displayScale)
            let asked = ((anchor == .top ? frame.minY : frame.midY - collection.bounds.height / 2) * pixel).rounded() / pixel
            XCTAssertEqual(collection.contentOffset.y, asked, accuracy: 0.01, "row \(index) must land where it was asked")
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            XCTAssertEqual(collection.contentOffset.y, asked, accuracy: 0.01,
                           "settling must not move the list without focus in it")
        }
        // Resting on a row edge, the first visible row (Down from the heading goes there) is that row, not the one
        // above it whose trailing gap the offset falls in.
        let edge = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 1_500, section: 0))?.frame)
        collection.contentOffset.y = edge.minY - LiveTVLayout.guideLead
        controller.view.layoutIfNeeded()
        XCTAssertEqual(scroll.firstVisibleRow?(), rows[1_500])
    }

    /// tvOS hands a focus move's scroll to `scrollViewWillEndDragging`. The guide replaces the focus engine's long settle
    /// (and the row-edge correction after it) with one animated move that lands on the destination and then stays.
    func testFocusScrollIsOneAnimatedMoveThatStaysWhereItLands() throws {
        let rows = (0..<500).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let list = list(rows: rows, scroll: scroll) { Text($0.channelID) }
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 723))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let collection: UICollectionView = try XCTUnwrap(controller.collectionView)
        let start = collection.contentOffset.y
        let destination = start + 88

        var target = CGPoint(x: collection.contentOffset.x, y: destination)
        controller.scrollViewWillEndDragging(collection, withVelocity: CGPoint(x: 0, y: 0.55), targetContentOffset: &target)
        XCTAssertEqual(target.y, start, "The focus engine's own deceleration is cancelled")

        var offsets: [CGFloat] = []
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            let y = collection.layer.presentation()?.bounds.minY ?? collection.contentOffset.y
            if offsets.last != y { offsets.append(y) }
        }
        XCTAssertEqual(collection.contentOffset.y, destination, accuracy: 0.01)
        XCTAssertEqual(offsets.last ?? .nan, destination, accuracy: 0.01)
        XCTAssertEqual(offsets, offsets.sorted(), "One move in one direction: \(offsets)")
        XCTAssertTrue(offsets.contains { $0 > start + 1 && $0 < destination - 1 }, "The move is animated: \(offsets)")

        // Once landed, nothing moves the guide again (no second settle).
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        XCTAssertEqual(collection.contentOffset.y, destination, accuracy: 0.01)

        // A move the focus engine does not scroll for is left alone.
        target = collection.contentOffset
        controller.scrollViewWillEndDragging(collection, withVelocity: .zero, targetContentOffset: &target)
        XCTAssertEqual(target.y, destination)
    }

    /// Settled vertical scrolling rests on a row edge that keeps the focused row whole, and the list holds whole rows.
    func testRowEdgeStopKeepsTheFocusedRowWholeAndTheListHoldsWholeRows() {
        let layout = LiveTVGuideCollectionLayout()
        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 1_400, height: 720), collectionViewLayout: layout)
        // The gap is given, not the screen's (7.5 at 4K), so the arithmetic below holds on any test device.
        layout.update(rowCount: 200, rowHeight: 100, sectionHeight: 0, sectionStarts: [], trailingGap: 10)
        XCTAssertEqual(layout.collectionViewContentSize.width, collection.bounds.width)
        let lead = layout.lead
        let height = LiveTVGuideCollectionLayout.wholeRowsHeight(available: 720, pitch: 100, gap: 10)
        XCTAssertEqual(height, lead + 7 * 100 - 10)
        XCTAssertEqual(LiveTVGuideCollectionLayout.wholeRowsHeight(available: 50, pitch: 100, gap: 10), 50)
        let row13 = CGRect(x: 0, y: lead + 1_300, width: 300, height: 90)
        // Nearer edge either side.
        XCTAssertEqual(layout.verticalStop(for: 1_230, height: height, keeping: row13), 1_200)
        XCTAssertEqual(layout.verticalStop(for: 1_270, height: height, keeping: row13), 1_300)
        // The nearer edge would cut the focused row at the bottom (row 19), or the top (row 12): the other one.
        let row19 = CGRect(x: 0, y: lead + 1_900, width: 300, height: 90)
        XCTAssertEqual(layout.verticalStop(for: 1_230, height: height, keeping: row19), 1_300)
        let row12 = CGRect(x: 0, y: lead + 1_200, width: 300, height: 90)
        XCTAssertEqual(layout.verticalStop(for: 1_270, height: height, keeping: row12), 1_200)
        // Already on an edge; focus nowhere near: no stop.
        XCTAssertEqual(layout.verticalStop(for: 0, height: height, keeping: CGRect(x: 0, y: lead, width: 1, height: 90)), 0)
        XCTAssertNil(layout.verticalStop(for: 1_230, height: height, keeping: CGRect(x: 0, y: 5_000, width: 1, height: 90)))
    }

    /// A focus-driven scroll is aimed at the row edge beyond the system's target in its direction of travel, so its one
    /// animation lands whole and the settle afterwards has nothing to correct (the second movement read as judder).
    func testFocusScrollTargetGoesOnToTheNextRowEdgeInItsDirection() {
        let layout = LiveTVGuideCollectionLayout()
        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 1_400, height: 720), collectionViewLayout: layout)
        layout.update(rowCount: 200, rowHeight: 100, sectionHeight: 0, sectionStarts: [], trailingGap: 10)
        XCTAssertIdentical(collection.collectionViewLayout, layout)
        let height = LiveTVGuideCollectionLayout.wholeRowsHeight(available: 720, pitch: 100, gap: 10)
        // Down reveals the next row at the bottom: go on to the following edge, never back to a cut row.
        XCTAssertEqual(layout.verticalStop(for: 1_230, height: height, movingDown: true), 1_300)
        XCTAssertEqual(layout.verticalStop(for: 1_270, height: height, movingDown: true), 1_300)
        // Up reveals the row above at the top: its own edge.
        XCTAssertEqual(layout.verticalStop(for: 1_270, height: height, movingDown: false), 1_200)
        XCTAssertEqual(layout.verticalStop(for: 1_230, height: height, movingDown: false), 1_200)
        // A target already on an edge is left alone, as are the ends of the list.
        XCTAssertEqual(layout.verticalStop(for: 1_300, height: height, movingDown: true), 1_300)
        XCTAssertEqual(layout.verticalStop(for: 0, height: height, movingDown: false), 0)
        let maxY = layout.collectionViewContentSize.height - height
        XCTAssertEqual(layout.verticalStop(for: maxY - 5, height: height, movingDown: true), maxY)
        XCTAssertEqual(layout.verticalStop(for: 1_000_000, height: height, movingDown: true), maxY)
    }

    /// Up/Down rest with the top row exactly a lead-in below the list's top, so no pixel of the row above shows under the
    /// ruler, also where the row gap (7.5 at 4K) is smaller than the usual lead-in.
    func testUpDownStopsShowNoSliverOfTheRowAboveWhereTheGapIsSmall() {
        let layout = LiveTVGuideCollectionLayout()
        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 1_400, height: 720), collectionViewLayout: layout)
        layout.update(rowCount: 200, rowHeight: 69, sectionHeight: 0, sectionStarts: [], trailingGap: 7.5)
        XCTAssertIdentical(collection.collectionViewLayout, layout)
        XCTAssertEqual(layout.lead, 7.5)
        let height = LiveTVGuideCollectionLayout.wholeRowsHeight(available: 720, pitch: 69, gap: 7.5)
        for movingDown in [true, false] {
            guard let stop = layout.verticalStop(for: 69 * 12 + 30, height: height, movingDown: movingDown) else {
                return XCTFail("no stop")
            }
            // A cell's frame is its row plus the gap under it; the drawn row ends a gap short of the frame.
            let cut = layout.layoutAttributesForElements(in: CGRect(x: 0, y: stop - 69, width: 1_400, height: 69))?
                .filter { $0.frame.minY < stop && $0.frame.maxY - 7.5 > stop } ?? []
            XCTAssertEqual(cut, [], "a row is cut at the list's top (moving \(movingDown ? "down" : "up"))")
            XCTAssertEqual((stop + layout.lead).truncatingRemainder(dividingBy: 69), 7.5)
        }
    }

    /// A ruler time the timeline scrolled past slides to the visible edge, and is hidden rather than drawn cut.
    func testRulerTimeIsNeverDrawnCutAtTheLeadingEdge() {
        typealias M = PrototypeGuideCellMetrics
        XCTAssertEqual(M.rulerLabelLead(offset: 0, tickX: 250, tickWidth: 250, labelWidth: 130), 0)
        XCTAssertEqual(M.rulerLabelLead(offset: 250, tickX: 250, tickWidth: 250, labelWidth: 130), 0)
        XCTAssertEqual(M.rulerLabelLead(offset: 270, tickX: 250, tickWidth: 250, labelWidth: 130), 20)
        XCTAssertEqual(M.rulerLabelLead(offset: 370, tickX: 250, tickWidth: 250, labelWidth: 130), 120)
        XCTAssertNil(M.rulerLabelLead(offset: 371, tickX: 250, tickWidth: 250, labelWidth: 130))
        XCTAssertGreaterThan(M.rulerLabelWidth(fontSize: 22), 100)
    }

    func testThousandsOfChannelsOnlyCreateVisibleRowHostsAndReuseUnchangedContent() {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        var renders = 0
        let list = list(rows: rows, scroll: scroll) { row in
            renders += 1
            return Text(row.channelID)
        }
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let rendered = renders
        XCTAssertGreaterThan(rendered, 0)
        XCTAssertLessThan(rendered, 100, "Offscreen channels must not materialize a full-catalog focus tree")
        XCTAssertLessThan(controller.children.count, 100)

        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        XCTAssertEqual(renders, rendered, "Unchanged row revisions must reuse their hosted content")

        scroll.scrollTo(rows[4_900], anchor: .top)
        controller.view.layoutIfNeeded()
        XCTAssertLessThan(renders, 200)
        XCTAssertLessThan(controller.children.count, 100, "Offscreen hosts must leave the controller hierarchy")
    }

    /// A row's content declares its focus targets (the plate, the programmes). When a new lineup reloads the list, a row can be
    /// dequeued into a different cell while the cell that hosted it waits, hidden, in the reuse pool. If that cell still hosted
    /// the row, a focus request for the row could resolve to the hidden copy and be lost: Down from the heading after a filter.
    func testEachRowIsHostedLiveByOneCellWhateverTheLineupDoes() {
        let rows = (0..<24).map { LiveTVGuideRowID(channelID: "row-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        let collection = controller.collectionView!
        var moves = 0
        func check(_ lineup: [LiveTVGuideRowID], _ step: String) {
            let live = controller.hostedRows.filter(\.isLive)
            for (row, count) in Dictionary(live.map { ($0.row, 1) }, uniquingKeysWith: +) where count > 1 {
                XCTFail("\(step): \(row.channelID) is hosted live by \(count) cells")
            }
            for (row, count) in controller.liveHostCounts.scrolling where count > 1 {
                XCTFail("\(step): \(row.channelID)'s programmes are hosted live by \(count) cells")
            }
            for (index, row) in lineup.enumerated() {
                guard let cell = collection.cellForItem(at: IndexPath(item: index, section: 0)) else { continue }
                XCTAssertEqual(live.filter { $0.row == row }.map(\.cell), [ObjectIdentifier(cell)],
                               "\(step): \(row.channelID) on screen is hosted live by its own cell only")
            }
        }
        func show(_ lineup: [LiveTVGuideRowID], _ step: String) {
            let before = Dictionary(controller.hostedRows.map { ($0.row, $0.cell) }, uniquingKeysWith: { first, _ in first })
            controller.update(list(rows: lineup, scroll: scroll) { Text($0.channelID) }, environment: EnvironmentValues())
            controller.view.layoutIfNeeded()
            let cells = Set(controller.hostedRows.map(\.cell))
            for (index, row) in lineup.enumerated() {
                guard let cell = collection.cellForItem(at: IndexPath(item: index, section: 0)),
                      let old = before[row], old != ObjectIdentifier(cell), cells.contains(old) else { continue }
                moves += 1
            }
            check(lineup, step)
        }
        show(rows, "the full lineup")
        show([rows[0]], "a filter that keeps only the first row")
        show(rows, "the filter cleared")
        show([rows[3]], "a filter that keeps only the fourth row")
        show(rows, "the filter cleared again")
        show([rows[5], rows[0]], "a filter that keeps two rows in a new order")
        show(Array(rows.reversed()), "the lineup reversed")
        show(rows, "the full lineup again")
        for row in [rows[23], rows[0], rows[12], rows[0]] {
            scroll.scrollTo(row, anchor: .top)
            controller.view.layoutIfNeeded()
            check(rows, "scrolled to \(row.channelID)")
        }
        XCTAssertGreaterThan(moves, 0, "harness: some row was dequeued into a different cell while its old cell survived")
    }

    /// How often a row returns in a cell other than the one still hosting it, over a 100-row scroll down and back one row at a
    /// time (a held Down, then a held Up). Each such return releases the old host.
    func testAHundredRowScrollReleasesFewHosts() {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        controller.update(list(rows: rows, scroll: scroll) { Text($0.channelID) }, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let path = Array(0...100) + Array((0..<100).reversed())
        for index in path {
            scroll.scrollTo(rows[index], anchor: .top)
            controller.view.layoutIfNeeded()
            let live = controller.hostedRows.filter(\.isLive)
            XCTAssertEqual(Set(live.map(\.row)).count, live.count, "row \(index): every row is hosted live once")
        }
        // Recorded where the result bundle keeps it (the activity name), for the performance report.
        XCTContext.runActivity(named: "100-row scroll down and back: \(path.count) steps, released \(controller.releasedHostCount) hosts") { _ in }
    }

    func testPresentationEnvironmentIgnoresPrivateFocusChangesButTracksVisiblePreferences() {
        var environment = EnvironmentValues()
        let baseline = Guide.RowEnvironment(environment)
        XCTAssertEqual(baseline, Guide.RowEnvironment(environment))
        environment.isEnabled = false
        XCTAssertNotEqual(baseline, Guide.RowEnvironment(environment))
        environment.isEnabled = true
        environment.layoutDirection = .rightToLeft
        XCTAssertNotEqual(baseline, Guide.RowEnvironment(environment))
        environment.layoutDirection = .leftToRight
        environment.plozzCardFocusStyle = .outlined
        XCTAssertNotEqual(baseline, Guide.RowEnvironment(environment))
    }

    // MARK: Opening at a saved position

    private func guide(
        rows: [LiveTVGuideRowID], scroll: LiveTVGuideScrollController,
        initial: PrototypeGuideListViewport?, reported: ((LiveTVGuideRowID, CGFloat) -> Void)? = nil
    ) -> Guide {
        Guide(
            rows: rows, scrollController: scroll, scrolled: { _, _ in }, viewportChanged: reported,
            initialViewport: initial, revision: { _ in 0 }, timelineWidth: 5_000, pinnedWidth: 140,
            stationaryContent: { Text($0.channelID) }, scrollingContent: { _ in Text("Programme") }
        )
    }

    func testFirstFrameIsAlreadyAtTheSavedViewportWithoutAnyScrollCommand() throws {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        var reported: [(LiveTVGuideRowID, CGFloat)] = []
        let initial = PrototypeGuideListViewport(row: rows[3_000], relativeOffset: 37)
        let list = guide(rows: rows, scroll: scroll, initial: initial) { reported.append(($0, $1)) }
        controller.update(list, environment: EnvironmentValues())
        XCTAssertTrue(controller.collectionView.visibleCells.isEmpty,
                      "update must not force layout or render cells before the native pass")
        XCTAssertEqual(scroll.scrollCommandCount, 0)
        controller.view.layoutIfNeeded()
        let collection = controller.collectionView!
        let cell = try XCTUnwrap(collection.cellForItem(at: IndexPath(item: 3_000, section: 0)))
        XCTAssertEqual(cell.convert(cell.bounds, to: collection).minY - collection.bounds.minY, -37, accuracy: 0.5)
        let visible = controller.collectionView.indexPathsForVisibleItems.map(\.item)
        XCTAssertEqual(visible.min(), 3_000, "the first visible row is the saved anchor, not the top of the list")
        XCTAssertFalse(visible.contains(0))
        XCTAssertEqual(scroll.scrollCommandCount, 0)
        XCTAssertTrue(scroll.isVisible(rows[3_000]))
        XCTAssertFalse(scroll.isVisible(rows[0]))
        let settled = expectation(description: "reported")
        DispatchQueue.main.async { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(reported.last?.0, rows[3_000])
        XCTAssertEqual(try XCTUnwrap(reported.last?.1), 37, accuracy: 0.5)
        XCTAssertEqual(scroll.scrollCommandCount, 0)
    }

    /// The guide loads listings around the row `scrolled` reports. A list opened at a saved position must report that position,
    /// not the top of the list it had before placement, or the rows on screen are never asked for.
    func testASavedViewportIsReportedAsTheScrolledRow() throws {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        var scrolled: [LiveTVGuideRowID?] = []
        let list = Guide(
            rows: rows, scrollController: scroll, scrolled: { row, _ in scrolled.append(row) }, viewportChanged: nil,
            initialViewport: PrototypeGuideListViewport(row: rows[3_000], relativeOffset: 0), revision: { _ in 0 },
            timelineWidth: 5_000, pinnedWidth: 140,
            stationaryContent: { Text($0.channelID) }, scrollingContent: { _ in Text("Programme") }
        )
        controller.update(list, environment: EnvironmentValues())
        // Report before the native pass places the list, as a SwiftUI update can.
        let early = expectation(description: "early report")
        DispatchQueue.main.async { early.fulfill() }
        wait(for: [early], timeout: 2)
        controller.view.layoutIfNeeded()
        let settled = expectation(description: "settled")
        DispatchQueue.main.async { DispatchQueue.main.async { settled.fulfill() } }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(scrolled.last ?? nil, rows[3_000], "the scrolled row is the placed anchor")
        XCTAssertEqual(scroll.scrollCommandCount, 0)
    }

    /// After a programmatic scroll the reported row is the new top row, read from layout geometry. A cell kept alive
    /// off screen (UIKit keeps the focused one) must not hold the report, and the listings, at the old position.
    func testAScrollReportsTheNewTopRow() throws {
        let rows = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let scroll = LiveTVGuideScrollController()
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        var scrolled: [LiveTVGuideRowID?] = []
        let list = Guide(
            rows: rows, scrollController: scroll, scrolled: { row, _ in scrolled.append(row) }, viewportChanged: nil,
            initialViewport: PrototypeGuideListViewport(row: rows[135], relativeOffset: 0), revision: { _ in 0 },
            timelineWidth: 5_000, pinnedWidth: 140,
            stationaryContent: { Text($0.channelID) }, scrollingContent: { _ in Text("Programme") }
        )
        controller.update(list, environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        scroll.scrollTo(rows[2_258], anchor: .top)
        // Report before the collection lays out at the new offset, as the async report can.
        let settled = expectation(description: "settled")
        DispatchQueue.main.async { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(scrolled.last ?? nil, rows[2_258])
    }

    func testListWithoutASavedViewportOrWithAnUnknownAnchorStartsAtTheTop() {
        let rows = (0..<500).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        for initial in [nil, PrototypeGuideListViewport(row: .init(channelID: "removed"), relativeOffset: 12)] {
            let scroll = LiveTVGuideScrollController()
            let controller = Guide.Controller()
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.frame = window.bounds
            controller.update(guide(rows: rows, scroll: scroll, initial: initial), environment: EnvironmentValues())
            controller.view.layoutIfNeeded()
            XCTAssertEqual(controller.collectionView.contentOffset.y, 0)
            XCTAssertEqual(controller.collectionView.indexPathsForVisibleItems.map(\.item).min(), 0)
            XCTAssertEqual(scroll.scrollCommandCount, 0)
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
    }

    func testFullerLineupReplacingSavedRowsKeepsTheVisibleRowsInPlaceWithoutAScrollCommand() throws {
        let all = (0..<5_000).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
        let saved = Array(all[2_980..<3_130])
        let scroll = LiveTVGuideScrollController()
        let controller = Guide.Controller()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 720))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Guide.dismantleUIViewController(controller, coordinator: ())
        }
        controller.view.frame = window.bounds
        let initial = PrototypeGuideListViewport(row: all[3_000], relativeOffset: 37)
        controller.update(guide(rows: saved, scroll: scroll, initial: initial), environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        XCTAssertEqual(controller.collectionView.indexPathsForVisibleItems.map(\.item).min(), 20)
        let list = controller.collectionView!
        let first = try XCTUnwrap(list.cellForItem(at: IndexPath(item: 20, section: 0)))
        let y = first.convert(first.bounds, to: list).minY - list.bounds.minY
        XCTAssertEqual(y, -37, accuracy: 0.5)
        // The provider's lineup arrives and the saved position is dropped, as it is when the saved rows are replaced.
        controller.update(guide(rows: all, scroll: scroll, initial: nil), environment: EnvironmentValues())
        controller.view.layoutIfNeeded()
        let full = try XCTUnwrap(list.cellForItem(at: IndexPath(item: 3_000, section: 0)))
        XCTAssertEqual(full.convert(full.bounds, to: list).minY - list.bounds.minY, y, accuracy: 0.5)
        XCTAssertEqual(controller.collectionView.indexPathsForVisibleItems.map(\.item).min(), 3_000)
        XCTAssertEqual(scroll.scrollCommandCount, 0)
        // Later replacements are ordinary: the offset is the viewer's, not held to an anchor.
        controller.update(guide(rows: Array(all[0..<10]), scroll: scroll, initial: nil), environment: EnvironmentValues())
        XCTAssertEqual(scroll.scrollCommandCount, 0)
    }

    /// Watch mounts a picture under the guide, which moves the guide onto the glass sheet and stops the whole-row fit.
    /// The list must survive that: rebuilding it dropped its scroll position and focus, so the guide jumped to the
    /// top of the lineup, with the heading focused, while the channel started.
    func testTheGuideListSurvivesMovingOnAndOffTheGlassSheet() {
        let state = WholeRowsProbeState()
        let host = UIHostingController(rootView: WholeRowsProbeHost(state: state))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1_920, height: 1_080))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        XCTAssertEqual(state.made, 1)
        for fits in [false, true, false] {
            state.fitsWholeRows = fits
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.view.layoutIfNeeded()
        }
        XCTAssertEqual(state.made, 1, "moving on or off the sheet rebuilt the guide list")
    }

    /// Regression: holding Up/Down in large lineups (e.g. 11.6k channels) accelerates progressively,
    /// caps gently on small filters so they do not overshoot, and clamps cleanly at both ends.
    func testVerticalHoldAcceleratorRampsForLargeLineupsAndStaysGentleForSmallLists() {
        typealias Accel = PrototypeGuideVerticalScrollAccelerator

        // Large lineup (11,600 rows) accelerates smoothly through all tiers
        XCTAssertEqual(Accel.step(heldDuration: 0.4, rowCount: 11_600).rows, 1)
        XCTAssertEqual(Accel.step(heldDuration: 1.2, rowCount: 11_600).rows, 2)
        XCTAssertEqual(Accel.step(heldDuration: 2.0, rowCount: 11_600).rows, 5)
        XCTAssertEqual(Accel.step(heldDuration: 3.0, rowCount: 11_600).rows, 15)
        XCTAssertEqual(Accel.step(heldDuration: 4.5, rowCount: 11_600).rows, 40)

        // Small filter (22 rows) never jumps multiple rows at a time
        XCTAssertEqual(Accel.step(heldDuration: 0.4, rowCount: 22).rows, 1)
        XCTAssertEqual(Accel.step(heldDuration: 5.0, rowCount: 22).rows, 1)

        // Medium filter (200 rows) caps at 5 rows/step
        XCTAssertEqual(Accel.step(heldDuration: 5.0, rowCount: 200).rows, 5)

        // Clamping at boundaries
        XCTAssertEqual(Accel.nextIndex(from: 10, rowCount: 100, step: 15, movingDown: true), 25)
        XCTAssertEqual(Accel.nextIndex(from: 95, rowCount: 100, step: 15, movingDown: true), 99)
        XCTAssertNil(Accel.nextIndex(from: 99, rowCount: 100, step: 1, movingDown: true))
        XCTAssertEqual(Accel.nextIndex(from: 20, rowCount: 100, step: 15, movingDown: false), 5)
        XCTAssertEqual(Accel.nextIndex(from: 5, rowCount: 100, step: 15, movingDown: false), 0)
        XCTAssertNil(Accel.nextIndex(from: 0, rowCount: 100, step: 1, movingDown: false))
    }

    /// Regression: pinning the press-originating row in the layout keeps its cell in the responder chain
    /// even after scrolling thousands of points past it, without duplicating attributes when still visible.
    func testLayoutPinsOriginatingPressCellWhileHeldAndReleasesItAfterward() {
        let layout = LiveTVGuideCollectionLayout()
        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 1_400, height: 720), collectionViewLayout: layout)
        layout.update(rowCount: 10_000, rowHeight: 100, sectionHeight: 0, sectionStarts: [])
        XCTAssertIdentical(collection.collectionViewLayout, layout)

        layout.pinnedPressIndex = 3
        // While row 3 is inside the visible rect, it appears exactly once
        let topRect = CGRect(x: 0, y: 0, width: 1_400, height: 720)
        let topItems = (layout.layoutAttributesForElements(in: topRect) ?? []).map(\.indexPath.item)
        XCTAssertEqual(topItems.filter { $0 == 3 }.count, 1)

        // Far down the list (row 500+), row 3 stays pinned so UIKit never cancels the held press
        let farRect = CGRect(x: 0, y: 50_000, width: 1_400, height: 720)
        let farItems = (layout.layoutAttributesForElements(in: farRect) ?? []).map(\.indexPath.item)
        XCTAssertTrue(farItems.contains(3), "Originating press cell must stay mounted while arrow is held")

        // Clearing the pin on release lets UICollectionView recycle row 3 immediately
        layout.pinnedPressIndex = nil
        let releasedItems = (layout.layoutAttributesForElements(in: farRect) ?? []).map(\.indexPath.item)
        XCTAssertFalse(releasedItems.contains(3))
    }
}

@MainActor
@Observable
private final class WholeRowsProbeState {
    var fitsWholeRows = true
    @ObservationIgnored var made = 0
}

private struct WholeRowsProbe: UIViewRepresentable {
    let state: WholeRowsProbeState
    func makeUIView(context: Context) -> UIView {
        state.made += 1
        return UIView()
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

private struct WholeRowsProbeHost: View {
    let state: WholeRowsProbeState
    var body: some View {
        WholeRowsProbe(state: state)
            .frame(height: state.fitsWholeRows ? nil : 400)
            .modifier(PrototypeWholeGuideRows(isActive: state.fitsWholeRows, pitch: 100, gap: 10))
    }
}
#endif
