#if os(macOS)
import CoreModels
import CoreNetworking
import SwiftUI

struct MacMusic: View {
    let provider: any MusicProvider
    let section: MediaLibrary
    @State private var albums: [MusicAlbum] = []
    @State private var start = 0
    @State private var more = true
    @State private var failure: LocalizedStringResource?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                Text(section.title).font(.largeTitle.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 18)], spacing: 22) {
                    ForEach(albums) { album in
                        NavigationLink {
                            MacAlbum(provider: provider, album: album)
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
                            let page = try await provider.musicItems(in: "", kind: .album, page: .init(startIndex: start),
                                                                     libraryIDs: [section.id])
                            try Task.checkCancellation()
                            var seen = Set(albums.map(\.id))
                            albums += page.albums.filter { seen.insert($0.id).inserted }
                            more = page.hasMore && page.endIndex > start
                            start = page.endIndex
                        } catch {
                            if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load albums." }
                        }
                    }
                } else if albums.isEmpty {
                    ContentUnavailableView("No albums", systemImage: "music.note")
                }
            }.padding(28)
        }
    }
}

private struct MacAlbum: View {
    let provider: any MusicProvider
    let album: MusicAlbum
    @Environment(MacSession.self) private var session
    @State private var tracks: [MusicTrack]?
    @State private var failure: LocalizedStringResource?

    var body: some View {
        List {
            Text(album.title).font(.largeTitle.bold())
            if let artist = album.artistName { Text(artist).font(.title3) }
            if let tracks {
                ForEach(tracks) { track in
                    Button { session.playTrack(track) } label: {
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
        .task(id: album.id) {
            do {
                let songs = try await provider.tracks(in: album.id)
                try Task.checkCancellation()
                tracks = songs
            } catch {
                if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load songs." }
            }
        }
    }
}

struct MacArtwork<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: (Image?) -> Content
    @Environment(MacSession.self) private var session
    @State private var resolved: Image?

    var body: some View {
        if let url, let reference = AuthenticatedArtworkReference(url: url) {
            content(resolved).task(id: url) {
                resolved = nil
                guard let library = session.library, library.account.id == reference.accountID,
                      library.account.credentialRevision == reference.credentialRevision,
                      let provider = library.provider as? any AuthenticatedArtworkProviding else { return }
                do {
                    let bytes = try await provider.artworkData(for: reference)
                    try Task.checkCancellation()
                    guard session.library === library, let image = NSImage(data: bytes) else { return }
                    resolved = Image(nsImage: image)
                } catch {
                    if !Task.isCancelled { PlozzLog.networking.error("Mac artwork unavailable.") }
                }
            }
        } else {
            AsyncImage(url: url) { phase in content(phase.image) }
        }
    }
}
#endif
