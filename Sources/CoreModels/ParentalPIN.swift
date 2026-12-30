import Foundation

public struct ParentalPIN: Codable, Hashable, Sendable {
    public var salt: String
    public var verifier: String
    public var iterations: Int

    public init(salt: String, verifier: String, iterations: Int) {
        self.salt = salt
        self.verifier = verifier
        self.iterations = iterations
    }

    public static func make(
        pin: String,
        iterations: Int = ProfileLock.defaultIterations
    ) -> ParentalPIN? {
        guard ProfileLock.isValidPIN(pin) else { return nil }
        var saltBytes = Data(count: 16)
        for i in saltBytes.indices { saltBytes[i] = UInt8.random(in: .min ... .max) }
        let salt = saltBytes.base64EncodedString()
        return ParentalPIN(
            salt: salt,
            verifier: ProfileLock.derive(pin: pin, salt: salt, iterations: iterations),
            iterations: iterations
        )
    }

    public func matches(pin: String) -> Bool {
        guard ProfileLock.isValidPIN(pin) else { return false }
        let candidate = ProfileLock.derive(pin: pin, salt: salt, iterations: iterations)
        return ProfileLock.constantTimeEquals(candidate, verifier)
    }
}

public struct ParentalSwitchRequest: Equatable, Sendable {
    public let id = UUID()
    public var target: Profile
    public var error: LocalizedStringResource?

    public init(target: Profile, error: LocalizedStringResource? = nil) {
        self.target = target
        self.error = error
    }
}
