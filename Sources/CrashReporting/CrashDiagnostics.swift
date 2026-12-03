import Foundation
import CoreModels
import CoreNetworking
#if canImport(Sentry)
import Sentry
#endif

public enum DiagnosticSubmission: Equatable, Sendable {
    case sent(DiagnosticReference)
    case unconfirmed(DiagnosticReference)
    case reportWithoutMessage(DiagnosticReference)
    case failed

    public var isSent: Bool {
        if case .sent = self { return true }
        return false
    }
}

enum DiagnosticHandoff: Equatable {
    case queued(DiagnosticReference)
    case reportWithoutMessage(DiagnosticReference)
    case failed

    var isQueued: Bool {
        if case .queued = self { return true }
        return false
    }
}

/// On-demand technical reports constructed from allowlisted fields.
/// Raw activity messages and free-form playback traces never become attachments.
/// The playback export includes independently retained, typed failure snapshots
/// in both Debug and Release, correlated within this submission only.
///
/// This deliberately piggybacks on the existing opt-in Sentry pipe: it only does
/// anything when crash reporting is both **configured** (a DSN was baked into the
/// build) *and* **enabled** (the user turned it on in Help & Diagnostics, so the
/// SDK is actually running). Otherwise it sends nothing and returns `.failed`, and
/// the caller should tell the user to turn crash reporting on first.
public enum CrashDiagnostics {
    /// A pasted Plozz field dump is evidence, not a description of the problem.
    public static func normalizedNote(_ note: String?) -> String? {
        guard let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else {
            return nil
        }
        if note.hasPrefix("format=plozz-"),
           note.split(whereSeparator: \.isWhitespace).allSatisfy({ $0.contains("=") }) {
            return nil
        }
        return note
    }

    /// Send a filtered diagnostic attachment and explicitly submitted feedback.
    /// Local SDK handoff is not confirmation of server delivery.
    @MainActor
    @discardableResult
    public static func send(
        note: String? = nil, issue: PlaybackDiagnosticReport? = nil, episodeRail: EpisodeRailDiagnostic? = nil
    ) async -> DiagnosticSubmission {
        guard let note = normalizedNote(note) else {
            PlozzLog.app.error("A message is required to submit diagnostics; nothing submitted.")
            return .failed
        }
        #if canImport(Sentry)
        guard SentrySDK.isEnabled else { return .failed }
        let scope = DiagnosticExportScope()
        let playbackJournal = await PlaybackDiagnosticJournal.shared.export(scope: scope)
        return await DiagnosticDelivery.shared.confirm { reportID, feedbackID in
            send(
                note: note,
                isEnabled: SentrySDK.isEnabled,
                issue: issue,
                episodeRail: episodeRail,
                activity: { PlozzLog.activityExport(scope: scope) },
                sourceDiagnostics: { LiveTVSourceDiagnostics.captureExport(scope: scope) },
                preparationDiagnostics: { PlaybackPreparationDiagnostics.export(scope: scope) },
                libraryDiagnostics: { LibraryDiagnosticJournal.shared.export(scope: scope) },
                searchDiagnostics: { SearchDiagnosticJournal.shared.export(scope: scope) },
                connectionDiagnostics: { ServerConnectionDiagnostics.shared.export(scope: scope) },
                playbackDiagnostics: playbackJournal,
                captureEvent: { event, attachment in
                    event.eventId = reportID
                    return SentrySDK.capture(event: event) { scope in
                        scope.addAttachment(attachment)
                    }
                },
                captureFeedback: { event in
                    event.eventId = feedbackID
                    return SentrySDK.capture(event: event)
                }
            )
        }
        #else
        return .failed
        #endif
    }

    #if canImport(Sentry)
    @MainActor
    static func send(
        note: String?,
        isEnabled: Bool,
        issue: PlaybackDiagnosticReport? = nil,
        episodeRail: EpisodeRailDiagnostic? = nil,
        activity: @MainActor () -> PlozzLog.ActivityExport = { PlozzLog.activityExport() },
        sourceDiagnostics: @MainActor () -> LiveTVSourceDiagnostics.Export = {
            LiveTVSourceDiagnostics.captureExport(scope: DiagnosticExportScope())
        },
        preparationDiagnostics: @MainActor () -> PlaybackPreparationDiagnostics.Export = {
            PlaybackPreparationDiagnostics.export(scope: DiagnosticExportScope())
        },
        libraryDiagnostics: @MainActor () -> LibraryDiagnosticJournal.Export = {
            LibraryDiagnosticJournal.shared.export(scope: DiagnosticExportScope())
        },
        searchDiagnostics: @MainActor () -> SearchDiagnosticJournal.Export = {
            SearchDiagnosticJournal.shared.export(scope: DiagnosticExportScope())
        },
        connectionDiagnostics: @MainActor () -> ServerConnectionDiagnostics.Export = {
            ServerConnectionDiagnostics.shared.export(scope: DiagnosticExportScope())
        },
        playbackDiagnostics: PlaybackDiagnosticJournal.Export? = nil,
        operations: PerformanceDiagnostics = .shared,
        captureEvent: (Event, Attachment) -> SentryId,
        captureFeedback: (Event) -> SentryId
    ) -> DiagnosticHandoff {
        guard let message = normalizedNote(note) else {
            PlozzLog.app.error("A message is required to submit diagnostics; nothing submitted.")
            return .failed
        }
        guard isEnabled else { return .failed }

        let reference = DiagnosticReference()
        let report = TechnicalReport(
            reference: reference.code,
            issueDetails: issue?.supportText, episodeRail: episodeRail,
            activity: activity(), sources: sourceDiagnostics(), preparation: preparationDiagnostics(),
            library: libraryDiagnostics(), connections: connectionDiagnostics(),
            playback: playbackDiagnostics,
            search: searchDiagnostics(),
            operations: operations.snapshot()
        )
        let body: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            body = try encoder.encode(report)
        } catch {
            PlozzLog.app.error("Unable to encode the privacy-filtered diagnostic report; nothing submitted.")
            return .failed
        }
        guard body.count <= 4 * 1_024 * 1_024 else {
            PlozzLog.app.error("Privacy-filtered diagnostic report exceeded its size limit; nothing submitted.")
            return .failed
        }
        let attachment = Attachment(
            data: body,
            filename: "plozz-diagnostics.json",
            contentType: "application/json"
        )

        let event = Event(level: .info)
        event.message = SentryMessage(formatted: "User diagnostics report")
        event.tags = ["report.kind": "user-diagnostics", "report.reference": reference.code]
        let eventID = captureEvent(event, attachment)
        guard eventID != .empty else { return .failed }

        let feedback = SentryFeedback(
            message: message,
            name: nil,
            email: nil,
            source: .custom,
            associatedEventId: eventID
        )
        // Sentry's feedback convenience API bypasses beforeSend. Keep this a
        // normal event until our privacy hook scrubs it and sets the feedback type.
        let feedbackEvent = Event(level: .info)
        feedbackEvent.tags = ["report.kind": "user-feedback", "report.reference": reference.code]
        feedbackEvent.context = ["feedback": feedback.serialize()]
        return captureFeedback(feedbackEvent) != .empty ? .queued(reference) : .reportWithoutMessage(reference)
    }

    private struct TechnicalReport: Encodable {
        let format = "plozz-user-diagnostics-2"
        let reference: String
        let issueDetails: String?
        let episodeRail: EpisodeRailDiagnostic?
        let activity: PlozzLog.ActivityExport
        let sources: LiveTVSourceDiagnostics.Export
        let preparation: PlaybackPreparationDiagnostics.Export
        let library: LibraryDiagnosticJournal.Export
        let connections: ServerConnectionDiagnostics.Export
        let playback: PlaybackDiagnosticJournal.Export?
        let search: SearchDiagnosticJournal.Export
        let operations: PerformanceDiagnostics.Snapshot?
    }
    #endif

    /// Whether a diagnostics report can actually be sent right now (the SDK is
    /// live). UIs can use this to enable/disable a "Send to developer" button,
    /// though gating on the crash-reporting consent flag is usually clearer.
    @MainActor
    public static var isAvailable: Bool {
        #if canImport(Sentry)
        return SentrySDK.isEnabled
        #else
        return false
        #endif
    }
}
