import CoreModels
import CryptoKit
import Foundation
import MediaTransportCore

final class PersonalVideoArtwork {
    private final class Source {
        let locator: NetworkFileLocator
        init(_ locator: NetworkFileLocator) { self.locator = locator }
    }

    private let sources = NSCache<NSString, Source>()

    init() {
        sources.countLimit = 16_384
    }

    func locator(for reference: NetworkArtworkReference) -> NetworkFileLocator? {
        sources.object(forKey: ArtworkReference.networkFile(reference).privacySafeIdentity as NSString)?.locator
    }

    func attach(
        to items: [MediaItem], entries: [RemoteFileEntry],
        accountID: String, revision: CredentialRevision
    ) -> [MediaItem] {
        let files = entries.filter { $0.kind == .file }
        let byPath = Dictionary(files.map { ($0.relativePath, $0) }, uniquingKeysWith: { first, _ in first })
        let images = Dictionary(grouping: files.filter {
            ShareArtworkNameParser.supportedExtensions.contains(($0.name as NSString).pathExtension.lowercased())
        }) { ($0.name as NSString).deletingPathExtension.lowercased() }

        func reference(_ entry: RemoteFileEntry, video: Bool) -> ArtworkReference? {
            let path = entry.relativePath
            guard let size = entry.size, size > 0,
                  let locator = ShareLocalArtworkProbeWorker.makeLocator(
                    relPath: path, size: size, modifiedAt: entry.modifiedAt, stableFileID: nil,
                    strongETag: entry.strongETag, accountID: accountID, credentialRevision: revision
                  ) else { return nil }
            let fields = [accountID, path, String(size), entry.strongETag, entry.changeToken,
                          entry.stableFileID, entry.modifiedAt.map { String($0.timeIntervalSince1970) }]
            let key = fields.map { $0 ?? "" }.joined(separator: "\0")
            let fingerprint = Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
            let prefix = video ? NetworkArtworkReference.videoPreviewPrefix : "video-sidecar-"
            guard let identity = try? RemoteFileIdentity(kind: .snapshot, value: fingerprint),
                  let representation = try? RemoteFileRepresentation(size: 0, identity: identity, consistency: .changeDetecting),
                  let file = try? NetworkArtworkReference(
                    accountID: accountID, credentialRevision: revision, catalogArtworkID: prefix + fingerprint,
                    representation: representation, sourceRevision: fingerprint
                  ) else { return nil }
            let result = ArtworkReference.networkFile(file)
            sources.setObject(Source(locator), forKey: result.privacySafeIdentity as NSString)
            return result
        }

        return items.map { item in
            guard item.isPersonalVideo, let path = ShareCatalogID.relPath(forFileID: item.id),
                  let file = byPath[path], ShareMediaParser.isVideoFile(file.name),
                  (file.name as NSString).pathExtension.lowercased() != "iso" else { return item }
            let stem = (file.name as NSString).deletingPathExtension.lowercased()
            var references = [stem, stem + "-thumb", stem + "-poster"].flatMap {
                (images[$0] ?? []).sorted { $0.name < $1.name }
            }.compactMap { reference($0, video: false) }
            if let preview = reference(file, video: true) { references.append(preview) }
            guard !references.isEmpty else { return item }
            var result = item
            result.artworkSelections = [.init(placement: .poster, references: references)]
            return result
        }
    }
}
