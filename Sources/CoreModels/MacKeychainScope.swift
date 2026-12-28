#if os(macOS)
import Foundation
import Security

/// Native Mac builds have separate profile containers, but the login Keychain
/// matches generic passwords by service/account across those containers.
package struct MacKeychainScope: Sendable {
    private let prefix: String
    package let installation: UUID

    package static let current = Self(bundle: Bundle.main.bundleIdentifier ?? "unbundled", defaults: .standard)

    package init(bundle: String, defaults: UserDefaults) {
        let marker = "com.plozz.mac.keychain.scope.v1"
        if let saved = defaults.string(forKey: marker), let id = UUID(uuidString: saved) {
            installation = id
        } else {
            installation = UUID()
            defaults.set(installation.uuidString, forKey: marker)
        }
        prefix = "\(bundle).\(installation.uuidString)."
    }

    package func apply(to query: inout [String: Any], service: String) {
        query[kSecAttrService as String] = prefix + service
    }
}
#endif
