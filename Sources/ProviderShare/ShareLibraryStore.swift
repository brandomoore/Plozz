import Foundation
import CoreModels
import MediaTransportCore
import CoreNetworking

actor ShareLibraryStore {
    static let rootLibraryID = "share:root"

    private let browser: ShareTransportBrowser
    private let serverName: String
    private let configuration: MediaShareLibraryConfiguration?

    init(
        browser: ShareTransportBrowser,
        serverName: String,
        configuration: MediaShareLibraryConfiguration? = nil
    ) {
        self.browser = browser
        self.serverName = serverName
        self.configuration = configuration
    }

    // MARK: - Libraries

    func close() async {
        await browser.close()
    }

    func rawEntries(inDirectory relPath: String) async throws -> [RemoteFileEntry] {
        try await browser.listDirectory(relPath)
    }

    func stat(relativePath: String) async throws -> RemoteFileEntry {
        try await browser.stat(relativePath)
    }

    func statForOpening(relativePath: String) async throws -> RemoteFileEntry {
        try await browser.statForOpening(relativePath)
    }

    func externalPlaybackURL(for locator: NetworkFileLocator, player: ExternalPlayer) async throws -> URL {
        try await browser.externalPlaybackURL(for: locator, player: player)
    }

    func readFile(_ relPath: String, maximumBytes: Int = 16 * 1_024 * 1_024) async throws -> Data {
        try await browser.readFile(relPath, maximumBytes: maximumBytes)
    }

    func libraries() -> [MediaLibrary] {
        [Self.rootLibrary(serverName: serverName, configuration: configuration)]
    }

    static func rootLibrary(
        serverName: String,
        configuration: MediaShareLibraryConfiguration?
    ) -> MediaLibrary {
        let name = configuration?.name ?? serverName
        let title = configuration?.contentType == .personalVideos
            ? name
            : "Browse Files — \(name)"
        return MediaLibrary(
            id: Self.rootLibraryID,
            title: title,
            kind: .folder,
            synthesizedName: configuration?.contentType == .personalVideos
                ? nil
                : .browseFiles
        )
    }

    // MARK: - Directory listing (lazy, one folder per call)

    struct Listing: Sendable {
        var items: [MediaItem]
        let previewFiles: [RemoteFileEntry]
    }

    func entries(forContainerID id: String, rawFiles: Bool = false) async throws -> [MediaItem] {
        try await listing(forContainerID: id, rawFiles: rawFiles).items
    }

    func listing(
        forContainerID id: String,
        sort: CoreModels.SortDescriptor? = nil,
        foldersFirst: Bool = true,
        rawFiles: Bool = false
    ) async throws -> Listing {
        let relPath = Self.relativePath(forContainerID: id)
        guard let relPath else { return Listing(items: [], previewFiles: []) }
        let entries = try await browser.listDirectory(relPath)
        let browser = self.browser
        let disc = rawFiles ? nil : try await ShareBluRayFolder.discover(in: relPath, entries: entries) {
            try await browser.listDirectory($0)
        }

        func dated(_ item: MediaItem, _ entry: RemoteFileEntry) -> MediaItem {
            var item = item
            if let date = entry.createdAt ?? entry.modifiedAt {
                item.librarySortValues = .init(dateAdded: date)
            }
            return item
        }
        var folders: [MediaItem] = []
        var videos: [MediaItem] = []
        if let disc {
            videos.append(dated(
                videoItem(
                    relPath: disc.indexPath,
                    name: (ShareBluRayFolder.classificationPath(disc.indexPath) as NSString).lastPathComponent
                ),
                disc.index
            ))
        }
        for (index, entry) in entries.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let childPath = relPath.isEmpty ? entry.name : "\(relPath)/\(entry.name)"
            if entry.kind == .directory {
                if disc?.excludesDirectory(childPath) == true { continue }
                folders.append(dated(folderItem(relPath: childPath, name: entry.name), entry))
            } else if ShareMediaParser.isLibraryMediaFile(entry.name) {
                videos.append(dated(videoItem(relPath: childPath, name: entry.name), entry))
            }
        }
        let previewFiles = configuration?.contentType == .personalVideos ? entries : []
        if sort?.field == .dateAdded, let sort {
            if !foldersFirst {
                let items = (folders + videos).sorted { Self.dateOrder($0, $1, direction: sort.direction) }
                return Listing(items: items, previewFiles: previewFiles)
            }
            folders.sort { Self.dateOrder($0, $1, direction: sort.direction) }
            videos.sort { Self.dateOrder($0, $1, direction: sort.direction) }
        } else {
            folders.sort {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            videos.sort(by: Self.videoOrder)
        }
        return Listing(items: folders + videos, previewFiles: previewFiles)
    }

    private static func dateOrder(
        _ lhs: MediaItem, _ rhs: MediaItem,
        direction: SortDirection
    ) -> Bool {
        switch (lhs.librarySortValues?.dateAdded, rhs.librarySortValues?.dateAdded) {
        case let (left?, right?) where left != right:
            return direction == .ascending ? left < right : left > right
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        default:
            let order = lhs.title.localizedStandardCompare(rhs.title)
            return order == .orderedSame
                ? lhs.id < rhs.id
                : order == .orderedAscending
        }
    }

    private static func videoOrder(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        let ls = lhs.seasonNumber ?? Int.max
        let rs = rhs.seasonNumber ?? Int.max
        if ls != rs { return ls < rs }
        let le = lhs.episodeNumber ?? Int.max
        let re = rhs.episodeNumber ?? Int.max
        if le != re { return le < re }
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }

    // MARK: - Item / path lookup (derived from the id — no network)

    func item(id: String) -> MediaItem? {
        if id == Self.rootLibraryID {
            return folderItem(relPath: "", name: configuration?.name ?? serverName)
        }
        if id.hasPrefix("d:") {
            let relPath = String(id.dropFirst(2))
            return folderItem(relPath: relPath, name: Self.lastComponent(relPath))
        }
        if id.hasPrefix("f:") {
            let relPath = String(id.dropFirst(2))
            return videoItem(relPath: relPath, name: Self.lastComponent(relPath))
        }
        return nil
    }

    func path(forItemID id: String) -> String? {
        id.hasPrefix("f:") ? String(id.dropFirst(2)) : nil
    }

    // MARK: - Search (best-effort shallow walk)

    func search(query: String, limit: Int) async throws -> [MediaItem] {
        []
    }

    // MARK: - Model → MediaItem

    private func folderItem(relPath: String, name: String) -> MediaItem {
        let id = relPath.isEmpty ? Self.rootLibraryID : "d:\(relPath)"
        return MediaItem(
            id: id,
            title: name,
            kind: .folder,
            allowsTitleBasedMetadataMatching: false
        )
    }

    private func videoItem(relPath: String, name: String) -> MediaItem {
        let name = ShareBluRayFolder.isIndex(relPath)
            ? (ShareBluRayFolder.classificationPath(relPath) as NSString).lastPathComponent : name
        var item = classifiedVideoItem(relPath: relPath, name: name)
        if ShareMediaParser.isExternalLinkFile(name) {
            item.versions = [MediaVersion(id: relPath, fileName: name, isDefault: true, container: "strmlnk")]
        }
        return item
    }

    private func classifiedVideoItem(relPath: String, name: String) -> MediaItem {
        let id = "f:\(relPath)"
        guard let classification = ShareMediaParser.classify(
            relPath: relPath,
            configuration: configuration
        ) else {
            return MediaItem(
                id: id,
                title: Self.displayTitle(forFileName: name),
                kind: .video,
                isPersonalVideo: configuration?.contentType == .personalVideos,
                allowsTitleBasedMetadataMatching: false
            )
        }
        switch classification {
        case .movie(let movie):
            return MediaItem(
                id: id,
                title: movie.title.isEmpty ? Self.displayTitle(forFileName: name) : movie.title,
                kind: .movie,
                productionYear: movie.year
            )
        case .episode(let episode):
            let fallbackTitle = "S\(episode.season)·E\(String(format: "%02d", episode.episode))"
            return MediaItem(
                id: id,
                title: episode.title ?? fallbackTitle,
                kind: .episode,
                parentTitle: episode.series,
                seasonNumber: episode.season,
                episodeNumber: episode.episode
            )
        }
    }

    // MARK: - Helpers

    private static func relativePath(forContainerID id: String) -> String? {
        if id == rootLibraryID { return "" }
        if id.hasPrefix("d:") { return String(id.dropFirst(2)) }
        return nil
    }

    private static func lastComponent(_ relPath: String) -> String {
        relPath.split(separator: "/").last.map(String.init) ?? relPath
    }

    private static func displayTitle(forFileName name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return base.isEmpty ? name : base
    }
}
