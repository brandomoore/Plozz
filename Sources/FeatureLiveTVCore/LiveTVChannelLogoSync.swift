import Foundation

public struct LiveTVChannelLogoSyncRecord: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumBytes = 8 * 1_024

    public struct Override: Codable, Equatable, Sendable {
        public var kind: String
        public var networkID: Int?
        public var filePath: String?
        public var url: String?
    }

    public struct Match: Codable, Equatable, Sendable {
        public var kind: String
        public var nameKey: String
        public var networkID: Int?
        public var filePath: String?
        public var directoryDate: Int64?
    }

    public struct WikidataMatch: Codable, Equatable, Sendable {
        public var kind: String
        public var nameKey: String
        public var qid: String?
        public var file: String?
        public var directoryDate: Int64?
    }

    public var version = LiveTVChannelLogoSyncRecord.currentVersion
    public var sourceID: String
    public var channelID: String
    public var modifiedAt: Int64
    public var override: Override?
    public var match: Match?
    public var wikidata: WikidataMatch?
}

public enum LiveTVChannelLogoSync {
    public static let maximumRecords = 5_000
    static let maximumRecordNameBytes = 240

    public static func recordName(for key: LiveTVChannelLogoKey) -> String? {
        let name = "logo:\(encode(key.sourceID)):\(encode(key.channelID))"
        return name.utf8.count <= maximumRecordNameBytes ? name : nil
    }

    public static func key(forRecordName name: String) -> LiveTVChannelLogoKey? {
        let parts = name.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "logo",
              let source = decode(String(parts[1])), !source.isEmpty,
              let channel = decode(String(parts[2])), !channel.isEmpty else { return nil }
        let key = LiveTVChannelLogoKey(sourceID: source, channelID: channel)
        return recordName(for: key) == name ? key : nil
    }

    public static func capture(_ store: LiveTVChannelLogoStore, published: [String: Data] = [:]) -> [String: Data]? {
        guard store.isLoaded else { return nil }
        var ranked: [(rank: Int, held: Bool, name: String, item: LiveTVChannelLogoStore.SyncItem)] = []
        for item in store.syncSnapshot() {
            guard let name = recordName(for: item.key), let rank = publishRank(of: item) else { continue }
            ranked.append((rank, published[name] != nil, name, item))
        }
        ranked.sort {
            ($0.rank, $0.held ? 0 : 1, -$0.item.modified, $0.name) < ($1.rank, $1.held ? 0 : 1, -$1.item.modified, $1.name)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        var records: [String: Data] = [:]
        for (_, _, name, item) in ranked {
            if records.count == maximumRecords { break }
            guard let record = syncRecord(for: item),
                  var data = try? encoder.encode(record), data.count <= LiveTVChannelLogoSyncRecord.maximumBytes else {
                continue
            }
            if let previous = published[name], previous != data,
               var earlier = try? decoder.decode(LiveTVChannelLogoSyncRecord.self, from: previous),
               earlier.modifiedAt <= record.modifiedAt {
                earlier.modifiedAt = record.modifiedAt
                if earlier == record { data = previous }
            }
            records[name] = data
        }
        return records
    }

    static func publishRank(of item: LiveTVChannelLogoStore.SyncItem) -> Int? {
        if item.override != nil { return 0 }
        if case .network? = item.match?.value { return 1 }
        if case .show? = item.match?.value { return 1 }
        if case .logo? = item.wikidata?.value { return 1 }
        return item.match == nil && item.wikidata == nil ? nil : 2
    }

    private static func syncRecord(for item: LiveTVChannelLogoStore.SyncItem) -> LiveTVChannelLogoSyncRecord? {
        var record = LiveTVChannelLogoSyncRecord(
            sourceID: item.key.sourceID, channelID: item.key.channelID, modifiedAt: item.modified
        )
        switch item.override {
        case .tmdbNetwork(let id)?:
            guard let path = item.networkPath else { return nil }
            record.override = .init(kind: "tmdb", networkID: id, filePath: path)
        case .url(let url)?:
            record.override = .init(kind: "url", url: url.absoluteString)
        case nil:
            break
        }
        if let match = item.match {
            switch match.value {
            case .network(let id, let path):
                record.match = .init(kind: "tmdb", nameKey: match.nameKey, networkID: id, filePath: path)
            case .show(let id, let path):
                record.match = .init(kind: "tmdbShow", nameKey: match.nameKey, networkID: id, filePath: path)
            case .none(let date):
                record.match = .init(
                    kind: "none", nameKey: match.nameKey, directoryDate: Int64(date.timeIntervalSince1970 * 1_000)
                )
            }
        }
        if let wikidata = item.wikidata {
            switch wikidata.value {
            case .logo(let qid, let file):
                record.wikidata = .init(kind: "logo", nameKey: wikidata.nameKey, qid: qid, file: file)
            case .none(let date):
                record.wikidata = .init(
                    kind: "none", nameKey: wikidata.nameKey, directoryDate: Int64(date.timeIntervalSince1970 * 1_000)
                )
            }
        }
        return record
    }

    @discardableResult
    public static func apply(_ changes: [String: Data?], to store: LiveTVChannelLogoStore) -> Bool {
        var changed = false
        for (name, value) in changes {
            guard let key = key(forRecordName: name) else { continue }
            guard let data = value else {
                changed = store.applySynced(
                    key: key, override: nil, networkPath: nil, match: nil, wikidata: nil, modifiedAt: nil
                ) || changed
                continue
            }
            guard data.count <= LiveTVChannelLogoSyncRecord.maximumBytes,
                  let record = try? JSONDecoder().decode(LiveTVChannelLogoSyncRecord.self, from: data),
                  record.version == LiveTVChannelLogoSyncRecord.currentVersion,
                  record.sourceID == key.sourceID, record.channelID == key.channelID,
                  let parsed = parse(record) else { continue }
            changed = store.applySynced(
                key: key, override: parsed.override, networkPath: parsed.networkPath,
                match: parsed.match, wikidata: parsed.wikidata, modifiedAt: record.modifiedAt
            ) || changed
        }
        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: LiveTVChannelLogoStore.didApplyRemoteChangesNotification, object: store)
                NotificationCenter.default.post(name: LiveTVChannelLogoStore.didResolveArtworkChoices, object: store)
            }
        }
        return changed
    }

    private static func parse(_ record: LiveTVChannelLogoSyncRecord) -> (
        override: LiveTVChannelLogoOverride?, networkPath: String?,
        match: (nameKey: String, value: LiveTVChannelLogoMatch)?,
        wikidata: (nameKey: String, value: LiveTVWikidataLogoMatch)?
    )? {
        var override: LiveTVChannelLogoOverride?
        var networkPath: String?
        if let stored = record.override {
            switch stored.kind {
            case "tmdb":
                guard let id = stored.networkID, let path = stored.filePath, validPath(path) else { return nil }
                override = .tmdbNetwork(id)
                networkPath = path
            case "url":
                guard let text = stored.url, let url = LiveTVChannelLogoStore.validatedURL(text) else { return nil }
                override = .url(url)
            default:
                return nil
            }
        }
        var match: (nameKey: String, value: LiveTVChannelLogoMatch)?
        if let stored = record.match {
            switch stored.kind {
            case "tmdb":
                guard let id = stored.networkID, let path = stored.filePath, validPath(path) else { return nil }
                match = (stored.nameKey, .network(id: id, filePath: path))
            case "tmdbShow":
                guard let id = stored.networkID, let path = stored.filePath, validPath(path) else { return nil }
                match = (stored.nameKey, .show(id: id, filePath: path))
            case "none":
                guard let millis = stored.directoryDate else { return nil }
                match = (stored.nameKey, .none(directoryDate: Date(timeIntervalSince1970: Double(millis) / 1_000)))
            default:
                return nil
            }
        }
        var wikidata: (nameKey: String, value: LiveTVWikidataLogoMatch)?
        if let stored = record.wikidata {
            switch stored.kind {
            case "logo":
                guard let qid = stored.qid, qid.hasPrefix("Q"), qid.utf8.count <= 16,
                      let file = stored.file, validFile(file) else { return nil }
                wikidata = (stored.nameKey, .logo(qid: qid, file: file))
            case "none":
                guard let millis = stored.directoryDate else { return nil }
                wikidata = (stored.nameKey, .none(directoryDate: Date(timeIntervalSince1970: Double(millis) / 1_000)))
            default:
                return nil
            }
        }
        guard override != nil || match != nil || wikidata != nil else { return nil }
        return (override, networkPath, match, wikidata)
    }

    private static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.hasPrefix("//") && path.utf8.count <= 256
            && !path.contains("?") && !path.contains("#") && !path.contains("..")
    }

    private static func validFile(_ file: String) -> Bool {
        !file.isEmpty && file.utf8.count <= 240 && !file.contains("/") && !file.contains("?") && !file.contains("#")
    }

    private static func encode(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ value: String) -> String? {
        let base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64 + padding).flatMap { String(data: $0, encoding: .utf8) }
    }
}
