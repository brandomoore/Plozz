import CoreModels
import Foundation
import Observation

public struct LiveTVWatchFailure: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let channelID: String
    public let error: LiveTVPlaybackPreparationError
    public let isGuideOnly: Bool
    public let currentToStop: UUID?
    public let playbackFailure: LiveChannelFailureReport?

    public init(
        id: UUID, channelID: String, error: LiveTVPlaybackPreparationError,
        isGuideOnly: Bool, currentToStop: UUID?, playbackFailure: LiveChannelFailureReport? = nil
    ) {
        self.id = id
        self.channelID = channelID
        self.error = error
        self.isGuideOnly = isGuideOnly
        self.currentToStop = currentToStop
        self.playbackFailure = playbackFailure
    }

    public var message: LocalizedStringResource {
        if isGuideOnly {
            return "This server provides channel listings, but its Live TV playback mode isn't supported yet. You can browse the guide or watch from another source."
        }
        return playbackFailure?.message ?? error.userDescription
    }
}

@MainActor
@Observable
public final class LiveTVPlaybackCoordinator {
    public private(set) var preparation: LiveTVPlaybackPreparation
    public private(set) var pendingWatchChannelID: String?
    public private(set) var watchFailure: LiveTVWatchFailure?
    public private(set) var isActive = true
    public private(set) var isInteractionActive = true
    public private(set) var acceptedWatchID: UUID?
    public private(set) var presentationID = UUID()
    public private(set) var activeBackingChannelID: String?
    private var cleanupCount = 0
    private var suppressedPreviewChannelID: String?

    public var isCleaningUp: Bool { cleanupCount > 0 }
    public var canAutoPreview: Bool {
        isActive && isInteractionActive && !isCleaningUp
            && pendingWatchChannelID == nil && watchFailure == nil
            && suppressedPreviewChannelID == nil
    }

    @ObservationIgnored private let model: LiveTVModel
    @ObservationIgnored private let preview: LiveTVPreviewController
    @ObservationIgnored private let reference: @MainActor (String) -> LiveTVServerChannelReference?
    @ObservationIgnored private let authorizes: @MainActor @Sendable (
        LiveTVChannel, LiveTVServerChannelReference?
    ) -> Bool
    @ObservationIgnored private let guideOnly: @MainActor (String) -> Bool
    @ObservationIgnored private var watchID: UUID?
    @ObservationIgnored private var watchTask: Task<Bool, Never>?
    @ObservationIgnored private var previewTask: Task<Bool, Never>?
    @ObservationIgnored private var previewTaskID: UUID?
    @ObservationIgnored private var previewTaskChannelID: String?
    @ObservationIgnored private var focusedChannelID: String?
    @ObservationIgnored private var pendingTarget: Target?
    @ObservationIgnored private var failedTarget: Target?
    @ObservationIgnored private var failedWatchID: UUID?
    @ObservationIgnored private var reportTail: Task<Void, Never>?
    @ObservationIgnored private var reportID: UUID?
    @ObservationIgnored private var lifecycle = UUID()
    @ObservationIgnored private var interactionRevision = UUID()
    @ObservationIgnored private var hasPlayerPresentation = false

    private struct Target {
        let channel: LiveTVChannel
        let reference: LiveTVServerChannelReference?
        let candidates: [LiveTVChannel]
        let origin: LiveTVGuideRowID?
        let expandsPlayer: Bool
        let archiveProgram: LiveTVProgram?
    }

    public init(
        model: LiveTVModel,
        preview: LiveTVPreviewController,
        preparation: LiveTVPlaybackPreparation,
        reference: @escaping @MainActor (String) -> LiveTVServerChannelReference?,
        isAuthorized: @escaping @MainActor @Sendable (
            LiveTVChannel, LiveTVServerChannelReference?
        ) -> Bool,
        isGuideOnly: @escaping @MainActor (String) -> Bool = { _ in false }
    ) {
        self.model = model
        self.preview = preview
        self.preparation = preparation
        self.reference = reference
        self.authorizes = isAuthorized
        self.guideOnly = isGuideOnly
    }

    @discardableResult
    public func preparePreview(_ request: LiveTVPreviewRequest) async -> Bool {
        guard canAutoPreview, !Task.isCancelled,
              preview.pendingRequest == request,
              let channel = model.playbackChannels(for: request.channelID).first,
              !guideOnly(channel.id) else { return false }
        cancelPreviewPreparation()
        let serverReference = reference(channel.id)
        let boundary = lifecycle
        let interaction = interactionRevision
        let id = UUID()
        previewTaskID = id
        previewTaskChannelID = request.channelID
        let task = Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self, self.canAutoPreview, self.previewTaskID == id,
                  self.interactionRevision == interaction, !Task.isCancelled else { return false }
            let accepts = { [weak self] in
                guard let self, self.canAutoPreview, self.previewTaskID == id,
                      self.lifecycle == boundary, self.interactionRevision == interaction,
                      !Task.isCancelled else { return false }
                return self.preview.canCommitPreview(request)
            }
            return await self.preparation.prepare(
                channel, serverReference: serverReference,
                isAuthorized: self.authorization(for: channel, reference: serverReference, boundary: boundary),
                commit: { [weak self] in
                    guard accepts(), let self else { return false }
                    let committed = self.preview.commitPreview(request)
                    if !committed { self.model.clearTuneFailure() }
                    return committed
                },
                accept: accepts
            )
        }
        previewTask = task
        let accepted = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if previewTaskID == id {
            previewTask = nil
            previewTaskID = nil
            previewTaskChannelID = nil
        }
        synchronizePlayerState()
        return accepted
    }

    @discardableResult
    public func watch(
        _ channelID: String,
        preferredBackingChannelID: String? = nil,
        origin: LiveTVGuideRowID? = nil,
        expandsPlayer: Bool = true,
        archiveProgram: LiveTVProgram? = nil
    ) -> Task<Bool, Never> {
        cancelWatch()
        guard isActive, isInteractionActive, let channel = model.channel(id: channelID) else {
            return Task { false }
        }
        cancelPreviewPreparation()
        suppressedPreviewChannelID = nil
        var candidates = model.playbackChannels(for: channelID)
        if let archiveProgram { candidates.removeAll { $0.id != archiveProgram.channelID } }
        if candidates.isEmpty { candidates = [channel] }
        if let preferredBackingChannelID,
           let index = candidates.firstIndex(where: { $0.id == preferredBackingChannelID }),
           index > 0 {
            let chosen = candidates.remove(at: index)
            candidates.insert(chosen, at: 0)
        }
        let primaryCandidate = candidates[0]
        return beginWatch(Target(
            channel: channel, reference: reference(primaryCandidate.id),
            candidates: candidates, origin: origin,
            expandsPlayer: expandsPlayer || archiveProgram != nil,
            archiveProgram: archiveProgram
        ))
    }

    @discardableResult
    public func expandPreview(presentationID: UUID, preparedID: UUID) -> Bool {
        guard isInteractionActive, ownsPlayerPresentation(presentationID),
              preparation.current?.id == preparedID else { return false }
        validateAuthorization()
        guard let current = preparation.current, current.id == preparedID,
              authorizes(current.channel, current.serverReference) else { return false }
        cancelWatch()
        cancelPreviewPreparation()
        suppressedPreviewChannelID = nil
        preview.watch(current.channel.id, origin: preview.watchOrigin)
        acceptedWatchID = UUID()
        synchronizePlayerState()
        return preview.isExpanded
    }

    @discardableResult
    public func stopCurrentAndRetry(_ failure: LiveTVWatchFailure) -> Task<Bool, Never> {
        guard failure.id == failedWatchID, failure.error == .tunerUnavailable,
              let currentID = failure.currentToStop, preparation.current?.id == currentID,
              let target = failedTarget, isActive, isInteractionActive,
              authorizes(target.channel, target.reference) else { return Task { false } }
        cancelWatch()
        cancelPreviewPreparation()
        suppressedPreviewChannelID = nil
        return beginWatch(target, stopping: currentID)
    }

    public func dismissFailure() {
        watchFailure = nil
    }

    public func cancelWatch() {
        suppressPreview(of: pendingWatchChannelID)
        watchID = nil
        pendingWatchChannelID = nil
        pendingTarget = nil
        watchTask?.cancel()
        watchTask = nil
        dismissFailure()
        failedTarget = nil
        failedWatchID = nil
    }

    public func focus(_ channelID: String?) {
        if let channelID, channelID != focusedChannelID {
            focusedChannelID = channelID
            if isInteractionActive { suppressedPreviewChannelID = nil }
        }
        preview.focus(channelID)
    }

    public func setInteractionActive(_ active: Bool) {
        guard isInteractionActive != active else { return }
        isInteractionActive = active
        interactionRevision = UUID()
        if !active {
            suppressPreview(of: pendingWatchChannelID ?? previewTaskChannelID ?? preview.pendingRequest?.channelID)
            cancelWatch()
            cancelPreviewPreparation()
            preview.setBrowsingActive(false)
        }
    }

    public func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if !active { stop() }
    }

    public func stop(returningToGuideFrom channelID: String? = nil) {
        lifecycle = UUID()
        suppressPreview(of: channelID ?? pendingWatchChannelID ?? previewTaskChannelID)
        cancelWatch()
        cancelPreviewPreparation()
        preparation.stop()
        preview.stop(preservingGuideReturn: channelID != nil)
        retirePresentation()
    }

    @discardableResult
    public func adoptPreparation(_ replacement: LiveTVPlaybackPreparation) -> Bool {
        guard isActive else { return false }
        replacement.validateAuthorization()
        if let current = replacement.current, !authorizes(current.channel, current.serverReference) {
            replacement.failCurrent(id: current.id, reason: .sourceUnavailable)
        }
        cancelWatch()
        cancelPreviewPreparation()
        preparation = replacement
        reportTail = nil
        reportID = nil
        suppressedPreviewChannelID = nil
        if let current = replacement.current { preview.watch(current.channel.id) }
        synchronizePlayerState()
        acceptedWatchID = UUID()
        return replacement.current != nil
    }

    private func suppressPreview(of channelID: String?) {
        guard let channelID else { return }
        suppressedPreviewChannelID = channelID
        focusedChannelID = channelID
    }

    private func cancelPreviewPreparation() {
        previewTask?.cancel()
        previewTask = nil
        previewTaskID = nil
        previewTaskChannelID = nil
    }

    public func validateAuthorization() {
        preparation.validateAuthorization()
        if let pendingTarget, !authorizes(pendingTarget.channel, pendingTarget.reference) {
            cancelWatch()
        }
        if let failedTarget, !authorizes(failedTarget.channel, failedTarget.reference) {
            dismissFailure()
            self.failedTarget = nil
            failedWatchID = nil
        }
        synchronizePlayerState()
    }

    @discardableResult
    public func report(_ update: LiveTVPlaybackUpdate, for id: UUID) -> Task<Void, Never> {
        guard isActive, preparation.current?.id == id else { return Task {} }
        if reportID != id {
            reportTail = nil
            reportID = id
        }
        let previous = reportTail
        let task = Task(priority: .userInitiated) { @MainActor [weak self] in
            await previous?.value
            guard let self, self.isActive, self.preparation.current?.id == id else { return }
            await self.preparation.report(update, for: id)
            self.synchronizePlayerState()
        }
        reportTail = task
        return task
    }

    public func playbackFailed(_ id: UUID, report: LiveChannelFailureReport? = nil) {
        guard let current = preparation.current, current.id == id else { return }
        let notify = preview.isExpanded && watchID == nil && !preparation.isPreparing
        preparation.failCurrent(id: id, report: report)
        synchronizePlayerState()
        if notify {
            watchFailure = LiveTVWatchFailure(
                id: UUID(), channelID: current.channel.id, error: .playbackFailed,
                isGuideOnly: false, currentToStop: nil, playbackFailure: report
            )
        }
    }

    public func confirmWatching(_ id: UUID) {
        validateAuthorization()
        guard isActive, preview.isExpanded, let current = preparation.current,
              current.id == id else { return }
        _ = model.recordWatched(current.channel.id)
    }

    public func synchronizePlayerState() {
        guard preparation.current == nil && preparation.retainedForReplacement == nil else {
            hasPlayerPresentation = true
            return
        }
        if !hasPlayerPresentation, model.playingChannelID == nil, preview.isRestoringGuideFocus,
           preview.watchOrigin != nil { return }
        if hasPlayerPresentation { retirePresentation() }
        activeBackingChannelID = nil
        model.stop()
        if watchID == nil && !preparation.isPreparing && preview.pendingRequest == nil {
            preview.playbackEnded()
        }
    }

    public func ownsPlayerPresentation(_ id: UUID) -> Bool {
        isActive && presentationID == id && (preparation.current != nil || preparation.retainedForReplacement != nil)
    }

    private func retirePresentation() {
        presentationID = UUID()
        hasPlayerPresentation = false
    }

    private func beginWatch(_ target: Target, stopping currentID: UUID? = nil) -> Task<Bool, Never> {
        let id = UUID()
        let boundary = lifecycle
        let interaction = interactionRevision
        watchID = id
        pendingWatchChannelID = target.channel.id
        pendingTarget = target
        let runWatch: @MainActor @Sendable () async -> Bool = { [weak self] in
            guard let self else { return false }
            defer {
                self.finishWatch(id)
                self.synchronizePlayerState()
            }
            guard self.watchID == id, self.isActive, self.isInteractionActive,
                  self.interactionRevision == interaction, !Task.isCancelled else { return false }
            var committed = false
            var lastError: LiveTVPlaybackPreparationError?
            var lastWasGuideOnly = false
            var lastAuthorized = false
            var lastCandidateRef: LiveTVServerChannelReference?
            var lastCandidate = target.channel
            let candidates = target.candidates.isEmpty ? [target.channel] : target.candidates

            for (candidateIndex, candidate) in candidates.enumerated() {
                guard self.watchID == id, self.isActive, self.isInteractionActive,
                      self.interactionRevision == interaction, !Task.isCancelled else { return false }
                let candidateRef = self.reference(candidate.id)
                lastCandidate = candidate
                let authorized = self.authorization(
                    for: candidate, reference: candidateRef, boundary: boundary,
                    requiresReplay: target.archiveProgram != nil
                )
                if candidateIndex == 0, let currentID {
                    guard self.preparation.current?.id == currentID,
                          let accountID = candidateRef?.accountID, authorized() else {
                        self.finishWatch(id)
                        return false
                    }
                    let stopped = await self.stopCurrentAndWait(currentID: currentID, accountID: accountID)
                    self.synchronizePlayerState()
                    guard stopped, self.watchID == id, self.isInteractionActive,
                          self.interactionRevision == interaction, authorized(), !Task.isCancelled else { return false }
                }
                let isGuideOnly = self.guideOnly(candidate.id)
                if isGuideOnly {
                    lastWasGuideOnly = true
                    lastError = .unsupportedPlaybackMode
                    lastAuthorized = authorized()
                    lastCandidateRef = candidateRef
                    continue
                }
                let accepts = { [weak self] in
                    guard let self, self.watchID == id, self.isActive, self.isInteractionActive,
                          self.lifecycle == boundary, self.interactionRevision == interaction,
                          !Task.isCancelled else { return false }
                    return true
                }
                let didCommit = await self.preparation.prepare(
                    candidate, serverReference: candidateRef, archiveProgram: target.archiveProgram,
                    isAuthorized: authorized,
                    commit: { [weak self] in
                        guard accepts(), let self else { return false }
                        self.preview.watch(
                            target.channel.id, origin: target.origin, expandsPlayer: target.expandsPlayer
                        )
                        guard !self.model.tuneFailed else {
                            self.model.clearTuneFailure()
                            return false
                        }
                        self.activeBackingChannelID = candidate.id
                        return true
                    },
                    accept: accepts
                )
                if didCommit {
                    committed = true
                    break
                }
                guard self.watchID == id, !Task.isCancelled, self.isActive, self.isInteractionActive,
                      self.interactionRevision == interaction else { return false }
                let failure = self.preparation.failure ?? .preparationFailed
                lastWasGuideOnly = false
                lastError = failure
                lastAuthorized = authorized()
                lastCandidateRef = candidateRef
                if failure == .authorizationChanged { break }
            }
            guard self.watchID == id else { return false }
            self.finishWatch(id)
            if committed { self.acceptedWatchID = id }
            if !committed, !Task.isCancelled, self.isInteractionActive,
               self.interactionRevision == interaction, lastAuthorized {
                let error = lastWasGuideOnly ? .unsupportedPlaybackMode : (lastError ?? .preparationFailed)
                let failed = Target(
                    channel: lastCandidate, reference: lastCandidateRef,
                    candidates: [lastCandidate], origin: target.origin, expandsPlayer: target.expandsPlayer,
                    archiveProgram: target.archiveProgram
                )
                self.failedTarget = failed
                self.failedWatchID = id
                self.watchFailure = LiveTVWatchFailure(
                    id: id, channelID: target.channel.id, error: error, isGuideOnly: lastWasGuideOnly,
                    currentToStop: error == .tunerUnavailable ? self.relevantCurrent(for: failed) : nil
                )
            }
            self.synchronizePlayerState()
            return committed
        }
        let task: Task<Bool, Never>
        if #available(iOS 26.0, tvOS 26.0, macOS 26.0, *) {
            task = Task.immediate(priority: .userInitiated) { @MainActor in
                await runWatch()
            }
        } else {
            task = Task(priority: .userInitiated) { @MainActor in
                await runWatch()
            }
        }
        if watchID == id { watchTask = task }
        return task
    }

    private func stopCurrentAndWait(currentID: UUID, accountID: String) async -> Bool {
        cleanupCount += 1
        defer { cleanupCount -= 1 }
        return await preparation.stopAndWait(currentID: currentID, accountID: accountID)
    }

    private func finishWatch(_ id: UUID) {
        guard watchID == id else { return }
        watchID = nil
        pendingWatchChannelID = nil
        pendingTarget = nil
        watchTask = nil
    }

    private func authorization(
        for channel: LiveTVChannel,
        reference: LiveTVServerChannelReference?,
        boundary: UUID, requiresReplay: Bool = false
    ) -> @MainActor @Sendable () -> Bool {
        { [weak self] in
            guard let self, self.isActive, self.lifecycle == boundary else { return false }
            if requiresReplay, self.model.channel(id: channel.id)?.replayAvailability != channel.replayAvailability {
                return false
            }
            return self.authorizes(channel, reference)
        }
    }

    private func relevantCurrent(for target: Target) -> UUID? {
        guard let current = preparation.current, let active = current.serverReference,
              let candidate = target.reference,
              current.channel.source == target.channel.source,
              active.accountID == candidate.accountID,
              active.authorizationID == candidate.authorizationID else { return nil }
        return current.id
    }
}

@MainActor
public enum LiveTVPlaybackCatalogAuthorization {
    public static func allows(
        _ channel: LiveTVChannel,
        reference: LiveTVServerChannelReference?,
        model: LiveTVModel,
        imports: LiveTVImportModel,
        configuration: LiveTVSourcesConfiguration,
        libraryService: LibraryChannelService? = nil
    ) -> Bool {
        guard let live = model.backingChannel(id: channel.id),
              live.source == channel.source, live.configuredSourceID == channel.configuredSourceID,
              live.streamURL == channel.streamURL, live.httpHeaders == channel.httpHeaders else { return false }
        if channel.source == .plozz {
            return reference == nil && libraryService?.channels.contains {
                $0.id == channel.id && $0.configuredSourceID == channel.configuredSourceID
            } == true
        }
        guard let sourceID = imports.configuredSourceIDByChannel[channel.id] else { return false }
        if let reference {
            return reference.sourceID == sourceID
                && imports.serverChannelReferences[channel.id] == reference
                && configuration.servers.contains {
                    $0.id == sourceID && $0.accountID == reference.accountID && $0.isEnabled
                }
        }
        guard imports.serverChannelReferences[channel.id] == nil,
              let source = configuration.playlists.first(where: { $0.id == sourceID && $0.isEnabled }),
              let imported = imports.configuration.playlists.first(where: { $0.id == sourceID })
        else { return false }
        return source.playlistURL == imported.playlistURL
    }
}
