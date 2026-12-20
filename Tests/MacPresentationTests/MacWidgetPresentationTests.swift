@testable import CoreModels
import SwiftUI
import WidgetKit
import XCTest

typealias HomeWidgetCard = CoreModels.HomeWidgetCard
typealias HomeWidgetSnapshot = CoreModels.HomeWidgetSnapshot
typealias HomeWidgetStore = CoreModels.HomeWidgetStore

@MainActor
final class MacWidgetPresentationTests: XCTestCase {
    func testMacWidgetGroupsKeepReleasePreviewAndIPadViewersSeparate() {
        let app = "com.thatcube.Plozz"
        let preview = app + ".Mac"
        let direct = app + ".Direct"
        let directGroup = "ABCDE12345." + direct
        let releaseGroup = "ABCDE12345." + app
        let previewGroup = "ABCDE12345." + preview
        let iPadGroup = "group." + app
        for suffix in ["", ".Widgets"] {
            XCTAssertEqual(HomeWidgetStore.macGroup(bundleID: direct + suffix, groups: [releaseGroup, previewGroup, directGroup]), directGroup)
            XCTAssertNil(HomeWidgetStore.macGroup(bundleID: direct + suffix, groups: [releaseGroup, previewGroup, iPadGroup]))
            XCTAssertNil(HomeWidgetStore.macGroup(bundleID: app + suffix, groups: [directGroup]))
            XCTAssertEqual(HomeWidgetStore.macGroup(bundleID: app + suffix, groups: [iPadGroup, previewGroup, releaseGroup]), releaseGroup)
            XCTAssertEqual(HomeWidgetStore.macGroup(bundleID: preview + suffix, groups: [releaseGroup, previewGroup]), previewGroup)
            XCTAssertNil(HomeWidgetStore.macGroup(bundleID: app + suffix, groups: [iPadGroup, previewGroup]))
            XCTAssertNil(HomeWidgetStore.macGroup(bundleID: preview + suffix, groups: [releaseGroup]))
            XCTAssertNil(HomeWidgetStore.macGroup(bundleID: app + ".other" + suffix, groups: [releaseGroup]))
        }
    }

    func testBothShelvesRenderScopedLinksAndScheduleExpiryInEveryMacFamily() throws {
        let now = Date()
        let image = ImageRenderer(content: Color.indigo.frame(width: 160, height: 90))
        let data = try XCTUnwrap(image.nsImage?.tiffRepresentation)
        let link = try XCTUnwrap(MediaDeepLink.itemURL(accountID: "library", itemID: "movie"))
        let watching = (1...6).map { HomeWidgetCard(id: "watching-\($0)", title: "Orbit \($0)", progress: 0.5,
                                                   artwork: data, destination: link) }
        let upcoming = (1...6).map { HomeWidgetCard(id: "upcoming-\($0)", title: "First Light \($0)",
                                                   releaseDate: now.addingTimeInterval(Double($0) * 3600),
                                                   hasReleaseTime: true, artwork: data) }
        let snapshot = HomeWidgetSnapshot(scope: "viewer", updatedAt: now, watching: watching, upcoming: upcoming)
        for shelf in [WidgetShelf.watching, .upcoming] {
            for family in WidgetShelf.homeScreenFamilies {
                let size: CGSize = switch family {
                case .systemSmall: .init(width: 170, height: 170)
                case .systemMedium: .init(width: 364, height: 170)
                case .systemLarge: .init(width: 364, height: 382)
                case .systemExtraLarge: .init(width: 710, height: 342)
                default: .init(width: 364, height: 572)
                }
                let entries = ShelfProvider(shelf: shelf).timeline(snapshot: snapshot, now: now, family: family).entries
                let entry = try XCTUnwrap(entries.first)
                let lead = try XCTUnwrap(entry.items.first)
                let url = try XCTUnwrap(lead.link)
                XCTAssertEqual(snapshot.route(for: url, authorizedScope: "viewer", now: now),
                               shelf == .watching ? .watching(link) : .upcoming("upcoming-1"))
                XCTAssertNil(snapshot.route(for: url, authorizedScope: "other", now: now))
                if case .unavailable = lead.artwork { XCTFail("Missing artwork") }
                if shelf == .upcoming {
                    XCTAssertEqual(entries.first { $0.date == upcoming[0].releaseDate }?.items.first?.id, "upcoming-2")
                }
                XCTAssertEqual(entries.last?.date, snapshot.expiresAt)
                XCTAssertTrue(try XCTUnwrap(entries.last).items.isEmpty)
                let view = HomeShelfView(shelf: shelf, entry: entry, family: family)
                    .frame(width: size.width, height: size.height).background(Color.shelfBackground)
                let rendered = try XCTUnwrap(ImageRenderer(content: view).nsImage)
                XCTAssertEqual(rendered.size, size)
                let attachment = XCTAttachment(image: rendered)
                attachment.name = "\(shelf)-\(family)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
