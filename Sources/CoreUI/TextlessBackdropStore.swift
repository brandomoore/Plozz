import CoreModels
import Foundation
import MetadataKit

#if canImport(UIKit)
import UIKit
#endif

/// Clean, textless wide art for the cards that draw a logo over their picture.
///
/// A Continue Watching card lays the show's wordmark over the show's backdrop, so
/// a backdrop that already has the title burned into it prints the name twice.
/// The server's own art is the usual culprit — anime scraped from AniDB/Shoko is
/// promotional key art built around the title — and nothing in the metadata says
/// so. Whether a picture has words in it is a fact about the pixels, and two
/// attempts to infer it from genres and provider ids were wrong in both
/// directions at once.
///
/// So don't infer it: *ask for art that is textless by construction.* The
/// metadata router already ranks TMDb's language-neutral backdrops (TMDb's
/// convention for "no lettering") ahead of English ahead of anything, and
/// already memoizes what it resolves in the persistent ``MetadataDiskCache``.
/// The only reason the card never saw that art is that the router sits at the
/// *end* of its candidate list, reached only when the server has nothing — and
/// the server always has something.
///
/// This store moves that resolution ahead of the card instead of behind it.
///
/// ### Why it publishes so late
///
/// The card reads this store synchronously while building its candidate list, so
/// an answer that lands mid-life changes the list and re-runs the image load.
/// That is only acceptable while nothing is on screen. So an entry is published
/// **after the picture has been fetched and decoded**, never merely resolved:
/// by the time a card can see a URL here, `ArtworkImageCache` can satisfy it
/// synchronously, and the switch costs no placeholder frame. Publishing on
/// resolution instead would trade a doubled title for a visible flash, which is
/// the worse of the two.
///
/// Combined with the card pinning its choice once it has painted (see
/// `FallbackAsyncImage`'s `pinIdentity`), the guarantee is: a card either shows
/// textless art from its very first frame, or shows the server's art and keeps
/// it. It never changes under the viewer.
@MainActor
public final class TextlessBackdropStore {
    public static let shared = TextlessBackdropStore()

    /// What the router had to say about a show's clean wide art.
    enum Outcome: Equatable {
        /// A textless backdrop, already fetched and decoded.
        case available(URL)
        /// The router looked and there is none. This is the *conclusive* answer,
        /// distinct from having no entry at all, and it is the only thing that
        /// licenses suppressing a logo.
        case none

        var backdrop: URL? {
            guard case .available(let url) = self else { return nil }
            return url
        }

        func suppressesLogo(for item: MediaItem) -> Bool {
            self == .none && ContentClassifier.isAnime(item)
        }
    }

    /// Series key → what we know. Absent means "not answered yet", which is not
    /// the same as ``Outcome/none`` and must never be treated as it.
    private var outcomes: [String: Outcome] = [:]
    private struct Running {
        let id: UUID
        let task: Task<Void, Never>
        var consumers: Set<UUID>
    }
    private var running: [String: Running] = [:]
    /// Where last session's answers are kept, so this session starts knowing them.
    private let store: TextlessBackdropIndex
    private let resolveArtwork: (@Sendable (MediaItem) async -> URL?)?
    /// Whether ``outcomes`` has been seeded from disk yet. Deferred to first use
    /// rather than done in `init` so constructing the shared instance costs
    /// nothing, and the read lands with the first card that actually needs it.
    private var didSeed = false
    /// Cards currently waiting to hear about a show, by show key.
    private var waiters: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]

    public init(
        store: TextlessBackdropIndex? = nil,
        resolveArtwork: (@Sendable (MediaItem) async -> URL?)? = nil
    ) {
        self.store = store ?? .sharedIndex
        self.resolveArtwork = resolveArtwork
    }

    /// Reads last session's answers in, once.
    ///
    /// Every public entry point calls this, because the whole value of the file is
    /// that it is present on the *first frame*: the row's first screenful renders
    /// before any async work can finish, and a card that guesses wrong there stays
    /// wrong until it happens to be rebuilt.
    private func seedIfNeeded() {
        guard !didSeed else { return }
        didSeed = true
        outcomes = store.load()
    }

    /// The textless backdrop for `item`'s show, or `nil` if none is known *yet*.
    ///
    /// Synchronous and side-effect free so it can be read from a view body. A
    /// `nil` here is not "there is none" — it is "not in time", which the caller
    /// must treat as final for that card rather than waiting.
    public func backdrop(for item: MediaItem) -> URL? {
        outcome(forKey: Self.key(for: item))?.backdrop
    }

    func outcome(forKey key: String) -> Outcome? {
        seedIfNeeded()
        return outcomes[key]
    }

    /// Whether this card should leave its logo off because the picture it is about
    /// to draw almost certainly has the title in it already.
    ///
    /// Two conditions, and both are required:
    ///
    /// 1. The router **conclusively** found no textless backdrop. Not "hasn't
    ///    answered" — actually looked and came back empty. When a source that
    ///    labels its own textless art has none, the art we are left with is the
    ///    server's promotional key art, which is where burned-in titles live.
    /// 2. The item is anime.
    ///
    /// Condition 2 on its own was tried and reverted: it took Arcane's logo away
    /// along with every other anime's. What makes it safe here is that it is
    /// second. Arcane fails condition 1 — TMDb has clean art for it — so it never
    /// reaches the anime test at all, and neither does any other show with a
    /// textless backdrop to its name. And because condition 1 comes first, no
    /// live-action show is affected whatever its artwork situation, so the mass
    /// logo loss cannot recur. What is left is the narrow case the row actually
    /// has: niche anime, no clean art anywhere, title baked into the only picture
    /// there is.
    ///
    /// ### Answered from the outcome, never memoized
    ///
    /// Body runs constantly on tvOS, so this is read very often, and the obvious
    /// instinct is to memoize the first answer to stop it flipping under the
    /// viewer. That was tried and removed: an outcome only ever moves from unknown
    /// to conclusive and never back, so this is monotonic and cannot oscillate —
    /// the memo protected against nothing. What it *did* do was freeze a
    /// first-encounter guess, so a show seen for the first time kept its doubled
    /// title for the whole session no matter what the router later found.
    func suppressesLogo(for item: MediaItem) -> Bool {
        outcome(forKey: Self.key(for: item))?.suppressesLogo(for: item) == true
    }

    /// Resolves and warms `item`'s textless backdrop, once per show per session.
    ///
    /// Called from the row's existing forward-window prefetch, so the work is
    /// already done by the time the card is reached. The first-ever launch is the
    /// only one that pays a network cost: the router memoizes the URL to disk —
    /// *and memoizes the misses too* — and this store keeps its own copy of the
    /// answer, which is what makes it available on the first frame rather than
    /// merely fast.
    public func warm(for item: MediaItem, variant: ArtworkImageVariant) {
        Task { await prepare(for: item, variant: variant) }
    }

    public func prepare(
        for item: MediaItem, variant: ArtworkImageVariant, background: Bool = false
    ) async {
        #if canImport(UIKit)
        seedIfNeeded()
        let key = Self.key(for: item)
        guard !Task.isCancelled else { return }
        if case .available(let known) = outcomes[key] {
            _ = await ArtworkImageCache.shared.image(for: known, variant: variant, background: true)
            return
        }
        if outcomes[key] == Outcome.none { return }
        let consumer = UUID()
        let work: Running
        if var existing = running[key], !existing.task.isCancelled {
            existing.consumers.insert(consumer)
            running[key] = existing
            work = existing
        } else {
            let task = Task(priority: background ? .background : .userInitiated) { [weak self] in
                guard let self else { return }
                await self.resolve(for: item, key: key, variant: variant, background: background)
            }
            work = Running(id: UUID(), task: task, consumers: [consumer])
            running[key] = work
        }
        await withTaskCancellationHandler {
            await work.task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelConsumer(consumer, key: key, id: work.id)
            }
        }
        if running[key]?.id == work.id {
            running[key] = nil
        }
        // A coalesced request may have prepared a different card size.
        if !Task.isCancelled, case .available(let url) = outcomes[key] {
            _ = await ArtworkImageCache.shared.image(for: url, variant: variant, background: true)
        }
        #endif
    }

    private func cancelConsumer(_ consumer: UUID, key: String, id: UUID) {
        guard running[key]?.id == id else { return }
        running[key]?.consumers.remove(consumer)
        if running[key]?.consumers.isEmpty == true {
            running[key]?.task.cancel()
        }
    }

    func preparationConsumerCount(for item: MediaItem) -> Int {
        running[Self.key(for: item)]?.consumers.count ?? 0
    }

    private func resolve(
        for item: MediaItem, key: String, variant: ArtworkImageVariant, background: Bool
    ) async {
        #if canImport(UIKit)
        let seriesItem = Self.seriesItem(for: item)
        let resolveArtwork = resolveArtwork
        let url = await ArtworkSession.resolveArtwork(background: background) { () -> URL? in
            if Task.isCancelled { return nil }
            if let resolveArtwork { return await resolveArtwork(seriesItem) }
            return await ArtworkRouter.shared.artworkURL(.hero, for: seriesItem)
        }
        // Cancellation is not evidence of missing artwork.
        guard !Task.isCancelled, key == Self.key(for: item) else { return }
        guard let url else { record(.none, for: key); return }
        guard await ArtworkImageCache.shared.image(
            for: url, variant: variant, background: true
        ) != nil else { return }
        guard !Task.isCancelled, key == Self.key(for: item) else { return }
        record(.available(url), for: key)
        #endif
    }

    private func record(_ outcome: Outcome, for key: String) {
        outcomes[key] = outcome
        store.save(outcome, for: key)
        // Wake anything waiting on this show. Without this the answer lands in a
        // dictionary no view is watching, and the card goes on drawing what it
        // decided before the answer existed — which is why a newly seen show
        // stayed wrong until scrolling happened to rebuild it.
        if let waiting = waiters.removeValue(forKey: key) {
            waiting.values.forEach { $0.resume() }
        }
    }

    /// Whether this show's answer is known *now*, synchronously.
    ///
    /// Lets a card avoid painting art it may be about to replace. On any launch
    /// after the first this is true on the very first frame, because the answers
    /// are read back from disk synchronously — so the common path pays nothing.
    func hasAnswer(for item: MediaItem) -> Bool {
        outcome(forKey: Self.key(for: item)) != nil
    }

    /// Suspends until this show's answer is known, returning immediately if it
    /// already is.
    ///
    /// Deliberately per-show rather than making the whole store observable: an
    /// answer concerns exactly one card, and publishing a store-wide change would
    /// re-render every card in the row for each of the twenty-odd shows that
    /// resolve on a cold launch.
    func answerSettled(for item: MediaItem) async {
        await answerSettled(forKey: Self.key(for: item))
    }

    func answerSettled(forKey key: String) async {
        seedIfNeeded()
        guard outcomes[key] == nil else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Re-checked inside the continuation: the answer can land between
                // the guard above and this line, and a waiter registered after the
                // wake-up would never be resumed.
                guard outcomes[key] == nil else { return continuation.resume() }
                waiters[key, default: [:]][id] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stopWaiting(id, for: key) }
        }
    }

    /// Resumes and drops a cancelled waiter. A continuation that is never resumed
    /// leaks its task, so cancellation has to resume it rather than just forget it.
    private func stopWaiting(_ id: UUID, for key: String) {
        waiters[key]?.removeValue(forKey: id)?.resume()
    }

    /// Seeds an outcome without going near the network, so the decision table
    /// above can be exercised directly.
    func recordForTesting(_ outcome: Outcome, for item: MediaItem) {
        record(outcome, for: Self.key(for: item))
    }

    /// Continue Watching is one card per *show*, so an episode's art is keyed by
    /// its series — otherwise every episode of the same show resolves separately
    /// and the row asks the router once per card instead of once per show.
    /// Qualify the account and lookup identity so an old child-ID miss cannot
    /// suppress a logo after the series metadata is corrected.
    static func key(for item: MediaItem) -> String {
        let subject = seriesItem(for: item)
        let policy = MetadataProviderSettingsStore().load().artworkPolicyIdentity
        return "series-art-v3|\(policy)|\(subject.stablePresentationID)|\(MetadataQuery(subject).cacheKey(for: .hero))"
    }

    private static func seriesItem(for item: MediaItem) -> MediaItem {
        item.kind == .episode ? PosterCardView.seriesArtworkItem(for: item) : item
    }
}
