import Foundation
import Observation

public enum CloudSyncRecoveryResult: Equatable, Sendable {
    case completed
    case unavailable
    case interrupted
    case failed
}

public enum CloudSyncRecoveryAction: Sendable {
    case reload
    case reset
    case erase

    public var progressMessage: LocalizedStringResource {
        switch self {
        case .reload: "Reloading from iCloud…"
        case .reset: "Resetting iCloud Sync…"
        case .erase: "Erasing Plozz sync data…"
        }
    }

    public func message(for result: CloudSyncRecoveryResult) -> LocalizedStringResource {
        switch (self, result) {
        case (.reload, .completed): "Reloaded the latest settings from iCloud."
        case (.reset, .completed): "Reset iCloud Sync using this device's settings."
        case (.erase, .completed): "Erased Plozz sync data. iCloud Sync is off on this device."
        case (.erase, .unavailable): "Plozz could not access iCloud. Check that you are signed in to iCloud and try again."
        case (_, .unavailable): "iCloud Sync is unavailable. Check that it is on and you are signed in to iCloud."
        case (.reload, .interrupted): "Reload was interrupted. Try again."
        case (.reset, .interrupted): "Reset was interrupted. Try again."
        case (.erase, .interrupted): "Erasing was interrupted. Some data may already be deleted. Try again."
        case (.reload, .failed): "Couldn’t reload from iCloud. Try again."
        case (.reset, .failed): "Couldn't reset iCloud Sync. Try again."
        case (.erase, .failed): "Could not finish erasing Plozz sync data. Some data may already be deleted. Check iCloud and try again."
        }
    }
}

// MARK: - CloudSyncStatus
@MainActor
@Observable
public final class CloudSyncStatus {
    enum ErrorReason: Equatable, Sendable {
        case accountTemporarilyUnavailable
        case localDataUnavailable
    }

    public enum Phase: Equatable, Sendable {
        case disabled       // feature flag off
        case signedOut      // confirmed absence of an iCloud account
        case idle           // up to date, nothing in flight
        case syncing        // a fetch or send is in progress
        case error          // last attempt failed (see message)
    }

    public internal(set) var phase: Phase = .disabled
    public internal(set) var lastSyncedAt: Date?
    public internal(set) var lastErrorMessage: String?
    private(set) var lastErrorReason: ErrorReason?
    public internal(set) var lastDiagnostic: String?
    public internal(set) var accountTag: String?
    public internal(set) var syncedRecordCount: Int?
    public private(set) var isRecovering = false
    public private(set) var recoveryResult: CloudSyncRecoveryResult?

    @ObservationIgnored private var pendingErrorTask: Task<Void, Never>?
    @ObservationIgnored private var pendingErrorIsRetrying = false

    public init() {}

    @discardableResult
    public func recover(
        operation: @Sendable () async -> CloudSyncRecoveryResult
    ) async -> CloudSyncRecoveryResult? {
        guard !isRecovering else { return nil }
        isRecovering = true
        recoveryResult = nil
        let result = await operation()
        recoveryResult = result
        isRecovering = false
        return result
    }

    func setPhase(_ newPhase: Phase, syncedNow: Bool = false) {
        pendingErrorTask?.cancel(); pendingErrorTask = nil
        pendingErrorIsRetrying = false
        phase = newPhase
        if syncedNow {
            lastSyncedAt = Date()
            lastDiagnostic = nil
            lastErrorMessage = nil
            lastErrorReason = nil
        }
    }

    func setError(
        _ message: String, diagnostic: String?, reason: ErrorReason? = nil, // l10n:content — OS/CloudKit-supplied, already-localized error text
        retryGrace: Duration? = nil
    ) {
        lastErrorMessage = message
        lastErrorReason = reason
        if let diagnostic { lastDiagnostic = diagnostic }
        if retryGrace != nil, phase != .error { phase = .syncing }
        if retryGrace == nil, pendingErrorIsRetrying {
            pendingErrorTask?.cancel()
            pendingErrorTask = nil
            pendingErrorIsRetrying = false
        }
        guard phase != .error, pendingErrorTask == nil else { return }
        pendingErrorIsRetrying = retryGrace != nil
        pendingErrorTask = Task { [weak self] in
            try? await Task.sleep(for: retryGrace ?? .milliseconds(3_500))
            guard !Task.isCancelled, let self else { return }
            self.phase = .error
            self.pendingErrorTask = nil
            self.pendingErrorIsRetrying = false
        }
    }

    public var summary: LocalizedStringResource {
        switch phase {
        case .disabled:  return "Off"
        case .signedOut: return "Sign in to iCloud to sync"
        case .syncing:   return "Syncing…"
        case .error:
            if lastErrorReason == .accountTemporarilyUnavailable {
                return "iCloud is temporarily unavailable. Try again shortly."
            }
            if lastErrorReason == .localDataUnavailable {
                return "Some local data could not be prepared for sync. Saved data has not been removed."
            }
            return lastErrorMessage.map { "Couldn’t sync — \($0)" } ?? "Couldn’t sync"
        case .idle:
            guard let lastSyncedAt else { return "On" }
            return "Up to date · synced \(Self.relative(lastSyncedAt))"
        }
    }

    private static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    public var summaryLineParts: (summary: LocalizedStringResource,
                                  diagnostic: String?,
                                  detail: LocalizedStringResource?) {
        (summary, lastDiagnostic, itemsDetail)
    }

    public var itemsDetail: LocalizedStringResource? {
        switch (syncedRecordCount, accountTag) {
        case let (n?, tag?):
            return "\(n) items in iCloud  ·  identity \(tag)…  (should match every device)"
        case let (n?, nil):
            return "\(n) items in iCloud  (should match every device)"
        case let (nil, tag?):
            return "identity \(tag)…  (should match every device)"
        case (nil, nil):
            return nil
        }
    }
}
