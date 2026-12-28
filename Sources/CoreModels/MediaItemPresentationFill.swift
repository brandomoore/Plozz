import Foundation

public extension MediaItem {
    /// An indexed Discover row can play through its sources without its display
    /// ID being a library ID. Never substitute a sibling for a physical primary.
    var hasLibraryPrimary: Bool {
        locallyValidatedPlayableSource && (sources.isEmpty || sources.contains {
            $0.accountID == sourceAccountID && $0.itemID == id
        })
    }

    func canAdoptWatchlistArtwork(from accountID: String, itemID: String, kind sourceKind: MediaItemKind?) -> Bool {
        guard locallyValidatedPlayableSource, sourceKind == nil || sourceKind == kind else { return false }
        if hasLibraryPrimary {
            return watchlistAliasID != nil && sourceAccountID == accountID && id == itemID
        }
        guard selectedSourceAccountID == nil else { return false }
        return sources.contains {
            $0.accountID == accountID && $0.itemID == itemID && ($0.kind == nil || $0.kind == kind)
                && !rejectedSourceIDs.contains($0.id)
        }
    }

    private mutating func discardCatalogSelections(poster: Bool, backdrop: Bool, logo: Bool) {
        guard !artworkSelections.isEmpty, poster || backdrop || logo else { return }
        artworkSelections = artworkSelections.compactMap { selection in
            let replaced = switch selection.placement {
            case .poster: poster
            case .homeHero, .detailBackdrop, .squareHero: backdrop
            case .logo: logo
            default: false
            }
            guard replaced else { return selection }
            let sidecars = selection.references.filter { if case .networkFile = $0 { true } else { false } }
            return sidecars.isEmpty ? nil : ArtworkSelection(placement: selection.placement, references: sidecars)
        }
    }

    /// Replace only the roles the verified copy supplies. The renderer still
    /// decides between these library candidates and online providers per surface.
    mutating func preferWatchlistArtwork(
        poster: URL?, backdrop: URL?, heroBackdrop: URL? = nil, logo: URL? = nil,
        accountID: String, retainingFallbacks: Bool = false
    ) {
        let priorPoster = posterURL
        let priorBackdrop = heroBackdropURL ?? backdropURL
        if retainingFallbacks {
            for url in [priorPoster, priorBackdrop].compactMap({ $0 }) {
                if let source = artworkMetadataSource(for: url) {
                    recordArtworkMetadataSource(source, for: url)
                }
            }
        }
        if let poster { posterURL = poster }
        if let wide = heroBackdrop ?? backdrop {
            backdropURL = backdrop ?? wide
            heroBackdropURL = wide
        }
        if let logo { logoURL = logo }
        let urls = [poster, backdrop, heroBackdrop, logo].compactMap { $0 }
        for url in urls {
            let key = SyncURLSanitizer.sanitize(url).absoluteString
            artworkSourceAccountIDsByURL[key] = accountID
            artworkMetadataSourcesByURL[key] = .server
        }
        discardCatalogSelections(poster: poster != nil, backdrop: heroBackdrop != nil || backdrop != nil, logo: logo != nil)
        guard retainingFallbacks else { return }
        if let poster, let priorPoster, priorPoster != poster,
           !artworkSelections.contains(where: { $0.placement == .poster }) {
            artworkSelections.append(.init(placement: .poster, references: [.remote(poster), .remote(priorPoster)]))
        }
        if let wide = heroBackdrop ?? backdrop, let priorBackdrop, wide != priorBackdrop {
            for placement in [ArtworkPlacement.homeHero, .detailBackdrop]
                where !artworkSelections.contains(where: { $0.placement == placement }) {
                artworkSelections.append(.init(placement: placement, references: [.remote(wide), .remote(priorBackdrop)]))
            }
        }
    }

    mutating func preferWatchlistArtwork(from library: MediaItem) {
        guard let accountID = library.sourceAccountID else { return }
        let selected = library.artworkReferences(for: .homeHero, preferringLibrarySelection: true)
        let wide: URL?
        if case .remote(let url) = selected.first {
            wide = url
        } else {
            wide = library.libraryArtworkURL(library.heroBackdropURL)
        }
        preferWatchlistArtwork(
            poster: library.libraryArtworkURL(library.posterURL),
            backdrop: library.libraryArtworkURL(library.backdropURL),
            heroBackdrop: wide,
            logo: library.libraryArtworkURL(library.logoURL), accountID: accountID
        )
        for selection in library.artworkSelections {
            let references = library.libraryArtworkReferences(selection.references)
            guard !references.isEmpty else { continue }
            artworkSelections.removeAll { $0.placement == selection.placement }
            artworkSelections.append(.init(placement: selection.placement, references: references))
            for case .remote(let url) in references {
                recordArtworkMetadataSource(library.artworkMetadataSource(for: url) ?? .server, for: url)
                recordArtworkSource(accountID: library.artworkSourceAccountID(for: url) ?? accountID, for: [url])
            }
        }
    }

    /// A fresh server-selected list is authoritative, including an empty list.
    mutating func mergeHydratedRatings(from full: MediaItem) {
        if full.usesProviderRatings || (!usesProviderRatings && ratings.isEmpty) {
            ratings = full.ratings
            usesProviderRatings = full.usesProviderRatings
        }
    }

    /// Take from `donor` whatever this copy lacks, changing nothing it already has.
    ///
    /// The other half of folding duplicates. ``MediaItemMerger`` decides identity —
    /// which copy is primary, which servers it lives on, the union of its ids — but
    /// deliberately does not reach into presentation. Two descriptions of one title
    /// are rarely complete in the same places: one server has the overview and no
    /// artwork, another the reverse, and a credits provider may have a poster and
    /// nothing else. Showing the first and discarding the rest is how a row ends up
    /// with grey tiles beside copies that had art all along.
    ///
    /// Lived in `HeroCurator` as a private helper, which meant only the hero
    /// benefited; it is a property of merging two `MediaItem`s, so it belongs here
    /// where every fold can use it.
    mutating func fillingMissingPresentation(from donor: MediaItem) {
        var adoptedArtwork: [URL] = []
        discoverySources = HeroDiscoverySource.normalized(discoverySources + donor.discoverySources)
        discoveryURLs = HeroDiscoverySource.validatedURLs(
            HeroDiscoverySource.validatedURLs(discoveryURLs)
                .merging(HeroDiscoverySource.validatedURLs(donor.discoveryURLs)) { existing, _ in existing }
        )
        if originalTitle?.isEmpty != false { originalTitle = donor.originalTitle }
        if overview?.isEmpty != false { overview = donor.overview }
        if seriesSynopsis?.matches(self) != true,
           let synopsis = donor.seriesSynopsis, synopsis.matches(self) {
            seriesSynopsis = synopsis
        }
        if productionYear == nil { productionYear = donor.productionYear }
        if releaseDate == nil { releaseDate = donor.releaseDate }
        if officialRating?.isEmpty != false {
            officialRating = donor.officialRating
        }
        if familyGuidance == nil { familyGuidance = donor.familyGuidance }
        if genres.isEmpty { genres = donor.genres }
        if people.isEmpty {
            people = donor.people
            adoptedArtwork.append(
                contentsOf: donor.people.compactMap(\.imageURL)
            )
        }
        if studios.isEmpty { studios = donor.studios }
        if tags.isEmpty { tags = donor.tags }
        if taglines.isEmpty { taglines = donor.taglines }
        if runtime == nil { runtime = donor.runtime }
        if posterURL == nil, let donated = donor.posterURL {
            posterURL = donated
            adoptedArtwork.append(donated)
        }
        if seriesPosterURL == nil, let donated = donor.seriesPosterURL {
            seriesPosterURL = donated
            adoptedArtwork.append(donated)
        }
        if backdropURL == nil, let donated = donor.backdropURL {
            backdropURL = donated
            adoptedArtwork.append(donated)
        }
        if heroBackdropURL == nil, let donated = donor.heroBackdropURL {
            heroBackdropURL = donated
            adoptedArtwork.append(donated)
        }
        if fallbackArtworkURL == nil,
           let donated = donor.fallbackArtworkURL {
            fallbackArtworkURL = donated
            adoptedArtwork.append(donated)
        }
        if logoURL == nil, let donated = donor.logoURL {
            logoURL = donated
            adoptedArtwork.append(donated)
        }
        if !usesProviderRatings {
            if donor.usesProviderRatings {
                if ratings.isEmpty {
                    ratings = donor.ratings
                    usesProviderRatings = true
                }
            } else {
                ratings = ratings.mergedWithAuthoritative(donor.ratings)
            }
        }
        if artworkSelections.isEmpty, !donor.artworkSelections.isEmpty {
            artworkSelections = donor.artworkSelections
            // A server with one image may have no typed selections. Filling
            // those from the old slide must not put catalog art back on top.
            if watchlistAliasID != nil {
                let poster = posterURL.flatMap { artworkMetadataSource(for: $0) } == .server
                let wide = (heroBackdropURL ?? backdropURL).flatMap { artworkMetadataSource(for: $0) } == .server
                let logo = logoURL.flatMap { artworkMetadataSource(for: $0) } == .server
                discardCatalogSelections(poster: poster, backdrop: wide, logo: logo)
            }
            adoptedArtwork.append(contentsOf: artworkSelections
                .flatMap(\.references)
                .compactMap { reference in
                    guard case .remote(let url) = reference else { return nil }
                    return url
                })
        }
        for url in adoptedArtwork {
            recordArtworkMetadataSource(donor.artworkMetadataSource(for: url) ?? .server, for: url)
            if let accountID = donor.artworkSourceAccountID(for: url)
                ?? donor.sourceAccountID {
                recordArtworkSource(accountID: accountID, for: [url])
            }
        }
        if availability == nil { availability = donor.availability }
        if downloadProgress == nil { downloadProgress = donor.downloadProgress }
        if hasRequestDownloadActivity == nil { hasRequestDownloadActivity = donor.hasRequestDownloadActivity }
        if mediaInfo == nil { mediaInfo = donor.mediaInfo }
    }
}
