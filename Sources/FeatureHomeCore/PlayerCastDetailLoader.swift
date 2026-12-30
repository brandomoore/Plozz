#if canImport(SwiftUI)
import Foundation
import CoreModels
import MetadataKit

@MainActor
public func makeCastDetailLoader(
    for item: MediaItem,
    accounts: [ResolvedAccount],
    metadataLanguage: @escaping @MainActor @Sendable () -> String = { "en" },
    librarySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] }
) -> PlayerCastDetailLoading {
    let sourceAccountID = item.sourceAccountID
    // Person IDs are server-specific. Falling back to the primary account sends the ID to the
    // wrong provider.
    let ownProvider = sourceAccountID.flatMap { id in
        accounts.first(where: { $0.account.id == id })?.provider
    }
    let otherProviders = accounts
        .filter { $0.account.id != sourceAccountID }
        .map(\.provider)
    let playingID = item.id
    let playingTitle = MediaItemIdentity.normalizedTitle(item.title)

    let playingLabel = item.title
    let cache = PlayerCastDetailCache()

    return { person in
        let language = metadataLanguage()
        let cacheKey = "\(language)|\(person.id)"
        PersonDiagnostics.emit("cast.open person=\(person.name) in=\(playingLabel)")
        let model = PersonDetailViewModel(
            person: person,
            provider: ownProvider,
            otherProviders: otherProviders,
            biographyProviders: [WikipediaPersonBiographyProvider()],
            creditsProviders: PlayerCastCredits.providers,
            artworkResolver: PlayerCastCredits.artworkResolver,
            includeCredit: { item in
                item.id != playingID
                    && MediaItemIdentity.normalizedTitle(item.title) != playingTitle
            },
            librarySources: librarySources,
            limit: 24
        )
        return AsyncStream { continuation in
            if let cached = cache.value(for: cacheKey), cached.artworkIsComplete {
                PersonDiagnostics.emit("cast.cache-hit person=\(person.name)")
                continuation.yield(cached)
                continuation.finish()
                return
            }
            model.onProgress = { continuation.yield(snapshot(model)) }
            let task = Task { @MainActor in
                await model.updateMetadataLanguage(language)
                await model.load()
                let final = snapshot(model, isComplete: true)
                cache.store(final, for: cacheKey)
                continuation.yield(final)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor
    func snapshot(
        _ model: PersonDetailViewModel,
        isComplete: Bool = false
    ) -> PlayerCastDetail {
        PlayerCastDetail(
            credits: model.creditsAreFinal ? foldDuplicateCredits(model.libraryCredits) : [],
            biography: model.biography,
            lifeSummary: model.lifeSummary,
            isComplete: isComplete
        )
    }
}

private func foldDuplicateCredits(_ items: [MediaItem]) -> [MediaItem] {
    func titleKey(_ item: MediaItem) -> String {
        "\(item.kind.rawValue)|\(MediaItemIdentity.normalizedTitle(item.title))"
    }

    let collapsed: [MediaItem] = TitleDedupe.collapsed(items) { item in
        "\(titleKey(item))|\(item.productionYear.map(String.init) ?? "")"
    }

    let titlesWithAYear = Set(
        collapsed.filter { $0.productionYear != nil }.map(titleKey)
    )
    return collapsed.filter {
        $0.productionYear != nil || !titlesWithAYear.contains(titleKey($0))
    }
}

/// Credits exclude the playing title, so an answer cached for one title is not valid for another.
@MainActor
public final class PlayerCastDetailCache {
    public init() {}
    private var entries: [String: PlayerCastDetail] = [:]

    public func value(for id: String) -> PlayerCastDetail? { entries[id] }

    public func store(_ detail: PlayerCastDetail, for id: String) { entries[id] = detail }
}

public enum PlayerCastCredits {
    public static var providers: [any PersonCreditsProviding] {
        [
            TMDbPersonCreditsProvider(access: MetadataProviderConfig.resolved().tmdb),
            WikidataPersonCreditsProvider(),
            TVmazePersonCreditsProvider(),
        ]
    }

    public static var artworkResolver: any PersonCreditArtworkResolving {
        TMDbPersonCreditArtworkResolver(access: MetadataProviderConfig.resolved().tmdb)
    }
}
#endif
