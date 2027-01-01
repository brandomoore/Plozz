#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import Foundation
import Observation
import SwiftUI

public struct LiveTVGuideStationMarkPresentation: Equatable, Sendable {
    public let identity: ThemedChannelLogoIdentity?
    public let regionLabel: String?
    public let sportsGlyphSymbol: String?

    public init(identity: ThemedChannelLogoIdentity?, regionLabel: String?, sportsGlyphSymbol: String?) {
        self.identity = identity
        self.regionLabel = regionLabel
        self.sportsGlyphSymbol = sportsGlyphSymbol
    }
}

public final class LiveTVGuideStationMarkIndex: Observable, @unchecked Sendable {
    public static let shared = LiveTVGuideStationMarkIndex()

    private let lock = NSLock()
    private var entries: [String: LiveTVGuideStationMarkPresentation] = [:]
    private var channelIDsByAccount: [String: Set<String>] = [:]
    private var sourceIDsByAccount: [String: Set<String>] = [:]
    private var revision = 0
    private var artworkGeneration = 0
    private let registrar = ObservationRegistrar()

    public init() {}

    public var generation: Int { lock.withLock { artworkGeneration } }

    public func artworkDidChange() {
        registrar.withMutation(of: self, keyPath: \.generation) { lock.withLock { artworkGeneration &+= 1 } }
    }

    public var currentRevision: Int { lock.withLock { revision } }

    public func presentation(forChannelID id: String) -> LiveTVGuideStationMarkPresentation? {
        registrar.access(self, keyPath: \.generation)
        return lock.withLock { entries[id] }
    }

    public func covers(sourceID: String?) -> Bool {
        registrar.access(self, keyPath: \.generation)
        guard let sourceID else { return false }
        return lock.withLock { sourceIDsByAccount.values.contains { $0.contains(sourceID) } }
    }

    public func hasCommitted(accountID: String) -> Bool {
        lock.withLock { sourceIDsByAccount[accountID] != nil }
    }

    @discardableResult
    public func commit(
        accountID: String, sourceIDs: Set<String>, presentations: [String: LiveTVGuideStationMarkPresentation], revision expected: Int
    ) -> Bool {
        registrar.withMutation(of: self, keyPath: \.generation) {
            lock.withLock {
                guard revision == expected else { return false }
                for id in channelIDsByAccount[accountID] ?? [] { entries[id] = nil }
                for (id, presentation) in presentations { entries[id] = presentation }
                channelIDsByAccount[accountID] = Set(presentations.keys)
                sourceIDsByAccount[accountID] = sourceIDs
                artworkGeneration &+= 1
                return true
            }
        }
    }

    public func revoke() {
        lock.withLock {
            revision &+= 1
            entries.removeAll()
            channelIDsByAccount.removeAll()
            sourceIDsByAccount.removeAll()
        }
    }
}

enum LiveTVGuideStationMarkRead: Equatable {
    case unsynced
    case name
    case glyph(String)
    case logo(ThemedChannelLogoIdentity, regionLabel: String?)
}

struct LiveTVGuideStationMarks {
    var index: LiveTVGuideStationMarkIndex = .shared
    var cache: ThemedChannelLogoArtworkCache = .shared

    func read(_ channel: LiveTVChannel) -> LiveTVGuideStationMarkRead {
        guard channel.source != .plozz else { return .unsynced }
        guard let presentation = index.presentation(forChannelID: channel.id) else {
            return index.covers(sourceID: channel.configuredSourceID ?? channel.playlistSourceID) ? .name : .unsynced
        }
        if let symbol = presentation.sportsGlyphSymbol { return .glyph(symbol) }
        guard let identity = presentation.identity, cache.contains(identity) else { return .name }
        return .logo(identity, regionLabel: presentation.regionLabel)
    }
}

private struct LiveTVGuideStationMarksKey: EnvironmentKey {
    static let defaultValue = LiveTVGuideStationMarks()
}

extension EnvironmentValues {
    var liveTVGuideStationMarks: LiveTVGuideStationMarks {
        get { self[LiveTVGuideStationMarksKey.self] }
        set { self[LiveTVGuideStationMarksKey.self] = newValue }
    }
}
#endif
