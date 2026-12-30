import CoreModels
import Foundation
import MetadataKit

#if canImport(UIKit)
import UIKit
#endif

@MainActor
public final class TextlessBackdropStore {
    public static let shared = TextlessBackdropStore()

    enum Outcome: Equatable {
        case available(URL)
        /// Only a confirmed miss permits hiding the logo. A missing entry means the lookup
        /// hasn't answered yet.
        case none

        var backdrop: URL? {
            guard case .available(let url) = self else { return nil }
            return url
        }

        func suppressesLogo(for item: MediaItem) -> Bool {
            self == .none && ContentClassifier.isAnime(item)
        }
    }

    private var outcomes: [String: Outcome] = [:]
    private struct Running {
        let id: UUID
        let task: Task<Void, Never>
        var consumers: Set<UUID>
    }
    private var running: [String: Running] = [:]
    private let store: TextlessBackdropIndex
    private let resolveArtwork: (@Sendable (MediaItem) async -> URL?)?
    private var didSeed = false
    private var waiters: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]

    public init(
        store: TextlessBackdropIndex? = nil,
        resolveArtwork: (@Sendable (MediaItem) async -> URL?)? = nil
    ) {
        self.store = store ?? .sharedIndex
        self.resolveArtwork = resolveArtwork
    }

    private func seedIfNeeded() {
        guard !didSeed else { return }
        didSeed = true
        outcomes = store.load()
    }

    public func backdrop(for item: MediaItem) -> URL? {
        outcome(forKey: Self.key(for: item))?.backdrop
    }

    func outcome(forKey key: String) -> Outcome? {
        seedIfNeeded()
        return outcomes[key]
    }

    func suppressesLogo(for item: MediaItem) -> Bool {
        outcome(forKey: Self.key(for: item))?.suppressesLogo(for: item) == true
    }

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
        if let waiting = waiters.removeValue(forKey: key) {
            waiting.values.forEach { $0.resume() }
        }
    }

    func hasAnswer(for item: MediaItem) -> Bool {
        outcome(forKey: Self.key(for: item)) != nil
    }

    func answerSettled(for item: MediaItem) async {
        await answerSettled(forKey: Self.key(for: item))
    }

    func answerSettled(forKey key: String) async {
        seedIfNeeded()
        guard outcomes[key] == nil else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // The lookup can finish before the continuation registers, leaving
                // a late waiter suspended forever unless it checks again.
                guard outcomes[key] == nil else { return continuation.resume() }
                waiters[key, default: [:]][id] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stopWaiting(id, for: key) }
        }
    }

    private func stopWaiting(_ id: UUID, for key: String) {
        waiters[key]?.removeValue(forKey: id)?.resume()
    }

    func recordForTesting(_ outcome: Outcome, for item: MediaItem) {
        record(outcome, for: Self.key(for: item))
    }

    static func key(for item: MediaItem) -> String {
        let subject = seriesItem(for: item)
        let policy = MetadataProviderSettingsStore().load().artworkPolicyIdentity
        return "series-art-v3|\(policy)|\(subject.stablePresentationID)|\(MetadataQuery(subject).cacheKey(for: .hero))"
    }

    private static func seriesItem(for item: MediaItem) -> MediaItem {
        item.kind == .episode ? PosterCardView.seriesArtworkItem(for: item) : item
    }
}
