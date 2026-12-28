import CoreModels
import Foundation

struct SearchStudioFixture: LibraryStudioProviding {
    let kind = ProviderKind.jellyfin
    let session = UserSession(server: .init(id: "fixture", name: "Library",
                                            baseURL: URL(string: "https://studio.example.invalid")!, provider: .jellyfin),
                              userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture")
    let studio = LibraryStudio(id: "studio", name: "Pixar")
    let movie = MediaItem(id: "up", title: "Up", kind: .movie, libraryID: "movies")
    func libraries() async throws -> [MediaLibrary] { [.init(id: "movies", title: "Movies", kind: .movie)] }
    func movieStudios(matching query: String, in libraryID: String) async throws -> [LibraryStudio] {
        query == studio.name && libraryID == movie.libraryID ? [studio] : []
    }
    func studioMovies(_ studio: LibraryStudio, in libraryID: String, page: PageRequest) async throws -> MediaPage {
        guard studio == self.studio, libraryID == movie.libraryID, page.startIndex == 0 else { throw AppError.invalidResponse }
        return .init(items: [movie], startIndex: 0, totalCount: 1)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem {
        guard id == movie.id else { throw AppError.notFound }
        return movie
    }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
