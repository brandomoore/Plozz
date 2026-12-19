#if os(macOS)
import AppIntents
import CoreModels
import EnginePlozzigenMac
import FeatureLiveTVCore
import FeatureMusicCore
import Foundation
import Observation

public enum MacPlaybackCommand: String, AppEnum {
    case pause, resume, stop, next, previous, restart, skipForward, skipBack
    case shuffle, unshuffle, repeatOne, repeatAll, repeatOff, clearUpNext
    case lyrics, queue, nowPlaying, minimize

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playback Action"
    public static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .pause: "Pause", .resume: "Resume", .stop: "Stop", .next: "Next Song", .previous: "Previous Song",
        .restart: "Start Over", .skipForward: "Skip Forward", .skipBack: "Skip Back",
        .shuffle: "Turn On Shuffle", .unshuffle: "Turn Off Shuffle",
        .repeatOne: "Repeat One", .repeatAll: "Repeat All", .repeatOff: "Turn Off Repeat",
        .clearUpNext: "Clear Up Next", .lyrics: "Show Lyrics", .queue: "Show Queue",
        .nowPlaying: "Show Now Playing", .minimize: "Minimize Player"
    ]
}

public enum MacMusicAction: Sendable { case play, shuffle, next, last }

/// The identifier is a lookup hint, never a playback locator or authorization.
public struct MacMusicSelection: Sendable {
    public let id: String
    public let title: String
    public let performer: String?
    public let album: String?
    public let source: String
    public var subtitle: String {
        [performer, album, source].compactMap { $0 }.joined(separator: " · ")
    }

    @MainActor fileprivate init(scope: MacMusicScope, kind: MusicItemKind, match: SpokenMusicMatch) {
        title = match.name
        source = scope.owner.sourceName
        id = scope.voiceKey(kind) + "|" + MediaDeepLink.fingerprint(match.id) + "|" + title
        switch match {
        case .song(let song): performer = song.artistName; album = song.albumTitle
        case .album(let record): performer = record.artistName; album = nil
        default: performer = nil; album = nil
        }
    }
}

private extension MacMusicScope {
    func voiceKey(_ kind: MusicItemKind) -> String {
        MediaDeepLink.fingerprint([owner.profileID, owner.account.mediaLinkSourceID,
                                  owner.resolvedAccount.plexHomeUserID ?? "", section.id, kind.rawValue]
            .joined(separator: "\u{0}"))
    }
}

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
        let term = try Self.voiceTerm(name)
        guard player?.isMusic != false, let scope = linkContext.scope,
              ([root] + root.additional).contains(where: { $0.authorized && $0.provider.kind != .subsonic })
        else { throw AppError.accessRestricted }
        musicPanel = nil
        voice.search = .init(term: term, scope: scope)
    }

    private static func voiceTerm(_ input: String) throws -> String {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.utf8.count <= 512 else { throw AppError.notFound }
        return term
    }

    private func voicePlayer() throws -> MacPlayer {
        try Task.checkCancellation()
        guard let player, !busy, !switchingProfile, !needsSetup, viewer != nil, !choosingServer,
              !importing, !mediaLinks.active, cloud.restoration.phase == .hidden,
              acceptsPlaybackCommands(for: player) else { throw AppError.accessRestricted }
        if let library, !authorizesLinks(to: library) { throw AppError.accessRestricted }
        return player
    }

    public func controlPlayback(_ command: MacPlaybackCommand) throws {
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

    private struct Match {
        let scope: MacMusicScope
        let item: SpokenMusicMatch
        let selection: MacMusicSelection
    }

    private func voiceMatches(_ name: String, kind: MusicItemKind, artist: String? = nil,
                              source: String? = nil, queuing: Bool = false, identifier: String? = nil) async throws -> [Match] {
        let root = try voiceLibrary()
        let check = voiceCheck(root)
        let term = try Self.voiceTerm(name)
        let artist = try artist.map { LibrarySearchQuery(try Self.voiceTerm($0)) }
        let source = try source.map { LibrarySearchQuery(try Self.voiceTerm($0)) }
        var matches: [Match] = []
        for owner in [root] + root.additional {
            guard let provider = owner.provider as? any MusicProvider, owner.authorized,
                  source == nil || source?.matchesSpokenName(owner.sourceName) == true ||
                      source?.matchesSpokenName(owner.sourceLabel) == true,
                  !queuing || canQueueMusic(from: owner.account.id) else { continue }
            if !root.loaded && owner.libraries.isEmpty {
                let libraries = try await owner.provider.libraries()
                try check()
                guard owner.authorized else { throw AppError.accessRestricted }
                if !root.loaded && owner.libraries.isEmpty { owner.libraries = libraries }
            }
            for section in root.visibleLibraries(of: owner) where section.isMusic {
                let scope = MacMusicScope(owner: owner, provider: provider, section: section)
                if let identifier, !identifier.hasPrefix(scope.voiceKey(kind) + "|") { continue }
                let items = try await provider.spokenMatches(term, in: section.id, kind: kind, artist: artist,
                                                             account: scope.accountID) {
                    try check()
                    guard scope.isCurrent(in: self) else { throw AppError.accessRestricted }
                }
                for item in items {
                    let selection = MacMusicSelection(scope: scope, kind: kind, match: item)
                    if identifier == nil || selection.id == identifier {
                        matches.append(Match(scope: scope, item: item, selection: selection))
                    }
                }
                if kind == .playlist { break }
            }
        }
        guard matches.allSatisfy({ $0.scope.isCurrent(in: self) }) else { throw AppError.accessRestricted }
        return matches
    }

    public func musicSelections(matching term: String, kind: MusicItemKind) async throws -> [MacMusicSelection] {
        try await voiceMatches(term, kind: kind).map(\.selection)
    }

    private func resolveMusicSelection(_ id: String, kind: MusicItemKind) async throws -> Match? {
        guard id.utf8.count <= 550 else { return nil }
        let parts = id.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[2].isEmpty else { return nil }
        return try await voiceMatches(String(parts[2]), kind: kind, identifier: id).first
    }

    public func musicSelections(for ids: [String], kind: MusicItemKind) async throws -> [MacMusicSelection] {
        let check = voiceCheck(try voiceLibrary())
        var results: [MacMusicSelection] = []
        for id in ids {
            if let value = try await resolveMusicSelection(id, kind: kind) { results.append(value.selection) }
            try check()
        }
        return results
    }

    public func playMusicSelection(_ id: String, kind: MusicItemKind, action: MacMusicAction,
                                   shuffle: Bool, repeating: Bool) async throws {
        let check = voiceCheck(try voiceLibrary())
        guard let match = try await resolveMusicSelection(id, kind: kind) else { throw AppError.notFound }
        try check()
        try await play(match, action: action, shuffle: shuffle)
        if repeating { repeatMode = kind == .track ? .one : .all }
    }

    public func playSpokenMusic(_ name: String, kind: MusicItemKind, artist: String? = nil,
                                source: String? = nil, action: MacMusicAction = .play,
                                choose: (@MainActor ([String]) async throws -> String)? = nil) async throws {
        let check = voiceCheck(try voiceLibrary())
        let matches = try await voiceMatches(name, kind: kind, artist: artist, source: source,
                                             queuing: action == .next || action == .last)
        try check()
        let match = try await Self.chooseMatch(matches, choose: choose) {
            [$0.selection.title, $0.selection.subtitle, $0.scope.section.title].joined(separator: " · ")
        }
        try check()
        try await play(match, action: action, shuffle: action == .shuffle)
    }

    private static func chooseMatch<Value>(_ matches: [Value],
                                           choose: (@MainActor ([String]) async throws -> String)?,
                                           label: (Value) -> String) async throws -> Value {
        guard let first = matches.first else { throw AppError.notFound }
        if matches.count == 1 { return first }
        let labels = matches.map(label)
        guard let choose, Set(labels).count == labels.count else { throw AppError.conflict }
        let selected = try await choose(labels)
        guard let index = labels.firstIndex(of: selected) else { throw AppError.cancelled }
        return matches[index]
    }

    private func play(_ match: Match, action: MacMusicAction, shuffle: Bool) async throws {
        let check = voiceCheck(try voiceLibrary())
        let scope = match.scope
        guard scope.isCurrent(in: self) else { throw AppError.accessRestricted }
        let tracks = try await scope.songs(for: match.item, session: self, check: check)
        try check()
        guard scope.isCurrent(in: self), !tracks.isEmpty else { throw AppError.notFound }
        if action == .next || action == .last {
            guard let player, canQueueMusic(from: scope.accountID) else { throw AppError.accessRestricted }
            enqueue(shuffle ? tracks.shuffled() : tracks, at: action == .next ? .next : .last, from: scope, for: player)
        } else {
            if player?.isMusic == false { closePlayer() }
            playTracks(tracks, startingAt: 0, shuffled: shuffle, from: scope, replaceCurrent: true)
        }
    }

    public func tuneSpokenChannel(_ name: String, source: String? = nil,
                                  choose: (@MainActor ([String]) async throws -> String)? = nil) async throws {
        let root = try voiceLibrary()
        let check = voiceCheck(root)
        let term = LibrarySearchQuery(try Self.voiceTerm(name))
        let source = try source.map { LibrarySearchQuery(try Self.voiceTerm($0)) }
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
        let route = try await Self.chooseMatch(routes, choose: choose, label: \.label).route
        try check()
        _ = try catalog.resolve(route)
        if player?.isMusic == false { closePlayer() }
        tune(route)
    }
}
#endif
