#if os(iOS) || os(tvOS)
import CoreModels
import CoreNetworking
import CoreUI
import Foundation
import Observation

@MainActor
package protocol SiriMediaSource: AnyObject {
    var siriMediaContext: SiriMediaContext? { get }
}

@MainActor
package struct SiriMediaContext {
    let profile: Profile
    let generation: Int
    let authorization: String
    let accounts: [ResolvedAccount]
    let hidden: Set<String>
    let controller: AudioPlaybackController?
    let resolver: any AuthenticatedHTTPResourceResolving
    let live: HomeLiveTVModel
    let settings: PlaybackSettings
    let online: Bool

    package init(profile: Profile, generation: Int, authorization: String, accounts: [ResolvedAccount],
                 hidden: Set<String>, controller: AudioPlaybackController?,
                 resolver: any AuthenticatedHTTPResourceResolving, live: HomeLiveTVModel, settings: PlaybackSettings,
                 online: Bool = true) {
        self.profile = profile
        self.generation = generation
        self.authorization = authorization
        self.accounts = accounts
        self.hidden = hidden
        self.controller = controller
        self.resolver = resolver
        self.live = live
        self.settings = settings
        self.online = online
    }

    var scope: Scope {
        Scope(profile: profile.id, generation: generation, authorization: authorization,
              viewers: accounts.map(MusicContext.viewerKey), hidden: hidden)
    }

    struct Scope: Equatable {
        let profile: String
        let generation: Int
        let authorization: String
        let viewers: [String]
        let hidden: Set<String>
    }
}

/// Only the signed-in shell supplies authority. Neither a saved Shortcut
/// nor an entity query can construct another player or restore a locked viewer.
@MainActor @Observable
public final class SiriMediaSession {
    public static let shared = SiriMediaSession()
    package weak var source: (any SiriMediaSource)? {
        didSet {
            for waiter in waiting.values { waiter.finish() }
            waiting.removeAll()
        }
    }
    @ObservationIgnored private var waiting: [UUID: AsyncStream<Void>.Continuation] = [:]
    @ObservationIgnored private var revision = UUID()

    /// A foreground intent can start before SwiftUI attaches the app model.
    /// Wait only for that attachment, never for a different profile to unlock.
    public func awaitLaunch() async throws {
        guard source == nil else { return }
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        waiting[id] = continuation
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            continuation.finish()
        }
        defer {
            deadline.cancel()
            waiting[id] = nil
        }
        for await _ in stream {}
        try Task.checkCancellation()
        guard source != nil else { throw AppError.accessRestricted }
    }

    public func prepareVoiceRequest(performing: Bool) throws {
        try Task.checkCancellation()
        guard let context = source?.siriMediaContext else { throw AppError.accessRestricted }
        if performing {
            revision = UUID()
            if let pending = context.live.spokenRequest { context.live.finishChannel(pending.id, error: AppError.cancelled) }
            #if os(iOS)
            search = nil
            #endif
        }
    }

    #if os(iOS)
    package struct Search: Identifiable {
        package let id = UUID()
        package let term: String
        fileprivate let scope: SiriMediaContext.Scope
        @MainActor package func isCurrent(in source: any SiriMediaSource) -> Bool {
            source.siriMediaContext?.scope == scope
        }
    }
    package private(set) var search: Search?

    public func openSpokenSearch(_ name: String) throws {
        guard let context = source?.siriMediaContext, context.online else { throw AppError.accessRestricted }
        search = Search(term: try SpokenMedia.term(name), scope: context.scope)
    }

    package func takeSearch(_ id: UUID, from owner: any SiriMediaSource) -> Search? {
        guard source === owner, let search, search.id == id else { return nil }
        self.search = nil
        return owner.siriMediaContext?.scope == search.scope ? search : nil
    }
    #endif

    public func tuneSpokenChannel(_ name: String, source: String?,
                                  choose: @escaping @MainActor ([String]) async throws -> String) async throws {
        guard let context = self.source?.siriMediaContext, context.online else { throw AppError.accessRestricted }
        let scope = context.scope
        context.controller?.requestPresentation(.minimize)
        try await context.live.requestChannel(name, source: source, authorization: context.authorization,
                                               choose: choose) { [weak self, revision] in
            guard let self, self.revision == revision, let current = self.source?.siriMediaContext,
                  current.online, current.scope == scope else { throw AppError.accessRestricted }
            if current.controller?.ownsNowPlaying == true { current.controller?.pause() }
        }
    }

    public func spokenMusic() throws -> SpokenMusicCatalog {
        guard let owner = source, let context = owner.siriMediaContext, let controller = context.controller else {
            throw AppError.accessRestricted
        }
        let scope = context.scope
        let current = { @MainActor [weak self, weak owner, weak controller] in
            guard let owner, self?.source === owner, let now = owner.siriMediaContext else { return false }
            return now.scope == scope && now.controller === controller
        }
        let check = { @MainActor [self, revision, queue = controller.queueRevision,
                                  transport = controller.transportGeneration, index = controller.index] in
            try Task.checkCancellation()
            guard current(), self.revision == revision, controller.queueRevision == queue,
                  controller.transportGeneration == transport, controller.index == index else { throw AppError.cancelled }
        }
        return SpokenMusicCatalog(profile: context.profile.id, check: check, libraries: { source, queuing in
            var libraries: [SpokenMusicCatalog.Library] = []
            for account in context.accounts {
                guard let provider = account.provider as? any MusicProvider else { continue }
                let id = account.account.id
                let label = context.profile.sourceDisplayName(for: account.account)
                guard source == nil || source?.matchesSpokenName(label) == true ||
                      source?.matchesSpokenName("\(label) · \(account.account.userName)") == true,
                      !queuing || controller.currentTrack?.sourceAccountID == id else { continue }
                try check()
                let sections = try await provider.musicLibraries()
                try check()
                for section in sections where !section.id.isEmpty && !context.hidden.contains("\(id):\(section.id)") {
                    libraries.append(.init(account: account, provider: provider, section: section,
                                           source: label, isCurrent: current))
                }
            }
            return libraries
        }, play: { request in
            let library = request.library
            if request.action.queues {
                try controller.enqueue(request.tracks, next: request.action == .next)
            } else {
                _ = HomeViewPlaybackHandoff.request()
                try check()
                let source = ResolvedMusicAccount(accountID: library.account.account.id, provider: library.provider,
                                                  libraryIDs: [library.section.id])
                playMusicQueue(request.tracks, startingAt: 0, from: source, using: controller,
                               authenticatedHTTPResolver: context.resolver, shuffled: request.shuffle,
                               isAuthorized: current)
                if !controller.isPlaying { controller.resume() }
                controller.requestPresentation(.nowPlaying)
            }
            if let mode = request.repeatMode { controller.setRepeatMode(mode) }
        })
    }

    public func controlPlayback(_ command: SpokenPlaybackCommand) throws {
        guard let context = source?.siriMediaContext else { throw AppError.accessRestricted }
        if try LiveVoiceCommand.send(.control(command)) { return }
        let music = context.controller
        switch command {
        case .pause: try NowPlayingSession.perform(.pause)
        case .resume:
            if !NowPlayingSession.hasOwner, let music, music.hasActivePlayback { music.resume() }
            else { try NowPlayingSession.perform(.play) }
        case .stop: try NowPlayingSession.perform(.stop)
        case .next: try NowPlayingSession.perform(.nextTrack)
        case .previous: try NowPlayingSession.perform(.previousTrack)
        case .restart: try seekFromVoice(0)
        case .skipForward, .skipBack:
            let forward = command == .skipForward
            if let music, music.ownsNowPlaying {
                let seconds = forward ? context.settings.skipForwardInterval.seconds : -context.settings.skipBackwardInterval.seconds
                try seekFromVoice(max(0, music.currentTime + seconds))
            } else {
                try NowPlayingSession.skip(forward: forward)
            }
        default:
            guard let music, music.hasActivePlayback, music.ownsNowPlaying else { throw AppError.accessRestricted }
            switch command {
            case .shuffle, .unshuffle:
                if music.isShuffled != (command == .shuffle) { music.toggleShuffle() }
            case .repeatOne: music.setRepeatMode(.one)
            case .repeatAll: music.setRepeatMode(.all)
            case .repeatOff: music.setRepeatMode(.off)
            case .clearUpNext: music.clearUpNext()
            case .lyrics:
                #if os(tvOS)
                guard UserDefaults.standard.object(forKey: MusicLyricsPreference.storageKey) as? Bool
                        ?? MusicLyricsPreference.defaultEnabled else { throw AppError.accessRestricted }
                #endif
                music.requestPresentation(command)
            case .queue, .nowPlaying, .minimize: music.requestPresentation(command)
            default: throw AppError.invalidResponse
            }
        }
    }

    public func seekFromVoice(_ seconds: Double) throws {
        guard source?.siriMediaContext != nil, seconds.isFinite, seconds >= 0 else { throw AppError.accessRestricted }
        if try LiveVoiceCommand.send(.seek(seconds)) { return }
        try NowPlayingSession.perform(.seek(seconds))
    }

    public func setVoiceVolume(_ percent: Int) throws {
        guard source?.siriMediaContext != nil, (0...100).contains(percent) else { throw AppError.accessRestricted }
        if try LiveVoiceCommand.send(.volume(percent)) { return }
        try NowPlayingSession.setPlaybackVolume(percent)
    }
}
#endif
