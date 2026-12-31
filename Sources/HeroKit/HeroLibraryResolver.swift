import CoreModels
import CoreNetworking
import Foundation

package struct HeroLibraryResolver: Sendable {
    private struct LookupKey: Hashable, Sendable {
        let accountID: String
        let itemID: String
    }

    private struct LookupResult: Sendable {
        let key: LookupKey
        let item: MediaItem?
        let failed: Bool
    }

    private let accountsByID: [String: ResolvedAccount]
    private let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    private let allowsDiscovery: @Sendable () async -> Bool
    private static let maximumConcurrentLookups = 4

    package init(
        accounts: [ResolvedAccount],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        allowsDiscovery: @escaping @Sendable () async -> Bool = { true }
    ) {
        accountsByID = Dictionary(
            accounts.map { ($0.account.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.identitySources = identitySources
        self.allowsDiscovery = allowsDiscovery
    }

    package func resolveLibrarySources(
        in candidates: [MediaItem], hideWatched: Bool = false,
        visibility: HomeLibraryVisibility = .default
    ) async -> [MediaItem] {
        guard !Task.isCancelled, await allowsDiscovery() else { return [] }
        let external = candidates.map { candidate in
            var item = Self.publicCandidate(candidate)
            item.availability = candidate.availability ?? .unknown
            item.downloadProgress = candidate.downloadProgress
            item.hasRequestDownloadActivity = candidate.hasRequestDownloadActivity
            return item
        }
        guard !accountsByID.isEmpty else { return external }

        var jobs: [LookupKey] = []
        var scheduled = Set<LookupKey>()
        var indexedLibraries: [LookupKey: Set<String>] = [:]
        let canVerifyPremiere = accountsByID.values.contains { $0.provider is any SeriesPremiereProviding }
        var requiresPremiereProof = Set<Int>()
        let references = external.enumerated().map { index, item -> [LookupKey] in
            guard MediaItemIdentity.hasStrongRetargetIdentity(item) else { return [] }
            var sources = identitySources(item)
            if sources.isEmpty, canVerifyPremiere, item.kind == .series,
               item.productionYear != nil, item.releaseDate != nil {
                var probe = item
                probe.productionYear = nil
                sources = identitySources(probe).filter {
                    accountsByID[$0.accountID]?.provider is any SeriesPremiereProviding
                }
                requiresPremiereProof.insert(index)
            }
            var seen = Set<LookupKey>()
            return sources.compactMap { source in
                guard accountsByID[source.accountID] != nil,
                      source.kind == nil || source.kind == item.kind,
                      !source.itemID.isEmpty else { return nil }
                let key = LookupKey(accountID: source.accountID, itemID: source.itemID)
                if let libraryID = source.libraryID {
                    indexedLibraries[key, default: []].insert(libraryID)
                    guard visibility.isEnabled("\(source.accountID):\(libraryID)") else { return nil }
                }
                guard seen.insert(key).inserted else { return nil }
                if scheduled.insert(key).inserted { jobs.append(key) }
                return key
            }
        }
        let resolved = await resolve(jobs)
        guard !Task.isCancelled, await allowsDiscovery() else { return [] }

        var rejectedIdentity = false
        var result: [MediaItem] = []
        for (index, item) in external.enumerated() {
            guard !Task.isCancelled else { return [] }
            var owned: [MediaItem] = []
            for key in references[index] {
                guard var record = resolved[key], let account = accountsByID[key.accountID] else { continue }
                guard record.id == key.itemID,
                      record.kind == item.kind,
                      record.locallyValidatedPlayableSource,
                      !record.opensExternalSource, !record.isUpcomingUnaired, !record.isTrailer, !record.isExtra,
                      HeroDiscoveryIdentityVerification.matches(item, record),
                      !owned.contains(where: {
                          HeroDiscoveryIdentityVerification.hasConflictingStrongIdentity($0, record)
                      }) else {
                    rejectedIdentity = true
                    continue
                }
                let library = Self.eligibleLibrary(
                    record, key: key, indexedLibraries: indexedLibraries[key] ?? [],
                    visibility: visibility
                )
                guard library.isEligible else { continue }
                if case .streamPointer = record.filePresentationEvidence, record.kind == .movie {
                    guard !Task.isCancelled, await allowsDiscovery() else { return [] }
                    do {
                        let playable = try await account.provider.playbackItem(id: key.itemID)
                        guard playable.id == record.id, playable.kind == record.kind,
                              playable.locallyValidatedPlayableSource, !playable.opensExternalSource,
                              !playable.versions.isEmpty,
                              !HeroDiscoveryIdentityVerification.hasConflictingStrongIdentity(record, playable) else { continue }
                        record.versions = playable.versions
                        record.filePresentationEvidence = playable.filePresentationEvidence
                    } catch {
                        guard !Task.isCancelled else { return [] }
                        PlozzLog.app.error("Discovery could not verify the movie's playback inventory.")
                        continue
                    }
                }
                if requiresPremiereProof.contains(index) {
                    let title = MediaItemIdentity.normalizedTitle(item.title)
                    guard !title.isEmpty, title == MediaItemIdentity.normalizedTitle(record.title),
                          let premiere = item.releaseDate,
                          let provider = account.provider as? any SeriesPremiereProviding,
                          await allowsDiscovery(), !Task.isCancelled else { continue }
                    do {
                        guard try await provider.firstEpisodeAirDate(inSeries: record.id) == premiere else { continue }
                    } catch {
                        guard !Task.isCancelled else { return [] }
                        PlozzLog.app.error("Discovery could not verify the series premiere; ignoring the unverified copy.")
                        continue
                    }
                }
                owned.append(Self.verifiedCopy(record, account: account, libraryID: library.id))
            }
            guard !owned.isEmpty else {
                result.append(item)
                continue
            }
            var merged = MediaItemMerger.mergeGroup(owned)
            for copy in owned {
                merged.fillingMissingPresentation(from: copy)
                Self.fillMissingProviderIDs(on: &merged, from: copy)
            }
            merged.fillingMissingPresentation(from: Self.presentationDonor(item, for: merged))
            Self.fillMissingProviderIDs(on: &merged, from: item)
            merged.discoverySources = HeroDiscoverySource.normalized(
                merged.discoverySources + item.discoverySources
            )
            merged.availability = nil
            merged.downloadProgress = nil
            merged.hasRequestDownloadActivity = nil
            merged.locallyValidatedPlayableSource = true
            let state = MediaItemMerger.unifiedWatchState(from: merged.sources)
            merged.resumePosition = state.resumePosition
            merged.playedPercentage = state.playedPercentage
            merged.unwatchedEpisodeCount = state.unwatchedEpisodeCount
            merged.isPlayed = state.isPlayed
            merged.lastPlayedAt = state.lastPlayedAt
            merged.hasBeenPlayed = owned.contains { $0.hasBeenPlayed || $0.isPlayed }
            if !hideWatched || !merged.hasBeenPlayed { result.append(merged) }
        }
        if rejectedIdentity {
            PlozzLog.app.error("Hero discovery: unverified or conflicting library identity was ignored.")
        }
        guard !Task.isCancelled, await allowsDiscovery() else { return [] }
        return result
    }

    private func resolve(_ jobs: [LookupKey]) async -> [LookupKey: MediaItem] {
        guard !jobs.isEmpty, !Task.isCancelled else { return [:] }
        let accounts = accountsByID
        return await withTaskGroup(of: LookupResult.self) { group in
            var next = 0
            func enqueue(_ key: LookupKey) {
                guard let provider = accounts[key.accountID]?.provider else { return }
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        let item = try await HomeRecommendationScope.$isPreparingHero.withValue(true) {
                            try await provider.item(id: key.itemID)
                        }
                        try Task.checkCancellation()
                        return LookupResult(key: key, item: item, failed: false)
                    } catch {
                        return LookupResult(key: key, item: nil, failed: !Task.isCancelled && !(error is CancellationError))
                    }
                }
            }
            while next < min(Self.maximumConcurrentLookups, jobs.count) {
                enqueue(jobs[next])
                next += 1
            }
            var result: [LookupKey: MediaItem] = [:]
            var hadFailure = false
            while let lookup = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return [:]
                }
                if let item = lookup.item { result[lookup.key] = item }
                hadFailure = hadFailure || lookup.failed
                if next < jobs.count {
                    enqueue(jobs[next])
                    next += 1
                }
            }
            if hadFailure, !Task.isCancelled {
                PlozzLog.app.error("Hero discovery: library verification was unavailable; unverified titles remain external.")
            }
            return result
        }
    }

    package static func publicCandidate(_ item: MediaItem) -> MediaItem {
        var external = item
        external.sourceAccountID = nil
        external.selectedSourceAccountID = nil
        external.explicitSourceSelection = false
        external.artworkSourceAccountIDsByURL = [:]
        external.additionalSourceAccountIDs = []
        external.sources = []
        external.libraryID = nil
        external.mediaInfo = nil
        external.versions = []
        external.selectedVersionID = nil
        external.locallyValidatedPlayableSource = false
        external.availability = .unknown
        external.downloadProgress = nil
        external.hasRequestDownloadActivity = nil
        external.isPlayed = false
        external.hasBeenPlayed = false
        external.resumePosition = nil
        external.playedPercentage = nil
        external.lastPlayedAt = nil
        external.isFavorite = false
        external.discoverySources = HeroDiscoverySource.normalized(external.discoverySources)
        return external
    }

    private static func eligibleLibrary(
        _ record: MediaItem,
        key: LookupKey,
        indexedLibraries: Set<String>,
        visibility: HomeLibraryVisibility
    ) -> (isEligible: Bool, id: String?) {
        if let libraryID = record.libraryID {
            return (visibility.isEnabled("\(key.accountID):\(libraryID)"), libraryID)
        }
        // Sparse detail responses may omit library IDs. Another copy's visible library must
        // not qualify a copy from a disabled library.
        let selfLibraries = record.sources.filter {
            $0.accountID == key.accountID && $0.itemID == key.itemID
                && ($0.kind == nil || $0.kind == record.kind)
        }.compactMap(\.libraryID)
        let known = selfLibraries.isEmpty ? indexedLibraries : Set(selfLibraries)
        guard !known.isEmpty else {
            let requiresProvenance = visibility.disabledKeys.contains {
                $0.hasPrefix("\(key.accountID):")
            }
            return (!requiresProvenance, nil)
        }
        let eligible = known.sorted().first { visibility.isEnabled("\(key.accountID):\($0)") }
        return (eligible != nil, eligible)
    }

    private static func verifiedCopy(
        _ record: MediaItem, account: ResolvedAccount, libraryID: String?
    ) -> MediaItem {
        var owned = record.taggingSource(account.account.id)
        owned.libraryID = libraryID
        owned.additionalSourceAccountIDs = []
        owned.selectedSourceAccountID = nil
        owned.explicitSourceSelection = false
        owned.selectedVersionID = nil
        owned.availability = nil
        owned.downloadProgress = nil
        owned.hasRequestDownloadActivity = nil
        owned.hasBeenPlayed = record.hasBeenPlayed || record.isPlayed
        owned.sources = [MediaSourceRef(
            accountID: account.account.id,
            itemID: record.id,
            libraryID: owned.libraryID,
            kind: record.kind,
            providerKind: account.provider.kind,
            serverName: account.account.server.name,
            accountName: account.account.userName,
            locality: account.provider.connectionLocality,
            versions: record.versions.isEmpty ? [MediaVersion.synthesized(from: record)] : record.versions,
            resumePosition: record.resumePosition,
            playedPercentage: record.playedPercentage,
            isPlayed: record.isPlayed,
            hasBeenPlayed: owned.hasBeenPlayed,
            isFavorite: record.isFavorite,
            lastPlayedAt: record.lastPlayedAt
        )]
        return owned
    }

    private static func presentationDonor(_ external: MediaItem, for owned: MediaItem) -> MediaItem {
        var donor = external
        let hasServerBackdrop = owned.heroBackdropURL != nil || owned.backdropURL != nil
            || owned.fallbackArtworkURL != nil || owned.artworkSelections.contains {
                ($0.placement == .homeHero || $0.placement == .detailBackdrop) && !$0.references.isEmpty
            }
        // A donor's heroBackdropURL takes precedence over the server's backdropURL even
        // when it only fills a nil field.
        if hasServerBackdrop {
            donor.heroBackdropURL = nil
            donor.backdropURL = nil
            donor.fallbackArtworkURL = nil
        }
        donor.artworkSelections = []
        donor.ratings = donor.ratings.filter { rating in
            !owned.ratings.contains { $0.source == rating.source }
        }
        return donor
    }

    private static func fillMissingProviderIDs(on owned: inout MediaItem, from donor: MediaItem) {
        for (key, value) in donor.providerIDs {
            if let namespace = ProviderIDNamespace.allCases.first(where: {
                [key: value].providerID($0) != nil
            }) {
                if owned.providerIDs.providerID(namespace) == nil {
                    owned.providerIDs[namespace.canonicalKey] = value
                }
            } else if !owned.providerIDs.keys.contains(where: {
                $0.caseInsensitiveCompare(key) == .orderedSame
            }) {
                owned.providerIDs[key] = value
            }
        }
    }
}

package func makeHeroLibraryTargetResolver(
    in accounts: [ResolvedAccount],
    identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
    exactCandidate: (@Sendable (ResolvedAccount, MediaItem) async -> MediaItem?)? = nil,
    visibility: @escaping @Sendable () async -> HomeLibraryVisibility = { .default },
    allowsDiscovery: @escaping @Sendable () async -> Bool = { true }
) -> (@Sendable (MediaItem) async -> MediaItem?)? {
    guard !accounts.isEmpty else { return nil }
    let serverInfo = accounts.sourceServerInfo()
    return { item in
        guard !Task.isCancelled, !item.locallyValidatedPlayableSource,
              item.kind == .movie || item.kind == .series,
              MediaItemIdentity.hasStrongRetargetIdentity(item),
              identitySources(item).isEmpty,
              await allowsDiscovery() else { return nil }
        let initialVisibility = await visibility()
        let recovered = await withTaskGroup(of: (Int, MediaItem?).self) { group in
            for (index, account) in accounts.enumerated() {
                group.addTask {
                    let prefix = "\(account.account.id):"
                    let disabled = initialVisibility.disabledKeys.compactMap {
                        $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil
                    }.sorted()
                    let lookup = Task<MediaItem?, Never> {
                        let sources: [MediaSourceRef]
                        if let hit = await exactCandidate?(account, item), !hit.id.isEmpty,
                           hit.locallyValidatedPlayableSource, HeroDiscoveryIdentityVerification.matches(item, hit),
                           hit.libraryID.map({ !disabled.contains($0) }) ?? true {
                            sources = [MediaSourceRef(accountID: account.account.id, itemID: hit.id,
                                                      libraryID: hit.libraryID, kind: hit.kind, providerKind: account.provider.kind)]
                        } else {
                            guard !Task.isCancelled else { return nil }
                            sources = await CrossServerSourceResolver.resolve(
                                primary: item, otherAccountIDs: [account.account.id],
                                search: { _, query in
                                    await searchWithDeadline(
                                        account.provider, query: query, limit: 25, seconds: 4,
                                        excludingLibraries: disabled
                                    )
                                },
                                serverInfo: { serverInfo[$0] }
                            )
                        }
                        guard !Task.isCancelled, !sources.isEmpty else { return nil }
                        let verification = HeroLibraryResolver(
                            accounts: [account], identitySources: { _ in sources },
                            allowsDiscovery: allowsDiscovery
                        )
                        let verified = await verification.resolveLibrarySources(
                            in: [item], visibility: initialVisibility
                        )
                        return verified.first(where: \.locallyValidatedPlayableSource)
                    }
                    let deadline = DispatchWorkItem { lookup.cancel() }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4, execute: deadline)
                    let result = await withTaskCancellationHandler {
                        await lookup.value
                    } onCancel: {
                        lookup.cancel()
                    }
                    deadline.cancel()
                    guard !Task.isCancelled else { return (index, nil) }
                    guard !lookup.isCancelled else {
                        PlozzLog.app.error("Hero library recovery timed out for an account; its copy remains unverified.")
                        return (index, nil)
                    }
                    return (index, result)
                }
            }
            var byIndex: [Int: MediaItem] = [:]
            for await (index, result) in group { byIndex[index] = result }
            return accounts.indices.compactMap { byIndex[$0] }
        }
        guard await allowsDiscovery(), await visibility() == initialVisibility,
              !Task.isCancelled else { return nil }
        var verified: [MediaItem] = []
        for copy in recovered {
            guard !verified.contains(where: {
                HeroDiscoveryIdentityVerification.hasConflictingStrongIdentity($0, copy)
            }) else {
                PlozzLog.app.error("Hero library recovery ignored conflicting cross-account identity.")
                continue
            }
            verified.append(copy)
        }
        guard !verified.isEmpty else { return nil }
        return MediaItemMerger.mergeGroup(verified)
    }
}
