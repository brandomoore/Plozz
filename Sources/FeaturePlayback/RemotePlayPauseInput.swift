import Foundation

/// The Siri Remote's Play/Pause can reach the player through several routes.
///
/// While the video plays and the app owns Now Playing, tvOS hands the button to
/// MediaRemote, so it arrives as a system command through
/// ``VideoNowPlayingCoordinator`` instead of as a press on the input surface;
/// while paused it can arrive as an ordinary press or only through GameController.
/// The press path has always
/// revealed the transport and restarted its idle countdown. The command path
/// reaches only the view model, so without `onSystemCommand` a pause showed no
/// controls and an older countdown kept running as though the viewer had done
/// nothing.
///
/// Count each route once per press so echoes cannot toggle playback straight back.
@MainActor
final class RemotePlayPauseInput {
    enum Path: Hashable {
        /// A press handled by the player's own input layer (surface, control bar,
        /// Skip button or Up Next card).
        case press
        /// A play, pause or toggle command delivered through Now Playing.
        case systemCommand
        case remoteButton
    }

    /// Longest gap between two deliveries of one press. Deliberate presses on
    /// alternating paths (pause by command, resume by press) come ~1s apart on
    /// device, so this stays well clear of a real follow-up press.
    static let echoWindow: TimeInterval = 0.3

    /// Set by the input controller that draws the shared transport. The view model
    /// calls it after applying a system command's intent, so the reveal and the
    /// restarted countdown read the new paused state.
    var onSystemCommand: (@MainActor () -> Void)?

    private let now: () -> TimeInterval
    private var paths: Set<Path> = []
    private var lastPress: TimeInterval = 0

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    /// Records a Play/Pause arriving on `path` and returns whether to act on it.
    /// `false` means the other path delivered this same press a moment ago.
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
