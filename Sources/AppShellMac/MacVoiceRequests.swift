#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import FeatureLiveTVCore
import FeatureMusicCore
import Foundation
import Observation

@MainActor @Observable
final class MacVoiceRequests {
    struct Search {
        let id = UUID()
        let term: String
        let scope: MediaLinkRequest.Scope
    }

    var search: Search?
    var revision = UUID()
}

extension MacSession {
    public var voiceWindowRequest: UUID { voice.revision }

    public func prepareVoiceRequest(performing: Bool = true) throws {
        try Task.checkCancellation()
        restore()
        if performing {
            voice.revision = UUID()
            voice.search = nil
        }
        guard viewer != nil, !needsSetup, !switchingProfile, !choosingServer, !importing,
              cloud.restoration.phase == .hidden, !busy, !mediaLinks.active else { throw AppError.accessRestricted }
        if let library, !authorizesLinks(to: library) { throw AppError.accessRestricted }
    }

    private func voiceLibrary() throws -> MacLibrary {
        try Task.checkCancellation()
        guard let library, !offlineMode, !switchingProfile, !needsSetup, !choosingServer, !importing,
              !busy, !mediaLinks.active, cloud.restoration.phase == .hidden,
              authorizesLinks(to: library) else { throw AppError.accessRestricted }
        return library
    }

    public func openSpokenVideo(_ name: String, action: MediaDeepLink.VideoAction) throws {
        let link = try MediaDeepLink.spokenTitle(name, action: action)
        _ = try voiceLibrary()
        guard action != .reviewMissingSeasons, player?.isLive != true else { throw AppError.accessRestricted }
        musicPanel = nil
        mediaLinks.receive(link, in: self)
    }

    public func openSpokenSearch(_ name: String) throws {
        let root = try voiceLibrary()
        let term = try SpokenMedia.term(name)
        guard player?.isMusic != false, let scope = linkContext.scope,
              ([root] + root.additional).contains(where: { $0.authorized && $0.provider.kind != .subsonic })
        else { throw AppError.accessRestricted }
        musicPanel = nil
        voice.search = .init(term: term, scope: scope)
    }

    private func voicePlayer() throws -> MacPlayer {
        try Task.checkCancellation()
        guard let player, !busy, !switchingProfile, !needsSetup, viewer != nil, !choosingServer,
              !importing, !mediaLinks.active, cloud.restoration.phase == .hidden,
              acceptsPlaybackCommands(for: player) else { throw AppError.accessRestricted }
        if let library, !authorizesLinks(to: library) { throw AppError.accessRestricted }
        return player
    }

    public func controlPlayback(_ command: SpokenPlaybackCommand) throws {
        if command == .resume, let suspended = musicReturn {
            _ = try voiceLibrary()
            guard musicLibrariesAvailable else { throw AppError.accessRestricted }
            resumeMusic(suspended.id)
            return
        }
        let current = try voicePlayer()
        switch command {
        case .pause, .resume:
            if current.isMusic && (musicFinished || current.failed) {
                if command == .resume { toggleMusic(current) }
            } else {
                try current.setPlaying(command == .resume)
            }
        case .stop: closePlayer()
        case .restart: try seekFromVoice(0)
        case .skipForward, .skipBack:
            guard !current.isLive, !musicFinished,
                  command == .skipForward ? current.skipForward() : current.skipBackward() else { throw AppError.accessRestricted }
        default:
            guard current.isMusic else { throw AppError.accessRestricted }
            switch command {
            case .next, .previous:
                let step: MusicTransportCommand = command == .next ? .next : .previous
                guard musicStep(step) != nil else { throw AppError.notFound }
                advance(step)
            case .shuffle, .unshuffle:
                guard queue.count > 1 || queueShuffled else { throw AppError.notFound }
                if queueShuffled != (command == .shuffle) { editQueue(.shuffle, for: current) }
            case .repeatOne: repeatMode = .one
            case .repeatAll: repeatMode = .all
            case .repeatOff: repeatMode = .off
            case .clearUpNext: editQueue(.clearUpNext, for: current)
            case .lyrics: musicPanel = .lyrics
            case .queue: musicPanel = .queue
            case .nowPlaying: musicPanel = .artwork
            case .minimize: musicPanel = nil
            default: throw AppError.invalidResponse
            }
        }
    }

    public func seekFromVoice(_ seconds: Double) throws {
        let current = try voicePlayer()
        guard seconds.isFinite, seconds >= 0, !current.isLive else { throw AppError.accessRestricted }
        if current.isMusic && musicFinished { seekMusic(to: seconds, for: current) }
        else if current.seek(seconds) == nil { throw AppError.accessRestricted }
    }

    public func setVoiceVolume(_ percent: Int) throws {
        guard (0...100).contains(percent) else { throw AppError.invalidResponse }
        try voicePlayer().volume = Double(percent) / 100
    }

    /// Bind async work to the initiating viewer, library visibility, queue and transport.
    private func voiceCheck(_ root: MacLibrary) -> @MainActor () throws -> Void {
        let scope = linkContext.scope
        let revision = voice.revision
        let queue = musicQueueRevision
        let outgoing = player
        return {
            guard try self.voiceLibrary() === root, self.linkContext.scope == scope,
                  self.voice.revision == revision, self.musicQueueRevision == queue,
                  self.player === outgoing else { throw AppError.cancelled }
        }
    }

    public func spokenMusic() throws -> SpokenMusicCatalog {
        let root = try voiceLibrary()
        let check = voiceCheck(root)
        return SpokenMusicCatalog(profile: profileID, check: check, libraries: { [self] source, queuing in
            var libraries: [SpokenMusicCatalog.Library] = []
            for owner in [root] + root.additional {
                guard let provider = owner.provider as? any MusicProvider, owner.authorized,
                      source == nil || source?.matchesSpokenName(owner.sourceName) == true ||
                          source?.matchesSpokenName(owner.sourceLabel) == true,
                      !queuing || canQueueMusic(from: owner.account.id) else { continue }
                if !root.loaded && owner.libraries.isEmpty {
                    let inventory = try await owner.provider.libraries()
                    try check()
                    guard owner.authorized else { throw AppError.accessRestricted }
                    if !root.loaded && owner.libraries.isEmpty { owner.libraries = inventory }
                }
                for section in root.visibleLibraries(of: owner) where section.isMusic {
                    let scope = MacMusicScope(owner: owner, provider: provider, section: section)
                    libraries.append(.init(account: owner.resolvedAccount, provider: provider, section: section,
                                           source: owner.sourceName, isCurrent: { scope.isCurrent(in: self) }))
                }
            }
            return libraries
        }, play: { [self] request in
            guard let owner = root.source(request.library.account.account.id) else { throw AppError.accessRestricted }
            let scope = MacMusicScope(owner: owner, provider: request.library.provider, section: request.library.section)
            if request.action.queues {
                guard let player, canQueueMusic(from: scope.accountID) else { throw AppError.accessRestricted }
                enqueue(request.tracks, at: request.action == .next ? .next : .last, from: scope, for: player)
            } else {
                if player?.isMusic == false { closePlayer() }
                playTracks(request.tracks, startingAt: 0, shuffled: request.shuffle, from: scope, replaceCurrent: true)
            }
            if let mode = request.repeatMode { repeatMode = mode }
        })
    }

    public func tuneSpokenChannel(_ name: String, source: String? = nil,
                                  choose: (@MainActor ([String]) async throws -> String)? = nil) async throws {
        let root = try voiceLibrary()
        let check = voiceCheck(root)
        let term = LibrarySearchQuery(try SpokenMedia.term(name))
        let source = try source.map { LibrarySearchQuery(try SpokenMedia.term($0)) }
        await root.discoverLiveTV()
        try check()
        let catalog = root.liveCatalog
        var routes: [(route: HomeLiveTVRoute, label: String)] = []
        for owner in root.liveTVAccounts where source?.matchesSpokenName(owner.sourceName) != false {
            let identity = owner.liveAuthorizationID
            let discovery = try await owner.guideDiscovery(refresh: false)
            try check()
            let channels = try await discovery.lineup(from: owner.liveTVProvider())
            try check()
            guard owner.liveAuthorizationID == identity else { throw AppError.accessRestricted }
            let id = try await catalog.guide(channels, for: owner, supportsGuide: discovery.availability.supportsGuide)
            try check()
            guard catalog.displaysGuide(id, for: owner), catalog.model.preferencesIssue == nil else {
                throw AppError.accessRestricted
            }
            for channel in catalog.model.unhiddenCatalogChannels where channel.configuredSourceID == id &&
                (term.matchesSpokenName(channel.name) || term.text == channel.displayNumber) {
                if let route = catalog.route(for: channel.id) {
                    routes.append((route, "\(channel.displayNumber) · \(channel.name) · \(owner.sourceName)"))
                }
            }
        }
        try check()
        for match in routes { _ = try catalog.resolve(match.route) }
        let route = try await SpokenMedia.chooseMatch(routes, choose: choose, label: \.label).route
        try check()
        _ = try catalog.resolve(route)
        if player?.isMusic == false { closePlayer() }
        tune(route)
    }
}
#endif
