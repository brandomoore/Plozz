#if os(iOS) || os(macOS)
import CoreModels
import CryptoKit
import Foundation
import Observation
import OSLog
import WidgetKit

@MainActor @Observable
public final class HomeWidgetPublisher {
    public let store: HomeWidgetStore?
    public private(set) var scope: String?
    public private(set) var revision: UInt64 = 0
    public struct Selection: Identifiable {
        public let id: String
        public let scope: String

        public init(id: String, scope: String) {
            self.id = id
            self.scope = scope
        }
    }
    public var selection: Selection?
    @ObservationIgnored private var generation: UInt64 = 0
    private static let log = Logger(subsystem: "com.plozz.app", category: "home-widgets")

    public init(store: HomeWidgetStore? = .shared) { self.store = store }

    package func hasUpcomingWidget() async -> Bool {
        guard store != nil else { return false }
        if selection != nil { return true }
        do {
            let widgets = try await WidgetCenter.shared.currentConfigurations()
            return widgets.contains { $0.kind == HomeWidgetStore.upcomingKind }
        } catch {
            Self.log.error("Could not check installed Upcoming widgets.")
            return false
        }
    }

    public static func scope(identity: String, requestScope: String, visibility: HomeLibraryVisibility,
                             spoilers: SpoilerSettings, tracker: String?, hiddenTitles: Set<String> = []) -> String {
        let policy = [
            String(visibility.isGlobalRowEnabled(.continueWatching)), String(visibility.isGlobalRowEnabled(.upcoming)),
            String(visibility.continueWatchingUsesSeriesArtwork), visibility.continueWatchingAction.rawValue,
            String(spoilers.isEnabled), spoilers.mode.rawValue,
            visibility.upcomingCategories(for: .global(.upcoming)).map(\.rawValue).sorted().joined(separator: ",")
        ]
        var fields = [identity, requestScope] + policy
        if !hiddenTitles.isEmpty { fields += [String(hiddenTitles.count)] + hiddenTitles.sorted() }
        fields += visibility.disabledKeys.sorted()
        if let tracker { fields.append("tracker:\(tracker)") }
        return SHA256.hash(data: Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public func authorize(_ newScope: String?) {
        guard let store else { return }
        if scope != newScope {
            generation &+= 1
            selection = nil
        }
        do {
            let changed = try store.authorize(newScope)
            scope = newScope
            if changed { refreshWidgets() }
        } catch {
            scope = nil
            Self.log.error("Could not update widget display authorization.")
            refreshWidgets()
        }
    }

    public struct Input: Equatable {
        public let scope: String
        public let watching: [MediaItem]?
        public let upcoming: [UpcomingRelease]?
        public let language: String

        public init(scope: String, watching: [MediaItem]?, upcoming: [UpcomingRelease]?, language: String,
                    visibility: HomeLibraryVisibility = .default) {
            let allowed: (MediaItem) -> Bool = { item in
                guard !visibility.disabledKeys.isEmpty else { return true }
                // An item with no library keys may belong to a hidden library.
                let keys = item.homeVisibilityLibraryKeys
                return !keys.isEmpty && keys.isDisjoint(with: visibility.disabledKeys)
            }
            self.scope = scope
            self.language = language
            self.watching = visibility.isGlobalRowEnabled(.continueWatching)
                ? watching.map { Array($0.lazy.filter(allowed).prefix(HomeWidgetStore.cardLimit)) } : []
            self.upcoming = visibility.isGlobalRowEnabled(.upcoming)
                ? upcoming.map { Array($0.lazy.filter { allowed($0.item) }.prefix(HomeWidgetStore.cardLimit)) } : []
        }
    }

    public func publish(_ input: Input, currentScope: () -> String?,
                        makeCards: (Bool) async -> HomeWidgetCards.Cards) async {
        guard let store, scope == input.scope, input.watching != nil || input.upcoming != nil else { return }
        generation &+= 1
        let ticket = generation
        let previous = await Task.detached(priority: .utility) { store.loadCurrent() }.value
        guard isCurrent() else { return }
        do {
            var existing = previous?.scope == input.scope ? previous : nil
            if existing == nil {
                let warm = await makeCards(false)
                guard isCurrent(), let saved = try await save(warm, replacing: nil) else { return }
                existing = saved
                guard [warm.watching, warm.upcoming].contains(where: {
                    $0.prefix(HomeWidgetStore.maximumVisibleCards).contains { $0.artwork == nil }
                }) else { return }
            }
            let enriched = await makeCards(true)
            guard isCurrent() else { return }
            _ = try await save(enriched, replacing: existing)
        } catch {
            if isCurrent() { Self.log.error("Could not publish Home widgets.") }
        }

        func save(_ cards: HomeWidgetCards.Cards, replacing existing: HomeWidgetSnapshot?) async throws -> HomeWidgetSnapshot? {
            let retainsWatching = input.watching == nil && existing?.watching.isEmpty == false
            let retainsUpcoming = input.upcoming == nil && existing?.upcoming.isEmpty == false
            let snapshot = HomeWidgetSnapshot(
                scope: input.scope, updatedAt: (retainsWatching || retainsUpcoming ? existing?.updatedAt : nil) ?? .now,
                watching: input.watching == nil ? existing?.watching ?? [] : cards.watching,
                upcoming: input.upcoming == nil ? existing?.upcoming ?? [] : cards.upcoming
            )
            if let existing, existing.watching == snapshot.watching, existing.upcoming == snapshot.upcoming,
               snapshot.updatedAt.timeIntervalSince(existing.updatedAt) < 86_400 { return existing }
            let staged = try await Task.detached(priority: .utility) { try store.stage(snapshot) }.value
            defer {
                if FileManager.default.fileExists(atPath: staged.path) {
                    do { try FileManager.default.removeItem(at: staged) }
                    catch { Self.log.notice("Could not discard staged widget artwork.") }
                }
            }
            guard isCurrent() else { return nil }
            try store.authorize(input.scope)
            guard try store.install(staged, scope: input.scope) else { return nil }
            refreshWidgets()
            return snapshot
        }

        func isCurrent() -> Bool {
            !Task.isCancelled && ticket == generation && scope == input.scope && currentScope() == input.scope
        }
    }

    private func refreshWidgets() {
        revision &+= 1
        WidgetCenter.shared.reloadTimelines(ofKind: HomeWidgetStore.watchingKind)
        WidgetCenter.shared.reloadTimelines(ofKind: HomeWidgetStore.upcomingKind)
    }
}

#endif
