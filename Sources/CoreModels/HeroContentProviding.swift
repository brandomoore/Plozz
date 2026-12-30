import Foundation

public typealias FeaturedContentProviding = @Sendable (_ limit: Int) async -> [MediaItem]

public struct HeroRandomLibrary: Hashable, Sendable {
    public let accountID: String
    public let libraryID: String
    public let kind: MediaItemKind

    public init(accountID: String, libraryID: String, kind: MediaItemKind) {
        self.accountID = accountID
        self.libraryID = libraryID
        self.kind = kind
    }
}

public typealias RandomLibraryContentProviding = @Sendable (_ libraries: [HeroRandomLibrary], _ limit: Int) async -> [MediaItem]

public typealias HeroCollectionContentProviding = @Sendable (
    _ collection: HeroCollectionSelection, _ limit: Int
) async throws -> MediaPage

public enum HeroCollectionProvider {
    public static let none: HeroCollectionContentProviding = { _, _ in throw AppError.notFound }
}

public enum HeroFeaturedProvider {
    public static let none: FeaturedContentProviding = { _ in [] }
}

public enum HeroRandomProvider {
    public static let none: RandomLibraryContentProviding = { _, _ in [] }
}
