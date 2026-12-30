import CoreModels
import Foundation
import MediaTransportCore

public typealias SFTPMediaTransportConfigurationProvider =
    @Sendable (String, CredentialRevision) throws -> SFTPMediaTransportConfiguration

public struct SFTPMediaTransportAdapter: MediaTransportAdapter, Sendable {
    public let transportIdentifier = MediaShareTransportKind.sftp.rawValue

    static let defaultRevalidationInterval: TimeInterval = 10

    private let configurationProvider: SFTPMediaTransportConfigurationProvider
    private let backendFactory: @Sendable () -> any SFTPTransportBackend
    private let revalidationInterval: TimeInterval

    public init(configurationProvider: @escaping SFTPMediaTransportConfigurationProvider) {
        self.init(
            configurationProvider: configurationProvider,
            backendFactory: { NIOSSHSFTPBackend() }
        )
    }

    init(
        configurationProvider: @escaping SFTPMediaTransportConfigurationProvider,
        backendFactory: @escaping @Sendable () -> any SFTPTransportBackend,
        revalidationInterval: TimeInterval = SFTPMediaTransportAdapter.defaultRevalidationInterval
    ) {
        self.configurationProvider = configurationProvider
        self.backendFactory = backendFactory
        self.revalidationInterval = revalidationInterval
    }

    public func connect(for key: MediaTransportSessionKey) async throws -> any MediaTransportSession {
        guard key.endpoint.transportIdentifier == transportIdentifier else {
            throw MediaTransportError.unsupportedCapability("transport")
        }
        let target = try SFTPConnectionTarget(endpoint: key.endpoint)

        let configuration = try configurationProvider(key.accountID, key.credentialRevision)

        let backend = backendFactory()
        let resolvedRoot: String
        do {
            try await backend.connect(
                host: target.host,
                port: target.port,
                credential: configuration.credential,
                hostKeyPolicy: configuration.hostKeyPolicy
            )
            resolvedRoot = try SFTPPathPolicy.normalizedAbsoluteRoot(
                await backend.realPath(target.rootPath)
            )
        } catch {
            await backend.shutdown()
            throw mapSFTPError(error)
        }

        let fileSystem = SFTPMediaTransportFileSystem(
            backend: backend,
            rootPath: resolvedRoot,
            accountID: key.accountID,
            credentialRevision: key.credentialRevision,
            revalidationInterval: revalidationInterval
        )
        return SFTPMediaTransportSession(
            key: key,
            fileSystem: fileSystem,
            backend: backend,
            rootPath: resolvedRoot
        )
    }
}

struct SFTPConnectionTarget: Sendable {
    let host: String
    let port: Int
    let rootPath: String

    init(endpoint: MediaTransportEndpointIdentity) throws {
        guard !endpoint.host.isEmpty,
              endpoint.port.map({ (1...65_535).contains($0) }) ?? true else {
            throw MediaTransportError.invalidInput(reason: "invalid SFTP endpoint")
        }
        host = endpoint.host
        port = endpoint.port ?? 22
        rootPath = endpoint.rootPath.isEmpty ? "/" : endpoint.rootPath
    }
}

final class SFTPMediaTransportSession: MediaTransportSession, @unchecked Sendable {
    let key: MediaTransportSessionKey
    let fileSystem: any MediaTransportFileSystem

    private let backend: any SFTPTransportBackend
    private let rootPath: String

    init(
        key: MediaTransportSessionKey,
        fileSystem: any MediaTransportFileSystem,
        backend: any SFTPTransportBackend,
        rootPath: String
    ) {
        self.key = key
        self.fileSystem = fileSystem
        self.backend = backend
        self.rootPath = rootPath
    }

    func shutdown() async {
        await backend.shutdown()
    }

    func isHealthy() async -> Bool {
        do {
            _ = try await backend.stat(path: rootPath)
            return true
        } catch {
            return false
        }
    }
}

final class SFTPMediaTransportFileSystem: MediaTransportFileSystem, @unchecked Sendable {
    static let maximumSmallFileSize = 16 * 1_024 * 1_024

    private let backend: any SFTPTransportBackend
    private let rootPath: String
    private let accountID: String
    private let credentialRevision: CredentialRevision
    private let revalidationInterval: TimeInterval

    init(
        backend: any SFTPTransportBackend,
        rootPath: String,
        accountID: String,
        credentialRevision: CredentialRevision,
        revalidationInterval: TimeInterval
    ) {
        self.backend = backend
        self.rootPath = rootPath
        self.accountID = accountID
        self.credentialRevision = credentialRevision
        self.revalidationInterval = revalidationInterval
    }

    func validate() async throws {
        do {
            _ = try await backend.list(path: rootPath)
        } catch {
            throw mapSFTPError(error)
        }
    }

    func probe() async throws -> MediaTransportProbe {
        MediaTransportProbe(
            capabilities: try MediaTransportCapabilities(
                supportsList: true,
                supportsStat: true,
                supportsBoundedWholeFileRead: true,
                byteRangeBehavior: .randomAccess,
                maximumBoundedWholeFileReadBytes: Self.maximumSmallFileSize,
                consistency: .changeDetecting
            )
        )
    }

    func list(relativePath: String) async throws -> [RemoteFileEntry] {
        let normalizedPath = try SFTPPathPolicy.normalizedRelative(relativePath, allowEmpty: true)
        let path = absolutePath(forRelative: normalizedPath)
        do {
            return try await backend.list(path: path).compactMap { entry in
                guard entry.name != ".", entry.name != ".." else { return nil }
                let childPath = normalizedPath.isEmpty
                    ? entry.name
                    : "\(normalizedPath)/\(entry.name)"
                return try? RemoteFileEntry(
                    relativePath: childPath,
                    kind: entry.kind,
                    size: entry.kind == .directory ? nil : entry.size,
                    modifiedAt: entry.modifiedAt
                )
            }
        } catch {
            throw mapSFTPError(error)
        }
    }

    func stat(relativePath: String) async throws -> RemoteFileEntry {
        let normalizedPath = try SFTPPathPolicy.normalizedRelative(relativePath)
        do {
            let entry = try await backend.stat(path: absolutePath(forRelative: normalizedPath))
            return try RemoteFileEntry(
                relativePath: normalizedPath,
                kind: entry.kind,
                size: entry.kind == .directory ? nil : entry.size,
                modifiedAt: entry.modifiedAt
            )
        } catch {
            throw mapSFTPError(error)
        }
    }

    func readSmallFile(relativePath: String, maximumBytes: Int) async throws -> Data {
        guard maximumBytes > 0, maximumBytes <= Self.maximumSmallFileSize else {
            throw MediaTransportError.invalidInput(reason: "invalid small-file bound")
        }
        let normalizedPath = try SFTPPathPolicy.normalizedRelative(relativePath)
        let path = absolutePath(forRelative: normalizedPath)
        do {
            try await assertWithinRoot(path)
            return try await backend.readSmallFile(path: path, maximumBytes: maximumBytes)
        } catch {
            throw mapSFTPError(error)
        }
    }

    func openSource(for locator: NetworkFileLocator) async throws -> MediaTransportSourceLease {
        guard locator.accountID == accountID,
              locator.credentialRevision == credentialRevision else {
            throw MediaTransportError.invalidInput(reason: "locator session mismatch")
        }
        guard locator.representation.identity.kind == .modificationTime else {
            throw MediaTransportError.unsupportedRange(
                reason: "SFTP playback requires a modification-time representation"
            )
        }
        let normalizedPath = try SFTPPathPolicy.normalizedRelative(locator.relativePath)
        let path = absolutePath(forRelative: normalizedPath)

        try await assertWithinRoot(path)

        let opened = try await withMappedSFTPError {
            try await backend.openFile(path: path)
        }
        do {
            try validateSFTPRepresentation(opened.entry, against: locator.representation)
            guard let size = opened.entry.size else {
                throw MediaTransportError.sourceChanged(reason: "missing SFTP file size")
            }
            try await proveSeekability(handle: opened.handle, size: size)
            let source = SFTPByteSource(
                byteSize: size,
                backend: backend,
                handle: opened.handle,
                representation: locator.representation,
                revalidationInterval: revalidationInterval
            )
            return MediaTransportSourceLease(source: source)
        } catch {
            await backend.closeFile(handle: opened.handle)
            throw mapSFTPError(error)
        }
    }

    private func proveSeekability(handle: SFTPFileHandle, size: Int64) async throws {
        guard size >= 1 else { return }
        let probeOffset: Int64 = size >= 2 ? size - 1 : 0
        let data = try await backend.read(handle: handle, offset: probeOffset, length: 1)
        guard data.count == 1 else {
            throw MediaTransportError.unsupportedRange(reason: "SFTP server did not honor ranged read")
        }
    }

    private func absolutePath(forRelative relativePath: String) -> String {
        guard !relativePath.isEmpty else { return rootPath }
        guard rootPath != "/" else { return "/" + relativePath }
        return rootPath + "/" + relativePath
    }

    private func assertWithinRoot(_ path: String) async throws {
        let resolved = try SFTPPathPolicy.normalizedAbsoluteRoot(await backend.realPath(path))
        guard SFTPPathPolicy.isWithinRoot(resolved, root: rootPath) else {
            throw MediaTransportError.permissionDenied
        }
    }
}

func validateSFTPRepresentation(
    _ entry: SFTPBackendEntry,
    against representation: RemoteFileRepresentation
) throws {
    guard entry.kind == .file,
          entry.size == representation.size,
          representation.consistency == .changeDetecting,
          representation.identity.kind == .modificationTime,
          entry.modifiedAt == representation.identity.modifiedAt else {
        throw MediaTransportError.sourceChanged(reason: "SFTP representation changed")
    }
}

private func withMappedSFTPError<Value>(
    _ operation: () async throws -> Value
) async throws -> Value {
    do {
        return try await operation()
    } catch {
        throw mapSFTPError(error)
    }
}

enum SFTPPathPolicy {
    static func normalizedRelative(_ path: String, allowEmpty: Bool = false) throws -> String {  // l10n:content — throw-reason text is a developer diagnostic. Onboarding-probe callers (SFTPOnboardingProbe/FTPOnboardingProbe.classify) now log the raw reason via PlozzLog and show generic translated copy instead of displaying it — see PlozziOSAddSFTPShareView/PlozziOSAddFTPShareView/UnifiedAddShareModel.
        guard !path.contains("\0") else {
            throw MediaTransportError.invalidInput(reason: "invalid SFTP path")
        }
        let standardized = path.replacingOccurrences(of: "\\", with: "/")
        var normalized: [Substring] = []
        for component in standardized.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".":
                continue
            case "..":
                guard !normalized.isEmpty else {
                    throw MediaTransportError.invalidInput(reason: "SFTP path traversal")
                }
                normalized.removeLast()
            default:
                normalized.append(component)
            }
        }
        let result = normalized.joined(separator: "/")
        guard allowEmpty || !result.isEmpty else {
            throw MediaTransportError.invalidInput(reason: "empty SFTP path")
        }
        return result
    }

    static func normalizedAbsoluteRoot(_ path: String) throws -> String {  // l10n:content — throw-reason text is a developer diagnostic. Onboarding-probe callers (SFTPOnboardingProbe/FTPOnboardingProbe.classify) now log the raw reason via PlozzLog and show generic translated copy instead of displaying it — see PlozziOSAddSFTPShareView/PlozziOSAddFTPShareView/UnifiedAddShareModel.
        guard path.hasPrefix("/"), !path.contains("\0") else {
            throw MediaTransportError.invalidInput(reason: "invalid SFTP root")
        }
        var components: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            guard component != ".", component != ".." else {
                throw MediaTransportError.invalidInput(reason: "SFTP root traversal")
            }
            components.append(component)
        }
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    static func isWithinRoot(_ absolutePath: String, root: String) -> Bool {
        if root == "/" { return absolutePath.hasPrefix("/") }
        return absolutePath == root || absolutePath.hasPrefix(root + "/")
    }
}
