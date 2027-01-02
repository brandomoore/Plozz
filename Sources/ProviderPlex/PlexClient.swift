import Foundation
import Synchronization
import CoreModels
import CoreNetworking

public enum PlexOfflineTranscodeURLBuilder {
    private static let hlsEndpoint =
        "/video/:/transcode/universal/start.m3u8"
    private static let progressiveEndpoint =
        "/video/:/transcode/universal/start.mp4"

    public static func makeURL(
        from hlsURL: URL,
        maximumVideoBitrateBps: Int,
        maximumHeight: Int,
        audioStreamID: Int?,
        textSubtitleStreamID: Int?,
        includesTextSubtitle: Bool,
        includesAllAudioTracks: Bool = false
    ) -> URL? {
        guard var components = URLComponents(
            url: hlsURL,
            resolvingAgainstBaseURL: false
        ) else {
            return nil
        }
        guard components.path.hasSuffix(hlsEndpoint) else { return nil }
        components.path = String(
            components.path.dropLast(hlsEndpoint.count)
        ) + progressiveEndpoint

        var items = components.queryItems ?? []
        func setQueryItem(_ name: String, _ value: String) {
            items.removeAll {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }
            items.append(URLQueryItem(name: name, value: value))
        }
        let sessionID = items.first {
            $0.name.caseInsensitiveCompare("session") == .orderedSame
        }?.value.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString

        let approximateWidth = Int(
            (Double(maximumHeight) * 16.0 / 9.0).rounded()
        )
        let maximumWidth = approximateWidth.isMultiple(of: 2)
            ? approximateWidth
            : approximateWidth + 1
        setQueryItem(
            "maxVideoBitrate",
            String(maximumVideoBitrateBps / 1_000)
        )
        setQueryItem(
            "videoResolution",
            "\(maximumWidth)x\(maximumHeight)"
        )
        setQueryItem("session", sessionID)
        setQueryItem("transcodeSessionId", sessionID)
        setQueryItem("X-Plex-Session-Identifier", sessionID)
        setQueryItem("hasMDE", "1")
        setQueryItem("protocol", "http")
        setQueryItem("context", "static")
        setQueryItem("offlineTranscode", "1")
        setQueryItem("directPlay", "0")
        setQueryItem("directStream", "1")
        setQueryItem("directStreamAudio", "1")
        setQueryItem(
            "videoBitrate",
            String(maximumVideoBitrateBps / 1_000)
        )
        setQueryItem("transcodeType", "video")
        setQueryItem("videoQuality", "100")
        setQueryItem("offset", "0")
        setQueryItem("fastSeek", "1")
        setQueryItem("copyts", "1")
        setQueryItem("X-Plex-Client-Profile-Name", "Generic")
        setQueryItem(
            "X-Plex-Client-Profile-Extra",
            clientProfile(context: "static", includesAllAudioTracks: includesAllAudioTracks)
        )
        if includesAllAudioTracks {
            items.removeAll {
                $0.name.caseInsensitiveCompare("audioStreamID") == .orderedSame
            }
        } else if let audioStreamID {
            setQueryItem("audioStreamID", String(audioStreamID))
        }
        if includesTextSubtitle, let textSubtitleStreamID {
            setQueryItem("subtitleStreamID", String(textSubtitleStreamID))
            setQueryItem("subtitles", "auto")
        } else if !includesTextSubtitle {
            items.removeAll {
                $0.name.caseInsensitiveCompare("subtitleStreamID")
                    == .orderedSame
            }
            setQueryItem("subtitles", "none")
        }
        components.queryItems = items
        return components.url
    }

    public static func downloadQueueProfile(includesAllAudioTracks: Bool) -> String {
        clientProfile(context: "all", includesAllAudioTracks: includesAllAudioTracks)
    }

    private static func clientProfile(context: String, includesAllAudioTracks: Bool) -> String {
        let target = "add-transcode-target(type=videoProfile&context=\(context)&protocol=http&container=mp4&videoCodec=h264&audioCodec=aac&subtitleCodec=mov_text&replace=true)"
        return includesAllAudioTracks
            ? target + "+add-settings(DirectPlayStreamSelection=true)"
            : target
    }

    public static func makeDownloadQueueURL(from progressiveURL: URL) -> URL? {
        guard var components = URLComponents(
            url: progressiveURL,
            resolvingAgainstBaseURL: false
        ), components.path.hasSuffix(progressiveEndpoint) else {
            return nil
        }
        components.path = String(
            components.path.dropLast(progressiveEndpoint.count)
        ) + "/downloadQueue"
        let excludedNames = [
            "x-plex-session-identifier",
            "x-plex-client-profile-name",
            "x-plex-client-profile-extra"
        ]
        components.queryItems = components.queryItems?.filter {
            $0.name.lowercased().hasPrefix("x-plex-")
                && !excludedNames.contains($0.name.lowercased())
        }
        return components.url
    }
}

public struct PlexClient: Sendable {
    struct ResumeFeedPagingFailure: Error {
        let underlying: Error
    }

    private final class Routing: Sendable {
        let resolver: Mutex<PlexConnectionResolver>
        let personalVideoSections = Mutex<[String: Bool]?>(nil)
        let remotePlayback = Mutex<RemotePlayback?>(nil)
        init(_ resolver: PlexConnectionResolver) { self.resolver = Mutex(resolver) }
    }
    private let routing: Routing
    private var resolver: PlexConnectionResolver { routing.resolver.withLock { $0 } }
    private let deviceProfile: PlexDeviceProfile
    private let token: String
    private let serverID: String?
    private let cloudTokenResolver: (@Sendable () async throws -> String?)?
    /// Plex Discover requires the viewer's account token. A Plex Home user's server-specific
    /// token can authorize playback but fails on Discover.
    private var discoverToken: String?

    private var plexTVToken: String { discoverToken ?? token }
    private var plexTVHeaders: [String: String] { deviceProfile.headers(token: plexTVToken) }
    private let http: HTTPClient
    private let interactiveHTTP: HTTPClient
    private let capabilities: MediaCapabilities
    private let hybridEngineEnabled: Bool

    public var baseURL: URL { resolver.current }

    func resolvedBaseURL() async -> URL {
        while true {
            let snapshot = resolver
            let url = await snapshot.resolved()
            if resolver === snapshot { return url }
        }
    }

    func updateConnectionResolver(_ makeReplacement: ([URL]) -> PlexConnectionResolver) {
        routing.resolver.withLock { current in
            let discovered = current.retire()
            current = makeReplacement(discovered)
        }
    }

    var knownBaseURLs: [URL] { resolver.knownBaseURLs }

    public var hasConfirmedReachableConnection: Bool { resolver.hasConfirmedReachableConnection }

    public var confirmedBaseURL: URL? { resolver.confirmedBaseURL }

    public init(
        baseURL: URL,
        deviceProfile: PlexDeviceProfile,
        token: String,
        serverID: String? = nil,
        cloudTokenResolver: (@Sendable () async throws -> String?)? = nil,
        discoverToken: String? = nil,
        http: HTTPClient = URLSessionHTTPClient(),
        interactiveHTTP: HTTPClient? = nil,
        capabilities: MediaCapabilities = .detected(),
        hybridEngineEnabled: Bool = false
    ) {
        self.init(
            resolver: PlexConnectionResolver(candidates: [baseURL], deviceProfile: deviceProfile, token: token),
            deviceProfile: deviceProfile,
            token: token,
            serverID: serverID,
            cloudTokenResolver: cloudTokenResolver,
            discoverToken: discoverToken,
            http: http,
            interactiveHTTP: interactiveHTTP,
            capabilities: capabilities,
            hybridEngineEnabled: hybridEngineEnabled
        )
    }

    public func withDiscoverToken(_ discoverToken: String?) -> PlexClient {
        var copy = self
        copy.discoverToken = discoverToken
        return copy
    }

    /// A shared server's grant works on that server but plex.tv rejects it.
    func resolvingAccountToken() async throws -> PlexClient {
        guard discoverToken == nil, let accountToken = try await cloudTokenResolver?() else { return self }
        return withDiscoverToken(accountToken)
    }

    public init(
        resolver: PlexConnectionResolver,
        deviceProfile: PlexDeviceProfile,
        token: String,
        serverID: String? = nil,
        cloudTokenResolver: (@Sendable () async throws -> String?)? = nil,
        discoverToken: String? = nil,
        http: HTTPClient = URLSessionHTTPClient(),
        interactiveHTTP: HTTPClient? = nil,
        capabilities: MediaCapabilities = .detected(),
        hybridEngineEnabled: Bool = false
    ) {
        self.routing = Routing(resolver)
        self.deviceProfile = deviceProfile
        self.token = token
        self.serverID = serverID
        self.cloudTokenResolver = cloudTokenResolver
        self.discoverToken = discoverToken
        self.http = http
        self.interactiveHTTP = interactiveHTTP ?? http
        self.capabilities = capabilities
        self.hybridEngineEnabled = hybridEngineEnabled
    }

    private var headers: [String: String] { deviceProfile.headers(token: token) }

    // MARK: Request plumbing

    private func send(
        _ endpoint: Endpoint,
        using client: HTTPClient? = nil,
        preservingStatus: Bool = false,
        watchWrite: Bool = false
    ) async throws -> (Data, HTTPURLResponse) {
        var endpoint = endpoint
        endpoint.redirectPolicy = .sameOrigin
        let client = client ?? http
        let base = await resolvedBaseURL()
        try Task.checkCancellation()
        if watchWrite { try await WatchMutationDeliveryAuthorization.check() }
        do {
            if preservingStatus { return try await client.sendRaw(endpoint, baseURL: base) }
            return try await client.send(endpoint, baseURL: base)
        } catch AppError.serverUnreachable where endpoint.allowsAutomaticAddressRetry {
            resolver.reportFailure(base)
            let retry = await resolvedBaseURL()
            try Task.checkCancellation()
            guard retry != base else { throw AppError.serverUnreachable }
            if watchWrite { try await WatchMutationDeliveryAuthorization.check() }
            if preservingStatus { return try await client.sendRaw(endpoint, baseURL: retry) }
            return try await client.send(endpoint, baseURL: retry)
        }
    }

    func liveTVGet(path: String, query: [URLQueryItem] = []) async throws -> Data {
        var liveHeaders = headers
        liveHeaders["Cache-Control"] = "no-store"
        let (data, response) = try await send(
            Endpoint(
                path: path, queryItems: query, headers: liveHeaders,
                redirectPolicy: .sameOrigin
            ),
            preservingStatus: true
        )
        switch response.statusCode {
        case 200..<300: return data
        case 401: throw AppError.unauthorized
        case 402: throw ServerLiveTVError.subscriptionRequired
        case 403: throw ServerLiveTVError.permissionDenied
        case 404: throw AppError.notFound
        case 429: throw AppError.rateLimited(
            retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        )
        default: throw AppError.invalidResponse
        }
    }

    var liveTVPlaybackIdentityQuery: [URLQueryItem] {
        deviceProfile.headers().filter { $0.key.hasPrefix("X-Plex-") }
            .sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
    }

    /// A lost tune response can leave a tuner allocated, so retrying on another connection can
    /// allocate a second one.
    func liveTVSessionRequest(
        path: String, method: HTTPMethod = .get,
        query: [URLQueryItem] = [], playbackID: String,
        diagnostic: PlaybackFailureAttempt? = nil
    ) async throws -> Data {
        guard UUID(uuidString: playbackID) != nil,
              query.allSatisfy({
                  !["session", "transcodesessionid", "x-plex-session-identifier"].contains($0.name.lowercased())
                      || $0.value == playbackID
              }) else {
            throw AppError.invalidResponse
        }
        if path == "/video/:/transcode/universal/stop",
           !query.contains(where: { $0.name == "session" && $0.value == playbackID }) {
            throw AppError.invalidResponse
        }
        var liveHeaders = headers
        liveHeaders["Cache-Control"] = "no-store"
        liveHeaders["X-Plex-Session-Identifier"] = playbackID
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.sendRaw(
                Endpoint(
                    method: method, path: path, queryItems: query, headers: liveHeaders,
                    redirectPolicy: .sameOrigin, allowsRequestCoalescing: false
                ),
                baseURL: await resolvedBaseURL()
            )
        } catch {
            let nsError = error as NSError
            if !(error is CancellationError), error as? AppError != .cancelled,
               !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                diagnostic?.fail(stage: .load, reason: .network,
                                 domain: .init(nsError.domain), code: nsError.code)
            }
            throw error
        }
        if !(200..<300).contains(response.statusCode) {
            let reason: IPTVSetupDiagnostic.Failure.Reason = switch response.statusCode {
            case 401: .authentication
            case 402, 403: .accessDenied
            case 404: .notFound
            case 429: .rateLimited
            default: .other
            }
            diagnostic?.fail(stage: .response, reason: reason, httpStatus: response.statusCode,
                             format: .init(mimeType: response.mimeType))
        }
        switch response.statusCode {
        case 200..<300: return data
        case 401: throw AppError.unauthorized
        case 402: throw ServerLiveTVError.subscriptionRequired
        case 403: throw ServerLiveTVError.permissionDenied
        case 404: throw AppError.notFound
        case 409, 423, 503: throw ServerLiveTVError.tunerUnavailable
        case 429: throw AppError.rateLimited(
            retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        )
        case 500 where path.hasSuffix("/tune"): throw ServerLiveTVError.tunerUnavailable
        case 502, 504: throw AppError.serverUnreachable
        default: throw AppError.invalidResponse
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ endpoint: Endpoint, using client: HTTPClient? = nil) async throws -> T {
        let (data, response) = try await send(endpoint, using: client)
        do {
            return try JSONDecoder.plozz.decode(T.self, from: data)
        } catch {
            HTTPResponseDiagnostics.recordDecodeFailure(error, data: data, response: response)
            PlozzLog.networking.error("Decoding \(String(describing: T.self)) failed")
            throw AppError.decoding
        }
    }

    /// Some Plex servers return HTTP 500 for includeElements=Stream. Keep the flag out of the
    /// shared query so a retry can omit it.
    private func decodeStreamEnriched(
        _ type: PlexMediaContainerResponse.Type,
        path: String,
        query: [URLQueryItem]
    ) async throws -> PlexMediaContainerResponse {
        let streamParameter = "includeElements"
        let enriched = Endpoint(
            path: path,
            queryItems: query + [URLQueryItem(name: streamParameter, value: "Stream")],
            headers: headers,
            allowsRequestCoalescing: true
        )
        let response: PlexMediaContainerResponse
        do {
            response = try await decode(type, enriched)
        } catch AppError.invalidResponse {
            PlozzLog.networking.error("Plex rejected \(streamParameter)=Stream on \(path); retrying lean")
            let lean = Endpoint(path: path, queryItems: query, headers: headers, allowsRequestCoalescing: true)
            response = try await decode(type, lean)
        }
        try await prepareVideoSections(for: response.MediaContainer)
        return response
    }

    // MARK: Browsing

    func isPersonalVideoSection(_ id: String?) -> Bool? {
        id.flatMap { id in routing.personalVideoSections.withLock { $0?[id] } }
    }

    private func prepareVideoSections(for container: PlexMediaContainer) async throws {
        guard routing.personalVideoSections.withLock({ $0 == nil }) else { return }
        func needsSection(_ item: PlexMetadata) -> Bool {
            item.type == "movie" && (item.guid == nil || item.guid?.hasPrefix("local://") == true)
                && item.Guid?.isEmpty != false && (item.thumb?.isEmpty == false || item.Image?.isEmpty == false)
        }
        guard container.Metadata?.contains(where: needsSection) == true
                || container.Hub?.contains(where: { $0.Metadata?.contains(where: needsSection) == true }) == true
        else { return }
        do {
            _ = try await sections()
        } catch AppError.notFound, AppError.invalidResponse, AppError.decoding, AppError.serverUnreachable {
            try Task.checkCancellation()
            PlozzLog.networking.error("Plex video section metadata unavailable; keeping the listing's own artwork metadata")
        }
    }

    func sections() async throws -> [PlexDirectory] {
        let endpoint = Endpoint(path: "/library/sections", headers: headers, allowsRequestCoalescing: true)
        do {
            let sections = try await decode(PlexMediaContainerResponse.self, endpoint)
                .MediaContainer.Directory ?? []
            var known = [String: Bool]()
            for section in sections {
                if let id = section.key { known[id] = section.usesPersonalVideoAgent }
            }
            routing.personalVideoSections.withLock { $0 = known }
            return sections
        } catch AppError.unauthorized {
            guard let serverID else { throw AppError.unauthorized }
            let auth = PlexAuthClient(deviceProfile: deviceProfile, http: http)
            let cloudToken = try await cloudTokenResolver?() ?? plexTVToken
            try Task.checkCancellation()
            let grant = try await auth.serverAccessToken(forServerID: serverID, authToken: cloudToken)
            try Task.checkCancellation()
            let currentCloudToken = try await cloudTokenResolver?() ?? plexTVToken
            guard currentCloudToken == cloudToken else { throw CancellationError() }
            guard grant == nil else { throw AppError.unauthorized }
            PlozzLog.auth.info("Plex cloud confirmed no server libraries are shared with the signed-in user")
            routing.personalVideoSections.withLock { $0 = [:] }
            return []
        }
    }

    func onDeck(limit: Int) async throws -> [PlexMetadata] {
        try await HTTPResponseDiagnostics.$route.withValue(.onDeck) {
            if limit == Int.max {
                return try await exhaustiveResumeFeed(
                    path: "/library/onDeck",
                    acceptsNestedHubs: false,
                    streamEnriched: true
                )
            }
            return try await decodeStreamEnriched(
                PlexMediaContainerResponse.self,
                path: "/library/onDeck",
                query: containerQuery(start: 0, size: limit)
            ).MediaContainer.Metadata ?? []
        }
    }

    func specialSeasons(start: Int, limit: Int) async throws -> ([SeriesSpecialsIndex.Season], Int) {
        let endpoint = Endpoint(
            path: "/library/all",
            queryItems: containerQuery(start: start, size: limit) + [
                .init(name: "type", value: "3"), .init(name: "season.index", value: "0")
            ], headers: headers, allowsRequestCoalescing: true
        )
        let page = try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer
        guard let total = page.totalSize, page.offset == nil || page.offset == start else { throw AppError.invalidResponse }
        return (try (page.Metadata ?? []).map { season in
            guard season.type == "season", season.index == 0,
                  let id = season.ratingKey, PlexMetadata.isLibraryKey(id),
                  let parent = season.parentRatingKey, PlexMetadata.isLibraryKey(parent) else { throw AppError.invalidResponse }
            return .init(id: id, seriesID: parent)
        }, total)
    }

    func metadata(ratingKeys: [String]) async throws -> [PlexMetadata] {
        guard !ratingKeys.isEmpty else { return [] }
        let endpoint = Endpoint(
            path: "/library/metadata/\(ratingKeys.joined(separator: ","))",
            queryItems: [URLQueryItem(name: "includeGuids", value: "1")],
            headers: headers,
            allowsRequestCoalescing: false
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint)
            .MediaContainer.Metadata ?? []
    }

    func libraryItems(matchingGuid guid: String) async throws -> [PlexMetadata] {
        let query = [
            URLQueryItem(name: "guid", value: guid),
            URLQueryItem(name: "includeGuids", value: "1"),
            URLQueryItem(name: "X-Plex-Container-Start", value: "0"),
            URLQueryItem(name: "X-Plex-Container-Size", value: "5")
        ]
        let endpoint = Endpoint(path: "/library/all", queryItems: query, headers: headers)
        return try await decode(
            PlexMediaContainerResponse.self,
            endpoint
        ).MediaContainer.Metadata ?? []
    }

    func libraryCandidates(titles: [String], types: [Int]) async throws -> [PlexMetadata] {
        let query = containerQuery(start: 0, size: 100) + [
            URLQueryItem(name: "includeGuids", value: "1"),
            URLQueryItem(name: "type", value: types.map(String.init).joined(separator: ",")),
            URLQueryItem(name: "title", value: titles.joined(separator: ","))
        ]
        return try await decode(PlexMediaContainerResponse.self,
                                Endpoint(path: "/library/all", queryItems: query, headers: headers))
            .MediaContainer.Metadata ?? []
    }

    func itemsWithPersonTag(field: String, id: String, limit: Int) async throws -> [PlexMetadata] {
        let query = [
            URLQueryItem(name: field, value: id),
            URLQueryItem(name: "includeGuids", value: "1"),
            URLQueryItem(name: "type", value: "1,2"),
            URLQueryItem(name: "X-Plex-Container-Start", value: "0"),
            URLQueryItem(name: "X-Plex-Container-Size", value: String(max(0, limit))),
            URLQueryItem(name: "sort", value: "year:desc")
        ]
        let endpoint = Endpoint(path: "/library/all", queryItems: query, headers: headers)
        return try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer.Metadata ?? []
    }

    func recentlyAdded(limit: Int) async throws -> [PlexMetadata] {
        try await decodeStreamEnriched(
            PlexMediaContainerResponse.self,
            path: "/library/recentlyAdded",
            query: containerQuery(start: 0, size: limit)
        ).MediaContainer.Metadata ?? []
    }

    func metadata(ratingKey: String, includeChapters: Bool = false, checkFiles: Bool = false) async throws -> PlexMetadata {
        let endpoint = Endpoint(
            path: "/library/metadata/\(ratingKey)",
            queryItems: [
                URLQueryItem(name: "includeGuids", value: "1"),
                URLQueryItem(name: "includePreferences", value: "1")
            ] + (includeChapters ? [URLQueryItem(name: "includeChapters", value: "1")] : [])
              + (checkFiles ? [URLQueryItem(name: "checkFiles", value: "1")] : []),
            headers: headers,
            allowsRequestCoalescing: false
        )
        return try await HTTPResponseDiagnostics.$route.withValue(.itemDetail) {
            let container = try await decode(PlexMediaContainerResponse.self, endpoint, using: interactiveHTTP).MediaContainer
            guard let item = container.Metadata?.first else {
                HTTPResponseDiagnostics.recordValidationFailure(.missingMetadata, route: .itemDetail)
                throw AppError.notFound
            }
            return item
        }
    }

    func mediaSegments(ratingKey: String) async throws -> [PlexMarker] {
        let endpoint = Endpoint(
            path: "/library/metadata/\(ratingKey)",
            queryItems: [URLQueryItem(name: "includeMarkers", value: "1")],
            headers: headers
        )
        let container = try await decode(PlexMediaContainerResponse.self, endpoint, using: interactiveHTTP).MediaContainer
        return container.Metadata?.first?.Marker ?? []
    }

    /// Plex expects ISO 639-1 language codes and subtitle preferences of 0 for prefer not, 1
    /// for prefer, 2 for require and 3 for exclude.
    func remoteSubtitleSearch(
        ratingKey: String,
        language: String,
        hearingImpaired: Int = 0,
        forced: Int = 0,
        title: String? = nil
    ) async throws -> [PlexSubtitleSearchStream] {
        let lang = LanguageMatch.normalized(language) ?? language
        let endpoint = Endpoint(
            path: "/library/metadata/\(ratingKey)/subtitles",
            queryItems: [
                URLQueryItem(name: "language", value: lang),
                URLQueryItem(name: "hearingImpaired", value: String(hearingImpaired)),
                URLQueryItem(name: "forced", value: String(forced))
            ] + (title.map { [URLQueryItem(name: "title", value: $0)] } ?? []),
            headers: headers
        )
        return try await decode(PlexSubtitleSearchResponse.self, endpoint, using: interactiveHTTP)
            .MediaContainer.Stream ?? []
    }

    /// Plex queues subtitle downloads and returns before the sidecar is available. Poll the
    /// item's streams for completion.
    func downloadRemoteSubtitle(ratingKey: String, key: String) async throws {
        let endpoint = Endpoint(
            method: .put,
            path: "/library/metadata/\(ratingKey)/subtitles",
            queryItems: [
                URLQueryItem(name: "key", value: key),
                URLQueryItem(name: "X-Plex-Token", value: token)
            ],
            headers: headers
        )
        _ = try await send(endpoint)
    }

    func children(ratingKey: String) async throws -> [PlexMetadata] {
        try await decodeStreamEnriched(
            PlexMediaContainerResponse.self,
            path: "/library/metadata/\(ratingKey)/children",
            query: [URLQueryItem(name: "includeGuids", value: "1")]
        ).MediaContainer.Metadata ?? []
    }

    func trackerEpisodes(ratingKey: String, page: PageRequest) async throws -> PlexMediaContainer {
        let endpoint = Endpoint(
            path: "/library/metadata/\(ratingKey)/allLeaves",
            queryItems: containerQuery(start: page.startIndex, size: page.limit), headers: headers
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer
    }

    func collectionMembers(ratingKey: String, start: Int, size: Int) async throws -> PlexMediaContainer {
        let endpoint = Endpoint(
            path: "/library/collections/\(ratingKey)/children",
            queryItems: containerQuery(start: start, size: size)
                + [URLQueryItem(name: "includeOptionalElements", value: "Stream")],
            headers: headers
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer
    }

    func cinemaQueue(ratingKey: String, trailerCount: Int) async throws -> [PlexMetadata] {
        guard let serverID, !serverID.isEmpty else { throw AppError.invalidResponse }
        let uri = "server://\(serverID)/com.plexapp.plugins.library/library/metadata/\(ratingKey)"
        let endpoint = Endpoint(
            method: .post,
            path: "/playQueues",
            queryItems: [
                URLQueryItem(name: "type", value: "video"),
                URLQueryItem(name: "uri", value: uri),
                URLQueryItem(name: "extrasPrefixCount", value: String(max(0, trailerCount)))
            ],
            headers: headers,
            allowsAutomaticAddressRetry: false
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint, using: interactiveHTTP)
            .MediaContainer.Metadata ?? []
    }

    func extras(
        ratingKey: String,
        includeExternalMedia: Bool = true
    ) async throws -> [PlexMetadata] {
        let endpoint = Endpoint(
            path: "/library/metadata/\(ratingKey)/extras",
            queryItems: includeExternalMedia
                ? []
                : [URLQueryItem(name: "includeExternalMedia", value: "0")],
            headers: headers
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint)
            .MediaContainer.Metadata ?? []
    }

    func sectionCollections(
        sectionID: String,
        start: Int,
        size: Int,
        sort: CoreModels.SortDescriptor
    ) async throws -> PlexMediaContainer {
        let endpoint = Endpoint(
            path: "/library/sections/\(sectionID)/collections",
            queryItems: containerQuery(start: start, size: size)
                + [URLQueryItem(name: "sort", value: try Self.sortQuery(for: sort))],
            headers: headers
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer
    }

    func sectionItems(
        sectionID: String,
        type: Int?,
        start: Int,
        size: Int,
        sort: CoreModels.SortDescriptor,
        filters: LibraryFilters = .all,
        genreID: String? = nil,
        includeCollections: Bool = false,
        includeStreams: Bool = true,
        forLibraryChannels: Bool = false
    ) async throws -> PlexMediaContainer {
        var query = containerQuery(start: start, size: size)
        if let type {
            query.append(URLQueryItem(name: "type", value: String(type)))
        }
        query.append(URLQueryItem(name: "sort", value: try Self.sortQuery(for: sort)))
        query.append(URLQueryItem(name: "includeCollections", value: includeCollections ? "1" : "0"))
        query += try Self.libraryFilterQuery(filters, genreID: genreID)
        let path = "/library/sections/\(sectionID)/all"
        if forLibraryChannels {
            query.removeAll { $0.name == "includeGuids" }
            query.append(.init(name: "excludeFields", value: "summary,art,thumb,tagline,originalTitle,grandparentArt,grandparentThumb,parentThumb"))
            query.append(.init(name: "excludeElements", value: "Role,Writer,Country,Rating,Image,Guid,Label,Collection,UltraBlurColors"))
            return try await decode(
                PlexMediaContainerResponse.self,
                Endpoint(path: path, queryItems: query, headers: headers)
            ).MediaContainer
        }
        if includeCollections || sort.field == .lastEpisodeDateAdded || !includeStreams {
            // Even optional Stream enrichment can omit collection cards and reduce
            // totalSize in a successful response while members remain hidden.
            let container = try await decode(
                PlexMediaContainerResponse.self,
                Endpoint(path: path, queryItems: query, headers: headers)
            ).MediaContainer
            try await prepareVideoSections(for: container)
            return container
        }
        return try await decodeStreamEnriched(
            PlexMediaContainerResponse.self,
            path: path,
            query: query
        ).MediaContainer
    }

    static func libraryFilterQuery(_ filters: LibraryFilters, genreID: String?) throws -> [URLQueryItem] {
        var query: [URLQueryItem] = []
        switch filters.filter {
        case .all: break
        case .hdr: query.append(.init(name: "hdr", value: "1"))
        case .unwatched: query.append(.init(name: "unwatched", value: "1"))
        case .inProgress: query.append(.init(name: "inProgress", value: "1"))
        case .unmatched: query.append(.init(name: "unmatched", value: "1"))
        case .duplicates: query.append(.init(name: "duplicate", value: "1"))
        case .dolbyVision, .hdr10Plus, .atmos: throw AppError.invalidResponse
        }
        if let genreID { query.append(.init(name: "genre", value: genreID)) }
        if let year = filters.year { query.append(.init(name: "year", value: String(year))) }
        return query
    }

    func libraryFacet(sectionID: String, type: Int?, field: String) async throws -> [PlexDirectory] {
        let query = type.map { [URLQueryItem(name: "type", value: String($0))] } ?? []
        return try await decode(
            PlexMediaContainerResponse.self,
            Endpoint(path: "/library/sections/\(sectionID)/\(field)", queryItems: query, headers: headers)
        ).MediaContainer.Directory ?? []
    }

    func studioPage(sectionID: String, value: String, prefix: Bool, start: Int, limit: Int,
                    sort: CoreModels.SortDescriptor = .default) async throws -> PlexMediaContainer {
        var pageHeaders = headers
        pageHeaders["X-Plex-Container-Start"] = String(start)
        pageHeaders["X-Plex-Container-Size"] = String(limit)
        var query: [URLQueryItem] = [.init(name: "type", value: "1"),
                                     .init(name: prefix ? "studio<" : "studio=", value: value)]
        if !prefix {
            query += [.init(name: "sort", value: try Self.sortQuery(for: sort) + ",id:asc"),
                      .init(name: "includeCollections", value: "0"), .init(name: "includeGuids", value: "1")]
        }
        let endpoint = Endpoint(path: "/library/sections/\(sectionID)/\(prefix ? "studio" : "all")",
                                queryItems: query, headers: pageHeaders)
        return try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer
    }

    func sectionHubs(sectionID: String, count: Int) async throws -> [PlexHub] {
        let query = [
            URLQueryItem(name: "count", value: String(max(1, count))),
            URLQueryItem(name: "includeGuids", value: "1")
        ]
        return try await HTTPResponseDiagnostics.$route.withValue(.libraryHubs) {
            try await decodeStreamEnriched(
                PlexMediaContainerResponse.self,
                path: "/hubs/sections/\(sectionID)",
                query: query
            ).MediaContainer.Hub ?? []
        }
    }

    func sectionHubIndex(sectionID: String) async throws -> [PlexHub] {
        try await HTTPResponseDiagnostics.$route.withValue(.libraryHubs) {
            try await decode(PlexMediaContainerResponse.self, Endpoint(
                path: "/hubs/sections/\(sectionID)", queryItems: [.init(name: "count", value: "1")],
                headers: headers, allowsRequestCoalescing: true
            )).MediaContainer.Hub ?? []
        }
    }

    static func homeShelfKey(_ key: String?) -> String? {
        guard let key else { return nil }
        guard var parts = URLComponents(string: key),
              parts.scheme == nil, parts.host == nil, parts.user == nil,
              parts.fragment == nil, !parts.path.hasPrefix("//"),
              !parts.path.split(separator: "/").contains(".."),
              ["/hubs/", "/library/"].contains(where: parts.path.hasPrefix) else {
            PlozzLog.networking.error("Plex Home shelf supplied an invalid continuation path")
            return nil
        }
        parts.queryItems = parts.queryItems?.filter {
            let name = $0.name.lowercased()
            return !name.hasPrefix("x-plex-")
                && !["token", "password", "authorization", "apikey", "api_key"].contains(name)
        }
        if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
        return parts.string
    }

    func homeShelfPage(key: String, startIndex: Int, limit: Int) async throws
        -> (items: [PlexMetadata], nextOffset: Int?, total: Int?) {
        guard startIndex >= 0, limit > 0, limit <= 100,
              startIndex < Int.max - limit,
              let safeKey = Self.homeShelfKey(key), let parts = URLComponents(string: safeKey) else {
            throw AppError.invalidResponse
        }
        var query = (parts.queryItems ?? []).filter {
            !["count", "includeguids", "includeelements"].contains($0.name.lowercased())
        }
        query += [
            .init(name: "X-Plex-Container-Start", value: String(startIndex)),
            .init(name: "X-Plex-Container-Size", value: String(limit)),
            .init(name: "includeGuids", value: "1")
        ]
        let container = try await HTTPResponseDiagnostics.$route.withValue(.homeShelfPage) {
            try await decodeStreamEnriched(
                PlexMediaContainerResponse.self, path: parts.path, query: query
            ).MediaContainer
        }
        guard container.Metadata != nil || (container.Hub?.count ?? 0) <= 1 else {
            throw AppError.invalidResponse
        }
        let hub = container.Metadata == nil ? container.Hub?.first : nil
        guard container.Metadata != nil || hub?.Metadata != nil
                || (hub == nil ? container.size == 0 : hub?.size == 0) else {
            throw AppError.invalidResponse
        }
        let items = container.Metadata ?? hub?.Metadata ?? []
        let offset = hub == nil ? container.offset ?? startIndex : hub?.offset ?? startIndex
        let total = hub == nil ? container.totalSize : hub?.totalSize
        let size = hub == nil ? container.size : hub?.size
        guard offset == startIndex, items.count <= limit,
              size.map({ $0 == items.count }) ?? true,
              total.map({ $0 >= startIndex + items.count }) ?? true,
              !items.isEmpty || total.map({ startIndex >= $0 }) ?? true else {
            throw AppError.invalidResponse
        }
        let more = total.map { startIndex + items.count < $0 } ?? (hub?.more ?? (items.count == limit))
        guard !more || !items.isEmpty else { throw AppError.invalidResponse }
        return (items, more ? startIndex + items.count : nil, total)
    }

    func promotedHubs(sectionID: String, count: Int) async throws -> [PlexHub] {
        try await decodeStreamEnriched(
            PlexMediaContainerResponse.self,
            path: "/hubs/promoted",
            query: [
                URLQueryItem(name: "contentDirectoryID", value: sectionID),
                URLQueryItem(name: "pinnedContentDirectoryID", value: sectionID),
                URLQueryItem(name: "count", value: String(max(1, count))),
                URLQueryItem(name: "includeGuids", value: "1")
            ]
        ).MediaContainer.Hub ?? []
    }

    func serverHomeHubs(sectionID: String, count: Int) async throws -> [PlexHub] {
        let container = try await decodeStreamEnriched(
            PlexMediaContainerResponse.self,
            path: "/hubs/promoted",
            query: [
                URLQueryItem(name: "contentDirectoryID", value: sectionID),
                URLQueryItem(name: "count", value: String(max(1, min(count, 100)))),
                URLQueryItem(name: "includeGuids", value: "1")
            ]
        ).MediaContainer
        guard let hubs = container.Hub else {
            guard container.size == 0, (container.totalSize ?? 0) == 0 else {
                PlozzLog.networking.error("Plex Home promotions omitted their hub payload")
                throw AppError.invalidResponse
            }
            return []
        }
        guard container.size.map({ $0 == hubs.count }) ?? true,
              container.totalSize.map({ $0 == hubs.count }) ?? true else {
            PlozzLog.networking.error("Plex Home promotions returned an incomplete hub payload")
            throw AppError.invalidResponse
        }
        return hubs
    }

    /// The plain Continue Watching hub can omit untouched next episodes, and onDeck ignores
    /// dismissals. Prefer the items endpoint.
    func continueWatchingHub(limit: Int, itemsVariant: Bool = true, requireCompleteHub: Bool = false) async throws -> [PlexMetadata] {
        try await HTTPResponseDiagnostics.$route.withValue(itemsVariant ? .continueWatchingItems : .continueWatchingHub) {
            try await continueWatchingHubPage(limit: limit, itemsVariant: itemsVariant, requireCompleteHub: requireCompleteHub)
        }
    }

    private func continueWatchingHubPage(limit: Int, itemsVariant: Bool, requireCompleteHub: Bool) async throws -> [PlexMetadata] {
        let path = itemsVariant ? "/hubs/continueWatching/items" : "/hubs/continueWatching"
        if limit == Int.max {
            return try await exhaustiveResumeFeed(
                path: path,
                acceptsNestedHubs: true,
                streamEnriched: false, requireCompleteHub: requireCompleteHub
            )
        }
        let container = try await decode(
            PlexMediaContainerResponse.self,
            Endpoint(
                path: path,
                queryItems: containerQuery(start: 0, size: limit),
                headers: headers
            )
        ).MediaContainer
        if let hubs = container.Hub, !hubs.isEmpty {
            return hubs.flatMap { $0.Metadata ?? [] }
        }
        return container.Metadata ?? []
    }

    private struct ResumeFeedPage {
        let items: [PlexMetadata]
        let size: Int?
        let totalSize: Int?
        let offset: Int?
        let more: Bool?
    }

    private func exhaustiveResumeFeed(
        path: String,
        acceptsNestedHubs: Bool,
        streamEnriched: Bool, requireCompleteHub: Bool = false
    ) async throws -> [PlexMetadata] {
        let pageSize = 100
        var collected: [PlexMetadata] = []
        var seenIdentifiers: Set<String> = []
        var start = 0
        var expectedTotal: Int?
        var receivedResponse = false

        do {
            while true {
                try Task.checkCancellation()
                let container: PlexMediaContainer
                if streamEnriched {
                    container = try await decodeStreamEnriched(
                        PlexMediaContainerResponse.self,
                        path: path,
                        query: containerQuery(start: start, size: pageSize)
                    ).MediaContainer
                } else {
                    container = try await decode(
                        PlexMediaContainerResponse.self,
                        Endpoint(
                            path: path,
                            queryItems: containerQuery(start: start, size: pageSize),
                            headers: headers
                        )
                    ).MediaContainer
                }
                receivedResponse = true

                if requireCompleteHub {
                    if let hubs = container.Hub, !hubs.isEmpty {
                        guard hubs.count == 1, let hub = hubs.first, container.Metadata?.isEmpty != false,
                              hub.Metadata != nil || hub.size == 0 else { throw AppError.invalidResponse }
                    } else {
                        guard container.Metadata != nil || container.size == 0 else { throw AppError.invalidResponse }
                    }
                }
                let page = resumeFeedPage(
                    from: container,
                    acceptsNestedHubs: acceptsNestedHubs
                )
                func invalidPage(_ reason: LibraryPagingDiagnostic.Reason) -> AppError {
                    let stage: LibraryPagingDiagnostic.Stage = path == "/hubs/continueWatching/items"
                        ? .continueWatchingItems : acceptsNestedHubs ? .continueWatchingHub : .onDeck
                    HTTPResponseDiagnostics.recordPagingFailure(.init(
                        stage: stage, reason: reason, start: start,
                        rows: page.items.count, total: page.totalSize
                    ))
                    return .invalidResponse
                }
                if let total = page.totalSize {
                    guard total >= 0 else { throw invalidPage(.negativeTotal) }
                    if let expectedTotal {
                        guard total == expectedTotal else {
                            throw invalidPage(.changedTotal)
                        }
                    } else {
                        expectedTotal = total
                    }
                }
                if let size = page.size {
                    guard size >= 0, size == page.items.count else {
                        throw invalidPage(.sizeMismatch)
                    }
                }
                if let offset = page.offset {
                    guard offset == start else { throw invalidPage(.offsetMismatch) }
                }

                guard !page.items.isEmpty else {
                    let totalIsIncomplete = expectedTotal.map { start < $0 } ?? false
                    if page.more == true || totalIsIncomplete {
                        throw invalidPage(.emptyBeforeTotal)
                    }
                    return collected
                }

                for item in page.items {
                    let identifiers = resumeFeedIdentifiers(item)
                    guard !identifiers.isEmpty else { throw invalidPage(.emptyID) }
                    guard seenIdentifiers.isDisjoint(with: identifiers) else {
                        throw invalidPage(.repeatedItem)
                    }
                    seenIdentifiers.formUnion(identifiers)
                }
                collected.append(contentsOf: page.items)

                let (nextStart, overflow) = start.addingReportingOverflow(page.items.count)
                guard !overflow, nextStart > start else {
                    throw invalidPage(.nonAdvancing)
                }

                if let expectedTotal {
                    guard nextStart <= expectedTotal else {
                        throw invalidPage(.itemsPastEnd)
                    }
                    if nextStart == expectedTotal {
                        guard page.more != true else {
                            throw invalidPage(.contradictoryMore)
                        }
                        return collected
                    }
                    if page.more == false {
                        throw invalidPage(.contradictoryMore)
                    }
                } else if page.more == false {
                    return collected
                }
                start = nextStart
            }
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch AppError.cancelled {
            throw AppError.cancelled
        } catch {
            guard receivedResponse else { throw error }
            throw ResumeFeedPagingFailure(underlying: error)
        }
    }

    private func resumeFeedPage(
        from container: PlexMediaContainer,
        acceptsNestedHubs: Bool
    ) -> ResumeFeedPage {
        if acceptsNestedHubs, let hubs = container.Hub, !hubs.isEmpty {
            let items = hubs.flatMap { $0.Metadata ?? [] }
            if hubs.count == 1, let hub = hubs.first {
                return ResumeFeedPage(
                    items: items,
                    size: hub.size,
                    totalSize: hub.totalSize,
                    offset: hub.offset,
                    more: hub.more
                )
            }
            return ResumeFeedPage(
                items: items,
                size: nil,
                totalSize: nil,
                offset: nil,
                more: hubs.allSatisfy { $0.more == false } ? false : nil
            )
        }
        return ResumeFeedPage(
            items: container.Metadata ?? [],
            size: container.size,
            totalSize: container.totalSize,
            offset: container.offset,
            more: nil
        )
    }

    private func resumeFeedIdentifiers(_ item: PlexMetadata) -> Set<String> {
        var identifiers = Set<String>()
        if let ratingKey = item.ratingKey, !ratingKey.isEmpty {
            identifiers.insert("ratingKey:\(ratingKey)")
        }
        if let key = item.key, !key.isEmpty {
            identifiers.insert("key:\(key)")
        }
        if identifiers.isEmpty, let guid = item.guid, !guid.isEmpty {
            identifiers.insert("guid:\(guid)")
        }
        return identifiers
    }

    func firstCharacter(sectionID: String, type: Int?, filters: LibraryFilters = .all,
                        genreID: String? = nil) async throws -> [PlexDirectory] {
        var query = try Self.libraryFilterQuery(filters, genreID: genreID)
        if let type {
            query.append(URLQueryItem(name: "type", value: String(type)))
        }
        query.append(URLQueryItem(name: "includeCollections", value: "0"))
        let endpoint = Endpoint(
            path: "/library/sections/\(sectionID)/firstCharacter",
            queryItems: query,
            headers: headers
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint)
            .MediaContainer.Directory ?? []
    }

    func searchHubs(query: String, limitPerHub: Int) async throws -> [PlexHub]? {
        do {
            return try await decodeStreamEnriched(
                PlexMediaContainerResponse.self,
                path: "/hubs/search",
                query: [
                    URLQueryItem(name: "query", value: query),
                    URLQueryItem(name: "limit", value: String(limitPerHub)),
                    URLQueryItem(name: "includeGuids", value: "1")
                ]
            ).MediaContainer.Hub
        } catch AppError.notFound, AppError.invalidResponse, AppError.decoding {
            try Task.checkCancellation()
            return nil
        }
    }

    func search(query: String, limit: Int) async throws -> [PlexMetadata] {
        var items = containerQuery(start: 0, size: limit)
        items.append(URLQueryItem(name: "query", value: query))
        return try await decodeStreamEnriched(
            PlexMediaContainerResponse.self,
            path: "/search",
            query: items
        ).MediaContainer.Metadata ?? []
    }

    // MARK: Music browsing

    func musicSectionItems(
        sectionID: String,
        type: Int,
        start: Int,
        size: Int,
        sort: CoreModels.SortDescriptor,
        title: String? = nil
    ) async throws -> PlexMediaContainer {
        var query = [
            URLQueryItem(name: "type", value: String(type)),
            URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
            URLQueryItem(name: "X-Plex-Container-Size", value: String(size)),
            URLQueryItem(name: "sort", value: try Self.sortQuery(for: sort))
        ]
        if let title { query.append(URLQueryItem(name: "title", value: title)) }
        let endpoint = Endpoint(path: "/library/sections/\(sectionID)/all", queryItems: query, headers: headers)
        return try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer
    }

    func recentlyViewedAlbums(sectionID: String, type: Int, limit: Int) async throws -> [PlexMetadata] {
        let query = [
            URLQueryItem(name: "type", value: String(type)),
            URLQueryItem(name: "X-Plex-Container-Start", value: "0"),
            URLQueryItem(name: "X-Plex-Container-Size", value: String(max(0, limit))),
            URLQueryItem(name: "sort", value: "lastViewedAt:desc")
        ]
        let endpoint = Endpoint(path: "/library/sections/\(sectionID)/all", queryItems: query, headers: headers)
        return try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer.Metadata ?? []
    }

    func musicGenres(sectionID: String) async throws -> [PlexDirectory] {
        let endpoint = Endpoint(path: "/library/sections/\(sectionID)/genre", headers: headers)
        return try await decode(PlexMediaContainerResponse.self, endpoint)
            .MediaContainer.Directory ?? []
    }

    func audioPlaylists() async throws -> [PlexMetadata] {
        let endpoint = Endpoint(
            path: "/playlists",
            queryItems: [URLQueryItem(name: "playlistType", value: "audio")],
            headers: headers
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint)
            .MediaContainer.Metadata ?? []
    }

    func videoPlaylists() async throws -> [PlexMetadata] {
        let endpoint = Endpoint(
            path: "/playlists",
            queryItems: [URLQueryItem(name: "playlistType", value: "video")],
            headers: headers
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint)
            .MediaContainer.Metadata ?? []
    }

    func videoPlaylistItems(ratingKey: String, start: Int, size: Int) async throws -> PlexMediaContainer {
        let endpoint = Endpoint(
            path: "/playlists/\(ratingKey)/items",
            queryItems: [
                URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
                URLQueryItem(name: "X-Plex-Container-Size", value: String(size))
            ],
            headers: headers
        )
        return try await decode(PlexMediaContainerResponse.self, endpoint).MediaContainer
    }

    func playlistItems(ratingKey: String) async throws -> [PlexMetadata] {
        let endpoint = Endpoint(path: "/playlists/\(ratingKey)/items", headers: headers)
        return try await decode(PlexMediaContainerResponse.self, endpoint)
            .MediaContainer.Metadata ?? []
    }

    func audioPlaybackURL(ratingKey: String, media: PlexMedia, part: PlexPart, sessionID: String) -> (url: URL, isTranscoding: Bool)? {
        if Self.canDirectPlayAudioFile(media: media, part: part), let key = part.key, let direct = streamURL(forPartKey: key) {
            return (direct, false)
        }
        if let transcode = audioTranscodeURL(ratingKey: ratingKey, sessionID: sessionID) {
            return (transcode, true)
        }
        if let key = part.key, let direct = streamURL(forPartKey: key) {
            return (direct, false)
        }
        return nil
    }

    private static let directPlayAudioContainers: Set<String> = ["mp3", "flac", "wav", "aac", "aiff", "aif"]
    private static let directPlayAudioCodecs: Set<String> = ["aac", "mp3", "alac", "flac", "pcm", "lpcm"]

    static func musicContainer(media: PlexMedia, part: PlexPart) -> String? {
        MediaFormatHint(container: media.container ?? part.container ?? containerExtension(fromKey: part.key)).container
    }

    static func canDirectPlayAudioFile(media: PlexMedia, part: PlexPart) -> Bool {
        guard let container = musicContainer(media: media, part: part) else { return false }
        let stream = part.Stream?.first { $0.streamType == 2 }
        let codec = NativeMusicFormat.codec(stream?.codec ?? media.audioCodec, container: container)
        let mp4 = NativeMusicFormat.mp4Containers.contains(container)
        let elementary = NativeMusicFormat.enhancedAC3Containers.contains(container)
        if codec == "eac3" { return mp4 || elementary }
        guard mp4 || directPlayAudioContainers.contains(container) else { return false }
        if let codec {
            return directPlayAudioCodecs.contains(codec)
        }
        return true
    }

    func audioTranscodeURL(ratingKey: String, sessionID: String) -> URL? {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "path", value: "/library/metadata/\(ratingKey)"),
            URLQueryItem(name: "mediaIndex", value: "0"),
            URLQueryItem(name: "partIndex", value: "0"),
            URLQueryItem(name: "musicBitrate", value: "320"),
            URLQueryItem(name: "protocol", value: "http"),
            URLQueryItem(name: "session", value: sessionID),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: sessionID)
        ]
        for (name, value) in deviceProfile.headers(token: token) where name.hasPrefix("X-Plex-") {
            query.append(URLQueryItem(name: name, value: value))
        }
        return absoluteURL(serverPath: "/music/:/transcode/universal/start.mp3", extraQuery: query)
    }

    // MARK: Playback

    func reportTimeline(
        ratingKey: String, playSessionID: String?, state: String, timeMs: Int, durationMs: Int?
    ) async throws {
        var query = [
            URLQueryItem(name: "ratingKey", value: ratingKey),
            URLQueryItem(name: "key", value: "/library/metadata/\(ratingKey)"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "time", value: String(timeMs)),
            URLQueryItem(name: "X-Plex-Token", value: token)
        ]
        if let durationMs {
            query.append(URLQueryItem(name: "duration", value: String(durationMs)))
        }
        var requestHeaders = headers
        if let playSessionID, !playSessionID.isEmpty {
            requestHeaders["X-Plex-Session-Identifier"] = playSessionID
        }
        let endpoint = Endpoint(
            path: "/:/timeline", queryItems: query, headers: requestHeaders,
            allowsRequestCoalescing: false
        )
        let (data, _) = try await send(endpoint, watchWrite: true)
        guard state != "stopped", PlexRemoteMessage.endsPlayback(data),
              let remote = routing.remotePlayback.withLock({ $0 }), remote.sessionID == playSessionID else { return }
        _ = await remote.perform(.stop)
    }

    func setRemotePlayback(_ playback: RemotePlayback) {
        routing.remotePlayback.withLock { $0 = playback }
    }

    func clearRemotePlayback(sessionID: String?) {
        routing.remotePlayback.withLock { if $0?.sessionID == sessionID { $0 = nil } }
    }

    func nextRemoteCommands(after commandID: Int) async throws -> [PlexRemoteMessage.Command] {
        var requestHeaders = headers
        requestHeaders["X-Plex-Provides"] = "player"
        var endpoint = Endpoint(
            path: "/player/proxy/poll",
            queryItems: [
                URLQueryItem(name: "wait", value: "1"),
                URLQueryItem(name: "deviceClass", value: PlexRemoteMessage.deviceClass),
                URLQueryItem(name: "protocolVersion", value: "3"),
                URLQueryItem(name: "protocolCapabilities", value: "playback"),
                URLQueryItem(name: "commandID", value: String(commandID))
            ],
            headers: requestHeaders
        )
        endpoint.usesPlaybackTimeout = true
        return try PlexRemoteMessage.commands(in: try await send(endpoint).0)
    }

    func answerRemoteCommand(_ commandID: Int, succeeded: Bool) async throws {
        var requestHeaders = headers
        requestHeaders["Content-Type"] = "text/xml"
        _ = try await send(Endpoint(
            method: .post, path: "/player/proxy/response",
            queryItems: [URLQueryItem(name: "commandID", value: String(commandID))],
            headers: requestHeaders,
            body: Data("<Response code=\"\(succeeded ? 200 : 500)\" status=\"\(succeeded ? "OK" : "Failed")\"/>".utf8)
        ))
    }

    /// A stopped timeline report ends the active playback session. The progress endpoint
    /// updates the resume point without closing it.
    func reportProgress(ratingKey: String, timeMs: Int, state: String = "stopped") async throws {
        let endpoint = Endpoint(
            path: "/:/progress",
            queryItems: [
                URLQueryItem(name: "key", value: ratingKey),
                URLQueryItem(name: "identifier", value: "com.plexapp.plugins.library"),
                URLQueryItem(name: "time", value: String(timeMs)),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "X-Plex-Token", value: token)
            ],
            headers: headers,
            allowsRequestCoalescing: false
        )
        _ = try await send(endpoint, watchWrite: true)
    }

    /// Clearing a Plex resume point does not dismiss an unwatched next episode from Continue
    /// Watching.
    func removeFromContinueWatching(ratingKey: String) async throws {
        let endpoint = Endpoint(
            method: .put,
            path: "/actions/removeFromContinueWatching",
            queryItems: [
                URLQueryItem(name: "ratingKey", value: ratingKey),
                URLQueryItem(name: "X-Plex-Token", value: token)
            ],
            headers: headers
        )
        _ = try await send(endpoint, watchWrite: true)
    }

    func setWatched(_ watched: Bool, ratingKey: String) async throws {
        let endpoint = Endpoint(
            path: watched ? "/:/scrobble" : "/:/unscrobble",
            queryItems: [
                URLQueryItem(name: "key", value: ratingKey),
                URLQueryItem(name: "identifier", value: "com.plexapp.plugins.library"),
                URLQueryItem(name: "X-Plex-Token", value: token)
            ],
            headers: headers,
            allowsRequestCoalescing: false
        )
        _ = try await send(endpoint, watchWrite: true)
    }

    func setMusicRating(_ rating: Double?, ratingKey: String) async throws {
        let endpoint = Endpoint(
            path: "/:/rate",
            queryItems: [
                URLQueryItem(name: "key", value: ratingKey),
                URLQueryItem(name: "identifier", value: "com.plexapp.plugins.library"),
                URLQueryItem(name: "rating", value: rating.map { String($0) } ?? "-1"),
                URLQueryItem(name: "X-Plex-Token", value: token)
            ],
            headers: headers,
            allowsRequestCoalescing: false
        )
        _ = try await send(endpoint)
    }

    // MARK: Family guidance

    private static let familyGuidanceBase = URL(string: "https://metadata.provider.plex.tv")!

    func commonSenseMedia(metadataID: String) async throws -> FamilyGuidanceAvailability {
        guard metadataID.count == 24, metadataID.allSatisfy(\.isHexDigit) else {
            PlozzLog.networking.error("Invalid Plex global identifier for family guidance")
            throw AppError.invalidResponse
        }
        let cloud = try await resolvingAccountToken()
        let endpoint = Endpoint(
            path: "/library/metadata/\(metadataID)/commonsensemedia",
            headers: cloud.plexTVHeaders,
            redirectPolicy: .sameOrigin
        )
        let (data, response) = try await http.sendRaw(endpoint, baseURL: Self.familyGuidanceBase)
        HandoffDiagnostics.emit(
            "guidance RESPONSE item=\(HandoffDiagnostics.correlationID(metadataID)) host=metadata status=\(response.statusCode)"
        )
        switch response.statusCode {
        case 200:
            do {
                let value = try JSONDecoder.plozz.decode(PlexCommonSenseMediaResponse.self, from: data)
                guard let record = value.MediaContainer.CommonSenseMedia?.first else { return .unavailable }
                return .available(record.guidance)
            } catch {
                PlozzLog.networking.error("Decoding Plex family guidance failed")
                throw AppError.decoding
            }
        case 401: throw AppError.unauthorized
        case 403: return .restricted
        case 404: return .unavailable
        case 429:
            throw AppError.rateLimited(retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
        default:
            PlozzLog.networking.error("Plex family guidance request failed: HTTP \(response.statusCode)")
            throw AppError.invalidResponse
        }
    }

    // MARK: Watchlist (plex.tv Discover service)
    private static let watchlistBase = URL(string: "https://discover.provider.plex.tv")!

    /// Discover artwork paths belong to the cloud host. The server's photo transcoder can
    /// return a placeholder instead of an error for them.
    func discoverImageURL(path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if let absolute = URL(string: path), absolute.scheme != nil { return absolute }
        guard var components = URLComponents(
            url: Self.watchlistBase,
            resolvingAgainstBaseURL: false
        ) else { return nil }
        components.path = path.hasPrefix("/") ? path : "/" + path
        components.queryItems = [URLQueryItem(name: "X-Plex-Token", value: plexTVToken)]
        return components.url
    }

    func reauthenticatedDiscoverImageURL(
        _ persistedURL: URL
    ) -> URL? {
        guard persistedURL.host?.lowercased()
                == Self.watchlistBase.host else { return nil }
        let sanitized = SyncURLSanitizer.sanitize(persistedURL)
        guard let path = MediaProviderURLIdentity.relativeResourcePath(
            of: sanitized,
            under: Self.watchlistBase
        ), path.hasPrefix("/library/metadata/"),
              !plexTVToken.isEmpty,
              var components = URLComponents(
                  url: sanitized,
                  resolvingAgainstBaseURL: false
              )
        else { return nil }
        components.queryItems = (components.queryItems ?? []) + [
            URLQueryItem(name: "X-Plex-Token", value: plexTVToken)
        ]
        return components.url
    }

    static func watchlistMetadataID(fromGuid guid: String?) -> String? {
        guard let guid, guid.hasPrefix("plex://") else { return nil }
        let parts = guid.dropFirst("plex://".count)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.count >= 2 else { return nil }
        let id = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    static func discoverMetadataID(from idOrGuid: String) -> String? {
        if let fromGuid = watchlistMetadataID(fromGuid: idOrGuid) { return fromGuid }
        let trimmed = idOrGuid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isHex = trimmed.allSatisfy(\.isHexDigit)
        let hasLetter = trimmed.contains { $0.isLetter }
        return (isHex && hasLetter) ? trimmed : nil
    }

    func discoverMetadata(metadataID: String) async throws -> PlexMetadata {
        let cloud = try await resolvingAccountToken()
        let endpoint = Endpoint(
            path: "/library/metadata/\(metadataID)",
            queryItems: [
                URLQueryItem(name: "X-Plex-Token", value: cloud.plexTVToken),
                URLQueryItem(name: "includeGuids", value: "1")
            ],
            headers: cloud.plexTVHeaders
        )
        let (data, _) = try await http.send(endpoint, baseURL: Self.watchlistBase)
        do {
            guard let item = try JSONDecoder.plozz
                .decode(PlexMediaContainerResponse.self, from: data)
                .MediaContainer.Metadata?.first
            else { throw AppError.notFound }
            return item
        } catch let error as AppError {
            throw error
        } catch {
            PlozzLog.networking.error("Decoding Plex Discover metadata failed")
            throw AppError.decoding
        }
    }

    func discoverPerson(id: String) async throws -> PlexPersonRecord {
        let cloud = try await resolvingAccountToken()
        let endpoint = Endpoint(
            path: "/library/people/\(id)",
            queryItems: [URLQueryItem(name: "X-Plex-Token", value: cloud.plexTVToken)],
            headers: cloud.plexTVHeaders
        )
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await http.send(endpoint, baseURL: Self.watchlistBase)
        } catch {
            PersonDiagnostics.emit("plex.person.http id=\(id) result=SEND-THREW err=\(error)")
            throw error
        }
        _ = response
        PersonDiagnostics.emit(
            "plex.person id=\(id) bytes=\(data.count) "
            + "body=\(String(decoding: data.prefix(1200), as: UTF8.self))"
        )
        guard let record = try? JSONDecoder.plozz
            .decode(PlexPersonResponse.self, from: data)
            .MediaContainer.firstPerson
        else { throw AppError.notFound }
        return record
    }

    func setWatchlisted(_ on: Bool, metadataID: String) async throws {
        let cloud = try await resolvingAccountToken()
        let endpoint = Endpoint(
            method: .put,
            path: "/actions/\(on ? "addToWatchlist" : "removeFromWatchlist")",
            queryItems: [
                URLQueryItem(name: "ratingKey", value: metadataID),
                URLQueryItem(name: "X-Plex-Token", value: cloud.plexTVToken)
            ],
            headers: cloud.plexTVHeaders
        )
        let (data, response) = try await http.sendRaw(endpoint, baseURL: Self.watchlistBase)
        guard (200...299).contains(response.statusCode) else {
            let snippet = String(decoding: data.prefix(180), as: UTF8.self)
                .replacingOccurrences(of: "\n", with: " ")
            FanoutDiagnostics.emit(
                "plex.watchlist status=\(response.statusCode) on=\(on) body=\(snippet)"
            )
            throw Self.watchlistError(status: response.statusCode, headers: response)
        }
    }

    static func watchlistError(
        status: Int,
        headers: HTTPURLResponse
    ) -> WatchlistDestinationError {
        switch status {
        case 401, 403:
            return .authenticationRequired
        case 429:
            let retryAfter = (headers.value(forHTTPHeaderField: "Retry-After"))
                .flatMap(Double.init)
            return .rateLimited(retryAfter: retryAfter)
        case 400...499:
            return .permanent
        default:
            return .transient
        }
    }

    private static let watchlistSort = "watchlistedAt:desc"

    private enum WatchlistPageError: Error {
        case unsupportedSort
    }

    func watchlist() async throws -> [PlexMetadata] {
        let cloud = try await resolvingAccountToken()
        let items: [PlexMetadata]
        do {
            items = try await cloud.readWatchlist(sort: Self.watchlistSort)
        } catch WatchlistPageError.unsupportedSort {
            PlozzLog.networking.error(
                "Plex refused the watchlist sort; re-reading in the service's own order"
            )
            items = try await cloud.readWatchlist(sort: nil)
        }
        return try await cloud.fillingWatchlistDates(in: items)
    }

    /// Discover can sort by watchlistedAt but omit it from the results. The account's userState
    /// resource supplies the actual watchlist dates.
    private func fillingWatchlistDates(in items: [PlexMetadata]) async throws -> [PlexMetadata] {
        var result = items
        let missing: [(index: Int, key: String)] = items.enumerated().compactMap { index, item in
            guard item.watchlistedAt == nil,
                  let key = item.ratingKey ?? Self.watchlistMetadataID(fromGuid: item.guid),
                  !key.isEmpty, key.count <= 64, key.allSatisfy(\.isHexDigit) else { return nil }
            return (index, key)
        }
        for start in stride(from: 0, to: missing.count, by: 50) {
            try Task.checkCancellation()
            let batch = missing[start..<min(start + 50, missing.count)]
            let keys = batch.map(\.key).joined(separator: ",")
            let endpoint = Endpoint(path: "/library/metadata/\(keys)/userState", headers: plexTVHeaders)
            do {
                let (data, _) = try await http.send(endpoint, baseURL: Self.watchlistBase)
                let response = try JSONDecoder().decode(PlexWatchlistUserStateResponse.self, from: data)
                var dates: [String: Int] = [:]
                for state in response.MediaContainer.UserState {
                    if let date = state.watchlistedAt, date > 0 { dates[state.ratingKey] = date }
                }
                for item in batch { result[item.index].watchlistedAt = dates[item.key] }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled
                    || (error as? AppError)?.deniesLibraryAccess == true
                    || (error as? AppError) == .cancelled { throw error }
                PlozzLog.networking.error("Plex watchlist add dates unavailable; retaining list order for undated titles")
                break
            }
        }
        return result
    }

    private func readWatchlist(sort: String?) async throws -> [PlexMetadata] {
        let pageSize = 100
        let hardCap = 100
        var collected: [PlexMetadata] = []
        var seenIdentifiers: Set<String> = []
        var start = 0
        var expectedTotal: Int?

        for _ in 0..<hardCap {
            let container = try await watchlistPage(
                start: start,
                size: pageSize,
                sort: sort
            )
            let page = container.Metadata ?? []
            if let total = container.totalSize {
                guard total >= 0 else { throw AppError.invalidResponse }
                if let expectedTotal {
                    guard total == expectedTotal else {
                        throw AppError.invalidResponse
                    }
                } else {
                    expectedTotal = total
                }
            }
            if let size = container.size, size != page.count {
                throw AppError.invalidResponse
            }
            if let offset = container.offset, offset != start {
                throw AppError.invalidResponse
            }

            guard !page.isEmpty else {
                if let expectedTotal, start < expectedTotal {
                    throw AppError.invalidResponse
                }
                return collected
            }

            for item in page {
                let identifiers = Set(
                    [item.guid, item.ratingKey]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                )
                guard !identifiers.isEmpty,
                      seenIdentifiers.isDisjoint(with: identifiers) else {
                    throw AppError.invalidResponse
                }
                seenIdentifiers.formUnion(identifiers)
            }
            collected.append(contentsOf: page)
            start += page.count
            if let expectedTotal {
                guard start <= expectedTotal else {
                    throw AppError.invalidResponse
                }
                if start == expectedTotal { return collected }
            } else if page.count < pageSize {
                return collected
            }
        }
        throw AppError.invalidResponse
    }

    private func watchlistPage(
        start: Int,
        size: Int,
        sort: String?
    ) async throws -> PlexMediaContainer {
        let endpoint = Endpoint(
            path: "/library/sections/watchlist/all",
            queryItems: [
                URLQueryItem(name: "X-Plex-Token", value: plexTVToken),
                URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
                URLQueryItem(name: "X-Plex-Container-Size", value: String(size)),
            ] + (sort.map { [URLQueryItem(name: "sort", value: $0)] } ?? []) + [
                URLQueryItem(name: "includeGuids", value: "1"),
                // Plex silently ignores includeGuids when the includeFields
                // allowlist omits Guid.
                URLQueryItem(
                    name: "includeFields",
                    value: "title,type,year,thumb,art,guid,Guid,ratingKey,watchlistedAt,originallyAvailableAt"
                )
            ],
            headers: plexTVHeaders
        )
        let (data, response) = try await http.sendRaw(
            endpoint,
            baseURL: Self.watchlistBase
        )
        guard (200...299).contains(response.statusCode) else {
            if sort != nil, response.statusCode == 400 {
                throw WatchlistPageError.unsupportedSort
            }
            switch response.statusCode {
            case 401, 403:
                throw AppError.unauthorized
            case 404:
                throw AppError.notFound
            case 409:
                throw AppError.conflict
            case 429:
                throw AppError.rateLimited(
                    retryAfter: response.value(
                        forHTTPHeaderField: "Retry-After"
                    ).flatMap(Double.init)
                )
            default:
                throw AppError.invalidResponse
            }
        }
        do {
            return try JSONDecoder.plozz.decode(
                PlexMediaContainerResponse.self,
                from: data
            ).MediaContainer
        } catch {
            PlozzLog.networking.error("Decoding Plex watchlist failed")
            throw AppError.decoding
        }
    }

    // MARK: URLs

    func selectAudioStream(_ streamID: Int, partID: Int) async throws {
        let endpoint = Endpoint(
            method: .put,
            path: "/library/parts/\(partID)",
            queryItems: [
                URLQueryItem(name: "audioStreamID", value: String(streamID)),
                URLQueryItem(name: "allParts", value: "1")
            ],
            headers: headers
        )
        _ = try await send(endpoint)
        try Task.checkCancellation()
    }

    func lyricsText(forStreamKey key: String) async throws -> String? {
        let endpoint = Endpoint(
            path: key,
            queryItems: [URLQueryItem(name: "download", value: "1")],
            headers: headers
        )
        let (data, _) = try await send(endpoint)
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    func streamURL(forPartKey key: String) -> URL? {
        absoluteURL(serverPath: key, extraQuery: [URLQueryItem(name: "X-Plex-Token", value: token)])
    }

    func downloadURL(forPartKey key: String) -> URL? {
        absoluteURL(
            serverPath: key,
            extraQuery: [
                URLQueryItem(name: "download", value: "1"),
                URLQueryItem(name: "X-Plex-Token", value: token)
            ]
        )
    }

    func playbackURL(
        ratingKey: String,
        media: PlexMedia,
        part: PlexPart,
        sessionID: String,
        mediaIndex: Int = 0,
        partIndex: Int = 0,
        forceTranscode: Bool = false,
        streaming: StreamingPlaybackOptions? = nil,
        compatibleAudio: MediaTrack? = nil
    ) -> (url: URL, isTranscoding: Bool)? {
        if let streaming {
            let bitrate = media.bitrate.flatMap { value -> Int? in
                let (bits, overflow) = value.multipliedReportingOverflow(by: 1_000)
                return overflow ? nil : bits
            }
            let fits = streaming.quality.permitsOriginal(
                bitrate: bitrate, width: media.width, height: media.height
            )
            let unsupportedSelection = hybridEngineEnabled && compatibleAudio == nil
                && streaming.audioTrack?.codec.map(PlozzigenMediaFormats.supports(audioCodec:)) == false
            if !forceTranscode, !streaming.forceTranscoding, fits, !unsupportedSelection,
               canDirectPlay(media: media, part: part, compatibleAudio: compatibleAudio), let key = part.key,
               let direct = streamURL(forPartKey: key) { return (direct, false) }
            return transcodeURL(
                ratingKey: ratingKey, sessionID: sessionID, mediaIndex: mediaIndex,
                partIndex: partIndex, streaming: streaming,
                allowsStreamCopy: fits && !forceTranscode && !streaming.forceTranscoding
                    && canDirectStreamVideo(media: media, part: part),
                allowsAudioStreamCopy: Self.canDirectStreamAudio(
                    codec: streaming.audioTrack?.codec ?? media.audioCodec ?? ""
                )
            ).map { ($0, true) }
        }
        if forceTranscode {
            if let transcode = transcodeURL(
                ratingKey: ratingKey,
                sessionID: sessionID,
                mediaIndex: mediaIndex,
                partIndex: partIndex
            ) {
                return (transcode, true)
            }
            return nil
        }
        if canDirectPlay(media: media, part: part, compatibleAudio: compatibleAudio),
           let key = part.key, let direct = streamURL(forPartKey: key) {
            return (direct, false)
        }
        if let transcode = transcodeURL(
            ratingKey: ratingKey,
            sessionID: sessionID,
            mediaIndex: mediaIndex,
            partIndex: partIndex
        ) {
            return (transcode, true)
        }
        if let key = part.key, let direct = streamURL(forPartKey: key) {
            return (direct, false)
        }
        return nil
    }

    func transcodeURL(
        ratingKey: String,
        sessionID: String,
        mediaIndex: Int = 0,
        partIndex: Int = 0,
        streaming: StreamingPlaybackOptions? = nil,
        allowsStreamCopy: Bool = false,
        allowsAudioStreamCopy: Bool = false
    ) -> URL? {
        guard streaming?.quality.validationError == nil else { return nil }
        var query: [URLQueryItem] = [
            URLQueryItem(name: "path", value: "/library/metadata/\(ratingKey)"),
            URLQueryItem(name: "mediaIndex", value: String(mediaIndex)),
            URLQueryItem(name: "partIndex", value: String(partIndex)),
            URLQueryItem(name: "protocol", value: "hls"),
            URLQueryItem(name: "fastSeek", value: "1"),
            URLQueryItem(name: "directPlay", value: "0"),
            URLQueryItem(name: "directStream", value: "1"),
            URLQueryItem(name: "subtitleSize", value: "100"),
            URLQueryItem(name: "audioBoost", value: "100"),
            URLQueryItem(name: "location", value: "lan"),
            URLQueryItem(name: "autoAdjustQuality", value: "0"),
            URLQueryItem(name: "mediaBufferSize", value: "102400"),
            URLQueryItem(name: "session", value: sessionID),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: sessionID)
        ]
        for (name, value) in deviceProfile.headers(token: token) where name.hasPrefix("X-Plex-") {
            query.append(URLQueryItem(name: name, value: value))
        }
        let codecs = (streaming?.codec ?? .automatic).codecs(
            supportsHEVC: capabilities.allowedDirectPlayVideoCodecs.contains(.hevc)
        )
        let codecList = codecs.joined(separator: "%2C")
        var profile = "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4&videoCodec=\(codecList)&audioCodec=aac&subtitleCodec=webvtt&replace=true)"
        profile += "+add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt&replace=true)"
        query.append(.init(name: "X-Plex-Client-Profile-Name", value: "Generic"))
        if let streaming {
            func set(_ name: String, _ value: String) {
                query.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                query.append(.init(name: name, value: value))
            }
            let copiesVideo = allowsStreamCopy
                && (streaming.subtitlesOff || streaming.subtitleTrack?.isBitmapSubtitle != true)
            let copiesAudio = allowsStreamCopy && allowsAudioStreamCopy
                && (streaming.quality == .original || copiesVideo)
            set("directStream", copiesVideo ? "1" : "0")
            set("directStreamAudio", copiesAudio ? "1" : "0")
            set("hasMDE", "1")
            set("context", "streaming")
            set("transcodeSessionId", sessionID)
            set("location", SourceLocalityClassifier.classify(url: baseURL) == .local ? "lan" : "wan")
            if let bitrate = streaming.quality.videoBitrate,
               let width = streaming.quality.maximumWidth, let height = streaming.quality.maximumHeight {
                set("maxVideoBitrate", String(bitrate / 1_000))
                set("videoResolution", "\(width)x\(height)")
                set("audioBitrate", String(streaming.quality.audioBitrate / 1_000))
                if !copiesAudio {
                    set("audioChannelCount", "2")
                    profile += "+add-limitation(scope=videoAudioCodec&scopeName=*&type=upperBound&name=audio.bitrate&value=\(streaming.quality.audioBitrate / 1_000)&replace=true)"
                }
                profile += "+add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.width&value=\(width)&replace=true)"
                profile += "+add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.height&value=\(height)&replace=true)"
                profile += "+add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitrate&value=\(bitrate / 1_000)&replace=true)"
            }
            if let audio = streaming.audioTrack { set("audioStreamID", String(audio.id)) }
            if streaming.subtitlesOff {
                set("subtitleStreamID", "-1")
                set("subtitles", "none")
            } else if let subtitle = streaming.subtitleTrack {
                set("subtitleStreamID", String(subtitle.id))
                set("subtitles", subtitle.isBitmapSubtitle ? "burn" : "auto")
            }
        }
        query.append(.init(name: "X-Plex-Client-Profile-Extra", value: profile))
        return absoluteURL(serverPath: "/video/:/transcode/universal/start.m3u8", extraQuery: query)
    }

    func validateStreamingTranscode(
        url: URL, options: StreamingPlaybackOptions
    ) async throws -> (codec: DirectPlayVideoCodec, delivery: PlaybackDiagnostics.PlaybackMode) {
        try options.quality.validate()
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw StreamingQualityError.malformedResponse
        }
        let endpoint = Endpoint(
            path: "/video/:/transcode/universal/decision",
            queryItems: components.queryItems ?? [], headers: headers
        )
        let (data, response) = try await send(endpoint, preservingStatus: true)
        HandoffDiagnostics.emit("plex STREAM_DECISION http=\(response.statusCode)")
        switch response.statusCode {
        case 200..<300: break
        case 401: throw AppError.unauthorized
        case 403: throw StreamingQualityError.permissionDenied
        case 429: throw AppError.rateLimited(retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        default: throw StreamingQualityError.serverHTTP(response.statusCode)
        }
        let decision: PlexStreamingDecision
        do {
            decision = try JSONDecoder.plozz.decode(PlexStreamingDecisionResponse.self, from: data).MediaContainer
        } catch {
            HandoffDiagnostics.emit("plex STREAM_DECISION decode-failed bytes=\(data.count) json=\(response.mimeType == "application/json")")
            PlozzLog.playback.error("Unable to decode the Plex streaming decision.")
            throw StreamingQualityError.malformedResponse
        }
        let codec = try decision.validate(
            options: options, supportsHEVC: capabilities.allowedDirectPlayVideoCodecs.contains(.hevc),
            allowsStreamCopy: components.queryItems?.first { $0.name == "directStream" }?.value == "1",
            allowsAudioStreamCopy: components.queryItems?.first { $0.name == "directStreamAudio" }?.value == "1"
        )
        return (codec, decision.deliveryMode)
    }

    func pingStreamingTranscode(sessionID: String) async throws {
        try Task.checkCancellation()
        var pingHeaders = headers
        pingHeaders["X-Plex-Session-Identifier"] = sessionID
        pingHeaders["Cache-Control"] = "no-store"
        _ = try await send(Endpoint(
            path: "/video/:/transcode/universal/ping",
            queryItems: [.init(name: "session", value: sessionID)],
            headers: pingHeaders,
            redirectPolicy: .sameOrigin, allowsRequestCoalescing: false
        ))
        try Task.checkCancellation()
    }

    func stopStreamingTranscode(sessionID: String) async throws {
        try await Task.detached { [self] in
            _ = try await send(Endpoint(
                path: "/video/:/transcode/universal/stop",
                queryItems: [.init(name: "session", value: sessionID)],
                headers: headers, allowsRequestCoalescing: false
            ))
        }.value
    }

    func imageURL(path: String?, maxWidth: Int?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if let absolute = URL(string: path), absolute.scheme != nil { return absolute }
        guard let width = maxWidth else {
            return absoluteURL(serverPath: path, extraQuery: [URLQueryItem(name: "X-Plex-Token", value: token)])
        }
        let height = Int(Double(width) * 1.5)
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/photo/:/transcode"
        // Plex's photo transcoder authenticates its inner request separately. Encode the
        // inner URL with its own token so the two query strings stay distinct.
        guard var source = URLComponents(string: path), source.host == nil, !path.hasPrefix("//"),
              let encodedToken = token.addingPercentEncoding(withAllowedCharacters: .plexQueryValueAllowed)
        else { return nil }
        let tokenItem = URLQueryItem(name: "X-Plex-Token", value: encodedToken)
        source.fragment = nil
        source.percentEncodedQueryItems = (source.percentEncodedQueryItems ?? []).filter {
            $0.name.removingPercentEncoding?.caseInsensitiveCompare(tokenItem.name) != .orderedSame
        } + [tokenItem]
        guard let encodedInner = source.string?.addingPercentEncoding(withAllowedCharacters: .plexQueryValueAllowed)
        else { return nil }
        components.percentEncodedQueryItems = [
            URLQueryItem(name: "width", value: String(width)),
            URLQueryItem(name: "height", value: String(height)),
            URLQueryItem(name: "minSize", value: "0"),
            URLQueryItem(name: "upscale", value: "0"),
            URLQueryItem(name: "url", value: encodedInner),
            tokenItem
        ]
        return components.url
    }

    // MARK: Direct-play capability

    /// AVFoundation cannot reliably seek raw transport stream files on tvOS. Plex's HLS
    /// playlist provides a seekable index.
    private static let directPlayContainers: Set<String> = ["mp4", "m4v", "mov"]

    private static let alwaysDecodableAudioCodecs: Set<String> = ["aac", "mp3", "alac", "flac"]

    static func canDirectStreamAudio(codec: String) -> Bool {
        let codec = codec.lowercased()
        return alwaysDecodableAudioCodecs.contains(codec) || ["ac3", "eac3", "ec3"].contains(codec)
    }

    func canDirectPlayLiveTV(videoCodec: String?, audioCodec: String?) -> Bool {
        guard let videoCodec, let audioCodec,
              let codec = Self.directPlayVideoCodec(forPlexCodec: videoCodec),
              codec == .h264 || codec == .hevc else { return false }
        return capabilities.allowedDirectPlayVideoCodecs.contains(codec)
            && Self.canDirectStreamAudio(codec: audioCodec)
    }

    private func canDirectStreamVideo(media: PlexMedia, part: PlexPart) -> Bool {
        let stream = part.Stream?.first { $0.streamType == 1 }
        guard let codec = Self.directPlayVideoCodec(forPlexCodec: (media.videoCodec ?? stream?.codec ?? "").lowercased()),
              codec == .h264 || codec == .hevc,
              capabilities.allowedDirectPlayVideoCodecs.contains(codec),
              !Self.isInterlaced(stream) else { return false }
        return canDirectPlayVideoRange(part: part)
    }

    private func selectedAudioStream(in part: PlexPart) -> PlexStream? {
        part.Stream?.first { $0.streamType == 2 && $0.selected == true }
            ?? part.Stream?.first { $0.streamType == 2 }
    }

    func compatibleAudio(
        media: PlexMedia, part: PlexPart, tracks: [MediaTrack], preferred: MediaTrack?, explicit: Bool
    ) -> MediaTrack? {
        guard hybridEngineEnabled, let selected = selectedAudioStream(in: part),
              let original = preferred ?? tracks.first(where: { $0.id == (selected.index ?? selected.id) }),
              let codecOfOriginal = original.codec ?? selected.codec ?? media.audioCodec, !codecOfOriginal.isEmpty,
              !PlozzigenMediaFormats.supports(audioCodec: codecOfOriginal) ||
                (selected.codec ?? media.audioCodec).map(PlozzigenMediaFormats.supports(audioCodec:)) == false
        else { return nil }
        return tracks.first { track in
            guard let codec = track.codec, PlozzigenMediaFormats.supports(audioCodec: codec),
                  part.Stream?.contains(where: {
                      $0.streamType == 2 && $0.index == track.id && $0.key == nil
                  }) == true else { return false }
            if explicit || PlozzigenMediaFormats.supports(audioCodec: codecOfOriginal) { return track.id == original.id }
            return AudioLanguagePolicy.trackLanguage(track) == AudioLanguagePolicy.trackLanguage(original)
                && track.isCommentary == original.isCommentary
                && track.isVisualImpaired == original.isVisualImpaired
                && track.isHearingImpaired == original.isHearingImpaired
        }
    }

    func canDirectPlay(media: PlexMedia, part: PlexPart, compatibleAudio: MediaTrack? = nil) -> Bool {
        let container = (media.container ?? part.container ?? Self.containerExtension(fromKey: part.key))?.lowercased()
        guard let container else { return false }
        let videoStream = part.Stream?.first(where: { $0.streamType == 1 })
        if hybridEngineEnabled {
            guard PlozzigenMediaFormats.supports(container: container) else { return false }
            if let video = media.videoCodec ?? videoStream?.codec, !video.isEmpty,
               !PlozzigenMediaFormats.supports(videoCodec: video) { return false }
            if let audio = compatibleAudio?.codec ?? selectedAudioStream(in: part)?.codec ?? media.audioCodec, !audio.isEmpty,
               !PlozzigenMediaFormats.supports(audioCodec: audio) { return false }
            return true
        }
        guard Self.directPlayContainers.contains(container),
              !Self.isInterlaced(videoStream) else { return false }
        if let video = media.videoCodec?.lowercased() {
            guard let mapped = Self.directPlayVideoCodec(forPlexCodec: video),
                  capabilities.allowedDirectPlayVideoCodecs.contains(mapped) else { return false }
        }
        if let audio = media.audioCodec?.lowercased(), !canDirectPlayAudio(codec: audio) {
            return false
        }
        return canDirectPlayVideoRange(part: part)
    }

    static func directPlayVideoCodec(forPlexCodec codec: String) -> DirectPlayVideoCodec? {
        switch codec {
        case "h264", "avc": return .h264
        case "hevc", "h265": return .hevc
        case "av1", "av01": return .av1
        default: return nil
        }
    }

    private func canDirectPlayAudio(codec: String) -> Bool {
        if Self.alwaysDecodableAudioCodecs.contains(codec) { return true }
        guard let passthrough = Self.passthroughAudioCodec(forPlexCodec: codec) else { return false }
        return capabilities.allowedPassthroughAudioCodecs.contains(passthrough)
    }

    static func passthroughAudioCodec(forPlexCodec codec: String) -> PassthroughAudioCodec? {
        switch codec {
        case "ac3": return .ac3
        case "eac3", "ec3": return .eac3
        case "dts", "dca": return .dts
        case "dts-hd", "dtshd", "dca-ma": return .dtsHD
        default: return nil
        }
    }

    static func isInterlaced(_ stream: PlexStream?) -> Bool {
        guard let scanType = stream?.scanType?.lowercased(), !scanType.isEmpty else { return false }
        return scanType.contains("interlac")
    }

    private func canDirectPlayVideoRange(part: PlexPart) -> Bool {
        guard let video = part.Stream?.first(where: { $0.streamType == 1 }) else { return true }
        let allowed = Set(capabilities.allowedHDRRanges)

        if video.DOVIPresent == true {
            guard let profile = video.DOVIProfile else { return false }
            guard profile == 5 || profile == 8 else { return false }
            let doviRanges: Set<HDRRange> = [.dolbyVision, .dolbyVisionWithHDR10, .dolbyVisionWithHLG, .dolbyVisionWithSDR]
            return !allowed.isDisjoint(with: doviRanges)
        }

        switch video.colorTrc?.lowercased() {
        case "smpte2094-40":
            return allowed.contains(.hdr10Plus)
        case "smpte2084", "pq":
            return allowed.contains(.hdr10)
        case "arib-std-b67", "hlg":
            return allowed.contains(.hlg)
        default:
            return true
        }
    }

    static func containerExtension(fromKey key: String?) -> String? {
        guard let key,
              let lastSegment = key.split(separator: "/").last,
              lastSegment.contains("."),
              let ext = lastSegment.split(separator: ".").last else { return nil }
        return String(ext)
    }

    // MARK: Helpers

    private func containerQuery(start: Int, size: Int) -> [URLQueryItem] {
        [
            URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
            URLQueryItem(name: "X-Plex-Container-Size", value: String(size)),
            URLQueryItem(name: "includeGuids", value: "1")
        ]
    }

    private static func sortQuery(for sort: CoreModels.SortDescriptor) throws -> String {
        let field: String
        switch sort.field {
        case .name:
            field = "titleSort"
        case .dateAdded:
            field = "addedAt"
        case .lastEpisodeDateAdded:
            // Ascending episode.addedAt selects each show's earliest addition, not the
            // reverse order of its latest additions.
            guard sort.direction == .descending else { throw AppError.invalidResponse }
            field = "episode.addedAt"
        case .releaseDate:
            field = "originallyAvailableAt"
        case .communityRating:
            field = "audienceRating"
        case .runtime:
            field = "duration"
        case .random:
            return "random"
        case .year: field = "year"
        case .criticRating: field = "rating"
        case .userRating: field = "userRating"
        case .contentRating: field = "contentRating"
        case .plays: field = "viewCount"
        case .lastPlayed: field = "lastViewedAt"
        case .progress: throw AppError.invalidResponse
        }
        let direction = (sort.direction == .ascending) ? "asc" : "desc"
        return "\(field):\(direction)"
    }

    private func absoluteURL(serverPath path: String, extraQuery: [URLQueryItem]) -> URL? {
        if let absolute = URL(string: path), absolute.scheme != nil { return absolute }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        if let pathComponents = URLComponents(string: path) {
            components.path = basePath + pathComponents.path
            components.queryItems = (pathComponents.queryItems ?? []) + extraQuery
        } else {
            components.path = basePath + path
            components.queryItems = extraQuery
        }
        return components.url
    }
}

private extension CharacterSet {
    static let plexQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()
}
