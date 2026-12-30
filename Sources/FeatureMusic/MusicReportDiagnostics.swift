import Foundation
import CoreNetworking

enum MusicReportDiagnostics {
    private static let mirrorsStandardOut: Bool =
        ProcessInfo.processInfo.environment["PLZPLAY_STDOUT"] == "1"

    static func emit(_ line: String) {
        PlozzLog.playback.debug("PLZPLAY \(line)")
        if mirrorsStandardOut {
            try? FileHandle.standardOutput.write(contentsOf: Data(("PLZPLAY " + line + "\n").utf8))
        }
    }
}
