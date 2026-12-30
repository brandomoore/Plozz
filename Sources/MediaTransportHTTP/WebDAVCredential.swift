import Foundation

public enum PasswordChallengeScheme: String, Sendable, CaseIterable {
    case basic
    case digest
}

public struct PasswordAuthPolicy: Sendable, Equatable {
    public let acceptedSchemes: Set<PasswordChallengeScheme>
    private let label: String  // l10n:content — internal debug label ("automatic"/"digestOnly"/…), used only in description

    private init(acceptedSchemes: Set<PasswordChallengeScheme>, label: String) {  // l10n:content — internal debug label, never displayed
        self.acceptedSchemes = acceptedSchemes
        self.label = label
    }

    public static let automatic = PasswordAuthPolicy(
        acceptedSchemes: [.digest, .basic],
        label: "automatic"
    )
    public static let digestOnly = PasswordAuthPolicy(
        acceptedSchemes: [.digest],
        label: "digestOnly"
    )
    public static let basicAllowed = PasswordAuthPolicy(
        acceptedSchemes: [.digest, .basic],
        label: "basicAllowed"
    )

    public func permits(_ scheme: PasswordChallengeScheme) -> Bool {
        acceptedSchemes.contains(scheme)
    }
}

extension PasswordAuthPolicy: CustomStringConvertible {
    public var description: String { "PasswordAuthPolicy.\(label)" }
}

public enum WebDAVCredential: Sendable {
    case anonymous
    case password(username: String, password: String, policy: PasswordAuthPolicy)
    case bearerToken(String)
}

extension WebDAVCredential: CustomStringConvertible {
    public var description: String {  // l10n:content — developer-facing debug description, never localized
        switch self {
        case .anonymous:
            return "WebDAVCredential.anonymous"
        case .password(_, _, let policy):
            return "WebDAVCredential.password(username: <redacted>, policy: \(policy), password: <redacted>)"
        case .bearerToken:
            return "WebDAVCredential.bearerToken(<redacted>)"
        }
    }
}

extension WebDAVCredential {
    func hasSameMaterial(as other: WebDAVCredential) -> Bool {
        switch (self, other) {
        case (.anonymous, .anonymous):
            return true
        case let (
            .password(lhsUsername, lhsPassword, lhsPolicy),
            .password(rhsUsername, rhsPassword, rhsPolicy)
        ):
            return lhsUsername == rhsUsername
                && lhsPassword == rhsPassword
                && lhsPolicy == rhsPolicy
        case let (.bearerToken(lhs), .bearerToken(rhs)):
            return lhs == rhs
        default:
            return false
        }
    }
}

public enum CredentialPreflight {
    public static func validate(credential: WebDAVCredential, origin: TransportOrigin) -> TransportError? {
        _ = (credential, origin)
        return nil
    }
}
