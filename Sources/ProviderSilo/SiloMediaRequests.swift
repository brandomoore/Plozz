import CoreModels
import CoreNetworking
import Foundation

extension SiloProvider: MediaRequestProviding {
    public func mediaRequestsAllowed() async throws -> Bool {
        try await requestFeatures().enabled
    }

    public func searchRequestMedia(_ query: String) async throws -> [MediaItem] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        guard try await mediaRequestsAllowed() else { throw AppError.unauthorized }
        struct Page: Decodable { let results: [SiloRequestTitle] }
        let page: Page = try await client.request("/requests/search", query: [.init(name: "q", value: term)])
        var seen = Set<String>()
        return page.results.compactMap { result in
            guard let item = result.discoveryItem, seen.insert(item.id).inserted else { return nil }
            return item
        }
    }

    public func mediaRequestAvailability(for item: MediaItem) async throws -> MediaRequestAvailability {
        let features = try await requestFeatures()
        guard features.enabled else { throw AppError.unauthorized }
        let detail = try await requestDetail(for: item)
        return try detail.coverage(features: features)
    }

    public func submitMediaRequest(
        for item: MediaItem, seasons: [Int]?,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> MediaAvailabilityStatus {
        func checkScope() async throws {
            guard await isCurrent() else { throw CancellationError() }
            try Task.checkCancellation()
        }
        try await checkScope()
        let features = try await requestFeatures()
        try await checkScope()
        guard features.enabled else { throw AppError.unauthorized }
        let detail = try await requestDetail(for: item)
        try await checkScope()
        let body = try detail.createBody(seasons: seasons, features: features)
        let (data, response) = try await client.send(
            "/requests", method: .post, body: JSONEncoder().encode(body), isCurrent: isCurrent
        )
        try await checkScope()
        guard response.statusCode == 201 else { throw AppError.invalidResponse }
        let receipt: SiloRequestReceipt
        do { receipt = try JSONDecoder().decode(SiloRequestReceipt.self, from: data) }
        catch {
            HTTPResponseDiagnostics.recordDecodeFailure(error, data: data, response: response)
            throw AppError.decoding
        }
        return try receipt.confirm(body)
    }

    private func requestFeatures() async throws -> SiloRequestFeatures {
        try await client.request("/requests/status")
    }

    private func requestDetail(for item: MediaItem) async throws -> SiloRequestTitle {
        guard item.kind == .movie || item.kind == .series, let id = item.requestTMDbID,
              !item.id.hasPrefix("seer:") || item.id == "seer:\(item.kind.rawValue):\(id)" || item.id == "seer:\(id)"
        else { throw AppError.invalidResponse }
        let detail: SiloRequestTitle = try await client.request("/requests/detail/\(item.kind.rawValue)/\(id)")
        guard detail.tmdb_id == id, detail.media_type == item.kind.rawValue, !detail.name.isEmpty,
              detail.availability == "available" || detail.availability == "missing",
              let seasons = detail.seasons, item.kind == .series || seasons.isEmpty,
              Set(seasons.map(\.season_number)).count == seasons.count
        else { throw AppError.invalidResponse }
        return detail
    }
}

private struct SiloRequestFeatures: Decodable {
    let state: String
    let requests_enabled: Bool
    let allowed: Bool
    let season_requests_supported: Bool?
    let missing_seasons_requestable: Bool?

    var enabled: Bool { state == "available" && requests_enabled && allowed }
}

private struct SiloRequestState: Decodable {
    let requestable: Bool
    let request_id: String?
    let requested_by_viewer: Bool?
    let reason: String?
    let state: String?
    let status: String?
    let download: Download?

    struct Download: Decodable {
        let phase: String
        let percent: Int?

        var progress: Double? {
            guard phase == "downloading", let percent, (1...99).contains(percent) else { return nil }
            return Double(percent) / 100
        }
    }

    var workflow: MediaAvailabilityStatus? {
        switch state ?? status {
        case "pending": .pending
        case "approved", "processing", "queued", "downloading": .processing
        default: nil
        }
    }

    var refusal: AppError? {
        if request_id != nil || requested_by_viewer == true || state != nil || status != nil || download != nil {
            return .conflict
        }
        switch reason {
        case "already_available", "already_requested": return .conflict
        case "quota_exceeded", "rate_limited": return .rateLimited(retryAfter: nil)
        case nil, "": return requestable ? nil : .unauthorized
        default: return .unauthorized
        }
    }
}

private struct SiloRequestTitle: Decodable {
    let media_type: String
    let tmdb_id: Int
    let title: String
    let year: Int?
    let overview: String?
    let release_date: String?
    let poster_path: String?
    let backdrop_path: String?
    let imdb_id: String?
    let tvdb_id: Int?
    let availability: String
    let request: SiloRequestState
    let seasons: [Season]?

    struct Season: Decodable {
        enum Availability: String, Decodable { case missing, partial, available }
        let season_number: Int
        let episode_count: Int
        let air_date: String?
        let name: String?
        let poster_path: String?
        let availability: Availability
        let requested: Bool
    }

    var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var discoveryItem: MediaItem? {
        guard availability == "missing", tmdb_id > 0, !name.isEmpty,
              let kind = MediaItemKind(rawValue: media_type), kind == .movie || kind == .series,
              request.workflow != nil || request.refusal == nil else { return nil }
        return MediaItem(
            id: "seer:\(kind.rawValue):\(tmdb_id)", title: name, kind: kind, overview: overview,
            productionYear: year, releaseDate: MediaItem.calendarDayReleaseDate(from: release_date),
            posterURL: Self.image(poster_path), backdropURL: Self.image(backdrop_path, size: "w780"),
            heroBackdropURL: Self.image(backdrop_path, size: "w1280"), providerIDs: ["Tmdb": String(tmdb_id)],
            availability: request.workflow ?? .unknown, locallyValidatedPlayableSource: false,
            downloadProgress: request.download?.progress, hasRequestDownloadActivity: request.download != nil
        )
    }

    private static func imagePath(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), path.utf8.count <= 256 else { return nil }
        let parts = path.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, ["jpg", "jpeg", "png", "webp"].contains(parts[1].lowercased()),
              parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else { return nil }
        return path
    }

    private static func image(_ path: String?, size: String = "w500") -> URL? {
        imagePath(path).flatMap { URL(string: "https://image.tmdb.org/t/p/\(size)\($0)") }
    }

    func coverage(features: SiloRequestFeatures) throws -> MediaRequestAvailability {
        let available = availability == "available"
        if !available, request.workflow == nil, let refusal = request.refusal { throw refusal }
        let numbered = (seasons ?? []).filter { $0.season_number > 0 }.sorted { $0.season_number < $1.season_number }
        let canRequest = request.refusal == nil && features.season_requests_supported == true
            && (!available || features.missing_seasons_requestable == true)
        let rows = try numbered.compactMap { season -> MediaSeasonRequestState? in
            let covered = season.availability == .available
            let partial = season.availability == .partial
            let workflow = season.requested && !covered ? request.workflow : nil
            if season.requested && !covered && workflow == nil { throw AppError.conflict }
            // A missing season must not become a picker action while a title-wide
            // request is active or the server cannot request individual seasons.
            if !canRequest && !covered && !partial && workflow == nil { return nil }
            let title = season.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let status: MediaAvailabilityStatus = if covered { .available }
                else if partial && !canRequest { .partiallyAvailable }
                else { workflow ?? .unknown }
            return MediaSeasonRequestState(
                number: season.season_number, title: title.isEmpty ? "Season \(season.season_number)" : title,
                status: status, requestStatus: workflow.map { $0 == .pending ? .pending : .processing },
                isPresentInLibrary: partial || covered, hasConfirmedGaps: partial,
                posterURL: Self.image(season.poster_path),
                episodesToCover: season.episode_count > 0 ? season.episode_count : nil,
                premiereDate: MediaItem.calendarDayReleaseDate(from: season.air_date),
                hasDownloadActivity: workflow != nil && request.download != nil
            )
        }
        let status: MediaAvailabilityStatus = if available {
            numbered.contains { $0.availability != .available } ? .partiallyAvailable : .available
        } else { request.workflow ?? .unknown }
        return MediaRequestAvailability(
            status: status, downloadProgress: request.download?.progress,
            hasDownloadActivity: request.download != nil, seriesPosterURL: Self.image(poster_path), seasons: rows
        )
    }

    struct Create: Encodable {
        let media_type: String
        let tmdb_id: Int
        let title: String
        let year: Int?
        let overview: String?
        let poster_path: String?
        let backdrop_path: String?
        let imdb_id: String?
        let tvdb_id: Int?
        let seasons: [Int]?
    }

    func createBody(seasons selected: [Int]?, features: SiloRequestFeatures) throws -> Create {
        if media_type == "movie" && availability == "available" { throw AppError.conflict }
        if let refusal = request.refusal { throw refusal }
        if media_type == "series" {
            // Omitting seasons silently broadens a request to all aired seasons.
            guard let selected, (1...200).contains(selected.count), Set(selected).count == selected.count,
                  Set(selected).isSubset(of: try coverage(features: features).requestableSeasonNumbers)
            else { throw AppError.conflict }
        } else {
            guard selected == nil else { throw AppError.conflict }
        }
        return Create(
            media_type: media_type, tmdb_id: tmdb_id, title: name, year: year, overview: overview,
            poster_path: Self.imagePath(poster_path), backdrop_path: Self.imagePath(backdrop_path),
            imdb_id: imdb_id, tvdb_id: tvdb_id.flatMap { $0 > 0 ? $0 : nil }, seasons: selected?.sorted()
        )
    }
}

private struct SiloRequestReceipt: Decodable {
    let id: String
    let media_type: String
    let tmdb_id: Int
    let outcome: String
    let state: String
    let seasons: [Int]

    func confirm(_ body: SiloRequestTitle.Create) throws -> MediaAvailabilityStatus {
        guard !id.isEmpty, tmdb_id == body.tmdb_id, media_type == body.media_type, outcome == "active",
              seasons.sorted() == (body.seasons ?? []) else { throw AppError.invalidResponse }
        switch state {
        case "pending": return .pending
        case "approved", "processing": return .processing
        case "partially_available": return .partiallyAvailable
        case "available": return .available
        default: throw AppError.invalidResponse
        }
    }
}
