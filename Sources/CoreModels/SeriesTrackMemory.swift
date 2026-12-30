import Foundation

public struct SeriesTrackMemory: Sendable {
    package let store: (any SeriesTrackPreferenceStoring)?
    let accountFallbackID: String?
    let rememberAudio: Bool
    let rememberSubtitle: Bool
    private let zoomPlatform: VideoZoomDefaults.Platform?

    public struct ReconcileOutcome: Equatable {
        public init() {}
        public fileprivate(set) var importedAudio: RememberedSeriesAudio?
        public fileprivate(set) var shouldReapplyInitialSubtitle: Bool = false
        public fileprivate(set) var importedVideoZoom: VideoZoomPreference?
    }

    public init(store: (any SeriesTrackPreferenceStoring)?, accountFallbackID: String?,
                rememberAudio: Bool, rememberSubtitle: Bool,
                zoomPlatform: VideoZoomDefaults.Platform? = nil) {
        self.store = store
        self.accountFallbackID = accountFallbackID
        self.rememberAudio = rememberAudio
        self.rememberSubtitle = rememberSubtitle
        self.zoomPlatform = zoomPlatform
    }

    // MARK: Key derivation

    public func supportsTitlePreferences(for item: MediaItem) -> Bool {
        !item.isExtra && !item.isTrailer && (item.kind == .movie || item.kind == .episode)
    }

    public func localKey(for item: MediaItem) -> String? {
        guard supportsTitlePreferences(for: item) else { return nil }
        if item.kind == .movie {
            let parts = [item.sourceAccountID ?? accountFallbackID ?? "_", item.id]
            return "movie:local:" + parts.map { "\($0.utf8.count):\($0)" }.joined()
        }
        guard item.kind == .episode, let seriesID = item.seriesID else { return nil }
        return SeriesTrackPreferenceKey.make(
            sourceAccountID: item.sourceAccountID ?? accountFallbackID,
            seriesID: seriesID
        )
    }

    public func crossServerKeys(for item: MediaItem) -> [String] {
        guard supportsTitlePreferences(for: item) else { return [] }
        if item.kind == .movie {
            return MediaItemIdentity.identities(for: item).compactMap {
                guard case let .external(source, value) = $0 else { return nil }
                return "movie:\(source):\(value)"
            }
        }
        guard item.kind == .episode else { return [] }
        return SeriesTrackPreferenceKey.crossServerKeys(providerIDs: item.providerIDs)
    }

    public func preferenceKeys(for item: MediaItem) -> [String] {
        crossServerKeys(for: item) + [localKey(for: item)].compactMap { $0 }
    }

    // MARK: Reads (gated on the toggles)

    public func rememberedAudioLanguage(for item: MediaItem) -> String? {
        guard item.kind == .movie || rememberAudio else { return nil }
        return firstAudio(preferenceKeys(for: item))?.language
    }

    public func rememberedSeriesAudio(for item: MediaItem) -> RememberedSeriesAudio? {
        guard item.kind == .episode, rememberAudio else { return nil }
        return firstAudio(preferenceKeys(for: item))
    }

    public func rememberedMovieAudio(for item: MediaItem) -> RememberedMovieAudio? {
        guard item.kind == .movie, let key = localKey(for: item) else { return nil }
        return store?.preference(forKey: key)?.movieAudio
    }

    package func resolveAudioTrack(in request: inout PlaybackRequest, continuing audio: RememberedSeriesAudio? = nil) {
        request.rememberedMovieAudio = audio == nil ? rememberedMovieAudio(for: request.item) : nil
        request.rememberedSeriesAudio = audio ?? rememberedSeriesAudio(for: request.item)
        let indexed = request.decoderIndexedAudioTracks
        request.preferredAudioTrackID = request.preferredAudioTrack(in: indexed)?.id
            ?? AudioLanguagePolicy.fallbackTrackID(preferredLanguages: request.preferredAudioLanguages, tracks: indexed)
    }

    package func configureAudio(in options: inout StreamingPlaybackOptions, for item: MediaItem,
                                languages: [String], continuing audio: RememberedSeriesAudio? = nil) {
        options.preferredAudioLanguages = languages
        options.rememberedMovieAudio = audio == nil ? rememberedMovieAudio(for: item) : nil
        options.rememberedSeriesAudio = audio ?? rememberedSeriesAudio(for: item)
    }

    public func rememberedSubtitle(for item: MediaItem) -> RememberedSubtitleSelection? {
        guard item.kind == .episode, rememberSubtitle else { return nil }
        return firstSubtitle(preferenceKeys(for: item))
    }

    // MARK: Writes (gated on the toggles)

    public func recordAudioSelection(language: String?, for item: MediaItem) {
        guard item.kind == .movie || rememberAudio, let store,
              let language, !language.isEmpty else { return }
        let normalized = AudioLanguagePolicy.tag(language) ?? language
        for key in preferenceKeys(for: item) {
            store.setAudioLanguage(normalized, forKey: key)
        }
    }

    public func recordAudioSelection(_ track: MediaTrack, for request: PlaybackRequest, providerTrack: MediaTrack?, decoderLocal: Bool) {
        var source = providerTrack
        source?.id = track.id
        let enriched = track.enriched(withProvider: source)
        if request.item.kind == .episode {
            guard rememberAudio, let store else { return }
            let choice = RememberedSeriesAudio(track: enriched)
            for key in preferenceKeys(for: request.item) { store.setSeriesAudio(choice, forKey: key) }
            return
        }
        recordAudioSelection(language: AudioLanguagePolicy.trackLanguage(enriched), for: request.item)
        guard request.item.kind == .movie, let key = localKey(for: request.item) else { return }
        store?.setMovieAudio(RememberedMovieAudio(track: providerTrack ?? track, copyID: request.audioSourceID,
                                                  decoderLocal: decoderLocal), forKey: key)
    }

    public func recordSubtitleSelection(_ selection: RememberedSubtitleSelection?, for item: MediaItem) {
        guard item.kind == .episode, rememberSubtitle, let store, let selection else { return }
        let normalized: RememberedSubtitleSelection
        switch selection {
        case .off:
            normalized = .off
        case .language(let code, let forced):
            normalized = .language(LanguageMatch.normalized(code) ?? code, forced: forced)
        }
        for key in preferenceKeys(for: item) {
            store.setSubtitle(normalized, forKey: key)
        }
    }

    // MARK: Title zoom

    // Unqualified zoom records lack a device type and must not override any platform's default.
    private func zoomKeys(_ keys: [String]) -> [String] {
        guard let zoomPlatform else { return [] }
        return keys.map { "zoom:\(zoomPlatform.rawValue):\($0)" }
    }

    public func rememberedVideoZoom(for item: MediaItem) -> VideoZoomPreference? {
        firstVideoZoom(zoomKeys(preferenceKeys(for: item)))
    }

    public func recordVideoZoom(_ zoom: VideoZoomPreference, for item: MediaItem) {
        for key in zoomKeys(preferenceKeys(for: item)) {
            store?.setVideoZoom(zoom, forKey: key)
        }
    }

    // MARK: Cross-server reconciliation

    public func reconcile(
        item: MediaItem,
        viewerChangedAudio: Bool,
        viewerChangedSubtitle: Bool,
        viewerChangedVideoZoom: Bool = false
    ) -> ReconcileOutcome {
        var outcome = ReconcileOutcome()
        guard let store, item.kind == .episode else { return outcome }
        let crossKeys = crossServerKeys(for: item)
        guard !crossKeys.isEmpty else { return outcome }
        let localKeys = [localKey(for: item)].compactMap { $0 }
        let allKeys = crossKeys + localKeys

        if rememberAudio {
            if viewerChangedAudio {
                if let choice = firstAudio(localKeys) {
                    for key in allKeys { store.setSeriesAudio(choice, forKey: key) }
                }
            } else {
                if let choice = firstAudio(crossKeys), choice != firstAudio(localKeys) {
                    for key in localKeys { store.setSeriesAudio(choice, forKey: key) }
                    outcome.importedAudio = choice
                }
            }
        }

        if rememberSubtitle {
            if viewerChangedSubtitle {
                if let subtitle = firstSubtitle(localKeys) {
                    for key in allKeys { store.setSubtitle(subtitle, forKey: key) }
                }
            } else {
                let localSubtitle = firstSubtitle(localKeys)
                if let crossSubtitle = firstSubtitle(crossKeys),
                   crossSubtitle != localSubtitle {
                    for key in localKeys { store.setSubtitle(crossSubtitle, forKey: key) }
                    outcome.shouldReapplyInitialSubtitle = true
                }
            }
        }

        let localZoomKeys = zoomKeys(localKeys)
        let crossZoomKeys = zoomKeys(crossKeys)
        if viewerChangedVideoZoom {
            if let zoom = firstVideoZoom(localZoomKeys) {
                for key in crossZoomKeys { store.setVideoZoom(zoom, forKey: key) }
            }
        } else if let zoom = firstVideoZoom(crossZoomKeys), zoom != firstVideoZoom(localZoomKeys) {
            for key in localZoomKeys { store.setVideoZoom(zoom, forKey: key) }
            outcome.importedVideoZoom = zoom
        }

        return outcome
    }

    // MARK: Per-field lookups

    private func firstVideoZoom(_ keys: [String]) -> VideoZoomPreference? {
        for key in keys {
            if let zoom = store?.preference(forKey: key)?.videoZoom { return zoom }
        }
        return nil
    }

    private func firstAudio(_ keys: [String]) -> RememberedSeriesAudio? {
        guard let store else { return nil }
        for key in keys {
            guard let preference = store.preference(forKey: key) else { continue }
            if let choice = preference.seriesAudio { return choice }
            if let language = preference.audioLanguage { return .init(language: language) }
        }
        return nil
    }

    private func firstSubtitle(_ keys: [String]) -> RememberedSubtitleSelection? {
        guard let store else { return nil }
        for key in keys {
            if let subtitle = store.preference(forKey: key)?.subtitle { return subtitle }
        }
        return nil
    }
}
