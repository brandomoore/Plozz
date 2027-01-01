#if DEBUG && os(tvOS)
import CoreGraphics
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV

@MainActor
final class LiveTVGuideRowLayoutTests: XCTestCase {
    override func setUp() { super.setUp(); LiveTVGlassLayout.override = .hd1080 }
    override func tearDown() { LiveTVGlassLayout.override = nil; super.tearDown() }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private var wideRowHeight: CGFloat {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone { return LiveTVLayout.compactRowHeight }
        #endif
        return LiveTVLayout.rowHeight
    }

    private func channel(name: String, logo: String?, source: LiveTVSource = .iptv) -> LiveTVChannel {
        LiveTVChannel(
            id: name, number: 7, name: name, category: "News", symbol: "tv", accent: 0, source: source,
            tagline: "", logoURL: logo.flatMap(URL.init(string:)))
    }

    func testChannelWithOnlyAProviderLogoDrawsItsNameAsText() {
        let provider = channel(name: "AMC", logo: "https://logos.example/amc.png")
        XCTAssertTrue(PrototypeGuidePlateContent.drawsNameAsMark(provider, logoURL: provider.displayedLogoURL))
        XCTAssertTrue(PrototypeGuidePlateContent.drawsNameAsMark(channel(name: "AMC", logo: nil), logoURL: nil))
        XCTAssertFalse(PrototypeGuidePlateContent.drawsNameAsMark(
            channel(name: "Plozz", logo: nil, source: .plozz), logoURL: nil))
        XCTAssertFalse(PrototypeGuidePlateContent.drawsNameAsMark(
            channel(name: "E!", logo: nil), logoURL: URL(string: "https://commons.example/e.svg")))
    }

    func testNameMarkGivesUpTheFourKWordsRoomAndBreaksAfterSlashes() {
        XCTAssertEqual(PrototypeGuidePlateContent.nameMaxWidth(zoneWidth: 150, hasBadge: false, badgeRoom: 46), 142)
        XCTAssertEqual(PrototypeGuidePlateContent.nameMaxWidth(zoneWidth: 150, hasBadge: true, badgeRoom: 46), 96)
        XCTAssertEqual(PrototypeGuidePlateContent.nameMaxWidth(zoneWidth: 10, hasBadge: true, badgeRoom: 46), 1)
        XCTAssertEqual(PrototypeGuidePlateContent.breakableName("FOX/NBC"), "FOX/\u{200B}NBC")
    }

    func testTheChannelPanelShowsTheNumberExceptForEvents() {
        XCTAssertEqual(LiveTVGlassChannelPanelContent.numberText(forChannelNumber: 42, isEvent: false), "42")
        XCTAssertEqual(LiveTVGlassChannelPanelContent.numberText(forChannelNumber: 42, isEvent: true), "")
    }

    func testTheFourKWordHangsOutsideTheNamesTopTrailingCorner() throws {
        final class Frames: @unchecked Sendable { var text = CGRect.zero; var badge = CGRect.zero }
        let frames = Frames()
        func probe(_ frame: @escaping (CGRect) -> Void) -> some View {
            GeometryReader { proxy in Color.clear.onAppear { frame(proxy.frame(in: .global)) } }
        }
        for name in ["AMC", "E!", "BBC CANADA HD (CA)"] {
            let content = PrototypeNameWithBadge(maxWidth: 120, badgeRise: 3) {
                Text(name).font(.system(size: 19, weight: .semibold)).background(probe { frames.text = $0 })
                Color.red.frame(width: 24, height: 14).background(probe { frames.badge = $0 })
            }
            .frame(width: 200, height: 82)
            let host = UIHostingController(rootView: content)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertGreaterThan(frames.text.width, 0, name)
            XCTAssertEqual(frames.badge.minX, frames.text.maxX, accuracy: 0.5, "\(name): the word starts where the text ends")
            XCTAssertEqual(frames.badge.minY, frames.text.minY - 3, accuracy: 0.5, "\(name): the word rises above the text's top edge")
            XCTAssertFalse(frames.badge.intersects(frames.text.insetBy(dx: 0.5, dy: 0.5)), name)
            XCTAssertLessThanOrEqual(frames.text.width, 120.5, name)
        }
    }

    func testRestoredTimelineOffsetRetainsEnoughGuideHours() {
        for width: CGFloat in [320, 1_000] {
            XCTAssertEqual(LiveTVLayout.hoursCoveringTimelineOffset(0, for: width), 6)
            let offset = LiveTVLayout.timelineX(28 * 3_600, for: width)
            let hours = LiveTVLayout.hoursCoveringTimelineOffset(offset, for: width)
            XCTAssertEqual(hours, 30)
            XCTAssertGreaterThanOrEqual(
                LiveTVLayout.maximumTimelineOffset(for: width, span: TimeInterval(hours) * 3_600),
                offset
            )
            XCTAssertEqual(
                LiveTVLayout.hoursCoveringTimelineOffset(
                    LiveTVLayout.timelineX(200 * 3_600, for: width), for: width),
                168
            )
        }
    }

    func testNarrowClippedProgramsDoNotStretchTheChannelRow() {
        let programs = [
            program("leading", from: -1_080, to: 660),
            program("regular", from: 660, to: 2_400),
            program("long", from: 2_400, to: 21_590),
            program("trailing", from: 21_590, to: 22_200)
        ]
        XCTAssertEqual(height(programs: programs), wideRowHeight, accuracy: 0.5)
    }

    func testGuideAndChannelOnlyRowsHaveTheSameHeight() {
        let regular = height(programs: [program("regular", from: 0, to: 21_600)])
        let narrow = height(programs: [program("brief", from: 0, to: 30)])
        let withoutGuide = height(programs: [])
        XCTAssertEqual(regular, wideRowHeight, accuracy: 0.5)
        XCTAssertEqual(narrow, regular, accuracy: 0.5)
        XCTAssertEqual(withoutGuide, regular, accuracy: 0.5)
    }

    func testRowHeightDoesNotDependOnTimestampWrappingOrLongTitles() {
        let longTitle = String(repeating: "A long programme title ", count: 12)
        let programs = [program(longTitle, from: -3_600, to: 60)]
        for locale in ["en_US", "fr_FR", "ar"] {
            XCTAssertEqual(
                height(programs: programs, locale: locale),
                wideRowHeight,
                accuracy: 0.5
            )
        }
    }

    func testAccessibilityTextScalesAllGuideRowsTogether() {
        let regular = height(
            programs: [program("regular", from: 0, to: 21_600)],
            typeSize: .accessibility3
        )
        let narrow = height(
            programs: [program("brief", from: 0, to: 30)],
            typeSize: .accessibility3
        )
        let withoutGuide = height(programs: [], typeSize: .accessibility3)
        XCTAssertGreaterThanOrEqual(regular, LiveTVLayout.rowHeight)
        XCTAssertEqual(narrow, regular, accuracy: 0.5)
        XCTAssertEqual(withoutGuide, regular, accuracy: 0.5)
    }

    #if os(tvOS)
    func testNativeSectionRowMetricsMatchRenderedContentAtEveryTextSize() {
        for width: CGFloat in [320, 1_400] {
            for typeSize in [DynamicTypeSize.large, .accessibility3, .accessibility5] {
                let row = VStack(alignment: .leading, spacing: LiveTVLayout.sectionLabelGap) {
                    LiveTVGuideSectionLabel(section: .channels)
                        .padding(.top, LiveTVLayout.smallGap)
                    GuideRowFixture(programs: [], start: start, width: width)
                }
                .padding(.bottom, LiveTVLayout.rowGap)
                .dynamicTypeSize(typeSize)
                let proposal = CGSize(width: width, height: 10_000)
                let actual = UIHostingController(rootView: row).sizeThatFits(in: proposal)
                let expected = UIHostingController(rootView: NativeGuideMetricsFixture(width: width)
                    .dynamicTypeSize(typeSize)).sizeThatFits(in: proposal)
                XCTAssertEqual(actual.height, expected.height, accuracy: 0.5, "\(width), \(typeSize)")
            }
        }
    }
    #endif

    func testPreviewExtendsToTheScreenEdgeInsteadOfStackingSafeAreaMargins() {
        let layout = LiveTVPreviewLayout(
            size: CGSize(width: 1_740, height: 960),
            safeAreaInsets: EdgeInsets(top: 60, leading: 90, bottom: 60, trailing: 90)
        )
        XCTAssertEqual(layout.bounds, CGRect(x: -90, y: -60, width: 1_920, height: 1_080))
        #if os(tvOS)
        XCTAssertEqual(layout.videoFrame.maxX, layout.bounds.maxX, accuracy: 0.5)
        XCTAssertEqual(layout.videoFrame.minX, layout.bounds.minX, accuracy: 0.5)
        XCTAssertEqual(layout.videoFrame.minY, layout.bounds.minY, accuracy: 0.5)
        XCTAssertEqual(layout.videoFrame.width / layout.videoFrame.height, 16.0 / 9.0, accuracy: 0.001)
        XCTAssertEqual(layout.contentFrame.minX - layout.bounds.minX, 32, accuracy: 0.5)
        XCTAssertEqual(layout.bounds.maxX - layout.contentFrame.maxX, 32, accuracy: 0.5)
        XCTAssertEqual(layout.bounds.maxY - layout.contentFrame.maxY, 20, accuracy: 0.5)
        #else
        XCTAssertEqual(layout.videoFrame.maxX, layout.bounds.maxX - 90, accuracy: 0.5)
        XCTAssertGreaterThan(layout.videoFrame.minX, layout.contentFrame.minX + layout.sidebarWidth)
        XCTAssertEqual(layout.videoFrame.minY, layout.contentFrame.minY + 8, accuracy: 0.5)
        #endif
    }

    func testWiderCategoriesKeepEnoughRoomForTheTVGuide() {
        #if os(tvOS)
        for navigationInset: CGFloat in [0, 112] {
            let layout = LiveTVPreviewLayout(
                size: CGSize(width: 1_740, height: 960),
                safeAreaInsets: EdgeInsets(top: 60, leading: 90, bottom: 60, trailing: 90),
                navigationInset: navigationInset
            )
            XCTAssertEqual(layout.sidebarWidth, 384)
            XCTAssertGreaterThan(layout.guideWidth, 1_200)
        }
        let smaller = LiveTVPreviewLayout(size: CGSize(width: 1_280, height: 1_080))
        XCTAssertEqual(smaller.sidebarWidth, 320)
        XCTAssertGreaterThan(smaller.guideWidth, 850)
        let collapsed = LiveTVPreviewLayout(
            size: CGSize(width: 1_280, height: 1_080), hidesSidebar: true
        )
        XCTAssertEqual(collapsed.availableSidebarWidth, smaller.sidebarWidth)
        XCTAssertEqual(collapsed.sidebarWidth, 0)
        XCTAssertEqual(collapsed.guideWidth, smaller.guideWidth + 320 + LiveTVLayout.sectionGap)
        XCTAssertEqual(smaller.heroWidth, smaller.guideWidth)
        XCTAssertEqual(collapsed.heroWidth, collapsed.guideWidth)
        XCTAssertEqual(collapsed.heroHeight, smaller.heroHeight)
        XCTAssertEqual(collapsed.contentFrame, smaller.contentFrame)
        #else
        XCTAssertEqual(
            LiveTVPreviewLayout(size: CGSize(width: 1_920, height: 1_080)).sidebarWidth, 272
        )
        XCTAssertEqual(
            LiveTVPreviewLayout(size: CGSize(width: 1_920, height: 1_080), hidesSidebar: true).sidebarWidth, 272
        )
        let mobile = LiveTVPreviewLayout(size: CGSize(width: 1_920, height: 1_080))
        XCTAssertEqual(mobile.heroWidth, mobile.contentFrame.width)
        #endif
        XCTAssertEqual(LiveTVPreviewLayout(size: CGSize(width: 390, height: 844)).sidebarWidth, 0)
        XCTAssertEqual(LiveTVPreviewLayout(size: CGSize(width: 844, height: 390)).sidebarWidth, 0)
    }

    func testPreviewFadeFinishesBeforeThePictureAndScreenEdges() {
        for size in [
            CGSize(width: 1_920, height: 1_080),
            CGSize(width: 1_024, height: 768),
            CGSize(width: 390, height: 844),
            CGSize(width: 844, height: 390)
        ] {
            let layout = LiveTVPreviewLayout(size: size)
            let end = layout.bounds.minY + layout.fadeEnd
            XCTAssertGreaterThan(layout.fadeEnd, 0)
            XCTAssertLessThan(end, layout.videoFrame.maxY - 16)
            XCTAssertLessThan(end, layout.bounds.maxY - 16)
        }
    }

    #if os(iOS)
    func testMobileSearchPlaceholderUpdatesWithTheAppLocale() async throws {
        let header = NavigationStack {
            Color.clear.modifier(LiveTVToolbarSearch(
                query: .constant("Arena"), isPresented: .constant(true),
                focusRequest: 0, submit: {}, focusChanged: { _ in }
            ))
        }
        let host = UIHostingController(rootView: header.environment(\.locale, Locale(identifier: "en")))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func searchField(in controller: UIViewController) -> UISearchTextField? {
            controller.navigationItem.searchController?.searchBar.searchTextField
                ?? controller.children.lazy.compactMap { searchField(in: $0) }.first
        }
        func waitForPlaceholder(_ expected: String) async throws -> UISearchTextField {
            for _ in 0..<100 {
                window.layoutIfNeeded()
                if let field = searchField(in: host), field.placeholder == expected { return field }
                try await Task.sleep(for: .milliseconds(20))
            }
            let field = try XCTUnwrap(searchField(in: host))
            XCTAssertEqual(field.placeholder, expected)
            return field
        }
        let field = try await waitForPlaceholder("Search")
        host.rootView = header.environment(\.locale, Locale(identifier: "nl"))
        let translated = try await waitForPlaceholder("Zoeken")
        XCTAssertTrue(translated === field, "Changing language must update the existing native field")
        XCTAssertEqual(translated.text, "Arena")
        host.rootView = header.environment(\.locale, Locale(identifier: "en"))
        let restored = try await waitForPlaceholder("Search")
        XCTAssertTrue(restored === field)
    }
    #endif

    func testGuideReachesTVBottomWithoutMovingSidebarControlsIntoOverscan() {
        let layout = LiveTVPreviewLayout(
            size: CGSize(width: 1_740, height: 960),
            safeAreaInsets: EdgeInsets(top: 60, leading: 90, bottom: 60, trailing: 90)
        )
        #if os(tvOS)
        XCTAssertEqual(layout.contentFrame.maxY + layout.guideBottomExtension, layout.bounds.maxY)
        XCTAssertGreaterThan(layout.guideBottomExtension, 0)
        XCTAssertEqual(LiveTVLayout.guideShape.cornerRadii.bottomLeading, 0)
        XCTAssertEqual(LiveTVLayout.guideShape.cornerRadii.bottomTrailing, 0)
        #else
        XCTAssertEqual(layout.guideBottomExtension, 0)
        XCTAssertLessThan(layout.contentFrame.maxY, layout.bounds.maxY)
        #endif
    }

    func testGuideExtendsToTrailingScreenEdgeExceptBesideTheRail() {
        for searching in [false, true] {
            for navigationInset: CGFloat in [0, 112] {
                let layout = LiveTVPreviewLayout(
                    size: CGSize(width: 1_740, height: 960),
                    safeAreaInsets: EdgeInsets(top: 60, leading: 90, bottom: 60, trailing: 90),
                    navigationInset: navigationInset, isSearching: searching
                )
                #if os(tvOS)
                if navigationInset > 0 {
                    // Beside the (hidden) rail the guide sits on its equal 92 / 80 + cell gap screen edges.
                    XCTAssertEqual(layout.guideTrailingExtension, 0)
                    XCTAssertEqual(layout.contentFrame.maxX, layout.bounds.maxX - 80)
                    XCTAssertEqual(
                        layout.contentFrame.minX - layout.bounds.minX, layout.guideScreenLeading)
                } else {
                    XCTAssertEqual(layout.contentFrame.maxX + layout.guideTrailingExtension, layout.bounds.maxX)
                    XCTAssertEqual(layout.contentFrame.minX - layout.bounds.minX, 32)
                }
                XCTAssertEqual(LiveTVLayout.guideTrailingInset, LiveTVLayout.guideInset)
                XCTAssertEqual(LiveTVLayout.guideShape.cornerRadii.topTrailing, 0)
                #else
                XCTAssertEqual(layout.guideTrailingExtension, 0)
                XCTAssertEqual(LiveTVLayout.guideTrailingInset, LiveTVLayout.guideInset)
                #endif
            }
        }
    }

    func testLogoOnlyStationColumnReservesALargerReadableMarkAndMoreTimelineSpace() {
        let size = UIHostingController(rootView: LiveTVStationMark(channel: LiveTVModel().channels[0]))
            .sizeThatFits(in: CGSize(width: 500, height: 500))
        XCTAssertEqual(size.height, LiveTVLayout.stationSize, accuracy: 0.5)
        XCTAssertEqual(size.width, LiveTVLayout.stationSize * 1.75, accuracy: 0.5)
        #if os(tvOS)
        // The Liquid Glass plate is 204 pt: the number column, then the logo.
        XCTAssertEqual(LiveTVLayout.stationColumnWidth, 204)
        XCTAssertGreaterThan(size.width, 126)
        XCTAssertGreaterThan(size.height, 72)
        XCTAssertLessThan(LiveTVLayout.stationColumnWidth, 280)
        #else
        XCTAssertEqual(LiveTVLayout.stationColumnWidth - size.width, LiveTVLayout.rowInset * 2, accuracy: 0.5)
        #endif
    }

    func testSectionLabelsFitTheStationColumnInBothReadingDirections() {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for section in [LiveTVGuideSection.recent, .favorites, .channels] {
                let label = LiveTVGuideSectionLabel(section: section)
                    .environment(\.layoutDirection, direction)
                    .dynamicTypeSize(.large)
                let size = UIHostingController(rootView: label)
                    .sizeThatFits(in: CGSize(width: LiveTVLayout.stationColumnWidth, height: 60))
                XCTAssertLessThanOrEqual(size.width, LiveTVLayout.stationColumnWidth + 0.5)
                XCTAssertLessThanOrEqual(size.height, 60)
            }
        }
    }

    func testGuideLogoBackingFillsTheFocusBoundsWithoutAnOuterGutter() throws {
        let width = Int(LiveTVLayout.stationColumnWidth)
        let height = Int(LiveTVLayout.rowHeight)
        let mark = LiveTVStationMark(
            channel: LiveTVModel().channels[0],
            plateSize: CGSize(width: width, height: height),
            cornerRadius: LiveTVLayout.rowRadius
        )
        let renderer = ImageRenderer(content: mark)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, width)
        XCTAssertEqual(image.height, height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        for (x, y) in [(width / 2, 1), (width / 2, height - 2), (1, height / 2), (width - 2, height / 2)] {
            XCTAssertGreaterThan(pixels[(y * width + x) * 4 + 3], 250)
        }
    }

    func testGuideLogoBackingMatchesScaledRows() {
        for height in [LiveTVLayout.rowHeight, LiveTVLayout.rowHeight * 2] {
            let mark = LiveTVStationMark(
                channel: LiveTVModel().channels[0],
                plateSize: CGSize(width: LiveTVLayout.stationColumnWidth, height: height),
                cornerRadius: LiveTVLayout.rowRadius
            )
            let size = UIHostingController(rootView: mark).sizeThatFits(in: CGSize(width: 600, height: 600))
            XCTAssertEqual(size.width, LiveTVLayout.stationColumnWidth, accuracy: 0.5)
            XCTAssertEqual(size.height, height, accuracy: 0.5)
        }
    }

    func testLongChannelNamesWithoutListingsStayInsideTheRow() {
        let label = LiveTVGuideGap(
            channelName: String(repeating: "International channel ", count: 12),
            height: LiveTVLayout.rowHeight
        )
        let size = UIHostingController(rootView: label)
            .sizeThatFits(in: CGSize(width: 500, height: 600))
        XCTAssertEqual(size.height, LiveTVLayout.rowHeight, accuracy: 0.5)
        XCTAssertLessThanOrEqual(size.width, 500.5)
    }

    func testTVPreviewRemainsVisibleBehindTheUpperGuide() {
        let layout = LiveTVPreviewLayout(size: CGSize(width: 1_920, height: 1_080))
        let guideTop = layout.contentFrame.minY + layout.heroHeight + LiveTVLayout.sectionGap * 2
            + LiveTVLayout.controlHeight + LiveTVLayout.controlInset * 2
        XCTAssertGreaterThan(
            layout.bounds.minY + layout.fadeEnd,
            guideTop + LiveTVLayout.rowHeight * 2
        )
    }

    func testGuideSurfaceNeverDisappearsBehindTheTimeHeader() throws {
        let samples = try alphaSamples(
            LiveTVGuideSurface()
                .environment(\.gradientBackgroundsEnabled, false)
                .environment(\.plozzReduceTransparency, false)
                .environment(\.themePalette, ThemePalette.dark),
            size: CGSize(width: 600, height: 400),
            points: [(300, 0), (300, 1), (300, 40), (300, 200), (300, 398)]
        )
        XCTAssertEqual(LiveTVLayout.minimumGuideOpacity, 0.05)
        #if os(tvOS)
        // The Liquid Glass guide is flat on the app background.
        XCTAssertTrue(samples.allSatisfy { $0 == 0 })
        #else
        XCTAssertTrue(samples.allSatisfy { $0 >= 12 })
        XCTAssertLessThan(try XCTUnwrap(samples.first), 25)
        #endif
    }

    func testGradientGuideAvoidsASecondPageWashButPreservesSolidAccessibilitySurface() throws {
        for reduced in [false, true] {
            let samples = try alphaSamples(
                LiveTVGuideSurface()
                    .environment(\.gradientBackgroundsEnabled, true)
                    .environment(\.plozzReduceTransparency, reduced)
                    .environment(\.themePalette, ThemePalette.dark),
                size: CGSize(width: 600, height: 400), points: [(300, 40), (300, 200)]
            )
            XCTAssertTrue(samples.allSatisfy { reduced ? $0 == 255 : $0 == 0 })
        }
    }

    func testNowMarkerIsACompactPointerWithoutALineThroughTheRows() throws {
        let samples = try alphaSamples(
            LiveTVNowMarker(start: start, now: start.addingTimeInterval(1_800), timelineOffset: 50, timelineWidth: 600)
                .frame(maxHeight: .infinity, alignment: .top),
            size: CGSize(width: 600, height: 400),
            points: [(99, 4), (99, 43), (99, 60), (99, 199), (99, 398)]
        )
        XCTAssertGreaterThan(try XCTUnwrap(samples.first), 190)
        XCTAssertTrue(samples.dropFirst().allSatisfy { $0 == 0 })
        XCTAssertLessThan(LiveTVNowMarker.size.height, LiveTVLayout.gap)
    }

    func testBrowserNowMarkerSitsBelowTheRulerWithOrWithoutListings() throws {
        let channel = LiveTVChannel(
            id: "station", number: 1, name: "Test station", category: "News",
            symbol: "tv", accent: 0, source: .iptv, tagline: ""
        )
        for programs in [[], [program("Test program", from: 0, to: 3_600)]] {
            let model = LiveTVModel(now: start.addingTimeInterval(1_800), channels: [channel])
            try model.replacePrograms(programs)
            let browser = LiveTVBrowser(
                model: model, imports: LiveTVImportModel(configuration: .init(playlists: [])),
                selection: LiveTVGuideHeroSelection(),
                railActive: .constant(false), hasFocus: .constant(false),
                topRequest: 0, nowRequest: 0, guideOffset: .constant(0), timeAnchor: .constant(start),
                timelineOffset: .constant(0), restoreFocusRequest: 0, isPresented: true,
                isRestoringFocus: false, restoresPlaybackFocus: false, watchOrigin: nil,
                focusRestored: { _ in }, tune: { _ in }, details: { _ in },
                openControls: {}, openSources: {}, openGuideTime: {}, openToolbar: {},
                isLoading: false, loadFailed: false, reload: {}
            )
            .environment(\.plozzReduceTransparency, false)
            .environment(\.themePalette, ThemePalette.dark)
            let innerWidth: CGFloat = 1_000 - LiveTVLayout.guideInset - LiveTVLayout.guideTrailingInset
            let x = Int(LiveTVLayout.guideInset + LiveTVLayout.stationWidth(for: innerWidth)
                + LiveTVLayout.columnGap + LiveTVLayout.timelineWidth(for: innerWidth) / 4)
            let top = Int(LiveTVLayout.guideInset)
            let samples = try alphaSamples(
                browser, size: CGSize(width: 1_000, height: 400),
                points: [(x, top + 2), (x, top + 40),
                         (x, top + 44 + Int(LiveTVLayout.gap - LiveTVNowMarker.size.height) + 4)]
            )
            #if !os(tvOS)
            // tvOS draws the ruler in UIKit (`PrototypeGuideRulerView`), which `ImageRenderer` shows as an opaque
            // placeholder; its own transparency is covered by `PrototypeGuideRulerViewTests`.
            XCTAssertTrue(samples.prefix(2).allSatisfy { $0 < 80 }, "\(samples)")
            #endif
            XCTAssertGreaterThan(try XCTUnwrap(samples.last), 190, "\(samples), listings: \(programs.count)")
        }
    }

    func testNowMarkerFollowsClockAndHorizontalOffsetWithoutClampingOffscreenTime() throws {
        for (nowOffset, scrollOffset, visibleX) in [
            (1_800.0, 0.0, 150.0),
            (3_600.0, 0.0, 300.0),
            (3_600.0, 150.0, 150.0),
            (-1.0, 0.0, -1.0),
            (7_201.0, 0.0, -1.0),
            (1_800.0, 200.0, -1.0)
        ] {
            let samples = try alphaSamples(
                LiveTVNowMarker(
                    start: start, now: start.addingTimeInterval(nowOffset), timelineOffset: scrollOffset, timelineWidth: 600
                ),
                size: CGSize(width: 600, height: LiveTVNowMarker.size.height),
                points: [(0, 4), (150, 4), (300, 4), (599, 4)]
            )
            XCTAssertEqual(
                samples.map { $0 > 190 }, [0.0, 150.0, 300.0, 599.0].map { $0 == visibleX },
                "time: \(nowOffset), scroll: \(scrollOffset), alpha: \(samples)"
            )
        }
    }

    func testNowMarkerUsesTheRowsTimeScaleDuringRulerResize() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let samples = try alphaSamples(
                LiveTVNowMarker(
                    start: start, now: start.addingTimeInterval(1_800), timelineOffset: 50, timelineWidth: 1_000
                )
                .environment(\.layoutDirection, direction),
                size: CGSize(width: 600, height: LiveTVNowMarker.size.height),
                points: [100, 200].map { (direction == .leftToRight ? $0 : 599 - $0, 4) }
            )
            XCTAssertEqual(samples.map { $0 > 190 }, [false, true], "\(direction): \(samples)")
        }
    }

    // The tvOS Liquid Glass guide has no always-on elapsed fill: only the focused
    // on-now cell shows progress (PrototypeGuideGlassTests).
    #if !os(tvOS)
    func testNoGuideRowFillTracksVisibleTimeAndClampsInBothDirections() throws {
        let width: CGFloat = 1_000
        let timelineWidth = LiveTVLayout.timelineWidth(for: width)
        let timelineOrigin = width - timelineWidth
        let positions = [80.0, timelineWidth / 2, timelineWidth - 80]
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for nowOffset: TimeInterval in [-3_600, 1_800, 36_000] {
                for offset: CGFloat in [0, 120] {
                    let fillEnd = timelineWidth * nowOffset / 7_200 - offset
                    let samples = try alphaSamples(
                        GuideRowFixture(
                            programs: [], start: start, nowOffset: nowOffset,
                            width: width, timelineOffset: offset
                        )
                        .environment(\.layoutDirection, direction)
                        .environment(\.themePalette, ThemePalette.dark),
                        size: CGSize(width: width, height: wideRowHeight),
                        points: positions.map { x in
                            let logicalX = timelineOrigin + x
                            return (
                                Int(direction == .leftToRight ? logicalX : width - logicalX - 1),
                                Int(wideRowHeight - 20)
                            )
                        }
                    )
                    XCTAssertEqual(
                        samples.map { $0 > 0 }, positions.map { $0 < fillEnd },
                        "\(direction), time: \(nowOffset), scroll: \(offset), alpha: \(samples)"
                    )
                    XCTAssertTrue(samples.allSatisfy { $0 < 30 })
                }
            }
        }
    }

    #if !SWIFT_PACKAGE
    func testNoGuideAndMissingListingFillEndsAtTheCurrentTime() async throws {
        let width: CGFloat = 1_000
        let size = CGSize(width: width, height: wideRowHeight)
        let timelineWidth = LiveTVLayout.timelineWidth(for: width)
        let lineX = width - timelineWidth + timelineWidth / 4
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let container = UIViewController()
        window.frame = CGRect(origin: .zero, size: size)
        container.view.backgroundColor = .black
        window.rootViewController = container
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        func samples(_ programs: [LiveTVProgram], at offset: TimeInterval) async throws -> [UInt8] {
            let host = UIHostingController(rootView:
                GuideRowFixture(programs: programs, start: start, nowOffset: offset, width: width)
                    .environment(\.plozzCardFocusStyle, .system)
                    .environment(\.themePalette, ThemePalette.dark)
                    .frame(width: size.width, height: size.height)
            )
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            container.addChild(host)
            host.view.frame = CGRect(origin: .zero, size: size)
            container.view.addSubview(host.view)
            host.didMove(toParent: container)
            defer {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            try await waitForHostedLayout(window)
            let format = UIGraphicsImageRendererFormat()
            format.scale = window.traitCollection.displayScale
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                host.view.layer.render(in: context.cgContext)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Guide \(programs.count) at \(offset)"
            add(attachment)
            let bitmap = try XCTUnwrap(image.cgImage)
            let pixels = try rgbaPixels(bitmap)
            return [-4, 4].map { delta in
                let x = Int((lineX + CGFloat(delta)) * image.scale)
                let y = Int((size.height - 20) * image.scale)
                return pixels[(y * bitmap.width + x) * 4 + 3]
            }
        }
        for programs in [[], [program("Later", from: 3_600, to: 21_600)]] {
            let empty = try await samples(programs, at: 0)
            let current = try await samples(programs, at: 1_800)
            XCTAssertGreaterThan(current[0], empty[0], "Missing elapsed fill, listings: \(programs.count)")
            XCTAssertEqual(current[1], empty[1], "Fill extends past now, listings: \(programs.count)")
        }
    }
    #endif

    func testCompactChannelOnlyRowsDoNotInventProgressWithoutATimeRuler() throws {
        let samples = try alphaSamples(
            GuideRowFixture(programs: [], start: start, nowOffset: 1_800, width: 600)
                .environment(\.themePalette, ThemePalette.dark),
            size: CGSize(width: 600, height: LiveTVLayout.rowHeight + LiveTVLayout.gap),
            points: [(400, Int(LiveTVLayout.rowHeight - 20))]
        )
        XCTAssertEqual(samples, [0])
    }
    #endif

    func testElapsedProgramFillHasASubtleLeadingEdgeAndClampsToTheCell() throws {
        for (elapsed, expected) in [
            (-40.0, [false, false, false]),
            (80.0, [true, false, false]),
            (400.0, [true, true, true])
        ] {
            let samples = try alphaSamples(
                LiveTVElapsedProgramFill(elapsedWidth: elapsed)
                    .environment(\.themePalette, ThemePalette.dark),
                size: CGSize(width: 200, height: 100),
                points: [(40, 50), (100, 50), (180, 50)]
            )
            XCTAssertEqual(samples.map { $0 > 0 }, expected)
            XCTAssertTrue(samples.allSatisfy { $0 < 30 })
        }
    }

    func testElapsedFillAndNowMarkerFollowRightToLeftTimeDirection() throws {
        let fill = try alphaSamples(
            LiveTVElapsedProgramFill(elapsedWidth: 80)
                .environment(\.layoutDirection, .rightToLeft),
            size: CGSize(width: 200, height: 100),
            points: [(40, 50), (100, 50), (180, 50)]
        )
        XCTAssertEqual(fill.map { $0 > 0 }, [false, false, true])
        let marker = try alphaSamples(
            LiveTVNowMarker(start: start, now: start.addingTimeInterval(1_800), timelineOffset: 50, timelineWidth: 600)
                .environment(\.layoutDirection, .rightToLeft)
                .frame(maxHeight: .infinity, alignment: .top),
            size: CGSize(width: 600, height: 400),
            points: [(99, 4), (499, 4), (499, 60)]
        )
        XCTAssertEqual(marker.map { $0 > 0 }, [false, true, false])
    }

    func testFocusedProgressDimsOnlyTheRemainingTimeInBothDirections() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for (elapsed, expected) in [
                (-40.0, [false, false, false]),
                (80.0, [false, true, true]),
                (400.0, [false, false, false])
            ] {
                let samples = try alphaSamples(
                    LiveTVProgramProgressShading(elapsedWidth: elapsed, dimsRemaining: true)
                        .environment(\.layoutDirection, direction),
                    size: CGSize(width: 200, height: 100),
                    points: [(40, 50), (100, 50), (180, 50)]
                )
                XCTAssertEqual(samples.map { $0 > 0 },
                               direction == .leftToRight ? expected : Array(expected.reversed()))
                XCTAssertTrue(samples.filter { $0 > 0 }.allSatisfy { $0 >= 50 && $0 <= 60 })
            }
        }
    }

    func testAlphaSamplerReadsTopToBottomScreenCoordinates() throws {
        let samples = try alphaSamples(
            VStack(spacing: 0) {
                Color.black.opacity(0.2)
                Color.black.opacity(0.8)
            },
            size: CGSize(width: 100, height: 100),
            points: [(50, 10), (50, 90)]
        )
        XCTAssertEqual(Double(samples[0]), 51, accuracy: 1)
        XCTAssertEqual(Double(samples[1]), 204, accuracy: 1)
    }

    private func alphaSamples<V: View>(
        _ view: V, size: CGSize, points: [(Int, Int)]
    ) throws -> [UInt8] {
        let width = Int(size.width)
        let height = Int(size.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            var didRender = false
            UITraitCollection(accessibilityContrast: .normal).performAsCurrent {
                let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
                renderer.render(rasterizationScale: 1) { renderedSize, draw in
                    XCTAssertEqual(renderedSize, size)
                    draw(context)
                    didRender = true
                }
            }
            XCTAssertTrue(didRender)
        }
        return points.map { x, y in pixels[(y * width + x) * 4 + 3] }
    }

    func testScrollFadesRampOnlyWhereContentExtendsPastTheViewport() {
        let atStart = LiveTVScrollFade(before: 0, after: 2_000)
        XCTAssertEqual(atStart.leading, 0)
        XCTAssertEqual(atStart.trailing, 1)
        let halfway = LiveTVScrollFade(before: 12, after: 12, distance: 24)
        XCTAssertEqual(halfway.leading, 0.5)
        XCTAssertEqual(halfway.trailing, 0.5)
        let atEnd = LiveTVScrollFade(before: 2_000, after: 0)
        XCTAssertEqual(atEnd.leading, 1)
        XCTAssertEqual(atEnd.trailing, 0)
        let fitting = LiveTVScrollFade(before: -10, after: -40)
        XCTAssertEqual(fitting.leading, 0)
        XCTAssertEqual(fitting.trailing, 0)
    }

    func testProgrammeSurfacesMatchTheFullStationPlateHeight() {
        for rowHeight in [wideRowHeight, wideRowHeight * 2] {
            let cellHeight = LiveTVLayout.programHeight(in: rowHeight)
            XCTAssertEqual(cellHeight, rowHeight)
            for selected in [false, true] {
                let button = Button {} label: {
                    LiveTVProgramLabel(program: program("Current show", from: 0, to: 3_600), now: start)
                        .frame(width: 400, height: cellHeight, alignment: .leading)
                }
                .buttonStyle(LiveTVButtonStyle(selected: selected, padded: false, surface: .program))
                let size = UIHostingController(rootView: button)
                    .sizeThatFits(in: CGSize(width: 600, height: 600))
                XCTAssertEqual(size.height, rowHeight, accuracy: 0.5)
            }
        }
        XCTAssertEqual(LiveTVLayout.programInset, 0)
        XCTAssertEqual(LiveTVLayout.programRadius, LiveTVLayout.rowRadius)
        #if os(tvOS)
        XCTAssertEqual(LiveTVLayout.rowGap, 10)
        #else
        XCTAssertGreaterThanOrEqual(LiveTVLayout.rowGap, 16)
        #endif
    }

    func testNavigationRailInsetsContentWithoutShrinkingVideo() {
        let size = CGSize(width: 1_740, height: 960)
        let insets = EdgeInsets(top: 60, leading: 90, bottom: 60, trailing: 90)
        let plain = LiveTVPreviewLayout(size: size, safeAreaInsets: insets)
        let rail = LiveTVPreviewLayout(size: size, safeAreaInsets: insets, navigationInset: 112)
        XCTAssertEqual(rail.bounds, plain.bounds)
        #if os(tvOS)
        XCTAssertEqual(rail.contentFrame.minX - rail.bounds.minX, rail.guideScreenLeading, accuracy: 0.5)
        #else
        XCTAssertEqual(rail.videoFrame, plain.videoFrame.divided(atDistance: 112, from: .minXEdge).remainder)
        XCTAssertEqual(rail.contentFrame.minX - plain.contentFrame.minX, 112, accuracy: 0.5)
        #endif
        #if os(tvOS)
        XCTAssertEqual(rail.contentFrame.maxX, rail.bounds.maxX - 80, accuracy: 0.5)
        #else
        XCTAssertEqual(rail.contentFrame.maxX, plain.contentFrame.maxX, accuracy: 0.5)
        #endif
    }

    func testExtraLeadingClearanceOnlyAppliesToVisiblePinnedNavigation() {
        #if os(tvOS)
        for safeLeading: CGFloat in [0, 90] {
            let insets = EdgeInsets(top: 60, leading: safeLeading, bottom: 60, trailing: safeLeading)
            let normal = LiveTVPreviewLayout(size: CGSize(width: 1_740, height: 960), safeAreaInsets: insets)
            let pinned = LiveTVPreviewLayout(
                size: CGSize(width: 1_740, height: 960), safeAreaInsets: insets, navigationInset: 64
            )
            let hiddenForSearch = LiveTVPreviewLayout(
                size: CGSize(width: 1_740, height: 960), safeAreaInsets: insets, isSearching: true
            )
            XCTAssertEqual(normal.contentFrame.minX - normal.bounds.minX, 32)
            // Live TV hides the collapsed rail: the guide keeps equal screen margins instead of clearing it.
            XCTAssertEqual(pinned.guideScreenLeading, pinned.glass.trailingInset + pinned.glass.cellGap)
            XCTAssertEqual(pinned.contentFrame.minX - pinned.bounds.minX, pinned.guideScreenLeading)
            XCTAssertEqual(pinned.contentFrame.maxX, pinned.bounds.maxX - 80)
            XCTAssertEqual(pinned.videoFrame, normal.videoFrame)
            XCTAssertEqual(hiddenForSearch.contentFrame, normal.contentFrame)
        }
        #endif
    }

    func testNativeNavigationAddsSixteenPointsAboveBrowsingWithoutMovingVideo() {
        for safeTop: CGFloat in [0, 60, 120] {
            let insets = EdgeInsets(top: safeTop, leading: 80, bottom: 60, trailing: 80)
            let plain = LiveTVPreviewLayout(size: CGSize(width: 1_760, height: 900), safeAreaInsets: insets)
            let native = LiveTVPreviewLayout(
                size: CGSize(width: 1_760, height: 900), safeAreaInsets: insets, nativeNavigation: true
            )
            #if os(tvOS)
            XCTAssertEqual(native.contentFrame.minY - plain.contentFrame.minY, 16)
            XCTAssertEqual(plain.contentFrame.height - native.contentFrame.height, 16)
            #else
            XCTAssertEqual(native.contentFrame, plain.contentFrame)
            #endif
            XCTAssertEqual(native.contentFrame.maxY, plain.contentFrame.maxY)
            XCTAssertEqual(native.contentFrame.minX, plain.contentFrame.minX)
            XCTAssertEqual(native.contentFrame.width, plain.contentFrame.width)
            XCTAssertEqual(native.bounds, plain.bounds)
            XCTAssertEqual(native.videoFrame, plain.videoFrame)
        }
    }

    func testTVLayoutLeavesRoomForSevenCompactRows() {
        #if os(tvOS)
        let layout = LiveTVPreviewLayout(
            size: CGSize(width: 1_740, height: 960),
            safeAreaInsets: EdgeInsets(top: 60, leading: 90, bottom: 60, trailing: 90)
        )
        let toolbarAndRuler: CGFloat = 44
        let spacing = LiveTVLayout.sectionGap + LiveTVLayout.guideInset * 2
            + LiveTVLayout.gap + LiveTVLayout.smallGap * 2
        let listHeight = layout.contentFrame.height - layout.heroHeight - toolbarAndRuler - spacing
        let visibleRows = listHeight / (LiveTVLayout.rowHeight + LiveTVLayout.rowGap)
        XCTAssertGreaterThanOrEqual(visibleRows, 4)
        XCTAssertEqual(LiveTVLayout.rowHeight, 82)
        #endif
    }

    func testWideGuideReservesSpaceForPinnedControlsWithoutShrinkingVideo() {
        #if os(tvOS)
        // The glass hero is as tall as it takes to put the guide at y 358, so a canvas
        // smaller than an Apple TV's has no room for the sidebar.
        let sizes = [CGSize(width: 1_920, height: 1_080)]
        #else
        let sizes = [CGSize(width: 1_920, height: 1_080), CGSize(width: 1_024, height: 768)]
        #endif
        for size in sizes {
            let layout = LiveTVPreviewLayout(size: size)
            XCTAssertGreaterThan(layout.sidebarWidth, 0)
            XCTAssertEqual(
                layout.sidebarWidth + LiveTVLayout.sectionGap + layout.guideWidth,
                layout.contentFrame.width, accuracy: 0.01
            )
            XCTAssertGreaterThanOrEqual(layout.guideWidth - LiveTVLayout.guideInset * 2, 650)
            #if os(tvOS)
            XCTAssertEqual(layout.videoFrame.width, layout.bounds.width)
            #else
            XCTAssertLessThan(layout.videoFrame.width, layout.bounds.width)
            XCTAssertGreaterThan(layout.videoFrame.minX, layout.contentFrame.minX + layout.sidebarWidth)
            XCTAssertEqual(layout.videoFrame.maxX, layout.bounds.maxX)
            #endif
        }
    }

    func testCompactOrShortWindowsKeepPinnedHorizontalControls() {
        for size in [
            CGSize(width: 390, height: 844),
            CGSize(width: 700, height: 750),
            CGSize(width: 1_024, height: 500)
        ] {
            let layout = LiveTVPreviewLayout(size: size)
            XCTAssertEqual(layout.sidebarWidth, 0)
            XCTAssertEqual(layout.guideWidth, layout.contentFrame.width)
        }
    }

    func testSearchTransformationKeepsVideoAnchoredAndGivesTheGuideMoreRoom() {
        for size in [CGSize(width: 1_920, height: 1_080), CGSize(width: 1_024, height: 768), CGSize(width: 390, height: 844)] {
            let browsing = LiveTVPreviewLayout(size: size)
            let searching = LiveTVPreviewLayout(size: size, isSearching: true)
            XCTAssertEqual(searching.videoFrame, browsing.videoFrame)
            XCTAssertEqual(searching.contentFrame, browsing.contentFrame)
            XCTAssertEqual(searching.fadeEnd, browsing.fadeEnd)
            XCTAssertLessThanOrEqual(searching.heroHeight, browsing.heroHeight)
            #if os(tvOS)
            XCTAssertGreaterThan(searching.heroHeight, 0)
            #else
            XCTAssertEqual(searching.heroHeight, 0)
            XCTAssertEqual(searching.heroArtworkSize, .zero)
            XCTAssertEqual(searching.sectionGap, LiveTVLayout.smallGap)
            XCTAssertEqual(searching.sidebarWidth, 0)
            XCTAssertEqual(searching.guideWidth, searching.contentFrame.width)
            #endif
        }
    }

    func testSidebarFitsWithLongAndScrollableCategoryLists() {
        let widths: [CGFloat] = [224, 272]
        for width in widths {
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                let fixture = SidebarFixture()
                    .environment(\.layoutDirection, direction)
                    .dynamicTypeSize(.large)
                let size = UIHostingController(rootView: fixture)
                    .sizeThatFits(in: CGSize(width: width, height: 600))
                XCTAssertLessThanOrEqual(size.width, width + 0.5)
                XCTAssertLessThanOrEqual(size.height, 600.5)
                XCTAssertGreaterThan(size.height, 400)
            }
        }
    }

    func testGuideCornersMatchTheRowAndPlatformDensity() {
        XCTAssertEqual(LiveTVLayout.guideRadius, LiveTVLayout.rowRadius + LiveTVLayout.guideInset)
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom != .phone {
            XCTAssertEqual(LiveTVLayout.rowRadius, LiveTVLayout.logoRadius + LiveTVLayout.rowInset)
        }
        #elseif os(tvOS)
        XCTAssertEqual(LiveTVLayout.rowRadius, 24)
        XCTAssertEqual(LiveTVLayout.rowHeight, 82)
        #else
        XCTAssertEqual(LiveTVLayout.rowRadius, PlozzTheme.Metrics.Radius.content)
        #endif
        #if os(iOS)
        XCTAssertEqual(LiveTVLayout.rowHeight, LiveTVLayout.stationSize + LiveTVLayout.rowInset * 2)
        #endif
        XCTAssertEqual(LiveTVLayout.stationArtworkInset, LiveTVLayout.guideInset + 8)
        XCTAssertEqual(
            LiveTVLayout.controlGroupRadius,
            LiveTVLayout.controlRadius + LiveTVLayout.controlInset
        )
    }

    func testStationAndTimelineAlwaysShareTheSameAvailableWidth() {
        let widths: [CGFloat] = [650, 700, 1_100, 1_400, 1_832]
        for width in widths {
            XCTAssertEqual(
                LiveTVLayout.stationWidth(for: width)
                    + LiveTVLayout.columnGap + LiveTVLayout.timelineWidth(for: width),
                width, accuracy: 0.01
            )
        }
    }

    func testControlGroupFitsCompactAndWideLayoutsWithLongFilters() {
        let widths: [CGFloat] = [320, 390, 700, 1_440]
        for width in widths {
            let fixture = ToolbarFixture(compact: width < 650)
                .dynamicTypeSize(.large)
            let size = UIHostingController(rootView: fixture)
                .sizeThatFits(in: CGSize(width: width, height: 300))
            #if os(tvOS)
            if width < 650 || width >= 1_400 {
                XCTAssertLessThanOrEqual(size.width, width + 0.5)
            }
            #else
            XCTAssertLessThanOrEqual(size.width, width + 0.5)
            #endif
            XCTAssertGreaterThanOrEqual(size.height, LiveTVBrowseToolbar.controlHeight)
        }
    }

    func testCompactAndAccessibilityLayoutsKeepTheGuideInBounds() {
        for size in [CGSize(width: 390, height: 750), CGSize(width: 700, height: 500)] {
            let layout = LiveTVPreviewLayout(size: size, largeText: true)
            XCTAssertGreaterThan(layout.contentFrame.width, 0)
            XCTAssertGreaterThan(layout.contentFrame.height - layout.heroHeight, 200)
            XCTAssertLessThanOrEqual(layout.metadataWidth, layout.contentFrame.width)
            XCTAssertLessThanOrEqual(layout.contentFrame.maxY, layout.bounds.maxY)
        }
    }

    func testFocusedLogoHasContrastingEdgesOnBothWhiteAndBlackWithoutAGutter() throws {
        let width = Int(LiveTVLayout.stationColumnWidth)
        let height = Int(LiveTVLayout.rowHeight)
        for background in [Color.white, .black] {
            for lineWidth: CGFloat in [3.5, 4] {
                let shape = RoundedRectangle(cornerRadius: LiveTVLayout.rowRadius, style: .continuous)
                let renderer = ImageRenderer(content:
                    shape.fill(background)
                        .overlay { LiveTVFocusOutline(cornerRadius: LiveTVLayout.rowRadius, lineWidth: lineWidth) }
                        .frame(width: CGFloat(width), height: CGFloat(height))
                )
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(image.width, width)
                XCTAssertEqual(image.height, height)
                let pixels = try rgbaPixels(image)
                let outer = (height / 2 * width + 1) * 4
                let inner = (height / 2 * width + 5) * 4
                for component in 0..<3 {
                    XCTAssertGreaterThan(pixels[outer + component], 240)
                    XCTAssertLessThan(pixels[inner + component], 40)
                }
                XCTAssertEqual(pixels[outer + 3], 255)
                XCTAssertEqual(pixels[inner + 3], 255)
            }
        }
    }

    private func rgbaPixels(_ image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    func testEnlargedLogoKeepsItsFixedSlotWithMissingArtwork() {
        let channel = LiveTVChannel(
            id: "missing-logo", number: 1, name: "Test station",
            category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: ""
        )
        let size = UIHostingController(rootView: LiveTVStationMark(channel: channel, size: 64))
            .sizeThatFits(in: CGSize(width: 400, height: 400))
        XCTAssertEqual(size.width, 112, accuracy: 0.5)
        XCTAssertEqual(size.height, 64, accuracy: 0.5)
    }

    private func program(
        _ title: String,
        from: TimeInterval,
        to: TimeInterval
    ) -> LiveTVProgram {
        LiveTVProgram(
            id: title, channelID: "station", title: title, subtitle: "",
            start: start.addingTimeInterval(from), end: start.addingTimeInterval(to)
        )
    }

    private func height(
        programs: [LiveTVProgram],
        locale: String = "en_US",
        typeSize: DynamicTypeSize = .large
    ) -> CGFloat {
        let view = GuideRowFixture(programs: programs, start: start)
            .environment(\.locale, Locale(identifier: locale))
            .dynamicTypeSize(typeSize)
        return UIHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: 1_400, height: 1_000))
            .height
    }
}

#if os(tvOS)
private struct NativeGuideMetricsFixture: View {
    let width: CGFloat
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight = LiveTVLayout.rowHeight
    @ScaledMetric(relativeTo: .caption) private var sectionFontSize = LiveTVLayout.sectionFontSize

    var body: some View {
        Color.clear.frame(height:
            LiveTVLayout.rowHeight(for: width, scaledHeight: rowHeight) + LiveTVLayout.rowGap
                + LiveTVLayout.guideSectionLabelHeight(fontSize: sectionFontSize)
                + LiveTVLayout.smallGap + LiveTVLayout.sectionLabelGap)
    }
}
#endif

private struct GuideRowFixture: View {
    let programs: [LiveTVProgram]
    let start: Date
    var nowOffset: TimeInterval = 2_500
    var width: CGFloat = 1_400
    var timelineOffset: CGFloat = 0
    var usesHostedTimeline = false
    #if os(tvOS)
    @State private var scroll = LiveTVGuideScrollController()
    #endif
    @FocusState private var focus: LiveTVBrowseFocus?

    private let channel = LiveTVChannel(
        id: "station", number: 28, name: "Test station", category: "Kids",
        symbol: "tv", accent: 0, source: .iptv, tagline: ""
    )

    private var row: LiveTVGuideRow {
        LiveTVGuideRow(
            channel: channel, programs: programs, start: start,
            now: start.addingTimeInterval(nowOffset), width: width,
            timeline: LiveTVTimelineScroll(offset: timelineOffset), focus: $focus, railActive: false,
            returnTarget: nil, favorite: false, playing: false,
            toggleFavorite: {}, tune: {}, details: { _ in },
            controls: {}, top: {}, goToNow: {}
        )
    }

    var body: some View {
        #if os(tvOS)
        if usesHostedTimeline {
            LiveTVNativeGuideList(
                rows: [.init(channelID: channel.id)], scrollController: scroll,
                scrolled: { _, _ in }, revision: { _ in 0 },
                timelineWidth: LiveTVLayout.timelineContentWidth(for: width),
                pinnedWidth: LiveTVLayout.stationWidth(for: width) + LiveTVLayout.columnGap,
                initialTimelineOffset: timelineOffset
            ) { _ in
                row.inPlane(.stationary).frame(maxHeight: .infinity, alignment: .top)
            } scrollingContent: { _ in
                row.inPlane(.programmes).frame(maxHeight: .infinity, alignment: .top)
            }
        } else if programs.isEmpty {
            row.inPlane(.stationary)
        } else {
            row.inPlane(.programmes)
        }
        #else
        row
        #endif
    }
}

private struct ToolbarFixture: View {
    let compact: Bool
    @State private var active = false
    private let model: LiveTVModel = {
        let model = LiveTVModel(now: Date(), scenario: .noGuide, channels: [])
        model.category = "Documentaries and international entertainment"
        return model
    }()

    var body: some View {
        LiveTVBrowseToolbar(
            model: model, active: $active, focusRequest: 0, compact: compact,
            search: {}, filters: {}
        )
    }
}

private struct SidebarFixture: View {
    @State private var active = false
    private let model = LiveTVModel(
        now: Date(), scenario: .noGuide,
        channels: (1 ... 30).map { number in
            LiveTVChannel(
                id: "sidebar-\(number)", number: number, name: "Channel \(number)",
                category: "Documentaries and entertainment \(number)",
                symbol: "tv", accent: 0, source: .iptv, tagline: ""
            )
        }
    )

    var body: some View {
        LiveTVBrowseSidebar(
            model: model, configuration: .empty, active: $active,
            lastFocusedControl: .constant(nil), focusRequest: 0,
            search: {}, enterGuide: {}, selectSource: { _ in }, addSource: {}
        )
    }
}
#endif
