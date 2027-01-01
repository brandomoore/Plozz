import Foundation

public struct LiveTVFavoriteFilter: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public var tagIDs: [String]
    public var name: String?

    public init(id: String = UUID().uuidString, tagIDs: [String], name: String? = nil) {
        self.id = id
        self.tagIDs = tagIDs
        self.name = name
    }

    public func hasSameTags(as other: [String]) -> Bool {
        tagIDs.count == other.count && Set(tagIDs) == Set(other)
    }
}

public protocol LiveTVFavoriteFilterStoring: Sendable {
    func load() throws -> [LiveTVFavoriteFilter]
    func save(_ filters: [LiveTVFavoriteFilter]) throws
    func load(seeding seed: LiveTVFavoriteFilter) throws -> [LiveTVFavoriteFilter]
    func loadDefaultTagIDs() throws -> [String]
    func saveDefaultTagIDs(_ tagIDs: [String]) throws
    func loadSelectedFilterID() -> String?
    func saveSelectedFilterID(_ id: String?)
}

extension LiveTVFavoriteFilterStoring {
    public func load(seeding seed: LiveTVFavoriteFilter) throws -> [LiveTVFavoriteFilter] { try load() }
    public func loadDefaultTagIDs() throws -> [String] { [] }
    public func saveDefaultTagIDs(_ tagIDs: [String]) throws {}
    public func loadSelectedFilterID() -> String? { nil }
    public func saveSelectedFilterID(_ id: String?) {}
}

public enum LiveTVFavoriteFilterStoreError: Error, Equatable, Sendable {
    case invalidStoredValue
    case decodingFailed
    case encodingFailed
}

public final class LiveTVFavoriteFilterStore: LiveTVFavoriteFilterStoring, @unchecked Sendable {
    static let baseKey = "com.plozz.liveTV.favoriteFilters"
    static let defaultTagsBaseKey = "com.plozz.liveTV.favoriteFilterDefaultTags"
    static let selectedBaseKey = "com.plozz.liveTV.favoriteFilterSelected"

    private let defaults: UserDefaults
    private let key: String
    private let defaultTagsKey: String
    private let selectedKey: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        key = SettingsKey.scoped(Self.baseKey, namespace: namespace)
        defaultTagsKey = SettingsKey.scoped(Self.defaultTagsBaseKey, namespace: namespace)
        selectedKey = SettingsKey.scoped(Self.selectedBaseKey, namespace: namespace)
    }

    public static func purge(namespace: String?, defaults: UserDefaults = .standard) {
        let key = SettingsKey.scoped(baseKey, namespace: namespace)
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: SettingsKey.scoped(defaultTagsBaseKey, namespace: namespace))
        defaults.removeObject(forKey: SettingsKey.scoped(selectedBaseKey, namespace: namespace))
        let seedPrefix = "\(key).seeded."
        for existing in defaults.dictionaryRepresentation().keys where existing.hasPrefix(seedPrefix) {
            defaults.removeObject(forKey: existing)
        }
    }

    public func loadSelectedFilterID() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return defaults.string(forKey: selectedKey)
    }

    public func saveSelectedFilterID(_ id: String?) {
        lock.lock()
        defer { lock.unlock() }
        if let id { defaults.set(id, forKey: selectedKey) } else { defaults.removeObject(forKey: selectedKey) }
    }

    public func loadDefaultTagIDs() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let stored = defaults.object(forKey: defaultTagsKey) else { return [] }
        guard let data = stored as? Data else { throw LiveTVFavoriteFilterStoreError.invalidStoredValue }
        do { return try JSONDecoder().decode([String].self, from: data) } catch { throw LiveTVFavoriteFilterStoreError.decodingFailed }
    }

    public func saveDefaultTagIDs(_ tagIDs: [String]) throws {
        let encoded: Data
        do { encoded = try JSONEncoder().encode(tagIDs) } catch { throw LiveTVFavoriteFilterStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        defaults.set(encoded, forKey: defaultTagsKey)
    }

    public func load() throws -> [LiveTVFavoriteFilter] {
        lock.lock()
        defer { lock.unlock() }
        return try loadLocked()
    }

    public func save(_ filters: [LiveTVFavoriteFilter]) throws {
        let encoded: Data
        do { encoded = try JSONEncoder().encode(filters) } catch { throw LiveTVFavoriteFilterStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        if defaults.object(forKey: key) != nil { _ = try loadLocked() }
        defaults.set(encoded, forKey: key)
    }

    public func load(seeding seed: LiveTVFavoriteFilter) throws -> [LiveTVFavoriteFilter] {
        lock.lock()
        defer { lock.unlock() }
        var filters = try loadLocked()
        let marker = "\(key).seeded.\(seed.id)"
        guard !defaults.bool(forKey: marker) else { return filters }
        if !filters.contains(where: { $0.id == seed.id || $0.hasSameTags(as: seed.tagIDs) }) {
            let updated = filters + [seed]
            guard let encoded = try? JSONEncoder().encode(updated) else { throw LiveTVFavoriteFilterStoreError.encodingFailed }
            defaults.set(encoded, forKey: key)
            filters = updated
        }
        defaults.set(true, forKey: marker)
        return filters
    }

    private func loadLocked() throws -> [LiveTVFavoriteFilter] {
        guard let stored = defaults.object(forKey: key) else { return [] }
        guard let data = stored as? Data else { throw LiveTVFavoriteFilterStoreError.invalidStoredValue }
        do { return try JSONDecoder().decode([LiveTVFavoriteFilter].self, from: data) } catch { throw LiveTVFavoriteFilterStoreError.decodingFailed }
    }
}
