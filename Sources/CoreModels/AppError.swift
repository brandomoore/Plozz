import Foundation

public enum AppError: Error, Equatable, Sendable {
    case serverUnreachable
    case invalidResponse
    case unauthorized
    case profilePINRequired(accountID: String, revision: CredentialRevision)
    case accessRestricted
    case invalidCredentials
    case notFound
    /// Trakt's scrobble endpoint uses HTTP 409 for an already recorded play, which counts as
    /// success.
    case conflict
    case rateLimited(retryAfter: TimeInterval?)
    case quickConnectUnavailable
    case quickConnectExpired
    case cancelled
    case decoding
    case unknown(String)

    public var requiresSignIn: Bool {
        self == .unauthorized || self == .invalidCredentials
    }

    public var deniesLibraryAccess: Bool {
        if case .profilePINRequired = self { return true }
        return requiresSignIn || self == .accessRestricted
    }

    public var interruptsAccountReads: Bool {
        switch self {
        case .rateLimited, .unauthorized, .profilePINRequired, .cancelled: return true
        default: return false
        }
    }

    public var isTransportFailure: Bool {
        switch self {
        case .serverUnreachable, .cancelled, .unauthorized, .profilePINRequired, .rateLimited:
            return true
        case .invalidResponse, .invalidCredentials, .accessRestricted, .notFound, .conflict,
             .quickConnectUnavailable, .quickConnectExpired, .decoding, .unknown:
            return false
        }
    }

    public var userMessage: LocalizedStringResource {
        switch self {
        case .serverUnreachable:
            return LocalizedStringResource(
                "error.serverUnreachable",
                defaultValue: "Can’t reach the server. Check that it’s online and on the same network.",
                comment: "Shown when the app cannot connect to the user's media server."
            )
        case .rateLimited:
            return LocalizedStringResource(
                "error.rateLimited",
                defaultValue: "The service is asking us to slow down. Try again in a moment.",
                comment: "Shown when a server responds that too many requests have been made."
            )
        case .invalidResponse:
            return LocalizedStringResource(
                "error.invalidResponse",
                defaultValue: "The server sent an unexpected response.",
                comment: "Shown when the server replies with something the app cannot interpret."
            )
        case .unauthorized:
            return LocalizedStringResource(
                "error.unauthorized",
                defaultValue: "Your session has expired. Please sign in again.",
                comment: "Shown when the saved credentials are no longer accepted."
            )
        case .profilePINRequired:
            return "Unlock your Silo profile with its PIN."
        case .accessRestricted:
            return LocalizedStringResource(
                "error.accessRestricted",
                defaultValue: "The provider has blocked access. Check your subscription or contact the provider.",
                comment: "Shown when a stream provider explicitly blocks access, without rejecting the saved password."
            )
        case .invalidCredentials:
            return LocalizedStringResource(
                "error.invalidCredentials",
                defaultValue: "Incorrect username or password. Please try again.",
                comment: "Shown when a sign-in attempt is rejected."
            )
        case .notFound:
            return LocalizedStringResource(
                "error.notFound",
                defaultValue: "We couldn’t find what you were looking for.",
                comment: "Shown when a requested item no longer exists on the server."
            )
        case .conflict:
            return LocalizedStringResource(
                "error.conflict",
                defaultValue: "The server already has a newer version of this.",
                comment: "Shown when a local change clashes with newer server data."
            )
        case .quickConnectUnavailable:
            return LocalizedStringResource(
                "error.quickConnectUnavailable",
                defaultValue: "Quick Connect is turned off on this server. Enable it in the Jellyfin dashboard.",
                comment: "Shown when Jellyfin's Quick Connect sign-in feature is disabled server-side."
            )
        case .quickConnectExpired:
            return LocalizedStringResource(
                "error.quickConnectExpired",
                defaultValue: "The code expired. Request a new one to continue.",
                comment: "Shown when the Quick Connect sign-in code timed out."
            )
        case .cancelled:
            return LocalizedStringResource(
                "error.cancelled",
                defaultValue: "Cancelled.",
                comment: "Shown when the user cancelled the operation."
            )
        case .decoding:
            return LocalizedStringResource(
                "error.decoding",
                defaultValue: "We couldn’t read the server’s response.",
                comment: "Shown when the server's response could not be parsed."
            )
        case .unknown:
            return LocalizedStringResource(
                "error.unknown",
                defaultValue: "Something went wrong. Please try again.",
                comment: "Generic fallback shown when no more specific error applies."
            )
        }
    }
}

public enum CredentialRejection {
    public static func discardsStoredCredential(_ error: Error) -> Bool {
        switch error {
        case let error as AppError:
            switch error {
            case .unauthorized, .invalidCredentials:
                return true
            case .serverUnreachable, .invalidResponse, .accessRestricted, .profilePINRequired, .notFound, .conflict,
                 .quickConnectUnavailable, .quickConnectExpired, .cancelled,
                 .decoding, .unknown, .rateLimited:
                return false
            }
        case is CancellationError:
            return false
        default:
            return false
        }
    }
}
