#if os(iOS)
import CoreModels
import FeaturePlayback
import Foundation
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class PlozziOSScreenshotDirector {
    var request: Request?

    var tab: String?

    // MARK: Routing seams
    @ObservationIgnored var selectHomeTab: (() -> Void)?
    @ObservationIgnored var navigateToItem: ((MediaItem) -> Void)?
    @ObservationIgnored var firstHomeItem: (() -> MediaItem?)?
    @ObservationIgnored var firstDetailItem: (() -> MediaItem?)?
    @ObservationIgnored var detailItemAt: ((Int) -> MediaItem?)?
    @ObservationIgnored var navigateToPerson: ((MediaPerson, String?) -> Void)?
    @ObservationIgnored var navigateToLibrary: ((PlozziOSLibraryRoute) -> Void)?
    @ObservationIgnored var resetNavigation: (() -> Void)?
    @ObservationIgnored var startPlayback: ((MediaItem, Double) -> Void)?
    @ObservationIgnored var dismissPlayback: (() -> Void)?

    @ObservationIgnored var pageArrivals = 0

    func arrivalCheckpoint() -> Int { pageArrivals }

    func awaitArrival(after checkpoint: Int, timeout: Duration = .seconds(3)) async -> Outcome {
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled {
            if pageArrivals > checkpoint { return .ok }
            guard ContinuousClock.now < deadline else { return .timeout }
            do {
                try await Task.sleep(until: min(deadline, .now + .milliseconds(50)), clock: .continuous)
            } catch {
                return .cancelled
            }
        }
        return .cancelled
    }

    func notePageArrival() { pageArrivals += 1 }

    func captureDetailEntryBurst(
        item: MediaItem,
        frames: Int,
        fps: Double,
        push: () -> Void
    ) async -> String {
        #if DEBUG
        guard let directory = Self.directory else { return "no-container" }
        let burst = directory.appendingPathComponent(
            "burst-\(Int(Date().timeIntervalSince1970))", isDirectory: true
        )
        guard (try? FileManager.default.createDirectory(
            at: burst, withIntermediateDirectories: true
        )) != nil else { return "no-burst-dir" }
        let interval = UInt64(max(1_000_000, 1_000_000_000 / max(1, fps)))
        var index = 0

        @MainActor
        func captureFrame() {
            guard let scene = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                  let window = scene.windows.first(where: \.isKeyWindow)
                    ?? scene.windows.first else { return }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            guard let data = image.pngData() else { return }
            try? data.write(to: burst.appendingPathComponent(
                String(format: "f%03d.png", index)
            ))
            index += 1
        }

        for _ in 0..<8 {
            guard !Task.isCancelled else { return Outcome.cancelled.rawValue }
            captureFrame()
            try? await Task.sleep(nanoseconds: interval)
        }
        guard !Task.isCancelled else { return Outcome.cancelled.rawValue }
        push()
        for _ in 0..<max(1, frames) {
            captureFrame()
            try? await Task.sleep(nanoseconds: interval)
            if Task.isCancelled { return Outcome.cancelled.rawValue }
        }
        return "ok:\(burst.lastPathComponent)"
        #else
        return "debug-only"
        #endif
    }

    init() {}

    // MARK: File channel

    private static var directory: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    private static let requestFile = ".plozz-shots-request"
    private static let ackFile = ".plozz-shots-ack"

    private var poll: Task<Void, Never>?
    private var ackURL: URL?

    func finish(_ outcome: Outcome) {
        finish(outcome.rawValue)
    }

    func finish(_ text: String) {
        guard let ackURL else { return }
        try? text.write(to: ackURL, atomically: true, encoding: .utf8)
    }

    enum Outcome: String, Sendable {
        case ok
        case notFound
        case timeout
        case cancelled
    }

    func startWatchingForRequests() {
        #if DEBUG
        guard poll == nil,
              ProcessInfo.processInfo.environment["PLOZZ_SHOTS_NFS_HOST"] != nil,
              let directory = Self.directory
        else { return }

        let request = directory.appendingPathComponent(Self.requestFile)
        ackURL = directory.appendingPathComponent(Self.ackFile)
        // The host replaces the request file on each write, so a file watcher would need to
        // be rearmed after every request.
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

    enum Request: Equatable, Sendable {
        case home
        case detail(title: String)
        case person(title: String, person: String)
        case library(name: String?)
        case probe(title: String)
        case play(title: String, seconds: Double, pause: Bool)
        case rotate(landscape: Bool)
        case burst(title: String, frames: Int, fps: Double)
        case burstFirst(index: Int, frames: Int, fps: Double)
    }

    // MARK: URL

    @discardableResult
    func handle(url: URL) -> Bool {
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
        case "person":
            guard let title = query("title"), let person = query("person") else { return false }
            request = .person(title: title, person: person)
        case "library":
            request = .library(name: query("name"))
        case "probe":
            guard let title = query("title") else { return false }
            request = .probe(title: title)
        case "play":
            guard let title = query("title") else { return false }
            request = .play(
                title: title,
                seconds: query("at").flatMap(Double.init) ?? 0,
                pause: query("pause") == "1"
            )
        case "burstFirst":
            request = .burstFirst(
                index: query("index").flatMap(Int.init) ?? 0,
                frames: query("frames").flatMap(Int.init) ?? 90,
                fps: query("fps").flatMap(Double.init) ?? 30
            )
        case "burst":
            guard let title = query("title") else { return false }
            request = .burst(
                title: title,
                frames: query("frames").flatMap(Int.init) ?? 90,
                fps: query("fps").flatMap(Double.init) ?? 30
            )
        case "rotate":
            request = .rotate(landscape: query("to") == "landscape")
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

enum PlozziOSScreenshotSeed {
    @MainActor
    static func applyIfRequested(to appModel: PlozziOSAppModel) {
        #if DEBUG
        appModel.screenshotDirector.startWatchingForRequests()

        let environment = ProcessInfo.processInfo.environment
        guard let host = environment["PLOZZ_SHOTS_NFS_HOST"],
              let export = environment["PLOZZ_SHOTS_NFS_EXPORT"],
              !host.isEmpty,
              !export.isEmpty
        else { return }

        guard appModel.accounts.isEmpty else { return }

        let port = environment["PLOZZ_SHOTS_NFS_PORT"].flatMap(Int.init)
        let name = environment["PLOZZ_SHOTS_NFS_NAME"] ?? ""

        guard appModel.addNFSShare(
            host: host,
            port: port,
            exportPath: export,
            displayName: name
        ) else { return }

        Task { @MainActor in
            for _ in 0..<100 {
                if appModel.pendingLibrarySelection != nil
                    || appModel.profiles.firstRunProfileSetupComplete {
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if appModel.pendingLibrarySelection != nil {
                appModel.completeLibrarySelection()
            }
            guard !appModel.profiles.firstRunProfileSetupComplete else { return }
            appModel.confirmFirstRunProfile()
            appModel.completeFirstRunSeerrSetup()
            appModel.finishFirstRunThemeSelection()
        }
        #endif
    }

    static var holdsPlayerControls: Bool {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        return environment["PLOZZ_SHOTS_NFS_HOST"] != nil
            && environment["PLOZZ_SHOTS_HOLD_CONTROLS"] == "1"
        #else
        return false
        #endif
    }

    @MainActor
    static var pausesPlayback = false

    @MainActor
    static var pendingPlayerSeek: TimeInterval?

    @MainActor
    static func freezeIfRequested(_ viewModel: PlayerViewModel?) {
        #if DEBUG
        guard pausesPlayback, let viewModel else { return }
        pausesPlayback = false
        let target = pendingPlayerSeek
        pendingPlayerSeek = nil

        Task { @MainActor in
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(250))
                guard !viewModel.showBringUpSpinner else { continue }
                try? await Task.sleep(for: .seconds(2))
                break
            }
            if let target { await viewModel.seek(to: target) }
            for _ in 0..<80 {
                try? await Task.sleep(for: .milliseconds(250))
                if !viewModel.showBringUpSpinner { break }
            }
            try? await Task.sleep(for: .milliseconds(750))
            if !viewModel.controls.isPaused { viewModel.togglePlayPause() }
        }
        #endif
    }
}
#endif
