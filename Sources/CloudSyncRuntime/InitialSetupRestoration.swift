import Observation
import CoreModels
import CoreNetworking
import FeatureSyncCloud
import FeatureSyncSetup

@MainActor
@Observable
public final class InitialSetupRestoration {
    public typealias Phase = InitialSetupRestorationPhase

    public private(set) var phase: Phase = .hidden
    public private(set) var activity: InitialSetupRestorationActivity?
    public private(set) var isManualSetupPending: Bool
    public private(set) var completedManualSetupProfileID: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var presentationTask: Task<Void, Never>?
    @ObservationIgnored private var inactivityTask: Task<Void, Never>?
    @ObservationIgnored private var manualSetupTask: Task<Void, Never>?
    @ObservationIgnored private let flag: SyncSetupFeatureFlag
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private var lastProgress: ContinuousClock.Instant?
    @ObservationIgnored private var generation = 0

    static let progressDelay: Duration = .milliseconds(250)
    static let inactivityDelay: Duration = .seconds(60)
    public var needsRestoration: Bool { flag.isInitialRestorationPending }

    public convenience init(flag: SyncSetupFeatureFlag = .init()) {
        self.init(flag: flag, now: { .now })
    }

    init(flag: SyncSetupFeatureFlag, now: @escaping () -> ContinuousClock.Instant) {
        self.flag = flag
        self.now = now
        self.isManualSetupPending = flag.isManualSetupPending
        self.completedManualSetupProfileID = flag.completedManualSetupProfileID
        if flag.isInitialRestorationPending && !flag.isManualSetupPending {
            phase = .checking
            activity = .checkingICloud
            recordProgress()
        }
    }

    private func schedulePresentation(after delay: Duration, action: @escaping @MainActor () -> Void) {
        let current = generation
        presentationTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
                guard !Task.isCancelled, self?.generation == current else { return }
                action()
            } catch is CancellationError {
                return
            } catch {
                assertionFailure("Unexpected restoration clock failure: \(error)")
            }
        }
    }

    public func prepareFirstSetup(
        _ setup: SyncSetupService, profiles: ProfilesModel, restore: @escaping @MainActor () -> Void
    ) {
        guard setup.needsOnboardingChoice else { return }
        if profiles.firstRunProfileSetupComplete {
            setup.finishFirstSetup()
            return
        }
        guard setup.canDiscoverSetup else { return }
        let generation = profiles.selectionGeneration
        checkForExistingSetup {
            guard profiles.selectionGeneration == generation, !profiles.firstRunProfileSetupComplete,
                  setup.beginInitialRestore() else { return }
            restore()
        }
    }

    func checkForExistingSetup(
        lookup: @escaping @Sendable () async throws -> Bool = CloudConfigSyncService.hasExistingSetup,
        restore: @escaping @MainActor () -> Void
    ) {
        guard flag.needsOnboardingChoice, phase == .hidden, task == nil else { return }
        generation += 1
        let current = generation
        phase = .checking
        activity = .checkingICloud
        schedulePresentation(after: .seconds(6)) { [weak self] in
            PlozzLog.sync.info("Initial iCloud lookup timed out; continuing with local setup")
            self?.cancel()
        }
        task = Task { [weak self] in
            let found: Bool
            do {
                found = try await lookup()
            } catch {
                if !Task.isCancelled { PlozzLog.sync.error("Could not check for an existing iCloud setup") }
                found = false
            }
            guard let self, generation == current else { return }
            presentationTask?.cancel()
            presentationTask = nil
            task = nil
            phase = .hidden
            activity = nil
            if found, flag.needsOnboardingChoice, !OfflineMode.shared.isEnabled { restore() }
        }
    }

    public func restoreHousehold(
        from service: CloudConfigSyncService, credentials: ProviderCredentialSync, profiles: ProfilesModel
    ) async -> Bool {
        guard flag.allowsAutomaticSync, !OfflineMode.shared.isEnabled else { return false }
        let report = activityReporter()
        guard await service.activate(initialSetupOnly: true, onInitialSetupActivity: { await report($0) }),
              !Task.isCancelled, flag.allowsAutomaticSync, !OfflineMode.shared.isEnabled else { return false }
        report(nil)
        credentials.reconcile()
        await credentials.finishPendingRestoration()
        guard !Task.isCancelled, flag.allowsAutomaticSync, !OfflineMode.shared.isEnabled,
              credentials.isReadyForManualSetup else { return false }
        return await confirmRestoredSetup(profiles) { await service.hasRestoredProfile($0) }
    }

    func confirmRestoredSetup(
        _ profiles: ProfilesModel, wasRestored: (String) async -> Bool
    ) async -> Bool {
        guard !profiles.firstRunProfileSetupComplete else { return true }
        let profile = profiles.activeProfile
        let selection = profiles.selectionGeneration
        guard !profile.needsSetup, await wasRestored(profile.id) else { return true }
        guard !Task.isCancelled, flag.allowsAutomaticSync, !OfflineMode.shared.isEnabled,
              selection == profiles.selectionGeneration, profile == profiles.activeProfile else { return false }
        do {
            try profiles.confirmPersistedProfile(profile)
            profiles.markFirstRunProfileSetupComplete()
            guard profiles.firstRunProfileSetupComplete else { throw AppError.invalidResponse }
            return true
        } catch {
            PlozzLog.sync.error("Could not confirm the restored household on this device")
            return false
        }
    }

    public func start(
        operation: @escaping @MainActor () async -> Bool,
        onRestored: @escaping @MainActor () -> Void = {}
    ) {
        guard task == nil, !isManualSetupPending else { return }
        flag.isInitialRestorationPending = true
        generation += 1
        let current = generation
        phase = .checking
        activity = .checkingICloud
        recordProgress()
        schedulePresentation(after: Self.progressDelay) { [weak self] in self?.showProgress() }
        task = Task { [weak self] in
            let completed = await operation()
            guard let self, generation == current else { return }
            task = nil
            presentationTask?.cancel()
            presentationTask = nil
            inactivityTask?.cancel()
            inactivityTask = nil
            phase = completed ? .hidden : .unavailable
            activity = nil
            if completed {
                flag.isInitialRestorationPending = false
                onRestored()
            }
        }
    }

    func showProgress() {
        guard phase == .checking else { return }
        phase = .restoring
    }

    func offerManualSetup() {
        guard phase == .checking || phase == .restoring,
              let lastProgress, lastProgress.duration(to: now()) >= Self.inactivityDelay else { return }
        phase = .slow
    }

    public func recordProgress() {
        guard phase == .checking || phase == .restoring || phase == .slow else { return }
        lastProgress = now()
        if phase == .slow { phase = .restoring }
        inactivityTask?.cancel()
        let current = generation
        inactivityTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.inactivityDelay)
                guard !Task.isCancelled, self?.generation == current else { return }
                self?.offerManualSetup()
            } catch is CancellationError {
                return
            } catch {
                assertionFailure("Unexpected restoration inactivity clock failure: \(error)")
            }
        }
    }

    public func activityReporter() -> @MainActor @Sendable (InitialSetupRestorationActivity?) -> Void {
        let current = generation
        return { [weak self] activity in
            guard let self, generation == current,
                  phase == .checking || phase == .restoring || phase == .slow else { return }
            self.activity = activity
            self.recordProgress()
        }
    }

    public func setUpManually(
        pause: @escaping @MainActor () async -> Void,
        onReady: @escaping @MainActor () -> Void = {}
    ) {
        guard phase == .slow || phase == .unavailable else { return }
        flag.isManualSetupPending = true
        flag.isInitialRestorationPending = false
        flag.completedManualSetupProfileID = nil
        completedManualSetupProfileID = nil
        isManualSetupPending = true
        generation += 1
        let current = generation
        let restorationTask = task
        task?.cancel()
        task = nil
        presentationTask?.cancel()
        presentationTask = nil
        inactivityTask?.cancel()
        inactivityTask = nil
        phase = .stopping
        activity = nil
        manualSetupTask = Task { [weak self] in
            await pause()
            await restorationTask?.value
            guard let self, generation == current else { return }
            manualSetupTask = nil
            phase = .hidden
            activity = nil
            onReady()
        }
    }

    public func completeManualSetup(for profileID: String) {
        guard isManualSetupPending, phase == .hidden else { return }
        flag.completedManualSetupProfileID = profileID
        completedManualSetupProfileID = profileID
    }

    @discardableResult
    public func resumeAfterManualSetup(for profileID: String) -> Bool {
        guard isManualSetupPending, phase == .hidden,
              completedManualSetupProfileID == profileID else { return false }
        flag.isManualSetupPending = false
        isManualSetupPending = false
        completedManualSetupProfileID = nil
        return true
    }

    public func cancel() {
        flag.isInitialRestorationPending = false
        generation += 1
        task?.cancel()
        task = nil
        presentationTask?.cancel()
        presentationTask = nil
        inactivityTask?.cancel()
        inactivityTask = nil
        isManualSetupPending = flag.isManualSetupPending
        completedManualSetupProfileID = flag.completedManualSetupProfileID
        phase = .hidden
        activity = nil
    }

    func waitForCompletion() async {
        await task?.value
    }

    func waitForManualSetup() async {
        await manualSetupTask?.value
    }
}
