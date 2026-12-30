import Foundation

public struct MediaVersionInventoryLoader: Identifiable, Sendable {
    public let id: String
    public let load: @MainActor @Sendable () async throws -> [MediaVersion]

    public init(id: String, load: @escaping @MainActor @Sendable () async throws -> [MediaVersion]) {
        self.id = id
        self.load = load
    }
}
