#if os(iOS)
import CoreModels
import CoreNetworking
import CoreUI
import Foundation
import MediaDownloads
import MetadataKit
import UIKit

enum PlozziOSDownloadArtwork {
    @MainActor
    static func policy(settings: ArtworkSettings, appLanguage: AppLanguageSettingsModel) -> ArtworkPresentationPolicy {
        ArtworkPresentationPolicy(
            area: .downloads, settings: settings, providers: MetadataProviderSettingsStore().load(),
            logoLanguage: (appLanguage.locale ?? .current).identifier
        )
    }

    enum Failure: Error {
        case unavailable
        case invalidImage
    }

    static func references(
        for item: MediaItem, policy: ArtworkPresentationPolicy = .init(area: .downloads),
        role: PinnedMediaSnapshot.ArtworkRole = .landscape
    ) -> [ArtworkReference] {
        let policy = policy.forArea(.downloads)
        let subject = role == .landscape ? item : ArtworkRouter.seriesArtworkItem(for: item)
        var seen = Set<ArtworkReference>()
        return placements(for: subject, role: role).flatMap { policy.references(for: subject, placement: $0) }
            .filter { seen.insert($0).inserted }
    }

    static func placements(
        for item: MediaItem, role: PinnedMediaSnapshot.ArtworkRole = .landscape
    ) -> [ArtworkPlacement] {
        if role == .poster { return [.poster] }
        if role == .logo { return [.logo] }
        return switch item.kind {
        case .episode: [.detailBackdrop, .episodeThumbnail, .poster, .seriesPoster]
        case .season: [.detailBackdrop, .poster, .seriesPoster]
        default: [.detailBackdrop, .poster]
        }
    }

    static func lookup(
        for item: MediaItem, router: ArtworkRouter = .shared,
        role: PinnedMediaSnapshot.ArtworkRole = .landscape, language: String = Locale.current.identifier
    ) async -> URL? {
        await ArtworkSession.artworkResolveLimiter.run {
            guard !Task.isCancelled else { return nil }
            return await router.artworkURL(for: item, placements: placements(for: item, role: role), language: language)
        }
    }

    static func load(
        for item: MediaItem, policy: ArtworkPresentationPolicy = .init(area: .downloads),
        router: ArtworkRouter = .shared,
        role: PinnedMediaSnapshot.ArtworkRole = .landscape,
        resolveSeries: (@Sendable (_ accountID: String, _ seriesID: String) async throws -> MediaItem?)? = nil
    ) async throws -> Data {
        let placement: ArtworkPlacement? = switch role {
        case .poster: .poster
        case .logo: .logo
        case .landscape: policy.placement
        }
        let policy = policy.forArea(.downloads).forPlacement(placement)
        try Task.checkCancellation()
        if role == .logo {
            var subject = item
            // Some libraries advertise a custom wordmark only on the show's own record.
            if item.kind == .episode || item.kind == .season,
               references(for: item, policy: policy, role: .logo).isEmpty,
               let account = item.sourceAccountID, let id = item.seriesID,
               let parent = try await resolveSeries?(account, id),
               parent.kind == .series, parent.id == id, parent.sourceAccountID == account {
                subject = parent
            }
            try Task.checkCancellation()
            let logoItem = subject
            guard let image = await HeroLogoPreloader.imageForDownload(
                references: references(for: logoItem, policy: policy, role: .logo),
                fallback: { await lookup(for: logoItem, router: router, role: .logo, language: policy.artworkLanguage) },
                prefersOnlineArtwork: policy.prefersOnlineArtwork
            ) else { throw Failure.unavailable }
            let png = await Task.detached(priority: .utility) { image.pngData() }.value
            try Task.checkCancellation()
            guard let png, !png.isEmpty, png.count <= 15_000_000 else { throw Failure.invalidImage }
            return png
        }
        guard let artwork = await ArtworkFirstPaintResolver.resolve(
            references: references(for: item, policy: policy, role: role),
            variant: role == .poster ? .posterCard : .landscapeCard,
            maxAspectRatio: role == .poster ? 1 : nil,
            asyncOnlineURL: { await lookup(for: item, router: router, role: role, language: policy.artworkLanguage) },
            prefersOnlineArtwork: policy.prefersOnlineArtwork,
            background: true
        ) else { throw Failure.unavailable }
        let data = await Task.detached(priority: .utility) {
            artwork.image.jpegData(compressionQuality: 0.85)
        }.value
        try Task.checkCancellation()
        guard let data, !data.isEmpty, data.count <= 15_000_000 else { throw Failure.invalidImage }
        return data
    }

    static func isValid(_ data: Data) -> Bool {
        !data.isEmpty && data.count <= 15_000_000
            && ArtworkImageCache.downsample(data, maxPixelSize: 64) != nil
    }

    static func isValidFile(at url: URL) async -> Bool {
        await Task.detached(priority: .utility) {
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= 15_000_000,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
            return isValid(data)
        }.value
    }
}

actor PlozziOSDownloadArtworkIndex {
    struct Entry: Sendable, Equatable {
        let createdAt: Date
        let fileName: String?
        let posterFileName: String?
        let logoFileName: String?
        let url: URL?
        let posterURL: URL?
        let logoURL: URL?

        func matches(_ record: DownloadedMediaRecord) -> Bool {
            createdAt == record.createdAt && fileName == record.snapshot.artworkFileName
                && posterFileName == record.snapshot.posterArtworkFileName
                && logoFileName == record.snapshot.logoArtworkFileName
        }
    }

    private var entries: [String: Entry] = [:]

    func snapshot(
        records: [DownloadedMediaRecord],
        storage: any DownloadStorageLocating,
        refreshing: Bool
    ) throws(CancellationError) -> [String: Entry] {
        var next: [String: Entry] = [:]
        for record in records {
            guard !Task.isCancelled else { throw CancellationError() }
            let fileName = record.snapshot.artworkFileName
            let posterFileName = record.snapshot.posterArtworkFileName
            let logoFileName = record.snapshot.logoArtworkFileName
            guard fileName != nil || posterFileName != nil || logoFileName != nil else { continue }
            if !refreshing, let cached = entries[record.identityKey], cached.matches(record) {
                next[record.identityKey] = cached
            } else {
                next[record.identityKey] = Entry(
                    createdAt: record.createdAt, fileName: fileName,
                    posterFileName: posterFileName, logoFileName: logoFileName,
                    url: existingURL(fileName: fileName, identityKey: record.identityKey, storage: storage),
                    posterURL: existingURL(fileName: posterFileName, identityKey: record.identityKey, storage: storage),
                    logoURL: existingURL(fileName: logoFileName, identityKey: record.identityKey, storage: storage)
                )
            }
        }
        entries = next
        return next
    }

    func write(
        _ data: Data, for record: DownloadedMediaRecord, role: PinnedMediaSnapshot.ArtworkRole,
        storage: any DownloadStorageLocating
    ) throws -> URL {
        try Task.checkCancellation()
        guard PlozziOSDownloadArtwork.isValid(data) else {
            throw PlozziOSDownloadArtwork.Failure.invalidImage
        }
        let folder = try storage.pinnedFolderURL(forKey: record.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("artwork-\(UUID().uuidString)")
            .appendingPathExtension(role == .logo ? "png" : "jpg")
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
        return url
    }

    func removeUnattachedFile(at url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            PlozzLog.networking.error("An unattached download artwork file could not be removed")
        }
    }

    private func existingURL(
        fileName: String?, identityKey: String, storage: any DownloadStorageLocating
    ) -> URL? {
        guard let fileName else { return nil }
        guard !fileName.isEmpty,
              fileName == URL(fileURLWithPath: fileName, isDirectory: false).lastPathComponent,
              fileName != ".", fileName != ".." else {
            PlozzLog.networking.error("A pinned download artwork filename is invalid")
            return nil
        }
        do {
            let folder = try storage.pinnedFolderURL(forKey: identityKey)
            let url = folder.appendingPathComponent(fileName, isDirectory: false)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        } catch {
            PlozzLog.networking.error("Download artwork storage could not be resolved")
            return nil
        }
    }
}
#endif
