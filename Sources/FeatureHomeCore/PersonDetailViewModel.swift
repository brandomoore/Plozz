#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreNetworking
import CoreUI
import MetadataKit

/// The credits a person page can show, and how they were obtained.
///
/// Deliberately server-first. `libraryCredits` comes from the source the person
/// was seen on, using that source's own person id, so it needs no third party,
/// resolves no identities, and every entry is a title the viewer owns and can
/// play. A metadata outage costs this page its biography, not its usefulness.
@MainActor
@Observable
public final class PersonDetailViewModel {
    public enum LoadState: Equatable {
        case loading
        case loaded
        /// The source could not answer. The page still renders its header — the
        /// person's name, role and headshot all arrived with the item they were
        /// listed on, so there is always something to show.
        case unavailable
    }

    public private(set) var state: LoadState = .loading
    public private(set) var libraryCredits: [MediaItem] = []
    /// Whether the credit ORDER is settled.
    ///
    /// The list grows in rungs, and the last rung re-sorts everything by how
    /// prominent the person was. A surface that shows credits the moment they
    /// exist therefore shows them in the wrong order and visibly reshuffles a
    /// second later. Anywhere that cannot afford that — the in-player card,
    /// which the viewer is watching at the moment it happens — waits for this
    /// instead of for the whole load.
    ///
    /// Distinct from "everything finished": the biography can still be in
    /// flight, and it renders in its own place without disturbing the row.
    public private(set) var creditsAreFinal = false
    /// Filled only if the source keeps person records with one. Loaded alongside
    /// the credits and independently of them: a source can answer for one and not
    /// the other, and neither absence should block the other from showing.
    public private(set) var biography: String?
    /// "1937 · Memphis, Tennessee, USA", when a source can say. Independent of
    /// the biography: a source can place someone it cannot describe.
    public private(set) var lifeSummary: String?

    /// Fired after each rung of the ladder lands, so a caller that cannot
    /// observe this object directly can still render progressively.
    ///
    /// The page itself needs no such thing — it observes the properties — but
    /// the in-player card takes a snapshot through a closure, and without this
    /// it could only take one: at the very end, behind the slowest rung.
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
            let hits: [MediaItem]
            if disabled.isEmpty {
                if own { hits = try await provider.items(withPerson: person.id, limit: limit) }
                else { hits = try await provider.items(withPersonNamed: person.name, limit: limit) }
            } else {
                // An unscoped person endpoint can't establish library membership.
                let page = try await provider.searchIncludingCredits(query: person.name, limit: limit, excludingLibraries: disabled)
                hits = page.items.filter { item in
                    item.people.contains { own ? $0.id == person.id : $0.name.localizedCaseInsensitiveCompare(person.name) == .orderedSame }
                }
            }
            guard let accountID else { return hits }
            return hits.map { $0.taggingSource(accountID) }
        }
    }

    private let owningSource: LibrarySource?
    private let searchSources: SearchPersonSources?
    /// The viewer's *other* signed-in servers. Empty for the single-server case,
    /// which is most people — and when it is empty this class does exactly what
    /// it did before, one request, no extra latency.
    private let otherSources: [LibrarySource]
    /// Consulted in order, and only once every server has come back without a
    /// biography. Several rather than one so no single provider is load-bearing:
    /// drop them all and the page still shows who the person is and what the
    /// viewer owns with them.
    private let biographyProviders: [any PersonBiographyProvider]
    /// Consulted only when no server the viewer owns has a single title with
    /// this person. For a share-only library that is always — shares keep no
    /// person records at all — which is the whole reason this rung exists.
    private let creditsProviders: [any PersonCreditsProviding]
    private let artworkResolver: (any PersonCreditArtworkResolving)?
    /// Drops credits the caller does not want counted — in practice the title
    /// currently playing, which every one of its own cast is trivially in.
    ///
    /// Applied HERE rather than by the caller, because the ladder branches on
    /// whether anything was found: filtering afterwards meant the servers always
    /// looked like they had answered (a person is always in what you are
    /// watching), so the rung that exists for when they have not could never
    /// fire.
    private let includeCredit: @Sendable (MediaItem) -> Bool
    /// The viewer's own copies of a title, by strong external id, from the eager
    /// identity index.
    ///
    /// External credits arrive stamped `availability == .unknown` because the
    /// provider that supplied them has no idea what the viewer owns — it is a
    /// statement about TMDb, not about the library. Believing it literally put a
    /// "not in your library" mark on shows the viewer owns, because a server's
    /// person query is the wrong instrument for the question: Jellyfin returns
    /// only titles whose own People list names the person, and a series records
    /// its main cast rather than a guest voice part. For Hugh Jackman that meant
    /// 18 credits back, every one a film and not a single series, while The
    /// Simpsons and Rick and Morty — both owned — came back from TMDb flagged
    /// absent.
    ///
    /// Asking the index by id closes that gap without another network call.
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

    /// Folds the viewer's other servers in, keyed by the person's **name** since
    /// ids do not cross servers.
    ///
    /// Additive only: anything these return is extra, and any that fail simply
    /// contribute nothing. A second server can also supply the biography the
    /// first one lacked, which is how a Plex-sourced person gets one without any
    /// third party being involved.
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
        // A server that had nothing to say about the home source's failure should
        // not leave the page reading "unavailable" when others answered.
        if !merged.isEmpty { state = .loaded }
    }

    /// The keyless biography lookup, started EARLY and consulted late.
    ///
    /// Measured on device: the person's own server answers in 11-28ms, the other
    /// servers in 120-380ms, and Wikipedia in 200-335ms — but Wikipedia is where
    /// the biography actually comes from every single time, because a server
    /// only keeps the bios it happened to download and in practice has none. So
    /// running it strictly last meant waiting 140-400ms for two servers to say
    /// "no" before even starting the request that answers.
    ///
    /// Kicked off alongside them instead, and still consulted only after both
    /// have failed to supply one — the ladder's ORDER of preference is unchanged,
    /// only the order in which the work starts. The cost is one speculative
    /// request on the rare occasion a server does have a biography; it is
    /// keyless, unauthenticated and its result is simply dropped.
    /// STRUCTURED, deliberately — an `async let` owns this, not a `Task`.
    ///
    /// It began as `Task.detached`, which does not inherit cancellation, so
    /// moving to the next face left the previous person's lookup running.
    /// Browsing a cast row therefore left a pile of orphaned requests competing
    /// with the ones that mattered, and on device that starved the server
    /// queries badly enough that one took 19.6 seconds and returned nothing —
    /// an empty pane for an actor with plenty to show. Cancelled with its
    /// parent, abandoning a person abandons their lookup too.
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

    /// Finds artwork for credits that arrived without any, changing nothing else.
    ///
    /// Runs AFTER the order is settled and only ever writes `posterURL`, so the
    /// row cannot reshuffle underneath the viewer. That separation is the whole
    /// design: the obvious way to get artwork was to let the source that has it
    /// reach further down the row, and that was measured making the ranking
    /// worse — Hailee Steinfeld lost Hawkeye, Clancy Brown lost Rick and Morty.
    /// Rank first, decorate second.
    ///
    /// Measured across 600 credits from 50 people spanning film, television,
    /// animation, anime, Korean and Indian cinema: 97% of credits arrive with
    /// artwork and this lifts it to 99.5%. The largest gains are where a keyless
    /// source carried the whole row — Trey Parker 58% to 100%, Shah Rukh Khan
    /// 75% to 100%.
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

    /// How long any one rung gets before the row goes on without it.
    ///
    /// Measured p50 20ms and p90 922ms, against a 12s HTTP timeout — so the
    /// tail here is not a slow answer, it is no answer at all. Waiting the full
    /// timeout held the row for twelve seconds to eventually add nothing.
    ///
    /// Well clear of normal completion, so this never truncates a rung that was
    /// going to answer; it only bounds the case where one never will. These run
    /// concurrently, so capping each one caps the stage.
    private static let rungDeadline: TimeInterval = 4

    /// A rung's credits, or nothing if it takes too long.
    ///
    /// The row is an enhancement rather than the pane's reason for existing:
    /// the viewer already has a face, a name and a biography while this runs.
    /// Nothing here is worth twelve seconds of an empty lane.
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
            // Whichever lands first decides it; the loser is cancelled rather
            // than left running against a pane the viewer may have closed.
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    /// Rewrites an external credit the viewer turns out to own.
    ///
    /// Clears `availability` — the field is what marks a title as discovery, and
    /// keeping it while attaching real sources would leave the item claiming both
    /// — and attaches the index's source refs so the detail page can select a
    /// server and resolve the real library item id (the credit's own id is a
    /// provider id like `tmdb:tv:456`, which no server can load).
    ///
    /// Leaves everything else alone, including artwork and rank: ownership
    /// changes what the viewer can DO with a title, not what it is or how well
    /// known it is.
    private func reconciledWithLibrary(_ item: MediaItem) -> MediaItem {
        // One shared retarget, sharing the Related row's conservative guards: this
        // used to accept a credit with no strong external id and did not scope the
        // index's sources by kind, so a TMDb integer shared between a movie and a
        // series could attach the wrong work's servers.
        let retargeted = item.retargetedToOwnedLibraryCopy(indexedSources: librarySources)
        return retargeted ?? item
    }

    /// Collapses one work held on several servers into a single credit.
    ///
    /// Keyed on kind+title, deliberately without the year: the year is the field
    /// the servers disagree on, so including it defeats the very merge this is
    /// for. Within a person's credits a genuine collision between two same-named
    /// works of the same kind is rare, and the cost is one row entry rather than
    /// something unplayable — the survivor is still a real library item, and the
    /// detail page's cross-server picker still finds every copy.
    ///
    /// First wins, so the home server's copy stays the one the row routes to, but
    /// it inherits a year or a poster from a later copy when it lacks one: which
    /// server answered first is arbitrary, and a card with no date or no artwork
    /// is not.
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
            // Only replace a catalog spelling, never a custom library title or a
            // merely similar work. The native item still owns navigation and artwork.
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

    /// A provider's family, for telemetry — so a log line says WHICH kind of
    /// server answered, not just that one did.
    private static func kind(of provider: any MediaProvider) -> String {
        String(describing: type(of: provider))
            .replacingOccurrences(of: "Provider", with: "")
    }

    /// Collapses duplicates within ONE server's answer.
    ///
    /// The cross-server merge deduped every server's list against the first
    /// one's, but the first one's was taken raw — so a title a single server
    /// returned twice was never checked against itself and reached the row as two
    /// posters. Ryan Reynolds showed Deadpool and Deadpool 2 twice each for
    /// exactly this reason: both copies carried an identical
    /// `movie|deadpool 2|2018` key, so they had simply never been compared.
    ///
    /// A server legitimately returns the same work more than once — the same film
    /// in two libraries, or as separate versions/editions — and for a credits row
    /// those are one title.
    ///
    /// Keeps the first occurrence so the server's own ordering survives, but
    /// takes a later copy's artwork if the winner had none: which duplicate came
    /// first is arbitrary, and a poster is not.
    static func collapsingDuplicates(_ items: [MediaItem]) -> [MediaItem] {
        // Strong external identity is handled by the shared `TitleDedupe`, which also
        // applies the merge split guard; `dedupeKey` supplies only this row's weak
        // policy. Adding the strong half fixes the case a pure title compare could
        // never see: the same film catalogued under two localized titles, which both
        // servers agree is `imdb:tt…`.
        TitleDedupe.collapsed(items, weakKey: dedupeKey)
    }

    /// This row's **weak** policy — the strong-identity half lives in the shared
    /// ``TitleDedupe``.
    ///
    /// Title+year rather than external ids: this is a display row, the two copies
    /// are interchangeable for the viewer, and being wrong costs a duplicate
    /// poster rather than the wrong thing playing — which is why this can be
    /// looser than `RelatedTitleMatcher`, where a false match means the wrong
    /// show starts.
    private static func dedupeKey(_ item: MediaItem) -> String? {
        let title = MediaItemIdentity.normalizedTitle(item.title)
        guard let year = item.productionYear else {
            // No year is not evidence of sameness. Two different films can share a
            // normalized title, and collapsing them would silently remove one the
            // viewer owns — a worse outcome than the duplicate poster this exists
            // to prevent. No weak key at all, so only a shared strong id merges it.
            return nil
        }
        return "\(item.kind.rawValue)|\(title)|\(year)"
    }

    public func load() async {
        guard state == .loading else {
            // A retained page can reappear after its external lookup was cancelled.
            if serverCredits != nil, !creditsAreFinal { await refreshKnownFor() }
            return
        }
        defer { if serverCredits == nil { creditsAreFinal = true } }
        let started = Date()
        func elapsed(_ from: Date) -> Int { Int(Date().timeIntervalSince(from) * 1000) }
        // In flight while the servers are asked, and cancelled with this task if
        // the viewer moves on; see the method.
        let loadingLanguage = metadataLanguage
        async let externalBiography = fetchExternalBiography(language: loadingLanguage)
        // No OWNING server is not the end of the lookup.
        //
        // A person reached from a discovery title — a cast face on a show nobody
        // has — has no owning account, so `provider` is nil. This used to return
        // immediately, which skipped both the viewer's OTHER servers and the
        // external credit rungs, and the page then said "nothing else in your
        // library with <name>" about an actor whose work the viewer owns plenty
        // of. It had simply never asked. The remaining stages key off the
        // person's NAME, not a server-specific id, so they work perfectly well
        // without one.
        var items: [MediaItem]?
        if let owningSource {
            let provider = owningSource.provider
            // The person's own server, asked by its own exact id. Independent and
            // separately fallible from the biography: a source can list credits and
            // keep no person record, or the reverse, and neither absence should
            // suppress the other.
            async let credits = try? owningSource.credits(person, own: true, limit: limit)
            async let record = try? provider.person(id: person.id)

            // `try?` over an already-Optional return nests the optionals, so flatten
            // both once: "the call failed" and "the source had nothing" mean the same
            // thing to this page.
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
            // Nothing owned yet, but nothing failed either — the later stages
            // decide what this page can show.
            state = .unavailable
            PersonDiagnostics.emit(
                "person.own name=\(person.name) provider=none "
                + "result=no-owning-server ms=\(elapsed(started))"
            )
        }
        onProgress?()

        if Task.isCancelled { return }

        // The source's own global handle, where it keeps one. Plex is the only
        // provider that does, and for a Plex-sourced person this is the sole
        // route to a biography — the server itself has no person records at
        // all, only actor tags on titles.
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

        // Render what the home server gave us before consulting anyone else, so
        // time-to-content never depends on how many servers are signed in.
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
        // Servers still win: this is only consulted because none had one.
        if biography == nil, let external, !external.isEmpty {
            biography = external
            biographyIsExternal = true
        }
        PersonDiagnostics.emit(
            "person.external name=\(person.name) "
            + "bio=\(biography == nil ? "MISS" : "hit") waited=\(elapsed(stage))"
        )
        onProgress?()
        // What they are KNOWN FOR, always — not only when the viewer's servers
        // came up empty.
        //
        // Someone opens this pane because they half-recognise a face, and the
        // answer is whatever that person is famous for; whether the viewer
        // happens to own it is a detail of their library, not of the question.
        // Asking only on failure meant the row showed a character actor's two
        // obscure titles and hid the one everybody knows them from.
        //
        // Owned copies still win on collision: they are merged in FIRST and
        // dedupe keeps the local entry, so a title held locally stays playable
        // and appears once.
        //
        // Winning the collision is NOT the same as leading the row, and
        // conflating the two was a real bug: because owned titles were merged
        // first they also came first, so the library decided the order. Martin
        // Freeman opened on Wakanda Forever, Black Panther and Civil War —
        // every one of them owned, none of them what he is known for — while
        // Sherlock and The Hobbit sat off the end of the row. Ownership is a
        // fact about the viewer's disk, not about the actor, so the ranking
        // below is applied after the merge and independently of it.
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
