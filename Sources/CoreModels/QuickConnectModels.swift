import Foundation

public struct QuickConnectChallenge: Hashable, Sendable {
    public var secret: String
    public var userCode: String
    public var isAuthenticated: Bool

    public init(secret: String, userCode: String, isAuthenticated: Bool) {
        self.secret = secret
        self.userCode = userCode
        self.isAuthenticated = isAuthenticated
    }
}

extension QuickConnectChallenge: CustomStringConvertible {
    public var description: String {  // l10n:content — developer-facing diagnostic
        "QuickConnectChallenge(code: \(userCode), authenticated: \(isAuthenticated), secret: <redacted>)"
    }
}
