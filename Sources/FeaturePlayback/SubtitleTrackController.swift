#if canImport(AVFoundation)
import Foundation
import AVFoundation
import CoreModels
import CoreNetworking

/// Seam back to ``PlayerViewModel`` for the collaborators the track-selection
/// state machine drives. Held **weakly** so the controller never retains the
/// (SwiftUI-owned, `@Observable`) view model.
///
/// The engine is read through the host (not captured) on purpose: it is swapped
/// mid-session (native ⇆ Plozzigen handoff / retry / image-subtitle swap), and
/// every menu rebuild + selection must act on the *current* engine.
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
    /// The app's effective language. Track menus name languages IN this locale —
    /// `Locale.current` would be the SYSTEM language and would ignore an in-app
    /// override, so a viewer running Plozz in Spanish would see "Japanese".
    var trackAppLocale: Locale { get }
    var trackAuthenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? { get }

    func trackApplySubtitleStyle(_ style: SubtitleStyle)
    func trackRememberedSubtitle(for item: MediaItem) -> RememberedSubtitleSelection?
    func trackEffectiveSubtitleRule(for item: MediaItem) -> SubtitlePolicy.Rule
    func trackRecordAudioSelection(_ track: MediaTrack, request: PlaybackRequest?)
    @discardableResult func trackSelectAudioTrack(_ track: MediaTrack) -> Bool
    func trackRecordSubtitleSelection(_ selection: RememberedSubtitleSelection?)
    func trackRefreshSubtitleDelayAvailability()
    /// Re-route playback onto Plozzigen at the current position so a manually
    /// picked image-based subtitle can be decoded + drawn on-device. Forwards to
    /// the view model's `playResolved` (which owns engine bring-up).
    func trackPlayResolvedForImageSubtitleSwap(
        _ request: PlaybackRequest, startPosition: TimeInterval
    ) async
}

/// Owns the in-player **track selection** state extracted from
/// ``PlayerViewModel``: the audio / primary-subtitle / secondary-subtitle
/// selections, the menu the custom player draws, and the algorithms that route a
/// pick (or the load-time default) through the correct renderer across the
/// native and Plozzigen engines and the two disjoint id-spaces.
///
/// Fragile semantics that were inline and are now in one testable place:
/// - **subtitle on/off + track-switch routing**: text-with-sidecar → overlay,
///   embedded-text → AVPlayer draw, image-based → native⇄Plozzigen swap,
///   Plozzigen → live-feed overlay (``selectSubtitleOption``).
/// - the **load-time default** applied exactly once per load across the two
///   moments its tracks can arrive (``applyInitialSubtitleSelectionIfReady``).
/// - the **optimistic pending-audio** indicator that holds a pick until the
///   engine's reload confirms it (``loadTrackOptions`` / ``selectAudioOption``).
/// - the **cross-server audio import** retried until the engine's tracks are
///   known (``applyImportedAudioIfPossible``).
@MainActor
final class SubtitleTrackController {
    private weak var host: SubtitleTrackControllerHost?

    // MARK: Selection state

    struct StreamSnapshot: Sendable {
        var audio: MediaTrack?
        var primary: MediaTrack?
        var secondary: MediaTrack?
    }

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
        return StreamSnapshot(
            audio: audio,
            primary: subtitles.first { $0.id == selectedSubtitleTrackID },
            secondary: subtitles.first { $0.id == selectedSecondarySubtitleTrackID }
        )
    }

    func subtitleTrack(id: Int) -> MediaTrack? {
        selectableSubtitles.first { $0.id == id }
    }

    func restoreStreamSnapshot(_ snapshot: StreamSnapshot) -> Bool {
        guard let host else { return false }
        func match(_ track: MediaTrack?, in tracks: [MediaTrack]) -> MediaTrack? {
            guard let track else { return nil }
            if track.kind == .audio, let request = host.trackRequest, request.independentAudioIDs(engine: host.trackEngineKind) {
                return request.decoderAudioTrack(for: track, in: tracks)
            }
            if track.kind == .subtitle, track.isExternal || track.providerSubtitleID != nil {
                return track.matchingDeliveredSubtitle(in: tracks)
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
        let subs = selectableSubtitles
        func deliveredTrackIsGone(_ track: MediaTrack?) -> Bool {
            guard let track, track.isExternal || track.providerSubtitleID != nil, let request = host.trackRequest,
                  engine.status == .ready, !engine.isSessionReloading else { return false }
            return track.matchingDeliveredSubtitle(in: request.subtitleTracks) == nil
        }
        let primary = match(snapshot.primary, in: subs)
        if snapshot.primary == nil || (primary == nil && deliveredTrackIsGone(snapshot.primary)) {
            selectSubtitleOption(id: PlayerTrackOption.offID, userInitiated: false)
        } else if let track = primary {
            selectSubtitleOption(id: track.id, userInitiated: false)
        }
        let secondary = match(snapshot.secondary, in: eligibleSecondarySubtitleTracks())
        if let secondary, secondary.id != selectedSecondarySubtitleTrackID {
            selectSecondarySubtitleOption(id: secondary.id)
        } else if secondary == nil, selectedSecondarySubtitleTrackID != nil, deliveredTrackIsGone(snapshot.secondary) {
            selectSecondarySubtitleOption(id: PlayerTrackOption.offID)
        }
        return (snapshot.audio == nil || match(snapshot.audio, in: engine.audioTracks) != nil)
            && (snapshot.primary == nil || primary != nil || deliveredTrackIsGone(snapshot.primary))
            && (snapshot.secondary == nil || secondary != nil || deliveredTrackIsGone(snapshot.secondary))
    }

    /// Server sidecars and subtitles downloaded during this session, kept
    /// separate from the engine's embedded tracks. Rendered through the overlay.
    private var hotLoadedSubtitleTracks: [MediaTrack] = []
    private var sidecarContext: RemoteSubtitleContext?
    /// Next synthetic id for a hot-loaded subtitle. Starts high so it can never
    /// collide with an engine/provider stream id.
    private var nextHotLoadedSubtitleID = 900_000

    /// Current in-player track-menu selection, so the menu can show a checkmark.
    /// `selectedSubtitleTrackID == nil` represents "Off".
    private(set) var selectedAudioTrackID: Int?
    private(set) var selectedSubtitleTrackID: Int?
    /// The track feeding the overlay's **second** (dual) subtitle line, or `nil`
    /// when off. Always renders through the overlay, so it must be a text track.
    private(set) var selectedSecondarySubtitleTrackID: Int?

    /// A just-requested audio track id whose engine switch is still in flight.
    /// Plozzigen reloads to change audio, so `currentAudioTrackID` lags the pick
    /// by a beat; the target is shown optimistically until the engine confirms.
    private var pendingAudioTrackID: Int?

    /// Whether the load-time *default* subtitle has been routed through the
    /// overlay yet for the current load. Native tracks are known synchronously;
    /// Plozzigen demuxes asynchronously — this guards the auto-selection to run
    /// exactly once per load, on whichever moment has the tracks.
    private var initialSubtitleApplied = false

    /// A provider subtitle track the viewer manually picked that turned out to be
    /// image-based, triggering a native→Plozzigen swap. The provider id-space
    /// doesn't line up with Plozzigen's, so this holds the picked track until
    /// Plozzigen's list arrives and it can be attribute-matched.
    private var pendingImageSubtitleMatch: MediaTrack?

    /// True once the viewer manually changed the **audio** track this session.
    private(set) var viewerChangedAudioThisSession = false
    /// True once the viewer manually changed the **subtitle** track this session.
    private(set) var viewerChangedSubtitleThisSession = false

    /// Keep rich imports across provisional inventories; only a manual pick supersedes them.
    private var crossServerAudioImport: RememberedSeriesAudio?
    private var lastImportedAudioInventory: [MediaTrack]?

    /// Content-detected subtitle languages, keyed by track id. Filled when a text
    /// subtitle with no provider language tag is parsed for the overlay, so the
    /// menu can label an otherwise-anonymous "Track 8".
    private var detectedSubtitleLanguages: [Int: String] = [:]
    /// Deduplicates the temporary provider-vs-engine audio trace. Track options
    /// rebuild more than once as Plozzigen's demux facts arrive.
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

    /// Publishes the engine's audio/subtitle track lists into `controls` for the
    /// in-player track menu. Switching is routed back through the engine so the
    /// menu behaves identically across engines.
    func loadTrackOptions() {
        guard let host else { return }
        // A session rebuild temporarily empties tracks; those aren't removed selections.
        guard !host.trackEngine.isSessionReloading else { return }
        host.trackControls.primarySubtitleIsBurnedIn = host.trackRequest?.burnedInSubtitleTrackID != nil
        if let request = host.trackRequest {
            scopeSidecars(to: request)
            if host.trackEngineKind == .plozzigen { registerProviderSidecars(request.subtitleTracks) }
        }
        let engine = host.trackEngine
        #if canImport(UIKit)
        if let disc = engine.discMenu {
            pendingAudioTrackID = nil
            if disc.hasSubtitleSelection, selectedSubtitleTrackID != disc.subtitleTrackID {
                selectSubtitleOption(id: disc.subtitleTrackID ?? PlayerTrackOption.offID, userInitiated: false)
            }
        }
        #endif
        // Keep decoder selection IDs even when missing metadata comes from a provider ordinal.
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
        // Resolve which audio row shows as selected: an in-flight pick
        // (optimistic) → the engine's resolved active track (ground truth) → the
        // default-flag heuristic only before either is known.
        let audioResolution = TrackMenuBuilder.resolveSelectedAudioTrackID(
            current: selectedAudioTrackID,
            pending: pendingAudioTrackID,
            engineActive: activeAudioTrackID,
            tracks: audio
        )
        selectedAudioTrackID = audioResolution.selected
        if audioResolution.clearPending { pendingAudioTrackID = nil }

        // Audio rows use the EXACT ordered preference playback used at load.
        // They previously reused subtitle/device preferences, so an English
        // device moved English to the first menu row even when "Original" had
        // expressed no audio preference and the engine selected Portuguese.
        // The menu order therefore looked like playback should pick English
        // while describing a completely different policy.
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
        // One-line ground truth for untagged-track triage.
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

        // Dual/second-line picker. If the current secondary is no longer eligible
        // (e.g. it just became the primary, or the media changed), reconcile by
        // dropping it — clearing both its cues and its styling.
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

    /// TEMPORARY. Compares the provider's stream list with Plozzigen's demuxed
    /// list and active id, once per distinct state.
    ///
    /// The Fast and the Furious resolved original language correctly (`en`) but
    /// Plozzigen selected "Track 6 (DTS 5.1)" while Plex reported only track 1.
    /// That can be a provider/engine id-space mismatch, missing language tags in
    /// the demuxer, or multiple English tracks where language alone cannot name
    /// the original. This trace separates those cases without logging URLs or
    /// credentials.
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

    /// Selects an audio track from the menu, routed through the engine.
    func selectAudioOption(id: Int) {
        guard let host else { return }
        let engine = host.trackEngine
        // Selecting a server-transcoded track can synchronously retire the request.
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
        // Show the target immediately; the engine's reload-to-switch lags, so we
        // hold this optimistic pick until `currentAudioTrackID` confirms it.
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

    /// Applies a pending cross-server audio import once the engine's audio tracks
    /// are known. Retried from the tracks-changed callback (Plozzigen's async
    /// arrival) and at the end of `playResolved` (native). No-ops when the
    /// matching track is already active or no pending import is set.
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

    /// Queue a cross-server audio import (from series-memory reconcile) and try
    /// to apply it immediately.
    func queueImportedAudio(_ choice: RememberedSeriesAudio) {
        crossServerAudioImport = choice
        lastImportedAudioInventory = nil
        applyImportedAudioIfPossible()
    }

    // MARK: Load-time default subtitle

    /// Routes the load-time **default** subtitle through the owned overlay so it
    /// renders identically to a manual pick. Runs once per load:
    /// - **native** — provider tracks are known synchronously.
    /// - **Plozzigen** — waits for the demuxed list, then applies (or
    ///   attribute-matches a manually-picked image subtitle).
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
            // A server sidecar is known before demux completes. Don't let it
            // consume the initial selection before embedded tracks arrive.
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
                // No confident match — fall through to the default rule rather
                // than selecting a wrong-language track.
            }
            applyDefaultSubtitleThroughOverlay(from: tracks)
        default:
            initialSubtitleApplied = true
        }
    }

    /// Reset the once-per-load guard and re-run the default selection — used on a
    /// fresh load and when series-memory reconcile resolves a remembered value.
    func applyInitialSubtitleForNewLoad(for request: PlaybackRequest) {
        initialSubtitleApplied = false
        applyInitialSubtitleSelectionIfReady(for: request)
    }

    /// Picks the default subtitle for the user's mode + preferred language and
    /// routes it through the overlay, or clears subtitles when there is no
    /// default track. Plozzigen can also render image-based defaults.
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
        let chosen = Self.preferredTrack(remembered: remembered, rule: rule, behavior: host.trackBehavior,
                                         select: renderableSelection)
        guard let chosen else {
            engine.selectSubtitleTrack(nil)
            host.trackSubtitleOverlay.clearPrimary()
            selectedSubtitleTrackID = nil
            loadTrackOptions()
            return
        }
        selectSubtitleOption(id: chosen.id, userInitiated: false)
    }

    private static func preferredTrack(
        remembered: RememberedSubtitleSelection?, rule: SubtitlePolicy.Rule?, behavior: SubtitleBehavior,
        select: (SubtitleMode, String?) -> MediaTrack?
    ) -> MediaTrack? {
        if let remembered {
            switch remembered {
            case .off: return nil
            case let .language(lang, _):
                let mode = remembered.mode(over: rule?.mode ?? behavior.subtitleMode)
                let track = select(mode, lang)
                if mode == .forcedOnly || LanguageMatch.matches(track?.language, lang) { return track }
            }
        }
        return select(rule?.mode ?? behavior.subtitleMode, rule?.preferredLanguage ?? behavior.resolvedPreferredLanguage)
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
        // A downloaded sidecar may already be exposed by the request-backed native engine.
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
        return matched + originals.filter { !engineIDs.contains($0.id) } + hotLoadedSubtitleTracks
    }

    func frameSubtitleCandidate(_ probed: [MediaTrack], request: PlaybackRequest) -> Int? {
        guard let host, pendingImageSubtitleMatch == nil,
              host.trackStyle.permitsFrameSubtitle, host.trackLiveSubtitles.offset == 0 else { return nil }
        let tracks = initialPlozzigenTracks(probed, request: request)
        let winner = Self.preferredTrack(remembered: host.trackRememberedSubtitle(for: request.item),
                                   rule: host.trackEffectiveSubtitleRule(for: request.item), behavior: host.trackBehavior) {
            tracks.defaultSubtitleSelection(mode: $0, preferredLanguage: $1,
                                            hearingImpairedPreference: host.trackBehavior.hearingImpairedPreference)
        }
        guard let winner, !winner.isExternal, probed.contains(where: { $0.id == winner.id }) else { return nil }
        return winner.id
    }

    #if DEBUG
    /// Captures the DEBUG primary-subtitle route for debugger inspection:
    /// active engine, routing path, and (when known) cue count.
    func setPrimarySubtitleDiagnostic(route: String, cues: Int? = nil) {
        guard let host else { return }
        var text = "eng \(host.trackEngineKind) · \(route)"
        if let cues { text += " · \(cues) cues" }
        host.trackControls.subtitleDownload.primaryDiagnostic = text
    }
    #endif

    // MARK: Primary subtitle selection

    /// Selects a subtitle track, or turns subtitles off (`PlayerTrackOption.offID`).
    /// `userInitiated` is `true` for a real menu pick (remembered for the series)
    /// and `false` for the programmatic load-time default.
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
            // Not an engine-demuxed track: it may be a subtitle we downloaded and
            // hot-loaded this session. Those are always text sidecars, so render
            // them through the overlay regardless of engine.
            if let hot = subtitleTrack(id: id) {
                if userInitiated { host.trackRecordSubtitleSelection(RememberedSubtitleSelection(track: hot)) }
                selectedSubtitleTrackID = id
                engine.selectSubtitleTrack(nil)
                #if DEBUG
                setPrimarySubtitleDiagnostic(route: "overlay · hot-loaded")
                #endif
                host.trackSubtitleOverlay.loadPrimary(hot)
                loadTrackOptions()
            }
            return
        }
        if userInitiated { host.trackRecordSubtitleSelection(RememberedSubtitleSelection(track: track)) }

        // Image-based subtitles (PGS/DVB/DVD/VOBSUB) can't be rendered by
        // AVPlayer. If the user picks one on the native engine, swap to Plozzigen
        // at the current position: it decodes the bitmap packets into image cues
        // the overlay draws at their authored position — no server burn-in.
        if track.isImageBasedSubtitle, host.trackEngineKind == .native,
           let request = host.trackRequest, !request.isTranscoding, host.trackPlozzigenAvailable {
            host.trackSubtitleOverlay.clearPrimary()
            selectedSubtitleTrackID = id
            Task { await swapEngineForImageSubtitle(track) }
            return
        }

        // Text subtitle on the native engine. With a sidecar URL we render it
        // through the overlay (styling, HDR luminance, live offset all apply),
        // suppressing AVPlayer's draw. Embedded text comes from the native
        // legible-output bridge on the item's presentation timeline.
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

        // Plozzigen decodes the selected subtitle and publishes its active cues;
        // route them through the owned overlay (live-feed mode) so text *and*
        // bitmap subs draw on the same SDR renderer as native.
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

    /// The tracks a second subtitle line can show. Sourced from the PROVIDER's
    /// subtitle probe (not the engine's demuxed tracks) because only the provider
    /// reliably carries a text sub's delivery source. Bitmap tracks are never
    /// eligible; when the primary is bitmap, dual is disabled entirely.
    private func eligibleSecondarySubtitleTracks() -> [MediaTrack] {
        guard let host else { return [] }
        let engineTracks = host.trackEngineKind == .plozzigen ? selectableSubtitles : host.trackEngine.subtitleTracks
        let providerTracks = host.trackRequest?.subtitleTracks ?? []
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
            $0.id != selectedSubtitleTrackID && $0.deliverySource != nil && !$0.isBitmapSubtitle
        }
        let sources = Set(hotLoadedSubtitleTracks.compactMap(\.deliverySource))
        return eligible.filter { track in
            track.deliverySource.map { !sources.contains($0) } ?? true
        } + sidecars
    }

    /// Selects the second (dual) subtitle track, or turns the second line off.
    /// The secondary always renders through the overlay. Picking a track also
    /// enables the secondary *styling* so the overlay actually draws the line;
    /// turning it off clears both.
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
        selectedSecondarySubtitleTrackID = id
        host.trackControls.secondarySubtitleStatus = .loading
        // The overlay only draws the second line when `style.secondary` exists;
        // seed a default (which inherits the primary look) if unset.
        if host.trackStyle.secondary == nil {
            var enabled = host.trackStyle
            enabled.secondary = SubtitleStyle.Secondary()
            host.trackApplySubtitleStyle(enabled)
        }
        if engineDual, engine.subtitleTracks.contains(where: { $0.id == id }) {
            // Engine decodes the embedded second track itself and publishes cues
            // via the secondary-cues callback, which the model draws through
            // secondary-live mode. Status flips to `.loaded` when cues land.
            host.trackSubtitleOverlay.cancelSecondary()
            host.trackLiveSubtitles.beginSecondaryLiveFeed()
            engine.selectSecondarySubtitleTrack(track)
        } else {
            if engineDual { engine.selectSecondarySubtitleTrack(nil) }
            host.trackSubtitleOverlay.loadSecondary(track)
        }
        loadTrackOptions()
    }

    /// Swaps from the native engine to Plozzigen (preserving position) so an
    /// image-based subtitle the user manually selected can be decoded and drawn
    /// on-device. Plozzigen demuxes asynchronously with its own id-space, so the
    /// actual selection is deferred: `pendingImageSubtitleMatch` carries the
    /// picked provider track and ``applyInitialSubtitleSelectionIfReady``
    /// attribute-matches it once the engine's list arrives.
    private func swapEngineForImageSubtitle(_ track: MediaTrack) async {
        guard let host, let request = host.trackRequest else { return }
        let engine = host.trackEngine
        let resume = max(engine.furthestObservedPosition, engine.currentTime)
        pendingImageSubtitleMatch = track
        await host.trackPlayResolvedForImageSubtitleSwap(request, startPosition: resume > 1 ? resume : 0)
        loadTrackOptions()
    }

    // MARK: Hot-loaded (downloaded) subtitle

    /// Registers a downloaded subtitle under a fresh synthetic id (never colliding
    /// with engine/provider stream ids) and rebuilds the menu so it becomes a
    /// first-class, reselectable row. Returns the assigned id.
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

    // A renegotiated session may issue new URLs for the very same tracks.
    private func scopeSidecars(to request: PlaybackRequest) {
        let context = RemoteSubtitleContext(request: request)
        if let sidecarContext, sidecarContext != context {
            hotLoadedSubtitleTracks.removeAll()
        }
        sidecarContext = context
    }

    /// A demuxer cannot discover files downloaded alongside the media. Bring the
    /// provider's external tracks into the same overlay route on every playback.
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

    /// Reset the controller-owned selection state that a fresh load drops: the
    /// dual selection and its status/diagnostic. (The primary id is intentionally
    /// NOT reset — the image-sub resolve path seeds it before `playResolved`.)
    func resetForNewLoad() {
        guard let host else { return }
        lastImportedAudioInventory = nil
        selectedSecondarySubtitleTrackID = nil
        host.trackControls.secondarySubtitleStatus = .idle
        #if DEBUG
        host.trackControls.subtitleDownload.primaryDiagnostic = ""
        #endif
    }

    /// Re-apply the remembered audio/subtitle/secondary selections onto an engine
    /// rebuilt by a foreground reload. Only the Plozzigen engine needs this
    /// (native restores its own selections); a no-op otherwise.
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
