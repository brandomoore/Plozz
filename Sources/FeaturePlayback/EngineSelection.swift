import CoreModels
import Foundation

enum EngineSelection {
    static func route(
        request: PlaybackRequest,
        plozzigenAvailable: Bool
    ) -> PlaybackEngineKind {
        if request.playbackSource?.requiresNetworkFileResolver == true {
            // Native URL loaders must never receive a credential-scoped network file.
            return .plozzigen
        }
        if request.streamingOptions != nil, request.isTranscoding, request.isManifestStream,
           request.negotiatedStreamingVideoCodec == .hevc {
            // The resource loader that repairs empty fMP4 `sdtp` boxes cannot attach to
            // Aether's URL load.
            return .native
        }
        if request.externalAudioURL != nil {
            return .native
        }
        if let url = request.streamURL, isDownloadedHLSPackage(url) { return .native }
        return plozzigenAvailable ? .plozzigen : .native
    }

    static func isDownloadedHLSPackage(_ url: URL) -> Bool {
        // Legacy progressive downloads can be regular files with a .movpkg extension.
        guard url.isFileURL, url.pathExtension.lowercased() == "movpkg" else { return false }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ||
            !FileManager.default.fileExists(atPath: url.path)
    }
}
