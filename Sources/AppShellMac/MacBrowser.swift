#if os(macOS)
import CoreModels
import SwiftUI

struct MacBrowser: View {
    enum Destination: Hashable {
        case home, search, library(String)
    }

    let library: MacLibrary
    @Environment(MacSession.self) private var session
    @State private var selection: Destination? = .home
    @State private var paths: [Destination: [MediaItem]] = [:]

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if library.provider.kind != .subsonic {
                    Label("Home", systemImage: "house").tag(Destination.home)
                    Label("Search", systemImage: "magnifyingglass").tag(Destination.search)
                }
                Section("Libraries") {
                    ForEach(library.libraries) { section in
                        Label(section.title, systemImage: section.isMusic ? "music.note" : section.kind == .series ? "tv" : "film")
                            .tag(Destination.library(section.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 205, max: 300)
            .onChange(of: library.libraries) { _, sections in
                if library.provider.kind == .subsonic, let first = sections.first { selection = .library(first.id) }
            }
            .safeAreaInset(edge: .bottom) {
                Menu(library.account.userName, systemImage: "person.crop.circle") {
                    Button("Open File…") { session.importing = true }
                    SettingsLink()
                    Divider()
                    Button("Sign Out", action: session.disconnect)
                }
                .menuStyle(.borderlessButton).padding()
            }
        } detail: {
            let current = selection ?? .home
            NavigationStack(path: Binding(get: { paths[current] ?? [] }, set: { paths[current] = $0 })) {
                Group {
                    switch current {
                    case .home: MacHome(library: library)
                    case .search: MacSearch(provider: library.provider)
                    case .library(let id):
                        if let section = library.libraries.first(where: { $0.id == id }) {
                            if section.isMusic, let music = library.provider as? any MusicProvider {
                                MacMusic(provider: music, section: section)
                            } else {
                                MacSection(provider: library.provider, section: section)
                            }
                        }
                    }
                }
                .navigationDestination(for: MediaItem.self) { item in
                    MacDetail(provider: library.provider, item: item)
                }
            }
            .id(current)
        }
    }
}

private struct MacHome: View {
    let library: MacLibrary

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if let item = (library.continuing.first ?? library.recent.first) {
                    MacHero(item: item, detail: false)
                }
                if !library.continuing.isEmpty {
                    MacRail(title: "Continue Watching", items: library.continuing)
                }
                if !library.recent.isEmpty {
                    MacRail(title: "Recently Added", items: library.recent)
                }
                if let failure = library.failure {
                    ContentUnavailableView {
                        Text(failure)
                    } actions: {
                        Button("Retry") { library.revision = UUID() }
                    }
                } else if !library.loaded {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                } else if library.continuing.isEmpty && library.recent.isEmpty {
                    ContentUnavailableView("No recent videos", systemImage: "film")
                }
            }.padding(.bottom, 32)
        }
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { library.revision = UUID() }
                .keyboardShortcut("r")
        }
    }
}

private struct MacHero: View {
    let item: MediaItem
    let detail: Bool
    @Environment(MacSession.self) private var session

    var body: some View {
        Color.black.frame(height: 385)
            .overlay {
                MacArtwork(url: item.heroBackdropURL ?? item.backdropURL) { image in
                    image?.resizable().scaledToFill()
                }
            }
            .clipped()
            .overlay(LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 12) {
                    MacArtwork(url: item.logoURL) { image in
                        if let image {
                            image.resizable().scaledToFit().accessibilityLabel(item.title)
                                .transition(.opacity)
                        } else {
                            Text(item.title).font(.largeTitle.bold()).lineLimit(2)
                        }
                    }
                    .transaction { $0.animation = .easeInOut(duration: 0.2) }
                    .frame(maxWidth: 410, maxHeight: 85, alignment: .bottomLeading)
                    HStack {
                        if let year = item.productionYear { Text(verbatim: String(year)) }
                        Text(item.genres.prefix(3).joined(separator: " · "))
                    }.font(.headline)
                    if let summary = item.overview { Text(summary).lineLimit(3).frame(maxWidth: 515, alignment: .leading) }
                    HStack {
                        if [.movie, .episode, .video].contains(item.kind) {
                            Button((item.resumePosition ?? 0) > 0 ? "Resume" : "Play", systemImage: "play.fill") {
                                session.play(item)
                            }.buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                        }
                        if !detail {
                            NavigationLink(value: item) { Label("Details", systemImage: "info.circle") }
                        }
                    }.controlSize(.large)
                }
                .foregroundStyle(.white)
                .padding(32)
            }
    }
}

private struct MacRail: View {
    let title: LocalizedStringResource
    let items: [MediaItem]
    @State private var width: CGFloat = 900

    var body: some View {
        let count = max(2, (width / 170).rounded(.down))
        let cardWidth = max(1, (width - count * 16) / (count + 0.25))
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(items, id: \.stablePresentationID) { item in
                        MacPoster(item: item).frame(width: cardWidth)
                    }
                }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }.padding(.leading, 28)
    }
}

private struct MacPoster: View {
    let item: MediaItem

    var body: some View {
        NavigationLink(value: item) {
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(.quaternary).aspectRatio(2 / 3, contentMode: .fit)
                    .overlay {
                        MacArtwork(url: item.posterURL ?? item.backdropURL) { image in
                            if let image { image.resizable().scaledToFill() }
                            else { Image(systemName: "film").font(.title).foregroundStyle(.secondary) }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let position = item.resumePosition, let duration = item.runtime, duration > 0, position > 0 {
                            ProgressView(value: min(position / duration, 1)).tint(.white).padding(.horizontal, 6)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 12))
                Text(item.title).font(.headline).lineLimit(1)
            }
        }.buttonStyle(.plain)
    }
}

private struct MacGrid: View {
    let items: [MediaItem]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135, maximum: 210), spacing: 16)], spacing: 24) {
            ForEach(items, id: \.stablePresentationID) { MacPoster(item: $0) }
        }.padding(.horizontal, 28)
    }
}

private struct MacSection: View {
    let provider: any MediaProvider
    let section: MediaLibrary
    @State private var items: [MediaItem] = []
    @State private var start = 0
    @State private var more = true
    @State private var failure: LocalizedStringResource?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                Text(section.title).font(.largeTitle.bold()).padding(.horizontal, 28)
                MacGrid(items: items)
                if let failure {
                    Text(failure)
                    Button("Retry") { self.failure = nil }
                } else if more {
                    ProgressView().frame(maxWidth: .infinity).task(id: start) {
                        do {
                            let page = try await provider.items(in: section.id, kind: section.kind, page: .init(startIndex: start))
                            try Task.checkCancellation()
                            var seen = Set(items.map(\.stablePresentationID))
                            items += page.items.filter { seen.insert($0.stablePresentationID).inserted }
                            more = page.hasMore && page.endIndex > start
                            start = page.endIndex
                        } catch {
                            if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load this library." }
                        }
                    }
                } else if items.isEmpty {
                    ContentUnavailableView("No videos", systemImage: "film")
                }
            }.padding(.vertical, 24)
        }
    }
}

private struct MacSearch: View {
    let provider: any MediaProvider
    @State private var query = ""
    @State private var items: [MediaItem] = []
    @State private var loading = false
    @State private var failure: LocalizedStringResource?

    var body: some View {
        ScrollView {
            if loading { ProgressView() }
            else if let failure { Text(failure) }
            else if items.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
            else { MacGrid(items: items).padding(.vertical, 24) }
        }
        .searchable(text: $query, placement: .toolbar)
        .task(id: query) {
            items = []
            failure = nil
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            loading = !term.isEmpty
            guard loading else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                let results = try await provider.search(query: term, limit: 100)
                try Task.checkCancellation()
                items = results
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? AppError)?.userMessage ?? "Search failed."
            }
            loading = false
        }
    }
}

private struct MacDetail: View {
    let provider: any MediaProvider
    let item: MediaItem
    @State private var resolved: MediaItem?
    @State private var children: [MediaItem] = []
    @State private var failure: LocalizedStringResource?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                MacHero(item: resolved ?? item, detail: true)
                if let failure { Text(failure).padding(.horizontal) }
                else if resolved == nil { ProgressView().frame(maxWidth: .infinity) }
                MacGrid(items: children)
            }.padding(.bottom, 28)
        }
        .task(id: item.stablePresentationID) {
            do {
                let full = try await provider.item(id: item.id)
                try Task.checkCancellation()
                resolved = full
                if [.series, .season, .folder, .collection, .playlist].contains(full.kind) {
                    let results = try await provider.children(of: full.id)
                    try Task.checkCancellation()
                    children = results
                }
            } catch {
                if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load details." }
            }
        }
    }
}
#endif
