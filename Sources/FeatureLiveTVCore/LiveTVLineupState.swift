import CoreModels
import Foundation
import Observation

public enum LiveTVLineupStoreError: Error, Equatable, Sendable {
    case invalidStoredValue
    case encodingFailed
}

public protocol LiveTVLineupStoring: Sendable {
    func load() throws -> (lineup: LiveTVLineup, inventory: LiveTVLineupInventory)?
    func save(lineup: LiveTVLineup) throws
    func save(inventory: LiveTVLineupInventory) throws
}

public final class LiveTVLineupStore: LiveTVLineupStoring, @unchecked Sendable {
    static let baseKey = "com.plozz.liveTV.lineup"
    public static let didSave = Notification.Name("com.plozz.liveTV.lineup.didSave")
    public static let storeKey = "store"
    public var identity: String { lineupKey }
    private let defaults: UserDefaults
    private let lineupKey: String
    private let inventoryKey: String
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        lineupKey = SettingsKey.scoped(Self.baseKey, namespace: namespace)
        inventoryKey = SettingsKey.scoped(Self.baseKey + ".inventory", namespace: namespace)
    }

    public static func purge(namespace: String?, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: SettingsKey.scoped(baseKey, namespace: namespace))
        defaults.removeObject(forKey: SettingsKey.scoped(baseKey + ".inventory", namespace: namespace))
    }

    public func load() throws -> (lineup: LiveTVLineup, inventory: LiveTVLineupInventory)? {
        lock.lock()
        defer { lock.unlock() }
        let inventory = (defaults.data(forKey: inventoryKey)).flatMap { try? JSONDecoder().decode(LiveTVLineupInventory.self, from: $0) }
        guard let stored = defaults.object(forKey: lineupKey) else {
            return inventory.map { (LiveTVLineup.standard, $0) }
        }
        guard let data = stored as? Data, let lineup = try? JSONDecoder().decode(LiveTVLineup.self, from: data) else {
            throw LiveTVLineupStoreError.invalidStoredValue
        }
        return (lineup, inventory ?? .empty)
    }

    public func save(lineup: LiveTVLineup) throws {
        guard let data = try? JSONEncoder().encode(lineup) else { throw LiveTVLineupStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        if let stored = defaults.object(forKey: lineupKey),
           !(stored is Data && (try? JSONDecoder().decode(LiveTVLineup.self, from: stored as! Data)) != nil) {
            throw LiveTVLineupStoreError.invalidStoredValue
        }
        defaults.set(data, forKey: lineupKey)
        let key = lineupKey
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didSave, object: nil, userInfo: [Self.storeKey: key])
        }
    }

    public func save(inventory: LiveTVLineupInventory) throws {
        guard let data = try? JSONEncoder().encode(inventory) else { throw LiveTVLineupStoreError.encodingFailed }
        lock.lock()
        defer { lock.unlock() }
        defaults.set(data, forKey: inventoryKey)
    }
}

public struct LiveTVLineupChip: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable { case everyPlace, place, group, adult }
    public let id: String
    public let kind: Kind
    public let title: String
    public let count: Int
    public let isOn: Bool
}

public struct LiveTVLineupSection: Equatable, Identifiable, Sendable {
    public enum Kind: String, Equatable, Sendable { case countries, regions, withoutCountry, adult }
    public var id: String { kind.rawValue }
    public let kind: Kind
    public let title: String
    public let chips: [LiveTVLineupChip]
}

public enum LiveTVLineupKeep: String, CaseIterable, Sendable {
    case favouritesAndRecents, liveEvents, searchLeftOut
}

@MainActor @Observable
public final class LiveTVLineupState {
    public private(set) var applied: LiveTVLineup
    public private(set) var inventory: LiveTVLineupInventory
    public private(set) var draft: LiveTVLineup
    public private(set) var leftOut: [LiveTVLeftOutChannel] = []
    public private(set) var storeFailed = false
    @ObservationIgnored public var adultAccess: @MainActor () -> LiveTVAdultAccess? = { nil }
    @ObservationIgnored private let store: (any LiveTVLineupStoring)?
    @ObservationIgnored private var lowercasedLeftOut: [String] = []

    public init(store: (any LiveTVLineupStoring)?) {
        self.store = store
        var lineup = LiveTVLineup.standard
        var inventory = LiveTVLineupInventory.empty
        var failed = false
        if let store {
            do {
                if let stored = try store.load() { (lineup, inventory) = stored }
            } catch {
                failed = true
            }
        }
        #if DEBUG
        if let override = Self.debugOverride { lineup = override }
        #endif
        applied = lineup
        draft = lineup
        self.inventory = inventory
        storeFailed = failed
    }

    #if DEBUG
    private static var debugOverride: LiveTVLineup? {
        debugLineup(from: UserDefaults.standard.string(forKey: "PlozzLiveTVDebugCountryPrefixes") ?? "")
    }

    nonisolated static func debugLineup(from raw: String) -> LiveTVLineup? {
        let codes = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { !$0.isEmpty }.map { $0 == "UK" ? "GB" : $0 }
        return codes.isEmpty ? nil : LiveTVLineup(placeIDs: Set(codes), removedGroupIDs: [], keepsLiveEvents: false)
    }
    #endif

    public var hasChanges: Bool { draft != applied }
    public var draftCount: Int { inventory.keptCount(by: allowed(draft)) }
    public var totalCount: Int { inventory.total }

    public func beginEditing() { draft = applied }
    public func discard() { draft = applied }

    public func togglePlace(_ id: String) {
        if draft.placeIDs.contains(id) { draft.placeIDs.remove(id) } else { draft.placeIDs.insert(id) }
        draft.includesEveryPlace = draft.placeIDs.isEmpty
    }

    public func selectEveryPlace() {
        draft.placeIDs = []
        draft.includesEveryPlace = true
    }

    public func toggleGroup(_ id: String) {
        if draft.removedGroupIDs.contains(id) { draft.removedGroupIDs.remove(id) } else { draft.removedGroupIDs.insert(id) }
    }

    public func toggleKeep(_ keep: LiveTVLineupKeep) {
        switch keep {
        case .favouritesAndRecents: draft.keepsFavouritesAndRecents.toggle()
        case .liveEvents: draft.keepsLiveEvents.toggle()
        case .searchLeftOut: draft.searchesLeftOut.toggle()
        }
    }

    public func isOn(_ keep: LiveTVLineupKeep) -> Bool {
        switch keep {
        case .favouritesAndRecents: draft.keepsFavouritesAndRecents
        case .liveEvents: draft.keepsLiveEvents
        case .searchLeftOut: draft.searchesLeftOut
        }
    }

    public func sections(query: String = "", locale: Locale = .current) -> [LiveTVLineupSection] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ title: String) -> Bool { needle.isEmpty || title.lowercased().contains(needle) }
        let countries = inventory.codeCounts.map { (code: $0.key, count: $0.value, title: LiveTVLineupPlace.title(ofCode: $0.key)) }
            .filter { matches($0.title) }
            .sorted { ($0.count, $1.title) > ($1.count, $0.title) }
            .map { LiveTVLineupChip(id: $0.code, kind: .place, title: $0.title, count: $0.count, isOn: draft.placeIDs.contains($0.code)) }
        let placedCount = inventory.codeCounts.values.reduce(0, +) + inventory.regionCounts.values.reduce(0, +)
        let everyPlace = needle.isEmpty && placedCount > 0 ? [
            LiveTVLineupChip(
                id: "every-place", kind: .everyPlace, title: Self.displayString("All countries", locale: locale),
                count: placedCount, isOn: draft.includesEveryPlace)
        ] : []
        let regions = LiveTVLineupPlace.regions.compactMap { region -> LiveTVLineupChip? in
            let count = inventory.count(ofRegion: region)
            guard count > 0, matches(region.title) else { return nil }
            return LiveTVLineupChip(id: region.id, kind: .place, title: region.title, count: count, isOn: draft.placeIDs.contains(region.id))
        }.sorted { ($0.count, $1.title) > ($1.count, $0.title) }
        let groups: [LiveTVLineupChip] = needle.isEmpty ? inventory.groups.map {
            let title = $0.id.isEmpty ? Self.displayString("Everything Else", locale: locale) : $0.title
            return LiveTVLineupChip(id: $0.id, kind: .group, title: title, count: $0.count, isOn: draft.keepsGroup($0.id))
        } : []
        let access = adultAccess()
        let adult = needle.isEmpty && inventory.adultCount > 0 && access != nil && access?.status != .kidsProfile ? [
            LiveTVLineupChip(id: "adult", kind: .adult, title: "Adult", count: inventory.adultCount, isOn: isAdultOn)
        ] : []
        return [
            LiveTVLineupSection(kind: .countries, title: "Countries", chips: everyPlace + countries),
            LiveTVLineupSection(kind: .regions, title: "Regions", chips: regions),
            LiveTVLineupSection(kind: .withoutCountry, title: "Without a Country", chips: groups),
            LiveTVLineupSection(kind: .adult, title: "Adult", chips: adult)
        ].filter { !$0.chips.isEmpty }
    }

    public var isAdultOn: Bool { allowed(draft).includesAdult }

    public func turnOnAdult(parentalPIN pin: String) -> Bool {
        guard let approval = adultAccess()?.approval(parentalPIN: pin) else { return false }
        draft.includesAdult = true
        draft.adultApproval = approval
        return true
    }

    public var loadedLineup: LiveTVLineup { allowed(applied) }

    private func allowed(_ lineup: LiveTVLineup) -> LiveTVLineup {
        lineup.includesAdult || lineup.adultApproval != nil ? lineup.allowing(adultAccess()) : lineup
    }

    public func removeLapsedAdult() {
        guard let access = adultAccess() else { return }
        let lineup = applied.allowing(access)
        guard lineup != applied else { return }
        do { try store?.save(lineup: lineup) } catch { storeFailed = true }
        draft = draft.allowing(access)
        applied = lineup
    }

    public func toggle(_ chip: LiveTVLineupChip) {
        switch chip.kind {
        case .everyPlace: selectEveryPlace()
        case .place: togglePlace(chip.id)
        case .group: toggleGroup(chip.id)
        case .adult:
            draft.includesAdult = false
            draft.adultApproval = nil
        }
    }

    public func reloadSaved() -> Bool {
        guard let store, let stored = try? store.load() else { return false }
        if stored.inventory != .empty, stored.inventory != inventory { inventory = stored.inventory }
        guard stored.lineup != applied else { return false }
        if draft == applied { draft = stored.lineup }
        applied = stored.lineup
        return true
    }

    public var storeIdentity: String? { (store as? LiveTVLineupStore)?.identity }

    @discardableResult
    public func apply() -> Bool {
        if applied.includesAdult || draft.includesAdult, adultAccess() == nil { return false }
        draft = allowed(draft)
        guard draft != applied else { return false }
        if let store {
            do { try store.save(lineup: draft) } catch {
                storeFailed = true
                return false
            }
        }
        applied = draft
        return true
    }

    public func record(inventory: LiveTVLineupInventory, leftOut: [LiveTVLeftOutChannel]) {
        self.inventory = inventory
        self.leftOut = leftOut
        lowercasedLeftOut = leftOut.map { $0.name.lowercased() }
        if inventory != .empty { try? store?.save(inventory: inventory) }
    }

    public func leftOutChannels(matching query: String, limit: Int = 30) -> [LiveTVLeftOutChannel] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard applied.searchesLeftOut, needle.count >= 2 else { return [] }
        var found: [LiveTVLeftOutChannel] = []
        for index in lowercasedLeftOut.indices where lowercasedLeftOut[index].contains(needle) {
            found.append(leftOut[index])
            if found.count == limit { break }
        }
        return found
    }

    public func missingCountryNotice(forTagIDs tagIDs: [String]) -> String? {
        missingCountryNoticeResource(forTagIDs: tagIDs).map { Self.displayString($0, locale: .current) }
    }

    public func missingCountryNoticeResource(forTagIDs tagIDs: [String]) -> LocalizedStringResource? {
        for id in tagIDs {
            guard let code = Self.countryCode(forTagID: id), !applied.keeps(code: code) else { continue }
            return "\(LiveTVLineupPlace.shortTitle(ofCode: code)) isn’t in My Channels — add it with Set Up My Channels"
        }
        return nil
    }

    private static func displayString(_ resource: LocalizedStringResource, locale: Locale) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource) // l10n:content — lineup chip highlighting / plain-text notice compatibility
    }

    private static func countryCode(forTagID id: String) -> String? {
        LiveTVChannelTagging.countryTitleByCode.first { LiveTVFilterTagCatalog.tagID($0.value) == id }?.key
    }
}
