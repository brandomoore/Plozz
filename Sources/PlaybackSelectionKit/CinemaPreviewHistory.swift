import CoreModels
import CryptoKit
import Foundation

/// Device-local trailer completions. A clip ID can be a share path, so persist only
/// digests. Adding or removing another account must not reset this viewer.
@MainActor
struct CinemaPreviewHistory {
    let profileID: String
    let defaults: UserDefaults

    func contains(clipID: String, on account: ResolvedAccount) -> Bool {
        let key = key(for: account)
        return defaults.stringArray(forKey: key)?.contains(digest(key + clipID)) == true
    }

    func record(clipID: String, on account: ResolvedAccount) {
        let key = key(for: account)
        let clip = digest(key + clipID)
        var clips = defaults.stringArray(forKey: key) ?? []
        clips.removeAll { $0 == clip }
        clips.append(clip)
        defaults.set(Array(clips.suffix(512)), forKey: key)
    }

    private func key(for account: ResolvedAccount) -> String {
        let viewer = WatchMutationServerScope(profileID: profileID, resolvedAccounts: [account])
        return "com.plozz.cinemaPreviewHistory.v1." + digest(viewer.persistenceKey)
    }

    private func digest(_ value: String) -> String {
        DigestHex.encode(SHA256.hash(data: Data(value.utf8)))
    }
}
