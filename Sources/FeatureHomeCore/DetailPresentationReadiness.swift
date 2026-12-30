import Observation

@MainActor @Observable
final class DetailPresentationReadiness {
    var artworkSourceIsReady = false
    var hasRestoredMetadata = false

    var metadataIsReady: Bool { artworkSourceIsReady || hasRestoredMetadata }
}
