import CoreModels
import CryptoKit
import Foundation

/// This key addresses both the saved record and its folder. Changing its format can orphan pinned
/// files across launches or upgrades.
public enum MediaIdentityKey {
    public static func string(for identity: MediaIdentity, versionID: String?) -> String {
        let base = string(for: identity)
        guard let versionID, !versionID.isEmpty else { return base }
        return "\(base)\u{1}ver\u{1}\(versionID)"
    }

    public static func string(for identity: MediaIdentity) -> String {
        switch identity {
        case let .external(source, value):
            return "ext\u{1}\(source)\u{1}\(value)"
        case let .title(normalizedTitle, year, kind):
            return "title\u{1}\(normalizedTitle)\u{1}\(year.map(String.init) ?? "")\u{1}\(kind.rawValue)"
        case let .sameItemID(id):
            return "same\u{1}\(id)"
        }
    }

    public static func folderName(for identity: MediaIdentity) -> String {
        folderName(forKey: string(for: identity))
    }

    public static func folderName(forKey key: String) -> String {
        folderName(forKey: key, maximumLength: 255)
    }

    static func folderName(forKey key: String, maximumLength: Int) -> String {
        let encoded = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard encoded.utf8.count > maximumLength else { return encoded }
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return "sha256.\(digest)"
    }
}
