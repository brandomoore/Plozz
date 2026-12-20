import Foundation

/// One viewing can span several engine sessions. Only the clock can supply
/// tracker evidence, and only the current file can supply a revision-bound measurement.
package struct WatchProgressDuration: Sendable {
    package private(set) var measured: TimeInterval?
    package private(set) var measuredFile: (revision: String, seconds: TimeInterval)?

    package init() {}

    package mutating func beginSession() {
        measuredFile = nil
    }

    package mutating func capture(engineDuration: TimeInterval?, request: PlaybackRequest?) {
        let revision: String?
        if case .networkFile = request?.playbackSource {
            revision = request?.sourceMetadata?.sourceRevision
        } else {
            revision = nil
        }
        if revision != measuredFile?.revision { measuredFile = nil }
        guard let engineDuration, engineDuration.isFinite, engineDuration > 0 else { return }
        measured = engineDuration
        if let revision { measuredFile = (revision, engineDuration) }
    }

    package func knownDuration(itemRuntime: TimeInterval?) -> TimeInterval? {
        WatchProgressMath.knownDuration(engineDuration: measured ?? 0, controlsDuration: 0, itemRuntime: itemRuntime)
    }
}
