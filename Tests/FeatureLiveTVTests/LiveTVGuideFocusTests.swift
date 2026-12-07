#if DEBUG && os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV

@MainActor
final class LiveTVGuideFocusTests: XCTestCase {
    func testNativeProgramFocusKeepsElapsedBrightAndDimsRemainingTime() async throws {
        try await requireNativeFocus()
        let window = makeWindow(
            Button {} label: {
                Text("Current programme")
                    .frame(width: 320, height: 72)
                    .background { PrototypeElapsedProgramFill(elapsedWidth: 160) }
            }
            .buttonStyle(PrototypeGuideButtonStyle(surface: .program))
            .environment(\.plozzCardFocusStyle, .system)
            .environment(\.themePalette, .dark)
            .preferredColorScheme(.dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        )
        defer { window.isHidden = true; window.rootViewController = nil }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        window.rootViewController?.setNeedsFocusUpdate()
        window.rootViewController?.updateFocusIfNeeded()
        await waitUntil { system.focusedItem != nil }
        try await Task.sleep(for: .milliseconds(350))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        func brightness(x: CGFloat) throws -> Int {
            let strip = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(
                x: x, y: window.bounds.midY - 24, width: 8, height: 4
            )))
            var pixel = [UInt8](repeating: 0, count: 4)
            return try pixel.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return Int(bytes[0]) + Int(bytes[1]) + Int(bytes[2])
            }
        }
        let elapsed = try brightness(x: window.bounds.midX - 80)
        let remaining = try brightness(x: window.bounds.midX + 80)
        XCTAssertGreaterThan(elapsed, 600, "Elapsed time must retain the native focus brightness.")
        XCTAssertGreaterThan(elapsed - remaining, 100, "Remaining time must stay visibly distinct.")
    }

    func testNativeStationFocusIlluminatesTheOriginalPlateWithoutReplacingItsOwner() async throws {
        try await requireNativeFocus()
        let channels = Array(LiveTVPrototypeModel().channels.prefix(2))
        XCTAssertEqual(channels.count, 2)
        let window = makeWindow(
            VStack(spacing: 16) {
                ForEach(channels) { channel in
                    PrototypeGuideStation(
                        channel: channel, section: .channels, favorite: false, playing: false,
                        tune: {}, toggleFavorite: {}, controls: {}, top: {}
                    )
                }
            }
            .environment(\.plozzCardFocusStyle, .system)
            .environment(\.themePalette, .dark)
            .preferredColorScheme(.dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        )
        defer { window.isHidden = true; window.rootViewController = nil }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        window.rootViewController?.setNeedsFocusUpdate()
        window.rootViewController?.updateFocusIfNeeded()
        await waitUntil { system.focusedItem != nil }
        let item = try XCTUnwrap(system.focusedItem)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(system.focusedItem === item, "Changing the material must retain the native focus item.")
        var parent = item.parentFocusEnvironment
        while let current = parent, current.focusItemContainer == nil {
            parent = current.parentFocusEnvironment
        }
        let container = try XCTUnwrap(parent?.focusItemContainer)
        let frame = window.convert(item.frame, from: container.coordinateSpace)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Native focus through the original station plate"
        attachment.lifetime = .keepAlways
        add(attachment)
        func brightness(at y: CGFloat) throws -> Int {
            let strip = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(
                x: frame.midX - 20, y: y + 12, width: 40, height: 4
            )))
            var pixel = [UInt8](repeating: 0, count: 4)
            return try pixel.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return Int(bytes[0]) + Int(bytes[1]) + Int(bytes[2])
            }
        }
        let focusedBrightness = try brightness(at: frame.minY)
        XCTAssertGreaterThan(focusedBrightness, 250,
                             "Native focus must remain visible through the restored plate.")
        XCTAssertLessThan(focusedBrightness, 550,
                          "Focus must not replace the original plate with a white surface.")
        if #available(tvOS 26.1, *) {
            let direction: CGFloat = frame.midY < window.bounds.midY ? 1 : -1
            let restingBrightness = try brightness(at: frame.minY + direction * (frame.height + 16))
            XCTAssertGreaterThan(focusedBrightness - restingBrightness, 90)
            XCTAssertLessThan(restingBrightness, 200,
                              "Unfocused tiles must not keep the prominent glass background.")
        }
    }

    func testChannelRowKeepsTwentyPointInsetsWithoutReducingTheTextSize() {
        let proposal = CGSize(width: 500, height: 1_000)
        let text = UIHostingController(rootView: Text("Weather")
            .font(.system(size: 26))
            .dynamicTypeSize(.large))
            .sizeThatFits(in: proposal)
        for style in [CardFocusStyle.system, .outlined] {
            let row = UIHostingController(rootView: Button {} label: {
                PrototypeGuideGap(channelName: "Weather", height: PrototypeLayout.rowHeight)
            }
            .buttonStyle(PrototypeGuideButtonStyle())
            .environment(\.plozzCardFocusStyle, style)
            .dynamicTypeSize(.large))
                .sizeThatFits(in: proposal)

            XCTAssertEqual((row.height - text.height) / 2, 20, accuracy: 0.5, "\(style)")
            XCTAssertLessThan(row.height, 128 * 0.7, "\(style)")
        }
    }

    func testSearchPresentationConfiguration() {
        let controller = PrototypeSearchController(searchResultsController: UIViewController())
        controller.modalPresentationStyle = .custom
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.modalPresentationStyle, .custom)
        XCTAssertTrue(controller.backPress.view === controller.view)
    }

    func testNativeFocusReturnsToTheRequestedOccurrenceIncludingAnOffscreenMainRow() async throws {
        try await requireNativeFocus()
        for section in [LiveTVGuideSection.channels, .favorites, .recent] {
            let probe = try GuideFocusProbe(section: section)
            let window = makeWindow(GuideFocusHarness(probe: probe))
            defer { window.isHidden = true; window.rootViewController = nil }

            await waitForCompletion(probe)
            XCTAssertTrue(probe.completed, "Unfinished handoff in \(section)")
            XCTAssertTrue(probe.hasFocus, "No native guide focus in \(section)")
            XCTAssertEqual(probe.selectedRow, probe.origin)
            XCTAssertEqual(probe.focusedProgram?.id, "current", "Programme focus in \(section)")
            XCTAssertFalse(probe.railActive)
        }
    }

    func testPlaybackReturnKeepsFocusedProgrammeTileAcrossHalfHourBoundary() async throws {
        try await requireNativeFocus()
        let probe = try GuideFocusProbe(section: .channels)
        probe.anchor = probe.model.now.addingTimeInterval(-1_800)
        probe.restoresPlayback = false
        let window = makeWindow(GuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        await waitForCompletion(probe)
        XCTAssertTrue(probe.completed)
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        let tile = try XCTUnwrap(system.focusedItem as? UIKitGuideTileButton)
        let row = try XCTUnwrap(sequence(first: tile as UIView, next: \.superview)
            .compactMap { $0 as? UIKitGuideRowCell }.first)
        let slotID = try XCTUnwrap(row.slotID(for: tile))
        XCTAssertEqual(probe.focusedProgram?.id, "current")
        XCTAssertNotNil(row.adjacentSlot(from: tile, delta: -1))

        probe.completed = false
        probe.restoresPlayback = true
        probe.request += 1
        probe.restoring = true
        await waitForCompletion(probe)
        XCTAssertTrue(probe.completed)
        XCTAssertEqual(probe.anchor, probe.model.now)
        await waitUntil { row.adjacentSlot(from: tile, delta: -1) == nil }
        XCTAssertNil(row.adjacentSlot(from: tile, delta: -1))
        XCTAssertEqual(row.slotID(for: tile), slotID)
        XCTAssertTrue(system.focusedItem === tile)
    }

    func testNativeFocusReturnsToProgrammeDeepInHundredThousandChannels() async throws {
        try await requireNativeFocus()
        let started = ContinuousClock.now
        let probe = try GuideFocusProbe(section: .channels, channelCount: 100_000, target: 99_900)
        let prepared = ContinuousClock.now
        let window = makeWindow(GuideFocusHarness(probe: probe))
        let mounted = ContinuousClock.now
        defer { window.isHidden = true; window.rootViewController = nil }
        await waitForCompletion(probe)
        print("Guide native restoration: prepare=\(started.duration(to: prepared)) mount=\(prepared.duration(to: mounted)) restore=\(mounted.duration(to: .now))")
        XCTAssertTrue(probe.completed)
        XCTAssertTrue(probe.hasFocus)
        XCTAssertEqual(probe.selectedRow, probe.origin)
        XCTAssertEqual(probe.focusedProgram?.id, "current")
        let item = try XCTUnwrap(UIFocusSystem.focusSystem(for: window)?.focusedItem)
        var environment: (any UIFocusEnvironment)? = item
        var container: (any UIFocusItemContainer)?
        var cell: UICollectionViewCell?
        while let current = environment {
            if container == nil { container = current.focusItemContainer }
            if let row = current as? UICollectionViewCell { cell = row; break }
            environment = current.parentFocusEnvironment
        }
        let focusedCell = try XCTUnwrap(cell)
        let collection = try XCTUnwrap(focusedCell.superview as? UICollectionView)
        let index = try XCTUnwrap(collection.indexPath(for: focusedCell))
        XCTAssertEqual(probe.model.guideRowIDs[index.item], probe.origin)
        let frame = try XCTUnwrap(container).coordinateSpace.convert(item.frame, to: focusedCell)
        XCTAssertGreaterThan(frame.minX, PrototypeLayout.stationColumnWidth, "Return to programme content, not the logo")
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { context in
            window.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Deep guide native programme focus"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testChannelContentFocusKeepsAnInnerGutterAtTheScreenEdge() async throws {
        try await requireNativeFocus()
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let probe = try GuideFocusProbe(section: .channels)
            try probe.model.replacePrograms([])
            let window = makeWindow(
                GuideFocusHarness(probe: probe, fixedSize: false)
                    .ignoresSafeArea()
                    .environment(\.layoutDirection, direction)
            )
            defer { window.isHidden = true; window.rootViewController = nil }
            await waitForCompletion(probe)
            XCTAssertTrue(probe.completed)
            XCTAssertEqual(probe.selectedRow, probe.origin)
            let item = try XCTUnwrap(UIFocusSystem.focusSystem(for: window)?.focusedItem)
            var environment: (any UIFocusEnvironment)? = item
            var container: (any UIFocusItemContainer)?
            while let current = environment, container == nil {
                container = current.focusItemContainer
                environment = current.parentFocusEnvironment
            }
            let frame = try XCTUnwrap(container).coordinateSpace.convert(item.frame, to: window)
            let gutter = direction == .leftToRight
                ? window.bounds.maxX - frame.maxX
                : frame.minX - window.bounds.minX
            XCTAssertGreaterThan(frame.width, PrototypeLayout.stationColumnWidth, "Focus the channel content, not its logo")
            print("Guide channel focus: direction=\(direction) frame=\(frame) window=\(window.bounds) trailingGutter=\(gutter)")
            XCTAssertGreaterThanOrEqual(gutter, PrototypeLayout.guideInset - 0.5)
            let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { context in
                window.layer.render(in: context.cgContext)
            })
            attachment.name = "Channel content focus \(direction)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testUnfocusableGuideReleasesRestorationAndCanBeEnteredAgain() async throws {
        try await requireNativeFocus()
        let probe = try GuideFocusProbe(section: .channels)
        probe.disablesGuide = true
        let window = makeWindow(GuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }

        await waitForCompletion(probe)
        XCTAssertTrue(probe.completed)
        XCTAssertFalse(probe.restoring)
        XCTAssertFalse(probe.railActive)

        probe.disablesGuide = false
        probe.completed = false
        probe.restoresPlayback = false
        probe.request += 1
        probe.restoring = true
        await waitForCompletion(probe)
        XCTAssertTrue(probe.completed)
        XCTAssertTrue(probe.hasFocus)
        XCTAssertEqual(probe.selectedRow, probe.origin)
    }

    func testUnfocusableGuideReleasesBothEntryGates() async throws {
        let probe = try GuideFocusProbe(section: .channels)
        probe.disablesGuide = true
        let window = makeWindow(GuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        await waitForCompletion(probe)
        XCTAssertTrue(probe.completed)
        XCTAssertFalse(probe.restoring)
        XCTAssertFalse(probe.railActive)
        XCTAssertFalse(probe.hasFocus)
    }

    func testNativeSearchUpdatesTheSameGuideInsteadOfAnotherResultList() async throws {
        let probe = try GuideFocusProbe(section: .channels)
        probe.restoring = false
        probe.selectedRow = probe.model.guideChannels.first?.id
        let window = makeWindow(NativeGuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        let controller = try await waitForSearch(in: window)
        let results = try XCTUnwrap(controller.searchResultsController)
        XCTAssertNotNil(results.view.window)
        controller.searchBar.text = "Channel 2"
        controller.searchResultsUpdater?.updateSearchResults(for: controller)
        await Task.yield()
        XCTAssertEqual(probe.model.query, "Channel 2")
        XCTAssertEqual(probe.model.visibleChannels.count, 11)
        XCTAssertEqual(probe.model.guideChannels.filter { $0.section == .channels }.count, 11)
        XCTAssertTrue(controller.searchResultsController === results)
    }

    func testNativeSearchBackClosesFromTheKeyboardWithOrWithoutAQuery() async throws {
        for query in ["", "Channel 2"] {
            let probe = try GuideFocusProbe(section: .channels)
            probe.restoring = false
            probe.model.query = query
            let window = makeWindow(NativeGuideFocusHarness(probe: probe))
            defer { window.isHidden = true; window.rootViewController = nil }
            let controller = try await waitForSearch(in: window)
            XCTAssertEqual(controller.backPress.allowedPressTypes, [NSNumber(value: UIPress.PressType.menu.rawValue)])
            XCTAssertTrue(controller.backPress.view === controller.view)
            controller.closeFromRemote()
            controller.closeFromRemote()
            await waitUntil { probe.searchClosed && controller.view.window == nil }
            XCTAssertTrue(probe.searchClosed)
            XCTAssertEqual(probe.searchCloseCount, 1)
            XCTAssertNil(controller.view.window)
        }
    }

    func testTemporarySearchDeactivationDoesNotCloseOrDiscardItsResultsHost() async throws {
        let probe = try GuideFocusProbe(section: .channels)
        probe.restoring = false
        probe.model.query = "Channel 2"
        let window = makeWindow(NativeGuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        let controller = try await waitForSearch(in: window)
        let results = try XCTUnwrap(controller.searchResultsController)
        probe.searchPresented = false
        await waitUntil { results.view.window == nil }
        XCTAssertNil(results.view.window)
        XCTAssertFalse(probe.searchClosed)
        XCTAssertEqual(probe.searchCloseCount, 0)
        probe.searchPresented = true
        await waitUntil { results.view.window != nil }
        XCTAssertNotNil(results.view.window)
        XCTAssertEqual(probe.model.query, "Channel 2")
        XCTAssertTrue(controller.searchResultsController === results)
    }

    func testNativeNavigationBackAlsoClosesSearchOnce() async throws {
        let probe = try GuideFocusProbe(section: .channels)
        probe.restoring = false
        let window = makeWindow(NativeGuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        let controller = try await waitForSearch(in: window)
        let navigation = try XCTUnwrap(controller.presentingViewController?.navigationController)
        navigation.popViewController(animated: false)
        await waitUntil { probe.searchClosed }
        XCTAssertTrue(probe.searchClosed)
        XCTAssertEqual(probe.searchCloseCount, 1)
        XCTAssertNil(controller.view.window)
    }

    func testNativeSidebarKeepsItsRootLiveTVContentAcrossSearchAndPlaybackVisibility() async throws {
        // Remote coverage also verifies Search and destination re-entry.
        try await requireNativeFocus()
        let probe = try GuideFocusProbe(section: .channels)
        probe.restoring = false
        probe.model.query = "Channel 2"
        let window = makeWindow(NativeSidebarSearchHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        let search = try await waitForSearch(in: window)
        let root = try XCTUnwrap(window.rootViewController)
        let results = try XCTUnwrap(search.searchResultsController)
        let appearances = probe.liveContentAppearances
        let disappearances = probe.liveContentDisappearances
        // A standalone native TabView currently settles at 2/1 rather than 1/0.
        // Compare the settled baseline instead of assuming absolute lifecycle counts.
        XCTAssertEqual(appearances, disappearances + 1)

        probe.searchPresented = false
        await waitUntil { results.view.window == nil }
        XCTAssertNil(results.view.window)
        XCTAssertTrue(window.rootViewController === root)
        XCTAssertEqual(probe.model.query, "Channel 2")
        probe.searchPresented = true
        await waitUntil { results.view.window != nil }
        XCTAssertTrue(search.searchResultsController === results)
        search.closeFromRemote()
        await waitUntil { probe.searchClosed }
        probe.navigationExcluded = false
        await Task.yield()
        XCTAssertTrue(window.rootViewController === root)
        probe.navigationExcluded = true
        probe.searchClosed = false
        _ = try await waitForSearch(in: window)
        XCTAssertTrue(window.rootViewController === root)
        XCTAssertEqual(probe.liveContentAppearances, appearances)
        XCTAssertEqual(probe.liveContentDisappearances, disappearances)
    }

    func testBackFromTheGuideCannotExposeAnEmptyNavigationRoot() async throws {
        try await requireNativeFocus()
        let probe = try GuideFocusProbe(section: .channels)
        probe.restoring = false
        probe.searchClosed = true
        probe.navigationExcluded = false
        let window = makeWindow(NativeSidebarSearchHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        await waitUntil { probe.dismissGuide != nil }
        let dismiss = try XCTUnwrap(probe.dismissGuide)
        let appearances = probe.liveContentAppearances
        let disappearances = probe.liveContentDisappearances
        XCTAssertEqual(appearances, disappearances + 1)

        dismiss()
        try await Task.sleep(for: .milliseconds(350))

        XCTAssertEqual(probe.liveContentAppearances, appearances)
        XCTAssertEqual(probe.liveContentDisappearances, disappearances)
        XCTAssertFalse(probe.navigationExcluded)
    }

    func testSearchCanCloseWhileGuideFocusIsRecovering() async throws {
        let probe = try GuideFocusProbe(section: .channels)
        let window = makeWindow(NativeGuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        let controller = try await waitForSearch(in: window)
        controller.closeFromRemote()
        await waitUntil { probe.searchClosed && controller.view.window == nil }
        XCTAssertTrue(probe.searchClosed)
        XCTAssertEqual(probe.searchCloseCount, 1)
        XCTAssertNil(controller.view.window)
    }

    func testInactiveSearchWaitsForActivationWithoutLosingTheQuery() async throws {
        let probe = try GuideFocusProbe(section: .channels)
        probe.restoring = false
        probe.searchPresented = false
        probe.model.query = "Channel 2"
        let window = makeWindow(NativeGuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        let root = try XCTUnwrap(window.rootViewController)
        XCTAssertNil(findSearch(in: root))
        probe.searchPresented = true
        let controller = try await waitForSearch(in: window)
        XCTAssertEqual(controller.searchBar.text, "Channel 2")
        XCTAssertEqual(probe.model.query, "Channel 2")
        XCTAssertFalse(probe.searchClosed)
    }

    func testNativeSearchUsesTheFullScreenAndItsGuideReachesBottomAndTrailingEdges() async throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let probe = try GuideFocusProbe(section: .channels)
            probe.restoring = false
            let window = makeWindow(NativeGuideFocusHarness(probe: probe, direction: direction))
            defer { window.isHidden = true; window.rootViewController = nil }
            let controller = try await waitForSearch(in: window)
            await waitUntil { probe.resultsFrame != nil }
            XCTAssertEqual(controller.modalPresentationStyle, .custom)
            let presentation = try XCTUnwrap(controller.presentationController)
            XCTAssertFalse(presentation.shouldRemovePresentersView)
            let searchFrame = controller.view.convert(controller.view.bounds, to: window)
            XCTAssertEqual(searchFrame.minX, window.bounds.minX, accuracy: 1)
            XCTAssertEqual(searchFrame.maxX, window.bounds.maxX, accuracy: 1)
            XCTAssertEqual(searchFrame.maxY, window.bounds.maxY, accuracy: 1)
            let frame = try XCTUnwrap(probe.resultsFrame)
            XCTAssertEqual(frame.maxY, window.bounds.maxY, accuracy: 1)
            if direction == .leftToRight {
                XCTAssertEqual(frame.maxX, window.bounds.maxX, accuracy: 1)
            } else {
                XCTAssertEqual(frame.minX, window.bounds.minX, accuracy: 1)
            }
        }
    }

    func testSearchFadeRespectsReducedMotion() {
        let controller = PrototypeSearchController(searchResultsController: UIViewController())
        XCTAssertEqual(controller.fadeDuration, 0.18, accuracy: 0.001)
        controller.reduceMotion = true
        XCTAssertEqual(controller.fadeDuration, 0)
    }

    func testNativeSearchRestoresProgrammeFocusBelowItsKeyboard() async throws {
        try await requireNativeFocus()
        let probe = try GuideFocusProbe(section: .channels)
        probe.restoring = false
        let window = makeWindow(NativeGuideFocusHarness(probe: probe))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(500))
        probe.request += 1
        probe.restoring = true
        await waitForCompletion(probe)
        XCTAssertTrue(probe.completed)
        XCTAssertTrue(probe.hasFocus)
        XCTAssertEqual(probe.selectedRow, probe.origin)
        XCTAssertEqual(probe.focusedProgram?.id, "current")
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(probe.hasFocus)
        XCTAssertEqual(probe.selectedRow, probe.origin)
        XCTAssertEqual(probe.focusedProgram?.id, "current")
    }

    private func requireNativeFocus() async throws {
        let window = makeWindow(Color.black)
        let controller = UIViewController()
        let button = UIButton(type: .system)
        button.setTitle("Focus baseline", for: .normal)
        button.frame = CGRect(x: 100, y: 100, width: 300, height: 100)
        controller.view.addSubview(button)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { window.isHidden = true; window.rootViewController = nil }
        let system = UIFocusSystem.focusSystem(for: button)
        system?.requestFocusUpdate(to: button)
        system?.updateFocusIfNeeded()
        for _ in 0..<10 {
            if button.isFocused { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw XCTSkip(
            "The test host cannot focus a standalone UIKit button; native focus assertions require an app-hosted run. "
                + "Scene state: \(window.windowScene?.activationState.rawValue ?? -99), key window: \(window.isKeyWindow)."
        )
    }

    private func findSearch(in controller: UIViewController) -> UISearchController? {
        if let container = controller as? UISearchContainerViewController { return container.searchController }
        if let search = controller as? UISearchController { return search }
        for child in controller.children {
            if let search = findSearch(in: child) { return search }
        }
        return controller.presentedViewController.flatMap { findSearch(in: $0) }
    }

    private func waitForSearch(in window: UIWindow) async throws -> PrototypeSearchController {
        let root = try XCTUnwrap(window.rootViewController)
        await waitUntil {
            guard let search = self.findSearch(in: root) else { return false }
            return search.searchResultsController?.view.window != nil
                && !search.isBeingPresented
        }
        let controller = try XCTUnwrap(findSearch(in: root) as? PrototypeSearchController)
        XCTAssertNotNil(controller.searchResultsController?.view.window)
        XCTAssertFalse(controller.isBeingPresented)
        return controller
    }

    private func waitUntil(_ predicate: () -> Bool) async {
        for _ in 0..<100 {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func makeWindow<Content: View>(_ content: Content) -> UIWindow {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1_920, height: 1_080))
        window.rootViewController = UIHostingController(rootView: content)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        window.rootViewController?.view.layoutIfNeeded()
        return window
    }

    private func waitForCompletion(_ probe: GuideFocusProbe) async {
        for _ in 0..<100 {
            if probe.completed { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

@MainActor
@Observable
private final class GuideFocusProbe {
    let model: LiveTVPrototypeModel
    let origin: LiveTVGuideRowID
    var selectedID: String? = "24"
    var selectedRow: LiveTVGuideRowID?
    var railActive = true
    var focusedProgram: LiveTVPrototypeProgram?
    var hasFocus = false
    var offset: TimeInterval = 0
    var timelineOffset: CGFloat = 0
    var anchor = Date(timeIntervalSince1970: 1_800_000_000)
    var request = 1
    var restoring = true
    var restoresPlayback = true
    var completed = false
    var disablesGuide = false
    var searchClosed = false
    var searchCloseCount = 0
    var searchPresented = true
    var resultsFrame: CGRect?
    var navigationExcluded = true
    var liveContentAppearances = 0
    var liveContentDisappearances = 0
    var dismissGuide: (() -> Void)?

    init(section: LiveTVGuideSection, channelCount: Int = 30, target: Int = 24) throws {
        let targetID = String(target)
        origin = LiveTVGuideRowID(channelID: targetID, section: section)
        selectedID = targetID
        selectedRow = origin
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        model = LiveTVPrototypeModel(now: now, scenario: .noGuide, channels: (0..<channelCount).map {
            LiveTVPrototypeChannel(
                id: "\($0)", number: $0, name: "Channel \($0)", category: "News",
                symbol: "tv", accent: 0, source: .iptv, tagline: ""
            )
        })
        try model.replacePrograms([
            LiveTVPrototypeProgram(
                id: "current", channelID: targetID, title: "Current programme", subtitle: "",
                start: now.addingTimeInterval(-300), end: now.addingTimeInterval(3_600)
            )
        ])
        model.toggleFavorite(targetID)
        model.tune(targetID)
        model.recordWatched(targetID)
    }
}

private struct GuideFocusHarness: View {
    @Bindable var probe: GuideFocusProbe
    var fixedSize = true
    var searchExit: () -> Void = {}
    @State private var imports = LiveTVPrototypeImportModel()

    var body: some View {
        PrototypeBrowser(
            model: probe.model, imports: imports,
            selectedID: $probe.selectedID, selectedRowID: $probe.selectedRow,
            railActive: $probe.railActive, focusedProgram: $probe.focusedProgram,
            hasFocus: $probe.hasFocus, topRequest: 0, nowRequest: 0,
            guideOffset: $probe.offset, timeAnchor: $probe.anchor, timelineOffset: $probe.timelineOffset,
            restoreFocusRequest: probe.request, isPresented: true,
            isRestoringFocus: probe.restoring, restoresPlaybackFocus: probe.restoresPlayback,
            watchOrigin: probe.origin,
            focusRestored: { request in
                guard request == probe.request else { return }
                probe.restoring = false
                probe.completed = true
            },
            tune: { _ in }, details: { _ in }, openControls: {},
            openSources: {}, openGuideTime: {}, openToolbar: searchExit,
            isLoading: false, loadFailed: false, reload: {}
        )
        .frame(width: fixedSize ? 1_400 : nil, height: fixedSize ? 750 : nil)
        .disabled(probe.disablesGuide)
    }
}

private struct NativeGuideFocusHarness: View {
    @Bindable var probe: GuideFocusProbe
    var direction = LayoutDirection.leftToRight

    var body: some View {
        ZStack {
            if !probe.searchClosed {
                PrototypeNativeSearch(
                    query: Binding(get: { probe.model.query }, set: { probe.model.query = $0 }),
                    restoresGuideFocus: probe.restoring, isPresented: probe.searchPresented,
                    close: { probe.searchClosed = true; probe.searchCloseCount += 1 },
                    editing: { probe.railActive = true }
                ) { close in
                    GuideFocusHarness(probe: probe, fixedSize: false, searchExit: close)
                        .background {
                            NativeSearchViewportProbe { probe.resultsFrame = $0 }
                        }
                        .ignoresSafeArea(.container, edges: [.bottom, .trailing])
                        .environment(\.layoutDirection, direction)
                }
                .ignoresSafeArea()
            }
        }
    }
}

private struct NativeSidebarSearchHarness: View {
    let probe: GuideFocusProbe

    var body: some View {
        TabView {
            Tab("Live TV", systemImage: "tv") {
                LiveTVNavigationContainer {
                    ZStack {
                        Color.black
                        NativeGuideFocusHarness(probe: probe)
                        NativeGuideDismissProbe(probe: probe)
                    }
                    .onAppear { probe.liveContentAppearances += 1 }
                    .onDisappear { probe.liveContentDisappearances += 1 }
                }
            }
            Tab("Settings", systemImage: "gearshape") {
                Text("Settings")
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}

private struct NativeGuideDismissProbe: View {
    let probe: GuideFocusProbe
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .onAppear { probe.dismissGuide = { dismiss() } }
    }
}

private struct NativeSearchViewportProbe: UIViewRepresentable {
    let report: (CGRect) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.report = report
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.report = report
    }

    final class ProbeView: UIView {
        var report: ((CGRect) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            if let window { report?(convert(bounds, to: window)) }
        }
    }
}
#endif
