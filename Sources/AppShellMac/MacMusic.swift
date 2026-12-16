#if os(macOS)
import CoreModels
import CoreNetworking
import CoreImage
import EnginePlozzigenMac
import ImageIO
import SharedRendering
import SwiftUI

struct MacMiniPlayer: View {
    let player: MacPlayer
    @Environment(MacSession.self) private var session

    var body: some View {
        @Bindable var session = session
        HStack(spacing: 14) {
            VStack(alignment: .leading) {
                Text(player.title).font(.headline).lineLimit(1).help(player.title)
                if player.failed { Text("Couldn’t play this song.") }
                HStack {
                    Button("Previous", systemImage: "backward.end.fill") { session.advance(by: -1) }
                        .disabled(session.queueIndex == 0 && !session.repeatQueue)
                        .help("Previous")
                    Button("Next", systemImage: "forward.end.fill") { session.advance(by: 1) }
                        .disabled(session.queueIndex == session.queue.count - 1 && !session.repeatQueue)
                        .help("Next")
                    Toggle("Repeat", systemImage: "repeat", isOn: $session.repeatQueue)
                        .toggleStyle(.button).help("Repeat")
                    Menu("Queue", systemImage: "list.bullet") {
                        ForEach(session.queue.indices, id: \.self) { index in
                            Button(session.queue[index].title) { session.playTracks(session.queue, startingAt: index) }
                        }
                    }.menuStyle(.borderlessButton).fixedSize().help("Queue")
                }.labelStyle(.iconOnly)
            }.frame(width: 205, alignment: .leading)
            MacPlayerView(player: player, close: session.closePlayer, ended: { session.advance(by: 1) })
            Button("Close Player", systemImage: "xmark", action: session.closePlayer).labelStyle(.iconOnly).help("Close Player")
        }
        .padding(.horizontal, 20).padding(.vertical, 8).background(.bar)
    }
}

struct MacMusic: View {
    let provider: any MusicProvider
    let accountID: String
    let section: MediaLibrary
    @State private var kind = MusicItemKind.album

    var body: some View {
        MacMusicPage(provider: provider, accountID: accountID, section: section, kind: kind)
            .id(kind)
            .toolbar {
                Picker("Browse", selection: $kind) {
                    Text("Albums").tag(MusicItemKind.album)
                    Text("Artists").tag(MusicItemKind.artist)
                    Text("Songs").tag(MusicItemKind.track)
                    Text("Playlists").tag(MusicItemKind.playlist)
                }.pickerStyle(.segmented)
            }
    }
}

private struct MacMusicPage: View {
    let provider: any MusicProvider
    let accountID: String
    let section: MediaLibrary
    let kind: MusicItemKind
    var artist: MusicArtist?
    @Environment(MacSession.self) private var session
    @State private var albums: [MusicAlbum] = []
    @State private var artists: [MusicArtist] = []
    @State private var playlists: [MusicPlaylist] = []
    @State private var songs: [MusicTrack] = []
    @State private var start = 0
    @State private var more = true
    @State private var failure: LocalizedStringResource?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                Text(artist?.name ?? section.title).font(.largeTitle.bold())
                ForEach(artists) { artist in
                    NavigationLink(artist.name) {
                        MacMusicPage(provider: provider, accountID: accountID, section: section, kind: .album, artist: artist)
                    }
                }
                ForEach(playlists) { playlist in
                    NavigationLink(playlist.title) {
                        MacAlbum(provider: provider, accountID: accountID, id: playlist.id, title: playlist.title)
                    }
                }
                ForEach(songs.indices, id: \.self) { index in
                    Button { session.playTracks(songs, startingAt: index) } label: {
                        HStack {
                            Image(systemName: "play.fill")
                            Text(songs[index].title)
                            Spacer()
                            if let subtitle = songs[index].subtitle { Text(subtitle).foregroundStyle(.secondary) }
                        }.contentShape(.rect)
                    }.buttonStyle(.plain)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 18)], spacing: 22) {
                    ForEach(albums) { album in
                        NavigationLink {
                            MacAlbum(provider: provider, accountID: accountID, id: album.id, title: album.title, artist: album.artistName)
                        } label: {
                            VStack(alignment: .leading) {
                                Rectangle().fill(.quaternary).aspectRatio(1, contentMode: .fit)
                                    .overlay {
                                        MacArtwork(url: album.artworkURL) { image in
                                            if let image { image.resizable().scaledToFill() }
                                            else { Image(systemName: "music.note").font(.title) }
                                        }
                                    }
                                    .clipShape(.rect(cornerRadius: 12))
                                Text(album.title).font(.headline)
                                Text(album.artistName ?? "").foregroundStyle(.secondary)
                            }.lineLimit(1)
                        }.buttonStyle(.plain)
                    }
                }
                if let failure {
                    Text(failure)
                    Button("Retry") { self.failure = nil }
                } else if more {
                    ProgressView().task(id: start) {
                        do {
                            let page = try await provider.musicItems(in: artist?.id ?? "", kind: kind, page: .init(startIndex: start),
                                                                     libraryIDs: [section.id])
                            try Task.checkCancellation()
                            guard session.library?.source(accountID)?.authorized == true else { throw AppError.unauthorized }
                            var seen = Set(albums.map(\.id))
                            albums += page.albums.filter { seen.insert($0.id).inserted }
                            var knownArtists = Set(artists.map(\.id))
                            artists += page.artists.filter { knownArtists.insert($0.id).inserted }
                            var knownPlaylists = Set(playlists.map(\.id))
                            playlists += page.playlists.filter { knownPlaylists.insert($0.id).inserted }
                            var knownSongs = Set(songs.map(\.id))
                            songs += page.tracks.filter { knownSongs.insert($0.id).inserted }.map { $0.taggingSource(accountID) }
                            more = page.hasMore && page.endIndex > start
                            start = page.endIndex
                        } catch {
                            if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load music." }
                        }
                    }
                } else if albums.isEmpty && artists.isEmpty && playlists.isEmpty && songs.isEmpty {
                    ContentUnavailableView("No music found", systemImage: "music.note")
                }
            }.padding(28)
        }
    }
}

private struct MacAlbum: View {
    let provider: any MusicProvider
    let accountID: String
    let id: String
    let title: String
    var artist: String?
    @Environment(MacSession.self) private var session
    @State private var tracks: [MusicTrack]?
    @State private var failure: LocalizedStringResource?

    var body: some View {
        List {
            Text(title).font(.largeTitle.bold())
            if let artist { Text(artist).font(.title3) }
            if let tracks {
                if !tracks.isEmpty {
                    HStack {
                        Button("Play", systemImage: "play.fill") { session.playTracks(tracks, startingAt: 0) }
                        Button("Shuffle", systemImage: "shuffle") { session.playTracks(tracks.shuffled(), startingAt: 0) }
                    }.buttonStyle(.bordered)
                }
                ForEach(tracks.indices, id: \.self) { index in
                    let track = tracks[index]
                    Button { session.playTracks(tracks, startingAt: index) } label: {
                        HStack {
                            Image(systemName: "play.fill")
                            Text(track.title)
                            Spacer()
                            if let duration = track.duration {
                                Text(Duration.seconds(duration), format: .time(pattern: .minuteSecond))
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                        }.contentShape(.rect)
                    }.buttonStyle(.plain).padding(.vertical, 6)
                }
                if tracks.isEmpty { Text("No songs") }
            } else if let failure { Text(failure) }
            else { ProgressView() }
        }
        .task(id: id) {
            do {
                let songs = try await provider.tracks(in: id)
                try Task.checkCancellation()
                guard session.library?.source(accountID)?.authorized == true else { throw AppError.unauthorized }
                tracks = songs.map { $0.taggingSource(accountID) }
            } catch {
                if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load songs." }
            }
        }
    }
}

@MainActor
final class MacArtworkCache {
    private let images = NSCache<NSString, CGImage>()
    private let slots = ConcurrencyLimiter(limit: 6)
    private let collageSlots = ConcurrencyLimiter(limit: 2)
    private var emptyCovers: [String: ContinuousClock.Instant] = [:]
    private let client: URLSession
    private struct Transfer {
        let task: Task<CGImage, Error>
        var readers: Set<UUID>
    }
    private var transfers: [String: Transfer] = [:]
    private var retired = false
    #if DEBUG
    private(set) var decodes = 0
    private(set) var hits = 0
    private(set) var joins = 0
    #endif

    init() {
        images.totalCostLimit = 128 << 20
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        client = URLSession(configuration: configuration)
    }

    func invalidate() {
        retired = true
        for transfer in transfers.values { transfer.task.cancel() }
        transfers.removeAll()
        emptyCovers.removeAll()
        client.invalidateAndCancel()
        images.removeAllObjects()
    }

    private func cacheKey(_ url: URL, maxPixels: Int, blurred: Bool) -> String {
        "\(blurred ? "spoiler" : String(maxPixels)):\(url.absoluteString)"
    }

    func cached(_ url: URL, maxPixels: Int, blurred: Bool = false) -> Image? {
        let key = cacheKey(url, maxPixels: maxPixels, blurred: blurred)
        guard !retired, let image = images.object(forKey: key as NSString) else { return nil }
        #if DEBUG
        hits += 1
        #endif
        return Image(decorative: image, scale: 1)
    }

    func image(url: URL, maxPixels: Int, library: MacLibrary, blurred: Bool = false) async throws -> CGImage {
        let key = cacheKey(url, maxPixels: maxPixels, blurred: blurred)
        return try await image(key: key, library: library) {
            try await self.load(url, maxPixels: maxPixels, library: library, blurred: blurred)
        }
    }

    private func image(key: String, library: MacLibrary,
                       load: @escaping @MainActor () async throws -> CGImage) async throws -> CGImage {
        try Task.checkCancellation()
        guard !retired, library.active, library.artwork === self else { throw CancellationError() }
        if let image = images.object(forKey: key as NSString) { return image }
        let reader = UUID()
        let task: Task<CGImage, Error>
        if let pending = transfers[key] {
            task = pending.task
            transfers[key]?.readers.insert(reader)
            #if DEBUG
            joins += 1
            #endif
        } else {
            task = Task {
                let image = try await load()
                try Task.checkCancellation()
                guard !retired, library.active else { throw CancellationError() }
                images.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
                return image
            }
            transfers[key] = Transfer(task: task, readers: [reader])
        }
        defer { release(reader, key: key) }
        return try await withTaskCancellationHandler {
            let image = try await task.value
            try Task.checkCancellation()
            guard !retired else { throw CancellationError() }
            return image
        } onCancel: {
            Task { @MainActor in self.release(reader, key: key) }
        }
    }

    private func release(_ reader: UUID, key: String) {
        guard transfers[key]?.readers.remove(reader) != nil, transfers[key]?.readers.isEmpty == true else { return }
        transfers.removeValue(forKey: key)?.task.cancel()
    }

    private func load(_ url: URL, maxPixels: Int, library: MacLibrary, blurred: Bool) async throws -> CGImage {
        let fetch: @Sendable () async throws -> Data
        let managedOwner: MacLibrary?
        if let reference = AuthenticatedArtworkReference(url: url) {
            guard let owner = library.source(reference.accountID), owner.authorized,
                  owner.account.credentialRevision == reference.credentialRevision,
                  let provider = owner.provider as? any AuthenticatedArtworkProviding else { throw AppError.unauthorized }
            managedOwner = owner
            fetch = { try await provider.artworkData(for: reference) }
        } else if url.isFileURL {
            managedOwner = nil
            fetch = { try Data(contentsOf: url, options: .mappedIfSafe) }
        } else {
            managedOwner = nil
            guard url.scheme == "https" || url.scheme == "http" else { throw AppError.invalidResponse }
            fetch = { [client] in
                let (data, response) = try await client.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppError.invalidResponse }
                return data
            }
        }
        let image = try await slots.runUnlessCancelled { () async throws -> CGImage in
            let data = try await fetch()
            try Task.checkCancellation()
            return try await Self.decode(data, maxPixels: maxPixels, blurred: blurred)
        }
        try Task.checkCancellation()
        guard !retired, library.active else { throw CancellationError() }
        if let managedOwner, !managedOwner.authorized { throw AppError.unauthorized }
        #if DEBUG
        decodes += 1
        #endif
        return image
    }

    private func coverOwner(_ entry: AggregatedLibrary, in library: MacLibrary) throws -> MacLibrary {
        guard !retired, library.artwork === self, entry.library.imageURL == nil,
              let owner = library.source(entry.accountID), owner.authorized,
              owner.libraries.contains(entry.library), library.home.isVisibleOnHome(entry) else { throw AppError.accessRestricted }
        return owner
    }

    func collage(for entry: AggregatedLibrary, library: MacLibrary) async throws -> CGImage {
        let owner = try coverOwner(entry, in: library)
        let source = LibraryArtworkSource(library: entry, account: .init(account: owner.account, provider: owner.provider),
                                          scope: library.profileID)
        if let retry = emptyCovers[source.cacheIdentity], retry > .now { throw AppError.notFound }
        let image = try await image(key: source.cacheIdentity, library: library) {
            do {
                let cover = try await self.collageSlots.runUnlessCancelled {
                    guard try await self.coverOwner(entry, in: library) === owner else { throw AppError.accessRestricted }
                    let candidates = try await source.artworkCandidates()
                    try Task.checkCancellation()
                    guard try await self.coverOwner(entry, in: library) === owner else { throw AppError.accessRestricted }
                    return try await self.compose(candidates, library: library)
                }
                guard try self.coverOwner(entry, in: library) === owner else { throw AppError.accessRestricted }
                return cover
            } catch AppError.notFound {
                try Task.checkCancellation()
                self.emptyCovers = self.emptyCovers.filter { $0.value > .now }
                self.emptyCovers[source.cacheIdentity] = .now.advanced(by: .seconds(60))
                throw AppError.notFound
            }
        }
        guard try coverOwner(entry, in: library) === owner else { throw AppError.accessRestricted }
        return image
    }

    @concurrent private func compose(_ candidates: [LibraryArtworkSource.Candidate], library: MacLibrary) async throws -> CGImage {
        let images = await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask {
                    // A cached cover remains visible when the viewer turns on spoiler protection.
                    let item = candidate.item.artworkLookupItem
                    let references = item.kind == .episode
                        ? item.protectedSeriesURLs(portrait: true).map(ArtworkReference.remote) : candidate.references
                    for case let .remote(url) in references.prefix(2) {
                        do {
                            let image = try await self.image(url: url, maxPixels: 360, library: library)
                            if image.width <= image.height || item.isPersonalVideo { return (index, image) }
                        } catch is CancellationError {
                            return (index, nil)
                        } catch {
                            PlozzLog.networking.error("Mac library poster unavailable.")
                        }
                    }
                    return (index, nil)
                }
            }
            var loaded: [(Int, CGImage)] = []
            for await (index, image) in group {
                if let image { loaded.append((index, image)) }
            }
            return loaded.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        guard !images.isEmpty else { throw AppError.notFound }
        let size = LibraryCollage.size
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw AppError.invalidResponse }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        LibraryCollage.draw(images, in: context, dimensions: { CGSize(width: $0.width, height: $0.height) }) { image, rect in
            context.translateBy(x: 0, y: 2 * rect.midY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: rect)
        }
        guard let image = context.makeImage() else { throw AppError.invalidResponse }
        return image
    }

    private nonisolated static let blurContext = CIContext(options: [.cacheIntermediates: false])

    @concurrent private static func decode(_ data: Data, maxPixels: Int, blurred: Bool) async throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: blurred ? 128 : maxPixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw AppError.invalidResponse
        }
        guard blurred else { return image }
        // Never hand the original still to a protected view, even while compositing or resizing.
        let sourceImage = CIImage(cgImage: image)
        let softened = sourceImage.clampedToExtent().applyingGaussianBlur(sigma: 10)
        guard let result = blurContext.createCGImage(softened, from: sourceImage.extent) else { throw AppError.invalidResponse }
        return result
    }
}

struct MacArtwork<Content: View>: View {
    let url: URL?
    var maxPixels = 560
    var blurred = false
    @ViewBuilder let content: (Image?) -> Content
    @Environment(MacSession.self) private var session
    private struct Request: Equatable {
        let url: URL
        let maxPixels: Int
        let blurred: Bool
        let owner: ObjectIdentifier
    }
    @State private var resolved: (Request, Image)?

    var body: some View {
        let library = session.library
        let request = library.flatMap { owner in
            url.map { Request(url: $0, maxPixels: maxPixels, blurred: blurred, owner: ObjectIdentifier(owner)) }
        }
        let visible = resolved?.0 == request ? resolved?.1 : url.flatMap {
            library?.artwork.cached($0, maxPixels: maxPixels, blurred: blurred)
        }
        content(visible)
            .task(id: request) {
                guard let request, let library else { resolved = nil; return }
                guard resolved?.0 != request else { return }
                if let visible { resolved = (request, visible); return }
                do {
                    let image = try await library.artwork.image(url: request.url, maxPixels: maxPixels, library: library,
                                                               blurred: request.blurred)
                    try Task.checkCancellation()
                    guard session.library === library else { return }
                    resolved = (request, Image(decorative: image, scale: 1))
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled { PlozzLog.networking.error("Mac artwork unavailable.") }
                }
            }
    }
}
#endif
