#if os(macOS)
import CoreModels
import SwiftUI

struct MacVideoPlaylistMembers: View {
    let owner: MacLibrary
    let playlist: MediaItem
    @State private var items: [MediaItem] = []
    @State private var total: Int?
    @State private var failure: LocalizedStringResource?
    @Environment(MacSession.self) private var session

    private var current: Bool {
        owner.active && owner.profileID == session.profileID && session.library?.source(playlist.sourceAccountID) === owner
            && owner.authorized && session.unlockRequest == nil
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                if current { MacPageHeader(Text(verbatim: playlist.title), count: total) }
                if current, let total {
                    MacMediaGrid {
                        // Two appearances of one video are different playback destinations.
                        ForEach(items.indices, id: \.self) { index in
                            let item = items[index]
                            MacPoster(item: item, source: item.seasonEpisodeLabel,
                                      captionView: .browse, playlistOrigin: VideoPlaylistPlaybackOrigin(
                                        playlistID: playlist.id, accountID: owner.account.id,
                                        index: index, totalCount: total, item: item
                                      ))
                        }
                    }
                }
                if !current {
                    ContentUnavailableView("Playlist unavailable", systemImage: "list.and.film")
                } else if let failure {
                    MacBrowseFailure(message: failure) { self.failure = nil }
                } else if total == nil || items.count < (total ?? 0) {
                    Group {
                        if items.isEmpty { MacPosterGridLoading() }
                        else { ProgressView().frame(maxWidth: .infinity) }
                    }.task(id: items.count) { await loadMore() }
                } else if items.isEmpty {
                    ContentUnavailableView("No videos", systemImage: "film")
                }
            }.padding(.vertical, MacPageLayout.verticalInset)
        }
    }

    private func loadMore() async {
        let start = items.count
        guard current else { return }
        do {
            let request = PageRequest(startIndex: start)
            let page = try await owner.provider.videoPlaylistMembers(of: playlist.id, page: request)
            try Task.checkCancellation()
            guard current, items.count == start else { return }
            guard page.startIndex == start, page.items.count <= request.limit,
                  page.totalCount >= page.endIndex, !page.items.isEmpty || !page.hasMore,
                  page.items.allSatisfy({ !$0.id.isEmpty && MacPlayerShelves.belongs($0, to: owner.account.id) }) else {
                throw AppError.invalidResponse
            }
            total = page.totalCount
            items += page.items.map { $0.taggingSource(owner.account.id) }
        } catch {
            guard !Task.isCancelled, current else { return }
            failure = (error as? AppError)?.userMessage ?? "Couldn’t load the playlist."
        }
    }
}
#endif
