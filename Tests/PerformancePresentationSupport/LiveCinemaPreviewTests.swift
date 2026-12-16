import AppRuntime
import AVFoundation
@testable import CoreModels
import EnginePlozzigen
@testable import FeaturePlayback
import SwiftUI
import UIKit
import XCTest

/// Hosted by both simulator shells. A failed or empty pre-show may fall through
/// in the app, but it must never be reported as a successful live journey.
@MainActor
final class LiveCinemaPreviewTests: XCTestCase {
    func testServerPlex() async throws { try await run("plex", mode: .server) }
    func testServerJellyfin() async throws { try await run("jellyfin", mode: .server) }
    func testPlozzPlex() async throws { try await run("plex") }
    func testPlozzJellyfin() async throws { try await run("jellyfin") }
    func testPlozzEmby() async throws { try await run("emby") }
    func testPlozzSilo() async throws { try await run("silo") }
    func testPlozzSMB() async throws { try await run("smb") }
    func testPlozzNFS() async throws { try await run("nfs") }
    func testPlozzWebDAV() async throws { try await run("webdav") }
    func testPlozzFTP() async throws { try await run("ftp") }
    func testPlozzFTPS() async throws { try await run("ftps") }
    func testPlozzSFTP() async throws { try await run("sftp") }
    func testMixed() async throws { try await run("jellyfin", previewSource: "sftp") }

    private enum Failure: Error {
        case scene, feature, previewSource, missingPreview, incompleteQueue, playback, frames, naturalEnd, timeout
    }

    private struct Segment: Codable {
        let role: String
        let source: String
        let frameProof: String
        let progress: Double
        let firstFrameMilliseconds: Double
    }

    private struct Evidence: Encodable {
        let scenario: String
        let segments: [Segment]
    }

    private struct PreviewHost: View {
        let session: CinemaPreviewSession
        var body: some View {
            if let player = session.player {
                PlayerView(viewModel: player).id(ObjectIdentifier(player))
            }
        }
    }

    private func run(
        _ source: String, mode: CinemaPreviewSettings.Source = .plozz, previewSource: String? = nil
    ) async throws {
        guard let broker = ProcessInfo.processInfo.environment["PLOZZ_CINEMA_PREVIEW_BROKER"] else {
            throw XCTSkip("Requires the private Cinema Preview broker and an owned simulator.")
        }
        let scenario = previewSource == nil ? "\(mode.rawValue)-\(source)" : "mixed"
        let sources = LiveCinemaSources()
        do {
            let feature = try await sources.open(source, broker: broker, mixedFeature: previewSource != nil)
            let preview: LiveCinemaSources.Source
            if let previewSource { preview = try await sources.open(previewSource, broker: broker) }
            else { preview = feature }
            let segments = try await play(mode: mode, feature: feature, preview: preview, sources: sources)
            let data = try JSONEncoder().encode(Evidence(scenario: scenario, segments: segments))
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.name = "cinema-preview-\(scenario)"
            attachment.lifetime = .keepAlways
            add(attachment)
        } catch {
            // An underlying transport error may include a signed URL or a private path.
            let reason = (error as? Failure).map { String(describing: $0) } ?? String(describing: type(of: error))
            XCTFail("Cinema preview \(scenario): \(reason)")
        }
        await sources.close()
    }

    private func play(
        mode: CinemaPreviewSettings.Source, feature: LiveCinemaSources.Source,
        preview: LiveCinemaSources.Source, sources: LiveCinemaSources
    ) async throws -> [Segment] {
        let provider = feature.resolved.provider
        var item = try await provider.item(id: feature.featureID).taggingSource(feature.resolved.account.id)
        guard item.kind == .movie, !item.isExtra, !item.isTrailer, !item.opensExternalSource,
              provider.kind == .mediaShare || item.id == feature.featureID else { throw Failure.feature }
        if provider.kind == .mediaShare {
            item = item.selectingVersion(String(feature.featureID.dropFirst(2)))
        } else if let source = feature.mediaSourceID {
            item = item.selectingVersion(source)
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { throw Failure.scene }
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let session = CinemaPreviewSession()
        window.rootViewController = UIHostingController(rootView: PreviewHost(session: session))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            prior?.makeKeyAndVisible()
        }

        var settings = PlaybackSettings.default
        settings.cinemaPreviews = .init(isEnabled: true, source: mode, trailerCount: 1)
        let preferences = PlaybackPreferencesStore(namespace: sources.profileID)
        var running = true
        let presentation = Task { @MainActor in
            defer { running = false }
            try await session.playIfNeeded(
                before: item, startPosition: 0, accounts: sources.sources.map(\.resolved),
                profileID: sources.profileID, isKids: false, disabledLibraryKeys: [],
                settings: settings, offlineResolver: nil, behavior: .default, style: .default,
                subtitlePolicy: .inheriting(from: .default), audioPolicy: .inheriting(from: settings),
                preferences: preferences, factory: sources.engines, resolver: sources.resolver,
                streamingOptions: { _ in .init(quality: .original) },
                isCurrent: { !Task.isCancelled }, actions: { _, _ in AnyView(EmptyView()) }
            )
        }
        var segments: [Segment] = []
        var sessions: [UUID] = []
        var expected = 0
        do {
            // Plex selects real trailers longer than 3:30. Leave time inside
            // the 360-second XCTest allowance for feature frames and teardown.
            let deadline = ContinuousClock.now + .seconds(preview.name == "plex" ? 285 : 210)
            while running {
                guard ContinuousClock.now < deadline else { throw Failure.timeout }
                if let player = session.player, let current = session.current, session.index == segments.count {
                    let clip = current.clip
                    guard clip.sourceAccountID == preview.resolved.account.id,
                          clip.sourceAccountID != item.sourceAccountID || clip.id != item.id,
                          preview.configuration.previewItemIDs?.contains(clip.id) != false,
                          mode == .server || (current.isTrailer && current.advertised != nil)
                    else { throw Failure.previewSource }
                    expected = session.count
                    sessions.append(player.diagnosticSession)
                    segments.append(try await observe(player, item: clip, source: preview, preview: true))
                }
                try await Task.sleep(for: .milliseconds(35))
            }
            try await presentation.value
        } catch {
            session.cancel()
            presentation.cancel()
            _ = await presentation.result
            throw error
        }
        guard expected > 0 else { throw Failure.missingPreview }
        guard segments.count == expected, session.index == expected, session.player == nil else {
            throw Failure.incompleteQueue
        }
        // A failed clip also advances the index. Require the engines' real EOF
        // callbacks and completed stop path for these exact player sessions.
        let report = await PlaybackDiagnosticJournal.shared.report()
        guard let json = report.split(separator: "\n", maxSplits: 2).last else { throw Failure.naturalEnd }
        let entries = try JSONDecoder().decode(PlaybackDiagnosticJournal.Journal.self, from: Data(json.utf8)).entries
        for id in sessions {
            let terminal = entries.filter { $0.session == id && ($0.event == .ended || $0.event == .stopped) }
            guard terminal.map(\.event) == [.ended, .stopped] else { throw Failure.naturalEnd }
        }

        let movie = PlayerViewModel(
            provider: provider, itemID: item.id, mediaSourceID: item.selectedVersionID, offlineItem: item,
            playbackSettings: settings, streamingOptions: .init(quality: .original), startPosition: 0,
            engineFactory: sources.engines, authenticatedHTTPResolver: sources.resolver, preferencesStore: preferences
        )
        window.rootViewController = UIHostingController(rootView: PlayerView(viewModel: movie))
        do {
            segments.append(try await observe(movie, item: item, source: feature, preview: false))
        } catch {
            await movie.stop()
            throw error
        }
        await movie.stop()
        return segments
    }

    private func observe(
        _ player: PlayerViewModel, item: MediaItem, source: LiveCinemaSources.Source, preview: Bool
    ) async throws -> Segment {
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = ContinuousClock.now + .seconds(45)
        var attached: AVPlayerItem?
        var output = AVPlayerItemVideoOutput(outputSettings: nil)
        var first: (position: Double, milliseconds: Double, buffer: CVPixelBuffer)?
        var engineID = player.engineToken
        defer { attached?.remove(output) }
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if case .failed = player.phase { throw Failure.playback }
            guard !player.handoffDidStop else { throw Failure.frames }
            let engine = player.videoEngine
            let avItem = player.diagnosticsPlayer?.currentItem
            if avItem !== attached || player.engineToken != engineID {
                attached?.remove(output)
                output = AVPlayerItemVideoOutput(outputSettings: nil)
                avItem?.add(output)
                attached = avItem
                engineID = player.engineToken
                first = nil
            }
            if let request = player.handoffRequest, engine.hasPresentedVideoFrame,
               engine.makeVideoOutputView().window != nil {
                try source.verify(request, item: item, preview: preview)
                let frame: CVPixelBuffer?
                if let attached {
                    let time = attached.currentTime()
                    frame = output.hasNewPixelBuffer(forItemTime: time)
                        ? output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) : nil
                } else if let hybrid = engine as? PlozzigenVideoEngine, await hybrid.hasRenderedVideoFrame() {
                    frame = hybrid.previewVideoFrame()
                } else {
                    frame = nil
                }
                if let frame, player.engineToken == engineID, !player.handoffDidStop {
                    let position = engine.currentTime
                    if let first, first.buffer !== frame, position - first.position >= (preview ? 0.5 : 1.5) {
                        return Segment(
                            role: preview ? "preview" : "feature", source: source.name,
                            frameProof: attached == nil ? "softwareRender" : "pixelBuffers",
                            progress: position - first.position, firstFrameMilliseconds: first.milliseconds
                        )
                    }
                    if first == nil {
                        first = (position, (ProcessInfo.processInfo.systemUptime - started) * 1_000, frame)
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        throw Failure.frames
    }
}
