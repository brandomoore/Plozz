#if canImport(SwiftUI)
import CoreModels
import CoreUI
import MDBListService
import Observation
import SwiftUI

@MainActor
@Observable
final class MDBListCatalogOperation {
    private(set) var running = false
    private(set) var failure: (any Error)?
    private var task: Task<Void, Never>?
    private var generation = 0

    func run<Value: Sendable>(
        _ service: MDBListService, connection: String,
        work: @escaping @MainActor (MDBListClient) async throws -> Value,
        apply: @escaping @MainActor (Value) -> Void
    ) {
        guard !running, service.connectionID == connection, service.permitsTracking() else { return }
        running = true
        failure = nil
        let token = generation
        task = Task {
            defer {
                if generation == token {
                    running = false
                    task = nil
                }
            }
            do {
                let result = try await service.withCatalogClient(connection: connection, work: work)
                guard generation == token, service.connectionID == connection, service.permitsTracking() else { return }
                apply(result)
            } catch is CancellationError {
                return
            } catch {
                guard generation == token, !Task.isCancelled,
                      service.connectionID == connection, service.permitsTracking() else { return }
                failure = error
            }
        }
    }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        running = false
        failure = nil
    }
}

struct MDBListCatalogStatus: View {
    let operation: MDBListCatalogOperation

    var body: some View {
        if operation.running { ProgressView() }
        if let failure = operation.failure {
            if let error = failure as? MDBListCatalogError {
                switch error {
                case .invalidLink:
                    Text("Use a public list link like https://mdblist.com/lists/username/list-name.")
                case .privateList:
                    Text("Choose private lists from My Lists instead.")
                case .invalidList:
                    Text("Check the list name and try again.")
                case .invalidPosition:
                    Text("Choose a position in the current list or move the title to the top or bottom.")
                case .missingTitle:
                    Text("MDBList couldn’t match this title.")
                case .unconfirmedWrite:
                    Text("MDBList didn’t confirm the change. Refresh before trying again.")
                case .invalidPage, .invalidRating:
                    Text("Refresh to get the latest MDBList data.")
                }
            } else {
                Text((failure as? AppError ?? .invalidResponse).userMessage)
            }
        }
    }
}
#endif
