#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import CryptoKit
import FeatureHomeCore
import Foundation
import Observation
import OSLog
import SwiftUI
import WidgetKit

extension PlozziOSAppModel {
    /// Admission covers pending profile and parental challenges. External surfaces must also
    /// exclude the admitted viewer's own PIN-protected history.
    var homeWidgetScope: String? {
        guard homeWidgets.store != nil, allowsHomeContentAccess, !isOfflineMode,
              accountsProviders.hasResolvedAccounts, !accountsProviders.profileShowsPINLock(profiles.activeProfile),
              plexHomeUsers.plexReauthentication == nil, plexHomeUsers.pendingPlexUserSelection == nil
        else { return nil }
        // Effective Plex credentials are not observable themselves.
        _ = plexHomeUsers.plexIdentityGeneration
        let accounts = accountsProviders.resolvedActiveAccounts
        guard !accounts.isEmpty, Set(accounts.map(\.account.id)) ==
                Set(accountsProviders.activeAccountIDs(forProfile: profiles.activeProfileID)) else { return nil }
        let visibility = settings.homeVisibility.visibility
        let spoilers = settings.spoilers.settings
        let identity = accountsProviders.liveTVAuthorizationID
        let requestScope = UpcomingFeedLoader.scopeKey(
            profileID: profiles.activeProfileID, accounts: accounts, requestIdentity: seerService.requestIdentity,
            connectionRevision: nil, language: "", regionCode: nil, requestServerURL: seerService.savedBaseURLString
        )
        let policy = [
            String(visibility.isGlobalRowEnabled(.continueWatching)), String(visibility.isGlobalRowEnabled(.upcoming)),
            String(visibility.continueWatchingUsesSeriesArtwork), visibility.continueWatchingAction.rawValue,
            String(spoilers.isEnabled), spoilers.mode.rawValue,
            visibility.upcomingCategories(for: .global(.upcoming)).map(\.rawValue).sorted().joined(separator: ",")
        ]
        var fields = [identity, requestScope] + policy + visibility.disabledKeys.sorted()
        if let scope = settings.playback.trackerWatchHistory.exportScope { fields.append("tracker:\(scope)") }
        return SHA256.hash(data: Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor @Observable
final class PlozziOSHomeWidgetPublisher {
    let store: HomeWidgetStore?
    private(set) var scope: String?
    private(set) var revision: UInt64 = 0
    struct Selection: Identifiable {
        let id: String
        let scope: String
    }
    var selection: Selection?
    @ObservationIgnored private var generation: UInt64 = 0
    private static let log = Logger(subsystem: "com.plozz.app", category: "home-widgets")

    init(store: HomeWidgetStore? = .shared) { self.store = store }

    func authorize(_ newScope: String?) {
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

    struct Input: Equatable {
        let scope: String
        let watching: [MediaItem]?
        let upcoming: [UpcomingRelease]?
        let language: String
    }

    func publish(_ input: Input, appModel: PlozziOSAppModel) async {
        guard let store, scope == input.scope, input.watching != nil || input.upcoming != nil else { return }
        generation &+= 1
        let ticket = generation
        let previous = await Task.detached(priority: .utility) { store.loadCurrent() }.value
        guard isCurrent() else { return }
        do {
            var existing = previous?.scope == input.scope ? previous : nil
            // The picker needs cards before the first widget is installed. Publish text and
            // warm art first so a slow poster request can't keep the first timeline blank.
            if existing == nil {
                let warm = await cards(fetchArtwork: false)
                guard isCurrent(), let saved = try await save(warm, replacing: nil) else { return }
                existing = saved
                guard [warm.watching, warm.upcoming].contains(where: {
                    $0.prefix(HomeWidgetStore.maximumVisibleCards).contains { $0.artwork == nil }
                }) else { return }
            }
            let enriched = await cards(fetchArtwork: true)
            guard isCurrent() else { return }
            _ = try await save(enriched, replacing: existing)
        } catch {
            if isCurrent() { Self.log.error("Could not publish Home widgets.") }
        }

        func cards(fetchArtwork: Bool) async -> PlozziOSHomeWidgetCards.Cards {
            await PlozziOSHomeWidgetCards.make(watching: input.watching ?? [], upcoming: input.upcoming ?? [],
                                               appModel: appModel, allowsArtworkFetch: fetchArtwork)
        }

        func save(_ cards: PlozziOSHomeWidgetCards.Cards, replacing existing: HomeWidgetSnapshot?) async throws -> HomeWidgetSnapshot? {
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
            // Caches, including the grant, can be reclaimed while the process remains alive.
            try store.authorize(input.scope)
            guard try store.install(staged, scope: input.scope) else { return nil }
            refreshWidgets()
            return snapshot
        }

        func isCurrent() -> Bool {
            !Task.isCancelled && ticket == generation && scope == input.scope && appModel.homeWidgetScope == input.scope
        }
    }

    private func refreshWidgets() {
        revision &+= 1
        WidgetCenter.shared.reloadTimelines(ofKind: HomeWidgetStore.watchingKind)
        WidgetCenter.shared.reloadTimelines(ofKind: HomeWidgetStore.upcomingKind)
    }
}

/// Keep widget observation out of the tab shell's body. Read only the bounded projection
/// and use SwiftUI task cancellation to supersede in-flight artwork when either feed changes.
struct PlozziOSWidgetPublication: View {
    let appModel: PlozziOSAppModel
    let home: HomeViewModel
    let upcomingScope: String
    @Environment(\.locale) private var locale

    var body: some View {
        @Bindable var publisher = appModel.homeWidgets
        let value = input
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .task(id: value, priority: .utility) {
                if let value { await appModel.homeWidgets.publish(value, appModel: appModel) }
            }
            .plozzFullScreenCover(item: $publisher.selection) { selection in
                NavigationStack {
                    Group {
                        if selection.scope != appModel.homeWidgetScope { Color.clear }
                        else if let releases = input?.upcoming {
                            if let release = releases.first(where: { PlozziOSHomeWidgetCards.upcomingID($0) == selection.id }) {
                                PlozziOSItemPage(appModel: appModel, item: release.item)
                            } else {
                                ContentUnavailableView("Title unavailable", systemImage: "calendar")
                            }
                        } else { ProgressView() }
                    }
                    .plozziOSItemNavigation(appModel: appModel)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { publisher.selection = nil }
                                .labelStyle(.iconOnly)
                        }
                    }
                }
            }
    }

    private var input: PlozziOSHomeWidgetPublisher.Input? {
        guard let scope = appModel.homeWidgets.scope, scope == appModel.homeWidgetScope else { return nil }
        let visibility = appModel.settings.homeVisibility.visibility
        let allowed: (MediaItem) -> Bool = { item in
            guard !visibility.disabledKeys.isEmpty else { return true }
            // A card of unknown provenance cannot prove it is outside a hidden library.
            let keys = item.homeVisibilityLibraryKeys
            return !keys.isEmpty && keys.isDisjoint(with: visibility.disabledKeys)
        }
        let watching = visibility.isGlobalRowEnabled(.continueWatching)
            ? home.confirmedContinueWatchingForExport.map { Array($0.lazy.filter(allowed).prefix(HomeWidgetStore.cardLimit)) }
            : []
        var upcoming: [UpcomingRelease]?
        if !visibility.isGlobalRowEnabled(.upcoming) { upcoming = [] }
        else if home.upcoming.scopeKey == upcomingScope, !home.upcoming.isLoading {
            let releases = home.homeReleases(for: home.state.value, visibility: visibility)
                .releases(including: visibility.upcomingCategories(for: .global(.upcoming)))
            upcoming = Array(releases.lazy.filter { allowed($0.item) }.prefix(HomeWidgetStore.cardLimit))
        }
        return .init(scope: scope, watching: watching, upcoming: upcoming, language: locale.identifier)
    }
}
#endif
