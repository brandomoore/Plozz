import Foundation

public struct TitleReleaseEvent: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case premiere
        case theatricalLimited
        case theatrical
        case digital
        case physical
        case television
    }

    public var kind: Kind
    public var date: Date
    public var regionCode: String
    public var certification: String?
    public var note: String?

    public init(
        kind: Kind,
        date: Date,
        regionCode: String,
        certification: String? = nil,
        note: String? = nil
    ) {
        self.kind = kind
        self.date = date
        self.regionCode = regionCode
        self.certification = certification
        self.note = note
    }
}

public struct TitleWatchOffer: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case subscription
        case free
        case ads
        case rent
        case buy
    }

    public var providerID: Int
    public var providerName: String
    public var kind: Kind
    public var regionCode: String
    public var logoURL: URL?

    public init(
        providerID: Int,
        providerName: String,
        kind: Kind,
        regionCode: String,
        logoURL: URL? = nil
    ) {
        self.providerID = providerID
        self.providerName = providerName
        self.kind = kind
        self.regionCode = regionCode
        self.logoURL = logoURL
    }

    public var id: String { "\(regionCode)|\(kind.rawValue)|\(providerID)" }
}

public struct ExternalTitleAvailability: Codable, Hashable, Sendable {
    public var regionCode: String
    public var releaseEvents: [TitleReleaseEvent]
    /// A missing flag denotes an older cache entry. False means the lookup failed, not that the
    /// title has no release dates.
    public var releaseDatesAvailable: Bool?
    public var watchOffers: [TitleWatchOffer]
    public var watchProvidersURL: URL?

    public init(
        regionCode: String,
        releaseEvents: [TitleReleaseEvent] = [],
        watchOffers: [TitleWatchOffer] = [],
        watchProvidersURL: URL? = nil,
        releaseDatesAvailable: Bool? = nil
    ) {
        self.regionCode = regionCode
        self.releaseEvents = releaseEvents
        self.releaseDatesAvailable = releaseDatesAvailable
        self.watchOffers = watchOffers
        self.watchProvidersURL = watchProvidersURL
    }

    public var isEmpty: Bool { releaseEvents.isEmpty && watchOffers.isEmpty }

    public func primaryLine(
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> LocalizedStringResource? {
        let startToday = calendar.startOfDay(for: now)
        let hasReleasedTheatrically = releaseEvents.contains {
            calendar.startOfDay(for: $0.date) < startToday
                && ($0.kind == .theatrical
                    || $0.kind == .theatricalLimited
                    || $0.kind == .premiere)
        }
        let future = releaseEvents
            .filter { calendar.startOfDay(for: $0.date) >= startToday }
            .sorted { $0.date < $1.date }
        if let next = future.first {
            switch next.kind {
            case .theatrical, .theatricalLimited:
                return "In theaters \(next.date, format: .dateTime.month(.abbreviated).day())"
            case .premiere:
                return "Premieres \(next.date, format: .dateTime.month(.abbreviated).day())"
            case .digital:
                if hasReleasedTheatrically {
                    return "In theaters · Available digitally \(next.date, format: .dateTime.month(.abbreviated).day())"
                }
                return "Available digitally \(next.date, format: .dateTime.month(.abbreviated).day())"
            case .television:
                return "Premieres \(next.date, format: .dateTime.month(.abbreviated).day())"
            case .physical:
                return "Physical \(next.date, format: .dateTime.month(.abbreviated).day())"
            }
        }

        // A digital release date can be missing even for older films. A current streaming,
        // rental or purchase offer rules out a cinema-only release.
        let past = releaseEvents.sorted { $0.date > $1.date }
        if watchOffers.isEmpty,
           past.first(where: { $0.kind == .digital }) == nil,
           past.contains(where: {
               $0.kind == .theatrical
                   || $0.kind == .theatricalLimited
                   || $0.kind == .premiere
           }) {
            return "Only in theaters"
        }
        return nil
    }

    public static func collapsedServiceName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [
            "Free with Ads",
            "with Ads",
            "Apple TV Channel",
            "Amazon Channel",
            "Roku Premium Channel",
        ] where trimmed.count > suffix.count
            && trimmed.lowercased().hasSuffix(suffix.lowercased()) {
            return displayProviderName(
                String(trimmed.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return displayProviderName(trimmed)
    }


    private static func displayProviderName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("Max") == .orderedSame
            ? "HBO Max"
            : name
    }

}
