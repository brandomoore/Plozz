#if canImport(SwiftUI)
import CoreModels
import MDBListService
import Observation
import SwiftUI

@MainActor
@Observable
package final class MDBListCatalogOperation {
    package init() {}
    package private(set) var running = false
    package private(set) var failure: (any Error)?
    private var task: Task<Void, Never>?
    private var generation = 0

    package func run<Value: Sendable>(
        _ service: MDBListService, connection: String,
        work: @escaping @MainActor (MDBListClient) async throws -> Value,
        apply: @escaping @MainActor (Value) -> Void
    ) {
        run(service, connection: connection, work: {
            try await service.withCatalogClient(connection: connection, work: work)
        }, apply: apply)
    }

    func resolveLink(
        _ input: String, service: MDBListService, connection: String?,
        apply: @escaping @MainActor (MDBListLinkSelection) -> Void
    ) {
        run(service, connection: connection, work: { try await service.resolveListLink(input) }, apply: apply)
    }

    private func run<Value: Sendable>(
        _ service: MDBListService, connection: String?,
        work: @escaping @MainActor () async throws -> Value,
        apply: @escaping @MainActor (Value) -> Void
    ) {
        guard !running, service.connectionID == connection, service.permitsTracking() else { return }
        let revision = service.connectionRevision
        let isCurrent = {
            service.connectionRevision == revision && service.connectionID == connection && service.permitsTracking()
        }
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
                guard generation == token, isCurrent() else { return }
                let result = try await work()
                guard generation == token, isCurrent() else { return }
                apply(result)
            } catch is CancellationError {
                return
            } catch {
                guard generation == token, !Task.isCancelled, isCurrent() else { return }
                failure = error
            }
        }
    }

    package func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        running = false
        failure = nil
    }
}

package struct MDBListCatalogStatus: View {
    let operation: MDBListCatalogOperation
    package init(operation: MDBListCatalogOperation) { self.operation = operation }

    package var body: some View {
        if operation.running { ProgressView() }
        if let failure = operation.failure {
            if let error = failure as? MDBListCatalogError {
                switch error {
                case .invalidLink:
                    Text("Use a public list link like https://mdblist.com/lists/username/list-name.")
                case .privateList:
                    Text("Choose private lists from My Lists instead.")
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
