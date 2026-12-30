import CryptoKit
import Foundation

public struct ProfileLock: Codable, Hashable, Sendable {
    public var salt: String
    public var verifier: String
    public var iterations: Int
    /// PIN reuse is advisory. The local verifier still controls entry even when Plex is
    /// unavailable.
    public var matchesPlexPIN: Bool

    public init(salt: String, verifier: String, iterations: Int, matchesPlexPIN: Bool = false) {
        self.salt = salt
        self.verifier = verifier
        self.iterations = iterations
        self.matchesPlexPIN = matchesPlexPIN
    }

    public static let defaultIterations = 120_000

    public static let pinLength = 4

    /// Locale-specific digits can make a saved PIN impossible to enter on another keyboard.
    public static func isValidPIN(_ pin: String) -> Bool {
        pin.count == pinLength && pin.allSatisfy(\.isASCII) && pin.allSatisfy(\.isNumber)
    }

    public static func make(
        pin: String,
        matchesPlexPIN: Bool = false,
        iterations: Int = ProfileLock.defaultIterations
    ) -> ProfileLock? {
        guard isValidPIN(pin) else { return nil }
        var saltBytes = Data(count: 16)
        for i in saltBytes.indices { saltBytes[i] = UInt8.random(in: .min ... .max) }
        let salt = saltBytes.base64EncodedString()
        return ProfileLock(
            salt: salt,
            verifier: derive(pin: pin, salt: salt, iterations: iterations),
            iterations: iterations,
            matchesPlexPIN: matchesPlexPIN
        )
    }

    public func matches(pin: String) -> Bool {
        guard Self.isValidPIN(pin) else { return false }
        let candidate = Self.derive(pin: pin, salt: salt, iterations: iterations)
        return Self.constantTimeEquals(candidate, verifier)
    }

    public func matchesOffMainActor(pin: String) async -> Bool {
        let verification = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return false }
            let matches = self.matches(pin: pin)
            return matches && !Task.isCancelled
        }
        let matches = await withTaskCancellationHandler {
            await verification.value
        } onCancel: {
            verification.cancel()
        }
        return matches && !Task.isCancelled
    }

    static func derive(pin: String, salt: String, iterations: Int) -> String {
        var digest = SHA256.hash(data: Data((salt + pin).utf8))
        for _ in 1 ..< max(1, iterations) {
            digest = SHA256.hash(data: Data(digest))
        }
        return Data(digest).base64EncodedString()
    }

    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}

/// An unrelated profile edit must not clear a newer lock. Give deletions their own revision to
/// distinguish them from records that predate lock revisions.
public struct ProfileLockRevision: Codable, Hashable, Sendable, Comparable {
    public var counter: Int64
    public var nonce: String

    public init(counter: Int64, nonce: String) {
        self.counter = counter
        self.nonce = nonce
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
        return lhs.nonce < rhs.nonce
    }

    public static func next(after revision: Self?) -> Self {
        Self(
            counter: (revision?.counter ?? 0) + 1,
            nonce: UUID().uuidString
        )
    }

    public static func legacy(for lock: ProfileLock) -> Self {
        Self(counter: 0, nonce: lock.verifier)
    }
}

public enum PlexPINValidationResult: Equatable, Sendable {
    case valid
    case invalid
    case unavailable
}
