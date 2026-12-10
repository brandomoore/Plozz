/// A studio credited by the active server user in one movie library.
public struct LibraryStudio: Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public protocol LibraryStudioProviding: MediaProvider {
    func studioLibraries() async throws -> [MediaLibrary]
    func movieStudios(matching query: String, in libraryID: String) async throws -> [LibraryStudio]
    func studioMovies(_ studio: LibraryStudio, in libraryID: String, page: PageRequest) async throws -> MediaPage
}

public extension LibraryStudioProviding {
    func studioLibraries() async throws -> [MediaLibrary] { try await libraries() }
}
