import Foundation
import CoreModels

// MARK: - Pairing invite, short code + bidirectional link

public struct SyncPairingInvite: Codable, Hashable, Sendable {
    public var serviceName: String
    public var publicKeyData: Data
    public var context: SyncPairingContext
    public let firstRunCaseID: UUID?

    public init(
        serviceName: String, publicKeyData: Data, context: SyncPairingContext,
        installation: AppInstallation = .current
    ) {
        self.serviceName = serviceName
        self.publicKeyData = publicKeyData
        self.context = context
        firstRunCaseID = installation.firstRunCaseID
    }

    /// Keep the invite in the URL fragment so the browser never sends it to the web server.
    public func encoded() -> String {
        let installation = firstRunCaseID.map(AppInstallation.firstRun) ?? .standard
        return installation.pairingURLPrefix + encodedPayload()
    }

    public func encodedPayload() -> String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static let universalLinkPrefix = "https://plozz.app/pair#"
    public static let legacyScheme = "plozz-pair://"

    public static func decode(
        _ string: String, installation: AppInstallation = .current
    ) -> SyncPairingInvite? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload: String?
        if installation.firstRunCaseID != nil, trimmed.hasPrefix(installation.pairingURLPrefix) {
            payload = String(trimmed.dropFirst(installation.pairingURLPrefix.count))
        } else {
            payload = extractPayload(trimmed)
        }
        guard let payload else { return nil }
        var b64 = payload
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        guard let invite = try? JSONDecoder().decode(SyncPairingInvite.self, from: data),
              invite.firstRunCaseID == installation.firstRunCaseID else { return nil }
        return invite
    }

    private static func extractPayload(_ string: String) -> String? {
        if string.hasPrefix(legacyScheme) {
            return String(string.dropFirst(legacyScheme.count))
        }
        if let scheme = URL(string: string)?.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            if let comps = URLComponents(string: string) {
                if let frag = comps.fragment, !frag.isEmpty { return frag }
                if let d = comps.queryItems?.first(where: { $0.name == "d" })?.value,
                   !d.isEmpty { return d }
            }
            return nil
        }
        if !string.contains("://") && !string.contains("/") { return string }
        return nil
    }
}

public enum SyncPairingCode {
    private static let alphabet = Array("ABCDEFGHJKMNPQRSTVWXYZ23456789")

    public static func generate(length: Int = 4) -> String {
        String((0..<length).map { _ in alphabet.randomElement()! })
    }

    public static func normalize(_ input: String) -> String {
        input.uppercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "I", with: "1")
            .replacingOccurrences(of: "L", with: "1")
            .replacingOccurrences(of: "O", with: "0")
    }

    public static func grouped(_ code: String, size: Int = 4) -> String {
        let chars = Array(code)
        guard chars.count > size else { return code }
        return stride(from: 0, to: chars.count, by: size)
            .map { String(chars[$0..<min($0 + size, chars.count)]) }
            .joined(separator: "-")
    }
}

// MARK: - Bidirectional link

public protocol PairingLink: Sendable {
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func close()
}

public actor InMemoryPairingLink: PairingLink {
    struct Closed: Error {}
    private var inbox: [Data] = []
    private var waiters: [CheckedContinuation<Data, Error>] = []
    private var peer: InMemoryPairingLink?
    private var isClosed = false

    public init() {}

    public static func makePair() async -> (host: InMemoryPairingLink, guest: InMemoryPairingLink) {
        let a = InMemoryPairingLink(); let b = InMemoryPairingLink()
        await a.setPeer(b); await b.setPeer(a)
        return (a, b)
    }

    func setPeer(_ p: InMemoryPairingLink) { peer = p }
    fileprivate func deliver(_ data: Data) {
        if let w = waiters.first { waiters.removeFirst(); w.resume(returning: data) }
        else { inbox.append(data) }
    }

    fileprivate func failWaiters() {
        isClosed = true
        let pending = waiters; waiters.removeAll()
        for w in pending { w.resume(throwing: Closed()) }
    }

    public func send(_ data: Data) async throws {
        if isClosed { throw Closed() }
        await peer?.deliver(data)
    }
    public func receive() async throws -> Data {
        if !inbox.isEmpty { return inbox.removeFirst() }
        if isClosed { throw Closed() }
        return try await withCheckedThrowingContinuation { waiters.append($0) }
    }
    public nonisolated func close() {
        Task { await self.closeNow() }
    }
    private func closeNow() async {
        failWaiters()
        await peer?.failWaiters()
    }
}

// MARK: - High-level pairing session (transport-agnostic)

enum PairingHandshakeMode: String, Codable, Sendable { case qr, sas }

struct PairingHello: Codable, Sendable {
    var mode: PairingHandshakeMode
    var commitment: Data?
}

struct PairingHandshakeInvite: Codable, Sendable {
    var publicKeyData: Data
    var context: SyncPairingContext
    var hostNonce: Data
}

struct PairingReveal: Codable, Sendable {
    var guestNonce: Data
}

public enum SyncPairingSession {

    static let phaseTimeout: Double = 60

    public static func hostReceiveSetup(
        identity: SyncPairingIdentity,
        context: SyncPairingContext,
        serviceName: String,
        over link: PairingLink,
        presentSAS: @escaping @Sendable (String) -> Void = { _ in },
        progress: @escaping @Sendable (DeviceSetupDiagnostic.Stage) async -> Void = { _ in },
        now: Date = Date()
    ) async throws -> SyncTransferBundle {
        await progress(.handshake)
        let helloData = try await withPairingTimeout(seconds: phaseTimeout, onTimeout: { link.close() }) {
            try await link.receive()
        }
        let hello = try JSONDecoder().decode(PairingHello.self, from: helloData)

        let hostNonce = SyncPairingSAS.makeNonce()
        let invite = PairingHandshakeInvite(
            publicKeyData: identity.publicKeyData, context: context, hostNonce: hostNonce
        )
        try await link.send(try JSONEncoder().encode(invite))

        if hello.mode == .sas {
            guard let commitment = hello.commitment else { throw SyncPairingError.commitmentMismatch }
            let revealData = try await withPairingTimeout(seconds: phaseTimeout, onTimeout: { link.close() }) {
                try await link.receive()
            }
            let reveal = try JSONDecoder().decode(PairingReveal.self, from: revealData)
            guard SyncPairingSAS.verify(commitment: commitment, matchesGuestNonce: reveal.guestNonce) else {
                throw SyncPairingError.commitmentMismatch
            }
            let sas = SyncPairingSAS.code(
                hostPublicKey: identity.publicKeyData, hostNonce: hostNonce,
                guestNonce: reveal.guestNonce, ceremonyID: context.ceremonyID
            )
            presentSAS(sas)
            await progress(.confirmation)
        }

        let sealedData = try await withPairingTimeout(seconds: phaseTimeout, onTimeout: { link.close() }) {
            try await link.receive()
        }
        await progress(.transfer)
        let sealed = try JSONDecoder().decode(SealedSyncPayload.self, from: sealedData)
        return try SyncPairingCrypto.open(sealed, with: identity, now: now)
    }

    public static func guestSendSetup(
        _ bundle: SyncTransferBundle,
        over link: PairingLink,
        expectedPublicKey: Data?,
        confirmSAS: @escaping @Sendable (String) async -> Bool = { _ in true },
        progress: @escaping @Sendable (DeviceSetupDiagnostic.Stage) async -> Void = { _ in },
        now: Date = Date()
    ) async throws {
        await progress(.handshake)
        let mode: PairingHandshakeMode = expectedPublicKey == nil ? .sas : .qr

        let guestNonce = SyncPairingSAS.makeNonce()
        let hello = PairingHello(
            mode: mode,
            commitment: mode == .sas ? SyncPairingSAS.commitment(forGuestNonce: guestNonce) : nil
        )
        try await link.send(try JSONEncoder().encode(hello))

        let inviteData = try await withPairingTimeout(seconds: phaseTimeout, onTimeout: { link.close() }) {
            try await link.receive()
        }
        let invite = try JSONDecoder().decode(PairingHandshakeInvite.self, from: inviteData)
        guard !invite.context.isExpired(now: now) else { throw SyncPairingError.expiredContext }

        if let expectedPublicKey {
            guard expectedPublicKey == invite.publicKeyData else { throw SyncPairingError.decryptionFailed }
        } else {
            try await link.send(try JSONEncoder().encode(PairingReveal(guestNonce: guestNonce)))
            let sas = SyncPairingSAS.code(
                hostPublicKey: invite.publicKeyData, hostNonce: invite.hostNonce,
                guestNonce: guestNonce, ceremonyID: invite.context.ceremonyID
            )
            await progress(.confirmation)
            guard await confirmSAS(sas) else { throw SyncPairingError.notConfirmed }
        }

        await progress(.transfer)
        let sealed = try SyncPairingCrypto.seal(bundle, toPublicKey: invite.publicKeyData, context: invite.context)
        try await link.send(try JSONEncoder().encode(sealed))
    }
}

func withPairingTimeout<T: Sendable>(
    seconds: Double,
    onTimeout: @escaping @Sendable () -> Void,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            onTimeout()
            throw BonjourPairingError.timedOut
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
