import Foundation
import Observation

/// The capture host treats an acknowledgment as permission to take the screenshot, so report
/// success only after reaching the requested screen, not when parsing the request.
@MainActor
@Observable
public final class ScreenshotDirector {
    public var request: Request?

    public var tab: String?

    public init() {}

    // MARK: File channel

    private static var directory: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    private static let requestFile = ".plozz-shots-request"
    private static let ackFile = ".plozz-shots-ack"

    private var poll: Task<Void, Never>?
    private var ackURL: URL?

    public func finish(_ outcome: Outcome) {
        finish(outcome.rawValue)
    }

    public func finish(_ text: String) {
        guard let ackURL else { return }
        try? text.write(to: ackURL, atomically: true, encoding: .utf8)
    }

    public enum Outcome: String, Sendable {
        case ok
        case notFound
    }

    public func startWatchingForRequests() {
        #if DEBUG
        guard poll == nil,
              captureIsRequested,
              let directory = Self.directory
        else { return }

        let request = directory.appendingPathComponent(Self.requestFile)
        ackURL = directory.appendingPathComponent(Self.ackFile)
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let line = try? String(contentsOf: request, encoding: .utf8) else { continue }
                try? FileManager.default.removeItem(at: request)
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let self,
                      !trimmed.isEmpty,
                      let url = URL(string: "plozz://shots/" + trimmed)
                else { continue }
                self.handle(url: url)
            }
        }
        #endif
    }

    private var captureIsRequested: Bool {
        let environment = ProcessInfo.processInfo.environment
        #if DEBUG && targetEnvironment(simulator)
        if environment["PLOZZ_SHOTS_SETTINGS"] == "1" { return true }
        if environment["PLOZZ_SHOTS_SEERR_URL"] != nil { return true }
        #endif
        return environment["PLOZZ_SHOTS_NFS_HOST"] != nil
    }

    public enum Request: Equatable, Sendable {
        case home
        case detail(title: String)
        case seerr(title: String)
        case person(title: String, person: String)
        case library(name: String?, sort: String?)
        case probe(title: String)
        case play(title: String, seconds: Double, panel: String?, pause: Bool, subtitles: Bool)
    }

    // MARK: URL

    @discardableResult
    public func handle(url: URL) -> Bool {
        #if !DEBUG
        return false
        #else
        guard url.scheme == "plozz",
              url.host == "shots",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return false }

        let verb = components.path.split(separator: "/").first.map(String.init) ?? ""
        let query = { (name: String) -> String? in
            components.queryItems?.first { $0.name == name }?.value
        }

        switch verb {
        case "home":
            request = .home
        case "detail":
            guard let title = query("title") else { return false }
            request = .detail(title: title)
        case "seerr":
            guard let title = query("title") else { return false }
            request = .seerr(title: title)
        case "person":
            guard let title = query("title"), let person = query("person") else { return false }
            request = .person(title: title, person: person)
        case "library":
            request = .library(name: query("name"), sort: query("sort"))
        case "probe":
            guard let title = query("title") else { return false }
            request = .probe(title: title)
        case "play":
            guard let title = query("title") else { return false }
            request = .play(
                title: title,
                seconds: query("at").flatMap(Double.init) ?? 0,
                panel: query("panel"),
                pause: query("pause") == "1",
                subtitles: query("subs") != "0"
            )
        case "tab":
            guard let name = query("name") else { return false }
            tab = name
        default:
            return false
        }
        return true
        #endif
    }
}
