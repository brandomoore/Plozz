import Foundation

public enum MediaItemDownloadState: Equatable, Sendable {
    case inFlight
    case interrupted
    case downloaded
}
