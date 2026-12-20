import Foundation
import WidgetKit

extension WidgetFamily {
    var isTallShelf: Bool {
        if #available(iOS 27.0, macOS 27.0, *) { return self == .systemExtraLargePortrait }
        return false
    }
}

enum WidgetShelf {
    case watching, upcoming

    static var homeScreenFamilies: [WidgetFamily] {
        var families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]
        if #available(iOS 27.0, macOS 27.0, *) { families.append(.systemExtraLargePortrait) }
        return families
    }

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

    init(_ card: HomeWidgetCard, shelf: WidgetShelf, scope: String) {
        id = card.id
        title = card.title
        subtitle = card.subtitle
        progress = card.progress.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        remainingTime = card.remainingTime
        releaseDate = card.releaseDate
        hasReleaseTime = card.hasReleaseTime
        artwork = ShelfArtwork(thumbnail: card.artwork)
        wordmark = ShelfArtwork(thumbnail: card.wordmark)
        // The app resolves releases by card ID; resume cards need a destination.
        // Only the scoped opaque link is exposed to WidgetKit.
        link = shelf == .upcoming || card.destination != nil
            ? HomeWidgetStore.link(scope: scope, cardID: card.id) : nil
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
        .unavailable(at: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (ShelfEntry) -> Void) {
        let now = Date.now
        completion(entry(snapshot: HomeWidgetStore.load(now: now), now: now, family: context.family))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<ShelfEntry>) -> Void) {
        let now = Date.now
        completion(timeline(snapshot: HomeWidgetStore.load(now: now), now: now, family: context.family))
    }

    func entry(snapshot: HomeWidgetSnapshot?, now: Date, family: WidgetFamily) -> ShelfEntry {
        timeline(snapshot: snapshot, now: now, family: family).entries.first ?? .unavailable(at: now)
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
        case .systemExtraLarge: 5
        default: family.isTallShelf ? HomeWidgetStore.maximumVisibleCards : 1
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
