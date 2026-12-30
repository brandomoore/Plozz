import CoreModels
import Foundation
import MediaTransportCore

package enum MediaShareTransportDispatch {
    static let unpinnedTrustRevision = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    /// Keep WebDAV paths percent-encoded to preserve literal percent escapes and trailing
    /// slashes. Filesystem transports expect decoded names.
    package static func endpoint(for server: MediaServer) throws -> MediaTransportEndpointIdentity {
        guard let components = URLComponents(url: server.baseURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else {
            throw MediaTransportError.invalidInput(reason: "invalid media-share endpoint")
        }
        let rawPath: String
        switch scheme {
        case "http", "https":
            rawPath = components.percentEncodedPath
        default:
            rawPath = components.path
        }
        return try MediaTransportEndpointIdentity(
            transportIdentifier: scheme,
            host: host,
            port: components.port,
            rootPath: rawPath.isEmpty ? "/" : rawPath
        )
    }
}
