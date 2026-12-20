import AetherEngine
import AppKit

/// Run only on a disposable Intel runner, next to a copy of the app from the disk image.
@main
struct MacIntelSmoke {
    enum Failure: Error { case wrongHost, wrongBinary, launch, decode, noProgress }

    @MainActor
    static func main() async throws {
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
              CommandLine.arguments.count == 2 else { throw Failure.wrongHost }
        let directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let app = directory.appendingPathComponent("Plozz.app")
        let executable = app.appendingPathComponent("Contents/MacOS/PlozzMac")
        guard Bundle(url: app)?.bundleIdentifier == "com.thatcube.Plozz.Direct" else {
            throw Failure.wrongBinary
        }
        let process = Process()
        process.executableURL = executable
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(30)
        while NSRunningApplication(processIdentifier: process.processIdentifier)?.isFinishedLaunching != true {
            guard process.isRunning, ContinuousClock.now < deadline else { throw Failure.launch }
            try await Task.sleep(for: .milliseconds(100))
        }
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let result = try AetherEngine.swDecodeProbe(url: file, maxPackets: 90)
        guard result.openSucceeded, result.firstError == nil, result.framesDecoded >= 10,
              result.firstFrameWidth > 0, result.firstFrameHeight > 0 else { throw Failure.decode }
        guard let first = result.frameTimesSeconds.first, let last = result.frameTimesSeconds.last,
              last > first else { throw Failure.noProgress }
        guard process.isRunning else { throw Failure.launch }
        print("Plozz launched; decoded \(result.framesDecoded) \(result.codecName) frames with advancing timestamps.")
    }
}
