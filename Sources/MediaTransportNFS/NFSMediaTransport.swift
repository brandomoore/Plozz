import CoreModels
import Foundation
import MediaTransportCore
import TransportNFS

public struct NFSMediaTransportConfiguration: Sendable, Equatable {
    /// A nil export path means the saved endpoint path is itself the export root.
    public let exportPath: String?

    public init(exportPath: String? = nil) {
        self.exportPath = exportPath
    }
}

public typealias NFSMediaTransportConfigurationProvider =
    @Sendable (String, CredentialRevision) throws -> NFSMediaTransportConfiguration

public struct NFSMediaTransportAdapter: MediaTransportAdapter, Sendable {
    public let transportIdentifier = MediaShareTransportKind.nfs.rawValue

    private let configurationProvider: NFSMediaTransportConfigurationProvider
    private let backendFactory: @Sendable () -> any NFSTransportBackend

    public init(
        configurationProvider: @escaping NFSMediaTransportConfigurationProvider = {
            _, _ in NFSMediaTransportConfiguration()
        }
    ) {
        self.init(
            configurationProvider: configurationProvider,
            backendFactory: { NFSClientBackend() }
        )
    }

    init(
        configurationProvider: @escaping NFSMediaTransportConfigurationProvider = {
            _, _ in NFSMediaTransportConfiguration()
        },
        backendFactory: @escaping @Sendable () -> any NFSTransportBackend
    ) {
        self.configurationProvider = configurationProvider
        self.backendFactory = backendFactory
    }

    public func connect(for key: MediaTransportSessionKey) async throws -> any MediaTransportSession {
        guard key.endpoint.transportIdentifier == transportIdentifier else {
            throw MediaTransportError.unsupportedCapability("transport")
        }
        let configuration = try configurationProvider(
            key.accountID,
            key.credentialRevision
        )
        let target = try NFSConnectionTarget(
            endpoint: key.endpoint,
            exportPath: configuration.exportPath
        )

        let backend = backendFactory()
        do {
            try await backend.connect(
                host: target.host,
                exportPath: target.exportPath,
                nfsPort: target.nfsPort
            )
        } catch {
            await backend.shutdown()
            throw mapNFSError(error)
        }

        let fileSystem = NFSMediaTransportFileSystem(
            backend: backend,
            rootPath: target.rootPath,
            accountID: key.accountID,
            credentialRevision: key.credentialRevision
        )
        return NFSMediaTransportSession(key: key, fileSystem: fileSystem, backend: backend)
    }
}

private struct NFSConnectionTarget: Sendable {
    let host: String
    let exportPath: String
    let rootPath: String
    let nfsPort: UInt16?

    init(
        endpoint: MediaTransportEndpointIdentity,
        exportPath configuredExportPath: String?
    ) throws {
        guard !endpoint.host.isEmpty else {
            throw MediaTransportError.invalidInput(reason: "invalid NFS endpoint")
        }
        guard endpoint.rootPath.hasPrefix("/") else {
            throw MediaTransportError.invalidInput(reason: "invalid NFS export path")
        }
        host = endpoint.host
        exportPath = try Self.normalizedAbsolutePath(
            configuredExportPath ?? endpoint.rootPath
        )
        let selectedPath = try Self.normalizedAbsolutePath(endpoint.rootPath)
        if selectedPath == exportPath {
            rootPath = ""
        } else {
            let prefix = exportPath == "/" ? "/" : exportPath + "/"
            guard selectedPath.hasPrefix(prefix) else {
                throw MediaTransportError.invalidInput(
                    reason: "NFS selected root is outside its export"
                )
            }
            rootPath = String(selectedPath.dropFirst(prefix.count))
        }
        nfsPort = endpoint.port.flatMap { UInt16(exactly: $0) }
    }

    private static func normalizedAbsolutePath(_ path: String) throws -> String {  // l10n:content — transport validation diagnostics never reach UI.
        guard path.hasPrefix("/"),
              !path.contains("\\"),
              !path.contains("\0") else {
            throw MediaTransportError.invalidInput(reason: "invalid NFS export path")
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard components.allSatisfy({ $0 != "." && $0 != ".." }) else {
            throw MediaTransportError.invalidInput(reason: "invalid NFS export path")
        }
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }
}

final class NFSMediaTransportSession: MediaTransportSession, @unchecked Sendable {
    let key: MediaTransportSessionKey
    let fileSystem: any MediaTransportFileSystem

    private let backend: any NFSTransportBackend

    init(
        key: MediaTransportSessionKey,
        fileSystem: any MediaTransportFileSystem,
        backend: any NFSTransportBackend
    ) {
        self.key = key
        self.fileSystem = fileSystem
        self.backend = backend
    }

    func shutdown() async {
        await backend.shutdown()
    }

    func isHealthy() async -> Bool {
        do {
            try await backend.validate()
            return true
        } catch {
            return false
        }
    }
}

final class NFSMediaTransportFileSystem: MediaTransportFileSystem, @unchecked Sendable {
    static let maximumSmallFileSize = 16 * 1_024 * 1_024

    private let backend: any NFSTransportBackend
    private let rootPath: String
    private let accountID: String
    private let credentialRevision: CredentialRevision

    init(
        backend: any NFSTransportBackend,
        rootPath: String,
        accountID: String,
        credentialRevision: CredentialRevision
    ) {
        self.backend = backend
        self.rootPath = rootPath
        self.accountID = accountID
        self.credentialRevision = credentialRevision
    }

    func validate() async throws {
        do {
            try await backend.validate()
        } catch {
            throw mapNFSError(error)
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
        let normalizedPath = try Self.normalizedRelativePath(relativePath, allowEmpty: true)
        do {
            return try await backend.list(
                relativePath: joinedRootPath(normalizedPath)
            ).compactMap { entry in
                let childPath = normalizedPath.isEmpty
                    ? entry.name
                    : "\(normalizedPath)/\(entry.name)"
                return try RemoteFileEntry(
                    relativePath: childPath,
                    kind: entry.kind,
                    size: entry.size,
                    modifiedAt: entry.modifiedAt,
                    changeToken: entry.changeToken
                )
            }
        } catch {
            throw mapNFSError(error)
        }
    }

    func stat(relativePath: String) async throws -> RemoteFileEntry {
        let normalizedPath = try Self.normalizedRelativePath(relativePath)
        do {
            let entry = try await backend.stat(
                relativePath: joinedRootPath(normalizedPath)
            )
            return try RemoteFileEntry(
                relativePath: normalizedPath,
                kind: entry.kind,
                size: entry.size,
                modifiedAt: entry.modifiedAt,
                changeToken: entry.changeToken
            )
        } catch {
            throw mapNFSError(error)
        }
    }

    func readSmallFile(relativePath: String, maximumBytes: Int) async throws -> Data {
        guard maximumBytes > 0, maximumBytes <= Self.maximumSmallFileSize else {
            throw MediaTransportError.invalidInput(reason: "invalid small-file bound")
        }
        let normalizedPath = try Self.normalizedRelativePath(relativePath)
        do {
            return try await backend.readSmallFile(
                relativePath: joinedRootPath(normalizedPath),
                maximumBytes: maximumBytes
            )
        } catch {
            throw mapNFSError(error)
        }
    }

    func openSource(for locator: NetworkFileLocator) async throws -> MediaTransportSourceLease {
        guard locator.accountID == accountID,
              locator.credentialRevision == credentialRevision else {
            throw MediaTransportError.invalidInput(reason: "locator session mismatch")
        }
        let normalizedPath = try Self.normalizedRelativePath(locator.relativePath)
        do {
            let rootedPath = joinedRootPath(normalizedPath)
            let current = try await backend.stat(relativePath: rootedPath)
            try Self.validateNFSRepresentation(current, against: locator.representation)
            let source = try await backend.openSource(
                relativePath: rootedPath,
                representation: locator.representation
            )
            return MediaTransportSourceLease(source: source)
        } catch {
            throw mapNFSError(error)
        }
    }

    // MARK: - Helpers

    private func joinedRootPath(_ relativePath: String) -> String {
        guard !rootPath.isEmpty else { return relativePath }
        guard !relativePath.isEmpty else { return rootPath }
        return "\(rootPath)/\(relativePath)"
    }

    static func validateNFSRepresentation(
        _ entry: NFSBackendEntry,
        against representation: RemoteFileRepresentation
    ) throws {
        guard entry.kind == .file,
              entry.size == representation.size,
              representation.consistency == .changeDetecting,
              representation.identity.kind == .modificationTime,
              entry.modifiedAt == representation.identity.modifiedAt else {
            throw MediaTransportError.sourceChanged(reason: "NFS representation changed since scan")
        }
    }

    static func normalizedRelativePath(  // l10n:content — throw-reason text is a developer diagnostic. Onboarding-probe callers (SFTPOnboardingProbe/FTPOnboardingProbe.classify) now log the raw reason via PlozzLog and show generic translated copy instead of displaying it — see PlozziOSAddSFTPShareView/PlozziOSAddFTPShareView/UnifiedAddShareModel.
        _ path: String,
        allowEmpty: Bool = false
    ) throws -> String {
        guard !path.contains("\0") else {
            throw MediaTransportError.invalidInput(reason: "invalid NFS path")
        }
        let standardized = path.replacingOccurrences(of: "\\", with: "/")
        var normalized: [Substring] = []
        for component in standardized.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".":
                continue
            case "..":
                guard !normalized.isEmpty else {
                    throw MediaTransportError.invalidInput(reason: "NFS path traversal")
                }
                normalized.removeLast()
            default:
                normalized.append(component)
            }
        }
        let result = normalized.joined(separator: "/")
        guard allowEmpty || !result.isEmpty else {
            throw MediaTransportError.invalidInput(reason: "empty NFS path")
        }
        return result
    }
}
