#if os(macOS)
import CoreModels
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
        var loading = true
        var failure: LocalizedStringResource?
    }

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
            let response = try await library.combined(onResults: { matches in
                guard isCurrent() else { return }
                self.snapshot = (request, Results(items: matches))
            }) { provider, id in
                try await provider.search(query: request.term, limit: 100,
                                          excludingLibraries: request.scope.disabledLibraryIDs(for: id))
            }
            guard isCurrent() else { return }
            snapshot = (request, Results(items: response.value, loading: false,
                                         failure: response.failures.isEmpty ? nil : "Some servers couldn’t be searched."))
        } catch {
            guard isCurrent() else { return }
            snapshot = (request, Results(loading: false, failure: (error as? AppError)?.userMessage ?? "Search failed."))
        }
    }
}
#endif
