#if canImport(AVFoundation)
import Foundation
import AVFoundation
import CoreModels
import CoreNetworking

@MainActor
protocol SubtitleTrackControllerHost: AnyObject {
    var trackEngine: any VideoEngine { get }
    var trackEngineKind: PlaybackEngineKind { get }
    var trackRequest: PlaybackRequest? { get }
    var trackBehavior: SubtitleBehavior { get }
    var trackControls: PlayerControlsModel { get }
    var trackLiveSubtitles: LiveSubtitleModel { get }
    var trackSubtitleOverlay: SubtitleOverlayLoader { get }
    var trackStyle: SubtitleStyle { get }
    var trackPlozzigenAvailable: Bool { get }
    var trackAppLocale: Locale { get }
    var trackAuthenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? { get }

    func trackApplySubtitleStyle(_ style: SubtitleStyle)
    func trackRememberedSubtitle(for item: MediaItem) -> RememberedSubtitleSelection?
    func trackEffectiveSubtitleRule(for item: MediaItem) -> SubtitlePolicy.Rule
    func trackRecordAudioSelection(_ track: MediaTrack, request: PlaybackRequest?)
    @discardableResult func trackSelectAudioTrack(_ track: MediaTrack) -> Bool
    func trackRecordSubtitleSelection(_ selection: RememberedSubtitleSelection?)
    func trackRefreshSubtitleDelayAvailability()
    func trackPlayResolvedForImageSubtitleSwap(
        _ request: PlaybackRequest, startPosition: TimeInterval
    ) async
}

@MainActor
final class SubtitleTrackController {
    private weak var host: SubtitleTrackControllerHost?

    // MARK: Selection state

    typealias StreamSnapshot = PlaybackTrackSnapshot

    private var activeAudioTrackID: Int? {
        if let request = host?.trackRequest, let streaming = request.serverRenditionAudioOptions {
            return streaming.selectedAudio(in: request.audioTracks)?.id
        }
        return host?.trackEngine.currentAudioTrackID
    }

    func streamSnapshot() -> StreamSnapshot {
        let subtitles = selectableSubtitles
        let tracks = host?.trackEngine.audioTracks ?? []
        var audio = tracks.first { $0.id == selectedAudioTrackID }
        if let host, let request = host.trackRequest, let selected = audio,
           request.independentAudioIDs(engine: host.trackEngineKind) {
            audio = request.providerAudioTrack(for: selected, in: tracks, engine: host.trackEngineKind)
        }
        return StreamSnapshot(audio: audio, selectableSubtitles: subtitles,
                              primaryID: selectedSubtitleTrackID, secondaryID: selectedSecondarySubtitleTrackID)
    }

    func subtitleTrack(id: Int) -> MediaTrack? {
        selectableSubtitles.first { $0.id == id }
    }

    func restoreStreamSnapshot(_ snapshot: StreamSnapshot) -> Bool {
        guard let host, !host.trackEngine.isSessionReloading else { return false }
        func match(_ track: MediaTrack?, in tracks: [MediaTrack]) -> MediaTrack? {
            guard let track else { return nil }
            if track.kind == .audio, let request = host.trackRequest, request.independentAudioIDs(engine: host.trackEngineKind) {
                return request.decoderAudioTrack(for: track, in: tracks)
            }
            return tracks.first { $0.id == track.id && $0.language == track.language }
                ?? tracks.first {
                    LanguageMatch.matches($0.language, track.language)
                        && $0.isForced == track.isForced && $0.isSDHSubtitle == track.isSDHSubtitle
                }
        }
        let engine = host.trackEngine
        if let audio = match(snapshot.audio, in: engine.audioTracks), activeAudioTrackID != audio.id {
            guard host.trackSelectAudioTrack(audio) else { return false }
            selectedAudioTrackID = audio.id
        }
        let confirmed = engine.status == .ready ? host.trackRequest?.subtitleTracks : nil
        let primary = StreamSnapshot.restoreSubtitle(snapshot.primary, in: selectableSubtitles,
                                                     confirmedInventory: confirmed, embedded: match)
        switch primary {
        case .off:
            selectSubtitleOption(id: PlayerTrackOption.offID, userInitiated: false)
        case .select(let track):
            selectSubtitleOption(id: track.id, userInitiated: false)
        case .pending: break
        }
        let secondary = StreamSnapshot.restoreSubtitle(snapshot.secondary, in: eligibleSecondarySubtitleTracks(),
                                                       confirmedInventory: confirmed, embedded: match)
        if case .select(let track) = secondary, track.id != selectedSecondarySubtitleTrackID {
            selectSecondarySubtitleOption(id: track.id)
        } else if secondary == .off, selectedSecondarySubtitleTrackID != nil {
            selectSecondarySubtitleOption(id: PlayerTrackOption.offID)
        }
        return (snapshot.audio == nil || match(snapshot.audio, in: engine.audioTracks) != nil)
            && primary != .pending && secondary != .pending
    }

    private var hotLoadedSubtitleTracks: [MediaTrack] = []
    private var sidecarContext: RemoteSubtitleContext?
    private var nextHotLoadedSubtitleID = 900_000

    private(set) var selectedAudioTrackID: Int?
    private(set) var selectedSubtitleTrackID: Int?
    private(set) var selectedSecondarySubtitleTrackID: Int?

    private var pendingAudioTrackID: Int?

    private var initialSubtitleApplied = false

    private var pendingImageSubtitleMatch: MediaTrack?

    private(set) var viewerChangedAudioThisSession = false
    private(set) var viewerChangedSubtitleThisSession = false

    private var crossServerAudioImport: RememberedSeriesAudio?
    private var lastImportedAudioInventory: [MediaTrack]?

    private var detectedSubtitleLanguages: [Int: String] = [:]
    private var lastAudioTraceSignature: String?

    init(host: SubtitleTrackControllerHost) {
        self.host = host
    }

    // MARK: Detected-language cache (overlay hooks)

    func detectedLanguage(for id: Int) -> String? {
        detectedSubtitleLanguages[id]
    }

    func recordDetectedLanguage(_ language: String, for id: Int) {
        detectedSubtitleLanguages[id] = language
    }

    // MARK: Menu building

    func loadTrackOptions() {
        guard let host else { return }
        guard !host.trackEngine.isSessionReloading else { return }
        host.trackControls.primarySubtitleIsBurnedIn = host.trackRequest?.burnedInSubtitleTrackID != nil
        if let request = host.trackRequest {
            scopeSidecars(to: request)
            if host.trackEngineKind == .plozzigen { registerProviderSidecars(request.subtitleTracks) }
        }
        let engine = host.trackEngine
        if let selected = hotLoadedSubtitleTracks.first(where: { $0.id == selectedSubtitleTrackID }),
           !matchesDiscTitle(selected) {
            selectedSubtitleTrackID = nil
            host.trackSubtitleOverlay.clearPrimary()
        }
        #if canImport(UIKit)
        if let disc = engine.discMenu {
            pendingAudioTrackID = nil
            if disc.hasSubtitleSelection, selectedSubtitleTrackID != disc.subtitleTrackID {
                selectSubtitleOption(id: disc.subtitleTrackID ?? PlayerTrackOption.offID, userInitiated: false)
            }
        }
        #endif
        let providerAudio = host.trackRequest?.audioTracks ?? []
        let providerSubs = host.trackRequest?.subtitleTracks ?? []

        let played = engine.audioTracks
        let audio = host.trackRequest?.enrichedAudioTracks(played, engine: host.trackEngineKind) ?? played
        traceAudioTracksIfChanged(
            engine: engine,
            engineTracks: audio,
            providerTracks: providerAudio,
            preferred: host.trackRequest?.preferredAudioLanguages ?? []
        )
        let audioResolution = TrackMenuBuilder.resolveSelectedAudioTrackID(
            current: selectedAudioTrackID,
            pending: pendingAudioTrackID,
            engineActive: activeAudioTrackID,
            tracks: audio
        )
        selectedAudioTrackID = audioResolution.selected
        if audioResolution.clearPending { pendingAudioTrackID = nil }

        let preferredAudio = (host.trackRequest?.preferredAudioLanguages ?? [])
            .map(Optional.some)
        let preferredSubtitle: [String?] = [
            host.trackBehavior.resolvedPreferredLanguage,
            LanguageMatch.deviceLanguageCode
        ]
        host.trackControls.audioOptions = TrackMenuBuilder.audioOptions(
            tracks: audio,
            selectedID: selectedAudioTrackID,
            preferred: preferredAudio,
            locale: host.trackAppLocale
        )

        let subtitles = selectableSubtitles
        #if DEBUG
        let unresolved = subtitles.filter { $0.language == nil }.count
        let providerWithLang = providerSubs.filter { $0.language != nil }.count
        PlozzLog.playback.debug(
            "Track labels: \(subtitles.count) subs, \(unresolved) still no language; provider probe had \(providerSubs.count) subs (\(providerWithLang) with a language)"
        )
        #endif
        host.trackControls.subtitleOptions = TrackMenuBuilder.subtitleOptions(
            tracks: subtitles,
            selectedID: selectedSubtitleTrackID,
            preferred: preferredSubtitle,
            detectedLanguages: detectedSubtitleLanguages,
            locale: host.trackAppLocale
        )

        let secondaryEligible = eligibleSecondarySubtitleTracks()
        host.trackControls.secondarySubtitleImagePrimaryFormat = TrackMenuBuilder.imagePrimaryFormat(
            selectedPrimaryID: selectedSubtitleTrackID,
            engineTracks: engine.subtitleTracks,
            providerTracks: providerSubs
        )
        if let sec = selectedSecondarySubtitleTrackID,
           !secondaryEligible.contains(where: { $0.id == sec }) {
            selectedSecondarySubtitleTrackID = nil
            host.trackSubtitleOverlay.cancelSecondary()
            if engine.capabilities.contains(.dualSubtitleDecode) {
                engine.selectSecondarySubtitleTrack(nil)
            }

            host.trackLiveSubtitles.loadSecondary(nil)
            host.trackControls.secondarySubtitleStatus = .idle
            if host.trackStyle.secondary != nil {
                var cleared = host.trackStyle
                cleared.secondary = nil
                host.trackApplySubtitleStyle(cleared)
            }
        }
        host.trackControls.secondarySubtitleOptions = TrackMenuBuilder.secondaryOptions(
            eligible: secondaryEligible,
            providerTracks: host.trackEngineKind == .plozzigen ? [] : providerSubs,
            selectedID: selectedSecondarySubtitleTrackID,
            preferred: preferredSubtitle,
            detectedLanguages: detectedSubtitleLanguages,
            locale: host.trackAppLocale
        )
    }

    private func traceAudioTracksIfChanged(
        engine: any VideoEngine,
        engineTracks: [MediaTrack],
        providerTracks: [MediaTrack],
        preferred: [String]
    ) {
        func describe(_ track: MediaTrack) -> String {
            "\(track.id):\(track.language ?? "-"):"
                + "\(track.codec ?? "-"):\(track.channels ?? 0):"
                + "\(track.isDefault ? "default" : "other"):"
                + "\(track.displayTitle)"
        }
        let engineDescription = engineTracks.map(describe).joined(separator: " | ")
        let providerDescription = providerTracks.map(describe).joined(separator: " | ")
        let signature = "active=\(engine.currentAudioTrackID.map(String.init) ?? "-") "
            + "preferred=\(preferred.joined(separator: ",")) "
            + "engine=[\(engineDescription)] provider=[\(providerDescription)]"
        guard signature != lastAudioTraceSignature else { return }
        lastAudioTraceSignature = signature
        PlozzLog.boot("AudioTracks \(signature)")
    }

    // MARK: Audio selection

    func selectAudioOption(id: Int) {
        guard let host else { return }
        let engine = host.trackEngine
        let request = host.trackRequest
        guard let track = engine.audioTracks.first(where: { $0.id == id }) else { return }
        guard host.trackSelectAudioTrack(track) else { return }
        #if canImport(UIKit)
        if engine.discMenu != nil {
            loadTrackOptions()
            return
        }
        #endif
        recordManualAudioSelection(track, request: request)
        pendingAudioTrackID = id
        selectedAudioTrackID = id
        loadTrackOptions()
    }

    func recordManualAudioSelection(_ track: MediaTrack, request: PlaybackRequest?) {
        viewerChangedAudioThisSession = true
        crossServerAudioImport = nil
        lastImportedAudioInventory = nil
        host?.trackRecordAudioSelection(track, request: request)
    }

    func applyImportedAudioIfPossible() {
        guard let host, let choice = crossServerAudioImport else { return }
        let engine = host.trackEngine
        #if canImport(UIKit)
        guard engine.discMenu == nil else { return }
        #endif
        let played = engine.audioTracks
        let tracks = host.trackRequest?.enrichedAudioTracks(played, engine: host.trackEngineKind) ?? played
        guard tracks != lastImportedAudioInventory else { return }
        lastImportedAudioInventory = tracks
        let match = choice.hasMix ? choice.match(in: tracks)
            : choice.language.flatMap { AudioLanguagePolicy.matchingTrack($0, in: tracks) }
        guard let track = match else { return }
        if track.id != activeAudioTrackID, track.id != pendingAudioTrackID {
            guard let actual = played.first(where: { $0.id == track.id }), host.trackSelectAudioTrack(actual) else {
                lastImportedAudioInventory = nil
                return
            }
            pendingAudioTrackID = track.id
            selectedAudioTrackID = track.id
            loadTrackOptions()
        }
        if !choice.hasMix {
            crossServerAudioImport = nil
            lastImportedAudioInventory = nil
        }
    }

    func queueImportedAudio(_ choice: RememberedSeriesAudio) {
        crossServerAudioImport = choice
        lastImportedAudioInventory = nil
        applyImportedAudioIfPossible()
    }

    // MARK: Load-time default subtitle

    func applyInitialSubtitleSelectionIfReady(for request: PlaybackRequest) {
        guard let host, !initialSubtitleApplied else { return }
        #if canImport(UIKit)
        if let disc = host.trackEngine.discMenu {
            guard disc.hasSubtitleSelection else { return }
            initialSubtitleApplied = true
            selectSubtitleOption(id: disc.subtitleTrackID ?? PlayerTrackOption.offID, userInitiated: false)
            return
        }
        #endif
        if let burned = request.burnedInSubtitleTrackID {
            initialSubtitleApplied = true
            selectSubtitleOption(id: burned, userInitiated: false)
            return
        }
        switch host.trackEngineKind {
        case .native:
            initialSubtitleApplied = true
            applyDefaultSubtitleThroughOverlay(from: request.subtitleTracks)
        case .plozzigen:
            let embedded = host.trackEngine.subtitleTracks
            // Server sidecars can arrive before demuxing finishes. Applying the
            // one-time default then would exclude embedded tracks.
            guard !embedded.isEmpty
                    || (host.trackEngine.status == .ready && pendingImageSubtitleMatch == nil) else { return }
            let tracks = initialPlozzigenTracks(embedded, request: request)
            guard !tracks.isEmpty else { return }
            initialSubtitleApplied = true
            if let picked = pendingImageSubtitleMatch {
                pendingImageSubtitleMatch = nil
                if let match = SubtitleMatchScorer.bestMatch(for: picked, in: tracks) {
                    selectSubtitleOption(id: match.id, userInitiated: false)
                    return
                }
            }
            applyDefaultSubtitleThroughOverlay(from: tracks)
        default:
            initialSubtitleApplied = true
        }
    }

    func applyInitialSubtitleForNewLoad(for request: PlaybackRequest) {
        initialSubtitleApplied = false
        applyInitialSubtitleSelectionIfReady(for: request)
    }

    private func applyDefaultSubtitleThroughOverlay(from tracks: [MediaTrack]) {
        guard let host else { return }
        let engine = host.trackEngine
        let rule = host.trackRequest.map { host.trackEffectiveSubtitleRule(for: $0.item) }
        let remembered = host.trackRequest.flatMap { host.trackRememberedSubtitle(for: $0.item) }
        defer {
            if HandoffDiagnostics.isEnabled {
                let language: String?
                let memory: String
                switch remembered {
                case .off:
                    language = nil
                    memory = "off"
                case .language(let value, let forced):
                    language = value
                    memory = forced == true ? "forced" : "language"
                case nil:
                    language = rule?.preferredLanguage ?? host.trackBehavior.resolvedPreferredLanguage
                    memory = "none"
                }
                let candidates = tracks.prefix(32).map { track in
                    "\(track.id):match=\(LanguageMatch.matches(track.language, language))"
                        + ",sdh=\(track.isSDHSubtitle),forced=\(track.isForced)"
                        + ",image=\(track.isImageBasedSubtitle),external=\(track.isExternal)"
                }.joined(separator: ";")
                HandoffDiagnostics.emit(
                    "subtitle AUTO engine=\(host.trackEngineKind)"
                        + " preference=\(host.trackBehavior.hearingImpairedPreference.rawValue)"
                        + " mode=\(rule?.mode ?? host.trackBehavior.subtitleMode)"
                        + " memory=\(memory) languageKnown=\(language != nil)"
                        + " selected=\(selectedSubtitleTrackID.map(String.init) ?? "off")"
                        + " count=\(tracks.count) candidates=[\(candidates)]"
                )
            }
        }
        func renderableSelection(mode: SubtitleMode, language: String?) -> MediaTrack? {
            guard let chosen = tracks.defaultSubtitleSelection(
                mode: mode, preferredLanguage: language,
                hearingImpairedPreference: host.trackBehavior.hearingImpairedPreference
            ) else { return nil }
            guard chosen.isImageBasedSubtitle, host.trackEngineKind != .plozzigen else { return chosen }
            return tracks.first {
                !$0.isImageBasedSubtitle && $0.kind == .subtitle
                    && $0.isForced == chosen.isForced && $0.isSDHSubtitle == chosen.isSDHSubtitle
                    && LanguageMatch.matches($0.language, chosen.language)
            }
        }
        let chosen = SubtitleStartupSelection(remembered: remembered, rule: rule, behavior: host.trackBehavior)
            .preferredTrack(select: renderableSelection)
        guard let chosen else {
            engine.selectSubtitleTrack(nil)
            host.trackSubtitleOverlay.clearPrimary()
            selectedSubtitleTrackID = nil
            loadTrackOptions()
            return
        }
        selectSubtitleOption(id: chosen.id, userInitiated: false)
    }

    private func initialPlozzigenTracks(_ embedded: [MediaTrack], request: PlaybackRequest) -> [MediaTrack] {
        scopeSidecars(to: request)
        registerProviderSidecars(request.subtitleTracks)
        return plozzigenSubtitles(embedded, provider: request.subtitleTracks)
    }

    private var selectableSubtitles: [MediaTrack] {
        guard let host else { return [] }
        let tracks = host.trackEngine.subtitleTracks
        if host.trackEngineKind == .plozzigen {
            return plozzigenSubtitles(tracks, provider: host.trackRequest?.subtitleTracks ?? [])
        }
        let addedSources = Set(hotLoadedSubtitleTracks.compactMap(\.deliverySource))
        return tracks.filter { $0.deliverySource.map { !addedSources.contains($0) } ?? true } + hotLoadedSubtitleTracks
    }

    private func plozzigenSubtitles(_ embedded: [MediaTrack], provider: [MediaTrack]) -> [MediaTrack] {
        let originals = provider.compactMap { track -> MediaTrack? in
            guard let index = track.originalSubtitleStreamIndex else { return nil }
            var original = track
            original.id = index
            return original
        }
        let engineIDs = Set(embedded.map(\.id))
        let matched = embedded.map { track in
            if let original = originals.first(where: { $0.id == track.id }) {
                var merged = track.enriched(withProvider: original)
                merged.providerSubtitleID = original.providerSubtitleID
                return merged
            }
            return track.enriched(withProvider: provider.first {
                $0.originalSubtitleStreamIndex == nil && !$0.isExternal && $0.id == track.id
                    && ($0.language == nil || track.language == nil || LanguageMatch.matches($0.language, track.language))
            })
        }
        return matched + originals.filter { !engineIDs.contains($0.id) } + hotLoadedSubtitleTracks.filter(matchesDiscTitle)
    }

    var availableProviderSubtitles: [MediaTrack] {
        host?.trackRequest?.subtitleTracks.filter(matchesDiscTitle) ?? []
    }

    private func matchesDiscTitle(_ track: MediaTrack) -> Bool {
        guard let clip = track.discClipID else { return true }
        return host?.trackEngine.subtitleClipRanges[clip] != nil
    }

    func frameSubtitleCandidate(_ probed: [MediaTrack], request: PlaybackRequest) -> Int? {
        guard let host, pendingImageSubtitleMatch == nil,
              host.trackStyle.permitsFrameSubtitle, host.trackLiveSubtitles.offset == 0 else { return nil }
        let tracks = initialPlozzigenTracks(probed, request: request)
        let winner = SubtitleStartupSelection(remembered: host.trackRememberedSubtitle(for: request.item),
                                              rule: host.trackEffectiveSubtitleRule(for: request.item),
                                              behavior: host.trackBehavior).preferredTrack(in: tracks)
        guard let winner, !winner.isExternal, probed.contains(where: { $0.id == winner.id }) else { return nil }
        return winner.id
    }

    #if DEBUG
    func setPrimarySubtitleDiagnostic(route: String, cues: Int? = nil) {
        guard let host else { return }
        var text = "eng \(host.trackEngineKind) · \(route)"
        if let cues { text += " · \(cues) cues" }
        host.trackControls.subtitleDownload.primaryDiagnostic = text
    }
    #endif

    // MARK: Primary subtitle selection

    func selectSubtitleOption(id: Int, userInitiated: Bool = true) {
        guard let host else { return }
        let engine = host.trackEngine
        #if canImport(UIKit)
        let userInitiated = userInitiated && engine.discMenu == nil
        #endif
        if userInitiated {
            viewerChangedSubtitleThisSession = true
            initialSubtitleApplied = true
        }
        if host.trackRequest?.burnedInSubtitleTrackID == id {
            engine.selectSubtitleTrack(nil)
            host.trackSubtitleOverlay.clearPrimary()
            selectedSubtitleTrackID = id
            if userInitiated {
                host.trackRecordSubtitleSelection(
                    subtitleTrack(id: id).flatMap(RememberedSubtitleSelection.init(track:))
                )
            }
            HandoffDiagnostics.emit("subtitle PRIMARY route=server-burn-in track=\(id)")
            #if DEBUG
            setPrimarySubtitleDiagnostic(route: "server-burn-in")
            #endif
            loadTrackOptions()
            return
        }
        if id == PlayerTrackOption.offID {
            if userInitiated { host.trackRecordSubtitleSelection(.off) }
            engine.selectSubtitleTrack(nil)
            host.trackSubtitleOverlay.clearPrimary()
            selectedSubtitleTrackID = nil
            #if DEBUG
            host.trackControls.subtitleDownload.primaryDiagnostic = ""
            #endif
            loadTrackOptions()
            return
        }
        guard let track = engine.subtitleTracks.first(where: { $0.id == id }) else {
            if let hot = subtitleTrack(id: id) {
                if userInitiated { host.trackRecordSubtitleSelection(RememberedSubtitleSelection(track: hot)) }
                selectedSubtitleTrackID = id
                engine.selectSubtitleTrack(nil)
                #if DEBUG
                setPrimarySubtitleDiagnostic(route: "overlay · hot-loaded")
                #endif
                host.trackSubtitleOverlay.loadPrimary(hot, ranges: hot.discClipID.flatMap { engine.subtitleClipRanges[$0] })
                loadTrackOptions()
            }
            return
        }
        if userInitiated { host.trackRecordSubtitleSelection(RememberedSubtitleSelection(track: track)) }

        if track.isImageBasedSubtitle, host.trackEngineKind == .native,
           let request = host.trackRequest, !request.isTranscoding, host.trackPlozzigenAvailable {
            host.trackSubtitleOverlay.clearPrimary()
            selectedSubtitleTrackID = id
            Task { await swapEngineForImageSubtitle(track) }
            return
        }

        if !track.isImageBasedSubtitle, host.trackEngineKind == .native {
            selectedSubtitleTrackID = id
            if track.deliverySource != nil {
                engine.selectSubtitleTrack(nil)
                #if DEBUG
                setPrimarySubtitleDiagnostic(route: "overlay")
                #endif
                host.trackSubtitleOverlay.loadPrimary(track)
            } else {
                host.trackSubtitleOverlay.cancelPrimary()
                host.trackLiveSubtitles.beginLiveFeed(
                    permitsTimingOffsets: engine.supportsSubtitleTimingAdjustments(for: track)
                )
                host.trackRefreshSubtitleDelayAvailability()
                engine.selectSubtitleTrack(track)
                #if DEBUG
                setPrimarySubtitleDiagnostic(route: "native-cues")
                #endif
            }
            loadTrackOptions()
            return
        }

        host.trackSubtitleOverlay.cancelPrimary()
        host.trackLiveSubtitles.beginLiveFeed(
            permitsTimingOffsets: engine.supportsSubtitleTimingAdjustments(for: track)
        )
        host.trackRefreshSubtitleDelayAvailability()
        engine.selectSubtitleTrack(track)
        selectedSubtitleTrackID = id
        #if DEBUG
        setPrimarySubtitleDiagnostic(route: "live-feed")
        #endif
        loadTrackOptions()
    }

    func resolveSubtitleDeliveryURL(_ track: MediaTrack) async throws -> URL? {
        guard let source = track.deliverySource else { return nil }
        switch source {
        case .localFile(let url):
            return url
        case .authenticatedHTTP(let locator):
            return try await host?.trackAuthenticatedHTTPResolver?.resolve(locator)
        }
    }

    // MARK: Dual (secondary) subtitle

    private func eligibleSecondarySubtitleTracks() -> [MediaTrack] {
        guard let host else { return [] }
        let engineTracks = host.trackEngineKind == .plozzigen ? selectableSubtitles : host.trackEngine.subtitleTracks
        let providerTracks = availableProviderSubtitles
        guard TrackMenuBuilder.imagePrimaryFormat(
            selectedPrimaryID: selectedSubtitleTrackID,
            engineTracks: engineTracks,
            providerTracks: providerTracks
        ) == nil else { return [] }
        let eligible = TrackMenuBuilder.eligibleSecondaryTracks(
            selectedPrimaryID: selectedSubtitleTrackID,
            engineTracks: engineTracks,
            providerTracks: providerTracks,
            engineSupportsDualDecode: host.trackEngine.capabilities.contains(.dualSubtitleDecode)
        )
        if host.trackEngineKind == .plozzigen, host.trackEngine.capabilities.contains(.dualSubtitleDecode) {
            return eligible
        }
        let sidecars = hotLoadedSubtitleTracks.filter {
            matchesDiscTitle($0) && $0.id != selectedSubtitleTrackID && $0.deliverySource != nil && !$0.isBitmapSubtitle
        }
        let sources = Set(hotLoadedSubtitleTracks.compactMap(\.deliverySource))
        return eligible.filter { track in
            track.deliverySource.map { !sources.contains($0) } ?? true
        } + sidecars
    }

    func selectSecondarySubtitleOption(id: Int) {
        guard let host else { return }
        let engine = host.trackEngine
        let engineDual = engine.capabilities.contains(.dualSubtitleDecode)
        if id == PlayerTrackOption.offID {
            host.trackSubtitleOverlay.cancelSecondary()
            selectedSecondarySubtitleTrackID = nil
            if engineDual {
                engine.selectSecondarySubtitleTrack(nil)
            }
            host.trackLiveSubtitles.loadSecondary(nil)
            host.trackControls.secondarySubtitleStatus = .idle
            if host.trackStyle.secondary != nil {
                var cleared = host.trackStyle
                cleared.secondary = nil
                host.trackApplySubtitleStyle(cleared)
            }
            loadTrackOptions()
            return
        }
        guard let track = eligibleSecondarySubtitleTracks().first(where: { $0.id == id }) else { return }
        if selectedSecondarySubtitleTrackID != id { CommunityInsights.shared.record(.dual) }
        selectedSecondarySubtitleTrackID = id
        host.trackControls.secondarySubtitleStatus = .loading
        if host.trackStyle.secondary == nil {
            var enabled = host.trackStyle
            enabled.secondary = SubtitleStyle.Secondary()
            host.trackApplySubtitleStyle(enabled)
        }
        if engineDual, engine.subtitleTracks.contains(where: { $0.id == id }) {
            host.trackSubtitleOverlay.cancelSecondary()
            host.trackLiveSubtitles.beginSecondaryLiveFeed()
            engine.selectSecondarySubtitleTrack(track)
        } else {
            if engineDual { engine.selectSecondarySubtitleTrack(nil) }
            host.trackSubtitleOverlay.loadSecondary(track, ranges: track.discClipID.flatMap { engine.subtitleClipRanges[$0] })
        }
        loadTrackOptions()
    }

    private func swapEngineForImageSubtitle(_ track: MediaTrack) async {
        guard let host, let request = host.trackRequest else { return }
        let engine = host.trackEngine
        let resume = max(engine.furthestObservedPosition, engine.currentTime)
        pendingImageSubtitleMatch = track
        await host.trackPlayResolvedForImageSubtitleSwap(request, startPosition: resume > 1 ? resume : 0)
        loadTrackOptions()
    }

    // MARK: Hot-loaded (downloaded) subtitle

    func hotLoadSubtitleTrack(_ track: MediaTrack, preferredLanguage: String?, forced: Bool) -> Int {
        if let request = host?.trackRequest { scopeSidecars(to: request) }
        if let source = track.deliverySource,
           let existing = hotLoadedSubtitleTracks.first(where: { $0.deliverySource == source }) {
            return existing.id
        }
        if host?.trackEngineKind == .native, let source = track.deliverySource,
           let existing = host?.trackEngine.subtitleTracks.first(where: { $0.deliverySource == source }) {
            return existing.id
        }
        let id = registerSidecar(track, preferredLanguage: preferredLanguage, forced: forced)
        loadTrackOptions()
        return id
    }

    private func scopeSidecars(to request: PlaybackRequest) {
        let context = RemoteSubtitleContext(request: request)
        if let sidecarContext, sidecarContext != context {
            hotLoadedSubtitleTracks.removeAll()
        }
        sidecarContext = context
    }

    private func registerProviderSidecars(_ tracks: [MediaTrack]) {
        for track in tracks
        where track.isExternal && track.deliverySource != nil && !track.isBitmapSubtitle {
            _ = registerSidecar(track, preferredLanguage: track.language, forced: track.isForced)
        }
    }

    private func registerSidecar(_ track: MediaTrack, preferredLanguage: String?, forced: Bool) -> Int {
        if let source = track.deliverySource,
           let existing = hotLoadedSubtitleTracks.first(where: { $0.deliverySource == source }) {
            return existing.id
        }
        var t = track
        t.id = nextHotLoadedSubtitleID
        nextHotLoadedSubtitleID += 1
        if t.language == nil { t.language = preferredLanguage }
        t.isForced = t.isForced || forced
        t.isImageBasedSubtitle = false
        t.isExternal = true
        hotLoadedSubtitleTracks.append(t)
        return t.id
    }

    // MARK: Load / engine-change lifecycle

    func resetForNewLoad() {
        guard let host else { return }
        lastImportedAudioInventory = nil
        selectedSecondarySubtitleTrackID = nil
        host.trackControls.secondarySubtitleStatus = .idle
        #if DEBUG
        host.trackControls.subtitleDownload.primaryDiagnostic = ""
        #endif
    }

    func reapplyTrackSelections(to recoveringEngine: any VideoEngine) {
        guard let host, host.trackEngineKind == .plozzigen else { return }
        if let selectedAudioTrackID,
           selectedAudioTrackID != recoveringEngine.currentAudioTrackID,
           let track = recoveringEngine.audioTracks.first(where: { $0.id == selectedAudioTrackID }) {
            host.trackSelectAudioTrack(track)
        }
        if let selectedSubtitleTrackID,
           let track = recoveringEngine.subtitleTracks.first(where: { $0.id == selectedSubtitleTrackID }) {
            recoveringEngine.selectSubtitleTrack(track)
        } else {
            recoveringEngine.selectSubtitleTrack(nil)
        }
        if let selectedSecondarySubtitleTrackID,
           let track = recoveringEngine.subtitleTracks.first(where: {
               $0.id == selectedSecondarySubtitleTrackID
           }) {
            recoveringEngine.selectSecondarySubtitleTrack(track)
        } else {
            recoveringEngine.selectSecondarySubtitleTrack(nil)
        }
    }
}
#endif
