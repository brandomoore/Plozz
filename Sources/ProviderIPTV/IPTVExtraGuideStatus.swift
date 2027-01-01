import Foundation
import os

public struct IPTVExtraGuideStatus: Sendable, Equatable {
    public let url: URL
    public var loadedAt: Date?
    public var channelCount: Int?
    public var couldNotLoad: Bool

    public init(url: URL, loadedAt: Date? = nil, channelCount: Int? = nil, couldNotLoad: Bool = false) {
        self.url = url
        self.loadedAt = loadedAt
        self.channelCount = channelCount
        self.couldNotLoad = couldNotLoad
    }
}

public final class IPTVExtraGuideStatusStore: Sendable {
    public static let shared = IPTVExtraGuideStatusStore()
    private let values = OSAllocatedUnfairLock<[UUID: [URL: IPTVExtraGuideStatus]]>(initialState: [:])

    public init() {}

    public func statuses(for sourceIdentity: UUID, urls: [URL]) -> [IPTVExtraGuideStatus] {
        let saved = values.withLock { $0[sourceIdentity] ?? [:] }
        return urls.map { saved[$0] ?? IPTVExtraGuideStatus(url: $0) }
    }

    func recordLoaded(_ url: URL, source: UUID, channels: Int?, at date: Date = Date()) {
        update(url, source: source) {
            $0.loadedAt = date
            if let channels { $0.channelCount = channels }
            $0.couldNotLoad = false
        }
    }

    func recordFailure(_ url: URL, source: UUID) {
        update(url, source: source) { $0.couldNotLoad = true }
    }

    public func retain(_ urls: [URL], for sourceIdentity: UUID) {
        values.withLock { all in
            let keep = Set(urls)
            guard var saved = all[sourceIdentity] else { return }
            saved = saved.filter { keep.contains($0.key) }
            all[sourceIdentity] = saved.isEmpty ? nil : saved
        }
    }

    private func update(_ url: URL, source: UUID, _ change: (inout IPTVExtraGuideStatus) -> Void) {
        values.withLock { all in
            var status = all[source]?[url] ?? IPTVExtraGuideStatus(url: url)
            change(&status)
            all[source, default: [:]][url] = status
        }
    }
}
