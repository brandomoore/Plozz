#if os(macOS)
import CoreModels
import FeatureSearchCore
import Foundation
import Observation

/// The browser lives for one signed-in library, unlike its replaceable destination stacks.
@MainActor @Observable
final class MacSearchState {
    struct Request: Equatable, Sendable {
        let term: String
        let scope: LibraryMatchScope
        let library: ObjectIdentifier
        let revision: UUID
        let attempt: UUID
    }

    struct Results {
        var items: [MediaItem] = []
        var people: [SearchPerson] = []
        var loading = true
        var failure: LocalizedStringResource?
    }

    var peopleOnly = false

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

    func invalidate() {
        attempt = UUID()
        snapshot = nil
        peopleOnly = false
    }

    func request(in library: MacLibrary) -> Request {
        Request(term: term, scope: library.discoveryScope, library: ObjectIdentifier(library),
                revision: library.revision, attempt: attempt)
    }

    func results(for request: Request, in library: MacLibrary) -> Results {
        guard library.active, request == self.request(in: library), let snapshot, snapshot.request == request else {
            return Results()
        }
        var results = snapshot.results
        let visible = library.visibleSearchItems(results.items)
        if visible.count != results.items.count {
            results.items = visible
            results.failure = "Some servers couldn’t be searched."
        }
        if !results.people.isEmpty {
            let ids = Set(([library] + library.additional).filter(\.authorized).map(\.account.id))
            results.people.removeAll { !$0.sources.nativeIDs.keys.allSatisfy(ids.contains) }
        }
        return results
    }

    func load(_ request: Request, in library: MacLibrary) async {
        let isCurrent: @MainActor @Sendable () -> Bool = {
            !Task.isCancelled && library.active && request == self.request(in: library)
        }
        guard isCurrent(), !request.term.isEmpty else { return }
        let previous = results(for: request, in: library)
        guard previous.loading || previous.failure != nil else { return }
        snapshot = (request, Results(items: previous.items))
        do {
            try await Task.sleep(for: .milliseconds(120))
            guard isCurrent() else { return }
            let people = PersonMatches()
            let response = try await library.combined(onResults: { matches in
                guard isCurrent() else { return }
                self.snapshot = (request, Results(items: matches))
            }) { provider, id in
                let page = try await provider.searchIncludingCredits(query: request.term, limit: 100,
                                                                    excludingLibraries: request.scope.disabledLibraryIDs(for: id))
                try Task.checkCancellation()
                await people.add(page, account: id, scope: request.scope)
                return page.items
            }
            guard isCurrent() else { return }
            let owners = ([library] + library.additional).filter(\.authorized).map(\.account.id)
            let titles = library.visibleSearchItems(response.value)
            let ranked = await people.ranked(term: request.term, owners: owners, titles: titles)
            guard isCurrent() else { return }
            snapshot = (request, Results(items: ranked?.items ?? titles, people: ranked?.people ?? [], loading: false,
                                         failure: response.failures.isEmpty ? nil : "Some servers couldn’t be searched."))
        } catch {
            guard isCurrent() else { return }
            snapshot = (request, Results(loading: false, failure: (error as? AppError)?.userMessage ?? "Search failed."))
        }
    }

    private actor PersonMatches {
        private var candidates: [String: [SearchPerson]] = [:]

        func add(_ page: MediaSearchPage, account: String, scope: LibraryMatchScope) {
            guard !page.people.isEmpty else { return }
            var admitted = page
            admitted.items = page.items.filter {
                scope.allows(accountID: account, libraryID: $0.libraryID)
                    && MacPlayerShelves.belongs($0, to: account)
            }
            let visible = Set(admitted.items.flatMap(\.people).map(\.id))
            admitted.people.removeAll { !visible.contains($0.id) && page.omittedCreditWorkIDs[$0.id]?.isEmpty != false }
            candidates[account] = SearchPerson.candidates(in: admitted, accountID: account)
        }

        func ranked(term: String, owners: [String], titles: [MediaItem]) -> SearchSection? {
            let query = LibrarySearchQuery(term)
            let people = SearchPerson.matches(owners.flatMap { candidates[$0] ?? [] }, query: query, limit: 100)
            guard !people.isEmpty else { return nil }
            return SearchSection.rankedSections(library: titles, discovery: [], query: query, limit: 100, people: people).first
        }
    }
}
#endif
