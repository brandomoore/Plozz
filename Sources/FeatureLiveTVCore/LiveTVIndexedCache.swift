import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import SQLite3

public struct LiveTVCacheFreshness: Codable, Equatable, Sendable {
    public let generation: String
    public let refreshedAt: Date
    public let expiresAt: Date?
}

public struct LiveTVGuideMappingOverride: Codable, Equatable, Sendable {
    public let guideSourceID: String
    public let guideChannelID: String

    public init(guideSourceID: String, guideChannelID: String) {
        self.guideSourceID = guideSourceID
        self.guideChannelID = guideChannelID
    }
}

public struct LiveTVGuideChannelOption: Codable, Identifiable, Equatable, Sendable {
    static func searchTerms(_ query: String) -> [String]? {
        guard query.utf8.count <= 4_096 else { return nil }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard terms.count <= 16 else { return nil }
        return terms
    }

    static func matchesSearch(query: String, terms: [String], names: [String], displayID: String?) -> Bool {
        let fields = names + [displayID].compactMap { $0 }
        if fields.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        return terms.allSatisfy { term in
            names.contains { containsSearchWord(term, in: $0, identifier: false) }
                || displayID.map { containsSearchWord(term, in: $0, identifier: true) } == true
        }
    }

    private static func containsSearchWord(_ term: String, in text: String, identifier: Bool) -> Bool {
        guard let first = term.first, first.isLetter || first.isNumber else {
            return text.localizedCaseInsensitiveContains(term)
        }
        var start = text.startIndex
        while start < text.endIndex,
              let range = text.range(of: term, options: .caseInsensitive, range: start..<text.endIndex) {
            let index = range.lowerBound
            if index == text.startIndex { return true }
            let previousIndex = text.index(before: index)
            let previous = text[previousIndex], current = text[index]
            if !previous.isLetter && !previous.isNumber { return true }
            if identifier {
                let next = text.index(after: index)
                if current.isNumber && previous.isLetter { return true }
                if current.isUppercase && previous.isLowercase { return true }
                if current.isUppercase && previous.isUppercase && next < text.endIndex && text[next].isLowercase { return true }
                if current.isLowercase && previous.isUppercase && previousIndex > text.startIndex
                    && text[text.index(before: previousIndex)].isUppercase { return true }
            }
            start = text.index(after: index)
        }
        return false
    }

    public let id: String
    public let name: String
    public var displayID: String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.@+"))
        return id.utf8.count <= 512 && id.unicodeScalars.allSatisfy(allowed.contains) ? id : nil
    }
}

public enum LiveTVCacheError: Error, Equatable, Sendable {
    case unavailable, invalidRecord, tooLarge, invalidRange, authorizationScopeMismatch
}

public actor LiveTVIndexedCache: ApplicationStorageParticipant {
    public static let maximumWindowChannels = 200
    public static let maximumWindowPrograms = 20_000
    private let url: URL
    private let secureStore: any SecureStoring
    private let scope: String
    private let durableScope: String
    private let importedFilesURL: URL?
    private var connection: LiveTVCacheConnection?
    private let storageLifecycle: ApplicationStorageLifecycle
    private var encryptionKey: SymmetricKey?
    private var identityEncryptionKey: SymmetricKey?
    private var pendingPortableGuideChannelIDs: Set<String> = []
    private let catalogEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
    private var sealer: RepeatableSealer?
    private static let guideImportCacheKilobytes = 32_768
    private let catalogDecoder = JSONDecoder()
    private var portableRevision = UUID()
    private var portableRevisionState: PortableRevisionState?
    private var programTextRebuilds: [String: Task<Void, Error>] = [:]

    private struct PortableRevisionState: Equatable {
        let databaseChanges: [Double]
        let manifests: [String?]
        let importedFiles: [LiveTVSyncFileRevision?]
    }
    #if DEBUG
    private(set) var guideDocumentDecodesForTesting = 0
    private(set) var searchStationMatchesForTesting = 0
    private(set) var searchStationRowsMatchedForTesting = 0
    var guideSQLWorkForTesting: GuideSQLWorkForTesting {
        connection?.guideSQLWorkForTesting ?? .init()
    }

    struct GuideSQLWorkForTesting: Sendable {
        var documentSelects = 0
        var documentBytesCopied = 0
        var lastDocumentBytesCopied = 0
        var programmeSelects = 0
    }

    private var beforeMemoProgrammeSnapshotForTesting: (@Sendable () throws -> Void)?

    func setBeforeMemoProgrammeSnapshotForTesting(_ body: @escaping @Sendable () throws -> Void) {
        beforeMemoProgrammeSnapshotForTesting = body
    }

    private var guideImportProgressForTesting: (@Sendable (Int) throws -> Void)?

    func setGuideImportProgressForTesting(_ observer: (@Sendable (Int) throws -> Void)?) {
        guideImportProgressForTesting = observer
    }
    #endif

    private struct GuideSettings: Codable, Equatable {
        let version: Int
        let provider: String?
        let lookbackDays: Int
        let lookaheadDays: Int
        let mappingsDigest: String
        let preferredLanguage: String?
    }

    private struct GuideMemoKey: Equatable {
        let sourceID: String
        let binding: String?
        let connectionID: UUID
        let dataVersion: Double
    }

    private struct GuideMemo {
        let key: GuideMemoKey
        let document: GuideDocument
        var spellings: [String: [String]]?
        var stations: LiveTVGuideStationIndex?
        var searchChannels: [String: [LiveTVChannel]]?
        var searchChannelsKey: String?
    }

    private var openedGuides: [String: GuideMemo] = [:]
    private static let maximumOpenedGuides = 4

    private struct StationIndexKey: Hashable {
        let sourceID: String
        let trustsGuideIDs: Bool
    }

    private struct PreparedStationIndex: Sendable {
        let generation: UUID
        let spellings: [String: [String]]
        let stations: LiveTVGuideStationIndex?
        let fallback: LiveTVGuideMatcher.PreparedFallbackIndex?
    }

    private struct StationIndexBuild {
        let id: UUID
        let generation: UUID
        let task: Task<PreparedStationIndex, Never>
        var waiters: [UUID: CheckedContinuation<PreparedStationIndex, any Error>] = [:]
    }

    private var preparedStationIndexes: [StationIndexKey: PreparedStationIndex] = [:]
    private var stationIndexBuilds: [StationIndexKey: StationIndexBuild] = [:]

    private struct SearchStations {
        let binding: String?
        let generation: UUID
        let channelsKey: String
        let stations: [String: [LiveTVChannel]]
        var byChannel: [String: [String]]? = nil
    }

    private struct StoredSearchStations: Codable {
        let generation: UUID
        let channelsKey: String
        let stations: [String: [String]]
        var byChannel: [String: [String]]? = nil
    }

    private func storedSearchStationsByChannel(sourceID: String, binding: String?, generation: UUID) -> [String: [String]]? {
        guard let data = try? Data(contentsOf: searchStationsURL(sourceID: sourceID)),
              let stored = try? open(data, as: StoredSearchStations.self, binding: binding),
              stored.generation == generation else { return nil }
        return stored.byChannel
    }

    private func searchStationsURL(sourceID: String) -> URL {
        url.deletingPathExtension().appendingPathExtension("search-stations")
            .appendingPathComponent(LiveTVIdentityDigest.hex(SHA256.hash(data: Data(sourceID.utf8))))
    }

    private func storedSearchStations(
        sourceID: String, binding: String?, generation: UUID, channelsKey: String, channels: [LiveTVChannel]
    ) -> SearchStations? {
        let file = searchStationsURL(sourceID: sourceID)
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let stored = try? open(data, as: StoredSearchStations.self, binding: binding),
              stored.generation == generation, stored.channelsKey == channelsKey else { return nil }
        let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var stations: [String: [LiveTVChannel]] = [:]
        stations.reserveCapacity(stored.stations.count)
        for (station, ids) in stored.stations {
            var readers: [LiveTVChannel] = []
            readers.reserveCapacity(ids.count)
            for id in ids {
                guard let channel = byID[id] else { return nil }
                readers.append(channel)
            }
            stations[station] = readers
        }
        return SearchStations(
            binding: binding, generation: generation, channelsKey: channelsKey, stations: stations, byChannel: stored.byChannel)
    }

    private func storeSearchStations(_ kept: SearchStations, sourceID: String) {
        let file = searchStationsURL(sourceID: sourceID)
        do {
            let stored = StoredSearchStations(
                generation: kept.generation, channelsKey: kept.channelsKey,
                stations: kept.stations.mapValues { $0.map(\.id) }, byChannel: kept.byChannel)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try seal(stored, binding: kept.binding).write(to: file, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func searchChannelsKey(_ channels: [LiveTVChannel], trustsGuideIDs: Bool) -> String {
        let lines = channels.map(searchChannelLine)
        let text = (trustsGuideIDs ? "t\u{1E}" : "f\u{1E}") + lines.sorted().joined(separator: "\u{1E}")
        return LiveTVIdentityDigest.hex(SHA256.hash(data: Data(text.utf8)))
    }
    private static func searchChannelLine(_ channel: LiveTVChannel) -> String {
        channel.id + "\u{1F}" + (channel.guideID ?? "\u{0}") + "\u{1F}" + (channel.guideName ?? "\u{0}") + "\u{1F}"
            + channel.name + "\u{1F}" + channel.category + "\u{1F}" + (channel.groups?.joined(separator: "\u{1D}") ?? "\u{0}")
            + "\u{1F}" + (channel.language ?? "\u{0}") + "\u{1F}" + (channel.country ?? "\u{0}")
    }
    private var searchStationMaps: [String: SearchStations] = [:]

    private func keepOpenedGuide(_ memo: GuideMemo?, sourceID: String) {
        if memo != nil, openedGuides[sourceID] == nil, openedGuides.count >= Self.maximumOpenedGuides {
            openedGuides.removeAll()
        }
        openedGuides[sourceID] = memo
    }

    private func keepPreparedStationIndex(_ prepared: PreparedStationIndex, key: StationIndexKey) {
        if preparedStationIndexes[key] == nil, preparedStationIndexes.count >= Self.maximumOpenedGuides * 2 {
            preparedStationIndexes.removeAll()
        }
        preparedStationIndexes[key] = prepared
    }

    private func forgetOpenedGuide(sourceID: String) {
        openedGuides.removeValue(forKey: sourceID)
        searchStationMaps.removeValue(forKey: sourceID)
    }

    private func forgetOpenedGuides() {
        openedGuides.removeAll()
        searchStationMaps.removeAll()
        preparedStationIndexes.removeAll()
        let builds = Array(stationIndexBuilds.values)
        stationIndexBuilds.removeAll()
        for build in builds {
            build.task.cancel()
            for waiter in build.waiters.values {
                waiter.resume(throwing: CancellationError())
            }
        }
    }

    private struct GuideDocument: Codable {
        let guide: LiveTVGuideImport?
        let settings: GuideSettings?
        var index: LiveTVGuideIndexState? = nil

        var reusableState: LiveTVGuideIndexState? {
            guard var state = index else { return nil }
            if let guide, guide.sourceProgramCount == nil, guide.programCount == 0 { return nil }
            if guide?.sourceProgramCount == 0, let checkedAt = state.cacheMetadata?.checkedAt {
                let retry = checkedAt.addingTimeInterval(XMLTVGuideCacheMetadata.emptyResultMaximumAge)
                state.expiresAt = min(state.expiresAt, retry)
                state.emptyFeedRetryAt = state.expiresAt
            }
            return state
        }
    }

    public init(
        url: URL, namespace: String, authorizationScope: String, secureStore: any SecureStoring,
        importedFilesURL: URL? = nil, storageLifecycle: ApplicationStorageLifecycle = .shared
    ) {
        self.url = url
        self.secureStore = secureStore
        self.storageLifecycle = storageLifecycle
        self.importedFilesURL = importedFilesURL
        self.scope = SHA256.hash(data: Data((namespace + "\u{1f}" + authorizationScope).utf8))
            .map { String(format: "%02x", $0) }.joined()
        self.durableScope = LiveTVIdentityDigest.hex(SHA256.hash(data: Data(namespace.utf8)))
        storageLifecycle.register(self)
    }

    private init(sharingFileWith other: LiveTVIndexedCache) {
        url = other.url
        secureStore = other.secureStore
        storageLifecycle = other.storageLifecycle
        importedFilesURL = other.importedFilesURL
        scope = other.scope
        durableScope = other.durableScope
        storageLifecycle.register(self)
    }

    public func prepareForSuspension() {
        guard !storageLifecycle.isActive else { return }
        do {
            try connection?.close()
            connection = nil
            forgetOpenedGuides()
            portableRevisionState = nil
            portableRevision = UUID()
        } catch {
            PlozzLog.app.error("Live TV catalogue suspension close failed")
        }
    }

    public static func defaultURL(namespace: String, authorizationScope: String) throws -> URL {
        let root = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let scope = SHA256.hash(data: Data((namespace + "\u{1f}" + authorizationScope).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent("LiveTV", isDirectory: true).appendingPathComponent(scope + ".sqlite")
    }

    public func importPlaylistFile(
        at fileURL: URL, id: UUID, baseURL: URL? = nil
    ) throws -> LiveTVPlaylistImport {
        guard fileURL.isFileURL else { throw LiveTVSourceImportError.invalidPlaylist }
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }
        guard try fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LiveTVSourceImportError.invalidPlaylist
        }
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        return try LiveTVImportedPlaylistArchive.write(
            to: importedPlaylistURL(id), key: importedFileKey(),
            context: durableScope + ":" + id.uuidString.lowercased(), baseURL: baseURL
        ) { try handle.read(upToCount: LiveTVImportedPlaylistArchive.chunkBytes) }
    }

    public func storeImportedPlaylist(
        data: Data, id: UUID, baseURL: URL? = nil
    ) throws -> LiveTVPlaylistImport {
        var offset = 0
        return try LiveTVImportedPlaylistArchive.write(
            to: importedPlaylistURL(id), key: importedFileKey(),
            context: durableScope + ":" + id.uuidString.lowercased(), baseURL: baseURL
        ) {
            guard offset < data.count else { return nil }
            let end = min(data.count, offset + LiveTVImportedPlaylistArchive.chunkBytes)
            defer { offset = end }
            return data.subdata(in: offset..<end)
        }
    }

    public func importedPlaylist(id: UUID) throws -> LiveTVPlaylistImport {
        var parser: LiveTVPlaylistParser.Stream?
        try LiveTVImportedPlaylistArchive.read(
            from: importedPlaylistURL(id), key: importedFileKey(),
            context: durableScope + ":" + id.uuidString.lowercased()
        ) { data, baseURL in
            if parser == nil { parser = LiveTVPlaylistParser(baseURL: baseURL).makeStream() }
            try parser?.append(data)
        }
        guard var parser else { throw LiveTVSourceImportError.invalidPlaylist }
        return try parser.finish()
    }

    public func removeImportedPlaylist(id: UUID) throws {
        let url = try importedPlaylistURL(id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    public func exportImportedPlaylist(id: UUID) throws -> LiveTVImportedPlaylistTransfer {
        var chunks: [Data] = []
        var baseURL: URL?
        try LiveTVImportedPlaylistArchive.read(
            from: importedPlaylistURL(id), key: importedFileKey(),
            context: durableScope + ":" + id.uuidString.lowercased()
        ) { data, base in
            baseURL = base
            for offset in stride(from: 0, to: data.count, by: LiveTVImportedPlaylistArchive.chunkBytes) {
                chunks.append(data.subdata(in: offset..<min(data.count, offset + LiveTVImportedPlaylistArchive.chunkBytes)))
            }
        }
        return try LiveTVImportedPlaylistTransfer(chunks: chunks, baseURL: baseURL)
    }

    public func hasImportedPlaylist(id: UUID) throws -> Bool {
        FileManager.default.fileExists(atPath: try importedPlaylistURL(id).path)
    }

    public func restoreSyncedImportedPlaylist(_ transfer: LiveTVImportedPlaylistTransfer, id: UUID) throws {
        let destination = try importedPlaylistURL(id)
        if FileManager.default.fileExists(atPath: destination.path) {
            let existing = try exportImportedPlaylist(id: id)
            guard existing.digest == transfer.digest, existing.baseURL == transfer.baseURL else {
                throw LiveTVCacheError.invalidRecord
            }
            return
        }
        var index = 0
        _ = try LiveTVImportedPlaylistArchive.write(
            to: destination, key: importedFileKey(),
            context: durableScope + ":" + id.uuidString.lowercased(), baseURL: transfer.baseURL
        ) {
            guard index < transfer.chunks.count else { return nil }
            defer { index += 1 }
            return transfer.chunks[index]
        }
    }

    private func importedPlaylistURL(_ id: UUID, createDirectory: Bool = true) throws -> URL {
        let base: URL
        if let importedFilesURL {
            base = importedFilesURL
        } else {
            base = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: createDirectory
            ).appendingPathComponent("LiveTVImports", isDirectory: true)
        }
        var directory = base.appendingPathComponent(durableScope, isDirectory: true)
        if createDirectory {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try directory.setResourceValues(resourceValues)
        }
        return directory.appendingPathComponent(id.uuidString.lowercased() + ".sealed")
    }

    private func importedFileKey() throws -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: try identityKey(), salt: Data(durableScope.utf8),
            info: Data("imported-playlist-file".utf8), outputByteCount: 32
        )
    }

    private func boundedFileDigest(_ url: URL, maximumBytes: Int) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        var count = 0
        while let next = try handle.read(upToCount: min(65_536, maximumBytes - count + 1)),
              !next.isEmpty {
            try Task.checkCancellation()
            count += next.count
            guard count <= maximumBytes else { throw LiveTVSourceImportError.responseTooLarge }
            digest.update(data: next)
        }
        return LiveTVIdentityDigest.hex(digest.finalize())
    }

    func identityReviews(
        for playlist: LiveTVPlaylistImport, sourceID: String
    ) throws -> [LiveTVIdentityReview] {
        let records: [LiveTVChannelIdentityRecord] = try readPartitioned("identity." + sourceID)
        guard Set(records.map(\.id)).count == records.count else { throw LiveTVCacheError.invalidRecord }
        let currentIDs = Set(playlist.channels.map(\.id))
        let historical = records.filter { !currentIDs.contains($0.id) }
        let nativeCandidates = Dictionary(grouping: historical.compactMap { record in
            record.nativeKey.map { ($0, record.id) }
        }, by: \.0)
        let endpointCandidates = Dictionary(grouping: historical.compactMap { record in
            record.endpointKey.map { ($0, record.id) }
        }, by: \.0)
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return playlist.channels.compactMap { channel in
            guard let record = byID[channel.id], record.requiresReview == true else { return nil }
            let native = record.nativeKey.flatMap { nativeCandidates[$0] } ?? []
            let endpoint = record.endpointKey.flatMap { endpointCandidates[$0] } ?? []
            let candidates = Set((Array(native.prefix(32)) + Array(endpoint.prefix(32))).map(\.1))
            return LiveTVIdentityReview(
                channelID: channel.id, name: channel.name, candidateIDs: Array(candidates.sorted().prefix(32))
            )
        }
    }

    func existingChannelIDs(_ playlist: LiveTVPlaylistImport, sourceID: String) throws -> [String: String] {
        var records: [LiveTVChannelIdentityRecord] = try readPartitioned("identity." + sourceID)
        return try LiveTVChannelIdentity(key: identityKey()).reconcile(
            playlist, sourceID: sourceID, records: &records, createsIdentities: false
        ).migratedIDs
    }

    public func reconcile(
        _ playlist: LiveTVPlaylistImport, sourceID: String
    ) throws -> LiveTVIdentityResolution {
        var records: [LiveTVChannelIdentityRecord] = try readPartitioned("identity." + sourceID)
        let identity = LiveTVChannelIdentity(key: try identityKey())
        let hints: [PortableIdentityRecord] = try readPartitioned("portable-identities")
        let nativeHints = hints.filter { $0.hint.sourceID == sourceID }.compactMap { record -> (String, String)? in
            LiveTVChannelIdentity.nativeEvidence(for: record.hint.nativeID).map {
                (identity.fingerprint($0), record.channelID)
            }
        }
        let preferred = Dictionary(grouping: nativeHints, by: \.0).mapValues { $0.map(\.1) }
        let result = try identity.reconcile(
            playlist, sourceID: sourceID, records: &records, preferredIDsByNativeKey: preferred
        )
        guard records.count <= LiveTVPlaylistParser.maximumEntries else { throw LiveTVCacheError.tooLarge }
        try writePartitioned(records, name: "identity." + sourceID)
        var mappings = try mappingOverrides()
        let originalMappings = mappings
        for (old, new) in result.migratedIDs.sorted(by: { $0.key < $1.key }) where old != new {
            if let value = mappings[old] {
                if mappings[new] == nil { mappings[new] = value }
                mappings[old] = nil
            }
        }
        if mappings != originalMappings {
            try writeMappings(mappings)
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidChange, object: nil)
        }
        return result
    }

    public func confirmIdentity(
        sourceID: String, channelID: String, previousChannelID: String
    ) throws {
        var records: [LiveTVChannelIdentityRecord] = try readPartitioned("identity." + sourceID)
        guard channelID != previousChannelID,
              let current = records.first(where: { $0.id == channelID }),
              let previous = records.first(where: { $0.id == previousChannelID }) else {
            throw LiveTVCacheError.invalidRecord
        }

        records.removeAll { $0.id == channelID || $0.id == previousChannelID }
        records.append(LiveTVChannelIdentityRecord(
            id: previousChannelID, nativeKey: current.nativeKey, exactLocatorKey: current.exactLocatorKey,
            endpointKey: current.endpointKey, variantKey: current.variantKey,
            originalLegacyID: previous.originalLegacyID,
            legacyIDs: previous.legacyIDs.union(current.legacyIDs).union([channelID])
        ))
        try writePartitioned(records, name: "identity." + sourceID)
        NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidChange, object: nil)
    }

    public func discoveredGuideSourceID(sourceID: String, url: URL) throws -> String {
        var records: [DiscoveredGuideRecord] = try readPartitioned("discovered." + sourceID)
        let identity = LiveTVChannelIdentity(key: try identityKey())
        let fingerprint = identity.fingerprint(url.absoluteString)
        let stableFingerprint = try discoveredGuideStableFingerprint(url: url, identity: identity)
        if let existing = records.first(where: {
            $0.fingerprint == fingerprint || $0.stableFingerprint == stableFingerprint
        }) { return existing.id }
        guard records.count < 256 else { throw LiveTVCacheError.tooLarge }
        let id = "guide-" + UUID().uuidString.lowercased()
        records.append(DiscoveredGuideRecord(id: id, fingerprint: fingerprint, stableFingerprint: stableFingerprint))
        try writePartitioned(records, name: "discovered." + sourceID)
        return id
    }

    private func discoveredGuideStableFingerprint(url: URL, identity: LiveTVChannelIdentity) throws -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            throw LiveTVCacheError.invalidRecord
        }
        let credentials: Set<String> = [
            "token", "access_token", "auth", "authorization", "expires", "expiry", "exp",
            "signature", "sig", "policy", "key-pair-id", "hdnts", "hdnea", "jwt"
        ]
        let query = components.queryItems?.filter { !credentials.contains($0.name.lowercased()) }
            .sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
        components.queryItems = query?.isEmpty == true ? nil : query
        components.fragment = nil
        guard let stableURL = components.url else { throw LiveTVCacheError.invalidRecord }
        return identity.fingerprint(stableURL.absoluteString)
    }

    public func applyPortableIdentityHints(_ changes: [String: LiveTVPortableChannelIdentityHint?]) throws {
        let records: [PortableIdentityRecord] = try readPartitioned("portable-identities")
        var hints = Dictionary(uniqueKeysWithValues: records.map { ($0.channelID, $0.hint) })
        let originalHints = hints
        for (channelID, hint) in changes {
            guard channelID.hasPrefix("channel-") else { continue }
            guard UUID(uuidString: String(channelID.dropFirst("channel-".count))) != nil,
                  hint?.isSafe ?? true,
                  hint.map({ LiveTVChannelIdentity.nativeEvidence(for: $0.nativeID) != nil }) ?? true else {
                throw LiveTVCacheError.invalidRecord
            }
            hints[channelID] = hint
        }
        guard hints.count <= 100_000 else { throw LiveTVCacheError.tooLarge }
        guard hints != originalHints else { return }
        try writePartitioned(hints.sorted(by: { $0.key < $1.key }).map {
            PortableIdentityRecord(channelID: $0.key, hint: $0.value)
        }, name: "portable-identities")
    }

    @discardableResult
    public func applyPortableGuideMappings(
        _ changes: [String: LiveTVPortableGuideMapping?],
        configuration: LiveTVSourcesConfiguration = .empty
    ) throws -> Set<String> {
        guard !changes.isEmpty else { return [] }
        let catalog = try portableGuideCatalog(configuration: configuration)
        var mappings = try mappingOverrides()
        let originalMappings = mappings
        var resolved: Set<String> = []
        for (channelID, mapping) in changes {
            try Task.checkCancellation()
            guard channelID.hasPrefix("channel-"),
                  UUID(uuidString: String(channelID.dropFirst("channel-".count))) != nil else { continue }
            guard let mapping else {
                mappings[channelID] = nil
                resolved.insert(channelID)
                continue
            }
            guard mapping.isSafe, mapping.hasBoundSourceIdentity,
                  let owner = catalog[channelID], owner.count == 1 else { continue }
            let candidates = owner[0].guides.filter { $0.portableID == mapping.guideSourceID }
            guard candidates.count == 1,
                  candidates[0].stationIDs.contains(mapping.guideChannelID) else { continue }
            let value = LiveTVGuideMappingOverride(
                guideSourceID: candidates[0].localID, guideChannelID: mapping.guideChannelID
            )
            try validateMapping(value, channelID: channelID)
            mappings[channelID] = value
            resolved.insert(channelID)
        }
        if mappings != originalMappings { try writeMappings(mappings) }
        for (channelID, mapping) in changes {
            if !resolved.contains(channelID), mapping?.hasBoundSourceIdentity == true, mapping?.isSafe == true {
                pendingPortableGuideChannelIDs.insert(channelID)
            } else {
                pendingPortableGuideChannelIDs.remove(channelID)
            }
        }
        return resolved
    }

    struct PortableGuideCandidate {
        let localID: String
        let portableID: String
        let stationIDs: Set<String>
    }

    struct PortableGuideOwner {
        let guides: [PortableGuideCandidate]
    }

    func portableGuideCatalog(
        configuration: LiveTVSourcesConfiguration
    ) throws -> [String: [PortableGuideOwner]] {
        try configuration.validate()
        var result: [String: [PortableGuideOwner]] = [:]
        for source in configuration.playlists where source.isEnabled {
            try Task.checkCancellation()
            guard let playlist = try playlist(source: source) else { continue }
            var guides = LiveTVConfiguredSources.guides(for: source)
            let records: [DiscoveredGuideRecord] = try readPartitioned("discovered." + source.id)
            let identity = LiveTVChannelIdentity(key: try identityKey())
            var seen = Set<URL>()
            for url in playlist.declaredGuideURLs where seen.insert(url).inserted {
                guard guides.count < 32,
                      !source.guideURLs.contains(where: { LiveTVPlaylistSource.guideURLsShareIdentity($0, url) }),
                      LiveTVPlaylistSource.isSupportedURL(url) else { continue }
                let exact = identity.fingerprint(url.absoluteString)
                let stable = try discoveredGuideStableFingerprint(url: url, identity: identity)
                for record in records where record.fingerprint == exact || record.stableFingerprint == stable {
                    guides.append(.init(
                        id: record.id, name: source.name, url: url, provider: LiveTVGuideSource.provider(for: url)
                    ))
                }
            }
            let db = try database()
            let candidates = try guides.compactMap { guide -> PortableGuideCandidate? in
                let binding = try sourceBinding(kind: "guide", sourceID: guide.id, url: guide.url)
                guard let binding,
                      try storedSourceBinding(kind: "guide", sourceID: guide.id, database: db) == binding,
                      let row = try db.rows(
                        LiveTVCacheConnection.guideDocumentSelect, [.text(guide.id)]
                      ).first else { return nil }
                let document = try openGuideDocument(row.blob(0), binding: binding)
                guard let summary = document.guide else { return nil }
                return PortableGuideCandidate(
                    localID: guide.id,
                    portableID: LiveTVPortableGuideMapping.boundSourceID(playlist: source, guideURL: guide.url),
                    stationIDs: Set(summary.guideChannels.keys)
                )
            }
            let owner = PortableGuideOwner(guides: candidates)
            for channel in playlist.channels {
                result[channel.id, default: []].append(owner)
            }
        }
        return result
    }

    public func storePlaylist(
        _ playlist: LiveTVPlaylistImport, source: LiveTVPlaylistSource, now: Date
    ) throws {
        try source.validate()
        try storePlaylist(playlist, sourceID: source.id, now: now, sourceURL: source.playlistURL)
    }

    public func storePlaylist(
        _ playlist: LiveTVPlaylistImport, sourceID: String, now: Date, sourceURL: URL? = nil
    ) throws {
        let db = try database()
        let binding = try sourceBinding(kind: "playlist", sourceID: sourceID, url: sourceURL)
        try db.transaction {
            if !playlist.permitsPersistence,
               let previous = try storedSourceBinding(kind: "playlist", sourceID: sourceID, database: db),
               previous != binding { return }
            try db.execute("DELETE FROM channels WHERE source = ?", [.text(sourceID)])
            if !playlist.permitsPersistence {
                try db.execute("DELETE FROM documents WHERE kind='playlist' AND source=?", [.text(sourceID)])
                try writeSourceBinding(nil, kind: "playlist", sourceID: sourceID, database: db)
                return
            }
            for (ordinal, channel) in playlist.channels.enumerated() {
                if ordinal.isMultiple(of: 128) { try Task.checkCancellation() }
                let saved = SavedPlaylistChannel(channel: channel, replay: playlist.replayTemplates[channel.id])
                try db.execute(
                    "INSERT INTO channels(source,id,ordinal,payload) VALUES(?,?,?,?)",
                    [.text(sourceID), .text(channel.id), .integer(ordinal), .blob(try seal(saved, binding: binding))]
                )
            }
            guard let totals = try db.rows("SELECT count(*),coalesce(sum(length(payload)),0) FROM channels").first,
                  try totals.real(0) <= Double(LiveTVPlaylistParser.maximumEntries),
                  try totals.real(1) <= 128 * 1_024 * 1_024 else {
                throw LiveTVCacheError.tooLarge
            }
            let metadata = LiveTVPlaylistImport(
                channels: [], entryCount: playlist.entryCount, skippedEntryCount: playlist.skippedEntryCount,
                declaredGuideURLs: playlist.declaredGuideURLs, originURL: playlist.originURL
            )
            try db.execute(
                "INSERT OR REPLACE INTO documents(kind,source,payload,generation,refreshed) VALUES('playlist',?,?,?,?)",
                [.text(sourceID), .blob(try seal(metadata, binding: binding)), .text(UUID().uuidString), .real(now.timeIntervalSince1970)]
            )
            try writeSourceBinding(binding, kind: "playlist", sourceID: sourceID, database: db)
        }
        if playlist.permitsPersistence,
           playlist.channels.contains(where: { pendingPortableGuideChannelIDs.contains($0.id) }) {
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidChange, object: nil)
        }
    }

    public func playlist(source: LiveTVPlaylistSource) throws -> LiveTVPlaylistImport? {
        try source.validate()
        guard source.isEnabled else { return nil }
        return try playlist(sourceID: source.id, sourceURL: source.playlistURL)
    }

    func playlist(sourceID: String, sourceURL: URL? = nil) throws -> LiveTVPlaylistImport? {
        let db = try database()
        let binding = try sourceBinding(kind: "playlist", sourceID: sourceID, url: sourceURL)
        guard try storedSourceBinding(kind: "playlist", sourceID: sourceID, database: db) == binding else { return nil }
        guard let payload = try db.rows(
            "SELECT payload FROM documents WHERE kind='playlist' AND source=?", [.text(sourceID)]
        ).first?.blob(0) else { return nil }
        let metadata = try open(payload, as: LiveTVPlaylistImport.self, binding: binding)
        var templates: [String: M3UReplayTemplate] = [:]
        let channels = try db.rows(
            "SELECT payload FROM channels WHERE source=? ORDER BY ordinal LIMIT ?",
            [.text(sourceID), .integer(LiveTVPlaylistParser.maximumEntries)]
        ).map {
            let saved = try open($0.blob(0), as: SavedPlaylistChannel.self, binding: binding)
            if let template = saved.replay { templates[saved.channel.id] = template }
            return saved.channel
        }
        var result = LiveTVPlaylistImport(
            channels: channels, entryCount: metadata.entryCount, skippedEntryCount: metadata.skippedEntryCount,
            declaredGuideURLs: metadata.declaredGuideURLs, originURL: metadata.originURL
        )
        result.replayTemplates = templates
        return result
    }

    private struct SavedPlaylistChannel: Codable {
        let channel: LiveTVChannel
        let replay: M3UReplayTemplate?
        private enum Keys: String, CodingKey { case replay }
        init(channel: LiveTVChannel, replay: M3UReplayTemplate?) {
            self.channel = channel
            self.replay = replay
        }
        init(from decoder: any Decoder) throws {
            channel = try LiveTVChannel(from: decoder)
            replay = try decoder.container(keyedBy: Keys.self).decodeIfPresent(M3UReplayTemplate.self, forKey: .replay)
        }
        func encode(to encoder: any Encoder) throws {
            try channel.encode(to: encoder)
            var values = encoder.container(keyedBy: Keys.self)
            try values.encodeIfPresent(replay, forKey: .replay)
        }
    }

    public func guide(
        sourceID: String, sourceURL: URL? = nil, provider: LiveTVGuideProvider? = nil,
        lookbackDays: Int = 1, lookaheadDays: Int = 7,
        preferredLanguage: String? = LanguageMatch.deviceLanguageCode
    ) throws -> LiveTVGuideImport? {
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        guard try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding else { return nil }
        guard let data = try db.rows(
            LiveTVCacheConnection.guideDocumentSelect, [.text(sourceID)]
        ).first?.blob(0) else { return nil }
        let document = try openGuideDocument(data, binding: binding)
        let overrides = try mappingOverrides().filter { $0.value.guideSourceID == sourceID }
            .mapValues(\.guideChannelID)
        let settings = try guideSettings(
            provider: provider, lookbackDays: lookbackDays, lookaheadDays: lookaheadDays,
            overrides: overrides, preferredLanguage: preferredLanguage
        )
        guard document.settings == settings else { return nil }
        return document.guide
    }

    public func removeDownloadedGuide(sourceID: String, sourceURL: URL? = nil) throws {
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        try db.checkFileIdentity()
        try db.transaction {
            try db.checkFileIdentity()
            guard try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding else { return }
            try db.execute("DELETE FROM program_search WHERE source=?", [.text(sourceID)])
            try db.execute("DROP TABLE IF EXISTS \(Self.programTextTable(sourceID))")
            try db.execute("DELETE FROM programs WHERE source=?", [.text(sourceID)])
            try db.execute("DELETE FROM guide_channels WHERE source=?", [.text(sourceID)])
            try db.execute("DELETE FROM documents WHERE kind='guide' AND source=?", [.text(sourceID)])
            try writeSourceBinding(nil, kind: "guide", sourceID: sourceID, database: db)
            try db.checkFileIdentity()
        }
        forgetOpenedGuides()
        try? FileManager.default.removeItem(at: searchStationsURL(sourceID: sourceID))
    }

    public func importGuide(
        data: Data, sourceID: String, channels: [LiveTVChannel],
        provider: LiveTVGuideProvider?, now: Date,
        lookbackDays: Int = 1, lookaheadDays: Int = 7, sourceURL: URL? = nil,
        preferredLanguage: String? = LanguageMatch.deviceLanguageCode,
        indexState: LiveTVGuideIndexState? = nil
    ) throws -> LiveTVGuideImport {
        func save(inPlace: Bool) throws -> LiveTVGuideImport {
            try saveGuide(
                data: data, sourceID: sourceID, channels: channels, provider: provider, now: now,
                lookbackDays: lookbackDays, lookaheadDays: lookaheadDays, sourceURL: sourceURL,
                preferredLanguage: preferredLanguage, indexState: indexState, allowsUpdateInPlace: inPlace
            )
        }
        do { return try save(inPlace: true) }
        catch is UnreadableSavedProgram {
            PlozzLog.networking.error("Saved guide has an unreadable programme; replacing the guide")
            return try save(inPlace: false)
        }
    }

    nonisolated func importGuideWhileReading(
        data: Data, sourceID: String, channels: [LiveTVChannel],
        provider: LiveTVGuideProvider?, now: Date, sourceURL: URL, preferredLanguage: String?,
        indexState: LiveTVGuideIndexState
    ) async throws -> LiveTVGuideImport {
        let writer = LiveTVIndexedCache(sharingFileWith: self)
        #if DEBUG
        await writer.setGuideImportProgressForTesting(await guideImportProgressForTesting)
        #endif
        let result = try await writer.importGuide(
            data: data, sourceID: sourceID, channels: channels, provider: provider, now: now,
            sourceURL: sourceURL, preferredLanguage: preferredLanguage, indexState: indexState
        )
        await guideWasImported(sourceID: sourceID, channels: channels)
        return result
    }

    private func guideWasImported(sourceID: String, channels: [LiveTVChannel]) {
        forgetOpenedGuide(sourceID: sourceID)
        if channels.contains(where: { pendingPortableGuideChannelIDs.contains($0.id) }) {
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidChange, object: nil)
        }
    }

    private struct UnreadableSavedProgram: Error {}

    private func saveGuide(
        data: Data, sourceID: String, channels: [LiveTVChannel],
        provider: LiveTVGuideProvider?, now: Date, lookbackDays: Int, lookaheadDays: Int, sourceURL: URL?,
        preferredLanguage: String?, indexState: LiveTVGuideIndexState?, allowsUpdateInPlace: Bool
    ) throws -> LiveTVGuideImport {
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        let overrides = try mappingOverrides().filter { $0.value.guideSourceID == sourceID }
            .mapValues(\.guideChannelID)
        let settings = try guideSettings(
            provider: provider, lookbackDays: lookbackDays, lookaheadDays: lookaheadDays,
            overrides: overrides, preferredLanguage: preferredLanguage
        )
        var result: LiveTVGuideImport?
        var insertedProgramCount = 0
        var savedRows = Set<Int>()
        try db.checkFileIdentity()
        try db.execute("PRAGMA cache_size=-\(Self.guideImportCacheKilobytes)")
        defer {
            do { try db.execute("PRAGMA cache_size=-\(LiveTVCacheConnection.cacheKilobytes)") }
            catch { PlozzLog.networking.error("Guide cache size could not be restored") }
            db.reclaimJournal()
        }
        try db.transaction {
            try db.checkFileIdentity()
            let updatesInPlace = try allowsUpdateInPlace && canUpdateGuideInPlace(sourceID: sourceID, binding: binding, now: now, database: db)
            try db.execute("DELETE FROM program_search WHERE source=?", [.text(sourceID)])
            if !updatesInPlace { try db.execute("DELETE FROM programs WHERE source=?", [.text(sourceID)]) }
            try db.execute("DELETE FROM guide_channels WHERE source=?", [.text(sourceID)])
            let textTable = Self.programTextTable(sourceID)
            if !updatesInPlace {
                try db.execute("DROP TABLE IF EXISTS \(textTable)")
                try db.execute("CREATE VIRTUAL TABLE \(textTable) USING fts5(\(Self.programTextColumns))")
                try db.execute(
                    "INSERT OR REPLACE INTO meta(key,value) VALUES(?,?)",
                    [.text(textTable), .text(LiveTVProgramSearchText.version)]
                )
            }
            let textInsert = "INSERT INTO \(textTable)(rowid,name,details) VALUES(?,?,?)"
            result = try LiveTVXMLTVParser(
                provider: provider, preferredLanguage: preferredLanguage,
                isCancelled: { [storageLifecycle] in Task.isCancelled || !storageLifecycle.isActive }
            ).parseIndexed(
                data: data, channels: channels, now: now, overrides: overrides,
                lookbackDays: lookbackDays, lookaheadDays: lookaheadDays,
                indexGuideStations: indexState != nil
            ) { program in
                let payload = try self.seal(program, binding: binding)
                if updatesInPlace, let saved = try db.rows(
                    "SELECT rowid,payload FROM programs WHERE source=? AND id=?", [.text(sourceID), .text(program.id)]
                ).first {
                    let row = Int(try saved.real(0))
                    guard savedRows.insert(row).inserted else { return }
                    if try saved.blob(1) == payload {
                        insertedProgramCount += 1
                        return
                    }
                    try self.deleteProgram(row: row, payload: saved.blob(1), binding: binding, textTable: textTable, database: db)
                }
                try db.execute(
                    "INSERT OR IGNORE INTO programs(source,id,channel,start,end,payload) VALUES(?,?,?,?,?,?)",
                    [.text(sourceID), .text(program.id), .text(program.channelID),
                     .real(program.start.timeIntervalSince1970), .real(program.end.timeIntervalSince1970),
                     .blob(payload)]
                )
                if db.changes > 0 {
                    if updatesInPlace { savedRows.insert(db.lastInsertRowID) }
                    insertedProgramCount += 1
                    let text = LiveTVProgramSearchText(program)
                    try db.execute(textInsert, [.integer(db.lastInsertRowID), .text(text.name), .text(text.details)])
                    #if DEBUG
                    if insertedProgramCount.isMultiple(of: 1_000) {
                        try self.guideImportProgressForTesting?(insertedProgramCount)
                    }
                    #endif
                }
            }
            guard let parsed = result else { throw LiveTVCacheError.invalidRecord }
            ServerLiveTVGuideProgress.report?(.init(stage: .saving))
            if updatesInPlace {
                try deletePrograms(sourceID: sourceID, except: savedRows, binding: binding, textTable: textTable, database: db)
            }
            let totalPrograms = try db.rows("SELECT count(*) FROM programs").first?.real(0) ?? 0
            guard totalPrograms <= 5_000_000 else { throw LiveTVCacheError.tooLarge }
            let summary = LiveTVGuideImport(
                programs: [], matchedChannelCount: parsed.matchedChannelCount, guideChannelCount: parsed.guideChannelCount,
                programCount: insertedProgramCount, coverageStart: parsed.coverageStart, coverageEnd: parsed.coverageEnd,
                matches: parsed.matches, guideChannels: parsed.guideChannels, sourceProgramCount: parsed.sourceProgramCount,
                guideIcons: parsed.guideIcons, discontinuedGuideChannelIDs: parsed.discontinuedGuideChannelIDs,
                airingGuideChannelIDs: parsed.airingGuideChannelIDs
            )
            result = summary
            for (id, names) in summary.guideChannels where indexState == nil {
                let option = LiveTVGuideChannelOption(id: id, name: names.first ?? "Guide station")
                try db.execute(
                    "INSERT INTO guide_channels(source,id,name,display_id,payload) VALUES(?,?,?,?,?)",
                    [.text(sourceID), .text(LiveTVChannelIdentity(key: try key()).fingerprint(id)),
                     .text(names.joined(separator: "\n")), .text(option.displayID ?? ""), .blob(try seal(option, binding: binding))]
                )
            }
            try db.execute(
                "INSERT OR REPLACE INTO documents(kind,source,payload,generation,refreshed) VALUES('guide',?,?,?,?)",
                [.text(sourceID), .blob(try seal(GuideDocument(guide: summary, settings: settings, index: indexState), binding: binding)),
                 .text(UUID().uuidString), .real(now.timeIntervalSince1970)]
            )
            try writeSourceBinding(binding, kind: "guide", sourceID: sourceID, database: db)
            try db.checkFileIdentity()
        }
        forgetOpenedGuide(sourceID: sourceID)
        guard let result else { throw LiveTVCacheError.invalidRecord }
        if channels.contains(where: { pendingPortableGuideChannelIDs.contains($0.id) }) {
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidChange, object: nil)
        }
        return result
    }

    private static let maximumAgeUpdatedInPlace: TimeInterval = 4 * 86_400

    private func canUpdateGuideInPlace(
        sourceID: String, binding: String?, now: Date, database db: LiveTVCacheConnection
    ) throws -> Bool {
        let textTable = Self.programTextTable(sourceID)
        guard try Self.tableExists(textTable, database: db),
              try db.rows("SELECT value FROM meta WHERE key=?", [.text(textTable)]).first?.text(0)
                == LiveTVProgramSearchText.version,
              try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding,
              let refreshed = try db.rows(
                  "SELECT refreshed FROM documents WHERE kind='guide' AND source=?", [.text(sourceID)]
              ).first?.real(0),
              abs(now.timeIntervalSince1970 - refreshed) < Self.maximumAgeUpdatedInPlace,
              let sample = try db.rows(
                  "SELECT payload FROM programs WHERE source=? ORDER BY id LIMIT 1", [.text(sourceID)]
              ).first?.blob(0),
              let program = try? open(sample, as: LiveTVProgram.self, binding: binding) else { return false }
        return try seal(program, binding: binding) == sample
    }

    private func deletePrograms(
        sourceID: String, except kept: Set<Int>, binding: String?, textTable: String, database db: LiveTVCacheConnection
    ) throws {
        var after = ""
        while true {
            let page = try db.rows(
                "SELECT rowid,id FROM programs WHERE source=? AND id>? ORDER BY id LIMIT 2048", [.text(sourceID), .text(after)]
            )
            for entry in page {
                after = try entry.text(1)
                let row = Int(try entry.real(0))
                guard !kept.contains(row),
                      let payload = try db.rows("SELECT payload FROM programs WHERE rowid=?", [.integer(row)]).first?.blob(0)
                else { continue }
                try deleteProgram(row: row, payload: payload, binding: binding, textTable: textTable, database: db)
            }
            if page.count < 2048 { return }
        }
    }

    private func deleteProgram(
        row: Int, payload: Data, binding: String?, textTable: String, database db: LiveTVCacheConnection
    ) throws {
        guard let program = try? open(payload, as: LiveTVProgram.self, binding: binding) else {
            throw UnreadableSavedProgram()
        }
        let text = LiveTVProgramSearchText(program)
        try db.execute(
            "INSERT INTO \(textTable)(\(textTable),rowid,name,details) VALUES('delete',?,?,?)",
            [.integer(row), .text(text.name), .text(text.details)]
        )
        try db.execute("DELETE FROM programs WHERE rowid=?", [.integer(row)])
    }

    #if DEBUG
    func takeBytesWrittenForTesting() throws -> Int { try database().takeBytesWrittenForTesting() }
    #endif

    func guideIndexState(sourceID: String, sourceURL: URL) throws -> LiveTVGuideIndexState? {
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        try db.checkFileIdentity()
        let key = try guideMemoKey(sourceID: sourceID, binding: binding, database: db)
        if let openedGuide = openedGuides[sourceID], openedGuide.key == key {
            try db.checkFileIdentity()
            return openedGuide.document.reusableState
        }
        return try readGuideSnapshot(key: key, database: db) { $0?.document.reusableState }
    }

    private func guideMemoKey(
        sourceID: String, binding: String?, database db: LiveTVCacheConnection
    ) throws -> GuideMemoKey {
        try Task.checkCancellation()
        return try GuideMemoKey(sourceID: sourceID, binding: binding, connectionID: db.id, dataVersion: db.dataVersion())
    }

    private func readGuideDocument(
        sourceID: String, binding: String?, database db: LiveTVCacheConnection
    ) throws -> GuideDocument? {
        guard try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding,
              let row = try db.rows(LiveTVCacheConnection.guideDocumentSelect, [.text(sourceID)]).first else {
            return nil
        }
        return try openGuideDocument(row.blob(0), binding: binding)
    }

    private func readGuideSnapshot<T>(
        key: GuideMemoKey, database db: LiveTVCacheConnection, _ body: (inout GuideMemo?) throws -> T
    ) throws -> T {
        keepOpenedGuide(nil, sourceID: key.sourceID)
        var candidate: GuideMemo?
        let result = try db.readTransaction {
            if let document = try readGuideDocument(sourceID: key.sourceID, binding: key.binding, database: db) {
                candidate = GuideMemo(key: key, document: document)
            }
            return try body(&candidate)
        }
        let version = try db.dataVersion()
        try db.checkFileIdentity()
        try Task.checkCancellation()
        if version == key.dataVersion { keepOpenedGuide(candidate, sourceID: key.sourceID) }
        return result
    }

    func revalidateGuideIndex(
        sourceID: String, sourceURL: URL, previous: LiveTVGuideIndexState, state: LiveTVGuideIndexState
    ) throws {
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        try db.checkFileIdentity()
        try db.transaction {
            try db.checkFileIdentity()
            // Validators can change within the same generation while the HTTP request
            // runs outside the transaction.
            guard var document = try readGuideDocument(sourceID: sourceID, binding: binding, database: db),
                  document.reusableState == previous else { throw LiveTVGuideIndexError.generationChanged }
            document.index?.expiresAt = state.expiresAt
            document.index?.cacheMetadata = state.cacheMetadata
            try db.execute(
                "UPDATE documents SET payload=?,refreshed=? WHERE kind='guide' AND source=?",
                [.blob(try seal(document, binding: binding)), .real(Date().timeIntervalSince1970), .text(sourceID)]
            )
            try db.checkFileIdentity()
        }
        forgetOpenedGuide(sourceID: sourceID)
    }

    func savedGuideStations(sourceID: String, sourceURL: URL) throws -> LiveTVGuideImport? {
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        try db.checkFileIdentity()
        let key = try guideMemoKey(sourceID: sourceID, binding: binding, database: db)
        if let openedGuide = openedGuides[sourceID], openedGuide.key == key {
            try db.checkFileIdentity()
            return openedGuide.document.guide
        }
        return try readGuideSnapshot(key: key, database: db) { $0?.document.guide }
    }

    func programmeStationIDs(sourceID: String) throws -> Set<String> {
        let rows = try database().rows("SELECT DISTINCT channel FROM programs WHERE source=?", [.text(sourceID)])
        return Set(try rows.map { try $0.text(0) })
    }

    func guideSnapshotRecords(
        sourceID: String, sourceURL: URL, range: DateInterval
    ) throws -> [LiveTVGuideSnapshot.GuideRecord]? {
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        return try db.readTransaction {
            guard let document = try readGuideDocument(sourceID: sourceID, binding: binding, database: db),
                  let guide = document.guide else { return nil }
            let clean = LiveTVGuideSnapshot.clean
            var records = guide.guideChannels.sorted { $0.key < $1.key }.map {
                LiveTVGuideSnapshot.GuideRecord(type: "channel", id: clean($0.key), displayNames: $0.value.map(clean))
            }
            var offset = 0
            while true {
                try Task.checkCancellation()
                let rows = try db.rows(
                    "SELECT payload FROM programs WHERE source=? AND start>=? AND start<? ORDER BY start,id LIMIT 2048 OFFSET ?",
                    [.text(sourceID), .real(range.start.timeIntervalSince1970), .real(range.end.timeIntervalSince1970),
                     .integer(offset)]
                )
                for row in rows {
                    let program = try open(row.blob(0), as: LiveTVProgram.self, binding: binding)
                    records.append(LiveTVGuideSnapshot.GuideRecord(
                        type: "programme", channel: clean(program.channelID), start: program.start, end: program.end,
                        title: clean(program.title), subTitle: program.subtitle.isEmpty ? nil : clean(program.subtitle),
                        categories: program.details?.categories.map(clean), episode: program.details?.episode.map(clean)))
                }
                if rows.count < 2048 { break }
                offset += rows.count
            }
            return records
        }
    }

    private func preparedStationIndex(
        sourceID: String, generation: UUID, trustsGuideIDs: Bool, guideChannels: [String: [String]]
    ) async throws -> PreparedStationIndex {
        try Task.checkCancellation()
        let key = StationIndexKey(sourceID: sourceID, trustsGuideIDs: trustsGuideIDs)
        if let cached = preparedStationIndexes[key], cached.generation == generation {
            return cached
        }
        let buildID: UUID
        if let existing = stationIndexBuilds[key], existing.generation == generation {
            buildID = existing.id
        } else {
            if let stale = stationIndexBuilds.removeValue(forKey: key) {
                stale.task.cancel()
                for waiter in stale.waiters.values {
                    waiter.resume(throwing: CancellationError())
                }
            }
            let id = UUID()
            let priority = Task.currentPriority
            let task = Task.detached(priority: priority) {
                if trustsGuideIDs {
                    return PreparedStationIndex(
                        generation: generation,
                        spellings: LiveTVGuideMatcher.spellings(of: guideChannels),
                        stations: LiveTVGuideStationIndex(guideChannels: guideChannels),
                        fallback: nil
                    )
                }
                let fallback = LiveTVGuideMatcher.PreparedFallbackIndex(guideChannels: guideChannels)
                return PreparedStationIndex(
                    generation: generation,
                    spellings: fallback.spellings,
                    stations: nil,
                    fallback: fallback
                )
            }
            stationIndexBuilds[key] = StationIndexBuild(id: id, generation: generation, task: task)
            buildID = id
            Task { [weak self] in
                let prepared = await task.value
                await self?.finishStationIndexBuild(id: id, key: key, prepared: prepared)
            }
        }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PreparedStationIndex, any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let cached = preparedStationIndexes[key], cached.generation == generation {
                    continuation.resume(returning: cached)
                } else if var build = stationIndexBuilds[key], build.id == buildID {
                    build.waiters[waiterID] = continuation
                    stationIndexBuilds[key] = build
                } else {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            Task { await self.cancelStationIndexWaiter(buildID: buildID, key: key, waiterID: waiterID) }
        }
    }

    private func finishStationIndexBuild(id: UUID, key: StationIndexKey, prepared: PreparedStationIndex) {
        guard let build = stationIndexBuilds[key], build.id == id else { return }
        stationIndexBuilds.removeValue(forKey: key)
        keepPreparedStationIndex(prepared, key: key)
        for waiter in build.waiters.values {
            waiter.resume(returning: prepared)
        }
    }

    private func cancelStationIndexWaiter(buildID: UUID, key: StationIndexKey, waiterID: UUID) {
        guard var build = stationIndexBuilds[key], build.id == buildID,
              let waiter = build.waiters.removeValue(forKey: waiterID) else { return }
        stationIndexBuilds[key] = build
        waiter.resume(throwing: CancellationError())
    }

    func indexedAccountPrograms(
        sourceID: String, sourceURL: URL, generation: UUID,
        channels: [LiveTVChannel], range: DateInterval, trustsGuideIDs: Bool = false,
        expectedState: LiveTVGuideIndexState? = nil,
        isEligible: (@Sendable (LiveTVGuideIndexState) -> Bool)? = nil
    ) async throws -> [LiveTVProgram] {
        guard channels.count <= 2_000, range.duration > 0, range.duration <= 172_800 else {
            throw LiveTVCacheError.invalidRange
        }
        var preparedStations: PreparedStationIndex?
        let stationKey = StationIndexKey(sourceID: sourceID, trustsGuideIDs: trustsGuideIDs)
        if !channels.isEmpty {
            if let cached = preparedStationIndexes[stationKey], cached.generation == generation {
                preparedStations = cached
            } else {
                let db = try database()
                let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
                try db.checkFileIdentity()
                let key = try guideMemoKey(sourceID: sourceID, binding: binding, database: db)
                let guideChannels: [String: [String]]?
                if let openedGuide = openedGuides[sourceID], openedGuide.key == key {
                    try db.checkFileIdentity()
                    guard let state = openedGuide.document.reusableState,
                          state.generation == generation, state.contains(range),
                          expectedState == nil || expectedState == state || expectedState == openedGuide.document.index,
                          isEligible?(state) != false else {
                        throw LiveTVGuideIndexError.generationChanged
                    }
                    guideChannels = openedGuide.document.guide?.guideChannels
                } else {
                    guideChannels = try readGuideSnapshot(key: key, database: db) { memo in
                        guard let document = memo?.document, let state = document.reusableState,
                              state.generation == generation, state.contains(range),
                              expectedState == nil || expectedState == state || expectedState == document.index,
                              isEligible?(state) != false else {
                            throw LiveTVGuideIndexError.generationChanged
                        }
                        return document.guide?.guideChannels
                    }
                }
                if let guideChannels {
                    preparedStations = try await preparedStationIndex(
                        sourceID: sourceID, generation: generation, trustsGuideIDs: trustsGuideIDs, guideChannels: guideChannels
                    )
                }
            }
        }
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        try db.checkFileIdentity()
        let key = try guideMemoKey(sourceID: sourceID, binding: binding, database: db)
        func read(_ memo: inout GuideMemo?) throws -> [LiveTVProgram] {
            guard let document = memo?.document, let state = document.reusableState,
                  state.generation == generation, state.contains(range), let guide = document.guide,
                  expectedState == nil || expectedState == state || expectedState == document.index,
                  isEligible?(state) != false else {
                throw LiveTVGuideIndexError.generationChanged
            }
            if channels.isEmpty { return [] }
            let spellings: [String: [String]]?
            let stations: LiveTVGuideStationIndex?
            let fallback: LiveTVGuideMatcher.PreparedFallbackIndex?
            if trustsGuideIDs {
                if let preparedStations, preparedStations.generation == generation {
                    spellings = preparedStations.spellings
                    stations = preparedStations.stations
                    memo?.spellings = spellings
                    memo?.stations = stations
                } else {
                    if memo?.spellings == nil {
                        memo?.spellings = LiveTVGuideMatcher.spellings(of: guide.guideChannels)
                    }
                    if memo?.stations == nil {
                        memo?.stations = LiveTVGuideStationIndex(guideChannels: guide.guideChannels)
                    }
                    spellings = memo?.spellings
                    stations = memo?.stations
                }
                fallback = nil
            } else {
                if let preparedStations, preparedStations.generation == generation {
                    spellings = preparedStations.spellings
                    fallback = preparedStations.fallback
                    memo?.spellings = spellings
                } else {
                    spellings = memo?.spellings
                    fallback = nil
                }
                stations = nil
            }
            let matches = LiveTVGuideMatcher(provider: LiveTVGuideSource.provider(for: sourceURL)).match(
                channels: channels, guideChannels: guide.guideChannels, trustsGuideIDs: trustsGuideIDs,
                spellings: spellings,
                stations: stations,
                fallback: fallback
            )
            var result: [LiveTVProgram] = []
            var textBytes = 0
            let reads = LiveTVGuideMatcher.stationReads(matches: matches, trustsGuideIDs: trustsGuideIDs)
            var served = Set<String>()
            for (guideID, channels) in reads {
                try Task.checkCancellation()
                let readers = channels.filter { !served.contains($0.id) }
                if readers.isEmpty { continue }
                var found = false
                var offset = 0
                while true {
                    let rows = try db.rows(
                        LiveTVCacheConnection.accountProgrammePageSelect,
                        [.text(sourceID), .text(guideID), .real(range.end.timeIntervalSince1970),
                         .real(range.start.timeIntervalSince1970), .integer(offset)]
                    )
                    for row in rows {
                        let program = try open(row.blob(0), as: LiveTVProgram.self, binding: binding)
                        found = true
                        for channel in readers {
                            textBytes += program.title.utf8.count + program.subtitle.utf8.count
                                + (program.details?.retainedTextBytes ?? 0)
                            guard result.count < LiveTVXMLTVParser.maximumRetainedPrograms,
                                  textBytes <= LiveTVXMLTVParser.maximumRetainedTextBytes else {
                                throw LiveTVSourceImportError.guideTooLarge
                            }
                            result.append(LiveTVProgram(
                                id: LiveTVXMLTVParser.stableProgramID(
                                    channelID: channel.id, guideChannelID: guideID, title: program.title,
                                    subtitle: program.subtitle, start: program.start, end: program.end
                                ),
                                channelID: channel.id, title: program.title, subtitle: program.subtitle,
                                start: program.start, end: program.end, details: program.details
                            ))
                        }
                    }
                    if rows.count < 512 { break }
                    offset += rows.count
                }
                if found, trustsGuideIDs { served.formUnion(readers.map(\.id)) }
            }
            return result.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        }

        return try readGuideMemo(key: key, database: db, read)
    }

    private func readGuideMemo<T>(
        key: GuideMemoKey, database db: LiveTVCacheConnection, _ read: (inout GuideMemo?) throws -> T
    ) throws -> T {
        if let memo = openedGuides[key.sourceID], memo.key == key {
            var candidate: GuideMemo? = memo
            #if DEBUG
            let beforeSnapshot = beforeMemoProgrammeSnapshotForTesting
            beforeMemoProgrammeSnapshotForTesting = nil
            try beforeSnapshot?()
            #endif
            let speculative = Result { try db.readTransaction { try read(&candidate) } }
            let version = try db.dataVersion()
            try db.checkFileIdentity()
            try Task.checkCancellation()
            if version == key.dataVersion {
                let result = try speculative.get()
                keepOpenedGuide(candidate, sourceID: key.sourceID)
                return result
            }
            let changedKey = GuideMemoKey(
                sourceID: key.sourceID, binding: key.binding, connectionID: db.id, dataVersion: version
            )
            return try readGuideSnapshot(key: changedKey, database: db, read)
        }
        return try readGuideSnapshot(key: key, database: db, read)
    }

    public func programs(
        sourceID: String, channelIDs: [String], range: DateInterval,
        limit: Int = LiveTVIndexedCache.maximumWindowPrograms, sourceURL: URL? = nil
    ) throws -> [LiveTVProgram] {
        guard !channelIDs.isEmpty else { return [] }
        guard channelIDs.count <= Self.maximumWindowChannels,
              range.duration > 0, range.duration <= 8 * 86_400,
              range.start.timeIntervalSince1970.isFinite, range.end.timeIntervalSince1970.isFinite
        else { throw LiveTVCacheError.invalidRange }
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        guard try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding else { return [] }
        let placeholders = Array(repeating: "?", count: channelIDs.count).joined(separator: ",")
        let bindings: [LiveTVCacheValue] = [.text(sourceID)] + channelIDs.map { .text($0) }
            + [.real(range.end.timeIntervalSince1970), .real(range.start.timeIntervalSince1970),
               .integer(min(max(1, limit), Self.maximumWindowPrograms))]
        return try db.rows(
            "SELECT payload FROM programs WHERE source=? AND channel IN (\(placeholders)) AND start<? AND end>? ORDER BY start,id LIMIT ?",
            bindings
        ).map { try open($0.blob(0), as: LiveTVProgram.self, binding: binding) }
    }

    public func searchPrograms(
        query: String, sourceIDs: Set<String>, range: DateInterval, limit: Int = 100,
        selectedSourceByChannel: [String: String]? = nil, allowedChannelIDs: Set<String>? = nil,
        sourceURLs: [String: URL]? = nil
    ) async throws -> [LiveTVProgram] {
        guard !sourceIDs.isEmpty, limit > 0, allowedChannelIDs?.isEmpty != true else { return [] }
        let tokens = LiveTVProgramSearchMatcher(query).tokens
        guard !tokens.isEmpty else { return [] }
        guard range.duration > 0, range.duration <= 32 * 86_400, sourceIDs.count <= 3_200,
              range.start.timeIntervalSince1970.isFinite, range.end.timeIntervalSince1970.isFinite else {
            throw LiveTVCacheError.invalidRange
        }
        let db = try database()
        var sources: [String] = []
        var sourceBindings: [String: String] = [:]
        for sourceID in sourceIDs.sorted() {
            if sourceURLs != nil, sourceURLs?[sourceID] == nil { continue }
            let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURLs?[sourceID])
            guard try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding else { continue }
            sources.append(sourceID)
            sourceBindings[sourceID] = binding
        }
        guard !sources.isEmpty else { return [] }
        for source in sources {
            try await ensureProgramText(sourceID: source, binding: sourceBindings[source])
        }
        try db.checkFileIdentity()
        for source in sources {
            guard try storedSourceBinding(kind: "guide", sourceID: source, database: db) == sourceBindings[source] else {
                throw CancellationError()
            }
        }
        try db.execute("CREATE TEMP TABLE IF NOT EXISTS search_scope(channel TEXT PRIMARY KEY,source TEXT)")
        try db.execute("DELETE FROM search_scope")
        if let selectedSourceByChannel {
            for (channel, source) in selectedSourceByChannel where allowedChannelIDs?.contains(channel) ?? true {
                try Task.checkCancellation()
                try db.execute("INSERT INTO search_scope(channel,source) VALUES(?,?)", [.text(channel), .text(source)])
            }
        }
        if selectedSourceByChannel == nil, let allowedChannelIDs {
            for channel in allowedChannelIDs {
                try Task.checkCancellation()
                try db.execute("INSERT INTO search_scope(channel,source) VALUES(?,?)", [.text(channel), .text("")])
            }
        }
        let scoped = selectedSourceByChannel != nil || allowedChannelIDs != nil
        let scope = scoped
            ? "AND EXISTS(SELECT 1 FROM search_scope a WHERE a.channel=p.channel AND (a.source=p.source OR a.source=''))"
            : ""
        let pageLimit = min(max(1, limit), LiveTVProgramSearchResults.maximumLimit)
        let window: [LiveTVCacheValue] = [
            .real(range.end.timeIntervalSince1970), .real(range.start.timeIntervalSince1970), .integer(pageLimit)
        ]
        var names: [LiveTVProgram] = []
        var details: [LiveTVProgram] = []
        var seen = Set<String>()
        func collect(_ rows: [LiveTVCacheRow], source: String, isName: Bool) throws {
            for row in rows {
                let id = try row.text(1)
                guard seen.insert(source + "\u{1F}" + id).inserted else { continue }
                let program = try open(row.blob(0), as: LiveTVProgram.self, binding: sourceBindings[source])
                if isName { names.append(program) } else { details.append(program) }
            }
        }
        for source in sources {
            try Task.checkCancellation()
            let table = Self.programTextTable(source)
            guard try Self.tableExists(table, database: db) else { continue }
            for (expression, isName) in [
                (LiveTVProgramSearchText.nameExpression(tokens), true), (LiveTVProgramSearchText.anyExpression(tokens), false),
            ] {
                let rows = try db.rows("""
                    SELECT p.payload,p.id FROM \(table) s JOIN programs p ON p.rowid=s.rowid
                    WHERE \(table) MATCH ? AND p.source=? AND p.start<? AND p.end>? \(scope)
                    ORDER BY p.start,p.id LIMIT ?
                    """, [.text(expression), .text(source)] + window)
                try collect(rows, source: source, isName: isName)
            }
        }
        return Self.namesFirst(names: names, details: details, limit: pageLimit)
    }

    func searchAccountPrograms(
        sourceID: String, sourceURL: URL, generation: UUID,
        channels: [LiveTVChannel], query: String, range: DateInterval, limit: Int,
        trustsGuideIDs: Bool = false,
        isEligible: (@Sendable (LiveTVGuideIndexState) -> Bool)? = nil
    ) async throws -> [LiveTVProgram] {
        guard channels.count <= 100_000, range.duration > 0, range.duration <= 32 * 86_400,
              range.start.timeIntervalSince1970.isFinite, range.end.timeIntervalSince1970.isFinite else {
            throw LiveTVCacheError.invalidRange
        }
        let tokens = LiveTVProgramSearchMatcher(query).tokens
        let pageLimit = min(max(0, limit), LiveTVProgramSearchResults.maximumLimit)
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        if !tokens.isEmpty, !channels.isEmpty, pageLimit > 0 {
            try await ensureProgramText(sourceID: sourceID, binding: binding)
        }
        let db = try database()
        try db.checkFileIdentity()
        let key = try guideMemoKey(sourceID: sourceID, binding: binding, database: db)
        let table = Self.programTextTable(sourceID)
        let channelsKey = Self.searchChannelsKey(channels, trustsGuideIDs: trustsGuideIDs)
        let kept = searchStationMaps[sourceID]
        if kept?.binding != binding || kept?.generation != generation || kept?.channelsKey != channelsKey,
           !tokens.isEmpty, !channels.isEmpty,
           let stored = storedSearchStations(
               sourceID: sourceID, binding: binding, generation: generation, channelsKey: channelsKey, channels: channels) {
            searchStationMaps[sourceID] = stored
        }
        var matchedStations: SearchStations?
        defer { if let matchedStations { storeSearchStations(matchedStations, sourceID: sourceID) } }
        func read(_ memo: inout GuideMemo?) throws -> [LiveTVProgram] {
            guard let document = memo?.document, let state = document.reusableState,
                  state.generation == generation, let guide = document.guide,
                  isEligible?(state) != false else {
                throw LiveTVGuideIndexError.generationChanged
            }
            guard !tokens.isEmpty, !channels.isEmpty, pageLimit > 0,
                  try Self.tableExists(table, database: db) else { return [] }
            if let kept = searchStationMaps[sourceID], kept.binding == binding, kept.generation == generation,
               kept.channelsKey == channelsKey {
                memo?.searchChannels = kept.stations
                memo?.searchChannelsKey = channelsKey
            }
            if memo?.searchChannelsKey != channelsKey || memo?.searchChannels == nil {
                if trustsGuideIDs, memo?.spellings == nil {
                    memo?.spellings = LiveTVGuideMatcher.spellings(of: guide.guideChannels)
                }
                if trustsGuideIDs, memo?.stations == nil {
                    memo?.stations = LiveTVGuideStationIndex(guideChannels: guide.guideChannels)
                }
                let matcher = LiveTVGuideMatcher(provider: LiveTVGuideSource.provider(for: sourceURL))
                let matches: [String: [LiveTVChannel]]
                var byChannel: [String: [String]]?
                if trustsGuideIDs {
                    var known = kept.flatMap { $0.binding == binding && $0.generation == generation ? $0.byChannel : nil }
                        ?? storedSearchStationsByChannel(sourceID: sourceID, binding: binding, generation: generation) ?? [:]
                    let lines = channels.map(Self.searchChannelLine)
                    let missing = zip(channels, lines).filter { known[$0.1] == nil }
                    if !missing.isEmpty {
                        let found = matcher.match(
                            channels: missing.map(\.0), guideChannels: guide.guideChannels, trustsGuideIDs: true,
                            spellings: memo?.spellings, stations: memo?.stations)
                        var own: [String: [String]] = [:]
                        for (station, readers) in found { for reader in readers { own[reader.id, default: []].append(station) } }
                        for (channel, line) in missing { known[line] = (own[channel.id] ?? []).sorted() }
                    }
                    var rebuilt: [String: [LiveTVChannel]] = [:]
                    var current: [String: [String]] = [:]
                    current.reserveCapacity(lines.count)
                    for (channel, line) in zip(channels, lines) {
                        let ids = known[line] ?? []
                        current[line] = ids
                        for id in ids { rebuilt[id, default: []].append(channel) }
                    }
                    matches = rebuilt
                    byChannel = current
                    #if DEBUG
                    searchStationRowsMatchedForTesting += missing.count
                    #endif
                } else {
                    let cachedFallback = preparedStationIndexes[StationIndexKey(sourceID: sourceID, trustsGuideIDs: false)]
                        .flatMap { $0.generation == generation ? $0 : nil }
                    matches = matcher.match(
                        channels: channels, guideChannels: guide.guideChannels, trustsGuideIDs: false,
                        spellings: cachedFallback?.spellings, fallback: cachedFallback?.fallback
                    )
                }
                let stations = Self.searchStations(matches, trustsGuideIDs: trustsGuideIDs)
                memo?.searchChannels = stations
                memo?.searchChannelsKey = channelsKey
                #if DEBUG
                searchStationMatchesForTesting += 1
                #endif
                let kept = SearchStations(
                    binding: binding, generation: generation, channelsKey: channelsKey, stations: stations,
                    byChannel: byChannel)
                searchStationMaps[sourceID] = kept
                matchedStations = kept
            }
            let stations = memo?.searchChannels ?? [:]
            var names: [LiveTVProgram] = []
            var details: [LiveTVProgram] = []
            var seen = Set<String>()
            for (expression, isName) in [
                (LiveTVProgramSearchText.nameExpression(tokens), true), (LiveTVProgramSearchText.anyExpression(tokens), false),
            ] {
                var offset = 0
                var found = 0
                if !isName, names.count >= pageLimit { break }
                while found < pageLimit, offset < 16_384 {
                    try Task.checkCancellation()
                    let rows = try db.rows("""
                        SELECT p.payload,p.channel,p.id FROM \(table) s JOIN programs p ON p.rowid=s.rowid
                        WHERE \(table) MATCH ? AND p.source=? AND p.start<? AND p.end>?
                        ORDER BY p.start,p.id LIMIT 256 OFFSET ?
                        """, [.text(expression), .text(sourceID), .real(range.end.timeIntervalSince1970),
                              .real(range.start.timeIntervalSince1970), .integer(offset)])
                    offset += rows.count
                    for row in rows {
                        let station = try row.text(1)
                        let id = try row.text(2)
                        guard let readers = stations[station], !readers.isEmpty, seen.insert(id).inserted else { continue }
                        let program = try open(row.blob(0), as: LiveTVProgram.self, binding: binding)
                        found += 1
                        for channel in readers {
                            let mapped = LiveTVProgram(
                                id: LiveTVXMLTVParser.stableProgramID(
                                    channelID: channel.id, guideChannelID: station, title: program.title,
                                    subtitle: program.subtitle, start: program.start, end: program.end
                                ),
                                channelID: channel.id, title: program.title, subtitle: program.subtitle,
                                start: program.start, end: program.end, details: program.details
                            )
                            if isName { names.append(mapped) } else { details.append(mapped) }
                        }
                    }
                    if rows.count < 256 { break }
                }
            }
            return Self.namesFirst(names: names, details: details, limit: pageLimit)
        }
        return try readGuideMemo(key: key, database: db, read)
    }

    private static func searchStations(
        _ matches: [String: [LiveTVChannel]], trustsGuideIDs: Bool
    ) -> [String: [LiveTVChannel]] {
        guard trustsGuideIDs else { return matches }
        var ownStation = Set<String>()
        for (station, channels) in matches {
            for channel in channels where channel.guideID == station { ownStation.insert(channel.id) }
        }
        var result: [String: [LiveTVChannel]] = [:]
        for (station, channels) in matches {
            let kept = channels.filter { !ownStation.contains($0.id) || $0.guideID == station }
            if !kept.isEmpty { result[station] = kept }
        }
        return result
    }

    private static func namesFirst(
        names: [LiveTVProgram], details: [LiveTVProgram], limit: Int
    ) -> [LiveTVProgram] {
        func ordered(_ programs: [LiveTVProgram]) -> [LiveTVProgram] {
            programs.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        }
        let leading = Array(ordered(names).prefix(limit))
        let named = Set(leading.map(\.id))
        return leading + ordered(details.filter { !named.contains($0.id) }).prefix(limit - leading.count)
    }

    static func programTextTable(_ sourceID: String) -> String {
        "program_text_" + LiveTVIdentityDigest.hex(SHA256.hash(data: Data(sourceID.utf8))).prefix(32)
    }

    static let programTextColumns = "name,details,content='',tokenize='unicode61 remove_diacritics 2'"

    private func ensureProgramText(sourceID: String, binding: String?) async throws {
        let db = try database()
        guard try !Self.tableExists(Self.programTextTable(sourceID), database: db),
              try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding else { return }
        let rebuild = programTextRebuilds[sourceID] ?? Task {
            defer { self.programTextRebuilds[sourceID] = nil }
            try self.rebuildProgramText(sourceID: sourceID, binding: binding)
        }
        programTextRebuilds[sourceID] = rebuild
        try await rebuild.value
        try Task.checkCancellation()
    }

    private func rebuildProgramText(sourceID: String, binding: String?) throws {
        let db = try database()
        let table = Self.programTextTable(sourceID)
        try db.checkFileIdentity()
        try db.transaction {
            try db.checkFileIdentity()
            guard try !Self.tableExists(table, database: db),
                  try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding else { return }
            try db.execute("CREATE VIRTUAL TABLE \(table) USING fts5(\(Self.programTextColumns))")
            let insert = "INSERT INTO \(table)(rowid,name,details) VALUES(?,?,?)"
            var after = 0.0
            while true {
                let rows = try db.rows(
                    "SELECT rowid,payload FROM programs WHERE source=? AND rowid>? ORDER BY rowid LIMIT 2048",
                    [.text(sourceID), .real(after)]
                )
                for row in rows {
                    let rowID = try row.real(0)
                    after = rowID
                    guard let program = try? open(row.blob(1), as: LiveTVProgram.self, binding: binding) else {
                        continue
                    }
                    let text = LiveTVProgramSearchText(program)
                    try db.execute(insert, [.integer(Int(rowID)), .text(text.name), .text(text.details)])
                }
                if rows.count < 2048 { break }
            }
            try db.execute(
                "INSERT OR REPLACE INTO meta(key,value) VALUES(?,?)",
                [.text(table), .text(LiveTVProgramSearchText.version)]
            )
            try db.checkFileIdentity()
        }
    }

    private static func tableExists(_ name: String, database db: LiveTVCacheConnection) throws -> Bool {
        try !db.rows("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", [.text(name)]).isEmpty
    }

    public func guideChannels(
        sourceID: String, query: String = "", limit: Int = 100, sourceURL: URL? = nil
    ) throws -> [LiveTVGuideChannelOption] {
        let db = try database()
        let binding = try sourceBinding(kind: "guide", sourceID: sourceID, url: sourceURL)
        guard try storedSourceBinding(kind: "guide", sourceID: sourceID, database: db) == binding else { return [] }
        guard let terms = LiveTVGuideChannelOption.searchTerms(query) else { return [] }
        let predicates = ["source=?"] + terms.map { _ in
            "(name LIKE ? ESCAPE '\\' OR display_id LIKE ? ESCAPE '\\')"
        }
        let bindings: [LiveTVCacheValue] = [.text(sourceID)] + terms.flatMap { term in
            let pattern = "%" + escapedLike(term) + "%"
            return [LiveTVCacheValue.text(pattern), .text(pattern)]
        }
        let maximum = min(max(1, limit), 500)
        var options: [LiveTVGuideChannelOption] = []
        var offset = 0
        repeat {
            try Task.checkCancellation()
            let rows = try db.rows(
                "SELECT name,display_id,payload FROM guide_channels WHERE \(predicates.joined(separator: " AND ")) ORDER BY name,id LIMIT 128 OFFSET ?",
                bindings + [.integer(offset)]
            )
            for row in rows where try LiveTVGuideChannelOption.matchesSearch(
                query: query, terms: terms, names: [row.text(0)], displayID: row.text(1)
            ) {
                options.append(try open(row.blob(2), as: LiveTVGuideChannelOption.self, binding: binding))
                if options.count == maximum { return options }
            }
            if rows.count < 128 { return options }
            offset += rows.count
        } while options.count < maximum
        return options
    }

    public func freshness(kind: String, sourceID: String) throws -> LiveTVCacheFreshness? {
        guard let row = try database().rows(
            "SELECT generation,refreshed FROM documents WHERE kind=? AND source=?", [.text(kind), .text(sourceID)]
        ).first else { return nil }
        return try LiveTVCacheFreshness(generation: row.text(0), refreshedAt: Date(timeIntervalSince1970: row.real(1)), expiresAt: nil)
    }

    public func mappingOverrides() throws -> [String: LiveTVGuideMappingOverride] {
        let records: [MappingRecord] = try readPartitioned("mappings")
        guard Set(records.map(\.channelID)).count == records.count else { throw LiveTVCacheError.invalidRecord }
        return Dictionary(uniqueKeysWithValues: records.map { ($0.channelID, $0.mapping) })
    }

    public func portableSyncRevision(configuration: LiveTVSourcesConfiguration) throws -> UUID {
        let db = try database()
        try db.checkFileIdentity()
        guard let changes = try db.rows(
            "SELECT total_changes(),data_version FROM pragma_data_version"
        ).first else { throw LiveTVCacheError.unavailable }
        let sources = configuration.playlists.sorted { $0.id < $1.id }
        let names = [
            secureName("key"), "liveTV.catalog." + scope + ".key", secureName("mappings"),
            secureName("portable-identities")
        ] + sources.flatMap { [secureName("identity." + $0.id), secureName("discovered." + $0.id)] }
        let state = try PortableRevisionState(
            databaseChanges: [changes.real(0), changes.real(1)],
            manifests: names.map { try secureStore.readString(for: $0) },
            importedFiles: sources.compactMap(\.importedPlaylistID).map {
                try LiveTVSyncFileRevision.read(importedPlaylistURL($0, createDirectory: false))
            }
        )
        if portableRevisionState != state {
            portableRevisionState = state
            portableRevision = UUID()
        }
        return portableRevision
    }

    public func setMapping(_ mapping: LiveTVGuideMappingOverride?, channelID: String) throws {
        try validateMapping(mapping, channelID: channelID)
        var mappings = try mappingOverrides()
        guard mappings[channelID] != mapping else { return }
        mappings[channelID] = mapping
        try writeMappings(mappings)
        NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidChange, object: nil)
    }

    private func validateMapping(_ mapping: LiveTVGuideMappingOverride?, channelID: String) throws {
        guard !channelID.isEmpty, channelID.utf8.count <= 256,
              mapping.map({ !$0.guideSourceID.isEmpty && $0.guideSourceID.utf8.count <= 180
                  && !$0.guideChannelID.isEmpty && $0.guideChannelID.utf8.count <= 4_096 }) ?? true else {
            throw LiveTVCacheError.invalidRecord
        }
    }

    private func writeMappings(_ mappings: [String: LiveTVGuideMappingOverride]) throws {
        guard mappings.count <= 100_000 else { throw LiveTVCacheError.tooLarge }
        try writePartitioned(mappings.sorted(by: { $0.key < $1.key }).map {
            MappingRecord(channelID: $0.key, mapping: $0.value)
        }, name: "mappings")
    }

    private func secureName(_ suffix: String) -> String { "liveTV.identity." + durableScope + "." + suffix }

    private func identityKey() throws -> SymmetricKey {
        if let identityEncryptionKey { return identityEncryptionKey }
        let result = try loadOrCreateKey(name: secureName("key"))
        identityEncryptionKey = result
        return result
    }

    private func key() throws -> SymmetricKey {
        if let encryptionKey { return encryptionKey }
        let result = try loadOrCreateKey(name: "liveTV.catalog." + scope + ".key")
        encryptionKey = result
        return result
    }

    private func loadOrCreateKey(name: String) throws -> SymmetricKey {
        let value: Data
        if let stored = try secureStore.readString(for: name) {
            guard let decoded = Data(base64Encoded: stored), decoded.count == 32 else {
                throw LiveTVCacheError.invalidRecord
            }
            value = decoded
        } else {
            value = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try secureStore.setString(value.base64EncodedString(), for: name)
        }
        let result = SymmetricKey(data: value)
        return result
    }

    private func guideSettings(
        provider: LiveTVGuideProvider?, lookbackDays: Int, lookaheadDays: Int,
        overrides: [String: String], preferredLanguage: String?
    ) throws -> GuideSettings {
        guard (0...7).contains(lookbackDays), (1...28).contains(lookaheadDays) else {
            throw LiveTVCacheError.invalidRange
        }
        let entries = overrides.keys.sorted().map { [$0, overrides[$0] ?? ""] }
        let data = try catalogEncoder.encode(entries)
        return GuideSettings(
            version: LiveTVXMLTVParser.cacheVersion, provider: provider?.rawValue, lookbackDays: lookbackDays, lookaheadDays: lookaheadDays,
            mappingsDigest: LiveTVChannelIdentity(key: try identityKey()).fingerprint(
                String(decoding: data, as: UTF8.self)
            ),
            preferredLanguage: LanguageMatch.normalized(
                preferredLanguage?.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        )
    }

    private func sourceBinding(kind: String, sourceID: String, url: URL?) throws -> String? {
        guard let url else { return nil }
        var material = ["cache-source-v1", kind, sourceID, url.absoluteString]
        if kind == "playlist", url.scheme == "plozz-playlist" {
            guard let id = url.host.flatMap(UUID.init(uuidString:)) else { throw LiveTVCacheError.invalidRecord }
            let file = try importedPlaylistURL(id)
            if FileManager.default.fileExists(atPath: file.path) {
                let digest = try boundedFileDigest(
                    file, maximumBytes: LiveTVPlaylistParser.maximumBytes * 2 + 65_536
                )
                material.append(digest)
            } else {
                material.append("missing-imported-file")
            }
        }
        return LiveTVChannelIdentity(key: try identityKey()).fingerprint(
            material.joined(separator: "\u{1f}")
        )
    }

    private func storedSourceBinding(
        kind: String, sourceID: String, database: LiveTVCacheConnection
    ) throws -> String? {
        try database.rows(
            "SELECT value FROM meta WHERE key=?", [.text("binding:" + kind + ":" + sourceID)]
        ).first?.text(0)
    }

    private func writeSourceBinding(
        _ binding: String?, kind: String, sourceID: String, database: LiveTVCacheConnection
    ) throws {
        let name = "binding:" + kind + ":" + sourceID
        if let binding {
            try database.execute("INSERT OR REPLACE INTO meta(key,value) VALUES(?,?)", [.text(name), .text(binding)])
        } else {
            try database.execute("DELETE FROM meta WHERE key=?", [.text(name)])
        }
    }

    private func seal<T: Encodable>(_ value: T, binding: String? = nil) throws -> Data {
        let authenticatedData = Data((scope + (binding.map { "\u{1f}" + $0 } ?? "")).utf8)
        let sealer = try self.sealer ?? RepeatableSealer(key: key())
        self.sealer = sealer
        return try sealer.seal(catalogEncoder.encode(value), authenticating: authenticatedData)
    }

    private func openGuideDocument(_ data: Data, binding: String?) throws -> GuideDocument {
        let document = try open(data, as: GuideDocument.self, binding: binding)
        #if DEBUG
        guideDocumentDecodesForTesting += 1
        #endif
        return document
    }

    private func open<T: Decodable>(_ data: Data, as type: T.Type, binding: String? = nil) throws -> T {
        let authenticatedData = Data((scope + (binding.map { "\u{1f}" + $0 } ?? "")).utf8)
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key(), authenticating: authenticatedData)
        return try catalogDecoder.decode(type, from: plaintext)
    }

    private struct Manifest: Codable { let generation: String; let count: Int }
    private struct MappingRecord: Codable { let channelID: String; let mapping: LiveTVGuideMappingOverride }
    private struct DiscoveredGuideRecord: Codable {
        let id: String
        let fingerprint: String
        let stableFingerprint: String?
    }
    private struct PortableIdentityRecord: Codable { let channelID: String; let hint: LiveTVPortableChannelIdentityHint }

    private func readPartitioned<T: Decodable>(_ name: String) throws -> [T] {
        guard let raw = try secureStore.readString(for: secureName(name)),
              let data = raw.data(using: .utf8) else { return [] }
        guard data.count <= 1_024 else { throw LiveTVCacheError.invalidRecord }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard (0...800).contains(manifest.count) else { throw LiveTVCacheError.invalidRecord }
        var result: [T] = []
        for index in 0..<manifest.count {
            guard let encoded = try secureStore.readString(for: secureName(name + "." + manifest.generation + ".\(index)")),
                  let data = encoded.data(using: .utf8) else { throw LiveTVCacheError.invalidRecord }
            guard data.count <= 2 * 1_024 * 1_024 else { throw LiveTVCacheError.tooLarge }
            result += try JSONDecoder().decode([T].self, from: data)
        }
        return result
    }

    private func writePartitioned<T: Encodable>(_ records: [T], name: String) throws {
        let oldValue = try secureStore.readString(for: secureName(name))
        let old = try oldValue.map { try JSONDecoder().decode(Manifest.self, from: Data($0.utf8)) }
        let chunks = try stride(from: 0, to: records.count, by: 128).map {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(Array(records[$0..<min(records.count, $0 + 128)])), as: UTF8.self)
        }
        if let old, old.count == chunks.count {
            var unchanged = true
            for index in chunks.indices {
                if try secureStore.readString(for: secureName(name + "." + old.generation + ".\(index)")) != chunks[index] {
                    unchanged = false
                    break
                }
            }
            if unchanged { return }
        }
        let generation = UUID().uuidString
        let count = chunks.count
        guard count <= 800, chunks.allSatisfy({ $0.utf8.count <= 2 * 1_024 * 1_024 }) else {
            throw LiveTVCacheError.tooLarge
        }
        for index in chunks.indices {
            try secureStore.setString(chunks[index], for: secureName(name + "." + generation + ".\(index)"))
        }
        let manifest = try JSONEncoder().encode(Manifest(generation: generation, count: count))
        try secureStore.setString(String(decoding: manifest, as: UTF8.self), for: secureName(name))
        if let old {
            for index in 0..<old.count {
                try secureStore.removeValue(for: secureName(name + "." + old.generation + ".\(index)"))
            }
        }
    }

    private func database() throws -> LiveTVCacheConnection {
        try storageLifecycle.checkAccess()
        if let connection { return connection }
        _ = try key()
        let result = try LiveTVCacheConnection(url: url, storageLifecycle: storageLifecycle)
        if let savedScope = try result.rows("SELECT value FROM meta WHERE key='scope'").first?.text(0) {
            guard savedScope == scope else { throw LiveTVCacheError.authorizationScopeMismatch }
        } else {
            try result.execute("INSERT INTO meta(key,value) VALUES('scope',?)", [.text(scope)])
        }
        connection = result
        return result
    }

    private func escapedLike(_ value: String) -> String {
        String(value.prefix(256)).replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
    }
}

private enum LiveTVCacheValue {
    case text(String), integer(Int), real(Double), blob(Data)
}

private struct LiveTVCacheRow {
    let values: [LiveTVCacheValue]
    func text(_ index: Int) throws -> String {
        guard values.indices.contains(index), case .text(let value) = values[index] else { throw LiveTVCacheError.invalidRecord }
        return value
    }
    func real(_ index: Int) throws -> Double {
        guard values.indices.contains(index), case .real(let value) = values[index] else { throw LiveTVCacheError.invalidRecord }
        return value
    }
    func blob(_ index: Int) throws -> Data {
        guard values.indices.contains(index), case .blob(let value) = values[index] else { throw LiveTVCacheError.invalidRecord }
        return value
    }
}

private final class LiveTVCacheConnection {
    static let guideDocumentSelect = "SELECT payload FROM documents WHERE kind='guide' AND source=?"
    static let accountProgrammePageSelect =
        "SELECT payload FROM programs WHERE source=? AND channel=? AND start<? AND end>? ORDER BY start,id LIMIT 512 OFFSET ?"

    #if DEBUG
    private(set) var guideSQLWorkForTesting = LiveTVIndexedCache.GuideSQLWorkForTesting()
    #endif

    let id = UUID()
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private let url: URL
    private let storageLifecycle: ApplicationStorageLifecycle
    private var openedFile: LiveTVSyncFileRevision?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static let cacheKilobytes = 2_048
    var changes: Int32 { sqlite3_changes(handle) }

    func reclaimJournal() {
        guard let handle, storageLifecycle.isActive else { return }
        sqlite3_busy_timeout(handle, 0)
        defer { sqlite3_busy_timeout(handle, 5_000) }
        let status = sqlite3_wal_checkpoint_v2(handle, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        if status != SQLITE_OK, status != SQLITE_BUSY {
            PlozzLog.networking.error("Guide journal could not be reclaimed sqlite=\(status)")
        }
    }

    #if DEBUG
    func takeBytesWrittenForTesting() -> Int {
        var pages: Int32 = 0, highest: Int32 = 0
        sqlite3_db_status(handle, SQLITE_DBSTATUS_CACHE_WRITE, &pages, &highest, 1)
        return Int(pages) * 4_096
    }
    #endif
    var lastInsertRowID: Int { Int(sqlite3_last_insert_rowid(handle)) }

    init(url: URL, storageLifecycle: ApplicationStorageLifecycle) throws {
        self.url = url
        self.storageLifecycle = storageLifecycle
        try storageLifecycle.checkAccess()
        guard url.isFileURL, !url.path.isEmpty else { throw LiveTVCacheError.unavailable }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let handle { sqlite3_close(handle) }
            handle = nil
            throw LiveTVCacheError.unavailable
        }
        sqlite3_busy_timeout(handle, 5_000)
        installProgressHandler()
        do {
            openedFile = try LiveTVSyncFileRevision.read(url)
            var moved: Int32 = 0
            let fileControl = sqlite3_file_control(handle, "main", SQLITE_FCNTL_HAS_MOVED, &moved)
            guard (fileControl == SQLITE_OK && moved == 0) || fileControl == SQLITE_NOTFOUND else {
                throw LiveTVCacheError.unavailable
            }
            try checkFileIdentity()
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=FULL")
            try execute("PRAGMA foreign_keys=ON")
            try execute("PRAGMA temp_store=MEMORY")
            try execute("PRAGMA max_page_count=524288")
            try execute("PRAGMA cache_size=-\(Self.cacheKilobytes)")
            try execute("PRAGMA journal_size_limit=\(4 * 1_024 * 1_024)")
            let version = try rows("PRAGMA user_version").first?.real(0) ?? -1
            guard version >= 0, version <= 1 else { throw LiveTVCacheError.invalidRecord }
            try transaction {
                try execute("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value TEXT NOT NULL)")
                try execute("CREATE TABLE IF NOT EXISTS channels(source TEXT NOT NULL,id TEXT NOT NULL,ordinal INTEGER NOT NULL,payload BLOB NOT NULL,PRIMARY KEY(source,id))")
                try execute("CREATE INDEX IF NOT EXISTS channels_order ON channels(source,ordinal)")
                try execute("CREATE TABLE IF NOT EXISTS documents(kind TEXT NOT NULL,source TEXT NOT NULL,payload BLOB NOT NULL,generation TEXT NOT NULL,refreshed REAL NOT NULL,PRIMARY KEY(kind,source))")
                try execute("CREATE TABLE IF NOT EXISTS programs(source TEXT NOT NULL,id TEXT NOT NULL,channel TEXT NOT NULL,start REAL NOT NULL,end REAL NOT NULL,payload BLOB NOT NULL,PRIMARY KEY(source,id))")
                try execute("CREATE INDEX IF NOT EXISTS programs_range ON programs(source,channel,start,end)")
                try execute("CREATE TABLE IF NOT EXISTS guide_channels(source TEXT NOT NULL,id TEXT NOT NULL,name TEXT NOT NULL,display_id TEXT NOT NULL,payload BLOB NOT NULL,PRIMARY KEY(source,id))")
                try execute("CREATE VIRTUAL TABLE IF NOT EXISTS program_search USING fts5(source UNINDEXED,id UNINDEXED,title,tokenize='unicode61')")
                try execute("PRAGMA user_version=1")
            }
            try checkFileIdentity()
        } catch {
            for statement in statements.values { sqlite3_finalize(statement) }
            statements.removeAll()
            sqlite3_close(handle)
            handle = nil
            throw error
        }
    }

    deinit {
        guard let handle else { return }
        sqlite3_progress_handler(handle, 0, nil, nil)
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close(handle)
    }

    func close() throws {
        guard let handle else { return }
        guard sqlite3_get_autocommit(handle) != 0 else { throw LiveTVCacheError.unavailable }
        sqlite3_progress_handler(handle, 0, nil, nil)
        for statement in statements.values { sqlite3_finalize(statement) }
        statements.removeAll()
        guard sqlite3_close(handle) == SQLITE_OK else { throw LiveTVCacheError.unavailable }
        self.handle = nil
    }

    func checkFileIdentity() throws {
        guard let openedFile, let current = try LiveTVSyncFileRevision.read(url),
              current.isSameFile(as: openedFile) else { throw LiveTVCacheError.unavailable }
    }

    func dataVersion() throws -> Double {
        guard let row = try rows("PRAGMA main.data_version").first else { throw LiveTVCacheError.unavailable }
        return try row.real(0)
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try Task.checkCancellation()
            try storageLifecycle.checkAccess()
            try execute("COMMIT")
        } catch {
            try rollback()
            throw error
        }

    }

    func readTransaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN")
        do {
            let result = try body()
            try Task.checkCancellation()
            try execute("COMMIT")
            return result
        } catch {
            try rollback()
            throw error
        }
    }

    func execute(_ sql: String, _ bindings: [LiveTVCacheValue] = []) throws {
        try storageLifecycle.checkAccess()
        let statement = try prepare(sql, bindings)
        defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE || code == SQLITE_ROW else { try fail(code) }
    }

    func rows(_ sql: String, _ bindings: [LiveTVCacheValue] = []) throws -> [LiveTVCacheRow] {
        try storageLifecycle.checkAccess()
        let statement = try prepare(sql, bindings)
        defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
        #if DEBUG
        let isGuideDocument = sql == Self.guideDocumentSelect
        if isGuideDocument { guideSQLWorkForTesting.documentSelects += 1 }
        if sql == Self.accountProgrammePageSelect { guideSQLWorkForTesting.programmeSelects += 1 }
        #endif
        var result: [LiveTVCacheRow] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { try fail(code) }
            if result.count.isMultiple(of: 128) {
                try Task.checkCancellation()
                try storageLifecycle.checkAccess()
            }
            var values: [LiveTVCacheValue] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, column))
                    guard let bytes = sqlite3_column_blob(statement, column), count > 0 else {
                        throw LiveTVCacheError.invalidRecord
                    }
                    values.append(.blob(Data(bytes: bytes, count: count)))
                    #if DEBUG
                    if isGuideDocument {
                        guideSQLWorkForTesting.documentBytesCopied += count
                        guideSQLWorkForTesting.lastDocumentBytesCopied = count
                    }
                    #endif
                case SQLITE_FLOAT, SQLITE_INTEGER:
                    values.append(.real(sqlite3_column_double(statement, column)))
                default:
                    guard let text = sqlite3_column_text(statement, column) else { throw LiveTVCacheError.invalidRecord }
                    values.append(.text(String(cString: text)))
                }
            }
            result.append(LiveTVCacheRow(values: values))
        }
        return result
    }

    private func installProgressHandler() {
        sqlite3_progress_handler(handle, 1_000, { context in
            guard let context else { return 1 }
            let lifecycle = Unmanaged<ApplicationStorageLifecycle>.fromOpaque(context).takeUnretainedValue()
            return Task.isCancelled || !lifecycle.isActive ? 1 : 0
        }, Unmanaged.passUnretained(storageLifecycle).toOpaque())
    }

    private func rollback() throws {
        guard sqlite3_get_autocommit(handle) == 0 else { return }
        sqlite3_progress_handler(handle, 0, nil, nil)
        defer { installProgressHandler() }
        guard sqlite3_exec(handle, "ROLLBACK", nil, nil, nil) == SQLITE_OK else {
            throw LiveTVCacheError.unavailable
        }
    }

    private func fail(_ code: Int32) throws -> Never {
        if code & 0xff == SQLITE_INTERRUPT {
            try Task.checkCancellation()
            try storageLifecycle.checkAccess()
        }
        throw LiveTVCacheError.unavailable
    }

    private func prepare(_ sql: String, _ bindings: [LiveTVCacheValue]) throws -> OpaquePointer {
        let statement: OpaquePointer
        if let prepared = statements[sql] {
            statement = prepared
        } else {
            if statements.count >= 64 {
                for cached in statements.values { sqlite3_finalize(cached) }
                statements.removeAll(keepingCapacity: true)
            }
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
                throw LiveTVCacheError.unavailable
            }
            statement = prepared
            statements[sql] = prepared
        }
        do {
            for (offset, binding) in bindings.enumerated() {
                let index = Int32(offset + 1)
                let code: Int32
                switch binding {
                case .text(let value): code = sqlite3_bind_text(statement, index, value, -1, Self.transient)
                case .integer(let value): code = sqlite3_bind_int64(statement, index, Int64(value))
                case .real(let value): code = sqlite3_bind_double(statement, index, value)
                case .blob(let value):
                    code = value.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), Self.transient) }
                }
                guard code == SQLITE_OK else { throw LiveTVCacheError.unavailable }
            }
            return statement
        } catch {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            throw error
        }
    }
}
