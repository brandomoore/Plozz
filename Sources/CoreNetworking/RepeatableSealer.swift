import CryptoKit
import Foundation

public struct RepeatableSealer: Sendable {
    public static let identityLength = 12

    private let key: SymmetricKey
    private let nonceKey: SymmetricKey

    public init(key: SymmetricKey) {
        self.key = key
        nonceKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Data("Plozz.RepeatableSealer.nonce.v1".utf8), outputByteCount: 32
        )
    }

    public func seal(_ contents: Data, authenticating context: Data = Data()) throws -> Data {
        var digest = HMAC<SHA256>(key: nonceKey)
        withUnsafeBytes(of: UInt64(context.count).littleEndian) { digest.update(data: $0) }
        digest.update(data: context)
        digest.update(data: contents)
        let mac = digest.finalize()
        let nonce = try mac.withUnsafeBytes { raw in
            try AES.GCM.Nonce(data: UnsafeRawBufferPointer(start: raw.baseAddress, count: Self.identityLength))
        }
        let box = try AES.GCM.seal(contents, using: key, nonce: nonce, authenticating: context)
        var output = Data()
        output.reserveCapacity(Self.identityLength + box.ciphertext.count + box.tag.count)
        output.append(contentsOf: nonce)
        output.append(box.ciphertext)
        output.append(box.tag)
        return output
    }
}
