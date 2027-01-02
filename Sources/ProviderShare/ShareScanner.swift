import CryptoKit
import Foundation
import CoreModels
import CoreNetworking
import MediaTransportCore

/// SMB serializes requests per connection, so each scan reader needs its own.
actor ShareScanner {
    typealias Lister = @Sendable (_ relPath: String) async throws -> [RemoteFileEntry]

    struct FrontierEntry: Codable, Hashable, Sendable {
        var relPath: String
        var extraTraversal: ShareExtraTraversal?

        init(relPath: String, extraTraversal: ShareExtraTraversal? = nil) {
            self.relPath = relPath
            self.extraTraversal = extraTraversal
        }

        static func legacy(relPath: String) -> FrontierEntry {
            let components = relPath.split(separator: "/").map(String.init)
            guard let last = components.last,
                  let folder = ShareExtraDiscoveryPolicy.folderKind(last),
                  components.count > 1 else {
                return FrontierEntry(relPath: relPath)
            }
            let parent = components.dropLast().joined(separator: "/")
            if components.count > 2,
               let generic = ShareExtraDiscoveryPolicy.folderKind(
                   components[components.count - 2]
               ),
               generic.permitsTypedChildren,
               case .typed = folder {
                return FrontierEntry(
                    relPath: relPath,
                    extraTraversal: ShareExtraTraversal(
                        ownerPath: components.dropLast(2).joined(separator: "/"),
                        ownerFileRelPath: nil,
                        defaultKind: folder.defaultKind,
                        permitsTypedChildren: false
                    )
                )
            }
            return FrontierEntry(
                relPath: relPath,
                extraTraversal: ShareExtraTraversal(
                    ownerPath: parent,
                    ownerFileRelPath: nil,
                    defaultKind: folder.defaultKind,
                    permitsTypedChildren: folder.permitsTypedChildren
                )
            )
        }
    }

    struct ScanLister: Sendable {
        let list: Lister
        private let closer: ScanListerCloser

        init(
            list: @escaping Lister,
            close: @escaping @Sendable () async -> Void
        ) {
            self.list = list
            closer = ScanListerCloser(close: close)
        }

        func close() async {
            await closer.close()
        }
    }

    struct SuspensionHandoff: Sendable {
        let listers: [ScanLister]
        let checkpoint: ShareScanResumeCheckpoint?
    }

    private struct ActiveResumeState {
        let scanGeneration: UUID
        let scanID: Int64
        let frontier: [FrontierEntry]
        let deep: Bool
        let startedAt: TimeInterval
        let hasFailures: Bool
    }

    private actor ScanListerCloser {
        private let closeAction: @Sendable () async -> Void
        private var closeTask: Task<Void, Never>?

        init(close: @escaping @Sendable () async -> Void) {
            closeAction = close
        }

        func close() async {
            let task: Task<Void, Never>
            if let closeTask {
                task = closeTask
            } else {
                let closeAction = self.closeAction
                let created = Task.detached(priority: .utility) {
                    await closeAction()
                }
                closeTask = created
                task = created
            }
            await task.value
        }
    }

    private let store: ShareCatalogStore
    private let makeLister: @Sendable () -> ScanLister
    private let fixedConcurrency: Int?
    private let pacer: ShareScanPacer
    private let shareID: String
    private var name: String
    nonisolated let libraryConfiguration: MediaShareLibraryConfiguration?
    private var reporter: ShareScanReporter
    private var isRunning = false
    private var isInvalidated = false
    private var activeListers: [ScanLister] = []
    private var activeListerGeneration: UUID?
    private var activeResumeState: ActiveResumeState?
    private var backgroundWorkAllowed = true
    private var backgroundWorkRevision: UInt64 = 0

    private static let excludedDirs: Set<String> = [
        "sample", "subs", "subtitles", "@eadir", ".actors",
    ]

    init(store: ShareCatalogStore, shareID: String = "", name: String = "",
         reporter: ShareScanReporter = .noop, concurrency: Int? = nil,
         libraryConfiguration: MediaShareLibraryConfiguration? = nil,
         makeLister: @escaping @Sendable () -> ScanLister) {
        self.init(
            store: store,
            shareID: shareID,
            name: name,
            reporter: reporter,
            concurrency: concurrency,
            pacer: ShareScanPacer(),
            libraryConfiguration: libraryConfiguration,
            makeLister: makeLister
        )
    }

    init(store: ShareCatalogStore, shareID: String = "", name: String = "",
         reporter: ShareScanReporter = .noop, concurrency: Int? = nil,
         pacer: ShareScanPacer,
         libraryConfiguration: MediaShareLibraryConfiguration? = nil,
         makeLister: @escaping @Sendable () -> ScanLister) {
        self.store = store
        self.shareID = shareID
        self.name = name
        self.reporter = reporter
        fixedConcurrency = concurrency.map { max(1, $0) }
        self.pacer = pacer
        self.libraryConfiguration = libraryConfiguration
        self.makeLister = makeLister
    }

    func setReporter(_ reporter: ShareScanReporter) {
        self.reporter = reporter
        if isRunning { reporter.scanStarted(shareID, name) }
    }

    func setName(_ name: String) {
        self.name = name
    }

    func invalidate() {
        isInvalidated = true
    }

    func forceCloseActiveListers(scanGeneration: UUID) async {
        guard activeListerGeneration == scanGeneration else { return }
        let listers = activeListers
        activeListers = []
        activeListerGeneration = nil
        await Self.close(listers)
    }

    func setBackgroundWorkAllowed(
        _ allowed: Bool,
        revision: UInt64
    ) -> SuspensionHandoff {
        guard revision > backgroundWorkRevision
                || (revision == backgroundWorkRevision
                    && allowed == backgroundWorkAllowed) else {
            return SuspensionHandoff(
                listers: [],
                checkpoint: nil
            )
        }
        if revision > backgroundWorkRevision {
            backgroundWorkRevision = revision
        }
        backgroundWorkAllowed = allowed
        guard !allowed else {
            return SuspensionHandoff(
                listers: [],
                checkpoint: nil
            )
        }
        let listers = activeListers
        activeListers = []
        activeListerGeneration = nil
        return SuspensionHandoff(
            listers: listers,
            checkpoint: activeResumeState.flatMap { Self.resumeCheckpoint($0) }
        )
    }

    @discardableResult
    func scanIfStale(
        minInterval requestedInterval: TimeInterval = 180,
        scanGeneration: UUID = UUID()
    ) async -> ShareScanOutcome {
        if isRunning { return .freshNoOp }
        if isInvalidated { return .invalidated }
        if Task.isCancelled || !backgroundWorkAllowed {
            return .cancelled(scanGeneration: nil)
        }
        let minInterval = ShareScanDebug.scanInterval ?? requestedInterval
        let parserCurrent = String(ShareMediaParser.classifierVersion)
        let parserStored = await store.meta("parser_version")
        let localInventoryCurrent = String(ShareMediaParser.localInventoryVersion)
        let localInventoryStored = await store.meta("local_inventory_version")
        let configurationStored = await store.meta("library_configuration")
        let requiresCompleteRewalk = parserStored != parserCurrent
            || localInventoryStored != localInventoryCurrent
            || configurationStored != classificationFingerprint
        if requiresCompleteRewalk {
            await store.invalidateCompletedDirectoryState()
        }
        if parserStored == parserCurrent,
           localInventoryStored == localInventoryCurrent,
           configurationStored == classificationFingerprint,
           let last = await store.meta("last_full_scan_at"),
           let ts = TimeInterval(last),
           Date().timeIntervalSince1970 - ts < minInterval {
            return .freshNoOp
        }
        // In-place edits and some servers' child changes don't update directory mtimes.
        let lastDeep = await store.meta("last_deep_scan_at").flatMap(TimeInterval.init)
        let dueForDeep = lastDeep.map {
            Date().timeIntervalSince1970 - $0 >= Self.deepScanInterval
        } ?? true
        return await scan(deep: ShareScanDebug.forceDeep ?? dueForDeep, scanGeneration: scanGeneration)
    }

    static let deepScanInterval: TimeInterval = 24 * 60 * 60

    static func parentPaths(of paths: some Sequence<String>) -> Set<String> {
        var out: Set<String> = []
        for path in paths where !path.isEmpty {
            if let slash = path.lastIndex(of: "/") {
                out.insert(String(path[path.startIndex..<slash]))
            } else {
                out.insert("")
            }
        }
        return out
    }

    /// A new file can share the scan's one-second timestamp. Allow a full clock tick plus skew
    /// before trusting the directory mtime.
    static let racyMTimeWindow: TimeInterval = 2

    static func trustworthyMTime(_ mtime: Date?, now: Date = Date()) -> Date? {
        guard let mtime else { return nil }
        return now.timeIntervalSince(mtime) >= racyMTimeWindow ? mtime : nil
    }

    @discardableResult
    func scan(deep: Bool = true, scanGeneration: UUID = UUID()) async -> ShareScanOutcome {
        if isRunning { return .freshNoOp }
        if isInvalidated { return .invalidated }
        if Task.isCancelled || !backgroundWorkAllowed {
            return .cancelled(scanGeneration: nil)
        }
        let performance = PerformanceDiagnostics.shared.begin(.shareScan, provider: .mediaShare)
        var performanceOutcome = PerformanceDiagnostics.Outcome.failed
        var listingRequests = 0
        var filesFound = 0
        defer {
            performance?.finish(
                Task.isCancelled || !backgroundWorkAllowed || isInvalidated ? .cancelled : performanceOutcome,
                metrics: .init(items: filesFound, requests: listingRequests)
            )
        }
        isRunning = true
        activeResumeState = nil
        await store.activateScanGeneration(scanGeneration)
        let storedParserVersion = await store.meta("parser_version")
        let storedInventoryVersion = await store.meta("local_inventory_version")
        let storedConfiguration = await store.meta("library_configuration")
        let configurationChanged = storedConfiguration != classificationFingerprint
        let externalContextChanged = configurationChanged
            && (storedConfiguration != nil || libraryConfiguration != nil)
        let rulesChanged = storedParserVersion != String(ShareMediaParser.classifierVersion)
            || storedInventoryVersion != String(ShareMediaParser.localInventoryVersion)
            || configurationChanged
        let completedScan = await store.meta(ShareCatalogStore.completedDirectoryStateScanKey)
        let hasCompletedBaseline = Int64(completedScan ?? "") != nil
        let storedDirectoryMTimes = rulesChanged ? [:] : await store.directoryModifiedSeconds()
        let recordedListings = deep || rulesChanged ? [:] : await store.recordedListings()
        let recordedDirectoryPaths = await store.recordedDirectoryPaths()
        let directoriesWithRecordedFiles = await store.directoriesWithRecordedFiles()
        await store.invalidateCompletedDirectoryState()
        if rulesChanged {
            await Self.clearResumeState(store: store, scanGeneration: scanGeneration)
        }
        let started = Date()
        guard !Task.isCancelled, backgroundWorkAllowed, !isInvalidated else {
            await finishScan(listers: [])
            return isInvalidated ? .invalidated : .cancelled(scanGeneration: scanGeneration)
        }
        reporter.scanStarted(shareID, name)

        if libraryConfiguration?.contentType == .personalVideos {
            // Personal Videos needs old path aliases to recover progress under raw file IDs.
            await Self.clearResumeState(store: store, scanGeneration: scanGeneration)
            let now = String(Date().timeIntervalSince1970)
            await store.setMeta("last_full_scan_at", now, scanGeneration: scanGeneration)
            if deep {
                await store.setMeta("last_deep_scan_at", now, scanGeneration: scanGeneration)
            }
            await store.setMeta(
                "parser_version",
                String(ShareMediaParser.classifierVersion),
                scanGeneration: scanGeneration
            )
            await store.setMeta(
                "local_inventory_version",
                String(ShareMediaParser.localInventoryVersion),
                scanGeneration: scanGeneration
            )
            let configurationApplied: Bool
            if externalContextChanged {
                configurationApplied = await store.resetExternalEnrichment(
                    scanGeneration: scanGeneration
                )
            } else {
                configurationApplied = true
            }
            if configurationApplied {
                await store.setMeta(
                    "library_configuration",
                    classificationFingerprint,
                    scanGeneration: scanGeneration
                )
                await store.setLibraryAnimeContext(false, scanGeneration: scanGeneration)
            }
            PlozzLog.boot(
                "share.scan personal-videos live-tree-only elapsed=\(Int(Date().timeIntervalSince(started) * 1_000))ms"
            )
            await finishScan(listers: [], completed: true)
            performanceOutcome = configurationApplied ? .succeeded : .failed
            return configurationApplied ? .completedClean : .completedPartial
        }

        let concurrency = fixedConcurrency ?? 4
        var pool = (0..<concurrency).map { _ in makeLister() }
        activeListers = pool
        activeListerGeneration = scanGeneration
        var free = pool

        let resumeState = await Self.loadResumeState(store: store, deep: deep)
        let snapshotStartedAt = resumeState?.startedAt ?? started.timeIntervalSince1970
        let scanID: Int64
        var frontier: [FrontierEntry]
        if let resumeState {
            scanID = resumeState.scanID
            frontier = resumeState.frontier
            PlozzLog.boot(
                "share.scan resume scanID=\(scanID) pending=\(frontier.count) concurrency=\(concurrency)"
            )
        } else {
            guard let fresh = await store.nextScanID(for: scanGeneration),
                  !Task.isCancelled,
                  backgroundWorkAllowed,
                  !isInvalidated else {
                await finishScan(listers: pool)
                if isInvalidated { return .invalidated }
                return Task.isCancelled || !backgroundWorkAllowed
                    ? .cancelled(scanGeneration: scanGeneration)
                    : .failedToStart
            }
            scanID = fresh
            frontier = [FrontierEntry(relPath: "")] // "" == share root
            PlozzLog.boot("share.scan begin scanID=\(scanID) concurrency=\(concurrency)")
        }
        activeResumeState = ActiveResumeState(
            scanGeneration: scanGeneration,
            scanID: scanID,
            frontier: frontier,
            deep: deep,
            startedAt: snapshotStartedAt,
            hasFailures: false
        )
        guard !Task.isCancelled, backgroundWorkAllowed, !isInvalidated else {
            await Self.saveResumeState(
                store: store,
                scanID: scanID,
                frontier: frontier,
                scanGeneration: scanGeneration,
                deep: deep,
                startedAt: snapshotStartedAt,
                hasFailures: false
            )
            await finishScan(listers: pool)
            return isInvalidated
                ? .invalidated
                : .cancelled(scanGeneration: scanGeneration)
        }
        // Include directories without mtimes when identifying parents. Otherwise a parent
        // can look like a skippable leaf and its unseen children can be pruned.
        let directoriesWithSubdirectories =
            Self.parentPaths(of: recordedDirectoryPaths)
        var listedDirectoryMTimes: [String: Date?] = [:]
        var dirsWalked = 0
        var dirsSkipped = 0
        var extrasFound = 0
        var storeNanos: UInt64 = 0
        var skipStoreNanos: UInt64 = 0
        var listWaitNanos: UInt64 = 0
        var unchangedPass = false
        var skippedDirectories: [FrontierEntry] = []
        var dirsUnchanged = 0
        var dirsDenied = 0
        let priorAssetCount = await store.assetDiscoveryStats(newerThan: 0).total
        let priorExtraCount = await store.extraCount()
        let progressClock = ContinuousClock()
        var lastProgressReport = progressClock.now
        var anyListingFailed = false
        var canExpand = fixedConcurrency == nil
        var listFailureCounts: [ShareScanListFailureCategory: Int] = [:]

        while !frontier.isEmpty {
            activeResumeState = ActiveResumeState(
                scanGeneration: scanGeneration,
                scanID: scanID,
                frontier: frontier,
                deep: deep,
                startedAt: snapshotStartedAt,
                hasFailures: anyListingFailed
            )
            if Task.isCancelled || !backgroundWorkAllowed {
                await Self.saveResumeState(
                    store: store, scanID: scanID, frontier: frontier,
                    scanGeneration: scanGeneration, deep: deep,
                    startedAt: snapshotStartedAt, hasFailures: anyListingFailed
                )
                PlozzLog.boot(
                    "share.scan cancelled after \(dirsWalked) dirs, \(filesFound) files — "
                        + "no prune, \(frontier.count) dir(s) saved to resume"
                )
                await finishScan(listers: pool)
                return .cancelled(scanGeneration: scanGeneration)
            }
            var nextFrontier: [FrontierEntry] = []
            var completedDirectories: Set<String> = []
            var unchangedDirectories: [String] = []
            var pending = Array(frontier.indices.reversed())
            var remaining = frontier.count
            var extras: [ScanLister] = []
            let allowance = canExpand && frontier.count >= 256 && !anyListingFailed
                ? await pacer.claimBurst(for: scanGeneration, directories: frontier.count) : 0
            var startingReaders = concurrency
            var probeSucceeded = false
            await withTaskGroup(of: (Int, Bool, DirResult).self) { group in
                func spawnNext(extra: ScanLister? = nil) {
                    guard !Task.isCancelled, backgroundWorkAllowed, !isInvalidated,
                          !pending.isEmpty,
                          let lister = extra ?? free.popLast() else { return }
                    let position = pending.removeLast()
                    let entry = frontier[position]
                    listingRequests += 1
                    let configuration = libraryConfiguration
                    group.addTask {
                        let result = await Self.processDirectory(
                            entry,
                            using: lister,
                            libraryConfiguration: configuration
                        )
                        return (position, extra != nil, result)
                    }
                }
                for _ in 0..<concurrency { spawnNext() }
                var waitStart = DispatchTime.now().uptimeNanoseconds
                while let (position, extra, result) = await group.next() {
                    listWaitNanos += DispatchTime.now().uptimeNanoseconds - waitStart
                    guard !Task.isCancelled,
                          backgroundWorkAllowed,
                          !isInvalidated else {
                        group.cancelAll()
                        continue
                    }
                    if result.dir.isEmpty {
                        if result.ok {
                            reporter.reachability(shareID, false)
                        } else if result.failureCategory == .timedOut || result.failureCategory == .connectionLost {
                            reporter.reachability(shareID, true)
                        }
                    }
                    let denied = result.failureCategory == .permissionDenied && !result.dir.isEmpty
                    if !result.ok { canExpand = false }
                    // Each initial position must secure its lazy session before extras compete for slots.
                    if position < concurrency && result.ok { startingReaders -= 1 }
                    if extra && !result.ok {
                        // Retry on a regular reader before treating a session limit as a denied folder.
                        pending.append(position)
                        let retired = result.lister
                        Task { await retired.close() }
                        spawnNext()
                        waitStart = DispatchTime.now().uptimeNanoseconds
                        continue
                    }
                    if !extra && (result.ok || denied) {
                        free.append(result.lister)     // healthy — return it to the pool
                    }
                    if denied {
                        dirsDenied += 1
                        if await !store.keepUnreadableDirectory(
                            result.dir, scanID: scanID, scanGeneration: scanGeneration
                        ) { anyListingFailed = true }
                    } else if !result.ok {
                        // A timed-out SMB read can hold the connection lock after cancellation.
                        anyListingFailed = true
                        listFailureCounts[result.failureCategory ?? .other, default: 0] += 1
                        let dead = result.lister
                        Task { await dead.close() }
                        let fresh = makeLister()
                        pool.append(fresh)
                        activeListers.append(fresh)
                        free.append(fresh)
                    }
                    if extra { probeSucceeded = true }
                    if concurrency > 1, !pending.isEmpty, !extra || canExpand {
                        if await pacer.paceIfBrowsing() { canExpand = false }
                        guard !Task.isCancelled, backgroundWorkAllowed, !isInvalidated else {
                            group.cancelAll()
                            continue
                        }
                        if !extra || canExpand {
                            spawnNext(extra: extra ? result.lister : nil)
                        }
                        if canExpand, startingReaders == 0, activeListerGeneration == scanGeneration,
                           extras.count < allowance, probeSucceeded || extras.isEmpty,
                           !pending.isEmpty {
                            let reader = makeLister()
                            extras.append(reader)
                            activeListers.append(reader)
                            spawnNext(extra: reader)
                        }
                    }
                    if extra && !canExpand {
                        let retired = result.lister
                        Task { await retired.close() }
                    }
                    dirsWalked += 1
                    remaining -= 1
                    let storeStart = DispatchTime.now().uptimeNanoseconds
                    let modifiedAt = Self.trustworthyMTime(
                        listedDirectoryMTimes[result.dir] ?? nil,
                        now: started
                    )
                    let unchanged = result.listing.map {
                        recordedListings[result.dir] == .init(
                            signature: $0, modifiedAt: modifiedAt?.timeIntervalSince1970 ?? 0
                        )
                    } ?? false
                    if unchanged {
                        dirsUnchanged += 1
                        filesFound += result.assets.count
                        extrasFound += result.extras.count
                        unchangedDirectories.append(result.dir)
                    } else if result.ok, result.assets.isEmpty {
                        let saved = await store.recordDirectory(
                            relPath: result.dir,
                            modifiedAt: modifiedAt,
                            listing: result.listing,
                            scanID: scanID,
                            scanGeneration: scanGeneration
                        )
                        if !saved { anyListingFailed = true }
                    }
                    for child in result.subdirectories {
                        let childPath = child.frontier.relPath
                        listedDirectoryMTimes[childPath] = child.modifiedAt
                        if !deep,
                           let mtime = child.modifiedAt,
                           let known = storedDirectoryMTimes[childPath],
                           known == mtime.timeIntervalSince1970,
                           !directoriesWithSubdirectories.contains(childPath),
                           directoriesWithRecordedFiles.contains(childPath) || recordedListings[childPath] != nil {
                            dirsSkipped += 1
                            skippedDirectories.append(child.frontier)
                        } else {
                            nextFrontier.append(child.frontier)
                        }
                    }
                    if !unchanged {
                        if !result.assets.isEmpty {
                            filesFound += result.assets.count
                            let saved = await store.upsert(
                                result.assets,
                                scanID: scanID,
                                scanGeneration: scanGeneration,
                                directory: (result.dir, modifiedAt, result.listing, result.playablePaths)
                            )
                            if !saved, !Task.isCancelled, backgroundWorkAllowed, !isInvalidated { anyListingFailed = true }
                        } else if !result.playablePaths.isEmpty {
                            let persisted = await store.upsertPlayablePaths(
                                result.playablePaths,
                                scanID: scanID,
                                scanGeneration: scanGeneration
                            )
                            if !persisted {
                                anyListingFailed = true
                            }
                        }
                        if !result.sidecars.isEmpty {
                            let saved = await store.upsertSidecars(
                                result.sidecars,
                                scanID: scanID,
                                rereadingWeak: deep,
                                scanGeneration: scanGeneration
                            )
                            if !saved, !Task.isCancelled, backgroundWorkAllowed, !isInvalidated { anyListingFailed = true }
                        }
                        if !result.artwork.isEmpty {
                            let saved = await store.upsertArtwork(
                                result.artwork,
                                scanID: scanID,
                                scanGeneration: scanGeneration
                            )
                            if !saved, !Task.isCancelled, backgroundWorkAllowed, !isInvalidated { anyListingFailed = true }
                        }
                        if !result.extras.isEmpty {
                            extrasFound += result.extras.count
                            let saved = await store.upsertExtras(
                                result.extras,
                                scanID: scanID,
                                scanGeneration: scanGeneration,
                                recordPlayableInventory: false
                            )
                            if !saved, !Task.isCancelled, backgroundWorkAllowed, !isInvalidated { anyListingFailed = true }
                        }
                    }
                    storeNanos += DispatchTime.now().uptimeNanoseconds - storeStart
                    let now = progressClock.now
                    if dirsWalked == 1
                        || lastProgressReport.duration(to: now) >= .milliseconds(250) {
                        reporter.scanFrontierProgress(
                            shareID, dirsWalked, remaining + nextFrontier.count, filesFound
                        )
                        lastProgressReport = now
                    }
                    guard !Task.isCancelled, backgroundWorkAllowed, !isInvalidated else {
                        group.cancelAll()
                        continue
                    }
                    if !unchanged { completedDirectories.insert(result.dir) }
                    if concurrency == 1, !pending.isEmpty {
                        await pacer.paceIfBrowsing()
                        spawnNext()
                    }
                    waitStart = DispatchTime.now().uptimeNanoseconds
                }
            }

            if allowance > 0 {
                await Self.close(extras)
                if activeListerGeneration == scanGeneration { activeListers = pool }
                await pacer.releaseBurst(for: scanGeneration)
            }
            let seenDirectories = skippedDirectories.map(\.relPath) + unchangedDirectories
            if !seenDirectories.isEmpty, !Task.isCancelled, backgroundWorkAllowed, !isInvalidated {
                let flushStart = DispatchTime.now().uptimeNanoseconds
                let stamped = await store.touchDirectoryContents(
                    relPaths: seenDirectories,
                    scanID: scanID,
                    scanGeneration: scanGeneration
                )
                if stamped {
                    skippedDirectories.removeAll(keepingCapacity: true)
                } else if !Task.isCancelled, backgroundWorkAllowed, !isInvalidated {
                    anyListingFailed = true
                    skippedDirectories.removeAll(keepingCapacity: true)
                }
                skipStoreNanos += DispatchTime.now().uptimeNanoseconds - flushStart
            }
            if Task.isCancelled || !backgroundWorkAllowed || isInvalidated {
                let pending = frontier.filter { !completedDirectories.contains($0.relPath) }
                    + (nextFrontier + skippedDirectories).filter {
                        completedDirectories.contains(($0.relPath as NSString).deletingLastPathComponent)
                    }
                await Self.saveResumeState(
                    store: store, scanID: scanID, frontier: pending,
                    scanGeneration: scanGeneration, deep: deep,
                    startedAt: snapshotStartedAt, hasFailures: anyListingFailed
                )
                PlozzLog.boot(
                    "share.scan cancelled after \(dirsWalked) dirs, \(filesFound) files — "
                        + "no prune, \(pending.count) dir(s) saved to resume"
                )
                await finishScan(listers: pool)
                return isInvalidated ? .invalidated : .cancelled(scanGeneration: scanGeneration)
            }
            frontier = nextFrontier
            if !frontier.isEmpty {
                activeResumeState = ActiveResumeState(
                    scanGeneration: scanGeneration,
                    scanID: scanID,
                    frontier: frontier,
                    deep: deep,
                    startedAt: snapshotStartedAt,
                    hasFailures: anyListingFailed
                )
            }
            await Self.saveResumeState(
                store: store, scanID: scanID, frontier: frontier,
                scanGeneration: scanGeneration, deep: deep,
                startedAt: snapshotStartedAt, hasFailures: anyListingFailed
            )
        }
        reporter.scanFrontierProgress(shareID, dirsWalked, 0, filesFound)

        guard !isInvalidated else {
            await finishScan(listers: pool)
            return .invalidated
        }
        if !anyListingFailed {
            await store.pruneDirectoryStateNotSeen(
                inScan: scanID, scanGeneration: scanGeneration
            )
            if rulesChanged || resumeState != nil || !hasCompletedBaseline {
                unchangedPass = false
            } else {
                unchangedPass = await store.isMateriallyUnchanged(
                    inScan: scanID,
                    priorAssetCount: priorAssetCount,
                    priorExtraCount: priorExtraCount
                )
            }
            let finalized = unchangedPass ? true : await store.finalizeCleanScan(
                inScan: scanID,
                scanGeneration: scanGeneration
            )
            guard !isInvalidated else {
                await finishScan(listers: pool)
                return .invalidated
            }
            if !finalized {
                await store.materializeFilenameProviderIDs(scanGeneration: scanGeneration)
                await store.resolveExtraOwners(scanGeneration: scanGeneration)
                anyListingFailed = true
            } else {
                let inventoryFinalized = await store.finalizePlayableInventory(
                    inScan: scanID,
                    scanGeneration: scanGeneration
                )
                if inventoryFinalized {
                    await store.markDirectoryStateComplete(
                        scanID: scanID,
                        scanGeneration: scanGeneration
                    )
                } else {
                    anyListingFailed = true
                }
            }
        } else {
            guard !isInvalidated else {
                await finishScan(listers: pool)
                return .invalidated
            }
            await store.materializeFilenameProviderIDs(scanGeneration: scanGeneration)
            await store.resolveExtraOwners(scanGeneration: scanGeneration)
        }
        await Self.clearResumeState(store: store, scanGeneration: scanGeneration)
        await store.setMeta(
            "last_full_scan_at",
            String(Date().timeIntervalSince1970),
            scanGeneration: scanGeneration
        )
        if deep, !anyListingFailed {
            await store.setMeta(
                "last_deep_scan_at",
                String(Date().timeIntervalSince1970),
                scanGeneration: scanGeneration
            )
        }
        await store.setMeta(
            "parser_version",
            String(ShareMediaParser.classifierVersion),
            scanGeneration: scanGeneration
        )
        await store.setMeta(
            "local_inventory_version",
            String(ShareMediaParser.localInventoryVersion),
            scanGeneration: scanGeneration
        )
        let configurationApplied: Bool
        if externalContextChanged {
            configurationApplied = await store.resetExternalEnrichment(
                scanGeneration: scanGeneration
            )
        } else {
            configurationApplied = true
        }
        if configurationApplied {
            await store.setMeta(
                "library_configuration",
                classificationFingerprint,
                scanGeneration: scanGeneration
            )
            await store.setLibraryAnimeContext(
                libraryConfiguration?.usesAnimeMetadata == true,
                scanGeneration: scanGeneration
            )
        }
        let nfoParserCurrent = String(ShareNFOParser.parserVersion)
        if await store.meta("nfo_parser_version") != nfoParserCurrent {
            await store.markSidecarsPendingForParserUpgrade()
            await store.setMeta("nfo_parser_version", nfoParserCurrent, scanGeneration: scanGeneration)
        }
        if !unchangedPass, !anyListingFailed {
            reporter.scanChangedCatalog(shareID)
        }
        let discovery = await store.assetDiscoveryStats(newerThan: 3600)
        let failureSummary = listFailureCounts.isEmpty
            ? "none"
            : listFailureCounts
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key.rawValue):\($0.value)" }
                .joined(separator: ",")
        PlozzLog.boot(
            "share.scan done scanID=\(scanID) deep=\(deep) dirs=\(dirsWalked) skipped=\(dirsSkipped) unchangedDirs=\(dirsUnchanged) denied=\(dirsDenied) storeMs=\(storeNanos / 1_000_000) skipStoreMs=\(skipStoreNanos / 1_000_000) listWaitMs=\(listWaitNanos / 1_000_000) interior=\(directoriesWithSubdirectories.count) files=\(filesFound) extras=\(extrasFound) catalog=\(discovery.total) newLastHour=\(discovery.recent) unchanged=\(unchangedPass) pruned=\(!anyListingFailed) failed=\(listFailureCounts.values.reduce(0, +)) failures=[\(failureSummary)] elapsed=\(Int(Date().timeIntervalSince(started) * 1_000))ms"
        )
        activeResumeState = nil
        await finishScan(listers: pool, completed: true)
        performanceOutcome = anyListingFailed ? .failed : .succeeded
        return anyListingFailed ? .completedPartial : .completedClean
    }

    private static func close(_ listers: [ScanLister]) async {
        await withTaskGroup(of: Void.self) { group in
            for lister in listers {
                group.addTask {
                    await lister.close()
                }
            }
        }
    }

    private func finishScan(listers: [ScanLister], completed: Bool = false) async {
        await Self.close(listers)
        activeListers = []
        activeResumeState = nil
        activeListerGeneration = nil
        isRunning = false
        if completed, !Task.isCancelled, !isInvalidated {
            reporter.scanFinished(shareID)
        } else {
            reporter.scanPaused(shareID)
        }
    }

    struct ScannedSubdirectory: Sendable {
        let frontier: FrontierEntry
        let modifiedAt: Date?
    }

    struct DirResult: Sendable {
        let lister: ScanLister
        let dir: String
        let subdirectories: [ScannedSubdirectory]
        let playablePaths: [String]
        let assets: [CatalogAsset]
        let extras: [CatalogExtraCandidate]
        let sidecars: [LocalSidecarCandidate]
        let artwork: [LocalArtworkCandidate]
        let ok: Bool
        var failureCategory: ShareScanListFailureCategory?
        var listing: String?
    }

    private static func listingSignature(
        _ entries: [RemoteFileEntry], in frontier: FrontierEntry
    ) -> String {
        var hash = SHA256()
        func add(_ value: String) {
            hash.update(data: Data(value.utf8))
            hash.update(data: Data([0]))
        }
        if let traversal = frontier.extraTraversal {
            add(traversal.ownerPath)
            add(traversal.ownerFileRelPath ?? "")
            add(traversal.defaultKind.rawValue)
            add(String(traversal.permitsTypedChildren))
        }
        for entry in entries.sorted(by: { $0.relativePath < $1.relativePath }) {
            add(entry.relativePath)
            add("\(entry.kind)")
            guard entry.kind != .directory else { continue }
            add(entry.size.map(String.init) ?? "")
            add(entry.modifiedAt.map { String($0.timeIntervalSince1970) } ?? "")
            add(entry.stableFileID ?? "")
            add(entry.strongETag ?? "")
            add(entry.changeToken ?? "")
        }
        return Data(hash.finalize()).base64EncodedString()
    }

    static func processDirectory(
        _ frontier: FrontierEntry,
        using lister: ScanLister,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) async -> DirResult {
        let dir = frontier.relPath
        let entries: [RemoteFileEntry]
        let disc: ShareBluRayFolder?
        do {
            ShareBackgroundActivity.listStarted()
            defer { ShareBackgroundActivity.listFinished() }
            entries = try await lister.list(dir).filter {
                $0.kind != .directory || $0.name.lowercased() != ".@__thumb"
            }
            disc = try await ShareBluRayFolder.discover(in: dir, entries: entries, list: lister.list)
        } catch {
            return DirResult(
                lister: lister, dir: dir, subdirectories: [], playablePaths: [],
                assets: [], extras: [],
                sidecars: [], artwork: [], ok: false,
                failureCategory: ShareScanListFailureCategory(error)
            )
        }
        if let traversal = frontier.extraTraversal {
            var result = processExtraDirectory(
                dir,
                traversal: traversal,
                entries: entries,
                lister: lister
            )
            result.listing = listingSignature(entries, in: frontier)
            return result
        }

        var subdirs: [ScannedSubdirectory] = []
        var playablePaths: [String] = []
        var assets: [CatalogAsset] = []
        if let disc {
            playablePaths.append(disc.indexPath)
            if var asset = asset(
                relPath: disc.indexPath,
                entry: disc.index,
                libraryConfiguration: libraryConfiguration
            ) {
                asset.size = 0
                asset.metadataRoot = ShareBluRayFolder.contentDirectory(disc.indexPath)
                assets.append(asset)
            }
        }
        var extras: [CatalogExtraCandidate] = []
        var movieStemsLower: Set<String> = []
        var episodeStemsLower: Set<String> = []
        var stemToVideoRelPath: [String: String] = [:]
        if let disc, assets.first?.kind == .movie {
            let stem = ShareExtraDiscoveryPolicy.stemIdentity(
                ShareMediaParser.videoStem((ShareBluRayFolder.classificationPath(disc.indexPath) as NSString).lastPathComponent)
            )
            movieStemsLower.insert(stem)
            stemToVideoRelPath[stem] = disc.indexPath
        }
        var nfoEntries: [(entry: RemoteFileEntry, childPath: String)] = []
        var suffixVideos: [(
            entry: RemoteFileEntry,
            childPath: String,
            suffix: ShareExtraDiscoveryPolicy.TerminalSuffix
        )] = []

        for entry in entries {
            let childPath = dir.isEmpty ? entry.name : "\(dir)/\(entry.name)"
            if entry.kind != .directory, ShareMediaParser.isLibraryMediaFile(entry.name) {
                playablePaths.append(childPath)
            }
            if entry.kind != .directory,
               ShareMediaParser.isVideoFile(entry.name),
               isSampleFile(entry.name),
               ShareExtraDiscoveryPolicy.terminalSuffix(inFileName: entry.name) == nil {
                continue
            } else if entry.kind != .directory,
               ShareMediaParser.isVideoFile(entry.name),
               let suffix = ShareExtraDiscoveryPolicy.terminalSuffix(inFileName: entry.name) {
                suffixVideos.append((entry, childPath, suffix))
            } else if entry.kind != .directory, ShareMediaParser.isLibraryMediaFile(entry.name) {
                guard let parsed = asset(
                    relPath: childPath,
                    entry: entry,
                    libraryConfiguration: libraryConfiguration
                ) else {
                    continue
                }
                let stem = ShareExtraDiscoveryPolicy.stemIdentity(
                    ShareMediaParser.videoStem(entry.name)
                )
                switch parsed.kind {
                case .movie: movieStemsLower.insert(stem)
                case .episode: episodeStemsLower.insert(stem)
                }
                stemToVideoRelPath[stem] = childPath
                assets.append(parsed)
            } else if isNFOFile(entry.name) {
                nfoEntries.append((entry, childPath))
            }
        }

        let localOwnerFile = provenLocalOwnerFile(in: dir, assets: assets)
        for suffixVideo in suffixVideos where suffixVideo.entry.kind == .file {
            let exactOwnerFile = suffixVideo.suffix.baseStemIdentity.flatMap {
                stemToVideoRelPath[$0]
            }
            extras.append(CatalogExtraCandidate(
                relPath: suffixVideo.childPath,
                parentDir: dir,
                basename: suffixVideo.entry.name,
                size: suffixVideo.entry.size ?? 0,
                modifiedAt: suffixVideo.entry.modifiedAt ?? .distantPast,
                kind: suffixVideo.suffix.kind,
                title: ShareExtraDiscoveryPolicy.title(
                    forFileName: suffixVideo.entry.name,
                    fallbackKind: suffixVideo.suffix.kind
                ),
                ownerPath: dir,
                ownerFileRelPath: exactOwnerFile ?? localOwnerFile
            ))
        }

        for entry in entries where entry.kind == .directory {
            let childPath = dir.isEmpty ? entry.name : "\(dir)/\(entry.name)"
            if disc?.excludesDirectory(childPath) == true { continue }
            if excludedDirs.contains(entry.name.lowercased()) { continue }
            if let folder = ShareExtraDiscoveryPolicy.folderKind(entry.name) {
                guard !dir.isEmpty else { continue }
                subdirs.append(ScannedSubdirectory(
                    frontier: FrontierEntry(
                        relPath: childPath,
                        extraTraversal: ShareExtraTraversal(
                            ownerPath: dir,
                            ownerFileRelPath: localOwnerFile,
                            defaultKind: folder.defaultKind,
                            permitsTypedChildren: folder.permitsTypedChildren
                        )
                    ),
                    modifiedAt: entry.modifiedAt
                ))
            } else {
                subdirs.append(ScannedSubdirectory(
                    frontier: FrontierEntry(relPath: childPath),
                    modifiedAt: entry.modifiedAt
                ))
            }
        }

        var sidecars: [LocalSidecarCandidate] = []
        for (entry, childPath) in nfoEntries {
            let lowerName = entry.name.lowercased()
            let kind: LocalSidecarKind
            var associatedVideo: String?
            if lowerName == "movie.nfo" {
                kind = .movieGeneric
            } else if lowerName == "tvshow.nfo" {
                kind = .series
            } else {
                let stem = ShareExtraDiscoveryPolicy.stemIdentity(
                    ShareMediaParser.videoStem(entry.name)
                )
                if movieStemsLower.contains(stem) {
                    kind = .movieStem
                    associatedVideo = stemToVideoRelPath[stem]
                } else if episodeStemsLower.contains(stem) {
                    kind = .episodeStem
                    associatedVideo = stemToVideoRelPath[stem]
                } else {
                    continue
                }
            }
            sidecars.append(LocalSidecarCandidate(
                relPath: childPath, parentDir: dir, basename: entry.name, kind: kind,
                size: entry.size ?? 0, modifiedAt: entry.modifiedAt ?? .distantPast,
                stableFileID: entry.stableFileID, strongETag: entry.strongETag,
                changeToken: entry.changeToken, associatedVideoRelPath: associatedVideo
            ))
        }

        let artwork = ShareArtworkInventoryPolicy.candidates(entries: entries, parentDir: dir)
        var result = DirResult(
            lister: lister, dir: dir, subdirectories: subdirs,
            playablePaths: playablePaths, assets: assets,
            extras: extras, sidecars: sidecars, artwork: artwork, ok: true
        )
        if disc == nil { result.listing = listingSignature(entries, in: frontier) }
        return result
    }

    private static func processExtraDirectory(
        _ dir: String,
        traversal: ShareExtraTraversal,
        entries: [RemoteFileEntry],
        lister: ScanLister
    ) -> DirResult {
        let extras = entries.compactMap { entry -> CatalogExtraCandidate? in
            guard entry.kind == .file, ShareMediaParser.isVideoFile(entry.name) else {
                return nil
            }
            let childPath = "\(dir)/\(entry.name)"
            let suffixKind = ShareExtraDiscoveryPolicy
                .terminalSuffix(inFileName: entry.name)?
                .kind
            let kind = traversal.defaultKind == .other
                ? (suffixKind ?? traversal.defaultKind)
                : traversal.defaultKind
            return CatalogExtraCandidate(
                relPath: childPath,
                parentDir: dir,
                basename: entry.name,
                size: entry.size ?? 0,
                modifiedAt: entry.modifiedAt ?? .distantPast,
                kind: kind,
                title: ShareExtraDiscoveryPolicy.title(
                    forFileName: entry.name,
                    fallbackKind: kind
                ),
                ownerPath: traversal.ownerPath,
                ownerFileRelPath: traversal.ownerFileRelPath
            )
        }

        var subdirectories: [ScannedSubdirectory] = []
        if traversal.permitsTypedChildren {
            for entry in entries where entry.kind == .directory {
                guard let folder = ShareExtraDiscoveryPolicy.folderKind(entry.name),
                      case .typed(let kind) = folder else { continue }
                subdirectories.append(ScannedSubdirectory(
                    frontier: FrontierEntry(
                        relPath: "\(dir)/\(entry.name)",
                        extraTraversal: ShareExtraTraversal(
                            ownerPath: traversal.ownerPath,
                            ownerFileRelPath: traversal.ownerFileRelPath,
                            defaultKind: kind,
                            permitsTypedChildren: false
                        )
                    ),
                    modifiedAt: entry.modifiedAt
                ))
            }
        }
        return DirResult(
            lister: lister, dir: dir, subdirectories: subdirectories,
            playablePaths: extras.map(\.relPath),
            assets: [], extras: extras, sidecars: [], artwork: [], ok: true
        )
    }

    static func provenLocalOwnerFile(
        in directory: String,
        assets: [CatalogAsset]
    ) -> String? {
        guard !directory.isEmpty, assets.count == 1, let asset = assets.first else {
            return nil
        }
        let folder = directory.split(separator: "/").last.map(String.init) ?? ""
        switch asset.kind {
        case .movie:
            guard let titleKey = asset.movieTitleKey else { return nil }
            guard ShareExtraDiscoveryPolicy.movieFolderProvesOwner(
                folder,
                titleKey: titleKey,
                year: asset.year
            ) else {
                return nil
            }
        case .episode:
            guard ShareMediaParser.seasonNumber(fromFolder: folder) == nil,
                  asset.metadataRoot != directory,
                  ShareExtraDiscoveryPolicy.stemIdentity(folder)
                    == ShareExtraDiscoveryPolicy.stemIdentity(
                        ShareMediaParser.videoStem(asset.basename)
                    ) else {
                return nil
            }
        }
        return asset.relPath
    }

    // MARK: - Interrupted-scan resume

    private struct ResumeState: Codable {
        let scanID: Int64
        let frontier: [FrontierEntry]
        let deep: Bool
        let startedAt: TimeInterval
        let hasFailures: Bool?
    }

    private static let resumeCheckpointKey = "resume_checkpoint"

    private static let resumeMaxAge: TimeInterval = 6 * 60 * 60

    private static func loadResumeState(store: ShareCatalogStore, deep: Bool) async -> ResumeState? {
        guard let json = await store.meta(resumeCheckpointKey),
              let data = json.data(using: .utf8),
              let state = try? JSONDecoder().decode(ResumeState.self, from: data),
              !state.frontier.isEmpty,
              state.deep == deep,
              state.hasFailures != true
        else { return nil }
        let age = Date().timeIntervalSince1970 - state.startedAt
        guard age >= 0, age < resumeMaxAge else { return nil }
        return state
    }

    private static func saveResumeState(
        store: ShareCatalogStore,
        scanID: Int64,
        frontier: [FrontierEntry],
        scanGeneration: UUID?,
        deep: Bool,
        startedAt: TimeInterval,
        hasFailures: Bool
    ) async {
        guard let scanGeneration,
              let checkpoint = resumeCheckpoint(
                  scanID: scanID,
                  frontier: frontier,
                  scanGeneration: scanGeneration,
                  deep: deep,
                  startedAt: startedAt,
                  hasFailures: hasFailures
              )
        else {
            await clearResumeState(store: store, scanGeneration: scanGeneration)
            return
        }
        // Save the scan ID and frontier atomically, even on failure. Leaving an older clean
        // checkpoint can skip a failed subtree on resume.
        await store.setMeta(
            resumeCheckpointKey,
            checkpoint.resumeStateJSON ?? "",
            scanGeneration: scanGeneration
        )
    }

    private static func resumeCheckpoint(
        _ state: ActiveResumeState
    ) -> ShareScanResumeCheckpoint? {
        resumeCheckpoint(
            scanID: state.scanID,
            frontier: state.frontier,
            scanGeneration: state.scanGeneration,
            deep: state.deep,
            startedAt: state.startedAt,
            hasFailures: state.hasFailures
        )
    }

    private static func resumeCheckpoint(
        scanID: Int64,
        frontier: [FrontierEntry],
        scanGeneration: UUID,
        deep: Bool,
        startedAt: TimeInterval,
        hasFailures: Bool
    ) -> ShareScanResumeCheckpoint? {
        guard !frontier.isEmpty,
              let frontierData = try? JSONEncoder().encode(frontier),
              let frontierJSON = String(data: frontierData, encoding: .utf8),
              let stateData = try? JSONEncoder().encode(
                  ResumeState(
                      scanID: scanID,
                      frontier: frontier,
                      deep: deep,
                      startedAt: startedAt,
                      hasFailures: hasFailures
                  )
              ),
              let resumeStateJSON = String(data: stateData, encoding: .utf8) else {
            return nil
        }
        return ShareScanResumeCheckpoint(
            scanGeneration: scanGeneration,
            scanID: scanID,
            frontierJSON: frontierJSON,
            savedAt: startedAt,
            resumeStateJSON: resumeStateJSON
        )
    }

    static func decodeFrontier(_ data: Data) -> [FrontierEntry]? {
        if let current = try? JSONDecoder().decode([FrontierEntry].self, from: data) {
            return current
        }
        guard let legacy = try? JSONDecoder().decode([String].self, from: data) else {
            return nil
        }
        return legacy.map(FrontierEntry.legacy(relPath:))
    }

    private static func clearResumeState(store: ShareCatalogStore, scanGeneration: UUID?) async {
        for key in [resumeCheckpointKey, "resume_scan_id", "resume_frontier", "resume_saved_at"] {
            await store.setMeta(key, "", scanGeneration: scanGeneration)
        }
    }

    private static func isNFOFile(_ name: String) -> Bool {
        (name as NSString).pathExtension.caseInsensitiveCompare("nfo") == .orderedSame
    }

    // MARK: - Parse one file into a catalog asset

    static func asset(relPath: String, entry: RemoteFileEntry) -> CatalogAsset {
        asset(
            relPath: relPath,
            entry: entry,
            libraryConfiguration: nil
        )!
    }

    static func asset(
        relPath: String,
        entry: RemoteFileEntry,
        libraryConfiguration: MediaShareLibraryConfiguration?
    ) -> CatalogAsset? {
        let name = entry.name
        let explicitIDs = ShareMediaParser.embeddedProviderIDs(relPath: relPath)
        guard let classification = ShareMediaParser.classify(
            relPath: relPath,
            configuration: libraryConfiguration
        ) else {
            return nil
        }
        switch classification {
        case .movie(let movie):
            let title = movie.title.isEmpty ? displayTitle(forFileName: name) : movie.title
            let g = ShareMediaParser.movieGrouping(
                relPath: ShareBluRayFolder.classificationPath(relPath),
                parsedTitle: title, parsedYear: movie.year
            )
            var movieKey = ShareCatalogID.movieKey(fromTitle: g.title, year: g.year)
            var movieTitleKey = ShareCatalogID.seriesKey(fromTitle: g.title)
            if let part = g.part {
                movieKey += "-\(part)"
                movieTitleKey += "-\(part)"
            }
            return CatalogAsset(
                relPath: relPath, basename: name, size: entry.size ?? 0,
                modifiedAt: entry.modifiedAt ?? .distantPast, kind: .movie, library: .movies,
                title: g.title, year: g.year,
                seriesTitle: nil, seriesKey: nil, season: nil, episode: nil,
                movieKey: movieKey, movieTitleKey: movieTitleKey,
                explicitProviderIDs: explicitIDs, metadataRoot: nil
            )
        case .episode(let ep):
            let anime = libraryConfiguration?.contentType == .tvShows
                ? libraryConfiguration?.usesAnimeMetadata == true
                : libraryConfiguration?.usesAnimeMetadata == true || isAnimePath(relPath)
            let library: CatalogLibrary = anime ? .anime : .tv
            let fallback = "S\(ep.season)·E\(String(format: "%02d", ep.episode))"
            return CatalogAsset(
                relPath: relPath, basename: name, size: entry.size ?? 0,
                modifiedAt: entry.modifiedAt ?? .distantPast, kind: .episode, library: library,
                title: ep.title ?? fallback, year: ep.year,
                seriesTitle: ep.series,
                seriesKey: ShareCatalogID.seriesKey(fromTitle: ep.series, providerTag: ep.providerTag, year: ep.identityYear),
                season: ep.season, episode: ep.episode,
                movieKey: nil, movieTitleKey: nil,
                explicitProviderIDs: explicitIDs,
                metadataRoot: seriesMetadataRoot(
                    relPath: relPath,
                    libraryConfiguration: libraryConfiguration,
                    episodeSeries: ep.series
                )
            )
        }
    }

    static func seriesMetadataRoot(
        relPath: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil,
        episodeSeries: String? = nil
    ) -> String? {
        let comps = relPath.split(separator: "/").map(String.init)
        guard comps.count > 1 else { return nil }
        let ancestors = Array(comps.dropLast())
        if let showFolder = ShareMediaParser.authoritativeShowFolder(fromAncestors: ancestors),
           let idx = ancestors.lastIndex(of: showFolder) {
            return ancestors[0...idx].joined(separator: "/")
        }
        if let episodeSeries,
           ShareMediaParser.datedEpisodeFolder(ancestors.last, episodeSeries: episodeSeries) != nil {
            return ancestors.joined(separator: "/")
        }
        guard libraryConfiguration?.contentType == .tvShows
                || libraryConfiguration?.contentType == .anime
                || (libraryConfiguration?.contentType == .automatic
                    && libraryConfiguration?.usesAnimeMetadata == true),
              let first = ancestors.first,
              !ShareMediaParser.isSeasonFolder(first) else {
            return nil
        }
        return first
    }

    // MARK: - Heuristics

    static func isAnimePath(_ relPath: String) -> Bool {
        relPath.split(separator: "/").contains { seg in
            let s = seg.lowercased()
            return s == "anime" || s == "animes" || s == "anime tv" || s == "anime movies"
        }
    }

    static func isSampleFile(_ name: String) -> Bool {
        let stem = (name as NSString).deletingPathExtension.lowercased()
        return stem == "sample" || stem.hasSuffix("-sample") || stem.hasSuffix(".sample") || stem.hasSuffix(" sample")
    }

    private var classificationFingerprint: String {
        guard let libraryConfiguration else { return "legacy" }
        return [
            libraryConfiguration.contentType.rawValue,
            libraryConfiguration.usesAnimeMetadata ? "anime" : "standard",
        ].joined(separator: ":")
    }

    private static func displayTitle(forFileName name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return base.isEmpty ? name : base
    }

    // MARK: - Scan id

}

actor ShareScanPacer {
    private let activeWindow: Duration
    private let activeDelay: Duration
    private let clock = ContinuousClock()
    private var lastInteractiveActivity: ContinuousClock.Instant?
    private var burstOwner: UUID?

    func claimBurst(for generation: UUID, directories: Int) -> Int {
        guard burstOwner == nil, !isBrowsing else { return 0 }
        burstOwner = generation
        return min(28, directories / 32)
    }

    func releaseBurst(for generation: UUID) {
        if burstOwner == generation { burstOwner = nil }
    }

    init(activeWindow: Duration = .seconds(1), activeDelay: Duration = .milliseconds(60)) {
        self.activeWindow = activeWindow
        self.activeDelay = activeDelay
    }

    func noteInteractiveActivity() {
        lastInteractiveActivity = clock.now
    }

    private var isBrowsing: Bool {
        guard let lastInteractiveActivity else { return false }
        return lastInteractiveActivity.duration(to: clock.now) < activeWindow
    }

    @discardableResult
    func paceIfBrowsing() async -> Bool {
        guard isBrowsing else { return false }
        try? await Task.sleep(for: activeDelay)
        return true
    }
}

/// Localized errors can contain share paths and filenames. Derive diagnostic categories only from
/// the error domain and code.
enum ShareScanListFailureCategory: String, Sendable, CaseIterable {
    case timedOut
    case connectionLost
    case authFailed
    case permissionDenied
    case notFound
    case cancelled
    case other

    init(_ error: Error) {
        if let transport = error as? MediaTransportError {
            switch transport {
            case .timeout: self = .timedOut
            case .cancelled: self = .cancelled
            case .authentication: self = .authFailed
            case .permissionDenied: self = .permissionDenied
            case .transport(let code):
                self.init(NSError(
                    domain: code < 0 ? NSURLErrorDomain : NSPOSIXErrorDomain, code: code))
            default: self = .other
            }
            return
        }
        if error is CancellationError {
            self = .cancelled
            return
        }
        let ns = error as NSError
        switch (ns.domain, ns.code) {
        case (NSURLErrorDomain, NSURLErrorTimedOut):
            self = .timedOut
        case (NSURLErrorDomain, NSURLErrorCancelled):
            self = .cancelled
        case (NSURLErrorDomain, NSURLErrorNetworkConnectionLost),
             (NSURLErrorDomain, NSURLErrorNotConnectedToInternet),
             (NSURLErrorDomain, NSURLErrorCannotConnectToHost),
             (NSURLErrorDomain, NSURLErrorCannotFindHost),
             (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
            self = .connectionLost
        case (NSURLErrorDomain, NSURLErrorUserAuthenticationRequired),
             (NSURLErrorDomain, NSURLErrorUserCancelledAuthentication):
            self = .authFailed
        case (NSURLErrorDomain, NSURLErrorNoPermissionsToReadFile):
            self = .permissionDenied
        case (NSURLErrorDomain, NSURLErrorFileDoesNotExist),
             (NSURLErrorDomain, NSURLErrorResourceUnavailable):
            self = .notFound
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError),
             (NSCocoaErrorDomain, NSFileWriteNoPermissionError):
            self = .permissionDenied
        case (NSCocoaErrorDomain, NSFileNoSuchFileError),
             (NSCocoaErrorDomain, NSFileReadNoSuchFileError):
            self = .notFound
        case (NSPOSIXErrorDomain, Int(EACCES)),
             (NSPOSIXErrorDomain, Int(EPERM)):
            self = .permissionDenied
        case (NSPOSIXErrorDomain, Int(ENOENT)):
            self = .notFound
        case (NSPOSIXErrorDomain, Int(ETIMEDOUT)):
            self = .timedOut
        case (NSPOSIXErrorDomain, Int(ECONNRESET)),
             (NSPOSIXErrorDomain, Int(ECONNREFUSED)),
             (NSPOSIXErrorDomain, Int(ENOTCONN)),
             (NSPOSIXErrorDomain, Int(EHOSTUNREACH)),
             (NSPOSIXErrorDomain, Int(ENETUNREACH)),
             (NSPOSIXErrorDomain, Int(ENETDOWN)):
            self = .connectionLost
        default:
            self = .other
        }
    }
}
