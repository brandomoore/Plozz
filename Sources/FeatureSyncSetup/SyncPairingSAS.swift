import Foundation
import CryptoKit

// MARK: - Short Authentication String (SAS) — MITM-resistant pairing auth
// The guest must commit before seeing the host key and nonce, then reveal last, so an intermediary
// cannot adjust a substituted key to force a matching code.

public enum SyncPairingSAS {
    private static let commitDomain = Data("plozz-sas-commit-v1".utf8)
    private static let sasDomain = Data("plozz-sas-digest-v1".utf8)

    public static func makeNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    public static func commitment(forGuestNonce nonce: Data) -> Data {
        var h = SHA256()
        h.update(data: commitDomain)
        h.update(data: nonce)
        return Data(h.finalize())
    }

    public static func verify(commitment: Data, matchesGuestNonce nonce: Data) -> Bool {
        let expected = Self.commitment(forGuestNonce: nonce)
        guard expected.count == commitment.count else { return false }
        return constantTimeEquals(expected, commitment)
    }

    public static func code(
        hostPublicKey: Data,
        hostNonce: Data,
        guestNonce: Data,
        ceremonyID: String
    ) -> String {
        var h = SHA256()
        h.update(data: sasDomain)
        h.update(data: lengthPrefixed(hostPublicKey))
        h.update(data: lengthPrefixed(hostNonce))
        h.update(data: lengthPrefixed(guestNonce))
        h.update(data: lengthPrefixed(Data(ceremonyID.utf8)))
        let digest = Array(h.finalize())
        let value = (UInt32(digest[0]) << 16 | UInt32(digest[1]) << 8 | UInt32(digest[2])) % 1_000_000
        return String(format: "%06u", value)
    }

    public static func grouped(_ code: String) -> String {
        guard code.count == 6 else { return code }
        let mid = code.index(code.startIndex, offsetBy: 3)
        return "\(code[code.startIndex..<mid]) \(code[mid...])"
    }

    private static func lengthPrefixed(_ data: Data) -> Data {
        var len = UInt32(data.count).bigEndian
        var out = Data(bytes: &len, count: 4)
        out.append(data)
        return out
    }

    private static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}
