import Foundation
import CryptoKit
import CoreModels

// MARK: - Sync pairing crypto (config + optional credentials, E2E)

public struct SyncPairingContext: Codable, Hashable, Sendable {
    public var ceremonyID: String
    public var expiresAtEpoch: Int
    public var protocolVersion: Int
    public var kind: String

    public static let currentProtocolVersion = 1
    public static let setupKind = "sync-setup-v1"

    public init(
        ceremonyID: String = UUID().uuidString,
        ttlSeconds: Int = 120,
        now: Date = Date(),
        protocolVersion: Int = SyncPairingContext.currentProtocolVersion,
        kind: String = SyncPairingContext.setupKind
    ) {
        self.ceremonyID = ceremonyID
        self.expiresAtEpoch = Int(now.timeIntervalSince1970) + ttlSeconds
        self.protocolVersion = protocolVersion
        self.kind = kind
    }

    public func isExpired(now: Date = Date()) -> Bool {
        Int(now.timeIntervalSince1970) > expiresAtEpoch
    }

    fileprivate func infoData() throws -> Data {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return try enc.encode(self)
    }
}

public struct SealedSyncPayload: Codable, Hashable, Sendable {
    public var encapsulatedKey: Data
    public var ciphertext: Data
    public var context: SyncPairingContext
    public init(encapsulatedKey: Data, ciphertext: Data, context: SyncPairingContext) {
        self.encapsulatedKey = encapsulatedKey
        self.ciphertext = ciphertext
        self.context = context
    }
}

public enum SyncPairingError: Error, Equatable {
    case expiredContext
    case kindMismatch
    case decryptionFailed
    case notConfirmed
    case commitmentMismatch
}

public struct SyncPairingIdentity: Sendable {
    public let privateKey: Curve25519.KeyAgreement.PrivateKey
    public var publicKeyData: Data { privateKey.publicKey.rawRepresentation }
    public init() { self.privateKey = Curve25519.KeyAgreement.PrivateKey() }
    public init(privateKey: Curve25519.KeyAgreement.PrivateKey) { self.privateKey = privateKey }
}

public enum SyncPairingCrypto {
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private static let aad = Data("plozz-sync-pairing-v1".utf8)

    public static func seal(
        _ bundle: SyncTransferBundle,
        toPublicKey publicKeyData: Data,
        context: SyncPairingContext
    ) throws -> SealedSyncPayload {
        guard context.kind == SyncPairingContext.setupKind else { throw SyncPairingError.kindMismatch }
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKeyData)
        let info = try context.infoData()
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: info)
        let plaintext = try JSONEncoder().encode(bundle)
        let ct = try sender.seal(plaintext, authenticating: aad)
        return SealedSyncPayload(encapsulatedKey: sender.encapsulatedKey, ciphertext: ct, context: context)
    }

    public static func open(
        _ payload: SealedSyncPayload,
        with identity: SyncPairingIdentity,
        now: Date = Date()
    ) throws -> SyncTransferBundle {
        guard payload.context.kind == SyncPairingContext.setupKind else { throw SyncPairingError.kindMismatch }
        guard !payload.context.isExpired(now: now) else { throw SyncPairingError.expiredContext }
        let info = try payload.context.infoData()
        do {
            var recipient = try HPKE.Recipient(
                privateKey: identity.privateKey, ciphersuite: suite,
                info: info, encapsulatedKey: payload.encapsulatedKey
            )
            let pt = try recipient.open(payload.ciphertext, authenticating: aad)
            return try JSONDecoder().decode(SyncTransferBundle.self, from: pt)
        } catch let e as SyncPairingError {
            throw e
        } catch {
            throw SyncPairingError.decryptionFailed
        }
    }
}
