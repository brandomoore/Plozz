import Foundation
import CoreModels
import FeatureAuthCore
import MediaTransportCore
import MediaTransportFTP
import MediaTransportHTTP
import MediaTransportSMB
import MediaTransportWebDAV
import MediaTransportSFTP
import MediaTransportNFS
import ProviderShare

package struct MediaShareTransportComposition: Sendable {
    let accountStore: any AccountPersisting
    let adapters: [String: any MediaTransportAdapter]
    package let resolverRegistry: MediaTransportResolverRegistry

    package static func make(
        accountStore: any AccountPersisting
    ) -> MediaShareTransportComposition {
        let adapterList = Self.makeMediaShareAdapters(accountStore: accountStore)
        let adapters = Dictionary(
            uniqueKeysWithValues: adapterList.map { ($0.transportIdentifier, $0) }
        )
        // swiftlint:disable:next force_try
        let registry = try! MediaTransportResolverRegistry(adapters: adapterList)
        return MediaShareTransportComposition(
            accountStore: accountStore,
            adapters: adapters,
            resolverRegistry: registry
        )
    }

    package func makeSessionFactory(
        server: MediaServer,
        accountID: String,
        credentialRevision: CredentialRevision
    ) throws -> ShareTransportSessionFactory {
        let endpoint = try MediaShareTransportDispatch.endpoint(for: server)
        guard let adapter = adapters[endpoint.transportIdentifier] else {
            throw MediaTransportError.unsupportedCapability("media-share transport")
        }
        let accountStore = self.accountStore
        return { role in
            let key = try Self.mediaShareSessionKey(
                server: server,
                accountID: accountID,
                credentialRevision: credentialRevision,
                role: role,
                accountStore: accountStore
            )
            return try await adapter.connect(for: key)
        }
    }

    package func makeResolver(
        coordinator: ShareCatalogCoordinator,
        sourcePreparer: MediaTransportNetworkFileResolver.SourcePreparer? = nil
    ) -> MediaTransportNetworkFileResolver {
        MediaTransportNetworkFileResolver(
            registry: resolverRegistry,
            playbackLeaseProvider: { locator in
                try await coordinator.acquirePlayback(accountKey: locator.accountID)
            },
            sourcePreparer: sourcePreparer
        ) { [accountStore] locator in
            guard locator.sourceID == locator.accountID,
                  let account = accountStore.loadAccounts().first(where: { $0.id == locator.accountID }),
                  account.server.provider == .mediaShare,
                  account.credentialRevision == locator.credentialRevision else {
                throw MediaTransportError.authentication(reason: "inactive network-file identity")
            }
            return try Self.mediaShareSessionKey(for: account, role: .playback, accountStore: accountStore)
        }
    }

    // MARK: - Session keys

    static func mediaShareSessionKey(
        for account: Account,
        role: MediaTransportRole,
        accountStore: any AccountPersisting
    ) throws -> MediaTransportSessionKey {
        try mediaShareSessionKey(
            server: account.server,
            accountID: account.id,
            credentialRevision: account.credentialRevision,
            role: role,
            accountStore: accountStore
        )
    }

    static func mediaShareSessionKey(
        server: MediaServer,
        accountID: String,
        credentialRevision: CredentialRevision,
        role: MediaTransportRole,
        accountStore: any AccountPersisting
    ) throws -> MediaTransportSessionKey {
        let endpoint = try MediaShareTransportDispatch.endpoint(for: server)
        let trustRevision: UUID
        do {
            let envelope = try accountStore.mediaShareCredential(
                for: accountID,
                revision: credentialRevision
            )
            trustRevision = envelope.trust.revision
        } catch {
            throw MediaTransportError.authentication(reason: "media-share credential unavailable")
        }
        return MediaTransportSessionKey(
            accountID: accountID,
            credentialRevision: credentialRevision,
            endpoint: endpoint,
            trustRevision: trustRevision,
            role: role
        )
    }

    // MARK: - Adapters

    static func makeMediaShareAdapters(
        accountStore: any AccountPersisting
    ) -> [any MediaTransportAdapter] {
        [
            makeSMBAdapter(accountStore: accountStore),
            makeWebDAVAdapter(scheme: .http, accountStore: accountStore),
            makeWebDAVAdapter(scheme: .https, accountStore: accountStore),
            makeSFTPAdapter(accountStore: accountStore),
            makeNFSAdapter(accountStore: accountStore),
            makeFTPAdapter(scheme: .ftp, accountStore: accountStore),
            makeFTPAdapter(scheme: .ftps, accountStore: accountStore),
        ]
    }

    /// NFS needs the credential envelope even without a password: the mounted export and the
    /// selected library subfolder can differ.
    private static func makeNFSAdapter(
        accountStore: any AccountPersisting
    ) -> NFSMediaTransportAdapter {
        NFSMediaTransportAdapter { accountID, revision in
            let envelope: MediaShareCredentialEnvelope
            do {
                envelope = try accountStore.mediaShareCredential(
                    for: accountID,
                    revision: revision
                )
            } catch {
                throw MediaTransportError.authentication(
                    reason: "NFS configuration unavailable"
                )
            }
            guard envelope.transport == .nfs,
                  envelope.authentication == .noCredentials else {
                throw MediaTransportError.unsupportedCapability(
                    "non-NFS configuration"
                )
            }
            return NFSMediaTransportConfiguration(
                exportPath: envelope.transportRootPath
            )
        }
    }

    private static func makeSMBAdapter(
        accountStore: any AccountPersisting
    ) -> SMBMediaTransportAdapter {
        SMBMediaTransportAdapter { accountID, revision in
            let envelope = try accountStore.mediaShareCredential(
                for: accountID,
                revision: revision
            )
            guard envelope.transport == .smb else {
                throw MediaTransportError.unsupportedCapability("non-SMB credential")
            }
            let credential: SMBMediaTransportCredential
            switch envelope.authentication {
            case .anonymous:
                credential = .anonymous
            case let .password(username, password):
                credential = .password(username: username, password: password)
            case .bearer, .generatedKey, .noCredentials:
                throw MediaTransportError.unsupportedCapability("SMB authentication")
            }
            return SMBMediaTransportConfiguration(credential: credential)
        }
    }

    private static func makeWebDAVAdapter(
        scheme: WebDAVScheme,
        accountStore: any AccountPersisting
    ) -> WebDAVMediaTransportAdapter {
        WebDAVMediaTransportAdapter(scheme: scheme) { accountID, revision in
            // Map vault errors to MediaTransportError or the share browser treats
            // missing credentials as transient and retries.
            let envelope: MediaShareCredentialEnvelope
            do {
                envelope = try accountStore.mediaShareCredential(for: accountID, revision: revision)
            } catch {
                throw MediaTransportError.authentication(reason: "WebDAV credential unavailable")
            }
            guard envelope.transport == .webDAV else {
                throw MediaTransportError.unsupportedCapability("non-WebDAV credential")
            }
            return try Self.webDAVConfiguration(from: envelope)
        }
    }

    static func webDAVConfiguration(
        from envelope: MediaShareCredentialEnvelope
    ) throws -> WebDAVMediaTransportConfiguration {
        let credential: WebDAVCredential
        switch envelope.authentication {
        case .anonymous:
            credential = .anonymous
        case let .password(username, password):
            credential = .password(username: username, password: password, policy: .automatic)
        case let .bearer(token):
            credential = .bearerToken(token)
        case .generatedKey, .noCredentials:
            throw MediaTransportError.unsupportedCapability("WebDAV authentication")
        }

        let trustPolicy: TrustPolicy
        if let pin = envelope.trust.tlsLeafCertificateSHA256 {
            trustPolicy = .pinnedLeaf(sha256: pin.bytes, revision: envelope.trust.revision)
        } else {
            trustPolicy = .system
        }
        return WebDAVMediaTransportConfiguration(credential: credential, trustPolicy: trustPolicy)
    }

    private static func makeSFTPAdapter(
        accountStore: any AccountPersisting
    ) -> SFTPMediaTransportAdapter {
        SFTPMediaTransportAdapter { accountID, revision in
            let envelope: MediaShareCredentialEnvelope
            do {
                envelope = try accountStore.mediaShareCredential(for: accountID, revision: revision)
            } catch {
                throw MediaTransportError.authentication(reason: "SFTP credential unavailable")
            }
            guard envelope.transport == .sftp else {
                throw MediaTransportError.unsupportedCapability("non-SFTP credential")
            }
            return try Self.sftpConfiguration(from: envelope)
        }
    }

    static func sftpConfiguration(
        from envelope: MediaShareCredentialEnvelope
    ) throws -> SFTPMediaTransportConfiguration {
        let credential: SFTPMediaTransportCredential
        switch envelope.authentication {
        case let .password(username, password):
            credential = .password(username: username, password: password)
        case .generatedKey:
            throw MediaTransportError.unsupportedCapability("SFTP key authentication")
        case .anonymous, .bearer, .noCredentials:
            throw MediaTransportError.unsupportedCapability("SFTP authentication")
        }

        guard let pin = envelope.trust.sshHostKeySHA256 else {
            throw MediaTransportError.trust(reason: "SFTP host key pin missing")
        }
        return SFTPMediaTransportConfiguration(
            credential: credential,
            hostKeyPolicy: .pinned(sha256: Array(pin.bytes))
        )
    }

    private static func makeFTPAdapter(
        scheme: FTPScheme,
        accountStore: any AccountPersisting
    ) -> FTPMediaTransportAdapter {
        FTPMediaTransportAdapter(scheme: scheme) { accountID, revision in
            let envelope: MediaShareCredentialEnvelope
            do {
                envelope = try accountStore.mediaShareCredential(for: accountID, revision: revision)
            } catch {
                throw MediaTransportError.authentication(reason: "FTP credential unavailable")
            }
            guard envelope.transport == .ftp else {
                throw MediaTransportError.unsupportedCapability("non-FTP credential")
            }
            return try Self.ftpConfiguration(from: envelope, scheme: scheme)
        }
    }

    static func ftpConfiguration(
        from envelope: MediaShareCredentialEnvelope,
        scheme: FTPScheme
    ) throws -> FTPMediaTransportConfiguration {
        let credential: FTPCredential
        switch envelope.authentication {
        case .anonymous:
            credential = .anonymous
        case let .password(username, password):
            credential = .password(username: username, password: password)
        case .bearer, .generatedKey, .noCredentials:
            throw MediaTransportError.unsupportedCapability("FTP authentication")
        }

        let security: FTPSecurity = scheme == .ftps ? .implicitTLS : .plaintext
        let trustPolicy: FTPTrustPolicy
        if let pin = envelope.trust.tlsLeafCertificateSHA256 {
            trustPolicy = .pinnedLeaf(sha256: Array(pin.bytes), revision: envelope.trust.revision)
        } else {
            trustPolicy = .system
        }
        return FTPMediaTransportConfiguration(
            credential: credential,
            security: security,
            trustPolicy: trustPolicy
        )
    }
}
