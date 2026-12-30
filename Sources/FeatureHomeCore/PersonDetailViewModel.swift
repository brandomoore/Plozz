#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreNetworking
import CoreUI
import MetadataKit

@MainActor
@Observable
public final class PersonDetailViewModel {
    public enum LoadState: Equatable {
        case loading
        case loaded
        case unavailable
    }

    public private(set) var state: LoadState = .loading
    public private(set) var libraryCredits: [MediaItem] = []
    public private(set) var creditsAreFinal = false
    public private(set) var biography: String?
    public private(set) var lifeSummary: String?

    public var onProgress: (@MainActor () -> Void)?

    private let person: MediaPerson
    public struct LibrarySource: Sendable {
        fileprivate let provider: any MediaProvider
        fileprivate let accountID: String?
        private let disabled: [String]

        public init(_ account: ResolvedAccount, scope: LibraryMatchScope) {
            provider = account.provider
            accountID = account.account.id
            disabled = scope.disabledLibraryIDs(for: account.account.id)
        }

        fileprivate init(_ provider: any MediaProvider) {
            self.provider = provider
            accountID = nil
            disabled = []
        }

        fileprivate func credits(_ person: MediaPerson, own: Bool, limit: Int) async throws -> [MediaItem] {
            let hits = try await provider.libraryCredits(for: person, own: own, limit: limit, excludingLibraries: disabled)
            guard let accountID else { return hits }
            return hits.map { $0.taggingSource(accountID) }
        }
    }

    private let owningSource: LibrarySource?
    private let searchSources: SearchPersonSources?
    private let otherSources: [LibrarySource]
    private let biographyProviders: [any PersonBiographyProvider]
    private let creditsProviders: [any PersonCreditsProviding]
    private let artworkResolver: (any PersonCreditArtworkResolving)?
    private let includeCredit: @Sendable (MediaItem) -> Bool
    /// Jellyfin can omit guest roles from a series' cast, so a missing person-query result does
    /// not establish that the series is absent from the library.
    private let librarySources: @Sendable (MediaItem) -> [MediaSourceRef]
    private let limit: Int

    public convenience init(
        person: MediaPerson,
        provider: (any MediaProvider)?,
        otherProviders: [any MediaProvider] = [],
        biographyProviders: [any PersonBiographyProvider] = [],
        creditsProviders: [any PersonCreditsProviding] = [],
        artworkResolver: (any PersonCreditArtworkResolving)? = nil,
        includeCredit: @escaping @Sendable (MediaItem) -> Bool = { _ in true },
        librarySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        limit: Int = 40
    ) {
        self.init(person: person, owningSource: provider.map(LibrarySource.init), otherSources: otherProviders.map(LibrarySource.init),
                  biographyProviders: biographyProviders, creditsProviders: creditsProviders, artworkResolver: artworkResolver,
                  includeCredit: includeCredit, librarySources: librarySources, limit: limit)
    }

    public init(
        person: MediaPerson, owningSource: LibrarySource?, otherSources: [LibrarySource],
        searchSources: SearchPersonSources? = nil,
        biographyProviders: [any PersonBiographyProvider] = [],
        creditsProviders: [any PersonCreditsProviding] = [],
        artworkResolver: (any PersonCreditArtworkResolving)? = nil,
        includeCredit: @escaping @Sendable (MediaItem) -> Bool = { _ in true },
        librarySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        limit: Int = 40
    ) {
        self.person = person
        self.owningSource = owningSource
        self.searchSources = searchSources
        self.otherSources = otherSources
        self.biographyProviders = searchSources == nil ? biographyProviders : []
        self.creditsProviders = searchSources == nil ? creditsProviders : creditsProviders.filter {
            searchSources?.tmdbID != nil && $0 is any IdentifiedPersonCreditsProviding
        }
        self.artworkResolver = artworkResolver
        self.includeCredit = includeCredit
        self.librarySources = librarySources
        self.limit = limit
    }

    private func mergeOtherServers() async {
        let person = self.person
        let name = person.name
        guard !name.isEmpty else { return }
        let limit = self.limit

        var merged = libraryCredits
        var seen = Set(merged.map(Self.dedupeKey))

        await withTaskGroup(of: (([MediaItem])?, MediaPerson?).self) { group in
            if let searchSources {
                for source in otherSources + [owningSource].compactMap({ $0 }) {
                    guard let account = source.accountID else { continue }
                    for id in searchSources.nativeIDs[account] ?? [] {
                        if account == owningSource?.accountID && id == person.id { continue }
                        var alias = person
                        alias.id = id
                        group.addTask { [alias] in
                            async let items = try? source.credits(alias, own: true, limit: limit)
                            async let record = try? source.provider.person(id: id)
                            return (await items, await record ?? nil)
                        }
                    }
                }
            } else {
                for other in otherSources {
                    group.addTask {
                        async let items = try? other.credits(person, own: false, limit: limit)
                        async let record = try? other.provider.person(named: name)
                        return (await items, await record ?? nil)
                    }
                }
            }
            for await (items, record) in group {
                if biography == nil {
                    biography = record?.biography.flatMap { $0.isEmpty ? nil : $0 }
                }
                PersonDiagnostics.emit(
                    "person.server name=\(name) items=\(items?.count ?? -1) "
                    + "record=\(record == nil ? "nil" : "yes") "
                    + "bio=\(record?.biography?.isEmpty == false ? "yes" : "no")"
                )
                for item in items ?? [] where includeCredit(item)
                    && (searchSources != nil || seen.insert(Self.dedupeKey(item)).inserted) {
                    merged.append(item)
                }
            }
        }

        libraryCredits = merged
        if !merged.isEmpty { state = .loaded }
    }

    private var metadataLanguage = "en"
    private var nativeBiographyResolved = false
    private var biographyIsExternal = false
    private var serverCredits: [MediaItem]?
    private var creditsRevision = 0

    public func updateMetadataLanguage(_ language: String) async {
        let language = Locale.canonicalLanguageIdentifier(from: language)
        guard metadataLanguage != language else { return }
        metadataLanguage = language
        async let credits: Void = refreshKnownFor()
        await refreshBiography(language: language)
        await credits
    }

    private func refreshBiography(language: String) async {
        guard nativeBiographyResolved, biography == nil || biographyIsExternal else { return }
        biography = nil
        let text = await fetchExternalBiography(language: language)
        guard !Task.isCancelled, metadataLanguage == language else { return }
        biography = text
        biographyIsExternal = text != nil
    }

    private func fetchExternalBiography(language: String) async -> String? {
        guard !biographyProviders.isEmpty else { return nil }
        let name = person.name
        guard !name.isEmpty else { return nil }
        for provider in biographyProviders {
            if Task.isCancelled { return nil }
            if let text = await provider.biography(for: name, role: person.kind, language: language), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private func backfillArtwork(revision: Int) async {
        guard let artworkResolver, !Task.isCancelled else { return }
        let missing = libraryCredits.enumerated().filter { $0.element.posterURL == nil }
        guard !missing.isEmpty else { return }

        let stage = Date()
        let resolved: [(Int, URL?)] = await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, item) in missing {
                let title = item.title
                let year = item.productionYear
                let isSeries = item.kind == .series || item.kind == .episode
                group.addTask {
                    (index, await artworkResolver.posterURL(
                        title: title, year: year, isSeries: isSeries
                    ))
                }
            }
            var found: [(Int, URL?)] = []
            for await result in group { found.append(result) }
            return found
        }
        guard !Task.isCancelled, creditsRevision == revision else { return }

        var updated = libraryCredits
        var filled = 0
        for (index, url) in resolved {
            guard let url, index < updated.count else { continue }
            updated[index].posterURL = url
            filled += 1
        }
        guard filled > 0 else { return }
        libraryCredits = updated
        PersonDiagnostics.emit(
            "person.artwork name=\(person.name) asked=\(missing.count) filled=\(filled) "
            + "ms=\(Int(Date().timeIntervalSince(stage) * 1000))"
        )
        onProgress?()
    }

    private static let rungDeadline: TimeInterval = 4

    private static func creditsBeforeDeadline(
        from provider: any PersonCreditsProviding,
        name: String,
        tmdbID: Int?,
        limit: Int,
        language: String
    ) async -> [PersonCredit] {
        await withTaskGroup(of: [PersonCredit]?.self) { group in
            group.addTask {
                if let tmdbID, let identified = provider as? any IdentifiedPersonCreditsProviding {
                    return await identified.localizedCredits(tmdbPersonID: tmdbID, limit: limit, language: language)
                }
                return await provider.localizedCredits(for: name, limit: limit, language: language)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(rungDeadline * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    private func reconciledWithLibrary(_ item: MediaItem) -> MediaItem {
        // TMDb can assign the same number to a movie and a series, so match the media kind
        // as well as the ID.
        let retargeted = item.retargetedToOwnedLibraryCopy(indexedSources: librarySources)
        return retargeted ?? item
    }

    static func collapsingAcrossServers(_ items: [MediaItem]) -> [MediaItem] {
        TitleDedupe.collapsed(items, policy: .titleIgnoringYear)
    }

    static func rankedCredits(owned: [MediaItem], external: [PersonCredit]) -> [MediaItem] {
        let items = owned + external.map(\.item)
        let groups = TitleDedupe.groups(items, policy: .titleIgnoringYear)
        return groups.map { indices -> (rank: Int, first: Int, item: MediaItem) in
            let first = indices[0]
            let native = indices.prefix { $0 < owned.count }
            var winner = native.count > 1 ? MediaItem.collapsingDedupeGroup(native.map { items[$0] }) : items[first]
            let externalIndices = indices.filter { $0 >= owned.count }
            for index in externalIndices {
                let credit = external[index - owned.count]
                if winner.posterURL == nil { winner.posterURL = credit.item.posterURL }
                if first >= owned.count {
                    for (key, value) in credit.item.providerIDs where winner.providerIDs[key] == nil {
                        winner.providerIDs[key] = value
                    }
                }
            }
            if let credit = externalIndices.lazy.map({ external[$0 - owned.count] }).first(where: {
                $0.preferredTitle != nil && $0.item.providerIDs.providerID(.tmdb) != nil
                    && $0.item.providerIDs.providerID(.tmdb) == winner.providerIDs.providerID(.tmdb)
                    && (winner.title == $0.item.title || winner.title == $0.item.originalTitle)
            }), let title = credit.preferredTitle {
                winner.title = title
            }
            return (externalIndices.first ?? Int.max, first, winner)
        }.sorted { ($0.rank, $0.first) < ($1.rank, $1.first) }.map(\.item)
    }

    private static func kind(of provider: any MediaProvider) -> String {
        String(describing: type(of: provider))
            .replacingOccurrences(of: "Provider", with: "")
    }

    static func collapsingDuplicates(_ items: [MediaItem]) -> [MediaItem] {
        TitleDedupe.collapsed(items, weakKey: dedupeKey)
    }

    private static func dedupeKey(_ item: MediaItem) -> String? {
        let title = MediaItemIdentity.normalizedTitle(item.title)
        guard let year = item.productionYear else {
            return nil
        }
        return "\(item.kind.rawValue)|\(title)|\(year)"
    }

    public func load() async {
        guard state == .loading else {
            if serverCredits != nil, !creditsAreFinal { await refreshKnownFor() }
            return
        }
        defer { if serverCredits == nil { creditsAreFinal = true } }
        let started = Date()
        func elapsed(_ from: Date) -> Int { Int(Date().timeIntervalSince(from) * 1000) }
        let loadingLanguage = metadataLanguage
        async let externalBiography = fetchExternalBiography(language: loadingLanguage)
        var items: [MediaItem]?
        if let owningSource {
            let provider = owningSource.provider
            async let credits = try? owningSource.credits(person, own: true, limit: limit)
            async let record = try? provider.person(id: person.id)

            items = await credits
            let personRecord: MediaPerson? = await record ?? nil

            biography = personRecord?.biography.flatMap { $0.isEmpty ? nil : $0 }
            if let items {
                libraryCredits = Self.collapsingDuplicates(items.filter(includeCredit))
                state = .loaded
            } else {
                state = .unavailable
            }
            PersonDiagnostics.emit(
                "person.own name=\(person.name) provider=\(Self.kind(of: provider)) "
                + "credits=\(items?.count ?? -1) record=\(personRecord == nil ? "nil" : "yes") "
                + "bio=\(biography == nil ? "no" : "yes") ms=\(elapsed(started))"
            )
        } else {
            state = .unavailable
            PersonDiagnostics.emit(
                "person.own name=\(person.name) provider=none "
                + "result=no-owning-server ms=\(elapsed(started))"
            )
        }
        onProgress?()

        if Task.isCancelled { return }

        if biography == nil, let provider = owningSource?.provider,
           let externalID = person.externalID, !externalID.isEmpty {
            let stage = Date()
            let record = await provider.person(externalID: externalID, name: person.name)
            if let text = record?.biography, !text.isEmpty { biography = text }
            if let life = record?.lifeSummary, !life.isEmpty { lifeSummary = life }
            PersonDiagnostics.emit(
                "person.external-id name=\(person.name) "
                + "bio=\(biography == nil ? "MISS" : "hit") ms=\(elapsed(stage))"
            )
            onProgress?()
        }

        if !otherSources.isEmpty || searchSources != nil {
            let stage = Date()
            await mergeOtherServers()
            PersonDiagnostics.emit(
                "person.others name=\(person.name) servers=\(otherSources.count) "
                + "credits=\(libraryCredits.count) bio=\(biography == nil ? "no" : "yes") "
                + "ms=\(elapsed(stage))"
            )
            onProgress?()
        }

        let stage = Date()
        nativeBiographyResolved = true
        var external = await externalBiography
        if loadingLanguage != metadataLanguage {
            let currentLanguage = metadataLanguage
            external = await fetchExternalBiography(language: currentLanguage)
            if currentLanguage != metadataLanguage { external = nil }
        }
        guard !Task.isCancelled else { return }
        if biography == nil, let external, !external.isEmpty {
            biography = external
            biographyIsExternal = true
        }
        PersonDiagnostics.emit(
            "person.external name=\(person.name) "
            + "bio=\(biography == nil ? "MISS" : "hit") waited=\(elapsed(stage))"
        )
        onProgress?()
        if !creditsProviders.isEmpty || searchSources != nil {
            serverCredits = Self.collapsingAcrossServers(libraryCredits)
            await refreshKnownFor()
        }

        PersonDiagnostics.emit(
            "person.done name=\(person.name) credits=\(libraryCredits.count) "
            + "bio=\(biography == nil ? "MISS" : "hit") ms=\(elapsed(started))"
        )
    }

    private func refreshKnownFor() async {
        guard let serverCredits, !Task.isCancelled else { return }
        creditsRevision += 1
        let revision = creditsRevision
        let language = metadataLanguage
        let name = person.name
        let limit = self.limit
        let tmdbID = searchSources?.tmdbID
        let ordered = await withTaskGroup(of: (Int, [PersonCredit]).self) { group in
            for (index, provider) in creditsProviders.enumerated() {
                group.addTask {
                    let started = Date()
                    let credits = await Self.creditsBeforeDeadline(
                        from: provider, name: name, tmdbID: tmdbID, limit: limit, language: language
                    )
                    PersonDiagnostics.emit(
                        "person.credits-rung index=\(index) name=\(name) "
                        + "items=\(credits.count) ms=\(Int(Date().timeIntervalSince(started) * 1000))"
                    )
                    return (index, credits)
                }
            }
            var results = [[PersonCredit]](repeating: [], count: creditsProviders.count)
            for await (index, credits) in group { results[index] = credits }
            return results.flatMap { $0 }.filter { includeCredit($0.item) }
        }
        guard !Task.isCancelled, revision == creditsRevision, language == metadataLanguage else { return }
        let knownFor = (searchSources?.knownFor ?? []).filter(includeCredit).map { PersonCredit(item: $0) }
        libraryCredits = Self.rankedCredits(owned: serverCredits, external: ordered + knownFor).map(reconciledWithLibrary)
        if !libraryCredits.isEmpty { state = .loaded }
        creditsAreFinal = true
        onProgress?()
        await backfillArtwork(revision: revision)
    }
}
#endif
