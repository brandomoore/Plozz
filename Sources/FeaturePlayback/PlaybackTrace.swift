import Foundation

public enum PlaybackTrace {
    public static let enabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["SEEK_DIAG"] == "1" || env["SCRUB_DIAG"] == "1"
    }()

    public static func note(_ message: String) {   // l10n:content — diagnostic log text
        guard enabled else { return }
        let t = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 100_000)
        let line = "PLZSEEK " + String(format: "%.3f", t) + " " + message + "\n"
        try? FileHandle.standardOutput.write(contentsOf: Data(line.utf8))
    }
}
