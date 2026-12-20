#if os(macOS)
import CoreModels
import Foundation
import Observation
import ProviderShare
import ShareRuntimeCore

@MainActor @Observable
final class MacShareArtworkLifecycle: ShareLocalArtworkCacheLifecycle {
    weak var root: MacLibrary?
    private var admitted: [String: CredentialRevision] = [:]

    func activate(_ scope: MediaShareWorkScope) {
        var next: [String: CredentialRevision] = [:]
        if let root, root.profileID == scope.profileID {
            for id in scope.accountKeys {
                guard let owner = root.source(id), owner.provider.kind == .mediaShare else { continue }
                next[id] = owner.account.credentialRevision
            }
        }
        for (id, revision) in admitted where next[id] != revision {
            retire(accountID: id, revision: revision)
        }
        admitted = next
    }

    func admits(_ owner: MacLibrary) -> Bool {
        admitted[owner.account.id] == owner.account.credentialRevision && root?.source(owner.account.id) === owner
    }

    func owner(for file: NetworkArtworkReference, in library: MacLibrary) -> MacLibrary? {
        guard let root,
              root.source(library.account.id) === library,
              let owner = library.source(file.accountID), owner.viewer === root.viewer,
              owner.account.credentialRevision == file.credentialRevision, admits(owner), owner.authorized else { return nil }
        return owner
    }

    func retire(accountID: String, revision: CredentialRevision) {
        guard admitted[accountID] == revision else { return }
        admitted[accountID] = nil
        guard let root else { return }
        for library in [root] + root.additional {
            library.artwork.purgeShare(accountID: accountID, revision: revision)
        }
    }

    func purge(accountID: String) async {
        if let revision = admitted[accountID] { retire(accountID: accountID, revision: revision) }
    }

    func purge(accountID: String, credentialRevision: CredentialRevision) async {
        retire(accountID: accountID, revision: credentialRevision)
    }

    // The Mac cache has no disk tier or background prefetches. Only mounted readers own transfers.
    func setPreferredAccountKeys(_ accountKeys: Set<String>, revision: UInt64) async {}
    func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) async {}
}

extension MacLibrary {
    func shareArtworkLoader(for file: NetworkArtworkReference) throws -> MediaShareArtworkLoader {
        guard let shares, let owner = shares.artwork.owner(for: file, in: self) else {
            throw AppError.accessRestricted
        }
        let resolver = MacShareResolver(base: shares.resolver, accountID: file.accountID,
                                        revision: file.credentialRevision) { [weak self, weak owner] in
            guard let self, let owner else { return false }
            return shares.artwork.owner(for: file, in: self) === owner
        }
        return MediaShareArtworkLoader(resolver: resolver, catalogCoordinator: shares.catalog)
    }
}
#endif
