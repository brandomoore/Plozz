import Foundation
import CoreNetworking

struct ShareEnrichmentSliceResult: Sendable, Equatable {
    var attempted: Int
    var hasMore: Bool
    var retryAfter: Duration? = nil
    var capacity: ShareMetadataCapacitySample? = nil
}

actor ShareMetadataWorkScheduler {
    struct Configuration: Sendable {
        var maxItemsPerSlice: Int
        var maxSliceDuration: Duration
        var delayBetweenSlices: Duration
        var interactiveIdleDelay: Duration
        var blockedPollDelay: Duration
        var preferredBacklogBurst: Int
        var nonPreferredAgePromotion: Duration

        init(
            maxItemsPerSlice: Int = 10,
            maxSliceDuration: Duration = .seconds(2),
            delayBetweenSlices: Duration = .milliseconds(500),
            interactiveIdleDelay: Duration = .seconds(1),
            blockedPollDelay: Duration = .milliseconds(200),
            preferredBacklogBurst: Int = 4,
            nonPreferredAgePromotion: Duration = .seconds(30)
        ) {
            self.maxItemsPerSlice = max(1, maxItemsPerSlice)
            self.maxSliceDuration = maxSliceDuration
            self.delayBetweenSlices = delayBetweenSlices
            self.interactiveIdleDelay = interactiveIdleDelay
            self.blockedPollDelay = blockedPollDelay
            self.preferredBacklogBurst = max(1, preferredBacklogBurst)
            self.nonPreferredAgePromotion = nonPreferredAgePromotion
        }
    }

    struct Snapshot: Sendable, Equatable {
        var queuedBacklogs: Int
        var queuedItems: Int
        var runningAccountKey: String?
        var isWorkerRunning: Bool
    }

    typealias MayRun = @Sendable () async -> Bool
    typealias RunSlice = @Sendable (ShareMetadataBudget) async -> ShareEnrichmentSliceResult
    typealias RunItem = @Sendable (String) async -> Void
    typealias PassAction = @Sendable () async -> Void

    private struct Job {
        var mayRun: MayRun
        var runSlice: RunSlice
        var runItem: RunItem
        var pausePass: PassAction
        var pauseForScope: PassAction
        var finishPass: PassAction
        var notBefore: ContinuousClock.Instant?
        var freshPassRequested = false
    }

    private struct UrgentWork: Equatable {
        var accountKey: String
        var itemID: String
    }

    private enum Work: Equatable {
        case item(UrgentWork)
        case backlog(accountKey: String)

        var accountKey: String {
            switch self {
            case .item(let urgent): urgent.accountKey
            case .backlog(let accountKey): accountKey
            }
        }

        var isBacklog: Bool {
            if case .backlog = self { return true }
            return false
        }
    }

    private enum Outcome {
        case item
        case backlog(ShareEnrichmentSliceResult)
    }

    private struct Running {
        var id: UUID
        var queued: QueuedWork
        var task: Task<Outcome, Never>

        var work: Work { queued.work }
        var registrationGeneration: UInt64 {
            queued.registrationGeneration
        }
    }

    private struct Worker {
        var id: UUID
        var task: Task<Void, Never>
    }

    private struct QueuedWork {
        var work: Work
        var registrationGeneration: UInt64
        var enqueuedAt: ContinuousClock.Instant
        var userRequested = false
    }

    private let configuration: Configuration
    private let clock = ContinuousClock()
    private let fairnessPolicy: ShareBacklogFairnessPolicy
    private var jobs: [String: Job] = [:]
    private var backlogQueue: [QueuedWork] = []
    private var queuedBacklogs: Set<String> = []
    private var urgentQueue: [QueuedWork] = []
    private var queuedUrgentKeys: Set<String> = []
    private var admissionGenerations: [String: UInt64] = [:]
    private var registrationGenerations: [String: UInt64] = [:]
    private var suspensionCounts: [String: Int] = [:]
    private var scopePauseCounts: [String: Int] = [:]
    private var preferredAccountKeys: Set<String> = []
    private var automaticAccountKeys: Set<String>?
    private var automaticScopeRevision: UInt64 = 0
    private var consecutivePreferredBacklogAdmissions = 0
    private var worker: Worker?
    private var running: Running?
    /// Cancellation can leave work running. Keep the account reserved until the task returns,
    /// even if a replacement worker starts.
    private var draining: [UUID: Running] = [:]
    private var pauseTasks: [UUID: Task<Void, Never>] = [:]
    private var backgroundWorkAllowed = true
    private var backgroundWorkRevision: UInt64 = 0

    init(
        adaptiveBudget: Bool = true,
        configuration: Configuration = Configuration(),
        automaticAccountKeys: Set<String>? = nil
    ) {
        self.configuration = configuration
        self.automaticAccountKeys = automaticAccountKeys
        self.adaptiveBudget = adaptiveBudget
        self.budget = adaptiveBudget
            ? ShareMetadataBudget.forCurrentDevice()
            : ShareMetadataBudget(
                itemsPerSlice: configuration.maxItemsPerSlice,
                sliceDuration: configuration.maxSliceDuration,
                delayBetweenSlices: configuration.delayBetweenSlices
            )
        self.fairnessPolicy = ShareBacklogFairnessPolicy(
            preferredBurst: configuration.preferredBacklogBurst,
            agePromotion: configuration.nonPreferredAgePromotion
        )
    }

    private var budget: ShareMetadataBudget
    private let adaptiveBudget: Bool

    func register(
        accountKey: String,
        mayRun: @escaping MayRun,
        runSlice: @escaping RunSlice,
        runItem: @escaping RunItem,
        pausePass: @escaping PassAction = {},
        pauseForScope: @escaping PassAction = {},
        finishPass: @escaping PassAction = {}
    ) {
        let notBefore = jobs[accountKey]?.notBefore
        admissionGenerations[accountKey, default: 0] &+= 1
        registrationGenerations[accountKey, default: 0] &+= 1
        jobs[accountKey] = Job(
            mayRun: mayRun,
            runSlice: runSlice,
            runItem: runItem,
            pausePass: pausePass,
            pauseForScope: pauseForScope,
            finishPass: finishPass,
            notBefore: notBefore
        )
        ensureWorker()
    }

    func enqueueBacklog(accountKey: String, userRequested: Bool = false) {
        guard jobs[accountKey] != nil else { return }
        if userRequested { jobs[accountKey]?.freshPassRequested = true }
        requeueBacklog(accountKey, userRequested: userRequested)
        ensureWorker()
    }

    func enqueueItem(accountKey: String, itemID: String, userRequested: Bool = false) {
        guard jobs[accountKey] != nil else { return }
        let urgent = UrgentWork(accountKey: accountKey, itemID: itemID)
        let currentRegistration = registrationGenerations[accountKey, default: 0]
        if running?.work == .item(urgent),
           running?.registrationGeneration == currentRegistration {
            if userRequested { running?.queued.userRequested = true }
            return
        }
        let key = urgentKey(urgent)
        guard queuedUrgentKeys.insert(key).inserted else {
            if userRequested {
                preserveExplicitIntent(.item(urgent))
                ensureWorker()
            }
            return
        }
        urgentQueue.append(QueuedWork(
            work: .item(urgent),
            registrationGeneration: currentRegistration,
            enqueuedAt: clock.now,
            userRequested: userRequested
        ))
        ensureWorker()
    }

    func setPreferredAccountKeys(_ accountKeys: Set<String>) {
        preferredAccountKeys = accountKeys
        if let running,
           running.work.isBacklog,
           !accountKeys.contains(running.work.accountKey),
           backlogQueue.contains(where: { accountKeys.contains($0.work.accountKey) }) {
            running.task.cancel()
        }
        ensureWorker()
    }

    func setAutomaticAccountKeys(_ accountKeys: Set<String>, revision: UInt64) async {
        guard revision > automaticScopeRevision
                || (revision == automaticScopeRevision && automaticAccountKeys == accountKeys) else { return }
        automaticScopeRevision = revision
        automaticAccountKeys = accountKeys
        for key in jobs.keys where !accountKeys.contains(key) {
            admissionGenerations[key, default: 0] &+= 1
        }
        if running == nil || running.map({ !permits($0.queued) }) == true {
            worker?.task.cancel()
            worker = nil
            if let running {
                running.task.cancel()
                draining[running.id] = running
                self.running = nil
                requeue(running.queued, resetAge: false)
            }
        }
        for (key, job) in Array(jobs) where !accountKeys.contains(key) {
            let explicitWork = (running?.work.accountKey == key && running?.queued.userRequested == true)
                || backlogQueue.contains { $0.work.accountKey == key && $0.userRequested }
                || urgentQueue.contains { $0.work.accountKey == key && $0.userRequested }
            if !explicitWork {
                scopePauseCounts[key, default: 0] += 1
                await job.pauseForScope()
                let remaining = (scopePauseCounts[key] ?? 1) - 1
                scopePauseCounts[key] = remaining > 0 ? remaining : nil
            }
            guard revision == automaticScopeRevision else {
                ensureWorker()
                return
            }
        }
        ensureWorker()
    }

    func noteInteractiveActivity(accountKey: String) async {
        guard var job = jobs[accountKey] else { return }
        admissionGenerations[accountKey, default: 0] &+= 1
        job.notBefore = clock.now.advanced(by: configuration.interactiveIdleDelay)
        jobs[accountKey] = job
        if running?.work == .backlog(accountKey: accountKey) {
            running?.task.cancel()
        }
        await job.pausePass()
        ensureWorker()
    }

    func interrupt(accountKey: String) async {
        admissionGenerations[accountKey, default: 0] &+= 1
        if running?.work.accountKey == accountKey {
            running?.task.cancel()
        }
        if let job = jobs[accountKey] {
            await job.pausePass()
        }
        ensureWorker()
    }

    func suspend(accountKey: String) async {
        guard jobs[accountKey] != nil else { return }
        suspensionCounts[accountKey, default: 0] += 1
        admissionGenerations[accountKey, default: 0] &+= 1
        if running?.work.accountKey == accountKey {
            running?.task.cancel()
        }
        if let job = jobs[accountKey] {
            await job.pausePass()
        }
    }

    func setBackgroundWorkAllowed(_ allowed: Bool) async {
        await setBackgroundWorkAllowed(allowed, revision: backgroundWorkRevision &+ 1)
    }

    func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) async {
        guard revision > backgroundWorkRevision
                || (revision == backgroundWorkRevision
                    && allowed == backgroundWorkAllowed) else {
            return
        }
        if revision > backgroundWorkRevision {
            backgroundWorkRevision = revision
        }
        backgroundWorkAllowed = allowed
        if allowed {
            for task in pauseTasks.values {
                task.cancel()
            }
            pauseTasks.removeAll()
            ensureWorker()
            return
        }

        for accountKey in jobs.keys {
            admissionGenerations[accountKey, default: 0] &+= 1
        }
        worker?.task.cancel()
        worker = nil
        if let running {
            running.task.cancel()
            draining[running.id] = running
            self.running = nil
            requeue(running.queued, resetAge: true)
        }
        for job in Array(jobs.values) {
            startPauseTask(job.pausePass, revision: revision)
        }
    }

    func resume(accountKey: String) {
        guard let count = suspensionCounts[accountKey] else { return }
        if count <= 1 {
            suspensionCounts[accountKey] = nil
        } else {
            suspensionCounts[accountKey] = count - 1
        }
        ensureWorker()
    }

    func remove(accountKey: String) async {
        let job = jobs.removeValue(forKey: accountKey)
        admissionGenerations[accountKey, default: 0] &+= 1
        registrationGenerations[accountKey, default: 0] &+= 1
        suspensionCounts[accountKey] = nil
        backlogQueue.removeAll { $0.work.accountKey == accountKey }
        queuedBacklogs.remove(accountKey)
        let removed = urgentQueue.filter { $0.work.accountKey == accountKey }
        urgentQueue.removeAll { $0.work.accountKey == accountKey }
        for queued in removed {
            if case .item(let urgent) = queued.work {
                queuedUrgentKeys.remove(urgentKey(urgent))
            }
        }
        var tasks: [Task<Outcome, Never>] = []
        if let running, running.work.accountKey == accountKey {
            running.task.cancel()
            tasks.append(running.task)
        }
        for drainingRun in draining.values
        where drainingRun.work.accountKey == accountKey {
            drainingRun.task.cancel()
            tasks.append(drainingRun.task)
        }
        if let job {
            await job.finishPass()
        }
        for task in tasks {
            _ = await task.value
        }
    }

    func snapshot() -> Snapshot {
        Snapshot(
            queuedBacklogs: backlogQueue.count,
            queuedItems: urgentQueue.count,
            runningAccountKey: running?.work.accountKey,
            isWorkerRunning: worker != nil
        )
    }

    private func startPauseTask(
        _ pause: @escaping PassAction,
        revision: UInt64
    ) {
        let taskID = UUID()
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.runPauseTask(
                id: taskID,
                revision: revision,
                pause: pause
            )
        }
        pauseTasks[taskID] = task
    }

    private func runPauseTask(
        id: UUID,
        revision: UInt64,
        pause: PassAction
    ) async {
        guard revision == backgroundWorkRevision,
              !backgroundWorkAllowed,
              !Task.isCancelled else {
            pauseTasks[id] = nil
            return
        }
        await pause()
        pauseTasks[id] = nil
    }

    private func workerFinished(_ workerID: UUID) {
        if worker?.id == workerID {
            worker = nil
        }
        ensureWorker()
    }

    private func ensureWorker() {
        guard backgroundWorkAllowed, worker == nil, hasQueuedWork else { return }
        let workerID = UUID()
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.runLoop(workerID: workerID)
        }
        worker = Worker(id: workerID, task: task)
    }

    private func runLoop(workerID: UUID) async {
        defer {
            workerFinished(workerID)
        }

        while !Task.isCancelled,
              worker?.id == workerID,
              backgroundWorkAllowed,
              hasQueuedWork {
            guard let (queued, job) = await dequeueRunnableWork(
                workerID: workerID
            ) else {
                await sleep(configuration.blockedPollDelay)
                continue
            }
            guard worker?.id == workerID, backgroundWorkAllowed else {
                requeue(queued, resetAge: false)
                continue
            }
            let work = queued.work
            let startsFreshPass = work.isBacklog && jobs[work.accountKey]?.freshPassRequested == true
            if startsFreshPass { jobs[work.accountKey]?.freshPassRequested = false }

            let task = Task(priority: .utility) {
                switch work {
                case .item(let urgent):
                    await job.runItem(urgent.itemID)
                    return Outcome.item
                case .backlog:
                    if startsFreshPass { await job.finishPass() }
                    let deviceItems = ShareMetadataBudget.forCurrentDevice().itemsPerSlice
                    let constrained = ShareMetadataBudget.isConstrained()
                    let thermal = ProcessInfo.processInfo.thermalState.rawValue
                    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                    let items = budget.itemsPerSlice
                    var line = "share.enrich budget items=\(items)"
                    line += " device=\(deviceItems)"
                    line += " constrained=\(constrained)"
                    line += " thermal=\(thermal)"
                    line += " lowPower=\(lowPower)"
                    PlozzLog.boot(line)
                    return .backlog(await job.runSlice(budget))
                }
            }
            let sliceStartedAt = clock.now
            let runningID = UUID()
            running = Running(
                id: runningID,
                queued: queued,
                task: task
            )
            let outcome = await task.value
            let completedWork = running?.id == runningID ? (running?.queued ?? queued) : queued
            let wasCancelled = task.isCancelled
            let wasDraining = draining.removeValue(forKey: runningID) != nil
            if running?.id == runningID {
                running = nil
            }
            if wasDraining {
                ensureWorker()
                continue
            }
            guard worker?.id == workerID, backgroundWorkAllowed else {
                requeue(completedWork, resetAge: true)
                continue
            }
            guard registrationGenerations[work.accountKey, default: 0]
                    == queued.registrationGeneration else {
                continue
            }

            switch outcome {
            case .item:
                if wasCancelled { requeue(completedWork, resetAge: true) }
            case .backlog(let result):
                if !wasCancelled, adaptiveBudget, let sample = result.capacity {
                    let deviceBudget = ShareMetadataBudget.forCurrentDevice()
                    let corrected = budget.adjusted(
                        after: sample.elapsed, saturated: sample.saturated
                    )
                    let ceiling = ShareMetadataBudget.isConstrained()
                        ? deviceBudget.itemsPerSlice
                        : ShareMetadataBudget.maximumItemsPerSlice
                    budget = ShareMetadataBudget(
                        itemsPerSlice: min(corrected.itemsPerSlice, ceiling),
                        sliceDuration: deviceBudget.sliceDuration,
                        delayBetweenSlices: deviceBudget.delayBetweenSlices,
                        externalConcurrency: deviceBudget.externalConcurrency,
                        externalItemsPerSlice: deviceBudget.externalItemsPerSlice,
                        externalSliceDuration: deviceBudget.externalSliceDuration
                    )
                }
                if wasCancelled || result.hasMore {
                    if var updated = jobs[work.accountKey] {
                        let nextDelay = result.retryAfter ?? budget.delayBetweenSlices
                        let sliceDelay = clock.now.advanced(
                            by: nextDelay
                        )
                        if updated.notBefore == nil || updated.notBefore! < sliceDelay {
                            updated.notBefore = sliceDelay
                        }
                        jobs[work.accountKey] = updated
                    }
                    requeue(completedWork, resetAge: true)
                }
            }
        }
    }

    private var hasQueuedWork: Bool {
        urgentQueue.contains(where: permits) || backlogQueue.contains(where: permits)
    }

    private func permits(_ queued: QueuedWork) -> Bool {
        scopePauseCounts[queued.work.accountKey, default: 0] == 0
            && (queued.userRequested || automaticAccountKeys?.contains(queued.work.accountKey) != false)
    }

    private func dequeueRunnableWork(
        workerID: UUID
    ) async -> (QueuedWork, Job)? {
        guard backgroundWorkAllowed, worker?.id == workerID else { return nil }
        let now = clock.now
        let backlogByKey = Dictionary(
            backlogQueue.map { ($0.work.accountKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let orderedBacklogKeys = fairnessPolicy.order(
            candidates: backlogQueue.map {
                ShareBacklogFairnessPolicy.Candidate(
                    accountKey: $0.work.accountKey,
                    isPreferred: preferredAccountKeys.contains($0.work.accountKey),
                    enqueuedAt: $0.enqueuedAt
                )
            },
            consecutivePreferredAdmissions: consecutivePreferredBacklogAdmissions,
            now: now
        )
        let candidates: [QueuedWork] =
            urgentQueue + orderedBacklogKeys.compactMap { backlogByKey[$0] }

        for queued in candidates {
            let work = queued.work
            guard permits(queued) else { continue }
            guard takeQueued(work), let job = jobs[work.accountKey] else { continue }
            if draining.values.contains(where: {
                $0.work.accountKey == work.accountKey
            }) {
                requeue(queued, resetAge: false)
                continue
            }
            if suspensionCounts[work.accountKey, default: 0] > 0 {
                requeue(queued, resetAge: false)
                continue
            }
            if work.isBacklog,
               let notBefore = job.notBefore,
               clock.now < notBefore {
                requeue(queued, resetAge: false)
                continue
            }
            let admissionGeneration = admissionGenerations[work.accountKey, default: 0]
            if await job.mayRun(),
               permits(queued),
               backgroundWorkAllowed,
               worker?.id == workerID,
               jobs[work.accountKey] != nil,
               admissionGenerations[work.accountKey, default: 0] == admissionGeneration,
               registrationGenerations[work.accountKey, default: 0] == queued.registrationGeneration,
               suspensionCounts[work.accountKey, default: 0] == 0 {
                _ = takeQueued(work)
                noteAdmission(work)
                return (queued, job)
            }
            requeue(queued, resetAge: false)
        }
        return nil
    }

    private func noteAdmission(_ work: Work) {
        guard case .backlog(let accountKey) = work else { return }
        if preferredAccountKeys.contains(accountKey) {
            consecutivePreferredBacklogAdmissions += 1
        } else {
            consecutivePreferredBacklogAdmissions = 0
        }
    }

    private func takeQueued(_ work: Work) -> Bool {
        switch work {
        case .item(let urgent):
            guard let index = urgentQueue.firstIndex(where: { $0.work == .item(urgent) }) else {
                return false
            }
            urgentQueue.remove(at: index)
            queuedUrgentKeys.remove(urgentKey(urgent))
            return true
        case .backlog(let accountKey):
            guard let index = backlogQueue.firstIndex(where: {
                $0.work == .backlog(accountKey: accountKey)
            }) else {
                return false
            }
            backlogQueue.remove(at: index)
            queuedBacklogs.remove(accountKey)
            return true
        }
    }

    private func requeue(_ queued: QueuedWork, resetAge: Bool) {
        let accountKey = queued.work.accountKey
        guard jobs[accountKey] != nil,
              registrationGenerations[accountKey, default: 0] == queued.registrationGeneration else {
            return
        }
        let enqueuedAt = resetAge ? clock.now : queued.enqueuedAt
        switch queued.work {
        case .item(let urgent):
            guard queuedUrgentKeys.insert(urgentKey(urgent)).inserted else {
                if queued.userRequested { preserveExplicitIntent(queued.work) }
                return
            }
            urgentQueue.append(QueuedWork(
                work: .item(urgent),
                registrationGeneration: queued.registrationGeneration,
                enqueuedAt: enqueuedAt,
                userRequested: queued.userRequested
            ))
        case .backlog(let accountKey):
            guard queuedBacklogs.insert(accountKey).inserted else {
                if queued.userRequested { preserveExplicitIntent(queued.work) }
                return
            }
            backlogQueue.append(QueuedWork(
                work: .backlog(accountKey: accountKey),
                registrationGeneration: queued.registrationGeneration,
                enqueuedAt: enqueuedAt,
                userRequested: queued.userRequested
            ))
        }
    }

    private func requeueBacklog(_ accountKey: String, userRequested: Bool = false) {
        guard queuedBacklogs.insert(accountKey).inserted else {
            if userRequested { preserveExplicitIntent(.backlog(accountKey: accountKey)) }
            return
        }
        backlogQueue.append(QueuedWork(
            work: .backlog(accountKey: accountKey),
            registrationGeneration: registrationGenerations[accountKey, default: 0],
            enqueuedAt: clock.now,
            userRequested: userRequested
        ))
    }

    private func preserveExplicitIntent(_ work: Work) {
        switch work {
        case .item:
            if let index = urgentQueue.firstIndex(where: { $0.work == work }) {
                urgentQueue[index].userRequested = true
            }
        case .backlog:
            if let index = backlogQueue.firstIndex(where: { $0.work == work }) {
                backlogQueue[index].userRequested = true
            }
        }
    }

    private func urgentKey(_ work: UrgentWork) -> String {
        "\(work.accountKey)\u{0}\(work.itemID)"
    }

    private func sleep(_ duration: Duration) async {
        do {
            try await clock.sleep(for: duration)
        } catch {
        }
    }
}
