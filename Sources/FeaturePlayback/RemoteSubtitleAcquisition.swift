import CoreModels
import CoreNetworking
import Foundation
import OpenSubtitlesService

@MainActor
protocol RemoteSubtitleAcquisitionHost: AnyObject {
    var subtitlePlaybackContext: RemoteSubtitleContext? { get }
    var directSubtitlePlayback: OpenSubtitlesPlayback? { get }
    func stillNeedsSubtitle(language: String, mode: SubtitleMode, preference: SubtitleSearchPreference) -> Bool
    func setSubtitleDownloadState(_ state: SubtitleDownloadState)
    func hotLoadDownloadedSubtitle(_ track: MediaTrack, preferredLanguage: String?, forced: Bool) -> Int
    func selectDownloadedSubtitle(id: Int, userInitiated: Bool)
    var canAutoSelectDownloadedSubtitle: Bool { get }
}

extension RemoteSubtitleAcquisitionHost {
    var subtitlePlaybackContext: RemoteSubtitleContext? { nil }
    var directSubtitlePlayback: OpenSubtitlesPlayback? { nil }
    func stillNeedsSubtitle(language: String, mode: SubtitleMode, preference: SubtitleSearchPreference) -> Bool { true }
}

@MainActor
final class RemoteSubtitleAcquisition {
    private let provider: any MediaProvider
    private let itemID: String
    private weak var host: RemoteSubtitleAcquisitionHost?
    private let pollRetryDelay: Duration
    private let direct: OpenSubtitlesClient?
    private let files: OpenSubtitlesFiles
    private var offeredDirect: [RemoteSubtitle] = []
    private var automaticItems = Set<String>()

    private(set) var lastSearchLanguage: String?
    private var searchTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var downloadingID: String?
    private var downloadGeneration = UUID()

    private var context: RemoteSubtitleContext {
        host?.subtitlePlaybackContext ?? RemoteSubtitleContext(itemID: itemID)
    }

    init(
        provider: any MediaProvider,
        itemID: String,
        host: RemoteSubtitleAcquisitionHost,
        pollRetryDelay: Duration = RemoteSubtitleAcquisition.defaultPollRetryDelay,
        direct: OpenSubtitlesClient? = nil, files: OpenSubtitlesFiles = .shared
    ) {
        self.provider = provider
        self.itemID = itemID
        self.host = host
        self.pollRetryDelay = pollRetryDelay
        self.direct = direct
        self.files = files
    }

    static let defaultPollRetryDelay: Duration = .milliseconds(700)

    var providerSupportsRemoteSubtitles: Bool {
        (provider as? CapabilityReporting)?.capabilities.contains(.remoteSubtitles) ?? false
    }

    var canSearch: Bool {
        providerSupportsRemoteSubtitles || (direct != nil && host?.directSubtitlePlayback != nil)
    }

    private func candidates(context: RemoteSubtitleContext, language: String, preference: SubtitleSearchPreference,
                            autoMode: SubtitleMode? = nil) async throws -> [RemoteSubtitle] {
        var server: [RemoteSubtitle] = []
        var serverError: Error?
        if providerSupportsRemoteSubtitles {
            do { server = try await provider.remoteSubtitleSearch(context: context, language: language, preference: preference) }
            catch { serverError = error }
        }
        try Task.checkCancellation()
        guard self.context == context else { throw CancellationError() }
        if let mode = autoMode, let best = server.bestMatch(forLanguage: language, mode: mode, preference: preference,
                                                            requireLanguageMatch: true),
           !best.id.isEmpty, mode != .forcedOnly || best.isForced { return [best] }
        guard let direct, let playback = host?.directSubtitlePlayback else {
            if let serverError { throw serverError }
            return server
        }
        do {
            let online = try await direct.search(playback.query, language: language)
            if autoMode != nil { return online.filter { $0.openSubtitlesFile?.matchesRelease == true } }
            if let serverError, online.isEmpty { throw serverError }
            if serverError != nil { PlozzLog.playback.debug("Server subtitle search unavailable; using direct results") }
            return server + online
        } catch {
            try Task.checkCancellation()
            guard autoMode == nil, !server.isEmpty else { throw error }
            PlozzLog.playback.debug("Direct subtitle search unavailable; using server results")
            return server
        }
    }

    func search(requestedLanguage: String?, defaultLanguage: String?, preference: SubtitleSearchPreference) {
        guard canSearch else {
            host?.setSubtitleDownloadState(.empty)
            return
        }
        let language = requestedLanguage ?? defaultLanguage
        guard let language, !language.isEmpty else {
            host?.setSubtitleDownloadState(.empty)
            return
        }
        lastSearchLanguage = language
        let context = self.context
        offeredDirect = []
        host?.setSubtitleDownloadState(.searching)
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            do {
                guard let self else { return }
                let raw = try await self.candidates(context: context, language: language, preference: preference)
                let ranked = raw.applying(preference)
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let self, self.context == context else { return }
                    self.offeredDirect = ranked.filter { $0.openSubtitlesFile != nil }
                    self.host?.setSubtitleDownloadState(ranked.isEmpty ? .empty : .results(ranked))
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                PlozzLog.playback.debug("Manual subtitle search failed (non-fatal)")
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let self, self.context == context else { return }
                    self.host?.setSubtitleDownloadState(Self.failureState(error))
                }
            }
        }
    }

    func refreshSearch(defaultLanguage: String?, preference: SubtitleSearchPreference) {
        search(requestedLanguage: lastSearchLanguage, defaultLanguage: defaultLanguage, preference: preference)
    }

    func download(_ subtitle: RemoteSubtitle, preference: SubtitleSearchPreference) {
        guard !subtitle.id.isEmpty, downloadingID != subtitle.id else { return }
        if subtitle.openSubtitlesFile != nil, !offeredDirect.contains(subtitle) {
            host?.setSubtitleDownloadState(.unavailable(RemoteSubtitleError.expiredSearch.userMessage))
            return
        }
        let provider = self.provider
        let context = self.context
        let playback = host?.directSubtitlePlayback
        let direct = self.direct, files = self.files
        let language = subtitle.language ?? lastSearchLanguage
        host?.setSubtitleDownloadState(.downloading(subtitle.id))
        downloadTask?.cancel()
        downloadingID = subtitle.id
        downloadGeneration = UUID()
        let generation = downloadGeneration
        let pollRetryDelay = self.pollRetryDelay
        downloadTask = Task { [weak self] in
            defer {
                if self?.downloadGeneration == generation { self?.downloadingID = nil }
            }
            do {
                let track: MediaTrack?
                if subtitle.openSubtitlesFile != nil {
                    guard let direct, let playback else { throw RemoteSubtitleError.expiredSearch }
                    track = try await files.acquire(subtitle, scope: playback.scope, automatic: false, client: direct)
                } else {
                    track = try await Self.downloadAndResolveTrack(
                        provider: provider, context: context, subtitleID: subtitle.id,
                        language: language, retryDelay: pollRetryDelay)
                }
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let self, self.context == context, let host = self.host else { return }
                    if var track {
                        track.isHearingImpaired = track.isHearingImpaired || subtitle.isHearingImpaired
                        let id = host.hotLoadDownloadedSubtitle(track, preferredLanguage: language, forced: subtitle.isForced)
                        host.selectDownloadedSubtitle(id: id, userInitiated: true)
                        host.setSubtitleDownloadState(.added)
                    } else {
                        host.setSubtitleDownloadState(.added)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                PlozzLog.playback.debug("Subtitle download failed (non-fatal)")
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let self, self.context == context else { return }
                    self.host?.setSubtitleDownloadState(Self.failureState(error))
                }
            }
        }
    }

    func autoDownload(language: String, mode: SubtitleMode, preference: SubtitleSearchPreference) {
        let provider = self.provider
        let context = self.context
        let pollRetryDelay = self.pollRetryDelay
        let playback = host?.directSubtitlePlayback
        let identity = playback?.scope ?? "\(context.itemID.utf8.count):\(context.itemID)\(context.mediaSourceID ?? "")"
        guard downloadingID == nil, automaticItems.insert(identity).inserted else { return }
        downloadTask?.cancel()
        downloadTask = Task { [weak self] in
            do {
                guard let self else { return }
                let results = try await self.candidates(context: context, language: language, preference: preference, autoMode: mode)
                guard let best = results.bestMatch(
                    forLanguage: language, mode: mode,
                    preference: preference, requireLanguageMatch: true
                ), !best.id.isEmpty else { return }
                guard mode != .forcedOnly || best.isForced else { return }
                try Task.checkCancellation()
                guard self.context == context, self.host?.stillNeedsSubtitle(language: language, mode: mode, preference: preference) == true else { return }
                self.downloadingID = best.id
                let generation = self.downloadGeneration
                defer { if self.downloadGeneration == generation { self.downloadingID = nil } }
                let track: MediaTrack?
                if best.openSubtitlesFile != nil {
                    guard let direct = self.direct, let playback else { return }
                    track = try await self.files.acquire(best, scope: playback.scope, automatic: true, client: direct)
                } else {
                    track = try await Self.downloadAndResolveTrack(
                        provider: provider, context: context, subtitleID: best.id,
                        language: language, retryDelay: pollRetryDelay)
                }
                PlozzLog.playback.info("Auto-downloaded subtitle for item")
                try Task.checkCancellation()
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let self, self.context == context, let host = self.host, var track else { return }
                    track.isHearingImpaired = track.isHearingImpaired || best.isHearingImpaired
                    guard LanguageMatch.matches(track.language ?? language, language),
                          preference.hearingImpaired.allows(isHearingImpaired: track.isSDHSubtitle) else {
                        PlozzLog.playback.error("Downloaded subtitle did not match the requested language or SDH restriction.")
                        return
                    }
                    let id = host.hotLoadDownloadedSubtitle(track, preferredLanguage: language, forced: best.isForced)
                    if host.canAutoSelectDownloadedSubtitle {
                        host.selectDownloadedSubtitle(id: id, userInitiated: false)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                PlozzLog.playback.debug("Auto subtitle download failed (non-fatal)")
            }
        }
    }

    func cancelAll() {
        downloadGeneration = UUID()
        downloadingID = nil
        offeredDirect = []
        searchTask?.cancel()
        searchTask = nil
        downloadTask?.cancel()
        downloadTask = nil
    }

    nonisolated static func existingSubtitleTrackIDs(provider: any MediaProvider, itemID: String) async -> Set<Int> {
        await existingSubtitleTrackIDs(provider: provider, context: .init(itemID: itemID))
    }

    nonisolated private static func existingSubtitleTrackIDs(provider: any MediaProvider, context: RemoteSubtitleContext) async -> Set<Int> {
        let tracks = (try? await provider.subtitleTracks(context: context)) ?? []
        return Set(tracks.map(\.id))
    }

    nonisolated private static func downloadAndResolveTrack(
        provider: any MediaProvider, context: RemoteSubtitleContext, subtitleID: String,
        language: String?, retryDelay: Duration
    ) async throws -> MediaTrack? {
        let baseline = await existingSubtitleTrackIDs(provider: provider, context: context)
        try Task.checkCancellation()
        if let track = try await provider.downloadRemoteSubtitle(context: context, subtitleID: subtitleID) {
            return track
        }
        return try await pollForNewSubtitleTrack(
            provider: provider, itemID: context.itemID, language: language, knownIDs: baseline,
            retryDelay: retryDelay, context: context)
    }

    nonisolated static func pollForNewSubtitleTrack(
        provider: any MediaProvider,
        itemID: String,
        language: String?,
        knownIDs: Set<Int> = [],
        retryDelay: Duration = RemoteSubtitleAcquisition.defaultPollRetryDelay,
        context: RemoteSubtitleContext? = nil
    ) async throws -> MediaTrack? {
        var untagged: MediaTrack?
        for attempt in 0..<4 {
            if attempt > 0 {
                try await Task.sleep(for: retryDelay)
            }
            try Task.checkCancellation()
            guard let tracks = try? await provider.subtitleTracks(context: context ?? .init(itemID: itemID)) else { continue }
            let newTextSubs = tracks.filter {
                $0.deliverySource != nil
                    && !$0.isImageBasedSubtitle
                    && !knownIDs.contains($0.id)
            }
            guard let language, !language.isEmpty else {
                if let any = newTextSubs.last { return any }
                continue
            }
            if let match = newTextSubs.first(where: { LanguageMatch.matches($0.language, language) }) {
                return match
            }
            untagged = newTextSubs.last { LanguageMatch.normalized($0.language) == nil }
        }
        return untagged
    }

    private static func failureState(_ error: Error) -> SubtitleDownloadState {
        if let error = error as? RemoteSubtitleError { return .unavailable(error.userMessage) }
        return .failed
    }
}
