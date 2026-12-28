#if os(macOS)
import ShareRuntimeCore
#else
import AppRuntime
#endif
import CoreModels
import FeatureAuthCore
import Foundation

/// The internal broker vends only the selected account, never a registry or an owner credential.
struct LivePlaybackConfiguration: Decodable {
    let baseURL: URL?
    let host: String?
    let port: Int?
    let username: String?
    let password: String?
    let share: String?
    let path: String?
    let exportPath: String?
    let hostKeySHA256: Data?
    let tlsLeafSHA256: Data?
    let userID: String?
    let serverID: String?
    let deviceID: String?
    let token: String?
    let itemIDs: [String]?
    let mixedFeatureID: String?
    let previewItemIDs: [String]?
    let mediaSourceID: String?
    let fileSizes: [String: Int64]?

    enum Failure: Error { case configuration, identity }

    func prepareShare(
        _ kind: String, service: MediaShareAccountConfigurationService, library: MediaShareLibraryConfiguration
    ) throws -> PreparedMediaShareAccount {
        switch kind {
        case "smb":
            guard let path, let username, let password else { throw Failure.configuration }
            return try service.prepareSMB(
                host: required(host), port: port, share: required(share),
                username: username, password: password,
                displayName: library.name, subpath: path, libraryConfiguration: library
            )
        case "sftp":
            guard let hostKeySHA256 else { throw Failure.configuration }
            return try service.prepareSFTP(
                host: required(host), port: port, path: required(path),
                username: required(username), password: required(password),
                hostKeyPin: SHA256Fingerprint(bytes: hostKeySHA256),
                displayName: library.name, libraryConfiguration: library
            )
        case "nfs":
            guard let path else { throw Failure.configuration }
            return try service.prepareNFS(
                host: required(host), port: port, exportPath: required(exportPath),
                subpath: path, displayName: library.name, libraryConfiguration: library
            )
        case "ftp", "ftps":
            guard let baseURL else { throw Failure.configuration }
            return try service.prepareFTP(
                baseURL: baseURL, auth: .password(username: required(username), password: required(password)),
                trustPin: tlsLeafSHA256.map { try SHA256Fingerprint(bytes: $0) },
                displayName: library.name, libraryConfiguration: library
            )
        case "webdav":
            guard let baseURL else { throw Failure.configuration }
            return try service.prepareWebDAV(
                baseURL: baseURL, auth: .password(username: required(username), password: required(password)),
                trustPin: tlsLeafSHA256.map { try SHA256Fingerprint(bytes: $0) },
                displayName: library.name, libraryConfiguration: library
            )
        default:
            throw Failure.configuration
        }
    }

    func required(_ field: String?) throws -> String {
        guard let field, !field.isEmpty else { throw Failure.configuration }
        return field
    }
}
