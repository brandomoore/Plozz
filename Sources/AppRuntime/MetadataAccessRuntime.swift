import CoreModels
import CoreSecureStore
import Foundation
import MetadataKit
import os
#if canImport(Security)
import Security
#endif

public enum MetadataAccessRuntime {
    private struct CachedHouseholdToken: Sendable {
        var revision: UInt64
        var token: String?
        var expires: ContinuousClock.Instant?
    }

    private static let transientErrorLifetime: Duration = .seconds(30)
    private static let cachedToken = OSAllocatedUnfairLock<CachedHouseholdToken?>(initialState: nil)

    public static func currentConfig() -> MetadataProviderConfig {
        let revision = TMDBUserKeyStore.mutationRevision
        if let cached = cachedToken.withLock({ $0 }), cached.revision == revision,
           cached.expires.map({ ContinuousClock.now < $0 }) ?? true {
            return MetadataProviderConfig.resolved().withUserToken(cached.token)
        }
        let (token, expires) = readHouseholdToken(from: householdSecureStore)
        cachedToken.withLock { box in
            if TMDBUserKeyStore.mutationRevision == revision {
                box = CachedHouseholdToken(revision: revision, token: token, expires: expires)
            }
        }
        return MetadataProviderConfig.resolved().withUserToken(token)
    }

    static func currentConfig(base: MetadataProviderConfig, keyStore: TMDBUserKeyStore) -> MetadataProviderConfig {
        base.withUserToken(keyStore.load())
    }

    static func readHouseholdToken(from store: any SecureStoring) -> (token: String?, expires: ContinuousClock.Instant?) {
        do {
            let raw = try store.readString(for: TMDBUserKeyStore.account)
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            let token = trimmed?.isEmpty == false ? trimmed : nil
            return (token, nil)
        } catch {
            #if canImport(Security)
            if case KeychainError.unexpectedStatus(let status) = error, status == errSecInteractionNotAllowed {
                return (nil, ContinuousClock.now + transientErrorLifetime)
            }
            #endif
            return (nil, nil)
        }
    }

    private static var householdSecureStore: KeychainStore {
        KeychainStore(service: "com.plozz.app.household")
    }
}
