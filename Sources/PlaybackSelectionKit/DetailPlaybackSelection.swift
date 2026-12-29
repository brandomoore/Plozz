import Foundation
import CoreModels

/// Platform-neutral detail-page server and media-version selection.
public enum DetailPlaybackSelection {
    /// One synchronous selection for picker presentation and Play. Recompute from
    /// current model state at activation; this is neither cached state nor authorization.
    public struct Resolution: Sendable {
        public let serverChoices: [MediaSourceRef]
        public let source: MediaSourceRef?
        public let versions: [MediaVersion]
        public let selectedVersionID: String?
        fileprivate let item: MediaItem
        fileprivate let sources: [MediaSourceRef]
        fileprivate let explicitSource: Bool
        fileprivate let explicitVersion: Bool

        /// Routing is deferred so presenting picker options does not construct
        /// a playback item or reconcile resume state.
        public var playItem: MediaItem {
            DetailPlaybackSelection.playItem(
                for: item, sources: sources, activeAccountID: source?.accountID,
                versionID: selectedVersionID, explicit: explicitSource,
                explicitVersion: explicitVersion
            )
        }
    }

    public static func resolve(
        for item: MediaItem,
        sources: [MediaSourceRef],
        sourceOverride: String?,
        versionOverride: String?,
        libraryOrigin: String?,
        isLibraryOriginPinned: Bool,
        preferences: any VersionPreferenceStoring,
        capabilities: MediaCapabilities
    ) -> Resolution {
        let source = preferredSource(
            sourceOverride: sourceOverride,
            libraryOrigin: libraryOrigin,
            itemSourceAccountID: item.sourceAccountID,
            sources: sources,
            capabilities: capabilities,
            openingSource: item.editionOpeningSource
        )
        let versions = versions(for: item, sources: sources, activeAccountID: source?.accountID)
        let versionID = preferredVersionID(
            for: item, versions: versions, versionOverride: versionOverride,
            preferences: preferences, capabilities: capabilities, sources: sources
        )
        return Resolution(
            serverChoices: serverChoices(from: sources),
            source: source,
            versions: versions,
            selectedVersionID: versionID,
            item: item,
            sources: sources,
            explicitSource: isLibraryOriginPinned || sourceOverride != nil || versionOverride != nil,
            explicitVersion: versionOverride != nil || item.explicitVersionSelection
        )
    }

    public static func resumeItem(for item: MediaItem, in continueWatching: [MediaItem]) -> MediaItem? {
        guard let account = item.sourceAccountID else { return nil }
        return continueWatching.first { candidate in
            guard candidate.sourceAccountID == account,
                  candidate.locallyValidatedPlayableSource else { return false }
            if item.kind == .series {
                return candidate.kind == .episode && candidate.seriesID == item.id
            }
            return candidate.kind == item.kind && candidate.id == item.id
        }
    }

    public static func applyingResumeItem(_ resume: MediaItem?, to item: MediaItem) -> MediaItem {
        guard let resume,
              resume.id == item.id,
              resume.kind == item.kind,
              resume.sourceAccountID == item.sourceAccountID else { return item }
        var copy = item
        copy.resumePosition = resume.resumePosition
        copy.playedPercentage = resume.playedPercentage
        copy.unwatchedEpisodeCount = resume.unwatchedEpisodeCount
        copy.isPlayed = resume.isPlayed
        copy.hasBeenPlayed = resume.hasBeenPlayed
        copy.lastPlayedAt = resume.lastPlayedAt
        if copy.runtime == nil { copy.runtime = resume.runtime }
        return copy
    }

    public static func serverChoices(from sources: [MediaSourceRef]) -> [MediaSourceRef] {
        var seen = Set<String>()
        return sources.filter { seen.insert($0.accountID).inserted }
    }

    public static func preferredSource(
        sourceOverride: String?,
        libraryOrigin: String?,
        itemSourceAccountID: String?,
        sources: [MediaSourceRef],
        capabilities: MediaCapabilities,
        openingSource: MediaItemSourceIdentity? = nil
    ) -> MediaSourceRef? {
        let choices = serverChoices(from: sources)
        guard choices.count > 1 || sources.count > 1 else { return nil }
        if let sourceOverride,
           let match = choices.first(where: { $0.accountID == sourceOverride }) {
            return match
        }
        if let openingSource,
           let match = sources.first(where: {
               $0.accountID == openingSource.accountID && $0.itemID == openingSource.itemID
           }) {
            return match
        }
        if let libraryOrigin,
           let match = choices.first(where: { $0.accountID == libraryOrigin }) {
            return match
        }
        return CrossSourceSelector.bestSelection(
            from: choices,
            capabilities: capabilities,
            preferring: itemSourceAccountID
        )?.source ?? choices.first ?? sources.first
    }

    public static func versions(
        for item: MediaItem,
        sources: [MediaSourceRef],
        activeAccountID: String?
    ) -> [MediaVersion] {
        let inventory = providerOrderedVersions(for: item, sources: sources, activeAccountID: activeAccountID)
        // Separate single-file items discovered by Plozz have no provider version order.
        if inventory.count > 1, inventory.allSatisfy({ $0.playbackMediaSourceID == nil }) {
            return inventory.sortedForPicker()
        }
        return inventory
    }

    private static func providerOrderedVersions(
        for item: MediaItem, sources: [MediaSourceRef], activeAccountID: String?
    ) -> [MediaVersion] {
        guard let activeAccountID else { return item.versions }
        let active = sources.filter {
            $0.accountID == activeAccountID && ($0.kind == nil || $0.kind == item.kind)
        }
        guard !active.isEmpty else { return item.versions }
        // Keep each item's inventory intact, with the opened item's files ahead of discovered editions.
        let ordered = active.filter { $0.itemID == item.id } + active.filter { $0.itemID != item.id }
        let versions = ordered.flatMap { source -> [MediaVersion] in
            guard source.versions.isEmpty,
                  source.itemID == item.id, source.accountID == item.sourceAccountID else {
                return source.selectableVersions
            }
            let own = item.versions.isEmpty ? [MediaVersion.synthesized(from: item)] : item.versions
            return own.map {
                $0.qualified(accountID: source.accountID, itemID: source.itemID, edition: item.edition)
            }
        }
        return versions.isEmpty ? item.versions : versions
    }

    public static func preferredVersionID(
        for item: MediaItem,
        versions: [MediaVersion],
        versionOverride: String?,
        preferences: any VersionPreferenceStoring,
        capabilities: MediaCapabilities,
        mode: PlaybackVersionSelectionMode? = nil,
        sources: [MediaSourceRef]? = nil
    ) -> String? {
        let mode = mode ?? preferences.selectionMode
        guard versions.count > 1 || ((mode == .serverOrder || item.explicitVersionSelection) && !versions.isEmpty) else { return nil }
        if let versionOverride, let selected = matchingVersion(versionOverride, in: versions, for: item) {
            return selected.id
        }
        if item.explicitVersionSelection || (item.kind != .episode && mode != .serverOrder) {
            let owned = item.explicitVersionSelection ? versions.filter {
                ($0.sourceAccountID == nil || $0.sourceAccountID == item.sourceAccountID)
                    && ($0.sourceItemID == nil || $0.sourceItemID == item.id)
            } : versions
            if let selectedID = item.selectedVersionID,
               let selected = matchingVersion(selectedID, in: owned, for: item) {
                return selected.id
            }
            if item.explicitVersionSelection, item.selectedVersionID == nil {
                return owned.first { !$0.isExternalSource }?.id
            }
        }
        var candidates: [MediaVersion]
        if let opening = item.editionOpeningSource {
            let editionVersions = versions.filter { version in
                if let account = version.sourceAccountID, let id = version.sourceItemID {
                    return account == opening.accountID && id == opening.itemID
                }
                return opening.matches(item)
            }
            candidates = editionVersions.isEmpty ? versions : editionVersions
        } else {
            candidates = versions
        }
        if mode == .serverOrder {
            let ordered = providerOrderedVersions(
                for: item, sources: sources ?? item.sources,
                activeAccountID: candidates.first?.sourceAccountID ?? item.sourceAccountID
            )
            for version in ordered where !version.isExternalSource {
                if let match = matchingVersion(version.id, in: candidates, for: item) {
                    return match.id
                }
            }
            return nil
        }
        candidates = episodeCandidates(for: item, in: candidates, recovering: false)
        if item.kind == .episode, !item.explicitVersionSelection, let selectedID = item.selectedVersionID,
           let selected = matchingVersion(selectedID, in: candidates, for: item) {
            return selected.id
        }
        let key = versionPreferenceKey(for: item)
        // An exact file id, but ONLY for a title whose key is its own — a movie
        // you return to, where that id IS the choice.
        //
        // Deliberately skipped for an episode. Its key is the SERIES', so the id
        // stored there is one episode's file: replaying that episode matched the
        // id and returned it, while every other episode fell through to the shape
        // below. One episode played the old pick forever and the rest played the
        // remembered kind — the same show behaving two different ways depending
        // on which episode you happened to have chosen from.
        //
        // A file id cannot express "play this show like that", so for a series it
        // is not consulted at all; the descriptor is the only honest answer.
        let remembersChoice = preferences.shouldRememberVersion(for: item)
        if remembersChoice, item.seriesID == nil {
            let remembered = preferences.preferredVersionID(forTitle: key)
            if let remembered, let selected = matchingVersion(remembered, in: candidates, for: item) {
                return selected.id
            }
        }
        // Otherwise the remembered SHAPE. This is what carries a choice across a
        // series: every episode's files have their own provider ids, so the id
        // above can never match another episode — only "2160p Dolby Vision
        // Bluray" can. Falls through when nothing is close enough, because
        // forcing a bad match is worse than the device-recommended pick.
        // Legacy unqualified ids cannot prove ownership across servers that reuse
        // numeric ids. Their portable descriptors remain useful during migration.
        let descriptor = remembersChoice
            ? preferences.preferredVersionDescriptor(forTitle: key)
                ?? preferences.preferredVersionDescriptor(forTitle: item.seriesID ?? item.id)
            : nil
        if let descriptor,
           let match = candidates.bestMatch(for: descriptor) {
            return match.id
        }
        return reliableCandidates(candidates).recommendedSelection(
            for: capabilities, preferProviderOrderOnTie: true
        )?.id
    }

    static func reliableCandidates(_ matches: [MediaVersion]) -> [MediaVersion] {
        guard matches.count > 1 else { return matches }
        // An uninspected pack can advertise its entire size as a single episode's bitrate.
        let playable = matches.filter { !$0.isExternalSource }
        guard playable.count > 1 else { return matches }
        let credible = playable.filter { version in
            guard let seconds = version.duration, seconds >= 600,
                  let bytes = version.sizeBytes, bytes > 0,
                  version.sourceMetadata?.video?.frameRate == nil else { return true }
            let bytesPerSecond = Double(bytes) / seconds
            return bytesPerSecond >= 1_000 && bytesPerSecond <= 25_000_000
        }
        let pool = credible.isEmpty ? playable : credible
        let measured = Set(pool.compactMap { version -> Int? in
            guard (version.sourceMetadata?.video?.frameRate ?? 0) > 0,
                  (version.sourceMetadata?.audio?.sampleRate ?? 0) > 0 else { return nil }
            return version.height
        })
        guard !measured.isEmpty else { return pool }
        return pool.filter { version in
            guard let height = version.height, measured.contains(height) else { return true }
            return version.sourceMetadata?.video?.frameRate != nil || version.sourceMetadata?.audio?.sampleRate != nil
                || version.sourceMetadata?.video?.bitrate != nil
        }
    }

    // A provider may return a movie, extras, or an entire season alongside the episode.
    // Only narrow the inventory on positive evidence; opaque names and alternate
    // numbering schemes must still work. Never change picker or server order.
    private static let episodeMarker = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\d])S(\d{1,4})[^\p{L}\d\r\n]*E(\d{1,5})(?!\d)((?:[-–]E?|E)\d+)?"#
    )

    static func episodeCandidates(
        for item: MediaItem, in versions: [MediaVersion], recovering: Bool
    ) -> [MediaVersion] {
        guard item.kind == .episode, let episodeMarker,
              let season = item.seasonNumber, let episode = item.episodeNumber,
              item.episodeNumberEnd == nil || item.episodeNumberEnd == episode else {
            return recovering && item.kind == .episode ? [] : versions
        }
        let series = MediaItemIdentity.normalizedTitle(item.parentTitle ?? "")
        let episodeTitle = MediaItemIdentity.normalizedTitle(item.title)
        var matches = [MediaVersion]()
        var seriesMatches = [MediaVersion]()
        for version in versions where !version.isExternalSource {
            if let file = version.fileName, file.first?.isNumber == true,
               !episodeTitle.isEmpty, !episodeTitle.hasPrefix("episode "),
               let separator = file.firstIndex(where: { !$0.isNumber }),
               Int(file[..<separator]) == episode,
               MediaItemIdentity.normalizedTitle(String(file[separator...])) == episodeTitle {
                seriesMatches.append(version)
                continue
            }
            for label in [version.fileName, version.name] {
                guard let label,
                      let match = episodeMarker.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)),
                      let seasonRange = Range(match.range(at: 1), in: label),
                      let episodeRange = Range(match.range(at: 2), in: label),
                      let marker = Range(match.range, in: label) else { continue }
                // A filename with explicit coordinates takes precedence over a generated label.
                guard match.range(at: 3).location == NSNotFound,
                      Int(label[seasonRange]) == season, Int(label[episodeRange]) == episode else { break }
                matches.append(version)
                guard !series.isEmpty else { break }
                let prefix = label[..<marker.lowerBound].split(
                    omittingEmptySubsequences: false, whereSeparator: \.isNewline
                ).last ?? ""
                let title = MediaItemIdentity.normalizedTitle(String(prefix))
                if title == series || title.hasSuffix(" " + series) {
                    seriesMatches.append(version)
                }
                break
            }
        }
        if !seriesMatches.isEmpty { return seriesMatches }
        return matches.isEmpty && !recovering ? versions : matches
    }

    /// The item as it should actually be played: the show's remembered version
    /// resolved against THIS item's own files.
    ///
    /// Exists so version resolution can be applied by construction rather than by
    /// remembering. `preferredVersionID` was already shared, but every play path
    /// had to opt in by calling it — and four of them didn't: the tvOS and iOS
    /// episode auto-advance, and both platforms' Continue Watching rows. Each
    /// handed the player an item straight from the provider, so it played the
    /// server default however deliberately the viewer had chosen otherwise, and
    /// the bug had to be found once per path.
    ///
    /// A no-op when the item already carries an explicit choice, or has nothing
    /// to choose between.
    public static func playbackReady(
        _ item: MediaItem,
        preferences: any VersionPreferenceStoring,
        capabilities: MediaCapabilities
    ) -> MediaItem {
        guard item.versions.count > 1, !item.explicitVersionSelection,
              item.selectedVersionID == nil || item.kind == .episode || preferences.selectionMode == .serverOrder
        else { return item }
        guard let id = preferredVersionID(
            for: item,
            versions: item.versions,
            versionOverride: nil,
            preferences: preferences,
            capabilities: capabilities
        ) else { return item }
        return item.selectingVersion(id)
    }

    public static func versionPreferenceKey(for item: MediaItem) -> String {
        let title = item.seriesID ?? item.id
        guard let account = item.sourceAccountID else { return title }
        return "account:\(Data(account.utf8).base64EncodedString()):\(Data(title.utf8).base64EncodedString())"
    }

    private static func matchingVersion(
        _ id: String,
        in versions: [MediaVersion],
        for item: MediaItem
    ) -> MediaVersion? {
        if let exact = versions.first(where: { $0.id == id }) { return exact }
        let matches = versions.filter { version in
            if version.playbackMediaSourceID == id
                || (version.playbackMediaSourceID == nil
                    && version.sourceItemID.map { "synth:\($0)" } == id) {
                return true
            }
            // Reconstruct the qualified identity from proven ownership rather
            // than stripping a saved token down to a potentially colliding id.
            guard let account = version.sourceAccountID ?? item.sourceAccountID else { return false }
            return version.qualified(
                accountID: account,
                itemID: version.sourceItemID ?? item.id
            ).id == id
        }
        return matches.count == 1 ? matches.first : nil
    }

    public static func playItem(
        for item: MediaItem,
        sources: [MediaSourceRef],
        activeAccountID: String?,
        versionID: String?,
        explicit: Bool,
        explicitVersion: Bool? = nil
    ) -> MediaItem {
        var selected = MediaItem.retargetedForPlayback(
            item: item,
            sources: sources,
            activeAccountID: activeAccountID,
            versionID: versionID,
            explicit: explicit || explicitVersion == true
        )
        selected.explicitVersionSelection = (explicitVersion ?? explicit)
            && (selected.explicitVersionSelection || selected.selectedVersionID != nil)
        return selected
    }
}

public func preferredDetailSource(
    sourceOverride: String?,
    libraryOrigin: String?,
    itemSourceAccountID: String?,
    sources: [MediaSourceRef],
    serverChoices: [MediaSourceRef],
    capabilities: MediaCapabilities
) -> MediaSourceRef? {
    DetailPlaybackSelection.preferredSource(
        sourceOverride: sourceOverride,
        libraryOrigin: libraryOrigin,
        itemSourceAccountID: itemSourceAccountID,
        sources: sources.isEmpty ? serverChoices : sources,
        capabilities: capabilities
    )
}
