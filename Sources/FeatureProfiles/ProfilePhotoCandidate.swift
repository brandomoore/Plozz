#if canImport(SwiftUI)
import Foundation
import CoreModels

struct EditorPhoto: Equatable {
    let url: String?
    let source: ProfilePhotoSource?

    init(url: String?, source: ProfilePhotoSource?) { self.url = url; self.source = source }
    init(_ candidate: ProfilePhotoCandidate) {
        self.init(url: candidate.imageURL.absoluteString, source: candidate.source)
    }

    func matches(_ candidate: ProfilePhotoCandidate) -> Bool {
        source.map { $0 == candidate.source } ?? (url == candidate.imageURL.absoluteString)
    }
}

public struct ProfilePhotoCandidate: Identifiable, Hashable, Sendable {
    public var id: String { sourceTag }
    public let providerLabel: String
    public let detailLabel: String
    public let imageURL: URL
    public let sourceTag: String
    public let source: ProfilePhotoSource?

    public init(providerLabel: String, detailLabel: String, imageURL: URL, sourceTag: String,
                source: ProfilePhotoSource? = nil) {
        self.providerLabel = providerLabel
        self.detailLabel = detailLabel
        self.imageURL = imageURL
        self.sourceTag = sourceTag
        self.source = source
    }

    public static func make(
        accounts: [Account],
        plexHomeUsersByAccount: [String: [PlexHomeUser]]
    ) -> [ProfilePhotoCandidate] {
        var out: [ProfilePhotoCandidate] = []

        for account in accounts {
            guard let url = account.displayPhotoURL, !isLikelyDefaultAvatar(url) else { continue }
            out.append(ProfilePhotoCandidate(
                providerLabel: account.server.provider.displayName,
                detailLabel: "\(account.userName) on \(account.server.name)",
                imageURL: url,
                sourceTag: "\(account.server.provider.rawValue).\(account.id)",
                source: .init(accountID: account.id)
            ))
        }

        for account in accounts where account.server.provider == .plex {
            let users = plexHomeUsersByAccount[account.id] ?? []
            for user in users {
                if user.id == account.userID && out.contains(where: { $0.source == .init(accountID: account.id) }) {
                    continue
                }
                guard let url = account.homePhotoURL(userID: user.id, fallback: user.avatarURL),
                      !isLikelyDefaultAvatar(url) else { continue }
                out.append(ProfilePhotoCandidate(
                    providerLabel: "Plex",
                    detailLabel: "\(user.name) on \(account.server.name)",
                    imageURL: url,
                    sourceTag: "plex.\(account.id).\(user.id)",
                    source: .init(accountID: account.id, homeUserID: user.id)
                ))
            }
        }

        return out
    }

    public static func isLikelyDefaultAvatar(_ url: URL) -> Bool {
        ServerProfilePhoto.isDefaultAvatar(url)
    }
}
#endif
