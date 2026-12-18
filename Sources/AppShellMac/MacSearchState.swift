#if os(macOS)
import CoreModels
import FeatureSearchCore
import Foundation
import Observation
import SeerService

/// The browser lives for one signed-in library, unlike its replaceable destination stacks.
@MainActor @Observable
final class MacSearchState {
    struct Request: Equatable, Sendable {
        let term: String
        let scope: LibraryMatchScope
        let library: ObjectIdentifier
        let revision: UUID
        let attempt: UUID
        let discovery: MacDiscovery.Audience?
        let requestsRevision: Int?
        let offline: Bool
    }

    struct Results {
        var sections: [SearchSection] = []
        var loading = true
        var failure: LocalizedStringResource?

        var items: [MediaItem] { sections.first?.items ?? [] }
        var people: [SearchPerson] { sections.first?.people ?? [] }

        var scopes: [SearchSection.Kind] {
            let kinds = SearchSection.scopes(in: sections)
            if sections.count == 2, sections[1].items.count == items.count,
               sections[1].people.count == people.count { return [.topResults] }
            return kinds
        }
    }

    var selection: SearchSection.Kind = .topResults

    var query = "" {
        didSet {
            let next = LibrarySearchQuery(query).text
            guard next != term else { return }
            term = next
            invalidate()
        }
    }
    private var term = ""
    private var attempt = UUID()
    private var snapshot: (request: Request, results: Results)?
    private var loadedModel: SearchViewModel?

    func invalidate() {
        attempt = UUID()
        snapshot = nil
        loadedModel = nil
        selection = .topResults
    }

    func request(in library: MacLibrary) -> Request {
        let discovery = library.searchDiscovery
        return Request(term: term, scope: library.discoveryScope, library: ObjectIdentifier(library),
                       revision: library.revision, attempt: attempt, discovery: discovery?.audience,
                       requestsRevision: discovery?.seer.personalRequestsRevision, offline: OfflineMode.shared.isEnabled)
    }

    func record(_ selection: RecentSearchResult, for request: Request, in library: MacLibrary, session: MacSession) -> Bool {
        guard request == self.request(in: library), let history = session.searchHistory(for: library) else { return false }
        let current = results(for: request, in: library)
        switch selection {
        case .item(let item):
            guard current.sections.contains(where: { $0.items.contains(item) }) else { return false }
        case .person(let person):
            guard current.people.contains(person) else { return false }
        }
        session.recordSearchSelection(selection, in: history.store)
        return true
    }

    func results(for request: Request, in library: MacLibrary) -> Results {
        guard library.active, request == self.request(in: library), let snapshot, snapshot.request == request else {
            return Results()
        }
        var results = snapshot.results
        if let enriched = loadedModel?.state.value { results.sections = enriched }
        let ids = Set(([library] + library.additional).filter(\.authorized).map(\.account.id))
        let outside = Set(results.sections.first { $0.kind == .notInLibrary }?.items.map(\.stablePresentationID) ?? [])
        var incomplete = false
        results.sections = results.sections.compactMap { section in
            let visible = Set(library.visibleSearchItems(section.items).map(\.stablePresentationID))
            let items = section.items.filter {
                visible.contains($0.stablePresentationID) ||
                    (request.discovery != nil && $0.sourceAccountID == nil && !$0.locallyValidatedPlayableSource
                        && outside.contains($0.stablePresentationID))
            }
            let people = section.people.filter {
                ($0.accountID != nil || request.discovery != nil) && $0.sources.nativeIDs.keys.allSatisfy(ids.contains)
            }
            if items.count != section.items.count || people.count != section.people.count { incomplete = true }
            guard !items.isEmpty || !people.isEmpty || section.kind == .topResults else { return nil }
            return SearchSection(kind: section.kind, items: items, people: people)
        }
        if incomplete { results.failure = "Some servers couldn’t be searched." }
        return results
    }

    func load(_ request: Request, in library: MacLibrary) async {
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self, weak library] in
            guard let self, let library else { return false }
            return !Task.isCancelled && library.active && request == self.request(in: library)
        }
        guard isCurrent(), !request.term.isEmpty else { return }
        let previous = results(for: request, in: library)
        guard previous.loading || previous.failure != nil else { return }
        loadedModel = nil
        guard !request.offline else {
            snapshot = (request, Results(loading: false, failure: "Unavailable in Offline Mode."))
            return
        }
        snapshot = (request, Results(sections: previous.sections))
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        guard isCurrent() else { return }
        let accounts = library.customRowAccounts
        let eligible = ([library] + library.additional).filter { $0.provider.kind != .subsonic }
        let search: (@Sendable (String) async throws -> MediaSearchPage)?
        let availability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
        if let seer = library.searchDiscovery?.seer, seer.isConfigured {
            search = { @MainActor term in
                guard isCurrent() else { throw CancellationError() }
                let page = try await seer.searchWithPeople(term)
                guard isCurrent() else { throw CancellationError() }
                return page
            }
            availability = { @MainActor item in
                guard isCurrent() else { return nil }
                let result = await seer.requestAvailability(for: item)
                return isCurrent() ? result : nil
            }
        } else {
            search = nil
            availability = nil
        }
        let index = library.trackers?.identityIndex
        let model = SearchViewModel(
            accounts: accounts, limit: 100, debounceMilliseconds: 0,
            identitySources: index?.identitySourcesProvider ?? { @Sendable _ in [] },
            titleIndex: index?.identitySnapshotStore,
            disabledLibraryKeys: { library.home.visibility.disabledKeys },
            libraryIsCurrent: { isCurrent() && accounts.allSatisfy { library.source($0.account.id)?.authorized == true } },
            seerSearch: search, seerRequestAvailability: availability
        )
        model.query = request.term
        let titles = library.visibleSearchItems(library.recent + library.continuing)
        await model.search(knownTitles: titles) { sections in
            guard isCurrent() else { return }
            self.snapshot = (request, Results(sections: sections))
        }
        guard isCurrent() else { return }
        let incomplete = accounts.count != eligible.count || library.unavailableSource || model.hasSourceFailures
        var results = Results(loading: false)
        switch model.state {
        case .loaded(let sections):
            results.sections = sections
            loadedModel = model
        case .failed(let error): results.failure = error.userMessage
        case .empty: break
        case .idle, .loading: results.failure = "Search failed."
        }
        if incomplete, results.failure == nil { results.failure = "Some servers couldn’t be searched." }
        if model.discoveryFailed, results.failure == nil { results.failure = "Couldn’t search Seerr." }
        snapshot = (request, results)
    }
}
#endif
