import CoreModels
import CoreNetworking
import Foundation
import os

extension IPTVMatchQuery {
    var storageKey: String {
        [title, nativeTitle ?? "", year.map(String.init) ?? ""].joined(separator: "\u{1F}")
    }
}

extension IPTVClient {
    static let titleMatchRetryInterval: TimeInterval = 30 * 86_400
    static let titleMatchPassInterval: TimeInterval = 6 * 3_600
    static let titleMatchPassLimit = 1_000

    func startTitleMatching(_ matcher: any CatalogTitleMatching, pause: Duration = .milliseconds(120)) {
        guard titleMatching == nil, credential.mode == .xtream else { return }
        if let started = titleMatchingStartedAt, Date().timeIntervalSince(started) < Self.titleMatchPassInterval { return }
        titleMatchingStartedAt = Date()
        titleMatching = Task(priority: .background) { [weak self] in
            do {
                try await self?.matchTitles(matcher, pause: pause)
            } catch is CancellationError {
            } catch {
                PlozzLog.networking.error("IPTV title matching stopped: \(String(describing: type(of: error)))")
            }
            await self?.finishTitleMatching()
        }
    }

    func waitForTitleMatching() async { await titleMatching?.value }

    private func finishTitleMatching() {
        if titleMatching?.isCancelled == true { titleMatchingStartedAt = nil }
        titleMatching = nil
    }

    func matchTitles(
        _ matcher: any CatalogTitleMatching, pause: Duration = .zero, pageSize: Int = 2_000,
        now: @Sendable () -> Date = Date.init
    ) async throws {
        for library in ["movies", "series"] { try await ensureCatalog(library) }
        let saved = try catalog.titleMatches()
        var pending: [String: (query: IPTVMatchQuery, isSeries: Bool, ids: [String])] = [:]
        var order: [String] = []
        var after = ""
        while true {
            try Task.checkCancellation()
            let page = try catalog.records(
                where: "kind IN ('movie','series') AND +live = 0 AND id > ?", values: [after], order: "id",
                limit: pageSize
            )
            after = page.last?.item.id ?? after
            for record in page {
                let item = record.item
                guard ["tmdb", "tvdb", "imdb"].allSatisfy({ item.providerIDs[$0]?.isEmpty != false }),
                      let name = record.listingName, let query = IPTVTitleParser.matchQuery(
                        name, wordPrefixIsCode: IPTVTitleParser.wordPrefix(name).map { !item.title.hasPrefix($0) } ?? true
                      ) else { continue }
                let key = "\(item.kind == .series ? "tv" : "movie")\u{1F}\(query.storageKey)"
                if let previous = saved[item.id], previous.query == key,
                   previous.tmdb != nil || now().timeIntervalSince(previous.checked) < Self.titleMatchRetryInterval {
                    continue
                }
                if pending[key] == nil {
                    guard order.count < Self.titleMatchPassLimit else { continue }
                    pending[key] = (query, item.kind == .series, [])
                    order.append(key)
                }
                pending[key]?.ids.append(item.id)
            }
            if page.count < pageSize { break }
            await Task.yield()
        }
        var matched = 0
        for key in order {
            try Task.checkCancellation()
            guard let entry = pending[key] else { continue }
            let answer = await matcher.match(CatalogTitleQuery(
                title: entry.query.title, alternateTitle: entry.query.nativeTitle,
                year: entry.query.year, isSeries: entry.isSeries
            ))
            try Task.checkCancellation()
            let tmdb: String?
            switch answer {
            case .matched(let id): tmdb = id; matched += 1
            case .notFound: tmdb = nil
            case .unavailable:
                PlozzLog.networking.info("IPTV title matching paused: TMDB unavailable")
                return
            }
            let checked = now()
            for id in entry.ids { try catalog.storeTitleMatch(id: id, query: key, tmdb: tmdb, checked: checked) }
            try Task.checkCancellation()
            if pause > .zero { try await LiveTVTimer.sleep(for: pause) }
        }
        PlozzLog.networking.info("IPTV title matching searched=\(order.count) matched=\(matched)")
    }

    nonisolated func matchedTMDBIDs(for items: [MediaItem]) async throws -> [String: String] {
        try catalogReader.matchedTMDBIDsOffActor(for: items)
    }
}
