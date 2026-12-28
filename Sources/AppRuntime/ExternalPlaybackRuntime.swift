import CoreModels
import CoreNetworking
import CryptoKit
import FeaturePlayback
import Foundation
import MediaTransportCore
import Observation
import os
import UIKit

public struct ExternalPlaybackCompletion: Sendable {
    public let id: UUID
    public let item: MediaItem
    public let position: TimeInterval
    public let watchedPercent: Double
    public let reportedAt: Date
    public var trackerOnlyWatchHistory = false

    public func enqueue(_ mutation: WatchMutation, using reconciler: WatchStateReconciler) async throws -> Bool {
        let persisted = OSAllocatedUnfairLock(initialState: false)
        let accepted = await reconciler.enqueue(reconciler.preparingSourceDelivery(mutation, trackerOnly: trackerOnlyWatchHistory)) {
            persisted.withLock { $0 = true }
        }
        guard !accepted || persisted.withLock({ $0 }) else { throw ExternalPlayerError.persistence }
        if accepted { Task { await reconciler.drain() } }
        return accepted
    }
}

@MainActor
public struct ExternalPlaybackContext {
    public let profileID: String
    public let authorizationID: String
    public let accounts: [ResolvedAccount]
    public let isAuthorized: Bool
    public let resolver: any AuthenticatedHTTPResourceResolving
    public let offlineResolver: (any OfflinePlaybackResolving)?
    public let networkFileResolver: (any MediaTransportNetworkFileResolving)?
    public let matroskaTitle: (@Sendable (URL) async -> String?)?

    public init(
        profileID: String, authorizationID: String, accounts: [ResolvedAccount],
        isAuthorized: Bool, resolver: any AuthenticatedHTTPResourceResolving,
        offlineResolver: (any OfflinePlaybackResolving)? = nil,
        networkFileResolver: (any MediaTransportNetworkFileResolving)? = nil,
        matroskaTitle: (@Sendable (URL) async -> String?)? = nil
    ) {
        self.profileID = profileID
        self.authorizationID = authorizationID
        self.accounts = accounts
        self.isAuthorized = isAuthorized
        self.resolver = resolver
        self.offlineResolver = offlineResolver
        self.networkFileResolver = networkFileResolver
        self.matroskaTitle = matroskaTitle
    }

    public var identity: String {
        ([profileID, authorizationID, String(isAuthorized)] + accounts.map {
            "\($0.account.connectionScopeKey):\($0.provider.session.userID):\($0.credentialRevision.rawValue)"
        }).joined(separator: "|")
    }
}

@MainActor
@Observable
public final class ExternalPlaybackRuntime {
    public static let shared = ExternalPlaybackRuntime()

    struct Owner: Codable, Equatable {
        let profileID: String
        let accountID: String
        let userID: String
        let credentialRevision: CredentialRevision

        init(profileID: String, account: ResolvedAccount) {
            self.profileID = profileID
            accountID = account.account.id
            userID = account.provider.session.userID
            credentialRevision = account.credentialRevision
        }
    }

    /// Only correlation and non-secret identity survive suspension or termination.
    /// Media URLs, tokens, subtitle URLs and provider metadata never enter this record.
    struct Receipt: Codable {
        let id: UUID
        let owner: Owner
        let itemID: String
        let player: ExternalPlayer
        let mediaURLDigest: String
        let duration: TimeInterval?
        let createdAt: Date
        var isTrailer: Bool?
        var isExtra: Bool?
        var trackerOnlyWatchHistory: Bool?
        var streamingSessionID: String?
        var stripsURLPassword: Bool?
        var position: TimeInterval?
        var progress: Double?
        var returnedAt: Date?
        var failed = false
    }

    public var error: ExternalPlayerError?
    private(set) var receipt: Receipt?
    private let defaults: UserDefaults
    private let storageKey = "com.plozz.externalPlaybackReceipt"
    private let callbackScheme: String
    private let canOpen: @MainActor (URL) -> Bool
    private let open: @MainActor (URL) async -> Bool
    private var processingTask: Task<Void, Never>?
    private var launchID = UUID()
    @ObservationIgnored private var foregroundDepartureProfileID: String?
    @ObservationIgnored private var streamingSession: (
        receiptID: UUID, request: PlaybackRequest, provider: any StreamingQualityProviding
    )?
    @ObservationIgnored private var streamingCleanup: Task<Void, Never>?
    @ObservationIgnored var relayAvailable = ExternalPlaybackExecution.isSupported
    @ObservationIgnored var acquireRelayExecution: ExternalPlaybackRelay.ExecutionProvider = {
        try await ExternalPlaybackExecution.acquire(title: $0, player: $1, bytes: $2)
    }
    @ObservationIgnored private var relay: (id: UUID, session: ExternalPlaybackRelay)?
    @ObservationIgnored private var relayCleanup: Task<Void, Never>?
    @ObservationIgnored private var relayDeparted = false

    public func updateRelayContext(_ context: ExternalPlaybackContext, isActive: Bool, isBackground: Bool) {
        guard let relay else { return }
        if !context.isAuthorized || context.identity != relay.session.contextIdentity {
            releaseRelay(success: false)
        } else if isBackground {
            relayDeparted = true
        } else if isActive, relayDeparted {
            releaseRelay(success: true)
        }
    }

    private func releaseRelay(success: Bool) {
        guard let value = relay else { return }
        relay = nil
        relayDeparted = false
        value.session.stop(success: success)
        let previous = relayCleanup
        relayCleanup = Task {
            await previous?.value
            await value.session.waitForShutdown()
        }
    }

    /// Only the next scene departure belongs to this handoff, not a later browsing session.
    public func consumeForegroundDeparture(forProfile profileID: String) -> Bool {
        defer { foregroundDepartureProfileID = nil }
        return foregroundDepartureProfileID == profileID
    }

    public var returnID: UUID? {
        guard let receipt, receipt.player.returnsProgress,
              receipt.position != nil || receipt.failed else { return nil }
        return receipt.id
    }

    public init(
        defaults: UserDefaults = .standard,
        callbackScheme: String = (Bundle.main.bundleIdentifier ?? "com.thatcube.Plozz") + ".external-player",
        canOpen: @escaping @MainActor (URL) -> Bool = { UIApplication.shared.canOpenURL($0) },
        open: @escaping @MainActor (URL) async -> Bool = { await UIApplication.shared.open($0) }
    ) {
        self.defaults = defaults
        self.callbackScheme = callbackScheme
        self.canOpen = canOpen
        self.open = open
        if let data = defaults.data(forKey: storageKey) {
            do {
                receipt = try JSONDecoder().decode(Receipt.self, from: data)
            } catch {
                PlozzLog.playback.error("Unable to restore external playback receipt.")
                self.error = .persistence
            }
        }
    }

    /// Every new ordinary play intent supersedes an older external return.
    public func beginPlaybackIntent(context: ExternalPlaybackContext? = nil) {
        foregroundDepartureProfileID = nil
        processingTask?.cancel()
        launchID = UUID()
        releaseRelay(success: false)
        releaseStreamingSession(context: context)
        clearReceipt()
    }

    public func launch(
        item: MediaItem, startPosition: TimeInterval?, settings: PlaybackSettings,
        selection: ExternalPlayerSettings,
        streamingOptions: StreamingPlaybackOptions? = nil,
        context: @escaping @MainActor () -> ExternalPlaybackContext,
        isPresented: @escaping @MainActor () -> Bool
    ) async throws -> Bool {
        let selection = item.effectiveExternalPlayer(default: selection)
        let initial = context()
        let generation = launchID
        do {
            await streamingCleanup?.value
            await relayCleanup?.value
            try Task.checkCancellation()
            guard generation == launchID, initial.identity == context().identity else {
                throw CancellationError()
            }
            return try await launchIfSupported(
                item: item, startPosition: startPosition, settings: settings, selection: selection,
                streamingOptions: streamingOptions, context: context, isPresented: isPresented
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard initial.isAuthorized, isPresented(), generation == launchID,
                  context().identity == initial.identity else { throw CancellationError() }
            if let failure = error as? ExternalPlayerError,
               failure == .unsupportedSource || failure == .unavailable {
                PlozzLog.playback.info("External player unavailable for this source; using Plozz.")
            } else {
                PlozzLog.playback.error("External player preparation failed; retrying playback in Plozz.")
            }

            return false
        }
    }

    public func availablePlayers(
        for item: MediaItem, context: ExternalPlaybackContext, selection: ExternalPlayerSettings
    ) -> [ExternalPlayer] {
        guard context.isAuthorized, Self.supportsOnDemand(item),
              item.discMenuAvailability == nil,
              let account = context.accounts.first(where: { $0.account.id == item.sourceAccountID })
                ?? (item.sourceAccountID == nil ? context.accounts.first : nil),
              [.jellyfin, .emby, .plex].contains(account.provider.kind)
                || (Self.supportsIndependentHandoff(account.provider)
                    && account.provider is any ExternalPlaybackProviding) else { return [] }
        guard ExternalPlayer.supported.contains(where: {
            $0 != .builtIn && supportsShareHandoff(account.provider, player: $0, context: context)
        }) else { return [] }
        return ExternalPlayer.supported.filter { player in
            guard player != selection.player else { return false }
            if player == .builtIn { return true }
            guard supportsShareHandoff(account.provider, player: player, context: context) else { return false }
            guard let scheme = player.scheme, let url = URL(string: scheme + "://") else { return false }
            return canOpen(url)
        }
    }

    private static func supportsOnDemand(_ item: MediaItem) -> Bool {
        !item.opensExternalSource && (item.kind == .movie || item.kind == .episode || item.kind == .video)
    }

    private static func supportsIndependentHandoff(_ provider: any MediaProvider) -> Bool {
        [.iptv, .silo, .mediaShare].contains(provider.kind)
    }

    private func supportsShareHandoff(
        _ provider: any MediaProvider, player: ExternalPlayer, context: ExternalPlaybackContext
    ) -> Bool {
        provider.kind != .mediaShare
            || player.supportsDirectMediaScheme(provider.session.server.baseURL.scheme)
            || (relayAvailable && context.networkFileResolver != nil && player != .custom)
    }

    private func launchIfSupported(
        item: MediaItem, startPosition: TimeInterval?, settings: PlaybackSettings,
        selection: ExternalPlayerSettings, streamingOptions: StreamingPlaybackOptions?,
        context: @escaping @MainActor () -> ExternalPlaybackContext,
        isPresented: @escaping @MainActor () -> Bool
    ) async throws -> Bool {
        guard selection.player != .builtIn else { return false }
        guard Self.supportsOnDemand(item) else { return false }
        let generation = launchID
        let initial = context()
        guard initial.isAuthorized,
              let account = initial.accounts.first(where: { $0.account.id == item.sourceAccountID })
                ?? (item.sourceAccountID == nil ? initial.accounts.first : nil)
        else { throw CancellationError() }
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard isPresented(), generation == launchID, context().identity == initial.identity else {
                throw CancellationError()
            }
        }
        try checkCurrent()
        switch account.provider.kind {
        case .iptv, .silo, .mediaShare, .subsonic:
            guard Self.supportsIndependentHandoff(account.provider),
                  account.provider is any ExternalPlaybackProviding else { return false }
        case .jellyfin, .emby, .plex:
            break
        }
        guard supportsShareHandoff(account.provider, player: selection.player, context: initial) else { return false }
        guard selection.player == .custom || ExternalPlayer.supported.contains(selection.player) else {
            throw ExternalPlayerError.unavailable
        }
        if let scheme = selection.player.scheme, let url = URL(string: scheme + "://"), !canOpen(url) {
            throw ExternalPlayerError.unavailable
        }
        if selection.player == .custom {
            try ExternalPlayerURL.validateCustomTemplate(selection.customURLTemplate)
        }
        if let offlineResolver = initial.offlineResolver,
           await offlineResolver.localPlaybackURL(for: item, versionID: item.selectedVersionID) != nil {
            throw ExternalPlayerError.unsupportedSource
        }
        try checkCurrent()
        let provider = account.provider
        let allowLocalRelay = relayAvailable && initial.networkFileResolver != nil
            && provider.kind == .mediaShare && selection.player != .custom
        var request: PlaybackRequest
        if Self.supportsIndependentHandoff(provider), let external = provider as? any ExternalPlaybackProviding {
            try streamingOptions?.quality.validate()
            var options = streamingOptions
            options?.startPosition = 0
            request = try await external.externalPlaybackInfo(
                for: item.id, mediaSourceID: item.selectedVersionID,
                player: selection.player, streaming: options, allowLocalRelay: allowLocalRelay
            )
        } else if let options = streamingOptions {
            try options.quality.validate()
            guard let streaming = provider as? any StreamingQualityProviding else {
                throw ExternalPlayerError.unsupportedSource
            }
            // External players seek on the complete source timeline. Do not ask
            // the server to trim the rendition to a resume offset as well.
            var options = options
            options.startPosition = 0
            request = try await streaming.playbackInfo(
                for: item.id, mediaSourceID: item.selectedVersionID,
                forceTranscode: options.forceTranscoding, streaming: options
            )
        } else {
            request = try await provider.playbackInfo(
                for: item.id, mediaSourceID: item.selectedVersionID, forceTranscode: false
            )
        }
        if request.streamingSessionID == nil, request.isTranscoding || request.deliveryMode != .directPlay {
            request.streamingSessionID = request.playSessionID
        }
        let nonce = UUID()
        var registeredStreamingSession = false
        var preparedRelay: ExternalPlaybackRelay?
        do {
            try checkCurrent()
            guard request.externalAudioURL == nil, !request.suppressOrdinaryWatchReporting else {
                throw ExternalPlayerError.unsupportedSource
            }
            let allowPassword = provider.kind == .mediaShare && request.sourceProvider == .mediaShare
            let mediaURL: URL
            if case .networkFile(let locator) = request.playbackSource,
               allowLocalRelay, let resolver = initial.networkFileResolver {
                guard locator.accountID == account.account.id,
                      locator.credentialRevision == account.credentialRevision else {
                    throw ExternalPlayerError.unsupportedSource
                }
                let session = try await ExternalPlaybackRelay.prepare(
                    request: request, player: selection.player, contextIdentity: initial.identity,
                    resolver: resolver, acquire: acquireRelayExecution,
                    authorized: { [weak self] in
                        self?.launchID == generation && context().isAuthorized && context().identity == initial.identity
                    },
                    expired: { [weak self] in
                        guard let self, self.relay?.id == nonce else { return }
                        self.releaseRelay(success: false)
                        self.error = .playbackFailed
                        PlozzLog.playback.error("External file streaming source or background execution ended.")
                    }
                )
                preparedRelay = session
                mediaURL = session.mediaURL
            } else {
                mediaURL = try await resolveURL(
                    source: request.playbackSource, fallback: request.streamURL,
                    player: selection.player, allowPassword: allowPassword, resolver: initial.resolver
                )
            }
            try checkCurrent()
            var subtitles = Array(request.externalSubtitleURLs.filter {
                ExternalPlayerURL.isSupportedMediaURL($0, player: selection.player, allowPassword: allowPassword)
            }.prefix(8))
            subtitles.append(contentsOf: preparedRelay?.subtitleURLs ?? [])
            if selection.player != .custom {
                for track in request.subtitleTracks where !track.isBitmapSubtitle
                    && ["srt", "subrip"].contains(track.codec?.lowercased() ?? "") {
                    if subtitles.count == 8 { break }
                    guard case .authenticatedHTTP(let locator) = track.deliverySource else { continue }
                    let url = try await initial.resolver.resolve(locator)
                    try checkCurrent()
                    if ExternalPlayerURL.isSupportedMediaURL(url) { subtitles.append(url) }
                    if subtitles.count == 8 { break }
                }
            }
            var title = request.sourceFileName ?? request.item.title
            if selection.player == .nativePlayer, let readTitle = initial.matroskaTitle,
               Self.isDirectMatroska(request, url: mediaURL) {
                title = await readTitle(mediaURL) ?? title
                try checkCurrent()
            }
            let link = try ExternalPlayerURL.make(
                settings: selection, mediaURL: mediaURL,
                title: title,
                position: settings.resumeRewindInterval.applied(to: startPosition ?? request.startPosition),
                subtitles: subtitles, callbackScheme: callbackScheme, nonce: nonce, allowPassword: allowPassword,
                ownedLocalURLs: preparedRelay.map { Set([$0.mediaURL] + $0.subtitleURLs) } ?? []
            )
            try checkCurrent()
            if selection.player.returnsProgress || request.streamingSessionID != nil {
                let stripsPassword = allowPassword && mediaURL.password != nil
                try save(Receipt(
                    id: nonce, owner: Owner(profileID: initial.profileID, account: account),
                    itemID: item.id, player: selection.player,
                    mediaURLDigest: Self.digest(mediaURL, strippingPassword: stripsPassword),
                    duration: request.item.runtime.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                    createdAt: Date(), isTrailer: item.isTrailer, isExtra: item.isExtra,
                    trackerOnlyWatchHistory: settings.trackerOnlyWatchHistory || provider.trackerWatchHistory?.enabled == true,
                    streamingSessionID: request.streamingSessionID,
                    stripsURLPassword: stripsPassword ? true : nil
                ))
            }
            if request.streamingSessionID != nil, let streaming = provider as? any StreamingQualityProviding {
                streamingSession = (nonce, request, streaming)
                registeredStreamingSession = true
            }
            foregroundDepartureProfileID = initial.profileID
            if let preparedRelay {
                guard preparedRelay.isValid else { throw ExternalPlayerError.unavailable }
                relay = (nonce, preparedRelay)
                relayDeparted = false
            }
            guard await open(link) else {
                if generation == launchID { foregroundDepartureProfileID = nil }
                if receipt?.id == nonce { clearReceipt() }
                throw ExternalPlayerError.unavailable
            }
            try checkCurrent()
            PlozzLog.playback.info("Opened external player.")
            return true
        } catch {
            if relay?.id == nonce { releaseRelay(success: false) }
            preparedRelay?.stop(success: false)
            await preparedRelay?.waitForShutdown()
            if generation == launchID { foregroundDepartureProfileID = nil }
            let needsRelease = !registeredStreamingSession || streamingSession?.receiptID == nonce
            if streamingSession?.receiptID == nonce { streamingSession = nil }
            if receipt?.id == nonce { clearReceipt() }
            if needsRelease, let streaming = provider as? any StreamingQualityProviding {
                if request.streamingSessionID != nil {
                    let cleanup = Task { [request] in await streaming.releaseStreamingSession(request) }
                    await cleanup.value
                }
            }
            throw error
        }
    }

    private static func isDirectMatroska(_ request: PlaybackRequest, url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard request.deliveryMode == .directPlay, !request.isTranscoding, !request.isManifestStream,
              request.playbackSource?.isManifestStream != true, !["m3u8", "mpd"].contains(ext)
        else { return false }
        if let container = request.sourceMetadata?.container, !container.isEmpty {
            return ["mkv", "matroska"].contains(container.lowercased())
        }
        return (request.sourceFileName as NSString?)?.pathExtension.lowercased() == "mkv" || ext == "mkv"
    }

    private func resolveURL(
        source: PlaybackSource?, fallback: URL?, player: ExternalPlayer,
        allowPassword: Bool,
        resolver: any AuthenticatedHTTPResourceResolving
    ) async throws -> URL {
        let url: URL
        switch source {
        case .authenticatedHTTP(let locator):
            guard locator.deliveryMode != .dash || player.supportsDASH else {
                throw ExternalPlayerError.unsupportedSource
            }
            url = try await resolver.resolve(locator)
        case .publicURL(let source): url = source.url
        case .networkFile, .networkDisc, .dlnaResource: throw ExternalPlayerError.unsupportedSource
        case .none:
            guard let fallback else { throw ExternalPlayerError.unsupportedSource }
            url = fallback
        }
        guard ExternalPlayerURL.isSupportedMediaURL(url, player: player, allowPassword: allowPassword) else {
            throw ExternalPlayerError.unsupportedSource
        }
        return url
    }

    @discardableResult
    public func receive(_ url: URL, now: Date = Date()) -> Bool {
        guard url.scheme?.caseInsensitiveCompare(callbackScheme) == .orderedSame,
              url.host?.lowercased() == "external-player" else { return false }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let values = components.queryItems,
              values.filter({ $0.name == "session" }).count == 1,
              let token = values.first(where: { $0.name == "session" })?.value,
              var pending = receipt, UUID(uuidString: token) == pending.id,
              pending.player.returnsProgress, pending.position == nil, !pending.failed else {
            PlozzLog.playback.info("Ignored an unmatched external player callback.")
            return true
        }
        do {
            guard now.timeIntervalSince(pending.createdAt) >= 0,
                  now.timeIntervalSince(pending.createdAt) < 24 * 60 * 60 else {
                throw ExternalPlayerError.expiredCallback
            }
            if url.path == "/error" {
                pending.failed = true
            } else {
                guard url.path == "/success",
                      values.filter({ $0.name == "position" }).count == 1,
                      values.filter({ $0.name == "lastPlayedUrl" }).count == 1,
                      let position = values.first(where: { $0.name == "position" })?.value.flatMap(Double.init),
                      position.isFinite, position >= 0, position < 24 * 60 * 60 * 30,
                      let played = values.first(where: { $0.name == "lastPlayedUrl" })?.value.flatMap(URL.init(string:)),
                      Self.digest(played, strippingPassword: pending.stripsURLPassword == true) == pending.mediaURLDigest else {
                    throw ExternalPlayerError.invalidCallback
                }
                if pending.player == .nativePlayer {
                    let progressValues = values.filter { $0.name == "progress" }
                    guard progressValues.count <= 1 else { throw ExternalPlayerError.invalidCallback }
                    if let reported = progressValues.first {
                        guard let progress = reported.value.flatMap(Double.init),
                              progress.isFinite, (0...1).contains(progress) else {
                            throw ExternalPlayerError.invalidCallback
                        }
                        pending.progress = progress
                    }
                }
                if pending.progress == nil, let duration = pending.duration, position > duration + 5 {
                    throw ExternalPlayerError.invalidCallback
                }
                pending.position = position
            }
            pending.returnedAt = now
            try save(pending)
            if relay?.id == pending.id { releaseRelay(success: !pending.failed) }
        } catch let failure as ExternalPlayerError {
            clearReceipt()
            error = failure
            PlozzLog.playback.error("Rejected external playback result.")
        } catch {
            self.error = .persistence
            PlozzLog.playback.error("Unable to save external playback result.")
        }
        return true
    }

    public func processReturn(
        context: @escaping @MainActor () -> ExternalPlaybackContext,
        onProgress: @escaping @MainActor (ExternalPlaybackCompletion) async throws -> Void
    ) async {
        while let task = processingTask {
            await task.value
            if Task.isCancelled { return }
        }
        guard !Task.isCancelled, returnID != nil else { return }
        let task = Task {
            await consumeReturn(context: context, onProgress: onProgress)
            processingTask = nil
        }
        processingTask = task
        await task.value
    }

    private func consumeReturn(
        context: @escaping @MainActor () -> ExternalPlaybackContext,
        onProgress: @escaping @MainActor (ExternalPlaybackCompletion) async throws -> Void
    ) async {
        guard let pending = receipt else { return }
        let initial = context()
        guard initial.isAuthorized,
              let account = initial.accounts.first(where: {
                  Owner(profileID: initial.profileID, account: $0) == pending.owner
              }) else { return }
        func current() -> Bool {
            !Task.isCancelled && receipt?.id == pending.id && context().identity == initial.identity
        }
        releaseStreamingSession(context: initial)
        await streamingCleanup?.value
        guard current() else { return }
        if pending.failed {
            clearReceipt()
            error = .playbackFailed
            return
        }
        do {
            var item = try await account.provider.item(id: pending.itemID)
            guard current(), let position = pending.position else { return }
            guard item.id == pending.itemID, Self.supportsOnDemand(item),
                  item.sourceAccountID == nil || item.sourceAccountID == account.account.id else {
                throw ExternalPlayerError.invalidCallback
            }
            item = item.taggingSource(account.account.id)
            item.isTrailer = item.isTrailer || pending.isTrailer == true
            item.isExtra = item.isExtra || item.isTrailer || pending.isExtra == true
            let duration = pending.duration ?? item.runtime.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            if pending.progress == nil, let duration, position > duration + 5 {
                throw ExternalPlayerError.invalidCallback
            }
            // Native Player measures the actual file; catalog runtimes can describe
            // a different edition. Infuse and older receipts retain the runtime fallback.
            let boundedPosition = pending.progress != nil
                ? position : duration.map { min(position, max(0, $0)) } ?? position
            let percent = pending.progress.map { $0 * 100 } ?? WatchProgressMath.watchedPercent(
                position: boundedPosition, engineDuration: duration ?? 0, itemRuntime: nil
            )
            // The durable outbox owns retries and cross-server/tracker convergence.
            try await onProgress(ExternalPlaybackCompletion(
                id: pending.id, item: item, position: boundedPosition, watchedPercent: percent,
                reportedAt: pending.returnedAt ?? pending.createdAt,
                trackerOnlyWatchHistory: pending.trackerOnlyWatchHistory == true || account.provider.trackerWatchHistory?.enabled == true
            ))
            guard current() else { return }
            clearReceipt()
        } catch ExternalPlayerError.invalidCallback {
            if current() {
                clearReceipt()
                error = .invalidCallback
            }
        } catch is CancellationError {
            return
        } catch {
            PlozzLog.playback.error("Unable to reconcile external playback progress.")
            if current() { self.error = .progressSyncFailed }
        }
    }

    private func releaseStreamingSession(context: ExternalPlaybackContext?) {
        let release: @Sendable () async -> Void
        if let session = streamingSession {
            release = { await session.provider.releaseStreamingSession(session.request) }
            streamingSession = nil
        } else if let pending = receipt, let id = pending.streamingSessionID,
                  let context, context.isAuthorized,
                  let account = context.accounts.first(where: {
                      Owner(profileID: context.profileID, account: $0) == pending.owner
                  }), let streaming = account.provider as? any StreamingSessionReleasing {
            release = { await streaming.releaseStreamingSession(id: id) }
        } else { return }
        if var pending = receipt {
            pending.streamingSessionID = nil
            do { try save(pending) }
            catch { self.error = .persistence }
        }
        let previous = streamingCleanup
        streamingCleanup = Task {
            await previous?.value
            await release()
        }
    }

    private func save(_ value: Receipt) throws {
        do {
            let data = try JSONEncoder().encode(value)
            defaults.set(data, forKey: storageKey)
            receipt = value
        } catch {
            PlozzLog.playback.error("Unable to encode external playback receipt.")
            throw ExternalPlayerError.persistence
        }
    }

    private func clearReceipt() {
        defaults.removeObject(forKey: storageKey)
        receipt = nil
    }

    static func digest(_ url: URL, strippingPassword: Bool = false) -> String {
        var identity = url.absoluteString
        if strippingPassword, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           components.user != nil || components.password != nil {
            // A player may remove authentication from lastPlayedUrl. Account,
            // credential revision and nonce still bind the callback to its owner.
            components.user = nil
            components.password = nil
            if let resource = components.url { identity = resource.absoluteString }
        }
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
