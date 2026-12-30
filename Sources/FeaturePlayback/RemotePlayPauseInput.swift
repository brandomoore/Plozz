import Foundation

/// tvOS can deliver one Play/Pause press through MediaRemote, UIKit or GameController. Acting on
/// echoes toggles playback straight back.
@MainActor
final class RemotePlayPauseInput {
    enum Path: Hashable {
        case press
        case systemCommand
        case remoteButton
    }

    static let echoWindow: TimeInterval = 0.3

    var onSystemCommand: (@MainActor () -> Void)?

    private let now: () -> TimeInterval
    private var paths: Set<Path> = []
    private var lastPress: TimeInterval = 0

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    func admit(_ path: Path) -> Bool {
        let at = now()
        if at - lastPress < Self.echoWindow, !paths.isEmpty, !paths.contains(path) {
            paths.insert(path)
            return false
        }
        paths = [path]
        lastPress = at
        return true
    }
}
