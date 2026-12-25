#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
#if !os(macOS)
import CoreUI
#endif
import MDBListService
import SharedRendering
import SwiftUI

public extension View {
    func mdbListDetailRatings(
        for item: MediaItem?, spoilers: SpoilerSettings, settings: DetailPageSettings? = nil,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) -> some View {
        modifier(MDBListDetailRatings(item: item, spoilers: spoilers, settings: settings, isCurrent: isCurrent))
    }
}

private struct MDBListDetailRatings: ViewModifier {
    let item: MediaItem?
    let spoilers: SpoilerSettings
    let settings: DetailPageSettings?
    let isCurrent: @MainActor () -> Bool
    @Environment(\.mdbListService) private var service
    #if !os(macOS)
    @Environment(\.detailHeaderSettings) private var header
    #endif
    @State private var personal = MDBListCatalogOperation()
    @State private var sources = MDBListCatalogOperation()
    @State private var loaded: Scope?
    @State private var state: MDBListTitleState?
    @State private var scores: [ExternalRating] = []

    private struct Scope: Equatable {
        let service: ObjectIdentifier
        let revision: UInt64
        let viewer: WatchMutationServerScope?
        let itemID: String
        let accountID: String?
        let title: MDBListTitleIdentity?
        let episode: MDBListHistoryExportTarget?
    }

    private var scope: Scope? {
        guard let item, isCurrent(), let service, let revision = service.validatedConnectionRevision,
              service.permitsTracking() else { return nil }
        let title = MDBListTitleIdentity(item)
        let episode = item.kind == .episode ? MDBListHistoryExportTarget(item: item) : nil
        guard title != nil || episode?.hasTMDbSeries == true else { return nil }
        return Scope(service: ObjectIdentifier(service), revision: revision, viewer: service.trackingViewerScope(),
                     itemID: item.id, accountID: item.sourceAccountID, title: title,
                     episode: episode)
    }

    private var visibility: MDBListRatingVisibility? {
        guard let item, !item.usesProviderRatings else { return nil }
        #if os(macOS)
        let preferences = settings ?? .default
        #else
        let preferences = settings ?? header?.settings ?? .default
        #endif
        return MDBListRatingVisibility(item: item, settings: preferences, spoilers: spoilers)
    }

    func body(content: Content) -> some View {
        let current = scope
        let visible = visibility
        let showScores = visible?.allowsScores == true
        let active = current != nil && loaded == current
        content
            .environment(\.personalRatingMenu, current.flatMap { menu(for: $0) })
            .environment(\.supplementalRatings, active ? visible?.visibleScores(scores) ?? [] : [])
            .environment(\.detailInformationRatings, active
                ? visible?.informationScores(scores, existing: item?.ratings ?? []) : nil)
            .task(id: current) {
                guard !Task.isCancelled else { return }
                reset()
                guard let current, current == scope else { return }
                loaded = current
                refresh(current)
            }
            .onChange(of: showScores) { _, enabled in
                sources.cancel()
                scores = []
                if enabled, let current { loadScores(current) }
            }
            .onDisappear { reset() }
    }

    private func reset() {
        personal.cancel()
        sources.cancel()
        loaded = nil
        state = nil
        scores = []
    }

    private func menu(for key: Scope) -> PersonalRatingMenu? {
        guard key == loaded, let title = key.title else { return nil }
        let watchlisted = title.kind == .episode ? nil : state?.watchlist
        return PersonalRatingMenu(
            rating: state?.personalRating, running: personal.running || (state == nil && personal.failure == nil),
            failure: personal.failureMessage,
            setRating: { value in
                update(key) { try await $0.setRating(value, for: title) }
            },
            retry: { refresh(key) },
            watchlisted: watchlisted,
            toggleWatchlist: {
                guard let watchlisted else { return }
                update(key, changesWatchlist: true) {
                    try await $0.setWatchlisted(!watchlisted, tmdbID: title.tmdbID, kind: title.kind)
                }
            }
        )
    }

    private func refresh(_ key: Scope) {
        update(key)
        loadScores(key)
    }

    private func loadScores(_ key: Scope) {
        guard loaded == key, scope == key, isCurrent(), let service, let connection = service.connectionID,
              let item, visibility?.allowsScores == true else { return }
        sources.run(service, connection: connection) { client -> [ExternalRating] in
            do {
                return try await service.detailScores(for: item, client: client)
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    let code = HandoffDiagnostics.errorCode(error as? AppError ?? .invalidResponse)
                    PlozzLog.networking.error("MDBList detail scores unavailable: \(code)")
                }
                throw error
            }
        } apply: { result in
            guard loaded == key, scope == key, isCurrent() else { return }
            for rating in result where rating.source == .provider {
                service.observedRatingProviders[RatingProviderID(rating)] = rating.displayName
            }
            scores = result
        }
    }

    private func update(
        _ key: Scope, changesWatchlist: Bool = false,
        write: (@MainActor (MDBListClient) async throws -> Void)? = nil
    ) {
        guard loaded == key, scope == key, let title = key.title, let service, let connection = service.connectionID else { return }
        personal.run(service, connection: connection) { client in
            guard loaded == key, scope == key, isCurrent() else { throw CancellationError() }
            try await write?(client)
            return try await client.titleState(for: title)
        } apply: { result in
            guard loaded == key, scope == key, isCurrent() else { return }
            state = result
            if changesWatchlist {
                if service.isWatchlistEnabled { service.onConnectionChanged?() }
                NotificationCenter.default.post(name: .mdbListCatalogDidChange, object: nil)
            }
        }
    }
}
#endif
