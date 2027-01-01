#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
@testable import DownloadRuntime
import FeatureHomeCore
import FeaturePlayback
import Foundation
import MediaDownloads
import MediaTransportCore
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import AppShelliOS

@MainActor
final class DownloadPresentationTests: XCTestCase {
    func testPlaybackUsesTheChosenServerFileUnlessThatOriginalIsDownloaded() async throws {
        let defaultsName = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let settings = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        settings.settings.versionSelectionMode = .automatic
        let preferences = VersionPreferenceStore(defaults: defaults)
        let wasOffline = OfflineMode.shared.isEnabled
        OfflineMode.shared.setEnabled(false)
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        for kind in [MediaItemKind.movie, .episode] {
            let item = MediaItem(id: "title", title: "Test", kind: kind, sourceAccountID: "fixture",
                                 versions: [.init(id: "hd", height: 1080), .init(id: "uhd", height: 2160)])
            let provider = DownloadTrackProvider(kind: .jellyfin, versionedItems: [item])
            let storage = try temporaryStorage()
            var saved = DownloadedMediaRecord(
                identity: .external(source: "plozz-account:fixture", value: item.id), versionID: "hd",
                sourceKind: .managedHTTP, status: .completed, localFileName: "media.mp4",
                snapshot: PinnedMediaSnapshot(item: item)
            )
            let file = try storage.pinnedFileURL(for: saved)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
            let cases: [(String?, DownloadQuality, Bool)] = [
                ("uhd", DownloadQuality.original, false), ("hd", .original, true),
                ("hd", .hd720, false), (nil, .hd720, true)
            ]
            for (choice, quality, expectedLocal) in cases {
                saved.quality = quality
                let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(records: [saved.identityKey: saved])))
                let resolver = RegistryOfflinePlaybackResolver(registry: registry, storage: storage)
                let opened = DetailPlaybackSelection.resolve(
                    for: item, sources: [], sourceOverride: nil, versionOverride: choice, libraryOrigin: nil,
                    isLibraryOriginPinned: false, preferences: preferences, capabilities: .default
                ).playItem
                let prepared = try await PlaybackVersionChoiceModel().prepare(
                    opened, provider: provider, settings: settings, preferences: preferences, offlineResolver: resolver
                )
                let player = PlayerViewModel(provider: provider, itemID: prepared.id, mediaSourceID: prepared.selectedVersionID,
                                             offlineItem: prepared, offlinePlaybackResolver: resolver,
                                             engineFactory: .init(makeNative: { _ in BackgroundRecoveryEngine() }))
                await player.load()
                let expected = expectedLocal ? file : choice.map { provider.session.server.baseURL.appendingPathComponent("\($0).mp4") }
                XCTAssertEqual(player.diagnosticsStreamURL, expected, "\(kind) \(String(describing: choice)) \(quality)")
                await player.stop()
            }
        }
    }

    func testManuallyChosenItemBackedEditionPlaysItsOwnOriginal() async throws {
        let defaultsName = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let settings = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        settings.settings.versionSelectionMode = .automatic
        let preferences = VersionPreferenceStore(defaults: defaults)
        let wasOffline = OfflineMode.shared.isEnabled
        OfflineMode.shared.setEnabled(false)
        defer { OfflineMode.shared.setEnabled(wasOffline) }
        let editions = ["hd", "uhd"].map {
            MediaItem(id: $0, title: "Test", kind: .movie, providerIDs: ["imdb": "tt1234567"], sourceAccountID: "fixture")
        }
        let sources = editions.map {
            MediaSourceRef(accountID: "fixture", itemID: $0.id, kind: .movie, versions: [.synthesized(from: $0)])
        }
        let provider = DownloadTrackProvider(kind: .jellyfin, versionedItems: editions)
        let chosenID = try XCTUnwrap(sources[1].selectableVersions.first?.id)
        preferences.rememberVersion(sources[0].selectableVersions[0], forTitle: DetailPlaybackSelection.versionPreferenceKey(for: editions[1]))
        for (downloaded, quality, playsLocally) in [(editions[0], DownloadQuality.original, false),
                                                    (editions[1], .hd720, false), (editions[1], .original, true)] {
            let storage = try temporaryStorage()
            let saved = DownloadedMediaRecord(identity: .external(source: "imdb", value: "tt1234567"), sourceKind: .managedHTTP,
                                              quality: quality, status: .completed, localFileName: "media.mp4",
                                              snapshot: PinnedMediaSnapshot(item: downloaded))
            let file = try storage.pinnedFileURL(for: saved)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
            let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(records: [saved.identityKey: saved])))
            let resolver = RegistryOfflinePlaybackResolver(registry: registry, storage: storage)
            var title = editions[0]
            title.sources = sources
            let opened = DetailPlaybackSelection.resolve(
                for: title, sources: sources, sourceOverride: nil, versionOverride: chosenID, libraryOrigin: nil,
                isLibraryOriginPinned: false, preferences: preferences, capabilities: .default
            ).playItem
            let prepared = try await PlaybackVersionChoiceModel().prepare(opened, provider: provider, settings: settings,
                                                                          preferences: preferences, offlineResolver: resolver)
            XCTAssertEqual(prepared.id, "uhd")
            XCTAssertNil(prepared.selectedVersionID, "Item-backed versions must not send a synthetic picker ID to the server.")
            let player = PlayerViewModel(provider: provider, itemID: prepared.id, mediaSourceID: prepared.selectedVersionID,
                                         offlineItem: prepared, offlinePlaybackResolver: resolver,
                                         engineFactory: .init(makeNative: { _ in BackgroundRecoveryEngine() }))
            await player.load()
            XCTAssertEqual(player.diagnosticsStreamURL, playsLocally ? file : provider.session.server.baseURL.appendingPathComponent("uhd.mp4"))
            await player.stop()
        }
    }

    func testDownloadNavigationPreservesExactSourceAndSeasonForEveryTransferState() throws {
        let model = PlozziOSDownloadsModel(initializationError: "fixture")
        for status in [DownloadStatus.queued, .preparing, .downloading, .paused, .failed, .completed] {
            var saved = record()
            saved.status = status
            saved.snapshot.sourceAccountID = "selected-account"
            saved.snapshot.sourceItemID = "selected-episode"
            saved.snapshot.seriesID = "selected-show"
            saved.snapshot.seasonID = "selected-season"
            saved.snapshot.kind = .episode
            let episode = try XCTUnwrap(model.detailItem(for: saved))
            let show = try XCTUnwrap(PlozziOSDownloadNavigationAction.navigation(for: episode))
            XCTAssertEqual(show.action, .goToSeason)
            XCTAssertEqual(show.item.id, "selected-show")
            XCTAssertEqual(show.item.kind, .series)
            XCTAssertEqual(show.item.sourceAccountID, "selected-account")
            XCTAssertEqual(show.item.seasonID, "selected-season")

            saved.snapshot.kind = .movie
            let movie = try XCTUnwrap(model.detailItem(for: saved))
            let target = try XCTUnwrap(PlozziOSDownloadNavigationAction.navigation(for: movie))
            XCTAssertEqual(target.action, .goToMovie)
            XCTAssertEqual(target.item, movie)
        }
    }

    func testDownloadNavigationDoesNotInventMissingShowIdentity() throws {
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, sourceAccountID: "account")
        XCTAssertNil(PlozziOSDownloadNavigationAction.navigation(for: episode))
        var seasonEpisode = episode
        seasonEpisode.seasonID = "season"
        let season = try XCTUnwrap(PlozziOSDownloadNavigationAction.navigation(for: seasonEpisode))
        XCTAssertEqual(season.item.id, "season")
        XCTAssertEqual(season.item.kind, .season)
        XCTAssertEqual(season.item.sourceAccountID, "account")
    }

    func testReducedJellyfinAndEmbyDownloadsKeepEmbeddedTextSubtitlesOffline() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let storage = try temporaryStorage()
            var saved = record(versionID: "selected")
            saved.managedHTTPSource = .init(
                provider: kind, accountID: "emby", itemID: "episode",
                mediaSourceID: "selected", quality: .hd720
            )
            let destination = try storage.pinnedFileURL(for: saved)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: destination)
            let srt = storage.root.appendingPathComponent("extracted.srt")
            let vtt = storage.root.appendingPathComponent("extracted.vtt")
            try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n\n".utf8).write(to: srt)
            try Data("WEBVTT\n\n00:00:03.000 --> 00:00:04.000\nBonjour\n\n".utf8).write(to: vtt)
            let tracks = [
                try embeddedSubtitle(kind: kind, id: 2, language: "en", format: "srt", forced: true),
                try embeddedSubtitle(kind: kind, id: 3, language: "fr", format: "vtt", hearingImpaired: true),
                MediaTrack(id: 4, kind: .subtitle, displayTitle: "External", language: "es", codec: "srt",
                           deliverySource: .localFile(srt), isExternal: true),
                MediaTrack(id: 5, kind: .subtitle, displayTitle: "PGS", codec: "pgssub", isImageBasedSubtitle: true),
                MediaTrack(id: 6, kind: .subtitle, displayTitle: "Not extractable", codec: "unknown"),
                MediaTrack(id: 7, kind: .audio, displayTitle: "Audio")
            ]
            let requests = SubtitleAuthorizationCounter()
            let status = try await PlozziOSOfflineSubtitles.save(
                record: saved, destination: destination, policy: .default,
                provider: DownloadTrackProvider(kind: kind, sidecars: tracks), authorize: {},
                resolve: { locator in
                    let request = await requests.increment()
                    XCTAssertEqual(locator.provider, kind)
                    XCTAssertEqual(locator.accountID, "emby")
                    XCTAssertEqual(locator.itemID, "episode")
                    XCTAssertEqual(locator.mediaSourceID, "selected")
                    XCTAssertEqual(locator.purpose, .subtitle)
                    XCTAssertEqual(locator.resource.path, "Videos/episode/selected/Subtitles/\(request + 1)/0/Stream.\(request == 1 ? "srt" : "vtt")")
                    return request == 1 ? srt : vtt
                }
            )
            XCTAssertEqual(status, .saved)
            let count = await requests.increment() - 1
            XCTAssertEqual(count, 2, "Extract only the supported embedded text tracks")
            try FileManager.default.removeItem(at: srt)
            try FileManager.default.removeItem(at: vtt)
            OfflineMode.shared.setEnabled(true)
            let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(records: [saved.identityKey: saved])))
            let resolver = RegistryOfflinePlaybackResolver(registry: registry, storage: storage)
            let item = try XCTUnwrap(PlozziOSDownloadsModel(initializationError: "fixture").detailItem(for: saved))
            let resolved = await resolver.localPlaybackAsset(for: item, versionID: "selected")
            let asset = try XCTUnwrap(resolved)
            XCTAssertEqual(asset.subtitleTracks.map(\.language), ["en", "fr", "es"])
            XCTAssertEqual(asset.subtitleTracks.map(\.isForced), [true, false, false])
            XCTAssertEqual(asset.subtitleTracks.map(\.isHearingImpaired), [false, true, false])
            XCTAssertEqual(asset.subtitleTracks.map(\.displayTitle), ["Caption 2", "Caption 3", "External"])
            for track in asset.subtitleTracks {
                guard case .localFile(let url)? = track.deliverySource else { return XCTFail("Expected durable local subtitles") }
                let text = try XCTUnwrap(SubtitleCueParser.decodeText(Data(contentsOf: url)))
                let cues = SubtitleCueParser.parseCues(text)
                XCTAssertEqual(cues.count, 1)
            }
        }
    }

    func testEmbeddedSubtitleExtractionLeavesOriginalAndOtherProvidersUnchanged() async throws {
        for kind in [ProviderKind.jellyfin, .emby, .plex] {
            for original in [true, false] {
                if kind != .plex && !original { continue }
                let storage = try temporaryStorage()
                var saved = record()
                saved.managedHTTPSource = .init(
                    provider: kind, accountID: "emby", itemID: "episode",
                    mediaSourceID: "selected", quality: original ? .original : .hd720
                )
                let destination = try storage.pinnedFileURL(for: saved)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let track = try embeddedSubtitle(kind: kind)
                let status = try await PlozziOSOfflineSubtitles.save(
                    record: saved, destination: destination, policy: .default,
                    provider: DownloadTrackProvider(kind: kind, sidecars: [track]), authorize: {},
                    resolve: { _ in XCTFail("Do not extract embedded tracks for this request"); throw AppError.invalidResponse }
                )
                XCTAssertEqual(status, .saved)
                XCTAssertTrue(try OfflineSubtitleStore.files(beside: destination).isEmpty)
            }
        }
    }

    func testEmbeddedSubtitleExtractionHonorsSavedOptOut() async throws {
        let storage = try temporaryStorage()
        var saved = record()
        saved.managedHTTPSource = .init(
            provider: .jellyfin, accountID: "emby", itemID: "episode", mediaSourceID: "selected",
            quality: .hd720, includesTextSubtitleTracks: false
        )
        let destination = try storage.pinnedFileURL(for: saved)
        let status = try await PlozziOSOfflineSubtitles.save(
            record: saved, destination: destination, policy: .default,
            provider: DownloadTrackProvider(kind: .jellyfin, sidecars: [try embeddedSubtitle()]), authorize: {},
            resolve: { _ in XCTFail("Saved opt-out must be preserved"); throw AppError.invalidResponse }
        )
        XCTAssertEqual(status, .saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathExtension("subtitles.json").path))
    }

    func testEmbeddedSubtitleFailurePreservesSavedTracksAndCanBeRetried() async throws {
        let storage = try temporaryStorage()
        var saved = record()
        saved.managedHTTPSource = .init(
            provider: .emby, accountID: "emby", itemID: "episode", mediaSourceID: "selected", quality: .hd720
        )
        let destination = try storage.pinnedFileURL(for: saved)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let video = Data([1, 2, 3])
        try video.write(to: destination)
        let oldTrack = MediaTrack(id: 9, kind: .subtitle, displayTitle: "Previously saved", language: "es")
        try OfflineSubtitleStore.save([
            .init(track: oldTrack, data: Data("1\n00:00:01,000 --> 00:00:02,000\nHola\n".utf8), format: "srt")
        ], beside: destination)
        let extracted = storage.root.appendingPathComponent("extracted.srt")
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: extracted)
        let tracks = [try embeddedSubtitle(kind: .emby), try embeddedSubtitle(kind: .emby, id: 3, language: "fr")]
        let provider = DownloadTrackProvider(kind: .emby, sidecars: tracks)
        let partial = try await PlozziOSOfflineSubtitles.save(
            record: saved, destination: destination, policy: .default, provider: provider, authorize: {},
            resolve: { locator in
                if locator.resource.path.contains("/3/") { throw URLError(.timedOut) }
                return extracted
            }
        )
        XCTAssertEqual(partial, .unavailable)
        XCTAssertEqual(try OfflineSubtitleStore.files(beside: destination).map(\.language), ["en", "es"])
        let retried = try await PlozziOSOfflineSubtitles.save(
            record: saved, destination: destination, policy: .default, provider: provider, authorize: {},
            resolve: { _ in extracted }
        )
        XCTAssertEqual(retried, .saved)
        XCTAssertEqual(try OfflineSubtitleStore.files(beside: destination).map(\.language), ["en", "fr"])
        XCTAssertEqual(try Data(contentsOf: destination), video)
        XCTAssertEqual(saved.status, .completed)
    }

    func testEmbeddedSubtitleLocatorsCannotCrossDownloadIdentity() async throws {
        let storage = try temporaryStorage()
        var saved = record()
        saved.managedHTTPSource = .init(
            provider: .jellyfin, accountID: "emby", itemID: "episode", mediaSourceID: "selected", quality: .hd720
        )
        let destination = try storage.pinnedFileURL(for: saved)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let locators = [
            try embeddedSubtitle(accountID: "another-account"),
            try embeddedSubtitle(itemID: "another-item"),
            try embeddedSubtitle(sourceID: "another-source"),
            try embeddedSubtitle(purpose: .mediaStream)
        ]
        let status = try await PlozziOSOfflineSubtitles.save(
            record: saved, destination: destination, policy: .default,
            provider: DownloadTrackProvider(kind: .jellyfin, sidecars: locators), authorize: {},
            resolve: { _ in XCTFail("Mismatched identities must not be resolved"); throw AppError.invalidResponse }
        )
        XCTAssertEqual(status, .unavailable)
        XCTAssertTrue(try OfflineSubtitleStore.files(beside: destination).isEmpty)
    }

    func testEmbeddedSubtitleExtractionCancellationDoesNotPublishPartialFiles() async throws {
        let storage = try temporaryStorage()
        var saved = record()
        saved.managedHTTPSource = .init(
            provider: .jellyfin, accountID: "emby", itemID: "episode", mediaSourceID: "selected", quality: .hd720
        )
        let destination = try storage.pinnedFileURL(for: saved)
        do {
            _ = try await PlozziOSOfflineSubtitles.save(
                record: saved, destination: destination, policy: .default,
                provider: DownloadTrackProvider(kind: .jellyfin, sidecars: [try embeddedSubtitle()]), authorize: {},
                resolve: { _ in throw CancellationError() }
            )
            XCTFail("Cancellation must propagate")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathExtension("subtitles.json").path))
    }

    func testExternalDownloadSubtitlesStayPlayableAfterTemporarySourcesDisappear() async throws {
        let storage = try temporaryStorage()
        var saved = record(versionID: "selected")
        saved.managedHTTPSource = .init(provider: .plex, accountID: "emby", itemID: "episode", mediaSourceID: "selected")
        let folder = try storage.pinnedFolderURL(forKey: saved.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = try storage.pinnedFileURL(for: saved)
        try Data([1]).write(to: destination)
        var tracks: [MediaTrack] = []
        let samples = [
            ("srt", "1\n00:00:01,000 --> 00:00:02,000\nHello\n\n"),
            ("vtt", "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nBonjour\n\n"),
            ("ass", "[Script Info]\nScriptType: v4.00+\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Hola\n")
        ]
        var temporaryFiles: [URL] = []
        for (index, sample) in samples.enumerated() {
            let file = storage.root.appendingPathComponent("source-\(index).\(sample.0)")
            try Data(sample.1.utf8).write(to: file)
            temporaryFiles.append(file)
            tracks.append(.init(id: index, kind: .subtitle, displayTitle: "Caption \(index)", language: "en",
                                codec: sample.0, isForced: true, isHearingImpaired: true,
                                deliverySource: .localFile(file), isExternal: true))
        }
        tracks.append(.init(id: 50, kind: .subtitle, displayTitle: "Embedded", codec: "srt"))
        tracks.append(.init(id: 51, kind: .subtitle, displayTitle: "Unavailable", codec: "pgs",
                            isImageBasedSubtitle: true, isExternal: true))
        let result = try await PlozziOSOfflineSubtitles.save(
            record: saved, destination: destination, policy: .default,
            provider: DownloadTrackProvider(kind: .plex, sidecars: tracks), authorize: {},
            resolve: { _ in XCTFail("Local files need no HTTP"); throw AppError.invalidResponse }
        )
        XCTAssertEqual(result, .unavailable, "Only the inaccessible external track should produce a warning")
        for file in temporaryFiles { try FileManager.default.removeItem(at: file) }
        OfflineMode.shared.setEnabled(true)
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(records: [saved.identityKey: saved])))
        let resolver = RegistryOfflinePlaybackResolver(registry: registry, storage: storage)
        let item = try XCTUnwrap(PlozziOSDownloadsModel(
            initializationError: "fixture"
        ).detailItem(for: saved))
        let resolvedAsset = await resolver.localPlaybackAsset(for: item, versionID: "selected")
        let asset = try XCTUnwrap(resolvedAsset)
        XCTAssertEqual(asset.subtitleTracks.count, 3)
        for track in asset.subtitleTracks {
            XCTAssertTrue(track.isForced)
            XCTAssertTrue(track.isHearingImpaired)
            guard case .localFile(let url)? = track.deliverySource else { return XCTFail("Must be durable/local") }
            let text = try XCTUnwrap(SubtitleCueParser.decodeText(Data(contentsOf: url)))
            XCTAssertFalse(SubtitleCueParser.parseCues(text).isEmpty)
        }
    }

    func testSubtitleSaveRechecksAuthorizationBeforePublishingFiles() async throws {
        let storage = try temporaryStorage()
        var saved = record()
        saved.managedHTTPSource = .init(provider: .jellyfin, accountID: "emby", itemID: "episode", mediaSourceID: "selected")
        let file = storage.root.appendingPathComponent("source.srt")
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: file)
        let track = MediaTrack(id: 1, kind: .subtitle, displayTitle: "English", codec: "srt",
                               deliverySource: .localFile(file), isExternal: true)
        let authorization = SubtitleAuthorizationCounter()
        let destination = try storage.pinnedFileURL(for: saved)
        do {
            _ = try await PlozziOSOfflineSubtitles.save(
                record: saved, destination: destination, policy: .default,
                provider: DownloadTrackProvider(kind: .jellyfin, sidecars: [track]),
                authorize: {
                    if await authorization.increment() >= 4 { throw CancellationError() }
                },
                resolve: { _ in throw AppError.invalidResponse }
            )
            XCTFail("A changed profile/server user cannot publish subtitle assets")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathExtension("subtitles.json").path))
    }

    func testSubtitleOnlyRetryUsesExistingToastAndLeavesVideoComplete() async throws {
        let storage = try temporaryStorage()
        let saved = record()
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(records: [saved.identityKey: saved])))
        let attempts = SubtitleAuthorizationCounter()
        let model = makeModel(
            registry: registry, storage: storage, probe: ArtworkProbe(data: imageData()),
            saveSubtitles: { _, _, _ in
                if await attempts.increment() == 1 { throw URLError(.timedOut) }
                return .saved
            }
        )
        let presenter = TransientStatusPresenter()
        model.statusPresenter = presenter
        await model.refreshSubtitles(saved)
        XCTAssertTrue(String(localized: try XCTUnwrap(presenter.message?.text)).contains("Some subtitles couldn't be saved"))
        XCTAssertEqual(model.records.first?.status, .completed)
        XCTAssertEqual(model.records.first?.subtitleStatus, .unavailable)
        await model.refreshSubtitles(saved)
        XCTAssertEqual(String(localized: try XCTUnwrap(presenter.message?.text)), "Subtitles updated.")
        XCTAssertEqual(model.records.first?.subtitleStatus, .saved)
        XCTAssertTrue(model.subtitleState.refreshing.isEmpty)
        model.beginProfileTransition()
        await model.quiesceForProfileSwitch()
    }

    func testSubtitleCompletionWarningSurvivesCoalescedRecordReloads() async throws {
        let saved = record()
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(records: [saved.identityKey: saved])))
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(), probe: ArtworkProbe(data: imageData())
        )
        defer { model.beginProfileTransition() }
        let presenter = TransientStatusPresenter()
        model.statusPresenter = presenter
        try await waitUntil { model.records.count == 1 }
        try await registry.setStatus(identityKey: saved.identityKey, .downloading)
        try await registry.markCompleted(identityKey: saved.identityKey, totalBytes: 10, subtitleStatus: .unavailable)
        try await waitUntil { presenter.message != nil }
        XCTAssertTrue(String(localized: try XCTUnwrap(presenter.message?.text)).contains("Some subtitles couldn't be saved"))
        try await waitUntil { model.records.first?.status == .completed }
        presenter.dismiss()
        try await registry.setRuntime(identityKey: saved.identityKey, runtime: 123)
        try await waitUntil { model.records.first?.snapshot.runtime == 123 }
        XCTAssertNil(presenter.message, "Unrelated updates must not repeat a subtitle warning")
    }

    func testBackgroundSubtitleWarningIsPresentedOnceOnForegroundActivation() async throws {
        for offline in [false, true] {
            let saved = record()
            let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(records: [saved.identityKey: saved])))
            let model = makeModel(
                registry: registry, storage: try temporaryStorage(), probe: ArtworkProbe(data: imageData()),
                startsActive: false
            )
            defer { model.beginProfileTransition(); OfflineMode.shared.setEnabled(false) }
            let presenter = TransientStatusPresenter()
            model.statusPresenter = presenter
            try await waitUntil { model.records.count == 1 }
            OfflineMode.shared.setEnabled(offline)
            await model.setApplicationActive(false)
            try await registry.setStatus(identityKey: saved.identityKey, .downloading)
            try await registry.markCompleted(identityKey: saved.identityKey, totalBytes: 10, subtitleStatus: .unavailable)
            try await waitUntil { model.records.first?.subtitleStatus == .unavailable }
            XCTAssertNil(presenter.message)
            await model.setApplicationActive(true)
            try await waitUntil { presenter.message != nil }
            XCTAssertTrue(String(localized: try XCTUnwrap(presenter.message?.text)).contains("Some subtitles couldn't be saved"))
            try await waitUntil { await registry.record(forKey: saved.identityKey)?.subtitleWarningID == nil }
            presenter.dismiss()
            await model.setApplicationActive(false)
            await model.setApplicationActive(true)
            XCTAssertNil(presenter.message, "A delivered warning must not repeat")
        }
    }

    func testPersistedSubtitleWarningsWaitForExistingToastAndDrainIndividually() async throws {
        let first = record(id: "first")
        let second = record(id: "second")
        let store = InMemoryDownloadedMediaStore(.init(records: [first.identityKey: first, second.identityKey: second]))
        let original = DownloadedMediaRegistry(store: store)
        try await original.setSubtitleStatus(identityKey: first.identityKey, .unavailable)
        try await original.setSubtitleStatus(identityKey: second.identityKey, .unavailable)
        let restored = try JSONDecoder().decode(
            DownloadedMediaRegistryState.self, from: JSONEncoder().encode(store.load())
        )
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(restored))
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(), probe: ArtworkProbe(data: imageData()),
            startsActive: false
        )
        defer { model.beginProfileTransition() }
        let presenter = TransientStatusPresenter()
        model.statusPresenter = presenter
        presenter.present(icon: "info.circle", text: "Existing toast", isProgress: true)
        await model.setApplicationActive(true)
        XCTAssertEqual(String(localized: try XCTUnwrap(presenter.message?.text)), "Existing toast")
        let stillPending = await registry.all().filter { $0.subtitleWarningID != nil }
        XCTAssertEqual(stillPending.count, 2)
        presenter.dismiss()
        try await waitUntil { presenter.message != nil }
        let firstText = String(localized: try XCTUnwrap(presenter.message?.text))
        XCTAssertTrue(firstText.contains("Some subtitles couldn't be saved"))
        try await waitUntil { await registry.all().filter { $0.subtitleWarningID != nil }.count == 1 }
        presenter.dismiss()
        try await waitUntil { presenter.message != nil }
        let secondText = String(localized: try XCTUnwrap(presenter.message?.text))
        XCTAssertTrue(secondText.contains("Some subtitles couldn't be saved"))
        XCTAssertNotEqual(firstText, secondText)
        try await waitUntil { await registry.all().allSatisfy { $0.subtitleWarningID == nil } }
        presenter.dismiss()
        await model.setApplicationActive(true)
        XCTAssertNil(presenter.message)
    }

    func testSubtitleWarningsRespectRemovalRetirementAndServerUserAuthorization() async throws {
        var removed = record(id: "removed")
        removed.snapshot.sourceUserID = "a"
        var authorized = record(id: "authorized")
        authorized.snapshot.sourceUserID = "a"
        var otherUser = record(id: "other-user")
        otherUser.snapshot.sourceUserID = "b"
        let store = InMemoryDownloadedMediaStore(.init(records: Dictionary(
            uniqueKeysWithValues: [removed, authorized, otherUser].map { ($0.identityKey, $0) }
        )))
        let registry = DownloadedMediaRegistry(store: store)
        let storage = try temporaryStorage()
        let model = makeModel(
            registry: registry, storage: storage, probe: ArtworkProbe(data: imageData()),
            startsActive: false, sourceUserID: { _ in "a" }
        )
        let presenter = TransientStatusPresenter()
        model.statusPresenter = presenter
        for record in [removed, authorized, otherUser] {
            try await registry.setSubtitleStatus(identityKey: record.identityKey, .unavailable)
        }
        try await registry.remove(identityKey: removed.identityKey)
        model.beginProfileTransition()
        await model.setApplicationActive(true)
        XCTAssertNil(presenter.message, "Retired models cannot deliver another profile's warnings")
        let reopened = DownloadedMediaRegistry(store: store)
        let replacement = makeModel(
            registry: reopened, storage: storage, probe: ArtworkProbe(data: imageData()),
            sourceUserID: { _ in "a" }
        )
        defer { replacement.beginProfileTransition() }
        replacement.statusPresenter = presenter
        try await waitUntil { presenter.message != nil }
        XCTAssertTrue(String(localized: try XCTUnwrap(presenter.message?.text)).hasPrefix("authorized:"))
        try await waitUntil { await reopened.record(forKey: authorized.identityKey)?.subtitleWarningID == nil }
        presenter.dismiss()
        await replacement.setApplicationActive(true)
        XCTAssertNil(presenter.message)
        let retained = await reopened.record(forKey: otherUser.identityKey)
        XCTAssertNotNil(retained?.subtitleWarningID, "Another server user's warning must not be consumed")
    }

    override func setUp() async throws {
        try await super.setUp()
        let preference = UserDefaults.standard.object(forKey: OfflineMode.preferenceKey)
        let policy = OfflineMode.shared.isEnabled
        UserDefaults.standard.set(false, forKey: OfflineMode.preferenceKey)
        OfflineMode.shared.setEnabled(false)
        addTeardownBlock {
            UserDefaults.standard.set(preference, forKey: OfflineMode.preferenceKey)
            OfflineMode.shared.setEnabled(policy)
        }
    }

    func testPinnedArtworkLoadsThroughTheSharedCardCacheWhileOffline() async throws {
        let storage = try temporaryStorage()
        let folder = try storage.pinnedFolderURL(forKey: record().identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("offline-poster.png")
        try imageData().write(to: url)
        let previous = OfflineMode.shared.isEnabled
        OfflineMode.shared.setEnabled(true)
        defer { OfflineMode.shared.setEnabled(previous) }

        let image = await ArtworkImageCache.shared.image(for: url, variant: .posterCard)
        XCTAssertNotNil(image, "Home and Watchlist must decode pinned file URLs without a server or a warm cache.")
    }

    func testDelayedWatchMutationKeepsItsCapturedServerUser() async throws {
        let account = Account(
            id: "emby",
            server: .init(id: "server", name: "Server", baseURL: URL(string: "https://fixture.invalid")!, provider: .plex),
            userID: "owner", userName: "Owner", deviceID: "fixture"
        )
        let profile = Profile(name: "Downloads")
        let viewerA = profile.settingHomeUserBinding(.init(homeUserID: "a", name: "A"), forPlexAccount: account.id)
        let viewerB = profile.settingHomeUserBinding(.init(homeUserID: "b", name: "B"), forPlexAccount: account.id)
        let scopeA = WatchMutationServerScope(profile: viewerA, accounts: [account])
        let scopeB = WatchMutationServerScope(profile: viewerB, accounts: [account])
        var a = record(versionID: "a")
        a.snapshot.sourceUserID = scopeA.accounts[0].downloadUserID
        var b = record(versionID: "b")
        b.snapshot.sourceUserID = scopeB.accounts[0].downloadUserID
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: [a.identityKey: a, b.identityKey: b]
        )))
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(), probe: ArtworkProbe(data: imageData()),
            startsActive: false, profileID: profile.id,
            sourceUserID: { _ in scopeB.accounts[0].downloadUserID }
        )
        defer { model.beginProfileTransition() }
        let item = try XCTUnwrap(model.playbackItem(for: a))
        let mutation = try XCTUnwrap(WatchMutationFactory.playbackStop(
            item: item, position: 42, watchedPercent: 20, primaryAccountID: account.id,
            additionalSources: [], crossServerSync: false
        )).bindingServerScope(scopeA)
        await model.applyWatchMutation(mutation)
        let updatedA = await registry.record(forKey: a.identityKey)
        let unchangedB = await registry.record(forKey: b.identityKey)
        XCTAssertEqual(updatedA?.snapshot.resumePosition, 42)
        XCTAssertNil(unchangedB?.snapshot.resumePosition)
    }

    func testOfflineEpisodeNeighborsExcludeMissingAndUnfinishedFiles() async throws {
        let previous = OfflineMode.shared.isEnabled
        OfflineMode.shared.setEnabled(true)
        defer { OfflineMode.shared.setEnabled(previous) }
        var completed = record(id: "complete")
        completed.snapshot.episodeNumber = 1
        var unfinished = record(id: "unfinished")
        unfinished.snapshot.episodeNumber = 2
        unfinished.status = .paused
        var missing = record(id: "missing")
        missing.snapshot.episodeNumber = 3
        let values = [completed, unfinished, missing]
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: Dictionary(uniqueKeysWithValues: values.map { ($0.identityKey, $0) })
        )))
        let storage = try temporaryStorage()
        let file = try storage.pinnedFileURL(for: completed)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: file)
        let model = makeModel(
            registry: registry, storage: storage, probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == values.count }
        XCTAssertEqual(model.offlineLibrary.shows.first?.records.map(\.identityKey), [completed.identityKey])
        let neighbors = model.offlineNeighborItems(for: try XCTUnwrap(model.playbackItem(for: completed)))
        XCTAssertNil(neighbors?.previous)
        XCTAssertNil(neighbors?.next)
        XCTAssertNil(model.downloadedRecord(matching: try XCTUnwrap(model.playbackItem(for: missing))))
    }

    func testDownloadHeadingCentersAndMovesWithinTheSameRowWhenStatusAppears() throws {
        do {
            var titlePositions: [CGFloat] = []
            var heights: [Int] = []
            for showsStatus in [false, true] {
                let renderer = ImageRenderer(content:
                    SeasonEpisodeRowContent(
                        number: 8, title: "The Envoys", reservesStatusSpace: true,
                        showsStatus: showsStatus
                    ) {
                        SeasonEpisodeRowArtwork(showsMediaEdge: false) { Color.gray }
                    } status: {
                        Text("Downloaded")
                    } accessory: {
                        Image(systemName: "arrow.down.circle").frame(width: 44, height: 44)
                    }
                    .frame(width: 370)
                    .padding(16)
                    .background(.black)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en"))
                )
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.cgImage)
                heights.append(image.height)
                let text = try recognizedText(image)
                let title = try XCTUnwrap(text.first { $0.text.contains("Envoys") })
                titlePositions.append(title.bounds.midY)
                let labels = text.filter {
                    $0.text.contains("Envoys") || $0.text.contains("Episode") || $0.text.contains("Downloaded")
                }
                let bounds = labels.reduce(CGRect.null) { $0.union($1.bounds) }
                XCTAssertEqual(bounds.midY, 0.5, accuracy: 0.06, "Visible text should be centered in the row.")
                XCTAssertEqual(text.contains { $0.text.contains("Downloaded") }, showsStatus)
                let attachment = XCTAttachment(image: UIImage(cgImage: image))
                attachment.name = "centered-episode-status-\(showsStatus)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            XCTAssertEqual(heights[0], heights[1])
            XCTAssertGreaterThan(titlePositions[1], titlePositions[0], "The title moves up as status appears.")
        }
    }

    func testEpisodeDownloadRowsReserveStatusHeightAcrossTransferStates() throws {
        let widths: [CGFloat] = [320, 402, 768]
        for width in widths {
            for size in [DynamicTypeSize.large, .accessibility3] {
                var heights: [CGFloat] = []
                for status in ["", "Preparing Download", "46% · 47.6 MB/s · 1 min remaining", "Downloaded"] {
                    let renderer = ImageRenderer(content:
                        SeasonEpisodeRowContent(
                            number: 8, title: "The Envoys", reservesStatusSpace: true,
                            showsStatus: !status.isEmpty
                        ) {
                            SeasonEpisodeRowArtwork(showsMediaEdge: false) { Color.gray }
                        } status: {
                            Text(verbatim: status)
                        } accessory: {
                            Color.clear.frame(width: 44, height: 44)
                        }
                        .frame(width: width)
                        .environment(\.dynamicTypeSize, size)
                        .environment(\.locale, Locale(identifier: "en"))
                    )
                    heights.append(try XCTUnwrap(renderer.uiImage).size.height)
                }
                if size.isAccessibilitySize {
                    XCTAssertGreaterThanOrEqual(heights[2], heights[0])
                    XCTAssertEqual(heights[0], heights[3], accuracy: 1)
                } else {
                    let baseline = ImageRenderer(content:
                        SeasonEpisodeRowContent(number: 8, title: "The Envoys") {
                            SeasonEpisodeRowArtwork(showsMediaEdge: false) { Color.gray }
                        } status: {
                            EmptyView()
                        } accessory: {
                            Color.clear.frame(width: 44, height: 44)
                        }
                        .frame(width: width)
                        .environment(\.dynamicTypeSize, size)
                        .environment(\.locale, Locale(identifier: "en"))
                    )
                    let baselineHeight = try XCTUnwrap(baseline.uiImage).size.height
                    XCTAssertLessThanOrEqual(heights[0] - baselineHeight, 16, "Reserve at most one caption line.")
                    for height in heights {
                        XCTAssertEqual(height, heights[0], accuracy: 1, "Width \(width), size \(size)")
                    }
                }
            }
        }
    }

    func testEpisodePreparationBelongsToItsRowsNotTheBulkHeader() {
        let season = MediaItem(id: "season", title: "Season 1", kind: .season)
        let first = MediaItem(id: "file-a", title: "Episode", kind: .episode, sourceAccountID: "server")
        let alternate = MediaItem(id: "file-b", title: "Episode", kind: .episode, sourceAccountID: "server")
        let batch = PlozziOSSeasonDownloadPrompt.Batch(season: season, episodes: [first, alternate])
        let episode = PlozziOSSeasonDownloadPrompt(scope: .episode("Episode"), batches: [batch])
        XCTAssertFalse(episode.isBulk)
        XCTAssertEqual(episode.preparingEpisodeIDs, Set([first.stablePresentationID, alternate.stablePresentationID]))
        var otherAccount = first
        otherAccount.sourceAccountID = "other"
        XCTAssertFalse(episode.preparingEpisodeIDs.contains(otherAccount.stablePresentationID))
        let scopes: [PlozziOSSeasonDownloadPrompt.Scope] = [.season(.content("Season 1")), .show("Show")]
        for scope in scopes {
            let bulk = PlozziOSSeasonDownloadPrompt(scope: scope, batches: [batch])
            XCTAssertTrue(bulk.isBulk)
            XCTAssertTrue(bulk.preparingEpisodeIDs.isEmpty)
        }
    }

    func testDownloadVersionSourcesUseThePhysicalOwnerAndRelativeShareFolder() {
        var item = MediaItem(
            id: "f:torrents/episode/episode.mkv", title: "Episode", kind: .episode,
            sourceAccountID: "share"
        )
        item.sources = [
            .init(accountID: "other", itemID: item.id, kind: .episode, providerKind: .plex, serverName: "Wrong Server"),
            .init(accountID: "share", itemID: item.id, kind: .episode, providerKind: .mediaShare, serverName: "My Share")
        ]
        let torrent = PlozziOSDownloadSourceDetails(item: item, accounts: [])
        XCTAssertEqual(torrent.name, "My Share")
        XCTAssertEqual(torrent.folder, "torrents/episode")
        item.id = "f:links/episode.mkv"
        item.sources[1].itemID = item.id
        XCTAssertEqual(PlozziOSDownloadSourceDetails(item: item, accounts: []).folder, "links")
        item.sources[1].providerKind = .jellyfin
        XCTAssertNil(PlozziOSDownloadSourceDetails(item: item, accounts: []).folder)
        item.sources[1].providerKind = .mediaShare
        item.id = "f:https://example.invalid/file?token=secret"
        item.sources[1].itemID = item.id
        XCTAssertNil(PlozziOSDownloadSourceDetails(item: item, accounts: []).folder)
        item.sourceAccountID = "unknown"
        XCTAssertNil(PlozziOSDownloadSourceDetails(item: item, accounts: []).name)
    }

    func testExplicitEpisodeChoicesDoNotShareCachedDownloadControls() async throws {
        let items = ["first", "second"].map { id -> MediaItem in
            var item = MediaItem(
                id: id, title: "Episode", kind: .episode,
                seasonNumber: 1, episodeNumber: 1, seriesID: "show",
                providerIDs: ["tvdb": "12345"], sourceAccountID: "fixture"
            )
            item.selectedVersionID = "1"
            item.explicitSourceSelection = true
            return item
        }
        let records = try items.map { item in
            DownloadedMediaRecord(
                identity: try XCTUnwrap(DownloadMediaIdentity.requestIdentity(for: item, existingRecords: [])),
                versionID: item.selectedVersionID, sourceKind: .managedHTTP,
                status: .completed, localFileName: "media.mkv", snapshot: PinnedMediaSnapshot(item: item)
            )
        }
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: Dictionary(uniqueKeysWithValues: records.map { ($0.identityKey, $0) })
        )))
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(), probe: ArtworkProbe(data: imageData()),
            startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 2 }
        for (item, record) in zip(items, records) {
            XCTAssertEqual(model.cachedRecord(forSelectedVersionOf: item)?.identityKey, record.identityKey)
            XCTAssertNotNil(model.cachedRecord(for: item.selectingVersion(nil)))
        }
        var foreign = items[0]
        foreign.sourceAccountID = "other"
        XCTAssertNil(model.cachedRecord(forSelectedVersionOf: foreign))
    }

    func testSingleItemMenusUseSelectionFlowWithoutBypassingConfirmation() async {
        let suite = "EpisodeMenuSelection.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = PlozziOSAppModel(
            appAdmissionStore: AppAdmissionStore(defaults: defaults),
            profileStore: ProfileStore(defaults: defaults)
        )
        defer { app.downloads.beginProfileTransition() }
        XCTAssertTrue(app.recordSuccessfulIPTVSetup())
        let profile = app.profiles.add(name: "Downloads", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        XCTAssertTrue(app.isActiveProfileAuthorized)
        let episode = MediaItem(
            id: "episode-choice", title: "Episode Choice", kind: .episode,
            seasonNumber: 1, episodeNumber: 1, seriesID: "show",
            sourceAccountID: "fixture"
        )
        let previousCount = app.downloads.records.count
        await app.performDownloadMenuAction(.startDownload, on: episode)
        XCTAssertEqual(app.pendingDownloadSelection?.id, episode.id)
        XCTAssertEqual(app.pendingDownloadSelection?.sourceAccountID, "fixture")
        XCTAssertEqual(app.downloads.records.count, previousCount)
        let movie = MediaItem(id: "movie-choice", title: "Movie Choice", kind: .movie, sourceAccountID: "fixture")
        await app.performDownloadMenuAction(.startDownload, on: movie)
        XCTAssertEqual(app.pendingDownloadSelection?.id, episode.id, "Do not replace an in-flight selection.")
        app.pendingDownloadSelection = nil
        await app.performDownloadMenuAction(.startDownload, on: movie)
        XCTAssertEqual(app.pendingDownloadSelection?.id, movie.id)
        XCTAssertEqual(app.downloads.records.count, previousCount)
        app.pendingDownloadSelection = nil
    }

    func testProfileTransitionClearsPendingEpisodeSelection() {
        let suite = "EpisodeSelectionTransition.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = PlozziOSAppModel(profileStore: ProfileStore(defaults: defaults))
        defer { app.downloads.beginProfileTransition() }
        app.pendingDownloadSelection = MediaItem(id: "old-profile", title: "Episode", kind: .episode)
        let profile = app.profiles.add(name: "Download Choice", isAwaitingSetup: false)
        app.selectProfile(profile.id)
        XCTAssertNil(app.pendingDownloadSelection)
    }

    func testAskBeforeDownloadingPersistsBothValuesWithinItsProfile() throws {
        let model = makeModel(
            registry: DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore()),
            storage: try temporaryStorage(), probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        let key = "downloads.preferences.\(try XCTUnwrap(model.profileID))"
        defer {
            model.beginProfileTransition()
            UserDefaults.standard.removeObject(forKey: key)
        }
        XCTAssertTrue(model.asksBeforeDownloading)
        model.asksBeforeDownloading = false
        XCTAssertFalse(PlozziOSDownloadPreferences.load(key: key).asksBeforeDownloading)
        XCTAssertTrue(PlozziOSDownloadPreferences.load(key: "\(key)-other-profile").asksBeforeDownloading)
        let profileID = try XCTUnwrap(model.profileID)
        XCTAssertEqual(PlozziOSDownloadPreferences.insights(profileID: profileID).compactMap(\.name),
                       ["downloads-quality=original", "downloads-confirm"])
        model.asksBeforeDownloading = true
        XCTAssertTrue(PlozziOSDownloadPreferences.load(key: key).asksBeforeDownloading)
    }

    func testDetailHeroResolvesActionsOnceForAllLayoutCandidates() throws {
        let model = makeModel(
            registry: DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore()),
            storage: try temporaryStorage(),
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        let handler = DetailActionLookupProbe(model: model)
        let app = PlozziOSAppModel()
        let item = MediaItem(
            id: "share-movie", title: "A Movie", kind: .movie,
            providerIDs: ["Tmdb": "42", "SharePath": "Movies/A Movie.mkv"],
            sourceAccountID: "share"
        )
        let presentation = HeroPresentation(item: item, artworkStyle: .compactPortrait, surface: .detail)
        let renderer = ImageRenderer(content:
            PlozziOSDetailHeroForeground(
                item: item, rootItem: item, playableItem: item,
                sources: [], selectedSourceAccountID: nil,
                versions: [], selectedVersionID: nil,
                onSelectSource: { _ in }, onSelectVersion: { _ in },
                presentation: presentation, fallbackPresentation: presentation,
                style: .compactPortrait, actionHandler: handler, onPlay: { _, _ in },
                trailerItem: item, onPlayTrailer: { _ in }
            )
            .environment(app)
            .frame(width: 350)
        )
        let start = CFAbsoluteTimeGetCurrent()
        XCTAssertNotNil(renderer.uiImage)
        print("Detail hero action lookups: \(handler.calls); render: \(CFAbsoluteTimeGetCurrent() - start)s")
        XCTAssertGreaterThan(handler.calls, 0)
        XCTAssertLessThanOrEqual(handler.calls, 6, "Layout alternatives must reuse one action set per body evaluation.")
    }

    func testNativeDownloadTabProgressNeverChangesTheWatchlistSymbol() async throws {
        var download = record()
        download.status = .downloading
        download.bytesDownloaded = 20
        download.totalBytes = 100
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: [download.identityKey: download]
        )))
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(),
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 1 }
        let state = DownloadTabFixtureState()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView:
            DownloadTabFixture(model: model, state: state)
                .environment(\.locale, Locale(identifier: "en"))
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await Task.sleep(for: .milliseconds(400))
        @MainActor func findTabs(_ controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            return controller.children.lazy.compactMap(findTabs).first
        }
        let tabs = try XCTUnwrap(window.rootViewController.flatMap(findTabs))
        func image(_ name: String) throws -> Data {
            let item = try XCTUnwrap(tabs.tabBar.items?.first { $0.title == name })
            return try XCTUnwrap(item.image?.pngData())
        }
        func capture(_ name: String) {
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let bookmark = try image("Watchlist")
        let selectedBookmark = tabs.tabBar.items?.first { $0.title == "Watchlist" }?.selectedImage?.pngData()
        var priorDownload = try image("Downloads")
        XCTAssertNotEqual(bookmark, priorDownload)
        capture("download-tabs-active")
        for bytes in [40, 70] {
            try await registry.updateProgress(
                identityKey: download.identityKey, bytesDownloaded: Int64(bytes), totalBytes: 100
            )
            try await waitUntil { model.records.first?.bytesDownloaded == Int64(bytes) }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(try image("Watchlist"), bookmark)
            XCTAssertEqual(
                tabs.tabBar.items?.first { $0.title == "Watchlist" }?.selectedImage?.pngData(),
                selectedBookmark
            )
            let updated = try image("Downloads")
            XCTAssertNotEqual(updated, priorDownload, "The native Downloads item must receive live ring changes.")
            priorDownload = updated
        }
        state.order.reverse()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try image("Watchlist"), bookmark)
        XCTAssertEqual(try image("Downloads"), priorDownload)
        capture("download-tabs-reordered")
        state.order = ["watchlist"]
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try image("Watchlist"), bookmark)
        state.order = ["watchlist", "downloads"]
        try await registry.markCompleted(identityKey: download.identityKey, totalBytes: 100)
        try await waitUntil { model.records.first?.status == .completed }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try image("Watchlist"), bookmark)
        XCTAssertNotEqual(try image("Downloads"), priorDownload)
        XCTAssertNotEqual(try image("Downloads"), bookmark)
        capture("download-tabs-completed")
    }

    func testCompactDownloadRowsRemainDenseAndReadableAcrossStates() throws {
        XCTAssertEqual(MediaDownloadBadge.completedSystemImage, "arrow.down.circle.fill")
        for status in [DownloadStatus.downloading, .queued, .paused, .completed, .failed] {
            var record = record()
            record.status = status
            record.bytesDownloaded = status == .completed ? 100 : 38
            record.totalBytes = 100
            record.snapshot.title = "E1 · One Year Later"
            if status == .failed { record.failureReason = "Reconnect to the server and try again." }
            for width in [350.0, 728.0] {
                let content = DownloadCompactCard(menu: {
                    Button("Remove", systemImage: "trash", role: .destructive) {}
                }, accessibilityTitle: record.snapshot.title) {
                    DownloadRowContent(
                        title: record.snapshot.title, subtitle: DownloadFormatting.status(for: record),
                        status: record.status,
                        fraction: DownloadFormatting.activeFraction(for: record),
                        failure: DownloadFormatting.failure(for: record), artworkURL: nil, kind: .episode
                    )
                }
                .frame(width: width)
                .environment(\.plozzMetrics, .touch(density: .standard))
                .environment(\.plozzCardStyle, .framed)
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en"))
                .environment(\.colorScheme, .dark)
                .padding(8)
                .background(Color.black)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(image.width, Int(width + 16) * 2)
                XCTAssertLessThanOrEqual(image.height, 280, "A compact row, including padding, must stay within 140 points.")
                let text = try recognizedText(image).map(\.text).joined(separator: " ")
                XCTAssertTrue(text.contains("One Year Later"), text)
                if status == .downloading { XCTAssertTrue(text.contains("38%"), text) }
                if status == .failed { XCTAssertTrue(text.contains("try again"), text) }
                if status == .completed {
                    XCTAssertFalse(text.contains("Available offline"), text)
                    XCTAssertTrue(text.contains("100"), text)
                }
                let attachment = XCTAttachment(image: UIImage(cgImage: image))
                attachment.name = "compact-download-row-\(status)-\(width)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testCompactDownloadsExpandForAccessibleTextAndRTLWithoutLosingContent() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let content = VStack(spacing: 16) {
                DownloadSeasonHeader(
                    seasonNumber: 2,
                    summary: DownloadFormatting.showSubtitle(episodeCount: 12, seasonCount: 1, bytes: 8_000_000_000),
                    isRunning: true, canResume: false, toggle: {}, remove: {}
                )
                DownloadCompactCard(menu: { Button("Remove") {} }, accessibilityTitle: "episode") {
                    DownloadRowContent(
                        title: "It's Always Sunny in Philadelphia",
                        subtitle: Text("Queued"), status: .queued, fraction: 0,
                        failure: "Reconnect to the server and try again.", artworkURL: nil, kind: .episode
                    )
                }
            }
            .frame(width: 320)
            .environment(\.plozzMetrics, .touch(density: .standard, dynamicTypeSize: .accessibility3))
            .environment(\.plozzCardStyle, .framed)
            .environment(\.themePalette, .dark)
            .environment(\.dynamicTypeSize, .accessibility3)
            .environment(\.layoutDirection, direction)
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.colorScheme, .dark)
            .padding(12)
            .background(Color.black)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 688)
            let text = try recognizedText(image).map(\.text).joined(separator: " ")
            for fragment in ["Season 2", "12", "Philadelphia", "Queued", "try again"] {
                XCTAssertTrue(text.contains(fragment), text)
            }
            let attachment = XCTAttachment(image: UIImage(cgImage: image))
            attachment.name = "accessible-compact-downloads-\(direction)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testDownloadedLibraryAndShowUseCompactRowsInHostedNavigation() async throws {
        let downloads = (1...10).map { index in
            var value = record(id: "episode-\(index)")
            value.snapshot.title = "Episode \(index)"
            value.snapshot.episodeNumber = index
            value.snapshot.seriesID = index < 5 ? "andor" : "show-\(index)"
            value.snapshot.seriesTitle = index < 5 ? "Andor" : "Downloaded Show \(index)"
            value.snapshot.seasonNumber = index == 4 ? 2 : 1
            value.status = index == 1 ? .downloading : .completed
            value.bytesDownloaded = index == 1 ? 38 : 100
            return value
        }
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: Dictionary(uniqueKeysWithValues: downloads.map { ($0.identityKey, $0) })
        )))
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(),
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == downloads.count }
        let storedCount = await registry.all().count
        XCTAssertEqual(
            model.records.count, downloads.count,
            "Published \(model.records.count), grouped \(model.library.shows.count), stored \(storedCount)."
        )
        await model.refreshArtwork()
        let app = PlozziOSAppModel()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for showPage in [false, true] {
            let show = try XCTUnwrap(model.library.shows.first { $0.title == "Andor" })
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                if showPage {
                    PlozziOSDownloadedShowView(showID: show.id, model: model, appModel: app)
                } else {
                    PlozziOSDownloadsView(model: model, appModel: app, onShowSettings: {})
                }
            }
            .environment(app)
            .environment(\.themePalette, .dark)
            .environment(\.plozzMetrics, .touch(density: .standard))
            .environment(\.plozzCardStyle, .framed)
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.colorScheme, .dark))
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(600))
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let text = try recognizedText(XCTUnwrap(image.cgImage)).map(\.text).joined(separator: " ")
            if showPage {
                for fragment in ["Andor", "Season 1", "Episode 1", "Episode 2", "Episode 3", "Season 2"] {
                    XCTAssertTrue(text.contains(fragment), text)
                }
            } else {
                XCTAssertTrue(text.contains("Downloads"), text)
                XCTAssertGreaterThanOrEqual(text.components(separatedBy: "Downloaded Show").count - 1, 4, text)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = showPage ? "downloaded-show-compact-page" : "downloads-compact-library"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testShowDownloadActionUsesSharedLayoutWithoutInventingEpisodeTotals() throws {
        for (seasonCount, completedCount) in [(3, 8), (0, 0)] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let renderer = ImageRenderer(content:
                    PlozziOSShowDownloadActionLabel(
                        title: Text(verbatim: "Avatar: The Last Airbender"),
                        seasonCount: seasonCount, completedCount: completedCount
                    ) {
                        SeasonDownloadRowArtwork(showsMediaEdge: false) { Color.red }
                    } accessory: {
                        PlozziOSBulkDownloadActionControl(action: .download, state: nil)
                    }
                    .frame(width: 320)
                    .padding(16)
                    .background(.black)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en"))
                    .environment(\.dynamicTypeSize, size)
                )
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(image.width, 1056)
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US"]
                request.customWords = ["Download All"]
                try VNImageRequestHandler(cgImage: image).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: " ")
                XCTAssertTrue(text.contains("Airbender"), text)
                XCTAssertTrue(text.contains("Download"), text)
                XCTAssertEqual(text.contains("Seasons:"), seasonCount > 0, text)
                XCTAssertEqual(text.contains("Downloaded:"), completedCount > 0, text)
                if completedCount > 0 {
                    XCTAssertTrue(text.contains("8"), text)
                    XCTAssertTrue(text.contains("3"), text)
                }
                XCTAssertFalse(text.contains("Episodes:"), "Unknown episode totals must not appear as zero.")
                XCTAssertFalse(text.contains("iPhone"), text)
                XCTAssertFalse(text.contains("offline"), text)
                let attachment = XCTAttachment(image: UIImage(cgImage: image))
                attachment.name = "show-download-summary-\(seasonCount)-\(completedCount)-\(size)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testSeasonDownloadActionDisplaysArtworkWithoutDecorativeDownloadIcon() throws {
        for size in [DynamicTypeSize.large, .accessibility3] {
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                let content = PlozziOSSeasonDownloadActionLabel(
                    title: Text(verbatim: "The Final Season: The Battle for the Future of the Four Nations"),
                    episodeCount: 20
                ) {
                    SeasonDownloadRowArtwork(showsMediaEdge: false) { Color.red }
                } accessory: {
                    PlozziOSBulkDownloadActionControl(action: .download, state: nil)
                }
                .frame(width: 320)
                .padding(16)
                .background(.black)
                .tint(.blue)
                .environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en"))
                .environment(\.dynamicTypeSize, size)
                .environment(\.layoutDirection, direction)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(image.width, 704)
                var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
                try pixels.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(
                        data: buffer.baseAddress, width: image.width, height: image.height,
                        bitsPerComponent: 8, bytesPerRow: image.width * 4,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ))
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
                var redMinX = image.width
                var redMaxX = -1
                var bluePixels = 0
                for offset in stride(from: 0, to: pixels.count, by: 4) {
                    if pixels[offset] > 200, pixels[offset + 1] < 80, pixels[offset + 2] < 80 {
                        let x = (offset / 4) % image.width
                        redMinX = min(redMinX, x)
                        redMaxX = max(redMaxX, x)
                    }
                    if pixels[offset] < 80, pixels[offset + 1] < 180, pixels[offset + 2] > 220 {
                        bluePixels += 1
                    }
                }
                XCTAssertEqual(redMaxX - redMinX + 1, 92, "Season artwork stays 46 points wide.")
                XCTAssertEqual(bluePixels, 0, "Only the trailing control should show a download glyph.")
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US"]
                request.customWords = ["Download All"]
                try VNImageRequestHandler(cgImage: image).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: " ")
                XCTAssertTrue(text.contains("The Final"), text)
                XCTAssertTrue(text.contains("Nations"), text)
                XCTAssertTrue(text.contains("20"), text)
                XCTAssertTrue(text.contains("Download"), text)
                XCTAssertTrue(
                    (request.results ?? []).contains {
                        $0.topCandidates(1).first?.string.contains("Download ") == true
                    },
                    "The action should fit on one rendered line before the title uses its space: \(text)"
                )
                if let action = request.results?.first(where: {
                    $0.topCandidates(1).first?.string.contains("Download ") == true
                }), let count = request.results?.first(where: {
                    $0.topCandidates(1).first?.string.contains("20") == true
                }) {
                    XCTAssertLessThan(action.boundingBox.maxY, count.boundingBox.minY)
                }
                XCTAssertFalse(text.contains("iPhone"), text)
                XCTAssertFalse(text.contains("offline"), text)
                let attachment = XCTAttachment(image: UIImage(cgImage: image))
                attachment.name = "season-download-artwork-\(size)-\(direction)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testProgressBurstsHaveBoundedPresentationUpdatesAndImmediateCompletion() async throws {
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        var download = record()
        download.status = .downloading
        download.totalBytes = 1_000_000
        _ = try await registry.beginDownload(download)
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(),
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 1 }
        let observer = DownloadObservationProbe { _ = model.records }
        defer { observer.stop() }
        let clock = ContinuousClock()
        let start = clock.now
        for bytes in 1...100 {
            try await registry.updateProgress(
                identityKey: download.identityKey, bytesDownloaded: Int64(bytes * 1_000),
                totalBytes: 1_000_000
            )
            try await Task.sleep(for: .milliseconds(5))
        }
        try await waitUntil { model.records.first?.bytesDownloaded == 100_000 }
        let duration = start.duration(to: clock.now).components
        let elapsed = Double(duration.attoseconds) / 1e18 + Double(duration.seconds)
        let budget = Int(ceil(elapsed / 0.25)) + 1
        print("DOWNLOAD_PRESENTATION updates=\(observer.changes) elapsed=\(elapsed) budget=\(budget)")
        XCTAssertLessThanOrEqual(observer.changes, budget)

        try await registry.updateProgress(
            identityKey: download.identityKey, bytesDownloaded: 101_000, totalBytes: 1_000_000
        )
        let completed = expectation(description: "Completion bypasses the progress cadence")
        withObservationTracking {
            _ = model.records
        } onChange: {
            completed.fulfill()
        }
        try await registry.markCompleted(identityKey: download.identityKey, totalBytes: 1_000_000)
        await fulfillment(of: [completed], timeout: 0.2)
        XCTAssertEqual(model.records.first?.status, .completed)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.records.first?.status, .completed, "A queued progress update must not replace completion.")
    }

    func testDownloadSettingsDoNotRebuildPickerContentForLiveProgress() async throws {
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        var download = record()
        download.status = .downloading
        download.totalBytes = 1_000_000
        _ = try await registry.beginDownload(download)
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(),
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 1 }
        let settings = PlozziOSDownloadSettingsView(model: model, appModel: PlozziOSAppModel())
        let observer = DownloadObservationProbe { _ = settings.body }
        defer { observer.stop() }

        for bytes in [100_000, 200_000, 300_000] {
            try await registry.updateProgress(
                identityKey: download.identityKey, bytesDownloaded: Int64(bytes),
                totalBytes: 1_000_000
            )
            try await waitUntil { model.records.first?.bytesDownloaded == Int64(bytes) }
        }
        XCTAssertEqual(observer.changes, 0, "Live storage/progress changes must not rebuild native picker menus.")
        model.maximumDownloadMegabitsPerSecond = 25
        try await waitUntil { observer.changes > 0 }
    }

    func testNewDownloadsIgnoreRetiredGlobalTrackSwitchesWithoutChangingQuality() async throws {
        for kind: ProviderKind in [.plex, .jellyfin, .emby] {
            let profileID = "automatic-download-tracks-\(UUID())"
            let key = "downloads.policy.\(profileID)"
            var oldPolicy = try XCTUnwrap(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(
                    DownloadNetworkPolicy(quality: .hd720)
                )) as? [String: Any]
            )
            oldPolicy["includesAllAudioTracks"] = true
            oldPolicy["includesTextSubtitleTracks"] = false
            UserDefaults.standard.set(try JSONSerialization.data(withJSONObject: oldPolicy), forKey: key)
            addTeardownBlock {
                for prefix in ["downloads.policy.", "downloads.preferences.", "downloads.rendition-capabilities.",
                               "downloads.uncapped-background-policy."] {
                    UserDefaults.standard.removeObject(forKey: prefix + profileID)
                }
            }
            let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
            let model = makeModel(
                registry: registry, storage: try temporaryStorage(), probe: ArtworkProbe(data: imageData()),
                observer: StaticDownloadNetworkObserver(.unsatisfied), profileID: profileID,
                providerKind: kind, preferredAudioLanguages: ["fr"]
            )
            defer { model.beginProfileTransition() }
            XCTAssertEqual(model.downloadQuality, .hd720)
            if kind == .emby { model.maximumDownloadMegabitsPerSecond = 25 }
            for quality: DownloadQuality in [.original, .hd720] {
                let item = MediaItem(
                    id: quality == .original ? "original" : "reduced", title: "Movie", kind: .movie,
                    sourceAccountID: "account"
                )
                let record = try await model.enqueue(
                    item: item, provider: DownloadTrackProvider(kind: kind), quality: quality
                )
                let source = try XCTUnwrap(record.managedHTTPSource)
                XCTAssertEqual(record.quality, quality)
                XCTAssertEqual(source.quality, quality)
                XCTAssertEqual(source.provider, kind)
                XCTAssertEqual(source.preferredAudioLanguages, ["fr"])
                XCTAssertEqual(source.includesAllAudioTracks, (kind == .plex || kind == .emby) && quality != .original)
                XCTAssertTrue(source.includesTextSubtitleTracks)
                if kind == .plex || kind == .emby, quality != .original {
                    XCTAssertEqual((record.localFileName as NSString).pathExtension, "mp4")
                    XCTAssertFalse(source.requiresUncappedRenditionTransfer)
                }
            }
        }
    }

    func testSilentEmbyVideoKeepsItsExistingDownloadTransport() async throws {
        let model = makeModel(
            registry: DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore()),
            storage: try temporaryStorage(), probe: ArtworkProbe(data: imageData()),
            observer: StaticDownloadNetworkObserver(.unsatisfied), providerKind: .emby
        )
        defer { model.beginProfileTransition() }
        let record = try await model.enqueue(
            item: MediaItem(id: "silent", title: "Silent", kind: .movie, sourceAccountID: "account"),
            provider: DownloadTrackProvider(kind: .emby, audioTracks: []), quality: .hd720)
        let source = try XCTUnwrap(record.managedHTTPSource)
        XCTAssertFalse(source.includesAllAudioTracks)
        XCTAssertTrue(source.requiresUncappedRenditionTransfer)
        XCTAssertEqual((record.localFileName as NSString).pathExtension, "movpkg")
    }

    func testActiveDownloadSummaryMatchesDownloadSettingsCardSurface() throws {
        for palette in [ThemePalette.dark, .light, .pureBlack] {
            for gradient in [false, true] {
                func sample(_ card: some View) throws -> Data {
                    let renderer = ImageRenderer(content: card
                        .frame(width: 350)
                        .background(Color(white: 0.18))
                        .environment(\.themePalette, palette)
                        .environment(\.gradientBackgroundsEnabled, gradient))
                    renderer.scale = 1
                    let patch = try XCTUnwrap(renderer.cgImage?.cropping(to: CGRect(x: 160, y: 4, width: 30, height: 4)))
                    return try XCTUnwrap(UIImage(cgImage: patch).pngData())
                }
                let expected = try sample(SettingsSectionGroup { Text(verbatim: "Reference") })
                let actual = try sample(PlozziOSActiveDownloadsSummary(
                    count: 1, isRunning: false, bytesPerSecond: 0,
                    remaining: nil, limitDescription: "No speed limit", onToggle: {}
                ))
                XCTAssertEqual(actual, expected, "\(palette), gradient: \(gradient)")
            }
        }
    }

    func testActiveDownloadSummaryKeepsMetricsAndActionStableAsValuesChange() throws {
        for width in [280.0, 350.0, 728.0] {
            var heights: [Int] = []
            for (speed, seconds) in [(999, 240.0), (9_900_000, 3_540.0), (83_200_000, 3_660.0), (100_000_000, 7_140.0)] {
                let image = try summaryImage(width: width, speed: Int64(speed), seconds: seconds)
                heights.append(image.height)
                let lines = try recognizedText(image)
                let text = lines.map(\.text).joined(separator: " ")
                XCTAssertTrue(text.contains("Active downloads: 1"), text)
                XCTAssertTrue(text.contains("Pause All"), text)
                XCTAssertTrue(text.contains("No speed limit"), text)
                let eta = try XCTUnwrap(lines.first { $0.text.contains("remaining") }, text)
                XCTAssertFalse(eta.text.contains("limit"), "ETA must have its own full-width line.")
                XCTAssertFalse(eta.text.contains("MB/s"), "Rate must not share the ETA's wrapping line.")
                let action = try XCTUnwrap(lines.first { $0.text.contains("Pause All") }, text)
                XCTAssertGreaterThan(action.bounds.minY, eta.bounds.maxY)
                if speed == 83_200_000 {
                    let attachment = XCTAttachment(image: UIImage(cgImage: image))
                    attachment.name = "download-summary-\(Int(width))"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
            XCTAssertEqual(Set(heights).count, 1, "Live values must not change the card height at width \(width): \(heights)")
        }
    }

    func testActiveDownloadSummarySupportsAccessibilityAndPausedState() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for running in [true, false] {
                let image = try summaryImage(
                    width: 280, speed: 83_200_000, seconds: 3_660,
                    running: running, size: .accessibility3, direction: direction
                )
                let text = try recognizedText(image).map(\.text).joined(separator: " ")
                XCTAssertTrue(text.contains("Active downloads:"), text)
                XCTAssertTrue(text.contains(running ? "Pause All" : "Resume All"), text)
                XCTAssertTrue(text.contains("No speed limit"), text)
                XCTAssertEqual(text.contains("remaining"), running, text)
                XCTAssertEqual(text.contains("Paused"), !running, text)
                let attachment = XCTAttachment(image: UIImage(cgImage: image))
                attachment.name = "download-summary-accessibility-\(direction)-\(running)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    private func summaryImage(
        width: CGFloat, speed: Int64, seconds: TimeInterval,
        running: Bool = true, size: DynamicTypeSize = .large,
        direction: LayoutDirection = .leftToRight
    ) throws -> CGImage {
        let renderer = ImageRenderer(content: PlozziOSActiveDownloadsSummary(
            count: 1, isRunning: running, bytesPerSecond: speed,
            remaining: seconds, limitDescription: "No speed limit", onToggle: {}
        )
        .frame(width: width)
        .padding(20)
        .background(.black)
        .tint(.blue)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en"))
        .environment(\.dynamicTypeSize, size)
        .environment(\.layoutDirection, direction))
        renderer.scale = 2
        return try XCTUnwrap(renderer.cgImage)
    }

    private func recognizedText(_ image: CGImage) throws -> [(text: String, bounds: CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.customWords = ["Pause All", "Resume All", "MB/s"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap {
            guard let text = $0.topCandidates(1).first?.string else { return nil }
            return (text, $0.boundingBox)
        }
    }

    func testSeasonDownloadActionLabelsClarifyBulkScope() throws {
        let cases: [(SeriesDownloadAction, MediaDownloadBadgeState?, String)] = [
            (.download, nil, "Download All"),
            (.preparing, nil, "Preparing Download"),
            (.pause, .inProgress(fraction: 0.6), "Pause All"),
            (.resume, .paused(fraction: 0.6), "Resume All"),
            (.download, .completed, "Downloaded")
        ]
        for (action, state, expected) in cases {
            let renderer = ImageRenderer(content:
                PlozziOSBulkDownloadActionControl(action: action, state: state)
                    .padding(16)
                    .background(.black)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en"))
            )
            renderer.scale = 3
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(renderer.cgImage)).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ")
            XCTAssertTrue(text.contains(expected), "\(action): \(text)")
        }
    }

    func testShortSeasonTitleKeepsActionBesideDetails() throws {
        let renderer = ImageRenderer(content:
            PlozziOSSeasonDownloadActionLabel(
                title: Text(verbatim: "Book 1: Water"), episodeCount: 20
            ) {
                SeasonDownloadRowArtwork(showsMediaEdge: false) { Color.red }
            } accessory: {
                PlozziOSBulkDownloadActionControl(action: .download, state: nil)
            }
            .frame(width: 320)
            .padding(16)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.dynamicTypeSize, .large)
        )
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.customWords = ["Download All"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let action = try XCTUnwrap(request.results?.first {
            $0.topCandidates(1).first?.string.contains("Download All") == true
        })
        let title = try XCTUnwrap(request.results?.first {
            $0.topCandidates(1).first?.string.contains("Water") == true
        })
        XCTAssertGreaterThan(action.boundingBox.minX, title.boundingBox.maxX)
        XCTAssertLessThan(
            abs(action.boundingBox.midY - title.boundingBox.midY) * CGFloat(image.height) / 3,
            20
        )
    }

    func testDownloadControlKeepsTheSameSlotAcrossStates() throws {
        let states: [MediaDownloadBadgeState?] = [
            nil, .inProgress(fraction: nil), .inProgress(fraction: 0.6),
            .paused(fraction: 0.6), .failed, .completed
        ]
        for state in states {
            let renderer = ImageRenderer(content: PlozziOSDownloadControl(state: state))
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 132, "Every state uses the same 44-point accessory slot.")
            XCTAssertEqual(image.height, 132)
        }
    }

    func testActionableDownloadProgressAddsPauseInsideTheUnchangedRing() throws {
        let fractions: [Double?] = [nil, 0.6]
        for fraction in fractions {
            var centers: [Data] = []
            for showsPause in [false, true] {
                let renderer = ImageRenderer(content:
                    PlozziOSDownloadControl(state: .inProgress(fraction: fraction), showsPauseIcon: showsPause)
                        .foregroundStyle(.white)
                        .background(.black)
                        .environment(\.colorScheme, .dark)
                )
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(image.width, 132)
                XCTAssertEqual(image.height, 132)
                let center = try XCTUnwrap(image.cropping(to: CGRect(x: 54, y: 54, width: 24, height: 24)))
                centers.append(try XCTUnwrap(UIImage(cgImage: center).pngData()))
                let attachment = XCTAttachment(image: UIImage(cgImage: image))
                attachment.name = "download-pause-\(showsPause)-\(fraction == nil ? "unknown" : "known")"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            XCTAssertNotEqual(centers[0], centers[1], "The pause glyph must be visible inside the ring.")
        }
    }

    func testPausedDownloadAddsResumeInsideTheUnchangedRing() throws {
        let fractions: [Double?] = [nil, 0, 0.6]
        for fraction in fractions {
            var centers: [Data] = []
            var ringTops: [Data] = []
            for showsResume in [false, true] {
                let renderer = ImageRenderer(content:
                    PlozziOSDownloadControl(state: .paused(fraction: fraction), showsResumeIcon: showsResume)
                        .background(.black)
                        .environment(\.colorScheme, .dark)
                )
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(image.width, 132)
                XCTAssertEqual(image.height, 132)
                let center = try XCTUnwrap(image.cropping(to: CGRect(x: 54, y: 54, width: 24, height: 24)))
                centers.append(try XCTUnwrap(UIImage(cgImage: center).pngData()))
                let ringTop = try XCTUnwrap(image.cropping(to: CGRect(x: 20, y: 20, width: 92, height: 28)))
                ringTops.append(try XCTUnwrap(UIImage(cgImage: ringTop).pngData()))
                let attachment = XCTAttachment(image: UIImage(cgImage: image))
                attachment.name = "download-resume-\(showsResume)-\(fraction.map(String.init(describing:)) ?? "unknown")"
                attachment.lifetime = .keepAlways
                add(attachment)
                var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
                try pixels.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(
                        data: buffer.baseAddress, width: image.width, height: image.height,
                        bitsPerComponent: 8, bytesPerRow: image.width * 4,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                            | CGBitmapInfo.byteOrder32Big.rawValue
                    ))
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                }
                let isNeutral = stride(from: 0, to: pixels.count, by: 4).allSatisfy { index in
                    let red = Int(pixels[index])
                    let green = Int(pixels[index + 1])
                    let blue = Int(pixels[index + 2])
                    return max(red, green, blue) - min(red, green, blue) <= 1
                }
                XCTAssertTrue(isNeutral, "Paused downloads must not use warning colors.")
            }
            XCTAssertNotEqual(centers[0], centers[1], "The resume glyph must be visible inside the paused ring.")
            if fraction != nil {
                XCTAssertEqual(ringTops[0], ringTops[1], "Adding resume must preserve the progress ring.")
            }
        }
    }

    func testProgressDoesNotInvalidateUnrelatedEpisodeLookups() async throws {
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        var active = record(id: "active")
        active.status = .downloading
        active.totalBytes = 1_000_000
        _ = try await registry.beginDownload(active)
        _ = try await registry.beginDownload(record(id: "complete"))
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(),
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 2 }
        let complete = MediaItem(id: "complete", title: "Complete", kind: .episode, sourceAccountID: "emby")
        let absent = MediaItem(id: "absent", title: "Absent", kind: .episode, sourceAccountID: "emby")
        let unrelated = DownloadObservationProbe {
            _ = model.cachedRecord(forSelectedVersionOf: complete)
            _ = model.cachedRecord(forSelectedVersionOf: absent)
        }
        defer { unrelated.stop() }
        try await registry.updateProgress(
            identityKey: active.identityKey, bytesDownloaded: 500_000, totalBytes: 1_000_000
        )
        try await waitUntil { model.records.first { $0.identityKey == active.identityKey }?.bytesDownloaded == 500_000 }
        XCTAssertEqual(unrelated.changes, 0, "One transfer must not redraw completed or undownloaded episode rows.")

        let appeared = expectation(description: "A previously undownloaded episode becomes visible")
        withObservationTracking {
            XCTAssertNil(model.cachedRecord(forSelectedVersionOf: absent))
        } onChange: {
            appeared.fulfill()
        }
        _ = try await registry.beginDownload(record(id: "absent"))
        await fulfillment(of: [appeared], timeout: 1)
        try await waitUntil { model.cachedRecord(forSelectedVersionOf: absent)?.status == .completed }
    }

    func testEmptyDownloadLookupsObserveTheFirstDownload() async throws {
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        let model = makeModel(
            registry: registry, storage: try temporaryStorage(),
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        let item = MediaItem(id: "new", title: "New", kind: .episode, sourceAccountID: "emby")
        let changed = expectation(description: "Both empty lookups observe membership")
        changed.expectedFulfillmentCount = 2
        withObservationTracking {
            XCTAssertNil(model.cachedRecord(for: item))
        } onChange: { changed.fulfill() }
        withObservationTracking {
            XCTAssertNil(model.cachedRecord(forSelectedVersionOf: item))
        } onChange: { changed.fulfill() }
        _ = try await registry.beginDownload(record(id: "new"))
        await fulfillment(of: [changed], timeout: 2)
        try await waitUntil {
            model.cachedRecord(for: item) != nil
                && model.cachedRecord(forSelectedVersionOf: item) != nil
        }
    }

    func testUnavailableBackdropFallsBackToDecodablePoster() async throws {
        let data = imageData()
        let prefix = "https://download-artwork.invalid/\(UUID())"
        let backdrop = try XCTUnwrap(URL(string: "\(prefix)/backdrop"))
        let fallback = try XCTUnwrap(URL(string: "\(prefix)/fallback"))
        let poster = try XCTUnwrap(URL(string: "\(prefix)/poster"))
        try cache(backdrop, status: 404, data: Data("Not found".utf8))
        try cache(fallback, status: 200, data: Data("<html>Not an image</html>".utf8))
        try cache(poster, status: 200, data: data)
        let item = MediaItem(
            id: "movie", title: "Movie", kind: .movie,
            posterURL: poster, backdropURL: backdrop, fallbackArtworkURL: fallback
        )

        let pinned = try await PlozziOSDownloadArtwork.load(for: item)
        XCTAssertNotNil(UIImage(data: pinned))
        XCTAssertEqual(PlozziOSDownloadArtwork.references(for: item), [
            .remote(backdrop), .remote(fallback), .remote(poster)
        ])
    }

    func testPortraitPinningUsesTheSeriesPosterInsteadOfTheEpisodeStill() async throws {
        let storage = try temporaryStorage()
        let folder = try storage.pinnedMediaDirectory()
        let thumbnail = folder.appendingPathComponent("episode.png")
        let poster = folder.appendingPathComponent("series.png")
        try imageData().write(to: thumbnail)
        try posterData().write(to: poster)
        let episode = MediaItem(
            id: "episode", title: "Episode", kind: .episode,
            parentTitle: "Show", seriesID: "show", posterURL: thumbnail, seriesPosterURL: poster,
            allowsTitleBasedMetadataMatching: false
        )
        XCTAssertEqual(PlozziOSDownloadArtwork.references(for: episode, role: .poster), [.remote(poster)])
        let data = try await PlozziOSDownloadArtwork.load(for: episode, role: .poster)
        let image = try XCTUnwrap(UIImage(data: data))
        XCTAssertLessThan(image.size.width, image.size.height)

        var missing = episode
        missing.seriesPosterURL = nil
        XCTAssertTrue(PlozziOSDownloadArtwork.references(for: missing, role: .poster).isEmpty,
                      "An episode still is not a show poster.")
        let movie = MediaItem(
            id: "movie", title: "Movie", kind: .movie, posterURL: poster, backdropURL: thumbnail,
            allowsTitleBasedMetadataMatching: false
        )
        XCTAssertEqual(PlozziOSDownloadArtwork.references(for: movie, role: .poster), [.remote(poster)])
    }

    func testExistingDownloadsBackfillPostersAndReopenOfflineWithoutRefetching() async throws {
        let previous = OfflineMode.shared.isEnabled
        OfflineMode.shared.setEnabled(true)
        defer { OfflineMode.shared.setEnabled(previous) }
        let storage = try temporaryStorage()
        var download = record()
        download.snapshot.artworkFileName = "landscape.png"
        let folder = try storage.pinnedFolderURL(forKey: download.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let landscape = folder.appendingPathComponent("landscape.png")
        try imageData().write(to: landscape)
        let mediaURL = try storage.pinnedFileURL(for: download)
        let media = Data("unchanged media".utf8)
        try media.write(to: mediaURL)
        let store = InMemoryDownloadedMediaStore(.init(records: [download.identityKey: download]))
        let probe = ArtworkProbe(data: imageData())
        let posters = ArtworkProbe(data: posterData())
        let originalLogo = folder.appendingPathComponent("original-logo.png")
        let logoData = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 45)).pngData { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fillEllipse(in: CGRect(x: 2, y: 1, width: 116, height: 43))
        }
        try logoData.write(to: originalLogo)
        let source = MediaItem(id: "episode", title: "Episode", kind: .episode,
                               parentTitle: "Show", seriesID: "show", logoURL: originalLogo,
                               allowsTitleBasedMetadataMatching: false)
        XCTAssertEqual(PlozziOSDownloadArtwork.references(for: source, role: .logo), [.remote(originalLogo)])
        var childWithoutLogo = source
        childWithoutLogo.logoURL = nil
        childWithoutLogo.sourceAccountID = "emby"
        let parent = MediaItem(id: "show", title: "Show", kind: .series, logoURL: originalLogo,
                               allowsTitleBasedMetadataMatching: false, sourceAccountID: "emby")
        let logos = ArtworkProbe(data: try await PlozziOSDownloadArtwork.load(for: childWithoutLogo, role: .logo) { account, id in
            XCTAssertEqual(account, "emby")
            XCTAssertEqual(id, "show")
            return parent
        })
        let model = makeModel(
            registry: DownloadedMediaRegistry(store: store), storage: storage, probe: probe,
            posterProbe: posters, logoProbe: logos
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 1 }
        await model.refreshArtwork()
        let offlineCalls = await posters.calls
        XCTAssertEqual(offlineCalls, 0)
        XCTAssertNil(model.records.first?.snapshot.posterArtworkFileName)
        OfflineMode.shared.setEnabled(false)
        await model.refreshArtwork()
        let repaired = try XCTUnwrap(model.records.first)
        let poster = try XCTUnwrap(model.artworkURL(for: repaired, role: .poster))
        let logo = try XCTUnwrap(model.artworkURL(for: repaired, role: .logo))
        XCTAssertEqual(logo.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: logo).prefix(8), Data([137, 80, 78, 71, 13, 10, 26, 10]))
        XCTAssertEqual(model.artworkURL(for: repaired), landscape)
        XCTAssertNotEqual(poster, landscape)
        XCTAssertEqual(repaired.status, .completed)
        XCTAssertEqual(try Data(contentsOf: mediaURL), media)
        let landscapeCalls = await probe.calls
        let posterCalls = await posters.calls
        XCTAssertEqual(landscapeCalls, 0)
        XCTAssertEqual(posterCalls, 1)
        model.beginProfileTransition()

        OfflineMode.shared.setEnabled(true)
        let reopened = makeModel(
            registry: DownloadedMediaRegistry(store: store), storage: storage, probe: probe,
            posterProbe: posters, logoProbe: logos
        )
        defer { reopened.beginProfileTransition() }
        try await waitUntil { reopened.records.count == 1 }
        await reopened.refreshArtwork()
        let item = try XCTUnwrap(reopened.detailItem(for: repaired))
        XCTAssertEqual(item.posterURL, landscape)
        XCTAssertEqual(item.seriesPosterURL, poster)
        let show = try XCTUnwrap(reopened.offlineWatchlistItem(.init(
            id: "show", title: "Show", kind: .series, sourceAccountID: "emby"
        )))
        XCTAssertEqual(show.posterURL, poster)
        XCTAssertEqual(show.logoURL, logo)
        XCTAssertEqual(item.logoURL, logo)
        let offlineLogo = await HeroUIKitLogoRenderer.render(
            references: [.remote(logo)], asyncFallbackURL: { XCTFail("Pinned logo must resolve locally"); return nil },
            prefersOnlineArtwork: false
        )
        let decodedLogo = try XCTUnwrap(offlineLogo?.image.cgImage)
        XCTAssertTrue([CGImageAlphaInfo.premultipliedFirst, .premultipliedLast, .first, .last].contains(decodedLogo.alphaInfo))
        let logoCalls = await logos.calls
        XCTAssertEqual(logoCalls, 1)
        let painted = await ArtworkImageCache.shared.image(for: poster, variant: .posterCard)
        XCTAssertLessThan(try XCTUnwrap(painted).size.width, try XCTUnwrap(painted).size.height)
        let reopenedCalls = await posters.calls
        XCTAssertEqual(reopenedCalls, posterCalls)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 600)
        window.rootViewController = UIHostingController(rootView:
            VStack(spacing: 24) {
                HStack(spacing: 20) {
                    PosterCardView(item: show, enablesAsyncArtworkFallback: false) {}.frame(width: 160)
                    PosterCardView(item: item, enablesAsyncArtworkFallback: false) {}.frame(width: 160)
                }
                PosterCardView(item: item, style: .landscape, enablesAsyncArtworkFallback: false) {}.frame(width: 240)
            }
            .environment(\.themePalette, .dark)
            .environment(\.plozzMetrics, .touch(density: .standard))
            .environment(\.locale, Locale(identifier: "en"))
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        )
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: rendered)
        attachment.name = "offline-pinned-posters-and-episode-thumbnail"
        attachment.lifetime = .keepAlways
        add(attachment)
        let cgImage = try XCTUnwrap(rendered.cgImage)
        var pixels = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: cgImage.width, height: cgImage.height,
            bitsPerComponent: 8, bytesPerRow: cgImage.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        let green = stride(from: 0, to: pixels.count, by: 4).filter {
            pixels[$0] < 60 && pixels[$0 + 1] > 180 && pixels[$0 + 2] < 60
        }.count
        let magenta = stride(from: 0, to: pixels.count, by: 4).filter {
            pixels[$0] > 180 && pixels[$0 + 1] < 60 && pixels[$0 + 2] > 180
        }.count
        XCTAssertGreaterThan(green, 30_000, "Both real portrait cards must paint their saved show poster.")
        XCTAssertGreaterThan(magenta, 10_000, "The episode card must keep its separate landscape image.")
    }

    func testMissingPosterCanRepairWhenLandscapeIsUnavailableAndHonorsCancellation() async throws {
        let storage = try temporaryStorage()
        let download = record()
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: [download.identityKey: download]
        )))
        let landscape = ArtworkProbe(data: imageData(), failures: .max)
        let posters = ArtworkProbe(data: posterData(), blocked: true)
        let model = makeModel(registry: registry, storage: storage, probe: landscape, posterProbe: posters)
        let refresh = Task { await model.refreshArtwork() }
        try await waitUntil { await posters.calls == 1 }
        model.beginProfileTransition()
        await posters.release()
        await refresh.value
        let cancelled = await registry.record(forKey: download.identityKey)
        XCTAssertNil(cancelled?.snapshot.posterArtworkFileName)

        let reopened = makeModel(registry: registry, storage: storage, probe: landscape, posterProbe: posters)
        defer { reopened.beginProfileTransition() }
        try await waitUntil { reopened.records.count == 1 }
        await reopened.refreshArtwork()
        XCTAssertNotNil(reopened.records.first?.snapshot.posterArtworkFileName)
        XCTAssertNil(reopened.records.first?.snapshot.artworkFileName)
    }

    func testDownloadRowArtworkReadsNeverAccessStorageOnTheMainThread() async throws {
        let backing = try temporaryStorage()
        var download = record()
        download.snapshot.artworkFileName = "artwork.png"
        let folder = try backing.pinnedFolderURL(forKey: download.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let expected = folder.appendingPathComponent("artwork.png", isDirectory: false)
        try imageData().write(to: expected)
        let storage = DownloadStorageThreadProbe(backing: backing)
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: [download.identityKey: download]
        )))
        let model = makeModel(
            registry: registry, storage: storage,
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 1 }
        try await waitUntil { model.artworkURL(for: download) == expected }
        storage.reset()

        for _ in 0..<100 {
            XCTAssertEqual(model.artworkURL(for: download), expected)
        }

        let calls = storage.calls
        print("Download row storage calls: total=\(calls.total) main=\(calls.main)")
        XCTAssertEqual(calls.total, 0, "Rendering cached rows must not resolve or prepare download storage.")
        XCTAssertEqual(calls.main, 0, "Filesystem work must not block SwiftUI's main-thread rendering.")
    }

    func testExistingDownloadsRepairMissingAndCorruptArtworkWithoutChangingMedia() async throws {
        let storage = try temporaryStorage()
        let fixtures = (0..<4).map { record(id: "episode-\($0)") }
        var records = fixtures
        for index in 1..<4 {
            records[index].snapshot.artworkFileName = "artwork.img"
            records[index].snapshot.posterArtworkFileName = "poster.img"
        }
        for index in [2, 3] {
            let folder = try storage.pinnedFolderURL(forKey: records[index].identityKey)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try (index == 2 ? Data("broken image".utf8) : imageData())
                .write(to: folder.appendingPathComponent("artwork.img"))
            try (index == 2 ? Data("broken poster".utf8) : posterData())
                .write(to: folder.appendingPathComponent("poster.img"))
        }
        let store = InMemoryDownloadedMediaStore(.init(records: Dictionary(
            uniqueKeysWithValues: records.map { ($0.identityKey, $0) }
        )))
        let registry = DownloadedMediaRegistry(store: store)
        let probe = ArtworkProbe(data: imageData())
        let posters = ArtworkProbe(data: posterData())
        let model = makeModel(registry: registry, storage: storage, probe: probe, posterProbe: posters)
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 4 }
        await model.refreshArtwork()

        for original in records {
            let current = try XCTUnwrap(model.records.first { $0.identityKey == original.identityKey })
            let localURL = try XCTUnwrap(model.artworkURL(for: current))
            XCTAssertNotNil(UIImage(contentsOfFile: localURL.path))
            let posterURL = try XCTUnwrap(model.artworkURL(for: current, role: .poster))
            XCTAssertNotNil(UIImage(contentsOfFile: posterURL.path))
            XCTAssertEqual(current.status, .completed)
            XCTAssertEqual(current.bytesDownloaded, original.bytesDownloaded)
            XCTAssertEqual(current.localFileName, original.localFileName)
            XCTAssertEqual(current.snapshot.sourceAccountID, original.snapshot.sourceAccountID)
            XCTAssertEqual(current.snapshot.sourceItemID, original.snapshot.sourceItemID)
        }
        let calls = await probe.calls
        XCTAssertEqual(calls, 3, "A valid pinned image must not be fetched again.")
        let posterCalls = await posters.calls
        XCTAssertEqual(posterCalls, 3)
        XCTAssertEqual(model.records.first { $0.identityKey == records[3].identityKey }?.snapshot.artworkFileName, "artwork.img")
        model.beginProfileTransition()

        let reopened = makeModel(
            registry: DownloadedMediaRegistry(store: store), storage: storage, probe: probe, posterProbe: posters
        )
        defer { reopened.beginProfileTransition() }
        try await waitUntil { reopened.records.count == 4 }
        await reopened.refreshArtwork()
        let reopenedCalls = await probe.calls
        XCTAssertEqual(reopenedCalls, calls, "Pinned artwork must survive a fresh registry/model without contacting a server.")
        let reopenedPosterCalls = await posters.calls
        XCTAssertEqual(reopenedPosterCalls, posterCalls)
    }

    func testLegacyDownloadIdentityRepairsOnCellularWithoutDownloadingArtwork() async throws {
        let storage = try temporaryStorage()
        var download = record()
        download.snapshot.artworkFileName = "artwork.png"
        download.snapshot.resumePosition = 37
        let media = try storage.pinnedFileURL(for: download)
        try FileManager.default.createDirectory(at: media.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: media)
        try imageData().write(to: media.deletingLastPathComponent().appendingPathComponent("artwork.png"))
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: [download.identityKey: download]
        )))
        let probe = ArtworkProbe(data: imageData())
        let observer = StaticDownloadNetworkObserver(.init(isSatisfied: true, isExpensive: true, isConstrained: false))
        let model = makeModel(
            registry: registry, storage: storage, probe: probe, observer: observer,
            sourceUserID: { _ in "authenticated-viewer" }
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.first?.snapshot.sourceUserID == "authenticated-viewer" }
        let repaired = try XCTUnwrap(model.records.first)
        XCTAssertFalse(model.allowsCellular)
        XCTAssertEqual(repaired.snapshot.artworkFileName, "artwork.png")
        XCTAssertEqual(repaired.snapshot.resumePosition, 37)
        XCTAssertEqual(repaired.status, .completed)
        XCTAssertEqual(model.playableRecords.map(\.identityKey), [download.identityKey])
        let imageRequests = await probe.calls
        XCTAssertEqual(imageRequests, 0)
    }

    func testArtworkIndexResolvesOffMainAndCachesUntilRefreshOrReplacement() async throws {
        let backing = try temporaryStorage()
        var download = record()
        download.snapshot.artworkFileName = "artwork.png"
        let folder = try backing.pinnedFolderURL(forKey: download.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("artwork.png", isDirectory: false)
        try imageData().write(to: url)
        let storage = DownloadStorageThreadProbe(backing: backing)
        let index = DownloadArtworkIndex()

        let first = try await index.snapshot(records: [download], storage: storage, refreshing: false)
        XCTAssertEqual(first[download.identityKey]?.url, url)
        XCTAssertEqual(storage.calls.total, 1)
        XCTAssertEqual(storage.calls.main, 0)

        storage.reset()
        _ = try await index.snapshot(records: [download], storage: storage, refreshing: false)
        XCTAssertEqual(storage.calls.total, 0, "Progress updates must reuse unchanged artwork metadata.")

        download.createdAt = download.createdAt.addingTimeInterval(1)
        let replacement = try await index.snapshot(records: [download], storage: storage, refreshing: false)
        XCTAssertFalse(try XCTUnwrap(first[download.identityKey]).matches(download))
        XCTAssertTrue(try XCTUnwrap(replacement[download.identityKey]).matches(download))
        XCTAssertEqual(storage.calls.total, 1, "Replacing a download must not reuse its previous generation's lookup.")

        try FileManager.default.removeItem(at: url)
        let refreshed = try await index.snapshot(records: [download], storage: storage, refreshing: true)
        XCTAssertNil(refreshed[download.identityKey]?.url)
        XCTAssertEqual(storage.calls.main, 0)
        let removed = try await index.snapshot(records: [], storage: storage, refreshing: false)
        XCTAssertTrue(removed.isEmpty)

        storage.reset()
        let written = try await index.write(imageData(), for: download, role: .landscape, storage: storage)
        XCTAssertEqual(storage.calls.total, 1)
        XCTAssertEqual(storage.calls.main, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: written.path))
        await index.removeUnattachedFile(at: written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: written.path))
    }

    func testSlowArtworkStorageDoesNotDelayRowsOrPublishAfterProfileTransition() async throws {
        let backing = try temporaryStorage()
        var download = record()
        download.snapshot.artworkFileName = "artwork.png"
        let folder = try backing.pinnedFolderURL(forKey: download.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try imageData().write(to: folder.appendingPathComponent("artwork.png", isDirectory: false))
        let storage = DownloadStorageThreadProbe(backing: backing, blocksFirstLookup: true)
        defer { storage.resume() }
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: [download.identityKey: download]
        )))
        let model = makeModel(
            registry: registry, storage: storage,
            probe: ArtworkProbe(data: imageData()), startsActive: false
        )
        defer { model.beginProfileTransition() }
        try await waitUntil { storage.isWaiting }
        XCTAssertEqual(model.records.count, 1, "Rows must appear without waiting for filesystem metadata.")
        XCTAssertEqual(model.library.shows.count, 1)
        for _ in 0..<100 { XCTAssertNil(model.artworkURL(for: download)) }
        XCTAssertEqual(storage.calls.total, 1)
        XCTAssertEqual(storage.calls.main, 0)

        let refresh = Task { await model.refreshArtwork() }
        model.beginProfileTransition()
        storage.resume()
        await refresh.value
        XCTAssertNil(model.artworkURL(for: download), "A retiring profile must not publish a late lookup.")
    }

    func testReturningToDownloadsRepairsArtworkRemovedAfterItWasCached() async throws {
        let storage = try temporaryStorage()
        var download = record()
        download.snapshot.artworkFileName = "artwork.png"
        let folder = try storage.pinnedFolderURL(forKey: download.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("artwork.png", isDirectory: false)
        try imageData().write(to: original)
        let mediaURL = try storage.pinnedFileURL(for: download)
        let media = Data("downloaded media".utf8)
        try media.write(to: mediaURL)
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore(.init(
            records: [download.identityKey: download]
        )))
        let probe = ArtworkProbe(data: imageData())
        let model = makeModel(registry: registry, storage: storage, probe: probe)
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 1 }
        await model.refreshArtwork()
        XCTAssertEqual(model.artworkURL(for: try XCTUnwrap(model.records.first)), original)
        let initialCalls = await probe.calls
        XCTAssertEqual(initialCalls, 0)

        try FileManager.default.removeItem(at: original)
        await model.refreshArtwork()

        let repaired = try XCTUnwrap(model.records.first)
        let repairedURL = try XCTUnwrap(model.artworkURL(for: repaired))
        XCTAssertNotEqual(repairedURL, original)
        XCTAssertNotNil(UIImage(contentsOfFile: repairedURL.path))
        XCTAssertNil(model.artworkURL(for: download), "Old row snapshots must not resolve replacement artwork.")
        let repairedCalls = await probe.calls
        XCTAssertEqual(repairedCalls, 1)
        XCTAssertEqual(try Data(contentsOf: mediaURL), media)
        XCTAssertEqual(repaired.status, .completed)
    }

    func testFailedArtworkCanRecoverOnTheNextVisit() async throws {
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        let record = record()
        _ = try await registry.beginDownload(record)
        let probe = ArtworkProbe(data: imageData(), failures: .max)
        let model = makeModel(registry: registry, storage: try temporaryStorage(), probe: probe)
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 1 }
        await model.refreshArtwork()
        XCTAssertNil(model.records.first?.snapshot.artworkFileName)
        XCTAssertEqual(model.records.first?.status, .completed)
        let failedCalls = await probe.calls
        XCTAssertGreaterThan(failedCalls, 0)
        try await registry.setRuntime(identityKey: record.identityKey, runtime: 321)
        try await waitUntil { model.records.first?.snapshot.runtime == 321 }
        let callsAfterUpdate = await probe.calls
        XCTAssertEqual(callsAfterUpdate, failedCalls, "Ordinary record updates must respect the repair cooldown.")

        await probe.allowSuccess()
        await model.refreshArtwork()
        XCTAssertNotNil(model.records.first?.snapshot.artworkFileName)
        let calls = await probe.calls
        XCTAssertEqual(calls, failedCalls + 1)
    }

    func testProfileTransitionDiscardsLateArtworkWithoutTouchingTheMediaFile() async throws {
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        let record = record()
        _ = try await registry.beginDownload(record)
        let storage = try temporaryStorage()
        let folder = try storage.pinnedFolderURL(forKey: record.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mediaURL = try storage.pinnedFileURL(for: record)
        let media = Data("downloaded media".utf8)
        try media.write(to: mediaURL)
        let probe = ArtworkProbe(data: imageData(), blocked: true)
        let model = makeModel(registry: registry, storage: storage, probe: probe)
        let refresh = Task { await model.refreshArtwork() }
        try await waitUntil { await probe.calls == 1 }
        model.beginProfileTransition()
        await probe.release()
        await refresh.value

        let current = await registry.record(forKey: record.identityKey)
        XCTAssertNil(current?.snapshot.artworkFileName)
        XCTAssertEqual(try Data(contentsOf: mediaURL), media)
        XCTAssertEqual(current?.status, .completed)
    }

    func testRecoveryDoesNotUseAnExpensiveNetworkWithoutPermission() async throws {
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        _ = try await registry.beginDownload(record())
        let probe = ArtworkProbe(data: imageData(), blocked: true)
        let observer = StaticDownloadNetworkObserver(.init(isSatisfied: true, isExpensive: true, isConstrained: false))
        let model = makeModel(registry: registry, storage: try temporaryStorage(), probe: probe, observer: observer)
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 1 }
        await model.refreshArtwork()
        let calls = await probe.calls
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(model.records.first?.status, .completed)

        model.allowsCellular = true
        let refresh = Task { await model.refreshArtwork() }
        try await waitUntil { await probe.calls == 1 }
        model.allowsCellular = false
        await probe.release()
        await refresh.value
        XCTAssertNil(model.records.first?.snapshot.artworkFileName)
        XCTAssertEqual(model.records.first?.status, .completed)

        model.allowsCellular = true
        await model.refreshArtwork()
        XCTAssertNotNil(model.records.first?.snapshot.artworkFileName)
    }

    func testHomeBadgeMatchesRegistryWhenAnAlternateIdentityHasAnExactCopy() async throws {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie,
                             providerIDs: ["tmdb": "123", "imdb": "tt123"], sourceAccountID: "emby")
        let aliases = MediaItemIdentity.identities(for: item)
        XCTAssertGreaterThanOrEqual(aliases.count, 2)
        let first = try XCTUnwrap(aliases.first)
        let second = try XCTUnwrap(aliases.dropFirst().first)
        func copy(_ identity: MediaIdentity, version: String?) -> DownloadedMediaRecord {
            DownloadedMediaRecord(identity: identity, versionID: version, sourceKind: .managedHTTP,
                                  status: .completed, localFileName: "media.mkv", bytesDownloaded: 100,
                                  totalBytes: 100, snapshot: PinnedMediaSnapshot(item: item))
        }
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        _ = try await registry.beginDownload(copy(first, version: "1080p"))
        let exact = copy(second, version: nil)
        _ = try await registry.beginDownload(exact)
        let model = makeModel(registry: registry, storage: try temporaryStorage(),
                              probe: ArtworkProbe(data: imageData()), startsActive: false)
        defer { model.beginProfileTransition() }
        try await waitUntil { model.records.count == 2 }
        let authoritative = await registry.record(for: item, versionID: nil)
        XCTAssertEqual(authoritative?.identityKey, exact.identityKey)
        XCTAssertEqual(model.cachedRecord(forSelectedVersionOf: item)?.identityKey, authoritative?.identityKey)
    }

    func testFallbackCandidatesExcludeUnrelatedDownloadsAndFollowSnapshotRepairs() {
        let index = PlozziOSDownloadRecordIndex()
        var downloads = (0..<200).map { record(id: "source-\($0)") }
        downloads[0].snapshot.sourceItemID = "old-id"
        index.update(downloads)
        XCTAssertTrue(index.fallbackKeys(forSourceID: "not-downloaded").isEmpty)
        XCTAssertEqual(index.fallbackKeys(forSourceID: "source-0"), [downloads[0].identityKey])
        XCTAssertEqual(index.fallbackKeys(forSourceID: "old-id"), [downloads[0].identityKey])
        downloads[0].snapshot.sourceItemID = "new-id"
        index.update(downloads)
        XCTAssertTrue(index.fallbackKeys(forSourceID: "old-id").isEmpty)
        XCTAssertEqual(index.fallbackKeys(forSourceID: "new-id"), [downloads[0].identityKey])
        index.update(Array(downloads.dropFirst()))
        XCTAssertTrue(index.fallbackKeys(forSourceID: "source-0").isEmpty)
        XCTAssertTrue(index.fallbackKeys(forSourceID: "new-id").isEmpty)
    }

    func testCachedVersionAndIdentityLookupsObserveCompletionAndRemoval() async throws {
        for version in [nil, "file-1080p"] as [String?] {
            var item = MediaItem(
                id: "movie", title: "Movie", kind: .movie,
                providerIDs: ["imdb": "tt1234"], sourceAccountID: "emby"
            )
            item.selectedVersionID = version
            let record = DownloadedMediaRecord(
                identity: try XCTUnwrap(DownloadMediaIdentity.primary(for: item)),
                versionID: version, sourceKind: .managedHTTP, status: .downloading,
                localFileName: "media.mkv", bytesDownloaded: 100, totalBytes: 100,
                snapshot: PinnedMediaSnapshot(item: item)
            )
            let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
            _ = try await registry.beginDownload(record)
            let model = makeModel(
                registry: registry, storage: try temporaryStorage(),
                probe: ArtworkProbe(data: imageData()), startsActive: false
            )
            defer { model.beginProfileTransition() }
            try await waitUntil { model.cachedRecord(forSelectedVersionOf: item) != nil }
            let completed = expectation(description: "Cached lookup publishes completion")
            withObservationTracking {
                XCTAssertEqual(model.cachedRecord(forSelectedVersionOf: item)?.status, .downloading)
            } onChange: {
                completed.fulfill()
            }
            try await registry.markCompleted(identityKey: record.identityKey, totalBytes: 100)
            await fulfillment(of: [completed], timeout: 3)
            try await waitUntil { model.cachedRecord(forSelectedVersionOf: item)?.status == .completed }

            let removed = expectation(description: "Cached lookup publishes removal")
            withObservationTracking {
                XCTAssertNotNil(model.cachedRecord(for: item))
            } onChange: {
                removed.fulfill()
            }
            try await registry.remove(identityKey: record.identityKey)
            await fulfillment(of: [removed], timeout: 3)
            try await waitUntil { model.cachedRecord(for: item) == nil }
        }
    }

    func testWholeShowCompletionIsVisibleButOneHundredPercentAloneIsNotCompletion() throws {
        let completed = [record(id: "first"), record(id: "second")]
        var show = try XCTUnwrap(PlozziOSDownloadLibrary.make(from: completed).shows.first)
        XCTAssertEqual(show.status, .completed)
        XCTAssertEqual(show.fractionCompleted, 1)
        XCTAssertTrue(try renderedStatus(show).contains("2 episodes"))
        XCTAssertFalse(try renderedStatus(show).contains("Available offline"))
        let frenchStatus = try renderedStatus(show, language: "fr")
        XCTAssertTrue(frenchStatus.contains("2 épisodes"), frenchStatus)

        var finishing = completed
        finishing[1].status = .downloading
        show = try XCTUnwrap(PlozziOSDownloadLibrary.make(from: finishing).shows.first)
        XCTAssertEqual(show.status, .downloading)
        XCTAssertEqual(show.fractionCompleted, 1)
        XCTAssertFalse(try renderedStatus(show).contains("Available offline"))
        XCTAssertTrue(try renderedStatus(show).contains("100%"))

        finishing[1].status = .failed
        show = try XCTUnwrap(PlozziOSDownloadLibrary.make(from: finishing).shows.first)
        XCTAssertEqual(show.status, .failed)
        XCTAssertTrue(try renderedStatus(show).contains("Failed"))
    }

    private func renderedStatus(_ show: PlozziOSDownloadedShow, language: String = "en") throws -> String {
        let renderer = ImageRenderer(content: DownloadFormatting.status(for: show)
            .font(.title2).foregroundStyle(.black).padding()
            .frame(width: 900).background(.white).environment(\.locale, Locale(identifier: language)))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = [language == "fr" ? "fr-FR" : "en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func makeModel(
        registry: DownloadedMediaRegistry, storage: any DownloadStorageLocating,
        probe: ArtworkProbe, startsActive: Bool = true,
        observer: any DownloadNetworkObserving = StaticDownloadNetworkObserver(),
        profileID: String? = nil,
        sourceUserID: (@MainActor @Sendable (String) -> String?)? = nil,
        posterProbe: ArtworkProbe? = nil,
        logoProbe: ArtworkProbe? = nil,
        providerKind: ProviderKind = .emby,
        preferredAudioLanguages: [String] = [],
        saveSubtitles: DownloadQueue.SubtitleSaver? = nil
    ) -> PlozziOSDownloadsModel {
        let poster = posterData()
        return PlozziOSDownloadsModel(
            profileID: profileID ?? "download-test-\(UUID())", registry: registry, storage: storage,
            networkObserver: observer, networkFileResolver: UnusedNetworkResolver(),
            providerKind: { _ in providerKind }, sourceUserID: sourceUserID,
            preferredAudioLanguages: { _ in preferredAudioLanguages },
            startsActive: startsActive,
            activityScheduler: nil,
            notificationClient: DownloadNotificationClientStub(authorization: .denied),
            resolveArtworkItem: { record in
                MediaItem(id: record.snapshot.sourceItemID ?? "item", title: record.snapshot.title, kind: record.snapshot.kind)
            },
            loadArtwork: { try await probe.load($0) },
            loadPosterArtwork: { item in
                if let posterProbe { return try await posterProbe.load(item) }
                return poster
            },
            loadLogoArtwork: { item, _ in
                guard let logoProbe else { throw PlozziOSDownloadArtwork.Failure.unavailable }
                return try await logoProbe.load(item)
            },
            managedURLResolver: { _, _, _, _ in throw CancellationError() },
            saveSubtitles: saveSubtitles
        )
    }

    private func record(id: String = "episode", versionID: String? = nil) -> DownloadedMediaRecord {
        DownloadedMediaRecord(
            identity: .external(source: "plozz-account:emby", value: id),
            versionID: versionID,
            sourceKind: .managedHTTP, status: .completed, localFileName: "media.mkv",
            bytesDownloaded: 100, totalBytes: 100,
            snapshot: .init(
                title: id, kind: .episode, sourceAccountID: "emby", sourceItemID: id,
                seriesTitle: "Show", seriesID: "show", seasonNumber: 1
            )
        )
    }

    private func embeddedSubtitle(
        kind: ProviderKind = .jellyfin, id: Int = 2, language: String = "en", format: String = "srt",
        forced: Bool = false, hearingImpaired: Bool = false,
        accountID: String = "emby", itemID: String = "episode", sourceID: String = "selected",
        purpose: AuthenticatedHTTPResourcePurpose = .subtitle
    ) throws -> MediaTrack {
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: kind, accountID: accountID, credentialRevision: .init(),
            itemID: itemID, mediaSourceID: sourceID, deliveryMode: .directFile,
            formatHint: .init(container: format), purpose: purpose,
            resource: .init(pathBase: .configuredBaseURL,
                            path: "Videos/\(itemID)/\(sourceID)/Subtitles/\(id)/0/Stream.\(format)")
        )
        return MediaTrack(
            id: id, kind: .subtitle, displayTitle: "Caption \(id)", language: language, codec: format,
            isForced: forced, isHearingImpaired: hearingImpaired, deliverySource: .authenticatedHTTP(locator)
        )
    }

    private func imageData() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 100, height: 60)).pngData { context in
            UIColor.magenta.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
        }

    }

    private func posterData() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 60, height: 100)).pngData { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 100))
        }
    }

    private func cache(_ url: URL, status: Int, data: Data) throws {
        let cache = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache)
        let request = URLRequest(url: url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        cache.storeCachedResponse(CachedURLResponse(response: response, data: data), for: request)
        addTeardownBlock { cache.removeCachedResponse(for: request) }
    }

    private func temporaryStorage() throws -> TemporaryDownloadStorage {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("download-tests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return TemporaryDownloadStorage(root: root)
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !(await predicate()), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let satisfied = await predicate()
        XCTAssertTrue(satisfied)
    }
}

private struct DownloadTrackProvider: MediaProvider {
    let kind: ProviderKind
    var versionedItems: [MediaItem] = []
    var sidecars: [MediaTrack] = []
    var audioTracks: [MediaTrack] = [
        .init(id: 1, kind: .audio, displayTitle: "English", language: "en"),
        .init(id: 2, kind: .audio, displayTitle: "French", language: "fr")
    ]
    var session: UserSession {
        .init(
            server: .init(id: "fixture", name: "Fixture", baseURL: URL(string: "https://fixture.invalid")!, provider: kind),
            userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
        )
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack] {
        XCTAssertEqual(context.mediaSourceID, "selected")
        return sidecars
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem {
        guard let item = versionedItems.first(where: { $0.id == id }) else { throw AppError.notFound }
        return item
    }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        throw AppError.notFound
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, forceTranscode: false)
    }
    func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        guard !versionedItems.isEmpty else { return try await playbackInfo(for: itemID, forceTranscode: forceTranscode) }
        let selected = try await item(id: itemID)
        guard selected.versions.isEmpty ? mediaSourceID == nil : selected.versions.contains(where: { $0.id == mediaSourceID })
        else { throw AppError.notFound }
        return PlaybackRequest(item: selected, streamURL: session.server.baseURL.appendingPathComponent("\(mediaSourceID ?? itemID).mp4"))
    }
    func playbackInfo(for itemID: String, forceTranscode: Bool) async throws -> PlaybackRequest {
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: kind, accountID: "account", credentialRevision: .init(), itemID: itemID,
            deliveryMode: .directFile,
            resource: .init(pathBase: .configuredBaseURL, path: "media/movie.mkv")
        )
        return PlaybackRequest(
            item: MediaItem(id: itemID, title: "Movie", kind: .movie, sourceAccountID: "account"),
            playbackSource: .authenticatedHTTP(locator), audioTracks: audioTracks,
            isTranscoding: forceTranscode,
            sourceFileName: "movie.mkv"
        )
    }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private actor SubtitleAuthorizationCounter {
    private var count = 0
    func increment() -> Int { count += 1; return count }
}

@MainActor
private final class DetailActionLookupProbe: MediaItemActionHandling {
    let model: PlozziOSDownloadsModel
    var calls = 0
    init(model: PlozziOSDownloadsModel) { self.model = model }
    func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] {
        calls += 1
        _ = model.cachedRecord(for: item)
        return [.markWatched, .addToWatchlist]
    }
    func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {}
}

@MainActor
@Observable
private final class DownloadTabFixtureState {
    var order = ["watchlist", "downloads"]
}

private struct DownloadTabFixture: View {
    let model: PlozziOSDownloadsModel
    let state: DownloadTabFixtureState

    var body: some View {
        TabView {
            ForEach(state.order, id: \.self) { destination in
                if destination == "downloads" {
                    Tab {
                        Text("Downloads")
                    } label: {
                        PlozziOSDownloadsTabLabel(model: model)
                    }
                } else {
                    Tab("Watchlist", systemImage: "bookmark") {
                        Text("Watchlist")
                    }
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
    }
}

private struct TemporaryDownloadStorage: DownloadStorageLocating {
    let root: URL
    func pinnedMediaDirectory() throws -> URL { root }
}

private final class DownloadStorageThreadProbe: DownloadStorageLocating, @unchecked Sendable {
    private enum Failure: Error { case timedOut }
    private let backing: any DownloadStorageLocating
    private let lock = NSLock()
    private let gate: DispatchSemaphore?
    private var hasBlocked = false
    private var waiting = false
    private var totalCalls = 0
    private var mainCalls = 0

    init(backing: any DownloadStorageLocating, blocksFirstLookup: Bool = false) {
        self.backing = backing
        gate = blocksFirstLookup ? DispatchSemaphore(value: 0) : nil
    }

    var calls: (total: Int, main: Int) {
        lock.withLock { (totalCalls, mainCalls) }
    }

    var isWaiting: Bool { lock.withLock { waiting } }

    func resume() { gate?.signal() }

    func reset() {
        lock.withLock {
            totalCalls = 0
            mainCalls = 0
        }
    }

    func pinnedMediaDirectory() throws -> URL {
        let shouldWait = lock.withLock {
            totalCalls += 1
            if Thread.isMainThread { mainCalls += 1 }
            if gate != nil, !hasBlocked {
                hasBlocked = true
                waiting = true
                return true
            }
            return false
        }
        if shouldWait, let gate {
            defer { lock.withLock { waiting = false } }
            guard gate.wait(timeout: .now() + 5) == .success else { throw Failure.timedOut }
        }
        return try backing.pinnedMediaDirectory()
    }
}

private struct UnusedNetworkResolver: MediaTransportNetworkFileResolving {
    func resolve(_ locator: NetworkFileLocator) async throws -> MediaTransportResolvedSource {
        throw CancellationError()
    }
}

private actor ArtworkProbe {
    let data: Data
    var failures: Int
    var blocked: Bool
    var continuation: CheckedContinuation<Void, Never>?
    private(set) var calls = 0

    init(data: Data, failures: Int = 0, blocked: Bool = false) {
        self.data = data
        self.failures = failures
        self.blocked = blocked
    }

    func load(_ item: MediaItem) async throws -> Data {
        calls += 1
        if blocked { await withCheckedContinuation { continuation = $0 } }
        if failures > 0 {
            failures -= 1
            throw URLError(.notConnectedToInternet)
        }
        return data
    }

    func release() {
        blocked = false
        continuation?.resume()
        continuation = nil
    }

    func allowSuccess() {
        failures = 0
    }
}

@MainActor
private final class DownloadObservationProbe {
    private let read: @MainActor () -> Void
    private var active = true
    private(set) var changes = 0

    init(read: @escaping @MainActor () -> Void) {
        self.read = read
        observe()
    }

    func stop() { active = false }

    private func observe() {
        withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.active else { return }
                self.changes += 1
                self.observe()
            }
        }
    }
}
#endif
