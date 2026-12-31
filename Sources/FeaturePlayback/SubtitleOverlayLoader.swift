import CoreModels
import CoreNetworking
import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

@MainActor
final class SubtitleOverlayLoader {

    struct ParsedSubtitlePayload: Sendable {
        let stream: SubtitleCueStream
        let detectedLanguage: String?
        let byteCount: Int
    }

    private weak var host: SubtitleOverlayLoaderHost?
    private let fetch: @Sendable (URL) async throws -> Data
    private var primaryTask: Task<Void, Never>?
    private var secondaryTask: Task<Void, Never>?

    init(
        host: SubtitleOverlayLoaderHost,
        fetch: @escaping @Sendable (URL) async throws -> Data = { try await OfflineNetworkSession.shared.data(from: $0).0 }
    ) {
        self.host = host
        self.fetch = fetch
    }

    // MARK: - Cancellation

    func cancelPrimary() {
        primaryTask?.cancel()
        primaryTask = nil
    }

    func cancelSecondary() {
        secondaryTask?.cancel()
        secondaryTask = nil
    }

    func cancelAll() {
        cancelPrimary()
        cancelSecondary()
    }

    func clearPrimary() {
        cancelPrimary()
        host?.overlayApplyPrimaryCues(nil)
    }

    // MARK: - Primary

    func loadPrimary(_ track: MediaTrack, ranges: [Range<Double>]? = nil) {
        cancelPrimary()
        host?.overlayApplyPrimaryCues(nil)
        guard track.deliverySource != nil else {
            PlozzLog.playback.debug("Selected subtitle has no sidecar source; overlay not loaded")
            return
        }
        let id = track.id
        let language = track.language
        let title = track.displayTitle
        let forced = track.isForced
        let needsDetection = (language == nil) && (host?.overlayDetectedLanguage(for: id) == nil)
        primaryTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self, let host = self.host else { return }
            do {
                guard let url = try await host.overlayResolveDeliveryURL(track) else { return }
                guard let payload = try await self.fetchPayload(
                    from: url,
                    id: id,
                    language: language,
                    title: title,
                    forced: forced,
                    ranges: ranges,
                    shouldDetectLanguage: needsDetection
                ) else {
                    guard host.primarySubtitleSelectionID == id else { return }
                    #if DEBUG
                    host.overlaySetPrimaryDiagnostic(route: "overlay · decode-fail", cues: nil)
                    #endif
                    return
                }
                try Task.checkCancellation()
                let storedNew = payload.detectedLanguage != nil
                    && host.overlayDetectedLanguage(for: id) == nil
                if let detected = payload.detectedLanguage, storedNew {
                    host.overlayRecordDetectedLanguage(detected, for: id)
                }
                if host.primarySubtitleSelectionID == id {
                    host.overlayApplyPrimaryCues(payload.stream)
                    #if DEBUG
                    host.overlaySetPrimaryDiagnostic(route: "overlay", cues: payload.stream.cues.count)
                    #endif
                }
                if storedNew { host.overlayReloadTrackOptions() }
            } catch is CancellationError {
            } catch {
                PlozzLog.playback.debug("Overlay subtitle fetch failed (non-fatal)")
                guard host.primarySubtitleSelectionID == id else { return }
                #if DEBUG
                host.overlaySetPrimaryDiagnostic(route: "overlay · fetch-fail", cues: nil)
                #endif
            }
        }
    }

    // MARK: - Secondary (dual)

    func loadSecondary(_ track: MediaTrack, ranges: [Range<Double>]? = nil) {
        cancelSecondary()
        host?.overlayApplySecondaryCues(nil)
        guard track.deliverySource != nil else {
            host?.overlaySetSecondaryStatus(.unavailable)
            return
        }
        host?.overlaySetSecondaryStatus(.loading)
        let id = track.id
        let language = track.language
        let title = track.displayTitle
        let forced = track.isForced
        secondaryTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self, let host = self.host else { return }
            do {
                guard let url = try await host.overlayResolveDeliveryURL(track),
                      let payload = try await self.fetchPayload(
                          from: url,
                          id: id,
                          language: language,
                          title: title,
                          forced: forced,
                          ranges: ranges,
                          shouldDetectLanguage: false
                      ) else {
                    guard host.secondarySubtitleSelectionID == id else { return }
                    host.overlaySetSecondaryStatus(.unavailable)
                    return
                }
                try Task.checkCancellation()
                #if DEBUG
                let range = payload.stream.cues.isEmpty
                    ? "none"
                    : "\(Int(payload.stream.cues.first!.start))s–\(Int(payload.stream.cues.last!.end))s"
                PlozzLog.playback.debug(
                    "Secondary track \(id): fetched \(payload.byteCount) bytes → \(payload.stream.cues.count) cues (\(range))"
                )
                #endif
                guard host.secondarySubtitleSelectionID == id else { return }
                host.overlayApplySecondaryCues(payload.stream)
                host.overlaySetSecondaryStatus(.loaded(cueCount: payload.stream.cues.count))
            } catch is CancellationError {
            } catch {
                PlozzLog.playback.debug("Secondary track \(id) sidecar fetch failed (non-fatal): \(error.localizedDescription)")
                guard host.secondarySubtitleSelectionID == id else { return }
                host.overlaySetSecondaryStatus(.unavailable)
            }
        }
    }

    // MARK: - Fetch / parse (off the main actor)

    private nonisolated func fetchPayload(
        from url: URL,
        id: Int,
        language: String?,
        title: String,   // l10n:content — subtitle track name from the server
        forced: Bool,
        ranges: [Range<Double>]?,
        shouldDetectLanguage: Bool
    ) async throws -> ParsedSubtitlePayload? {
        let data = try await fetch(url)
        try Task.checkCancellation()
        guard let text = SubtitleCueParser.decodeText(data, language: language) else {
            PlozzLog.playback.error(
                "Subtitle sidecar decode failed (\(data.count) bytes); unknown text encoding"
            )
            return nil
        }
        var stream = SubtitleCueParser.parse(
            text,
            id: id,
            language: language,
            title: title,
            sourceTrackID: id,
            isForced: forced
        )
        if let ranges { stream.cues = stream.cues.placedInPlaylist(ranges) }
        try Task.checkCancellation()
        let detected = shouldDetectLanguage ? Self.detectLanguage(in: stream.cues) : nil
        return ParsedSubtitlePayload(
            stream: stream,
            detectedLanguage: detected,
            byteCount: data.count
        )
    }

    nonisolated static func detectLanguage(in cues: [SubtitleCue]) -> String? {
        #if canImport(NaturalLanguage)
        var sample = ""
        for cue in cues {
            guard let line = cue.text, !line.isEmpty else { continue }
            sample += line
            sample += "\n"
            if sample.count > 4000 { break }
        }
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 24 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue
        #else
        return nil
        #endif
    }
}

@MainActor
protocol SubtitleOverlayLoaderHost: AnyObject {
    var primarySubtitleSelectionID: Int? { get }
    var secondarySubtitleSelectionID: Int? { get }

    func overlayResolveDeliveryURL(_ track: MediaTrack) async throws -> URL?

    func overlayApplyPrimaryCues(_ stream: SubtitleCueStream?)
    func overlayApplySecondaryCues(_ stream: SubtitleCueStream?)

    func overlayDetectedLanguage(for id: Int) -> String?
    func overlayRecordDetectedLanguage(_ language: String, for id: Int)

    func overlayReloadTrackOptions()
    func overlaySetSecondaryStatus(_ status: SecondarySubtitleStatus)

    #if DEBUG
    func overlaySetPrimaryDiagnostic(route: String, cues: Int?)
    #endif
}
