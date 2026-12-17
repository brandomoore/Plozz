#if os(macOS)
import CoreModels
import CoreNetworking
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

    func invalidate() {
        attempt = UUID()
        snapshot = nil
        selection = .topResults
    }

    func request(in library: MacLibrary) -> Request {
        Request(term: term, scope: library.discoveryScope, library: ObjectIdentifier(library),
                revision: library.revision, attempt: attempt)
    }

    func record(_ selection: RecentSearchResult, for request: Request, in library: MacLibrary, session: MacSession) -> Bool {
        guard request == self.request(in: library), let history = session.searchHistory(for: library) else { return false }
        let current = results(for: request, in: library)
        switch selection {
        case .item(let item):
            guard current.items.contains(where: { $0.stablePresentationID == item.stablePresentationID }) else { return false }
        case .person(let person):
            guard current.people.contains(person) else { return false }
        }
        do {
            try history.store.record(selection)
        } catch {
            PlozzLog.app.error("Could not save local search selection.")
            session.failure = "Couldn’t save recent searches."
        }
        return true
    }

    func results(for request: Request, in library: MacLibrary) -> Results {
        guard library.active, request == self.request(in: library), let snapshot, snapshot.request == request else {
            return Results()
        }
        var results = snapshot.results
        let visible = library.visibleSearchItems(results.items)
        var people = results.people
        if !results.people.isEmpty {
            let ids = Set(([library] + library.additional).filter(\.authorized).map(\.account.id))
            people.removeAll { !$0.sources.nativeIDs.keys.allSatisfy(ids.contains) }
        }
        if visible.count != results.items.count || people.count != results.people.count {
            results.sections = SearchSection.rankedSections(library: visible, discovery: [],
                query: LibrarySearchQuery(request.term), limit: 100, people: people)
            results.failure = "Some servers couldn’t be searched."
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
        snapshot = (request, Results(sections: previous.sections))
        do {
            try await Task.sleep(for: .milliseconds(120))
            guard isCurrent() else { return }
            let people = PersonMatches()
            let response = try await library.combined(onResults: { matches in
                guard isCurrent() else { return }
                self.snapshot = (request, Results(sections: [.init(kind: .topResults, items: matches)]))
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
            snapshot = (request, Results(sections: ranked, loading: false,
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

        func ranked(term: String, owners: [String], titles: [MediaItem]) -> [SearchSection] {
            let query = LibrarySearchQuery(term)
            let people = SearchPerson.matches(owners.flatMap { candidates[$0] ?? [] }, query: query, limit: 100)
            return SearchSection.rankedSections(library: titles, discovery: [], query: query, limit: 100, people: people)
        }
    }
}
#endif
