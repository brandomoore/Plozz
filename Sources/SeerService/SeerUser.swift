import Foundation
import CoreModels

public struct SeerUser: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let subtitle: String?  // l10n:content — server-supplied email/username, not app copy
    public let avatarURL: URL?
    /// User IDs are server-local. A missing server identity means the mapping is unverified and
    /// cannot authorize a request.
    public let serverIdentity: SeerServerIdentity?

    public init(
        id: Int,
        name: String,
        subtitle: String? = nil, // l10n:content - server-supplied email or username
        avatarURL: URL? = nil,
        serverIdentity: SeerServerIdentity? = nil
    ) {  // l10n:content — see `subtitle` above
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.serverIdentity = serverIdentity
    }
}

extension SeerUser {
    static func from(
        _ dto: SeerUserDTO,
        baseURL: URL?,
        serverIdentity: SeerServerIdentity? = nil
    ) -> SeerUser {
        let name = [dto.displayName, dto.username, dto.plexUsername, dto.jellyfinUsername, dto.email]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "User \(dto.id)"

        let subtitleCandidate = [dto.email, dto.username]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && $0 != name })

        let avatar = dto.avatar.flatMap { raw -> URL? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
                return URL(string: trimmed)
            }
            guard let baseURL else { return nil }
            let path = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            return URL(string: path, relativeTo: baseURL)?.absoluteURL
        }

        return SeerUser(
            id: dto.id,
            name: name,
            subtitle: subtitleCandidate,
            avatarURL: avatar,
            serverIdentity: serverIdentity
        )
    }
}

// MARK: - Request outcome

public enum SeerRequestOutcome: Equatable, Sendable {
    case successElsewhere(LocalizedStringResource)
    case success(MediaAvailabilityStatus)
    case failure(SeerRequestFailure)
}

public enum SeerRequestFailure: Error, Equatable, Sendable {
    case mediaServer(AppError)
    case cancelled
    case signInRequired
    case noDefaults
    case unavailableSelection
    case preferenceSaveFailed
    case noPermission
    case quotaExceeded
    case alreadyRequested
    case invalidActingUser
    case mappingNeedsRelink
    case unreachable
    case unknown(String?)

    static func classify(status: Int, message: String?, actingUserSent: Bool) -> SeerRequestFailure {  // l10n:content — `message` is Overseerr's raw diagnostic text, used only for case-classification pattern matching
        let lowered = message?.lowercased() ?? ""
        func mentions(_ needles: String...) -> Bool { needles.contains { lowered.contains($0) } }

        switch status {
        case 409:
            return .alreadyRequested
        case 401:
            return actingUserSent ? .invalidActingUser : .unknown(message ?? "Seerr rejected the admin API key.")
        case 403:
            if mentions("quota", "limit") { return .quotaExceeded }
            if mentions("default", "no server", "no radarr", "no sonarr", "profile", "root folder") {
                return .noDefaults
            }
            return .noPermission
        default:
            if mentions("quota", "limit") { return .quotaExceeded }
            if mentions("default", "no server", "no radarr", "no sonarr", "profile", "root folder") {
                return .noDefaults
            }
            if mentions("permission", "not authorized", "forbidden") { return .noPermission }
            return .unknown(message)
        }
    }

    public var userMessage: LocalizedStringResource {
        switch self {
        case .mediaServer(.rateLimited): return "This user has reached their request limit."
        case .mediaServer(.conflict): return "Request unavailable. Refresh the title and try again."
        case .mediaServer(.unauthorized), .mediaServer(.accessRestricted):
            return "This user doesn’t have permission to make that request."
        case .mediaServer(let error): return error.userMessage
        case .cancelled:
            return "Request cancelled."
        case .signInRequired:
            return "Sign in to Seerr again."
        case .noDefaults:
            return "No default server or quality profile is configured for this user."
        case .unavailableSelection:
            return "The saved server or quality is unavailable. Update your Seerr settings in Plozz."
        case .preferenceSaveFailed:
            return "Couldn’t save the Seerr preferences."
        case .noPermission:
            return "This user doesn’t have permission to make that request."
        case .quotaExceeded:
            return "This user has reached their request limit."
        case .alreadyRequested:
            return "This title has already been requested."
        case .invalidActingUser:
            return "The linked Seerr user no longer exists. Update the profile mapping in Settings."
        case .mappingNeedsRelink:
            return "Relink this profile’s Seerr user in Settings before requesting."
        case .unreachable:
            return "Couldn’t reach the Seerr server."
        case let .unknown(message):
            if let message, !message.isEmpty {
                return "The request failed: \(message)"
            }
            return "The request failed."
        }
    }
}
