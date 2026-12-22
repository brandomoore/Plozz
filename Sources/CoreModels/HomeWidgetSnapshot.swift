import Foundation
import OSLog
#if os(macOS)
import Security
#endif

/// The extension reads display-ready data only. It never opens a provider or the account store.
public struct HomeWidgetCard: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let progress: Double?
    public let remainingTime: String?
    public let releaseDate: Date?
    public let hasReleaseTime: Bool
    public let artwork: Data?
    public let wordmark: Data?
    public let destination: URL?

    public init(id: String, title: String, subtitle: String? = nil, progress: Double? = nil, remainingTime: String? = nil,
                releaseDate: Date? = nil, hasReleaseTime: Bool = false, artwork: Data? = nil,
                wordmark: Data? = nil, destination: URL? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.remainingTime = remainingTime
        self.releaseDate = releaseDate
        self.hasReleaseTime = hasReleaseTime
        self.artwork = artwork
        self.wordmark = wordmark
        self.destination = destination
    }
}

public struct HomeWidgetSnapshot: Codable, Equatable, Sendable {
    public let scope: String
    public let updatedAt: Date
    public let watching: [HomeWidgetCard]
    public let upcoming: [HomeWidgetCard]
    public var expiresAt: Date { updatedAt.addingTimeInterval(7 * 86_400) }

    public init(scope: String, updatedAt: Date, watching: [HomeWidgetCard], upcoming: [HomeWidgetCard]) {
        self.scope = scope
        self.updatedAt = updatedAt
        self.watching = watching
        self.upcoming = upcoming
    }

    public enum Route: Equatable, Sendable {
        case watching(URL)
        case upcoming(String)
    }

    public func route(for url: URL, authorizedScope: String?, now: Date = Date()) -> Route? {
        guard authorizedScope == scope, now < expiresAt,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "plozz", components.host == "widget",
              components.path == "/\(scope)", components.queryItems?.count == 1,
              let item = components.queryItems?.first, item.name == "card" else { return nil }
        if let card = upcoming.first(where: { $0.id == item.value }) { return .upcoming(card.id) }
        guard let card = watching.first(where: { $0.id == item.value }),
              let destination = card.destination, destination.scheme == "plozz" else { return nil }
        return .watching(destination)
    }
}

public struct HomeWidgetStore: Sendable {
    public static let watchingKind = "PlozzContinueWatching"
    public static let upcomingKind = "PlozzUpcoming"
    public static let cardLimit = 8
    public static var maximumVisibleCards: Int {
        if #available(iOS 27.0, macOS 27.0, *) { return 6 }
        return 5
    }
    private static let maximumBytes = 4 * 1_024 * 1_024
    private static let log = Logger(subsystem: "com.plozz.app", category: "home-widgets")
    #if os(macOS)
    // Each Mac distribution and Designed for iPad may have a different active viewer.
    static func macGroup(bundleID: String?, groups: [String]) -> String? {
        let appID: String
        switch bundleID {
        case "com.thatcube.Plozz", "com.thatcube.Plozz.Widgets": appID = "com.thatcube.Plozz"
        case "com.thatcube.Plozz.Mac", "com.thatcube.Plozz.Mac.Widgets": appID = "com.thatcube.Plozz.Mac"
        case "com.thatcube.Plozz.Direct", "com.thatcube.Plozz.Direct.Widgets": appID = "com.thatcube.Plozz.Direct"
        default: return nil
        }
        return groups.first { group in
            let parts = group.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            return parts.count == 2 && parts[0].count == 10 && parts[1] == appID
        }
    }
    #endif

    public static let shared: Self? = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              let identifier = macGroup(bundleID: Bundle.main.bundleIdentifier, groups: groups) else { return nil }
        #else
        guard ["com.thatcube.Plozz", "com.thatcube.Plozz.Widgets"].contains(Bundle.main.bundleIdentifier) else { return nil }
        let identifier = "group.com.thatcube.Plozz"
        #endif
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else { return nil }
        return Self(directory: group.appendingPathComponent("Library/Caches/HomeWidgets-v1", isDirectory: true))
    }()

    private let directory: URL
    private var grant: URL { directory.appendingPathComponent("viewer") }
    private var snapshot: URL { directory.appendingPathComponent("cards.plist") }

    public init(directory: URL) { self.directory = directory }

    public static func link(scope: String, cardID: String) -> URL? {
        var link = URLComponents()
        link.scheme = "plozz"
        link.host = "widget"
        link.path = "/\(scope)"
        link.queryItems = [URLQueryItem(name: "card", value: cardID)]
        return link.url
    }

    private func readGrant() throws -> String? {
        do {
            return try String(contentsOf: grant, encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// Only the containing app changes this grant. Revoke before replacing any cards.
    @discardableResult public func authorize(_ scope: String?) throws -> Bool {
        guard try readGrant() != scope else { return false }
        for file in [grant, snapshot] {
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile { continue }
        }
        if let scope {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(scope.utf8).write(to: grant, options: [.atomic, .completeFileProtection])
        }
        return true
    }

    public static func load(now: Date = Date()) -> HomeWidgetSnapshot? { shared?.loadCurrent(now: now) }

    public func loadCurrent(now: Date = Date()) -> HomeWidgetSnapshot? {
        do {
            guard let scope = try readGrant() else { return nil }
            let handle = try FileHandle(forReadingFrom: snapshot)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
            guard data.count <= Self.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
            let value = try PropertyListDecoder().decode(HomeWidgetSnapshot.self, from: data)
            guard value.scope == scope, now < value.expiresAt, try readGrant() == scope else { return nil }
            return value
        } catch CocoaError.fileReadNoSuchFile { return nil }
        catch {
            Self.log.notice("Widget snapshot unavailable.")
            return nil
        }
    }

    /// Prepare bytes off the main actor; the host checks live authorization again before installation.
    public func stage(_ value: HomeWidgetSnapshot) throws -> URL {
        guard value.watching.count <= Self.cardLimit, value.upcoming.count <= Self.cardLimit else {
            throw CocoaError(.coderInvalidValue)
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(value)
        guard data.count <= Self.maximumBytes else { throw CocoaError(.coderInvalidValue) }
        // An interrupted export must not leave an ungranted private image in the shared container.
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: staged, options: [.atomic, .completeFileProtection])
        return staged
    }

    public func install(_ staged: URL, scope: String) throws -> Bool {
        guard try readGrant() == scope else { return false }
        if FileManager.default.fileExists(atPath: snapshot.path) {
            _ = try FileManager.default.replaceItemAt(snapshot, withItemAt: staged)
        } else {
            try FileManager.default.moveItem(at: staged, to: snapshot)
        }
        return true
    }
}
