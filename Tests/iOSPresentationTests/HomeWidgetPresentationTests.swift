#if os(iOS)
import CoreModels
import SwiftUI
import WidgetKit
import XCTest

// The same widget sources compile into both the extension and this hosted presentation bundle.
typealias HomeWidgetCard = CoreModels.HomeWidgetCard
typealias HomeWidgetStore = CoreModels.HomeWidgetStore
typealias HomeWidgetSnapshot = CoreModels.HomeWidgetSnapshot

@MainActor
final class HomeWidgetPresentationTests: XCTestCase {
    func testUpcomingAdvancesAtAirtimeOrLocalMidnightWithoutOpeningApp() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let airtime = now.addingTimeInterval(3600)
        let midnight = try XCTUnwrap(calendar.dateInterval(of: .day, for: now)?.end)
        let cards = [
            HomeWidgetCard(id: "timed", title: "First", releaseDate: airtime, hasReleaseTime: true),
            HomeWidgetCard(id: "today", title: "Second", releaseDate: calendar.startOfDay(for: now)),
            HomeWidgetCard(id: "next", title: "Third", releaseDate: midnight)
        ]
        let snapshot = HomeWidgetSnapshot(scope: "viewer", updatedAt: now, watching: [], upcoming: cards)
        let provider = ShelfProvider(shelf: .upcoming)
        let entries = provider.timeline(snapshot: snapshot, now: now, family: .systemSmall, calendar: calendar).entries
        XCTAssertEqual(entries.first?.items.first?.id, "timed")
        XCTAssertEqual(entries.first(where: { $0.date == airtime })?.items.first?.id, "today")
        XCTAssertEqual(entries.first(where: { $0.date == midnight })?.items.first?.id, "next")
        XCTAssertEqual(entries.last?.date, snapshot.expiresAt)
        XCTAssertEqual(entries.last?.items.count, 0)
        XCTAssertTrue(provider.timeline(snapshot: nil, now: now, family: .systemSmall).entries[0].needsRefresh)
    }

    func testGalleryRendersEachShelfInSupportedFamilySizes() throws {
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 12)))
        for shelf in [WidgetShelf.watching, .upcoming] {
            let sample = ShelfEntry.sample(shelf, at: date)
            for item in sample.items {
                if case .unavailable = item.artwork { XCTFail("Missing gallery art for \(item.title)") }
                if case .unavailable = item.wordmark { XCTFail("Missing gallery wordmark for \(item.title)") }
            }
            let families: [(WidgetFamily, CGSize)] = tablet
                ? [(.systemExtraLarge, .init(width: 710, height: 342))]
                : [(.systemSmall, .init(width: 170, height: 170)),
                   (.systemMedium, .init(width: 364, height: 170)),
                   (.systemLarge, .init(width: 364, height: 382))]
            for (family, size) in families {
                let view = HomeShelfView(shelf: shelf, entry: sample, family: family)
                    .frame(width: size.width, height: size.height)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .environment(\.colorScheme, .dark)
                    .preferredColorScheme(.dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, size)
                let attachment = XCTAttachment(image: image)
                attachment.name = "\(shelf)-\(family)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testCalendarMarksReleasesBeyondTheVisibleCardsAndAdvancesOnQuietMidnights() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12)))
        let first = calendar.startOfDay(for: now)
        let days = try [2, 2, 3, 5].map { try XCTUnwrap(calendar.date(byAdding: .day, value: $0, to: first)) }
        let cards = days.enumerated().map { HomeWidgetCard(id: "\($0.offset)", title: "Title", releaseDate: $0.element) }
        let snapshot = HomeWidgetSnapshot(scope: "viewer", updatedAt: now, watching: [], upcoming: cards)
        let timeline = ShelfProvider(shelf: .upcoming).timeline(snapshot: snapshot, now: now, family: .systemLarge, calendar: calendar)
        let entry = try XCTUnwrap(timeline.entries.first)
        XCTAssertEqual(entry.items.map(\.id), ["0", "1", "2"])
        XCTAssertEqual(entry.releaseDays, Set(days))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: first))
        XCTAssertEqual(timeline.entries[1].date, tomorrow)
        let afterFirstRelease = try XCTUnwrap(timeline.entries.first { $0.date == days[2] })
        XCTAssertEqual(afterFirstRelease.releaseDays, Set(days.suffix(2)))
        XCTAssertTrue(try XCTUnwrap(timeline.entries.last).releaseDays.isEmpty)
    }
}
#endif
