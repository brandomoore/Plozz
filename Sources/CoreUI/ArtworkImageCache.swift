#if canImport(UIKit)
import UIKit
import ImageIO
import CoreModels
import CoreNetworking

/// Process-wide, in-memory cache of *decoded* artwork images, keyed by source URL
/// and target variant.
///
/// `URLCache.shared` keeps recently-fetched image *bytes* warm, but reading and
/// decoding those bytes is still asynchronous, so a card scrolled into view would
/// render a gray placeholder for a frame or two before its image appears — most
/// visible while holding RIGHT to blast through an episode rail. This cache lets a
/// card read its already-decoded image *synchronously* on first render (no async
/// hop, no gray frame), and lets a rail prefetch/decode upcoming cards ahead of
/// scroll so their art is ready the instant they appear.
///
/// Images are force-decoded off the main thread (`preparingForDisplay`) before
/// being stored, so handing one to SwiftUI never triggers a main-thread decode.
public final class ArtworkImageCache: NSObject, @unchecked Sendable {
    public static let shared = ArtworkImageCache(derivedCache: LocalArtworkDerivedCache())

    typealias LoadDeadlineScheduler = @Sendable (
        @escaping @Sendable () -> Void
    ) -> DispatchWorkItem

    private enum Source: Hashable {
        case url(URL)
        case network(NetworkArtworkReference)
    }

    private struct CacheKey: Hashable {
        let source: Source
        let variant: ArtworkImageVariant

        init(url: URL, variant: ArtworkImageVariant) {
            self.source = .url(url)
            self.variant = variant
        }

        init(reference: NetworkArtworkReference, variant: ArtworkImageVariant) {
            self.source = .network(reference)
            self.variant = variant
        }

        var cacheKey: NSString {
            switch source {
            case let .url(url):
                return variant.cacheKey(for: url) as NSString
            case let .network(reference):
                // This decoded-memory key contains no transport path. Source
                // revision changes naturally invalidate the image.
                return Self.networkKey(reference, variant, revision: reference.sourceRevision) as NSString
            }
        }

        static func networkKey(
            _ reference: NetworkArtworkReference, _ variant: ArtworkImageVariant, revision: String
        ) -> String {
            "\(variant.rawValue)|network|\(reference.accountID)|\(reference.credentialRevision.rawValue.uuidString)|\(revision)"
        }
    }

    /// Identity of a piece of artwork that survives credential/source revisions.
    ///
    /// The cache key deliberately includes `credentialRevision` and `sourceRevision`
    /// so a server switch invalidates bytes. The side effect is that a token refresh
    /// (or a catalogue re-stamp) makes an *already decoded* image a miss: the card
    /// goes black and re-downloads, which is the reported "card goes black, then fixes
    /// itself". This key ignores the revisions, so the image already in memory is
    /// reused for the same file.
    private struct StableNetworkIdentity: Hashable {
        let accountID: String
        let artworkID: String
        let representation: String
        let variant: ArtworkImageVariant
    }

    private struct NetworkRevisionScope: Hashable {
        let accountID: String
        let credentialRevision: CredentialRevision
    }

    private struct NetworkInvalidationToken: Equatable {
        let accountGeneration: UInt64
        let revisionGeneration: UInt64
    }

    private final class CachedImageEntry: NSObject {
        let image: UIImage
        let key: CacheKey
        let cost: Int

        init(image: UIImage, key: CacheKey, cost: Int) {
            self.image = image
            self.key = key
            self.cost = cost
        }
    }

    private let cache = NSCache<NSString, CachedImageEntry>()
    private let lock = NSLock()
    private let decodedIndexLock = NSLock()

    /// Live decoded-cache accounting (diagnostic). Tracks resident image count and
    /// approximate decoded byte cost so the browse memory sampler can separate
    /// "the decoded-image cache is growing" from "render surfaces / view backing
    /// stores are growing" — the two have completely different fixes. Updated on
    /// store (+) and on NSCache eviction (via `NSCacheDelegate`, -). Gated by
    /// `BrowseDiagnostics.isEnabled` (the `PLZXMEM` dev flag) so the accounting is
    /// entirely free — no lock, no counters — in a normal/shipped run; it only
    /// tracks while the on-device memory sampler is active during development.
    nonisolated(unsafe) private static var liveCount = 0
    nonisolated(unsafe) private static var liveCostBytes = 0
    private static let statsLock = NSLock()
    private static let statsEnabled = BrowseDiagnostics.isEnabled
    public struct CacheStats: Sendable { public let count: Int; public let costMB: Double }
    public static func cacheStats() -> CacheStats {
        statsLock.lock(); defer { statsLock.unlock() }
        return CacheStats(count: liveCount, costMB: Double(liveCostBytes) / (1024 * 1024))
    }
    /// Instance convenience for callers holding `.shared`.
    public func currentStats() -> CacheStats { Self.cacheStats() }
    private static func noteStored(cost: Int) {
        guard statsEnabled else { return }
        statsLock.lock(); liveCount += 1; liveCostBytes += cost; statsLock.unlock()
    }
    private static func noteEvicted(cost: Int) {
        guard statsEnabled else { return }
        statsLock.lock(); liveCount = max(0, liveCount - 1); liveCostBytes = max(0, liveCostBytes - cost); statsLock.unlock()
    }
    /// Reset accounting to empty — used by the memory-warning flush, which calls
    /// `removeAllObjects()` (NSCache does not fire `willEvictObject:` for that).
    private static func noteFlushedAll() {
        guard statsEnabled else { return }
        statsLock.lock(); liveCount = 0; liveCostBytes = 0; statsLock.unlock()
    }
    // The first 4K TV schedules three cores. Decoding and poster composition
    // run concurrently; two workers in each lane can crowd out remote input.
    static let artworkWorkersPerLane = HardwarePerformanceTier.resolve().isLegacy ? 1 : 2

    /// Dedicated, bounded queue for the *synchronous* image decode
    /// (`CGImageSourceCreateThumbnailAtIndex` / `preparingForDisplay`). This work
    /// is CPU-bound, and running it inside `Task.detached` executes it directly on
    /// Swift's small cooperative thread pool (only ~2-3 threads on tvOS). A scroll
    /// burst through a library — especially thumbnail-less cells that try several
    /// candidate URLs — would then fire many concurrent decodes that occupy every
    /// cooperative thread, starving unrelated `async` continuations (a foreground
    /// `provider.item`/cross-server `search`, even `Task.sleep` timeouts) for
    /// seconds. Moving decode onto its own bounded `OperationQueue` keeps that CPU
    /// off the cooperative pool entirely, so artwork can never freeze the app.
    /// Foreground decode lane for artwork the user is actually looking at (a
    /// visible card or the detail hero awaiting `image(for:)`). Runs at
    /// `.userInitiated` so it is scheduled ahead of background warming.
    private static let decodeQueueFG: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = artworkWorkersPerLane
        queue.qualityOfService = .userInitiated
        return queue
    }()
    /// Background decode lane for prefetch/warm work (rail prewarm, season
    /// still prefetch). Kept fully separate from the foreground lane so a
    /// prewarm storm can never make a visible card's decode wait behind it.
    private static let decodeQueueBG: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = artworkWorkersPerLane
        queue.qualityOfService = .utility
        return queue
    }()
    private enum ImageLoadState {
        case pending
        case finished(UIImage?)
    }

    /// One coalesced load of a single URL+variant. Every caller gets its own
    /// continuation so cancelling one waiter returns immediately without cancelling
    /// a transfer another visible/background consumer still needs. When the final
    /// waiter leaves, the shared download/decode is cancelled as before.
    private final class ImageLoad: @unchecked Sendable {
        var task: Task<Void, Never>!
        var state: ImageLoadState = .pending
        var waiterIsForeground: [UUID: Bool] = [:]
        var continuations: [UUID: CheckedContinuation<UIImage?, Never>] = [:]
        var foregroundWaiterCount = 0
        var decodeJob: DecodeJob?
        var deadline: DispatchWorkItem?
        var decodedImage: UIImage?
        let networkInvalidationToken: NetworkInvalidationToken?

        init(networkInvalidationToken: NetworkInvalidationToken?) {
            self.networkInvalidationToken = networkInvalidationToken
        }
    }

    private struct ImageWaiter: @unchecked Sendable {
        let id: UUID
        let key: CacheKey
        let load: ImageLoad
    }

    private enum ImageRegistration {
        case cached(UIImage)
        case waiting(ImageWaiter, isNew: Bool)
    }

    /// Cancellation-aware bridge around ImageIO's synchronous thumbnail decode.
    /// Cancelling before this operation starts removes it from the queue entirely;
    /// cancelling after it starts resumes the async caller immediately and discards
    /// the unavoidable synchronous result when ImageIO returns.
    private final class DecodeJob: @unchecked Sendable {
        private let lock = NSLock()
        private let decode: () -> UIImage?
        private var continuation: CheckedContinuation<UIImage?, Never>?
        private var operation: BlockOperation?
        private var finished = false
        private var promotionRequested = false
        private var decodeStarted = false
        private var operationIsForeground = false

        init(foregroundRequested: Bool, decode: @escaping () -> UIImage?) {
            self.promotionRequested = foregroundRequested
            self.decode = decode
        }

        func install(continuation: CheckedContinuation<UIImage?, Never>) -> Bool {
            lock.lock()
            guard !finished else {
                lock.unlock()
                continuation.resume(returning: nil)
                return false
            }
            self.continuation = continuation
            lock.unlock()
            return true
        }

        func start(
            backgroundQueue: OperationQueue,
            foregroundQueue: OperationQueue
        ) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            let useForeground = promotionRequested
            let operation = makeOperation(foreground: useForeground)
            self.operation = operation
            operationIsForeground = useForeground
            lock.unlock()
            (useForeground ? foregroundQueue : backgroundQueue).addOperation(operation)
        }

        private func makeOperation(foreground: Bool) -> BlockOperation {
            let operation = BlockOperation()
            operation.qualityOfService = foreground ? .userInitiated : .utility
            operation.queuePriority = foreground ? .veryHigh : .normal
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let self, let operation, self.claim(operation) else { return }
                let image = autoreleasepool { self.decode() }
                self.finish(with: image)
            }
            return operation
        }

        /// Only the operation currently owned by this job may enter ImageIO. A
        /// foreground promotion replaces a queued background operation; this claim
        /// closes the race where the canceled operation begins while its replacement
        /// is being enqueued, so the bitmap is still decoded exactly once.
        private func claim(_ operation: BlockOperation) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished,
                  !decodeStarted,
                  self.operation === operation,
                  !operation.isCancelled
            else { return false }
            decodeStarted = true
            return true
        }

        private func finish(with image: UIImage?) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let continuation = self.continuation
            self.continuation = nil
            operation = nil
            lock.unlock()
            continuation?.resume(returning: image)
        }

        func cancel() {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let continuation = self.continuation
            let operation = self.operation
            self.continuation = nil
            self.operation = nil
            lock.unlock()
            operation?.cancel()
            continuation?.resume(returning: nil)
        }

        func promote(to foregroundQueue: OperationQueue) {
            lock.lock()
            promotionRequested = true
            guard !finished,
                  !decodeStarted,
                  !operationIsForeground,
                  let oldOperation = operation
            else {
                lock.unlock()
                return
            }
            // `claim` checks operation identity under this same lock. Replacing the
            // identity before unlocking guarantees the old block can no longer enter
            // ImageIO, even if OperationQueue marks it executing concurrently.
            oldOperation.cancel()
            let replacement = makeOperation(foreground: true)
            operation = replacement
            operationIsForeground = true
            lock.unlock()
            foregroundQueue.addOperation(replacement)
        }

        func demote(to backgroundQueue: OperationQueue) {
            lock.lock()
            promotionRequested = false
            guard !finished,
                  !decodeStarted,
                  operationIsForeground,
                  let oldOperation = operation
            else {
                lock.unlock()
                return
            }
            oldOperation.cancel()
            let replacement = makeOperation(foreground: false)
            operation = replacement
            operationIsForeground = false
            lock.unlock()
            backgroundQueue.addOperation(replacement)
        }
    }
    /// In-flight image loads keyed by URL+variant so a card's own load and the
    /// rail's prefetch never decode the same target twice.
    private var inFlight: [CacheKey: ImageLoad] = [:]
    private var decodedNetworkKeys = Set<CacheKey>()
    private var accountInvalidationGenerations: [String: UInt64] = [:]
    private var revisionInvalidationGenerations: [NetworkRevisionScope: UInt64] = [:]
    private var purgingAccountCounts: [String: Int] = [:]
    private var purgingRevisionCounts: [NetworkRevisionScope: Int] = [:]
    private var networkFileService: ArtworkNetworkFileService?
    private var lifecycleRevision: UInt64?
    private var backgroundWorkAllowed = true
    private var backgroundGeneration: UInt64 = 0
    private let derivedCache: LocalArtworkDerivedCache
    private let warmLimiter: ConcurrencyLimiter
    /// `StableNetworkIdentity` -> the most recent primary key that produced it, so a
    /// revision change can serve the decoded image instead of blanking the card.
    private let stableIdentities = NSCache<NSString, NSString>()
    private let remoteDataLoader: @Sendable (URL) async -> Data?
    private let loadDeadlineScheduler: LoadDeadlineScheduler
    private static let networkForegroundLimiter = ConcurrencyLimiter(limit: 2)
    private static let networkBackgroundLimiter = ConcurrencyLimiter(limit: 2)
    private let folderQueues = NSMapTable<NSString, ConcurrencyLimiter>.strongToWeakObjects()

    init(
        derivedCache: LocalArtworkDerivedCache,
        warmLimiter: ConcurrencyLimiter = ArtworkSession.warmLimiter,
        remoteDataLoader: (@Sendable (URL) async -> Data?)? = nil,
        loadDeadlineScheduler: LoadDeadlineScheduler? = nil
    ) {
        self.derivedCache = derivedCache
        self.warmLimiter = warmLimiter
        self.remoteDataLoader = remoteDataLoader ?? Self.downloadData
        self.loadDeadlineScheduler = loadDeadlineScheduler ?? { action in
            let deadline = DispatchWorkItem(block: action)
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + ArtworkSession.resourceTimeoutSeconds,
                execute: deadline
            )
            return deadline
        }
        super.init()
        cache.delegate = self
        // Cap retained pixels so the cache stays bounded on long seasons (NSCache
        // evicts under memory pressure regardless). The budget holds a returning
        // Browse traversal at 2x on Apple TV 4K.
        cache.totalCostLimit = ArtworkMemoryBudget.current.decodedBytes
        // Belt-and-suspenders: NSCache already evicts under pressure, but a decoded
        // poster/hero wall can spike the footprint faster than that fires. Purge the
        // decoded cache on a real memory warning so we shed the biggest reclaimable
        // allocation immediately instead of risking a jettison (tvOS limits are
        // tight; a browse session that opens several 4K-source heroes can climb
        // hundreds of MB before the OS reclaims). Bytes stay warm in `URLCache`, so
        // re-decode is cheap.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock {
                self.cache.removeAllObjects()
                self.decodedIndexLock.withLock {
                    self.decodedNetworkKeys.removeAll()
                }
            }
            // NSCache does NOT call `willEvictObject:` for `removeAllObjects()`
            // (only for automatic cost/pressure eviction), so reset the diagnostic
            // accounting directly here — otherwise the PLZXMEM sampler would stay
            // over-counted after a memory warning.
            Self.noteFlushedAll()
            Task { @MainActor in ArtworkSeedMemo.removeAll() }
            Task { [weak self] in
                guard let self else { return }
                self.cancelBackgroundPrefetches()
                await self.derivedCache.trimForMemoryWarning()
            }
        }
    }

    /// Configured once at the app composition boundary. `CoreUI` never imports the
    /// transport implementation or has access to media-share credentials.
    public func configure(networkFileService: ArtworkNetworkFileService?) {
        lock.withLock { self.networkFileService = networkFileService }
    }

    var pendingWaiterCount: Int {
        lock.withLock {
            inFlight.values.reduce(0) { $0 + $1.waiterIsForeground.count }
        }
    }

    func inFlightTaskForTesting(
        reference: ArtworkReference,
        variant: ArtworkImageVariant
    ) -> Task<Void, Never>? {
        let key: CacheKey
        switch reference {
        case .remote(let url): key = CacheKey(url: url, variant: variant)
        case .networkFile(let file): key = CacheKey(reference: file, variant: variant)
        }
        return lock.withLock { inFlight[key]?.task }
    }

    public func setPreferredNetworkArtworkAccounts(_ accounts: Set<String>, revision: UInt64) async {
        await derivedCache.setPreferredAccounts(accounts, revision: revision)
    }

    public func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) async {
        let cancelledLoads = lock.withLock { () -> [(CacheKey, ImageLoad)]? in
            if let lifecycleRevision, revision <= lifecycleRevision { return nil }
            lifecycleRevision = revision
            backgroundWorkAllowed = allowed
            backgroundGeneration &+= 1
            return allowed ? [] : removeBackgroundPrefetchesLocked()
        }
        guard let cancelledLoads else { return }
        finishCancelledLoads(cancelledLoads)
        await derivedCache.setBackgroundWorkAllowed(allowed, revision: revision)
    }

    /// Current size in bytes of the derived-artwork cache (Step 6 diagnostics).
    public func derivedArtworkCacheByteSize() async -> Int {
        await derivedCache.currentByteSize()
    }

    /// Applies a user-chosen byte budget to the derived-artwork cache and trims
    /// immediately (Step 6 cache-budget control).
    public func setDerivedArtworkCacheByteCap(_ bytes: Int) async {
        await derivedCache.setByteCap(bytes)
    }

    /// Removes every derived-artwork entry (Step 6 "Clear cache now").
    public func clearDerivedArtworkCache() async {
        await derivedCache.clear()
    }

    public func purgeNetworkArtwork(accountID: String) async {
        let tasks = beginNetworkArtworkInvalidation(
            accountID: accountID,
            credentialRevision: nil
        )
        for task in tasks { await task.value }
        await derivedCache.purge(accountID: accountID)
        await HeroLogoPipeline.shared.purgeNetworkArtwork(
            accountID: accountID,
            credentialRevision: nil
        )
        endNetworkArtworkInvalidation(accountID: accountID, credentialRevision: nil)
    }

    public func purgeNetworkArtwork(accountID: String, credentialRevision: CredentialRevision) async {
        let tasks = beginNetworkArtworkInvalidation(
            accountID: accountID,
            credentialRevision: credentialRevision
        )
        for task in tasks { await task.value }
        await derivedCache.purge(accountID: accountID, credentialRevision: credentialRevision.rawValue.uuidString)
        await HeroLogoPipeline.shared.purgeNetworkArtwork(
            accountID: accountID,
            credentialRevision: credentialRevision
        )
        endNetworkArtworkInvalidation(
            accountID: accountID,
            credentialRevision: credentialRevision
        )
    }

    /// The decoded image for `url`+`variant` if one is already resident, read
    /// synchronously.
    public func cachedImage(for url: URL, variant: ArtworkImageVariant = .original) -> UIImage? {
        cache.object(forKey: CacheKey(url: url, variant: variant).cacheKey)?.image
    }

    /// Synchronous decoded-cache lookup for a direct-share reference.
    public func cachedImage(
        for reference: ArtworkReference,
        variant: ArtworkImageVariant = .original
    ) -> UIImage? {
        guard case let .networkFile(network) = reference else {
            if case let .remote(url) = reference { return cachedImage(for: url, variant: variant) }
            return nil
        }
        let key = CacheKey(reference: network, variant: variant)
        if let image = cache.object(forKey: key.cacheKey)?.image {
            rememberStableIdentity(network, variant: variant, key: key)
            return image
        }
        // A revision bumped under a card that is already on screen: reuse the decoded
        // image for the same file rather than showing a placeholder and re-downloading.
        let stable = stableIdentityKey(network, variant: variant)
        if let previous = stableIdentities.object(forKey: stable),
           let image = cache.object(forKey: previous)?.image {
            return image
        }
        return nil
    }

    private func stableIdentityKey(
        _ network: NetworkArtworkReference, variant: ArtworkImageVariant
    ) -> NSString {
        let identity = StableNetworkIdentity(
            accountID: network.accountID,
            artworkID: network.catalogArtworkID,
            representation: String(describing: network.representation),
            variant: variant
        )
        return String(describing: identity) as NSString
    }

    private func rememberStableIdentity(
        _ network: NetworkArtworkReference, variant: ArtworkImageVariant, key: CacheKey
    ) {
        stableIdentities.setObject(key.cacheKey, forKey: stableIdentityKey(network, variant: variant))
    }

    /// Returns the decoded image for `url`+`variant`, serving a cached copy
    /// immediately when present and otherwise downloading + decoding it once
    /// (coalescing concurrent callers). Result is stored for synchronous reuse via
    /// `cachedImage(for:variant:)`.
    @discardableResult
    public func image(for url: URL, variant: ArtworkImageVariant = .original, background: Bool = false) async -> UIImage? {
        if let cached = cachedImage(for: url, variant: variant) { return cached }
        let key = CacheKey(url: url, variant: variant)
        return await image(for: key, background: background)
    }

    private func image(
        for key: CacheKey,
        background: Bool,
        expectedBackgroundGeneration: UInt64? = nil
    ) async -> UIImage? {
        // Admit a preview/full pair per share before starting load deadlines. The
        // remaining visible tiles should not all time out behind a slow listing.
        if case .network(let file) = key.source, file.isFolderCover {
            let queue = lock.withLock {
                let account = file.accountID as NSString
                if let existing = folderQueues.object(forKey: account) { return existing }
                let queue = ConcurrencyLimiter(limit: 2)
                folderQueues.setObject(queue, forKey: account)
                return queue
            }
            do {
                return try await queue.runUnlessCancelled {
                    await self.admittedImage(for: key, background: background, generation: expectedBackgroundGeneration)
                }
            } catch is CancellationError {
                return nil
            } catch {
                PlozzLog.networking.error("Folder artwork admission failed")
                return nil
            }
        }
        return await admittedImage(for: key, background: background, generation: expectedBackgroundGeneration)
    }

    private func admittedImage(
        for key: CacheKey, background: Bool, generation: UInt64?
    ) async -> UIImage? {
        guard let registration = registerWaiter(
            for: key,
            background: background,
            expectedBackgroundGeneration: generation
        ) else { return nil }
        let waiter: ImageWaiter
        switch registration {
        case let .cached(image): return image
        case let .waiting(registered, _): waiter = registered
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                install(continuation, for: waiter)
            }
        } onCancel: {
            unregisterWaiter(waiter)
        }
    }

    /// Loads one ordered reference. Remote URLs intentionally keep their existing
    /// ArtworkSession path; direct-share references use the injected narrow model
    /// abstraction and report terminal failures for their exact fingerprint.
    @discardableResult
    public func image(
        for reference: ArtworkReference,
        variant: ArtworkImageVariant = .original,
        background: Bool = false
    ) async -> UIImage? {
        switch reference {
        case let .remote(url):
            return await image(for: url, variant: variant, background: background)
        case let .networkFile(network):
            guard networkArtworkIsAdmitted(network) else { return nil }
            if let cached = cache.object(forKey: CacheKey(reference: network, variant: variant).cacheKey)?.image {
                return cached
            }
            let key = CacheKey(reference: network, variant: variant)
            return await image(for: key, background: background)
        }
    }

    /// Warms the cache for `url`+`variant` without awaiting the result —
    /// fire-and-forget prefetch used by rails to decode upcoming cards ahead of
    /// scroll. Bounded by the shared background-warm limiter so a prewarm/scroll
    /// burst can't flood the artwork connection pool and starve foreground art.
    @discardableResult
    public func prefetch(
        _ url: URL,
        variant: ArtworkImageVariant = .original
    ) -> Task<Void, Never>? {
        guard cachedImage(for: url, variant: variant) == nil else {
            return nil
        }
        return prefetch(key: CacheKey(url: url, variant: variant))
    }

    @discardableResult
    public func prefetch(
        _ reference: ArtworkReference,
        variant: ArtworkImageVariant = .original
    ) -> Task<Void, Never>? {
        guard cachedImage(for: reference, variant: variant) == nil else {
            return nil
        }
        switch reference {
        case let .remote(url):
            return prefetch(key: CacheKey(url: url, variant: variant))
        case let .networkFile(network):
            return prefetch(key: CacheKey(reference: network, variant: variant))
        }
    }

    private func prefetch(key: CacheKey) -> Task<Void, Never>? {
        guard let request = prefetchRequest(for: key) else { return nil }
        return Task.detached(priority: .utility) { [warmLimiter] in
            _ = await warmLimiter.runUnlessCancelled {
                await request.prepare()
            }
        }
    }

    /// Prepared work for an owned lookahead window, which acquires the warm permit.
    public func prefetchRequest(
        for url: URL,
        variant: ArtworkImageVariant = .original
    ) -> ArtworkPrefetchWindow.Request? {
        prefetchRequest(for: CacheKey(url: url, variant: variant))
    }

    private func prefetchRequest(for key: CacheKey) -> ArtworkPrefetchWindow.Request? {
        guard let generation = lock.withLock({
            backgroundWorkAllowed ? backgroundGeneration : nil
        }) else { return nil }
        return ArtworkPrefetchWindow.Request(id: "\(key.cacheKey)|generation:\(generation)") { [self] in
            guard !Task.isCancelled else { return }
            _ = await image(for: key, background: true, expectedBackgroundGeneration: generation)
        }
    }

    private func cancelBackgroundPrefetches() {
        let cancelled = lock.withLock {
            backgroundGeneration &+= 1
            return removeBackgroundPrefetchesLocked()
        }
        finishCancelledLoads(cancelled)
    }

    private func removeBackgroundPrefetchesLocked() -> [(CacheKey, ImageLoad)] {
        let cancelled = inFlight.compactMap { key, load in
            load.foregroundWaiterCount == 0 ? (key, load) : nil
        }
        for (key, _) in cancelled { inFlight[key] = nil }
        return cancelled
    }

    private func finishCancelledLoads(_ loads: [(CacheKey, ImageLoad)]) {
        for (key, load) in loads {
            load.task.cancel()
            load.decodeJob?.cancel()
            finishLoad(load, for: key, with: nil)
        }
    }

    private func beginNetworkArtworkInvalidation(
        accountID: String,
        credentialRevision: CredentialRevision?
    ) -> [Task<Void, Never>] {
        var decodedKeys: [CacheKey] = []
        var cancelledLoads: [(CacheKey, ImageLoad)] = []
        lock.lock()
        if let credentialRevision {
            let scope = NetworkRevisionScope(
                accountID: accountID,
                credentialRevision: credentialRevision
            )
            purgingRevisionCounts[scope, default: 0] += 1
            revisionInvalidationGenerations[scope, default: 0] &+= 1
        } else {
            purgingAccountCounts[accountID, default: 0] += 1
            accountInvalidationGenerations[accountID, default: 0] &+= 1
        }
        decodedKeys = decodedIndexLock.withLock {
            let matches = decodedNetworkKeys.filter {
                networkKey($0, matches: accountID, credentialRevision: credentialRevision)
            }
            decodedNetworkKeys.subtract(matches)
            return Array(matches)
        }
        cancelledLoads = inFlight.compactMap { key, load in
            networkKey(key, matches: accountID, credentialRevision: credentialRevision)
                ? (key, load)
                : nil
        }
        for (key, _) in cancelledLoads {
            inFlight[key] = nil
        }
        lock.unlock()

        for key in decodedKeys {
            cache.removeObject(forKey: key.cacheKey)
        }
        for (key, load) in cancelledLoads {
            load.task.cancel()
            load.decodeJob?.cancel()
            finishLoad(load, for: key, with: nil)
        }
        return cancelledLoads.map { $0.1.task }
    }

    private func endNetworkArtworkInvalidation(
        accountID: String,
        credentialRevision: CredentialRevision?
    ) {
        lock.withLock {
            if let credentialRevision {
                let scope = NetworkRevisionScope(
                    accountID: accountID,
                    credentialRevision: credentialRevision
                )
                let next = max(0, purgingRevisionCounts[scope, default: 1] - 1)
                purgingRevisionCounts[scope] = next == 0 ? nil : next
            } else {
                let next = max(0, purgingAccountCounts[accountID, default: 1] - 1)
                purgingAccountCounts[accountID] = next == 0 ? nil : next
            }
        }
    }

    private func networkKey(
        _ key: CacheKey,
        matches accountID: String,
        credentialRevision: CredentialRevision?
    ) -> Bool {
        guard case let .network(reference) = key.source,
              reference.accountID == accountID else { return false }
        return credentialRevision == nil || reference.credentialRevision == credentialRevision
    }

    /// Must be called while `lock` is held.
    private func networkInvalidationToken(for key: CacheKey) -> NetworkInvalidationToken? {
        guard case let .network(reference) = key.source else { return nil }
        let scope = NetworkRevisionScope(
            accountID: reference.accountID,
            credentialRevision: reference.credentialRevision
        )
        return NetworkInvalidationToken(
            accountGeneration: accountInvalidationGenerations[reference.accountID, default: 0],
            revisionGeneration: revisionInvalidationGenerations[scope, default: 0]
        )
    }

    private func networkLoadIsCurrent(_ load: ImageLoad, for key: CacheKey) -> Bool {
        lock.withLock {
            load.networkInvalidationToken == networkInvalidationToken(for: key)
                && networkArtworkIsAdmittedLocked(for: key)
        }
    }

    private func networkArtworkIsAdmitted(_ reference: NetworkArtworkReference) -> Bool {
        lock.withLock {
            networkArtworkIsAdmittedLocked(reference)
        }
    }

    /// Must be called while `lock` is held.
    private func networkArtworkIsAdmittedLocked(_ reference: NetworkArtworkReference) -> Bool {
        let scope = NetworkRevisionScope(
            accountID: reference.accountID,
            credentialRevision: reference.credentialRevision
        )
        return purgingAccountCounts[reference.accountID, default: 0] == 0
            && purgingRevisionCounts[scope, default: 0] == 0
    }

    /// Must be called while `lock` is held.
    private func networkArtworkIsAdmittedLocked(for key: CacheKey) -> Bool {
        guard case let .network(reference) = key.source else { return true }
        return networkArtworkIsAdmittedLocked(reference)
    }

    private func registerWaiter(
        for key: CacheKey,
        background: Bool,
        expectedBackgroundGeneration: UInt64?
    ) -> ImageRegistration? {
        let registration = lock.withLock { () -> ImageRegistration? in
            guard !Task.isCancelled else { return nil }
            guard !background || backgroundWorkAllowed else { return nil }
            if let expectedBackgroundGeneration,
               expectedBackgroundGeneration != backgroundGeneration { return nil }
            guard networkArtworkIsAdmittedLocked(for: key) else { return nil }
            // Admission can follow an arbitrarily long warm-queue wait. Serialize
            // this lookup with store/registration so a completed foreground load wins.
            if let image = cache.object(forKey: key.cacheKey)?.image { return .cached(image) }
            let waiterID = UUID()
            if let existing = inFlight[key] {
                if !background {
                    existing.foregroundWaiterCount += 1
                    existing.decodeJob?.promote(to: Self.decodeQueueFG)
                }
                existing.waiterIsForeground[waiterID] = !background
                return .waiting(ImageWaiter(id: waiterID, key: key, load: existing), isNew: false)
            }
            let load = ImageLoad(networkInvalidationToken: networkInvalidationToken(for: key))
            load.waiterIsForeground[waiterID] = !background
            load.foregroundWaiterCount = background ? 0 : 1
            // Downloads remain cancellable; synchronous decode stays off the cooperative pool.
            let priority: TaskPriority = background ? .utility : .userInitiated
            load.task = Task<Void, Never>.detached(priority: priority) { [weak self, weak load] in
                guard let self, let load else { return }
                let image = await self.performLoad(for: key, load: load)
                self.finishLoad(load, for: key, with: image)
            }
            inFlight[key] = load
            return .waiting(ImageWaiter(id: waiterID, key: key, load: load), isNew: true)
        }
        guard let registration else { return nil }
        if case let .waiting(waiter, isNew: true) = registration {
            installDeadline(for: waiter.load, key: key)
        }
        return registration
    }

    private func installDeadline(for load: ImageLoad, key: CacheKey) {
        let deadline = loadDeadlineScheduler { [weak self, weak load] in
            guard let self, let load else { return }
            if self.finishLoad(load, for: key, with: nil, expiring: true) {
                PlozzLog.networking.error("Artwork load exceeded its deadline; retired the shared request")
            }
        }
        let installed = lock.withLock {
            guard inFlight[key] === load, case .pending = load.state else { return false }
            load.deadline = deadline
            return true
        }
        if !installed { deadline.cancel() }
    }

    private func install(
        _ continuation: CheckedContinuation<UIImage?, Never>,
        for waiter: ImageWaiter
    ) {
        var immediateResult: (ready: Bool, image: UIImage?) = (false, nil)
        lock.lock()
        switch waiter.load.state {
        case .finished(let image):
            immediateResult = (true, image)
        case .pending:
            if waiter.load.waiterIsForeground[waiter.id] != nil {
                waiter.load.continuations[waiter.id] = continuation
            } else {
                // Cancellation won before the continuation was installed.
                immediateResult = (true, nil)
            }
        }
        lock.unlock()
        if immediateResult.ready {
            continuation.resume(returning: immediateResult.image)
        }
    }

    private func unregisterWaiter(_ waiter: ImageWaiter) {
        var continuation: CheckedContinuation<UIImage?, Never>?
        var taskToCancel: Task<Void, Never>?
        var deadlineToCancel: DispatchWorkItem?
        lock.lock()
        if let wasForeground = waiter.load.waiterIsForeground.removeValue(forKey: waiter.id) {
            if wasForeground {
                waiter.load.foregroundWaiterCount = max(0, waiter.load.foregroundWaiterCount - 1)
                if waiter.load.foregroundWaiterCount == 0,
                   !waiter.load.waiterIsForeground.isEmpty {
                    waiter.load.decodeJob?.demote(to: Self.decodeQueueBG)
                }
            }
            continuation = waiter.load.continuations.removeValue(forKey: waiter.id)
            if waiter.load.waiterIsForeground.isEmpty,
               case .pending = waiter.load.state {
                taskToCancel = waiter.load.task
                deadlineToCancel = waiter.load.deadline
                waiter.load.deadline = nil
                if inFlight[waiter.key] === waiter.load {
                    inFlight[waiter.key] = nil
                }
            }
        }
        lock.unlock()
        continuation?.resume(returning: nil)
        deadlineToCancel?.cancel()
        taskToCancel?.cancel()
    }

    private func performLoad(for key: CacheKey, load: ImageLoad) async -> UIImage? {
        if Task.isCancelled { return nil }
        let background = lock.withLock { () -> Bool? in
            guard inFlight[key] === load, case .pending = load.state else { return nil }
            return load.foregroundWaiterCount == 0
        }
        guard let background else { return nil }
        let data: Data?
        let diskRevision: String?
        switch key.source {
        case let .url(url):
            data = await remoteDataLoader(key.variant.requestURL(for: url))
            diskRevision = nil
        case let .network(reference):
            guard let result = await networkData(for: reference, variant: key.variant, background: background) else {
                return nil
            }
            (data, diskRevision) = result
        }
        guard let data, !Task.isCancelled else { return nil }
        let image = await decodeImageOffPool(
            from: data,
            variant: key.variant,
            load: load
        )
        guard !Task.isCancelled else { return nil }
        guard let image else {
            if case let .network(reference) = key.source {
                guard networkLoadIsCurrent(load, for: key) else { return nil }
                let service = lock.withLock { networkFileService }
                await service?.failureReporter?.reportArtworkFailure(.malformed, for: reference)
            }
            return nil
        }
        guard store(image, for: key, load: load) else { return nil }
        if case let .network(reference) = key.source, key.variant.maxPixelSize != nil, let diskRevision {
            await derivedCache.store(
                image,
                key: CacheKey.networkKey(reference, key.variant, revision: diskRevision),
                accountID: reference.accountID,
                credentialRevision: reference.credentialRevision.rawValue.uuidString,
                sourceFingerprint: diskRevision,
                variant: key.variant
            )
            guard networkLoadIsCurrent(load, for: key) else {
                await derivedCache.purge(
                    accountID: reference.accountID,
                    credentialRevision: reference.credentialRevision.rawValue.uuidString
                )
                return nil
            }
        }
        return image
    }

    private func networkData(
        for reference: NetworkArtworkReference,
        variant: ArtworkImageVariant,
        background: Bool
    ) async -> (Data, String?)? {
        guard !Task.isCancelled else { return nil }
        let service = lock.withLock { networkFileService }
        guard let service else { return nil }
        await service.loader.prepareArtwork(reference)
        let revision = await service.loader.artworkCacheRevision(reference)
        if let revision, let cached = await derivedCache.data(
            for: CacheKey.networkKey(reference, variant, revision: revision),
            accountID: reference.accountID,
            credentialRevision: reference.credentialRevision.rawValue.uuidString,
            sourceFingerprint: revision,
            markUsed: !background
        ) {
            return (cached, nil)
        }
        let limiter = background ? Self.networkBackgroundLimiter : Self.networkForegroundLimiter
        do {
            let data = try await limiter.runUnlessCancelled {
                try await service.loader.loadArtwork(reference, maximumBytes: ArtworkNetworkFileService.maximumBytes)
            }
            guard !data.isEmpty else {
                await service.failureReporter?.reportArtworkFailure(.empty, for: reference)
                return nil
            }
            if let failure = ArtworkNetworkFileService.stillImageFailure(data) {
                await service.failureReporter?.reportArtworkFailure(failure, for: reference)
                return nil
            }
            // A retry can select another file. Never persist it under the failed file's identity.
            if reference.isFolderCover, await service.loader.artworkCacheRevision(reference) != revision {
                return (data, nil)
            }
            return (data, revision)
        } catch is CancellationError {
            await service.failureReporter?.reportArtworkFailure(.cancelled, for: reference)
            return nil
        } catch let error as ArtworkNetworkFileLoadError {
            await service.failureReporter?.reportArtworkFailure(error.failure, for: reference)
            return nil
        } catch {
            await service.failureReporter?.reportArtworkFailure(.unavailable, for: reference)
            return nil
        }
    }

    @discardableResult
    private func finishLoad(
        _ load: ImageLoad, for key: CacheKey, with image: UIImage?, expiring: Bool = false
    ) -> Bool {
        var continuations: [CheckedContinuation<UIImage?, Never>] = []
        var deadline: DispatchWorkItem?
        var workToCancel: Task<Void, Never>?
        var decodeToCancel: DecodeJob?
        var deliveredImage = image
        lock.lock()
        guard case .pending = load.state, !expiring || inFlight[key] === load else {
            lock.unlock()
            return false
        }
        // Optional disk persistence must not discard pixels already decoded under this lease.
        if expiring { deliveredImage = load.decodedImage }
        load.decodedImage = nil
        load.state = .finished(deliveredImage)
        continuations = Array(load.continuations.values)
        load.continuations.removeAll()
        load.waiterIsForeground.removeAll()
        load.foregroundWaiterCount = 0
        deadline = load.deadline
        load.deadline = nil
        if expiring {
            workToCancel = load.task
            decodeToCancel = load.decodeJob
        }
        if inFlight[key] === load {
            inFlight[key] = nil
        }
        lock.unlock()
        deadline?.cancel()
        workToCancel?.cancel()
        decodeToCancel?.cancel()
        for continuation in continuations {
            continuation.resume(returning: deliveredImage)
        }
        return true
    }

    @discardableResult
    private func store(_ image: UIImage, for key: CacheKey, load: ImageLoad) -> Bool {
        let scale = image.scale
        let cost = max(Int(image.size.width * scale * image.size.height * scale * 4), 1)
        lock.lock()
        guard !Task.isCancelled, case .pending = load.state, inFlight[key] === load else {
            lock.unlock()
            return false
        }
        if case .network = key.source,
           (load.networkInvalidationToken != networkInvalidationToken(for: key)
                || !networkArtworkIsAdmittedLocked(for: key)) {
            lock.unlock()
            return false
        }
        if case .network = key.source {
            decodedIndexLock.withLock {
                decodedNetworkKeys.insert(key)
            }
        }
        cache.setObject(
            CachedImageEntry(image: image, key: key, cost: cost),
            forKey: key.cacheKey,
            cost: cost
        )
        load.decodedImage = image
        lock.unlock()
        Self.noteStored(cost: cost)
        return true
    }

    private static func downloadData(_ url: URL) async -> Data? {
        guard let (data, response) = try? await ArtworkSession.data(from: url) else {
            return nil
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return nil }
        return data
    }

    /// Runs the synchronous decode on a dedicated bounded queue instead of the
    /// Swift cooperative pool, bridging back via a continuation. Foreground
    /// decodes (visible card / detail hero) use the higher-priority lane so they
    /// never wait behind a background prewarm storm. Keeps artwork CPU off the
    /// cooperative pool so it can't starve unrelated `async` continuations.
    private func decodeImageOffPool(
        from data: Data,
        variant: ArtworkImageVariant,
        load: ImageLoad
    ) async -> UIImage? {
        let job = lock.withLock {
            let job = DecodeJob(
                foregroundRequested: load.foregroundWaiterCount > 0
            ) {
                Self.decodeImage(from: data, variant: variant)
            }
            load.decodeJob = job
            return job
        }

        defer {
            lock.withLock {
                if load.decodeJob === job {
                    load.decodeJob = nil
                }
            }
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if job.install(continuation: continuation) {
                    job.start(
                        backgroundQueue: Self.decodeQueueBG,
                        foregroundQueue: Self.decodeQueueFG
                    )
                }
            }
        } onCancel: {
            job.cancel()
        }
    }

    private static func decodeImage(from data: Data, variant: ArtworkImageVariant) -> UIImage? {
        guard validateStillImage(data) else { return nil }
        if let maxPixelSize = variant.maxPixelSize {
            // `kCGImageSourceShouldCacheImmediately` already materializes the
            // thumbnail's pixels. Calling `preparingForDisplay()` again here creates
            // a redundant second prepared image and repeats work on the hot path.
            return downsampledImage(from: data, maxPixelSize: maxPixelSize)
        }

        let image = UIImage(data: data)
        guard let image else { return nil }
        // Force-decode now (off the main thread) so the cached image is render-ready.
        return image.preparingForDisplay() ?? image
    }

    private static func validateStillImage(_ data: Data) -> Bool {
        ArtworkNetworkFileService.stillImageFailure(data) == nil
    }

    private static func downsampledImage(from data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            // Do not let ImageIO inflate/cache the full source before producing the
            // thumbnail; only the bounded destination bitmap should be materialized.
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            sourceOptions as CFDictionary
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 1),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// Shared ImageIO downsample for callers that decode outside the cache but
    /// still must not inflate a full-size bitmap (e.g. the hero logo pipeline,
    /// which needs the pixels for its own halo/contrast analysis). Decodes only a
    /// thumbnail whose longest edge is `maxPixelSize`, preserving alpha. Never
    /// upscales. Returns `nil` if the data isn't a decodable image.
    public static func downsample(_ data: Data, maxPixelSize: Int) -> UIImage? {
        downsampledImage(from: data, maxPixelSize: maxPixelSize)
    }
}

extension ArtworkImageCache: NSCacheDelegate {
    /// NSCache is about to drop `obj` (cost-limit or memory-pressure eviction).
    /// Decrement the live accounting by the same cost formula `store` used, so the
    /// diagnostic count/cost track the real resident set. NOTE: this does NOT fire
    /// for `removeAllObjects()` — the memory-warning flush resets the counters
    /// itself via `noteFlushedAll()`.
    public func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) {
        guard let entry = obj as? CachedImageEntry else { return }
        if case .network = entry.key.source {
            decodedIndexLock.withLock {
                decodedNetworkKeys.remove(entry.key)
            }
        }
        Self.noteEvicted(cost: entry.cost)
    }
}
#endif
