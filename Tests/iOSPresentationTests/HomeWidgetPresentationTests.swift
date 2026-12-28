#if os(iOS)
import CoreModels
import SwiftUI
import Vision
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
        let art = UIGraphicsImageRenderer(size: .init(width: 80, height: 45)).pngData { context in
            UIColor.systemIndigo.setFill()
            context.fill(.init(x: 0, y: 0, width: 80, height: 45))
        }
        let watching: [HomeWidgetCard] = [
            .init(id: "w1", title: "Big Buck Bunny", progress: 0.4, remainingTime: "6m", artwork: art),
            .init(id: "w2", title: "Caminandes", subtitle: "S1 · E2", progress: 0.5, remainingTime: "2m", artwork: art),
            .init(id: "w3", title: "Agent 327: Operation Barbershop", progress: 0.25, remainingTime: "3m", artwork: art),
            .init(id: "w4", title: "Cosmos Laundromat: First Cycle", subtitle: "2015"),
            .init(id: "w5", title: "Spring", subtitle: "2019", artwork: art),
            .init(id: "w6", title: "Sintel", remainingTime: "8m", artwork: art)
        ]
        let snapshot = HomeWidgetSnapshot(scope: "viewer", updatedAt: date, watching: watching,
            upcoming: (1...7).map { .init(id: "u\($0)", title: "Upcoming \($0)",
                                          releaseDate: date.addingTimeInterval(Double($0) * 86_400), artwork: art) })
        for shelf in [WidgetShelf.watching, .upcoming] {
            let provider = ShelfProvider(shelf: shelf)
            var families: [(WidgetFamily, CGSize)] = tablet
                ? [(.systemExtraLarge, .init(width: 710, height: 342))]
                : [(.systemSmall, .init(width: 170, height: 170)),
                   (.systemMedium, .init(width: 364, height: 170)),
                   (.systemLarge, .init(width: 364, height: 382))]
            if #available(iOS 27.0, *) {
                families.append((.systemExtraLargePortrait, .init(width: 364, height: 572)))
            }
            for (family, size) in families {
                XCTAssertTrue(WidgetShelf.homeScreenFamilies.contains(family))
                let entry = provider.entry(snapshot: snapshot, now: date, family: family)
                let lead = try XCTUnwrap(entry.items.first)
                XCTAssertEqual(lead.title, shelf == .watching ? "Big Buck Bunny" : "Upcoming 1")
                if case .unavailable = lead.artwork { XCTFail("Preview lost the library artwork") }
                XCTAssertTrue(provider.entry(snapshot: nil, now: date, family: family).items.isEmpty)
                XCTAssertTrue(provider.entry(snapshot: snapshot, now: snapshot.expiresAt, family: family).items.isEmpty)
                let view = HomeShelfView(shelf: shelf, entry: entry, family: family)
                    .frame(width: size.width, height: size.height)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .environment(\.colorScheme, .dark)
                    .preferredColorScheme(.dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, size)
                if #available(iOS 27.0, *), family == .systemExtraLargePortrait {
                    XCTAssertEqual(entry.items.count, 6)
                    let request = VNRecognizeTextRequest()
                    request.usesLanguageCorrection = false
                    try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
                    let sixth = shelf == .watching ? "Sintel" : "Upcoming 6"
                    XCTAssertTrue(try XCTUnwrap(request.results).contains {
                        $0.topCandidates(1).first?.string == sixth && $0.boundingBox.midY < 0.3
                    }, "The sixth title must be visible below the featured card, not beside it or clipped.")
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "\(shelf)-\(family)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testGrowingWidgetUsesTheAddedHeightWithAPartialQueue() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Portrait widgets require iOS 27.") }
        let now = Date.now
        let titles = ["First Light", "Golden Hour", "Night Sky"]
        for count in [1, 3] {
            let cards = titles.prefix(count).enumerated().map { index, title in
                HomeWidgetCard(id: "\(index)", title: title, releaseDate: now.addingTimeInterval(86_400),
                               destination: URL(string: "plozz://library/\(index)"))
            }
            let snapshot = HomeWidgetSnapshot(scope: "viewer", updatedAt: now, watching: cards, upcoming: cards)
            for shelf in [WidgetShelf.watching, .upcoming] {
                var previousY: CGFloat?
                for (family, height) in [(WidgetFamily.systemLarge, CGFloat(382)), (.systemExtraLargePortrait, 572)] {
                    let entry = ShelfProvider(shelf: shelf).entry(snapshot: snapshot, now: now, family: family)
                    let view = HomeShelfView(shelf: shelf, entry: entry, family: family)
                        .frame(width: 364, height: height)
                        .background(Color.black)
                        .environment(\.colorScheme, .dark)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    let request = VNRecognizeTextRequest()
                    request.usesLanguageCorrection = false
                    try VNImageRequestHandler(cgImage: XCTUnwrap(renderer.cgImage)).perform([request])
                    let last = try XCTUnwrap(request.results?.first {
                        $0.topCandidates(1).first?.string.contains(titles[count - 1]) == true
                    }, "\(shelf) \(family) lost the last available title")
                    let y = (1 - last.boundingBox.midY) * height
                    if let previousY {
                        XCTAssertGreaterThan(y - previousY, 150,
                            "Growing by 190 pt should move the last of \(count) \(shelf) titles with the bottom edge.")
                    }
                    previousY = y
                }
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
