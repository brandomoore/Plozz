import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import OpenSubtitlesService

/// Scope cached files to the authorized viewer and actual edition, not a transient play session.
struct OpenSubtitlesPlayback: Sendable {
    let query: OpenSubtitlesClient.Query
    let scope: String

    init?(request: PlaybackRequest, provider: any MediaProvider, profileID: String, accountID: String?) {
        guard let query = OpenSubtitlesClient.Query(request: request) else { return nil }
        self.query = query
        let context = RemoteSubtitleContext(request: request)
        let session = provider.session
        let parts = [profileID, provider.kind.rawValue, session.server.id, session.userID,
                     request.item.sourceAccountID ?? accountID ?? "", context.itemID,
                     context.mediaSourceID ?? "", request.audioSourceID ?? "", request.sourceFileName ?? "",
                     request.sourceMetadata?.sourceRevision ?? "",
                     request.sourceMetadata?.fileSizeBytes.map(String.init) ?? ""]
        let material = parts.map { "\($0.utf8.count):\($0)" }.joined()
        scope = SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

actor OpenSubtitlesFiles {
    static let shared = OpenSubtitlesFiles(root: URL.cachesDirectory.appending(path: "OpenSubtitles"))
    private let root: URL
    private let fetch: @Sendable (URL) async throws -> Data
    private var inFlight = Set<URL>()

    init(root: URL, fetch: @escaping @Sendable (URL) async throws -> Data = {
        try await SubtitleFileLoader().load($0, maximumBytes: 4 * 1_024 * 1_024, allowsCellular: true, allowsConstrained: true)
    }) {
        self.root = root
        self.fetch = fetch
    }

    func cachedTracks(scope: String) throws -> [MediaTrack] {
        let dir = root.appending(path: scope)
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap(Self.track)
    }

    private static func track(at url: URL) -> MediaTrack? {
        let fields = url.deletingPathExtension().lastPathComponent.components(separatedBy: ".")
        guard url.pathExtension == "srt", fields.count == 4, let id = Int(fields[0]) else { return nil }
        return MediaTrack(id: id, kind: .subtitle, displayTitle: "OpenSubtitles", language: fields[1],
                          codec: "srt", isForced: fields[2] == "forced", isHearingImpaired: fields[3] == "sdh",
                          deliverySource: .localFile(url), isExternal: true)
    }

    func acquire(_ subtitle: RemoteSubtitle, scope: String, automatic: Bool,
                 client: OpenSubtitlesClient) async throws -> MediaTrack {
        guard let file = subtitle.openSubtitlesFile, file.id > 0,
              let language = subtitle.language?.lowercased(), !language.isEmpty, language.utf8.count <= 20,
              language.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
        else { throw AppError.invalidResponse }
        let dir = root.appending(path: scope)
        let name = "\(file.id).\(language).\(subtitle.isForced ? "forced" : "full").\(subtitle.isHearingImpaired ? "sdh" : "regular").srt"
        let url = dir.appending(path: name)
        guard let track = Self.track(at: url) else { throw AppError.invalidResponse }
        if FileManager.default.fileExists(atPath: url.path) { return track }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard inFlight.insert(url).inserted else { throw RemoteSubtitleError.uncertainDownload }
        defer { inFlight.remove(url) }
        // A ticket can spend quota even if its response or the subsequent GET is lost.
        // Reserve before POST; never automatically replay an ambiguous mutation.
        let marker = dir.appending(path: "automatic-ticket")
        if automatic {
            do { try Data().write(to: marker, options: .withoutOverwriting) }
            catch let error as CocoaError where error.code == .fileWriteFileExists {
                throw RemoteSubtitleError.uncertainDownload
            }
        }
        let link: URL
        do {
            link = try await client.downloadLink(fileID: file.id)
        } catch let error as RemoteSubtitleError where error != .uncertainDownload {
            if automatic { try FileManager.default.removeItem(at: marker) }
            throw error
        }
        try Task.checkCancellation()
        let data = try await fetch(link)
        guard let text = SubtitleCueParser.decodeText(data), !SubtitleCueParser.parseCues(text).isEmpty else {
            throw AppError.invalidResponse
        }
        try data.write(to: url, options: .atomic)
        return track
    }
}
