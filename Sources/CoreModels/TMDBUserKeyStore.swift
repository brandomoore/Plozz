import Foundation
import os

public protocol TMDBUserKeyStoring: Sendable {
    func load() -> String?
    func save(_ token: String) throws
    func remove() throws
}

public struct TMDBUserKeyStore: TMDBUserKeyStoring {
    public static let account = "com.plozz.metadata.tmdbUserKey"

    private static let mutationRevisionLock = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    public static var mutationRevision: UInt64 {
        mutationRevisionLock.withLock { $0 }
    }

    private static func bumpMutationRevision() {
        mutationRevisionLock.withLock { $0 &+= 1 }
    }

    private let secureStore: SecureStoring

    public init(secureStore: SecureStoring) {
        self.secureStore = secureStore
    }

    public func load() -> String? {
        guard let raw = secureStore.string(for: Self.account) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func save(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try remove()
            return
        }
        try secureStore.setString(trimmed, for: Self.account)
        Self.bumpMutationRevision()
    }

    public func remove() throws {
        try secureStore.removeValue(for: Self.account)
        Self.bumpMutationRevision()
    }
}
