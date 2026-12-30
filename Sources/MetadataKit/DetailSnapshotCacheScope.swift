import Foundation
import CryptoKit
import CoreNetworking

/// Snapshots include sources and watch state. The scope must distinguish profiles, enabled
/// accounts, credential revisions and Plex Home users.
public struct DetailSnapshotCacheScope: Equatable, Sendable {
    public let profileID: String

    public let digest: String

    public var directoryComponent: String { digest }

    public init(profileID: String, identityMaterial: String) {
        self.profileID = profileID
        var hasher = SHA256()
        hasher.update(data: Data(profileID.utf8))
        hasher.update(data: Data([0x1f]))
        hasher.update(data: Data(identityMaterial.utf8))
        self.digest = DigestHex.encode(hasher.finalize())
    }
}
