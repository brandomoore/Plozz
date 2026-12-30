import Foundation
import CoreModels

public struct SeerConnection: Codable, Equatable, Sendable {
    public var baseURL: URL
    public var apiKey: String

    public init(baseURL: URL, apiKey: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
    }
}

public protocol SeerConnectionStoring: Sendable {
    func load() -> SeerConnection?
    func read() throws -> SeerConnection?
    func save(_ connection: SeerConnection) throws
    func clear() throws
}

public extension SeerConnectionStoring {
    func read() throws -> SeerConnection? { load() }
}

public final class HouseholdSeerConnectionStore: SeerConnectionStoring, @unchecked Sendable {
    private let secureStore: SecureStoring
    private let key: String

    public init(secureStore: SecureStoring, key: String = "seer.household.connection") {
        self.secureStore = secureStore
        self.key = key
    }

    public func load() -> SeerConnection? {
        guard let json = secureStore.string(for: key),
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SeerConnection.self, from: data)
    }

    public func read() throws -> SeerConnection? {
        guard let json = try secureStore.readString(for: key) else { return nil }
        return try JSONDecoder().decode(SeerConnection.self, from: Data(json.utf8))
    }

    public func save(_ connection: SeerConnection) throws {
        let data = try JSONEncoder().encode(connection)
        guard let json = String(data: data, encoding: .utf8) else {
            throw SeerConnectionStoreError.encodingFailed
        }
        try secureStore.setString(json, for: key)
    }

    public func clear() throws {
        try secureStore.removeValue(for: key)
    }
}

public enum SeerConnectionStoreError: Error, Equatable {
    case encodingFailed
}

public final class InMemorySeerConnectionStore: SeerConnectionStoring, @unchecked Sendable {
    private var connection: SeerConnection?
    private let lock = NSLock()

    public init(connection: SeerConnection? = nil) {
        self.connection = connection
    }

    public func load() -> SeerConnection? {
        lock.lock(); defer { lock.unlock() }
        return connection
    }

    public func save(_ connection: SeerConnection) throws {
        lock.lock(); defer { lock.unlock() }
        self.connection = connection
    }

    public func clear() throws {
        lock.lock(); defer { lock.unlock() }
        connection = nil
    }
}

// MARK: - Migration

public struct SeerConnectionMigrationResult: Equatable, Sendable {
    public var connection: SeerConnection?
    public var didPromote: Bool
    public var hadConflictingConnections: Bool
    public var promotedUserID: Int?

    public init(
        connection: SeerConnection? = nil,
        didPromote: Bool = false,
        hadConflictingConnections: Bool = false,
        promotedUserID: Int? = nil
    ) {
        self.connection = connection
        self.didPromote = didPromote
        self.hadConflictingConnections = hadConflictingConnections
        self.promotedUserID = promotedUserID
    }
}

public enum SeerConnectionMigration {
    @discardableResult
    public static func migrateIfNeeded(
        into household: SeerConnectionStoring,
        legacy: SeerCredentialStoring,
        namespaces: [String?]
    ) -> SeerConnectionMigrationResult {
        if let existing = household.load() {
            return SeerConnectionMigrationResult(connection: existing, didPromote: false)
        }

        var seen = Set<String>()
        var orderedNamespaces: [String?] = []
        for ns in namespaces {
            let sentinel = ns ?? "\u{0}<default>"
            if seen.insert(sentinel).inserted { orderedNamespaces.append(ns) }
        }

        var promoted: SeerCredentials?
        var conflicting = false
        var consumed: [String?] = []

        for ns in orderedNamespaces {
            legacy.setNamespace(ns)
            guard let creds = legacy.load() else { continue }
            consumed.append(ns)
            if promoted == nil {
                promoted = creds
            } else if creds.baseURL != promoted?.baseURL {
                conflicting = true
            }
        }

        guard let promoted else {
            return SeerConnectionMigrationResult(connection: nil, didPromote: false)
        }

        let connection = SeerConnection(baseURL: promoted.baseURL, apiKey: promoted.apiKey)
        do {
            try household.save(connection)
        } catch {
            return SeerConnectionMigrationResult(connection: nil, didPromote: false)
        }

        for ns in consumed {
            legacy.setNamespace(ns)
            try? legacy.clear()
        }

        return SeerConnectionMigrationResult(
            connection: connection,
            didPromote: true,
            hadConflictingConnections: conflicting,
            promotedUserID: promoted.userId
        )
    }
}
