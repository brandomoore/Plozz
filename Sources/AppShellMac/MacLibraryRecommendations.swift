#if os(macOS)
import CoreModels
import HomeBrowseKit
import SwiftUI

struct MacLibraryRecommendations: View {
    let owner: MacLibrary
    let section: MediaLibrary
    @Environment(MacSession.self) private var session
    @Environment(\.macBrowserPath) private var path
    @State private var rows: [LibrarySection]?
    @State private var failure: LocalizedStringResource?
    @State private var retry = UUID()

    private struct Request: Equatable {
        let revision: UUID?
        let history: UInt64
        let retry: UUID
    }

    var body: some View {
        let request = Request(revision: session.library?.revision, history: owner.playback.trackerWatchHistory.revision, retry: retry)
        let address = LibraryPresentationSettings.rowAddress(accountID: owner.account.id, libraryID: section.id)
        let visible = owner.homePresentation.settings.visibleRows(rows ?? [
            LibrarySection(id: "continueWatching", title: "Continue Watching", localizedTitle: "Continue Watching",
                           style: .landscape, items: []),
            LibrarySection(id: "recentlyAdded", title: "Recently Added", localizedTitle: "Recently Added", items: [])
        ], at: address)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                MacPageHeader(section.displayName)
                if let failure { MacBrowseFailure(message: failure) { retry = UUID() } }
                if rows == nil && visible.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else if visible.isEmpty && failure == nil {
                    ContentUnavailableView("No recommendations in this library.", systemImage: "film")
                }
                ForEach(visible) { row in
                    if row.id == "continueWatching" {
                        MacContinueWatchingRail(title: Text("Continue Watching"), items: row.items,
                            style: owner.home.continueWatchingArtworkStyle, details: owner.home.continueWatchingPlaybackDetails,
                            action: owner.home.continueWatchingAction,
                            openDetails: { path?.wrappedValue.append(MacTitleRoute(item: $0, opensSeries: true)) })
                    } else {
                        MacRail(title: row.localizedTitle ?? "Recommended", items: row.items,
                                customTitle: row.localizedTitle == nil ? row.title : nil,
                                appearance: .init(style: row.style == .landscape ? .landscape : .poster), captionView: .recommended)
                    }
                }
            }.padding(.vertical, MacPageLayout.verticalInset)
        }
        .task(id: request) {
            guard let root = session.library, root.source(owner.account.id) === owner, owner.authorized,
                  root.discoveryScope.allows(accountID: owner.account.id, libraryID: section.id) else {
                rows = []
                failure = AppError.accessRestricted.userMessage
                return
            }
            failure = nil
            if owner.playback.trackerWatchHistory.enabled { rows?.removeAll(where: \.isWatchHistory) }
            do {
                let result = try await root.recommendations(in: section, from: owner, retaining: rows ?? [])
                guard session.library === root, request.revision == root.revision,
                      request.history == owner.playback.trackerWatchHistory.revision else { return }
                rows = result.rows
                failure = result.failure?.userMessage
            } catch {
                guard !Task.isCancelled, session.library === root else { return }
                if (error as? AppError)?.interruptsAccountReads == true || rows == nil { rows = [] }
                failure = (error as? AppError)?.userMessage ?? "Couldn’t load this library."
            }
        }
    }
}

extension MacLibrary {
    func recommendations(in section: MediaLibrary, from owner: MacLibrary, retaining previous: [LibrarySection])
        async throws -> (rows: [LibrarySection], failure: AppError?) {
        let id = owner.account.id
        func check() throws {
            try Task.checkCancellation()
            guard source(id) === owner, owner.authorized, owner.viewer === viewer,
                  section.sourceAccountID == nil || section.sourceAccountID == id,
                  discoveryScope.allows(accountID: id, libraryID: section.id) else { throw AppError.accessRestricted }
        }
        try check()
        let snapshot = await LibraryRecommendationSnapshot.load(provider: owner.provider, libraryID: section.id,
                                                                 kind: section.kind, accountID: id)
        try check()
        let errors = [snapshot.recent.result.failureValue, snapshot.watching.result.failureValue, snapshot.hubs.result.failureValue]
            .compactMap { $0 }
        if let denial = errors.first(where: \.interruptsAccountReads) { throw denial }
        guard !snapshot.cancelled else { throw CancellationError() }
        let history = HomePendingHistory(await trackers?.pendingHomeMutations() ?? [])
        try check()
        let sections = snapshot.sections(provider: owner.provider, libraryID: section.id, accountID: id,
                                         retaining: previous, retainHistory: !owner.playback.trackerWatchHistory.enabled)
        let rows = sections.compactMap { value -> LibrarySection? in
            var row = value
            row.items.removeAll { item in
                !MacPlayerShelves.belongs(item, to: id)
                    || !discoveryScope.allows(accountID: id, libraryID: item.libraryID ?? section.id)
                    || (value.isWatchHistory && history.dismisses(item))
            }
            return row.items.isEmpty ? nil : row
        }
        return (rows, errors.first)
    }
}

private extension Result where Failure == any Error {
    var failureValue: AppError? {
        guard case .failure(let error) = self else { return nil }
        return LibrarySourceFailure.underlying(error) as? AppError ?? .serverUnreachable
    }
}
#endif
