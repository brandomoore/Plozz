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
        session.recordSearchSelection(selection, in: history.store)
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
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        guard isCurrent() else { return }
        let accounts = library.customRowAccounts
        let eligible = ([library] + library.additional).filter { $0.provider.kind != .subsonic }
        let model = SearchViewModel(
            accounts: accounts, limit: 100, debounceMilliseconds: 0,
            disabledLibraryKeys: { library.home.visibility.disabledKeys },
            libraryIsCurrent: { isCurrent() && accounts.allSatisfy { library.source($0.account.id)?.authorized == true } }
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
        case .loaded(let sections): results.sections = sections
        case .failed(let error): results.failure = error.userMessage
        case .empty: break
        case .idle, .loading: results.failure = "Search failed."
        }
        if incomplete, results.failure == nil { results.failure = "Some servers couldn’t be searched." }
        snapshot = (request, results)
    }
}
#endif
