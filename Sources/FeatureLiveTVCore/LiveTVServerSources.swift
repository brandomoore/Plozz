import CoreModels
import CryptoKit
import Foundation

/// Resolve only from the current profile's authorized accounts. Never fall back to household accounts.
public typealias LiveTVServerProviderResolver = @MainActor @Sendable (String) -> LiveTVAuthorizedServerProvider?

public struct LiveTVAuthorizedServerProvider: Sendable {
    public let accountID: String
    /// A nonsecret, opaque identity that changes with the profile, server user, or provider authorization.
    public let authorizationID: String
    /// Stable profile/server/viewer identity, independent of credential or session rotation.
    /// Missing scope disables last-seen persistence, not live provider access.
    public let viewerScopeID: String?
    public let kind: LiveTVPrototypeSource
    public let provider: any ServerLiveTVProviding

    public init(
        accountID: String, authorizationID: String, kind: LiveTVPrototypeSource,
        provider: any ServerLiveTVProviding, viewerScopeID: String? = nil
    ) {
        self.accountID = accountID
        self.authorizationID = authorizationID
        self.viewerScopeID = viewerScopeID
        self.kind = kind
        self.provider = provider
    }
}

public struct LiveTVServerChannelReference: Equatable, Sendable {
    public let sourceID: String
    public let accountID: String
    /// Runtime catalog authorization snapshot; compare before opening and after awaited playback preparation.
    public let authorizationID: String
    public let channelID: String

    public init(sourceID: String, accountID: String, authorizationID: String, channelID: String) {
        self.sourceID = sourceID
        self.accountID = accountID
        self.authorizationID = authorizationID
        self.channelID = channelID
    }
}

public enum LiveTVServerImportError: Error, Equatable, Sendable {
    case accountUnavailable, permissionDenied, unsupportedAPI, unsupportedPlaybackMode
    case tunerUnavailable, serviceUnavailable, invalidCatalog, invalidGuide
    case subscriptionRequired, guideRequired, guideUnavailable
    case configurationNotSaved

    public var userDescription: LocalizedStringResource {
        switch self {
        case .accountUnavailable: "This server account isn't available to the current profile."
        case .permissionDenied: "This server account doesn't have permission to use Live TV."
        case .subscriptionRequired: "This server requires an active subscription for Live TV."
        case .guideRequired: "This server requires a configured guide before this channel can play."
        case .guideUnavailable: "Guide unavailable"
        case .configurationNotSaved: "The discovered Live TV source couldn't be saved. Try again."
        case .unsupportedAPI: "This server doesn't support the Live TV API used by Plozz."
        case .unsupportedPlaybackMode: "This server's Live TV playback mode isn't supported."
        case .tunerUnavailable: "No tuner is currently available on this server."
        case .serviceUnavailable: "The Live TV server couldn't be reached."
        case .invalidCatalog: "The server returned an invalid Live TV channel list."
        case .invalidGuide: "The server returned an invalid Live TV guide."
        }
    }

    static func sanitized(_ error: any Error, fallback: Self) -> Self {
        if let error = error as? Self { return error }
        if error is DecodingError { return fallback == .invalidGuide ? .invalidGuide : .invalidCatalog }
        if let error = error as? AppError {
            switch error {
            case .unauthorized, .invalidCredentials, .accessRestricted: return .permissionDenied
            case .notFound: return .unsupportedAPI
            case .invalidResponse, .decoding: return fallback == .invalidGuide ? .invalidGuide : .invalidCatalog
            default: return fallback
            }
        }
        guard let error = error as? ServerLiveTVError else { return fallback }
        switch error {
        case .permissionDenied: return .permissionDenied
        case .subscriptionRequired: return .subscriptionRequired
        case .guideRequired: return .guideRequired
        case .unsupportedAPI: return .unsupportedAPI
        case .unsupportedPlaybackMode, .noCompatibleStream: return .unsupportedPlaybackMode
        case .tunerUnavailable: return .tunerUnavailable
        case .invalidChannel: return .invalidCatalog
        case .invalidGuideWindow: return .invalidGuide
        }
    }

    static func sanitizedGuide(_ error: any Error) -> Self {
        if error is DecodingError { return .invalidGuide }
        if let error = error as? AppError {
            switch error {
            case .invalidResponse, .decoding: return .invalidGuide
            default: break
            }
        }
        let failure = sanitized(error, fallback: .guideUnavailable)
        switch failure {
        case .unsupportedAPI, .serviceUnavailable: return .guideUnavailable
        default: return failure
        }
    }
}

public struct LiveTVServerSourceStatus: Identifiable, Equatable, Sendable {
    public let source: LiveTVServerSource
    public var id: String { source.id }
    public internal(set) var phase: LiveTVImportPhase = .idle
    public internal(set) var guidePhase: LiveTVImportPhase = .idle
    public internal(set) var availability: ServerLiveTVAvailability?
    public internal(set) var failure: LiveTVServerImportError?
    public internal(set) var guideFailure: LiveTVServerImportError?
    public internal(set) var channelCount = 0
    public internal(set) var programCount = 0
    public internal(set) var lastRefresh: Date?
    public internal(set) var lastGuideRefresh: Date?

    public var supportsPlayback: Bool {
        failure == nil && channelCount > 0 && availability?.supportsPlayback == true
    }
}

public struct LiveTVServerGuideWindowStatus: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sourceID: String
    public let channelIDs: [String]
    public let from: Date
    public let to: Date
    public internal(set) var phase: LiveTVImportPhase = .idle
    public internal(set) var failure: LiveTVServerImportError?
    public internal(set) var lastRefresh: Date?
    var isEmpty = false

    init(sourceID: String, channelIDs: [String], from: Date, to: Date, lastRefresh: Date? = nil) {
        id = UUID()
        self.sourceID = sourceID
        self.channelIDs = channelIDs
        self.from = from
        self.to = to
        self.lastRefresh = lastRefresh
    }
}

struct LiveTVServerCatalog: Sendable {
    let authorizationID: String
    let viewerScopeID: String?
    let kind: LiveTVPrototypeSource
    let channels: [LiveTVPrototypeChannel]
    let references: [String: LiveTVServerChannelReference]
    /// Provider channel IDs in this catalogue, kept so each guide batch need not rebuild them.
    private let nativeChannelIDs: Set<String>
    var programs: [LiveTVPrototypeProgram]
    var inlineGuideFailure: LiveTVServerImportError?
    var pendingGuideChannelIDs: Set<String> = []
    /// Holds only the rows last on screen, shown until the lineup itself has been read.
    let isProvisional: Bool

    /// The rows last on screen, admitted under the current authorization. Each identifier is
    /// derived again, so a row is shown only if this source and account still publish it as saved.
    init?(
        lastSeen: LiveTVLastSeenSnapshot.Source, source: LiveTVServerSource,
        context: LiveTVAuthorizedServerProvider
    ) {
        guard lastSeen.sourceID == source.id, lastSeen.accountID == source.accountID,
              context.accountID == source.accountID, lastSeen.kind == context.kind,
              let viewerScopeID = context.viewerScopeID, !viewerScopeID.isEmpty,
              lastSeen.viewerScopeID == viewerScopeID, !lastSeen.entries.isEmpty,
              lastSeen.entries.count <= LiveTVLastSeenSnapshot.maximumChannels else { return nil }
        var nativeIDs = Set<String>()
        var references: [String: LiveTVServerChannelReference] = [:]
        for entry in lastSeen.entries {
            let channel = entry.channel
            guard nativeIDs.insert(entry.nativeID).inserted, channel.source == context.kind,
                  channel.configuredSourceID == source.id, channel.streamURL == nil, channel.httpHeaders.isEmpty,
                  !channel.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  channel.id == Self.channelID(source: source, nativeID: entry.nativeID) else { return nil }
            references[channel.id] = LiveTVServerChannelReference(
                sourceID: source.id, accountID: source.accountID,
                authorizationID: context.authorizationID, channelID: entry.nativeID
            )
        }
        nativeChannelIDs = nativeIDs
        authorizationID = context.authorizationID
        self.viewerScopeID = viewerScopeID
        kind = context.kind
        channels = lastSeen.entries.map(\.channel)
        self.references = references
        programs = []
        inlineGuideFailure = nil
        pendingGuideChannelIDs = context.provider.usesPerChannelLiveTVGuide ? Set(references.keys) : []
        isProvisional = true
    }

    init(
        source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider, channels: [ServerLiveTVChannel]
    ) throws {
        isProvisional = false
        let nativeChannelIDs = Set(channels.map(\.id))
        self.nativeChannelIDs = nativeChannelIDs
        guard nativeChannelIDs.count == channels.count,
              channels.allSatisfy({ !$0.id.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw LiveTVServerImportError.invalidCatalog }
        authorizationID = context.authorizationID
        viewerScopeID = context.viewerScopeID
        kind = context.kind
        var references: [String: LiveTVServerChannelReference] = [:]
        references.reserveCapacity(channels.count)
        // Every channel shares the source prefix; hash it once and extend a copy per channel.
        var prefix = SHA256()
        prefix.update(data: Data((source.id + "\u{1F}" + source.accountID + "\u{1F}").utf8))
        self.channels = try channels.enumerated().map { index, channel in
            if index.isMultiple(of: 1_000) { try Task.checkCancellation() }
            var hasher = prefix
            hasher.update(data: Data(channel.id.utf8))
            let id = "server-channel-" + Self.hex(hasher.finalize())
            references[id] = LiveTVServerChannelReference(
                sourceID: source.id, accountID: source.accountID,
                authorizationID: context.authorizationID, channelID: channel.id
            )
            let label = channel.number?.trimmingCharacters(in: .whitespacesAndNewlines)
            let number = label.flatMap(Int.init) ?? index + 1
            return LiveTVPrototypeChannel(
                id: id,
                number: number,
                name: channel.name, category: channel.groups.first ?? (channel.isRadio ? "Radio" : "Live TV"),
                symbol: channel.isRadio ? "radio" : "tv", accent: index % 6, source: context.kind,
                tagline: "", logoURL: channel.imageURL, configuredSourceID: source.id, groups: channel.groups,
                replayAvailability: context.kind == .iptv ? channel.replayAvailability : nil,
                providerNumber: label.flatMap { $0.isEmpty || $0 == String(number) ? nil : $0 }
            )
        }
        self.references = references
        programs = []
        inlineGuideFailure = nil
        let current = channels.compactMap { channel -> ServerLiveTVProgramme? in
            guard let program = channel.currentProgramme, program.channelID == channel.id else { return nil }
            return program
        }
        do { programs = try mapPrograms(current, source: source) }
        catch { inlineGuideFailure = .invalidGuide }
        pendingGuideChannelIDs = context.provider.usesPerChannelLiveTVGuide
            ? Set(self.channels.map(\.id)).subtracting(programs.map(\.channelID)) : []
    }

    func mapPrograms(
        _ programs: [ServerLiveTVProgramme], source: LiveTVServerSource
    ) throws -> [LiveTVPrototypeProgram] {
        if programs.isEmpty { return [] }
        let knownIDs = nativeChannelIDs
        guard programs.count <= LiveTVXMLTVParser.maximumRetainedPrograms,
              programs.allSatisfy({
                  !$0.id.isEmpty && knownIDs.contains($0.channelID)
                      && $0.startDate.timeIntervalSince1970.isFinite && $0.endDate.timeIntervalSince1970.isFinite
                      && $0.startDate < $0.endDate
              }),
              programs.reduce(0, { $0 + $1.title.utf8.count + ($1.subtitle?.utf8.count ?? 0) })
                <= LiveTVXMLTVParser.maximumRetainedTextBytes
        else { throw LiveTVServerImportError.invalidGuide }
        let mapped = programs.map {
            LiveTVPrototypeProgram(
                id: "server-program-\(Self.digest(source.id + "\u{1F}" + source.accountID + "\u{1F}" + $0.channelID + "\u{1F}" + $0.id))",
                channelID: Self.channelID(source: source, nativeID: $0.channelID),
                title: $0.title, subtitle: $0.subtitle ?? "",
                start: $0.startDate, end: $0.endDate
            )
        }
        guard Set(mapped.map(\.id)).count == mapped.count else { throw LiveTVServerImportError.invalidGuide }
        return mapped
    }

    static func channelID(source: LiveTVServerSource, nativeID: String) -> String {
        "server-channel-\(digest(source.id + "\u{1F}" + source.accountID + "\u{1F}" + nativeID))"
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        String(unsafeUninitializedCapacity: SHA256.byteCount * 2) { buffer in
            digest.withUnsafeBytes { bytes in
                for (index, byte) in bytes.enumerated() {
                    buffer[index * 2] = hexDigits[Int(byte >> 4)]
                    buffer[index * 2 + 1] = hexDigits[Int(byte & 15)]
                }
            }
            return SHA256.byteCount * 2
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func digest(_ value: String) -> String {
        LiveTVIdentityDigest.hex(SHA256.hash(data: Data(value.utf8)))
    }
}
