import Foundation
import WidgetKit

enum WidgetShelf {
    case watching, upcoming

    var kind: String {
        switch self {
        case .watching: HomeWidgetStore.watchingKind
        case .upcoming: HomeWidgetStore.upcomingKind
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .watching:
            LocalizedStringResource("homeRow.continueWatching", defaultValue: "Continue Watching")
        case .upcoming: "Upcoming"
        }
    }

    var description: LocalizedStringResource {
        switch self {
        case .watching: "Pick up a movie or episode where you left off."
        case .upcoming: "See the next releases from your Home rail."
        }
    }

    var symbol: String { self == .watching ? "play.fill" : "calendar" }

    var emptyMessage: LocalizedStringResource {
        switch self {
        case .watching: "Movies and episodes you start appear here."
        case .upcoming: "New release dates appear here."
        }
    }
}

struct ShelfItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let progress: Double?
    let remainingTime: String?
    let releaseDate: Date?
    let hasReleaseTime: Bool
    let artwork: ShelfArtwork
    let wordmark: ShelfArtwork
    let link: URL?

    init(_ card: HomeWidgetCard, shelf: WidgetShelf, scope: String?, sampleArtwork: ShelfArtwork? = nil,
         sampleWordmark: ShelfArtwork? = nil) {
        id = card.id
        title = card.title
        subtitle = card.subtitle
        progress = card.progress.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        remainingTime = card.remainingTime
        releaseDate = card.releaseDate
        hasReleaseTime = card.hasReleaseTime
        artwork = sampleArtwork ?? ShelfArtwork(thumbnail: card.artwork)
        wordmark = sampleWordmark ?? ShelfArtwork(thumbnail: card.wordmark)
        // The app resolves releases by card ID; resume cards need a destination.
        // Only the scoped opaque link is exposed to WidgetKit.
        link = shelf == .upcoming || card.destination != nil
            ? scope.flatMap { HomeWidgetStore.link(scope: $0, cardID: card.id) } : nil
    }

    func releaseEnd(calendar: Calendar) -> Date? {
        guard let releaseDate else { return nil }
        return hasReleaseTime ? releaseDate : calendar.dateInterval(of: .day, for: releaseDate)?.end
    }
}

struct ShelfEntry: TimelineEntry {
    let date: Date
    let items: [ShelfItem]
    let needsRefresh: Bool
    var releaseDays: Set<Date> = []

    static func unavailable(at date: Date) -> Self {
        Self(date: date, items: [], needsRefresh: true)
    }
}

struct ShelfProvider: TimelineProvider {
    let shelf: WidgetShelf

    func placeholder(in context: Context) -> ShelfEntry {
        .sample(shelf, at: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (ShelfEntry) -> Void) {
        if context.isPreview {
            completion(.sample(shelf, at: .now))
        } else {
            let result = timeline(snapshot: HomeWidgetStore.load(), now: .now, family: context.family)
            completion(result.entries.first ?? .unavailable(at: .now))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<ShelfEntry>) -> Void) {
        if context.isPreview {
            completion(Timeline(entries: [.sample(shelf, at: .now)], policy: .never))
        } else {
            completion(timeline(snapshot: HomeWidgetStore.load(), now: .now, family: context.family))
        }
    }

    func timeline(snapshot: HomeWidgetSnapshot?, now: Date, family: WidgetFamily, calendar: Calendar = .current) -> Timeline<ShelfEntry> {
        let nextCheck = now.addingTimeInterval(6 * 60 * 60)
        guard let snapshot, snapshot.updatedAt <= now, now < snapshot.expiresAt else {
            return Timeline(entries: [.unavailable(at: now)], policy: .after(nextCheck))
        }
        let count = switch family {
        case .systemSmall: 1
        case .systemMedium: 2
        case .systemLarge: shelf == .watching ? 4 : 3
        default: 5
        }
        // Keep Upcoming's bounded reserve so releases can advance offline.
        // Decode each thumbnail once even if it appears in several entries.
        let cards = shelf == .watching ? snapshot.watching.prefix(count) : snapshot.upcoming.prefix(HomeWidgetStore.cardLimit)
        let candidates = cards.map { ShelfItem($0, shelf: shelf, scope: snapshot.scope) }
        var boundaries: [Date] = shelf == .upcoming
            ? candidates.compactMap { $0.releaseEnd(calendar: calendar) }.filter { $0 > now && $0 < snapshot.expiresAt }
            : []
        if shelf == .upcoming, !candidates.isEmpty {
            // Both the calendar's "today" and the weekday/month stamp change without a release airing.
            var day = calendar.startOfDay(for: now)
            while let next = calendar.date(byAdding: .day, value: 1, to: day), next > day, next < snapshot.expiresAt {
                boundaries.append(next)
                day = next
            }
        }
        var entries = ([now] + Set(boundaries).sorted()).map { date in
            let visible = candidates.filter { item in
                shelf != .upcoming || item.releaseEnd(calendar: calendar).map { $0 > date } != false
            }
            return ShelfEntry(date: date, items: Array(visible.prefix(count)), needsRefresh: false,
                              releaseDays: Set(visible.compactMap(\.releaseDate).map { calendar.startOfDay(for: $0) }))
        }
        // WidgetKit can defer reloads. Schedule the removal now rather than
        // relying on another provider invocation to clear private history.
        entries.append(.unavailable(at: snapshot.expiresAt))
        let refresh = max(now.addingTimeInterval(15 * 60), min(snapshot.expiresAt, nextCheck))
        return Timeline(entries: entries, policy: .after(refresh))
    }
}

extension ShelfEntry {
    static func sample(_ shelf: WidgetShelf, at now: Date) -> Self {
        let titles = ["Copper Meridian", "The Quiet Array", "Night Orchard", "Saltglass", "Valley of Lanterns"]
        let illustrations = ["copper-meridian", "quiet-array", "night-orchard", "saltglass", "valley-of-lanterns"]
        let episodes = ["S2 E4", "S1 E7", nil, "S3 E2", nil]
        let releaseCues = [String(localized: "Season \(2) premiere"), "S1 · E8", String(localized: "Digital release"),
                           "S3 · E3", String(localized: "Series premiere")]
        let calendar = Calendar.current
        let items = titles.enumerated().map { index, title in
            let day = calendar.date(byAdding: .day, value: index + 1, to: now)
            let timed = shelf == .upcoming && index == 1
            let date = timed ? day.flatMap { calendar.date(bySettingHour: 20, minute: 0, second: 0, of: $0) } : day
            let card = HomeWidgetCard(
                id: "sample-\(index)", title: title, subtitle: shelf == .watching ? episodes[index] : releaseCues[index],
                progress: shelf == .watching ? [0.62, 0.28, 0.8, 0.42, 0.53][index] : nil,
                remainingTime: shelf == .watching ? ["19m", "31m", "22m", "27m", "44m"][index] : nil,
                releaseDate: shelf == .upcoming ? date : nil, hasReleaseTime: timed
            )
            return ShelfItem(card, shelf: shelf, scope: nil, sampleArtwork: .bundled(illustrations[index]),
                             sampleWordmark: .bundled(illustrations[index], extension: "png"))
        }
        return ShelfEntry(date: now, items: items, needsRefresh: false,
                         releaseDays: Set(items.compactMap(\.releaseDate).map { calendar.startOfDay(for: $0) }))
    }
}
