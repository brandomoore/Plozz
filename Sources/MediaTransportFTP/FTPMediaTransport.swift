import CoreModels
import Foundation
import MediaTransportCore

struct FTPConnectionTarget: Sendable, Equatable {
    let scheme: String
    let host: String
    let port: Int
    let rootPath: String

    init(endpoint: MediaTransportEndpointIdentity, security: FTPSecurity) throws {
        guard !endpoint.host.isEmpty else {
            throw MediaTransportError.invalidInput(reason: "invalid FTP endpoint")
        }
        scheme = endpoint.transportIdentifier
        host = endpoint.host
        port = endpoint.port ?? (security.isImplicitTLS ? 990 : 21)
        rootPath = try FTPPathPolicy.normalizeRoot(endpoint.rootPath)
    }
}

typealias FTPBackendMaker =
    @Sendable (FTPConnectionTarget, FTPMediaTransportConfiguration) -> any FTPBackend

public struct FTPMediaTransportAdapter: MediaTransportAdapter, Sendable {
    public let transportIdentifier: String

    private let configurationProvider: FTPMediaTransportConfigurationProvider
    private let backendMaker: FTPBackendMaker

    public init(
        scheme: FTPScheme,
        configurationProvider: @escaping FTPMediaTransportConfigurationProvider
    ) {
        self.init(
            scheme: scheme,
            configurationProvider: configurationProvider,
            backendMaker: { target, configuration in
                FTPNetworkBackend(target: target, configuration: configuration)
            }
        )
    }

    init(
        scheme: FTPScheme,
        configurationProvider: @escaping FTPMediaTransportConfigurationProvider,
        backendMaker: @escaping FTPBackendMaker
    ) {
        self.transportIdentifier = scheme.rawValue
        self.configurationProvider = configurationProvider
        self.backendMaker = backendMaker
    }

    public func connect(for key: MediaTransportSessionKey) async throws -> any MediaTransportSession {
        guard key.endpoint.transportIdentifier == transportIdentifier else {
            throw MediaTransportError.unsupportedCapability("transport")
        }

        let configuration = try configurationProvider(key.accountID, key.credentialRevision)
        let target = try FTPConnectionTarget(endpoint: key.endpoint, security: configuration.security)

        let maker = backendMaker
        let backendFactory: FTPBackendFactory = {
            let backend = maker(target, configuration)
            do {
                try await backend.connect()
            } catch {
                await backend.shutdown()
                throw mapFTPError(error)
            }
            return backend
        }

        let primary = try await backendFactory()
        let fileSystem = FTPMediaTransportFileSystem(
            primary: primary,
            sourceBackendFactory: backendFactory,
            rootPath: target.rootPath,
            accountID: key.accountID,
            credentialRevision: key.credentialRevision,
            externalTarget: target,
            externalConfiguration: configuration
        )
        return FTPMediaTransportSession(
            key: key,
            fileSystem: fileSystem,
            primary: primary,
            rootPath: target.rootPath
        )
    }
}

final class FTPMediaTransportSession: MediaTransportSession, @unchecked Sendable {
    let key: MediaTransportSessionKey
    let fileSystem: any MediaTransportFileSystem

    private let primary: any FTPBackend
    private let rootPath: String

    init(
        key: MediaTransportSessionKey,
        fileSystem: any MediaTransportFileSystem,
        primary: any FTPBackend,
        rootPath: String
    ) {
        self.key = key
        self.fileSystem = fileSystem
        self.primary = primary
        self.rootPath = rootPath
    }

    func shutdown() async {
        await primary.shutdown()
    }

    func isHealthy() async -> Bool {
        do {
            _ = try await primary.stat(path: rootPath)
            return true
        } catch {
            return false
        }
    }
}

final class FTPMediaTransportFileSystem: MediaTransportExternalPlaybackFileSystem, @unchecked Sendable {
    static let maximumSmallFileSize = 16 * 1_024 * 1_024

    private let primary: any FTPBackend
    private let sourceBackendFactory: FTPBackendFactory
    private let rootPath: String
    private let accountID: String
    private let credentialRevision: CredentialRevision
    private let externalTarget: FTPConnectionTarget
    private let externalConfiguration: FTPMediaTransportConfiguration

    init(
        primary: any FTPBackend,
        sourceBackendFactory: @escaping FTPBackendFactory,
        rootPath: String,
        accountID: String,
        credentialRevision: CredentialRevision,
        externalTarget: FTPConnectionTarget,
        externalConfiguration: FTPMediaTransportConfiguration
    ) {
        self.primary = primary
        self.sourceBackendFactory = sourceBackendFactory
        self.rootPath = rootPath
        self.accountID = accountID
        self.credentialRevision = credentialRevision
        self.externalTarget = externalTarget
        self.externalConfiguration = externalConfiguration
    }

    func externalPlaybackURL(for locator: NetworkFileLocator, player: ExternalPlayer) async throws -> URL {
        guard player == .vlc, externalTarget.scheme == "ftp", externalConfiguration.security == .plaintext,
              externalConfiguration.trustPolicy == .system else {
            throw MediaTransportError.unsupportedCapability("external FTP playback policy")
        }
        let absolute = try FTPPathPolicy.absolutePath(root: rootPath, relative: locator.relativePath)
        var components = URLComponents()
        components.scheme = "ftp"
        components.host = externalTarget.host
        components.port = externalTarget.port
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let path = ("/" + absolute).addingPercentEncoding(
            withAllowedCharacters: unreserved.union(CharacterSet(charactersIn: "/"))
        ) else {
            throw MediaTransportError.invalidInput(reason: "could not encode FTP path")
        }
        components.percentEncodedPath = path
        if case .password = externalConfiguration.credential {
            let login = externalConfiguration.credential.loginPair
            guard !login.user.isEmpty,
                  login.user.unicodeScalars.allSatisfy(unreserved.contains),
                  login.pass.unicodeScalars.allSatisfy(unreserved.contains) else {
                throw MediaTransportError.unsupportedCapability("external FTP credential encoding")
            }
            components.user = login.user
            components.password = login.pass
        }
        guard let url = components.url,
              ExternalPlayerURL.isSupportedMediaURL(url, player: player, allowPassword: true) else {
            throw MediaTransportError.unsupportedCapability("external FTP URL")
        }
        let lease = try await openSource(for: locator)
        guard let cursor = lease.makeCursor() else {
            await lease.waitForFinalShutdown()
            throw MediaTransportError.cancelled
        }
        do {
            guard try await cursor.read(at: 0, length: 1).count == 1 else {
                throw MediaTransportError.sourceChanged(reason: "FTP file is empty")
            }
            cursor.close()
            await lease.waitForFinalShutdown()
            try Task.checkCancellation()
            return url
        } catch {
            cursor.close()
            await lease.waitForFinalShutdown()
            throw error
        }
    }

    func validate() async throws {
        do {
            _ = try await primary.list(path: rootPath)
        } catch {
            throw mapFTPError(error)
        }
    }

    func probe() async throws -> MediaTransportProbe {
        let supportsRestart = await primary.supportsRestart()
        return MediaTransportProbe(
            capabilities: try MediaTransportCapabilities(
                supportsList: true,
                supportsStat: true,
                supportsBoundedWholeFileRead: true,
                byteRangeBehavior: supportsRestart ? .randomAccess : .bounded,
                maximumBoundedWholeFileReadBytes: Self.maximumSmallFileSize,
                consistency: .changeDetecting
            )
        )
    }

    func list(relativePath: String) async throws -> [RemoteFileEntry] {
        let absolute = try FTPPathPolicy.absolutePath(root: rootPath, relative: relativePath)
        do {
            let entries = try await primary.list(path: absolute)
            return entries.compactMap { entry in
                guard let childPath = try? FTPPathPolicy.childRelativePath(
                    parent: relativePath,
                    name: entry.name
                ) else { return nil }
                return try? RemoteFileEntry(
                    relativePath: childPath,
                    kind: entry.kind,
                    size: entry.kind == .directory ? nil : entry.size,
                    modifiedAt: entry.modifiedAt
                )
            }
        } catch {
            throw mapFTPError(error)
        }
    }

    func stat(relativePath: String) async throws -> RemoteFileEntry {
        let absolute = try FTPPathPolicy.absolutePath(root: rootPath, relative: relativePath)
        do {
            let entry = try await primary.stat(path: absolute)
            return try RemoteFileEntry(
                relativePath: relativePath,
                kind: entry.kind,
                size: entry.kind == .directory ? nil : entry.size,
                modifiedAt: entry.modifiedAt
            )
        } catch {
            throw mapFTPError(error)
        }
    }

    func readSmallFile(relativePath: String, maximumBytes: Int) async throws -> Data {
        guard maximumBytes > 0, maximumBytes <= Self.maximumSmallFileSize else {
            throw MediaTransportError.invalidInput(reason: "invalid small-file bound")
        }
        let absolute = try FTPPathPolicy.absolutePath(root: rootPath, relative: relativePath)
        do {
            return try await primary.readSmallFile(path: absolute, maximumBytes: maximumBytes)
        } catch {
            throw mapFTPError(error)
        }
    }

    func openSource(for locator: NetworkFileLocator) async throws -> MediaTransportSourceLease {
        guard locator.accountID == accountID,
              locator.credentialRevision == credentialRevision else {
            throw MediaTransportError.invalidInput(reason: "locator session mismatch")
        }
        let absolute = try FTPPathPolicy.absolutePath(root: rootPath, relative: locator.relativePath)
        do {
            guard await primary.supportsRestart() else {
                throw MediaTransportError.unsupportedRange(
                    reason: "FTP server does not support REST (not seekable)"
                )
            }
            let current = try await primary.stat(path: absolute)
            guard current.kind == .file, let size = current.size else {
                throw MediaTransportError.sourceChanged(reason: "FTP file no longer a file")
            }
            try validateFTPRepresentation(
                size: size,
                modifiedAt: current.modifiedAt,
                against: locator.representation
            )
            let source = FTPCursorIsolatedByteSource(
                byteSize: locator.representation.size,
                path: absolute,
                expectedRepresentation: locator.representation,
                backendFactory: sourceBackendFactory
            )
            return MediaTransportSourceLease(source: source)
        } catch {
            throw mapFTPError(error)
        }
    }
}
