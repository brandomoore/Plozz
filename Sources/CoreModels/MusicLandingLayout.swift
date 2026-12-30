import Foundation
import Observation

public enum MusicLandingSection: String, Codable, Hashable, CaseIterable, Sendable {
    case recentlyPlayed
    case browse
    case albums
    case artists
    case playlists

    public var title: LocalizedStringResource {
        switch self {
        case .recentlyPlayed: "Recently Played"
        case .browse: "Browse"
        case .albums: "Albums"
        case .artists: "Artists"
        case .playlists: "Playlists"
        }
    }
}

public struct MusicLandingLayout: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var section: MusicLandingSection
        public var isVisible: Bool

        public init(section: MusicLandingSection, isVisible: Bool = true) {
            self.section = section
            self.isVisible = isVisible
        }
    }

    public var items: [Item]

    public init(items: [Item]) {
        self.items = items
    }

    public static let `default` = MusicLandingLayout(items: [
        Item(section: .browse),
        Item(section: .recentlyPlayed),
        Item(section: .playlists),
        Item(section: .albums),
        Item(section: .artists)
    ])

    public var visibleSections: [MusicLandingSection] {
        let known = Set(items.map(\.section))
        let appended = MusicLandingLayout.default.items.filter { !known.contains($0.section) }
        return (items + appended).filter(\.isVisible).map(\.section)
    }
}

public protocol MusicLandingLayoutStoring: Sendable {
    func load() -> MusicLandingLayout
    func save(_ layout: MusicLandingLayout)
}

public final class MusicLandingLayoutStore: MusicLandingLayoutStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.musicLandingLayout", namespace: namespace)
    }

    public func load() -> MusicLandingLayout {
        guard let data = defaults.data(forKey: key),
              let layout = try? JSONDecoder().decode(MusicLandingLayout.self, from: data) else {
            return .default
        }
        return layout
    }

    public func save(_ layout: MusicLandingLayout) {
        if let data = try? JSONEncoder().encode(layout) {
            defaults.set(data, forKey: key)
        }
    }
}

public final class EphemeralMusicLandingLayoutStore: MusicLandingLayoutStoring, @unchecked Sendable {
    private var layout: MusicLandingLayout
    public init(layout: MusicLandingLayout = .default) { self.layout = layout }
    public func load() -> MusicLandingLayout { layout }
    public func save(_ layout: MusicLandingLayout) { self.layout = layout }
}

@MainActor
@Observable
public final class MusicLandingLayoutModel {
    public private(set) var layout: MusicLandingLayout

    private let store: MusicLandingLayoutStoring

    public init(store: MusicLandingLayoutStoring = MusicLandingLayoutStore()) {
        self.store = store
        self.layout = store.load()
    }

    public func update(_ layout: MusicLandingLayout) {
        self.layout = layout
        store.save(layout)
    }
}
