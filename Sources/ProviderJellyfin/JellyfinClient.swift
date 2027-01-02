import Foundation
import CoreModels
import CoreNetworking
import Synchronization

public struct JellyfinClient: Sendable {
    private final class CatalogDialect: Sendable {
        let isRemux = Mutex(false)
    }
    private let catalogDialect = CatalogDialect()
    var isRemuxCatalog: Bool { catalogDialect.isRemux.withLock { $0 } }
    private let savedBaseURL: URL
    public var baseURL: URL { addressResolver?.current ?? savedBaseURL }
    let addressResolver: ServerAddressResolver?
    let embyConnectionToken: EmbyConnectionToken?
    public let deviceProfile: JellyfinDeviceProfile
    public let providerKind: ProviderKind
    private let token: String?
    private let http: HTTPClient
    /// Isolate user-blocking detail requests from background enrichment so they do not queue
    /// behind the shared connection pool.
    private let interactiveHTTP: HTTPClient
    private let capabilityProfile: JellyfinCapabilityProfile
    private let reachability: ReachabilityLatch
    private let playbackRequests: PlaybackInfoRequestCoordinator
    private let playbackServerKey: String
    private let inventoryScope = UUID()
    let userViewRequests = JellyfinDiscoveryRequests<[BaseItemDto]>()
    private let extraMetadataRequests = JellyfinDiscoveryRequests<BaseItemDto>()
    private let recommendationRequests = JellyfinRecommendationRequests()
    // Unlike Jellyfin, Emby omits release metadata unless requested explicitly.
    private static let homeRowSortFields = "SortName,DateCreated,ProductionYear,PremiereDate"

    private var seriesCountField: String {
        providerKind == .jellyfin && SeriesSpecialsIndex.shouldLoad ? ",RecursiveItemCount" : ""
    }

    public init(
        baseURL: URL,
        deviceProfile: JellyfinDeviceProfile,
        providerKind: ProviderKind = .jellyfin,
        token: String? = nil,
        http: HTTPClient = URLSessionHTTPClient(),
        interactiveHTTP: HTTPClient? = nil,
        embyConnectionToken: (@Sendable () async throws -> String)? = nil,
        capabilityProfile: JellyfinCapabilityProfile = .detected(),
        serverID: String? = nil,
        alternateURLs: [URL] = [],
        addressProbe: any HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery),
        playbackRequests: PlaybackInfoRequestCoordinator = .shared
    ) {
        self.playbackRequests = playbackRequests
        self.playbackServerKey = "\(providerKind.rawValue)|\(serverID ?? baseURL.absoluteString)"
        let latch = ReachabilityLatch()
        let connectionToken = embyConnectionToken.map(EmbyConnectionToken.init)
        self.embyConnectionToken = connectionToken
        let resolver: ServerAddressResolver?
        if let serverID {
            resolver = ServerAddressResolver(baseURL: baseURL, alternatives: alternateURLs,
                                             verifiedCandidatesOnly: connectionToken != nil) { url in
                if connectionToken != nil, !Self.permitsEmbyConnectCredentials(at: url) { throw AppError.conflict }
                try await Self.verifyAddress(url, serverID: serverID, http: addressProbe)
            }
        } else {
            resolver = nil
        }
        addressResolver = resolver
        func routed(_ transport: any HTTPClient) -> any HTTPClient {
            let routed: any HTTPClient
            if let resolver { routed = ServerAddressHTTPClient(wrapped: transport, resolver: resolver) }
            else { routed = transport }
            guard let connectionToken else { return routed }
            // Resolve the grant first so an address edit during exchange cannot reuse a
            // stale route.
            return EmbyConnectionHTTPClient(transport: routed, device: deviceProfile, token: connectionToken)
        }
        // A saved LAN address is not proof of reachability. Only a responding server should
        // outrank a reachable remote copy.
        let observedHTTP = ReachabilityObservingHTTPClient(wrapped: routed(http), latch: latch)
        self.savedBaseURL = baseURL
        self.deviceProfile = deviceProfile
        self.providerKind = providerKind
        self.token = token
        self.reachability = latch
        self.http = observedHTTP
        // Without a dedicated foreground pool, use the injected transport for detail
        // requests too. Never bypass a caller's stub.
        self.interactiveHTTP = interactiveHTTP.map { transport in
            ReachabilityObservingHTTPClient(wrapped: routed(transport), latch: latch)
        } ?? observedHTTP
        self.capabilityProfile = capabilityProfile
    }

    /// Preserve wrapped transports and confirmed reachability across token refresh.
    private init(
        preserving reachability: ReachabilityLatch,
        baseURL: URL,
        deviceProfile: JellyfinDeviceProfile,
        providerKind: ProviderKind,
        token: String?,
        http: HTTPClient,
        interactiveHTTP: HTTPClient,
        capabilityProfile: JellyfinCapabilityProfile,
        addressResolver: ServerAddressResolver?,
        embyConnectionToken: EmbyConnectionToken?,
        playbackRequests: PlaybackInfoRequestCoordinator,
        playbackServerKey: String
    ) {
        self.playbackRequests = playbackRequests
        self.playbackServerKey = playbackServerKey
        self.savedBaseURL = baseURL
        self.addressResolver = addressResolver
        self.embyConnectionToken = embyConnectionToken
        self.deviceProfile = deviceProfile
        self.providerKind = providerKind
        self.token = token
        self.reachability = reachability
        self.http = http
        self.interactiveHTTP = interactiveHTTP
        self.capabilityProfile = capabilityProfile
    }

    public var hasConfirmedReachableConnection: Bool {
        if let addressResolver { return addressResolver.confirmed != nil }
        return reachability.isConfirmed
    }

    public static func permitsEmbyConnectCredentials(at url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return false }
        return parts.scheme == "https" || (parts.scheme == "http" && SourceLocalityClassifier.classify(url: url) == .local)
    }

    public static func verifyAddress(
        _ url: URL, serverID: String,
        http: any HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery)
    ) async throws {
        let info = try await http.decode(
            PublicSystemInfo.self,
            from: Endpoint(path: "/System/Info/Public", redirectPolicy: .sameOrigin),
            baseURL: url
        )
        guard !serverID.isEmpty, info.Id == serverID else { throw AppError.conflict }
    }

    public func authenticated(token: String) -> JellyfinClient {
        JellyfinClient(
            preserving: reachability,
            baseURL: savedBaseURL,
            deviceProfile: deviceProfile,
            providerKind: providerKind,
            token: token,
            http: http,
            interactiveHTTP: interactiveHTTP,
            capabilityProfile: capabilityProfile,
            addressResolver: addressResolver,
            embyConnectionToken: embyConnectionToken,
            playbackRequests: playbackRequests,
            playbackServerKey: playbackServerKey
        )
    }

    // MARK: Header

    private var authHeaders: [String: String] {
        ["Authorization": deviceProfile.authorizationHeaderValue(token: token)]
    }

    /// Naming the app splits Emby playback from its control socket if it signed in under another name.
    private var playbackSessionHeaders: [String: String] {
        ["Authorization": deviceProfile.authorizationHeaderValue(token: token, namesClient: providerKind != .emby)]
    }

    // MARK: System

    public func publicSystemInfo() async throws -> MediaServer {
        let endpoint = Endpoint(path: "/System/Info/Public")
        let (info, response) = try await http.decodeResponse(
            PublicSystemInfo.self, from: endpoint, baseURL: baseURL
        )
        let resolvedURL = try ServerURLNormalizer.resolvedBaseURL(
            requested: baseURL, responseURL: response.url, endpointPath: endpoint.path
        )
        return MediaServer(
            id: info.Id ?? resolvedURL.absoluteString,
            name: info.ServerName ?? resolvedURL.host ?? "\(providerKind.displayName) Server",
            baseURL: resolvedURL,
            provider: providerKind,
            version: info.Version
        )
    }

    // MARK: Quick Connect

    public func quickConnectEnabled() async throws -> Bool {
        let endpoint = Endpoint(path: "/QuickConnect/Enabled", headers: authHeaders)
        do {
            return try await http.decode(Bool.self, from: endpoint, baseURL: baseURL)
        } catch AppError.notFound {
            return false
        }
    }

    public func quickConnectInitiate() async throws -> QuickConnectChallenge {
        let endpoint = Endpoint(method: .post, path: "/QuickConnect/Initiate", headers: authHeaders)
        do {
            let dto = try await http.decode(QuickConnectResultDTO.self, from: endpoint, baseURL: baseURL)
            return QuickConnectChallenge(secret: dto.Secret, userCode: dto.Code, isAuthenticated: dto.Authenticated)
        } catch AppError.unauthorized {
            throw AppError.quickConnectUnavailable
        }
    }

    /// A forgotten Quick Connect secret means the challenge expired.
    public func quickConnectState(secret: String) async throws -> QuickConnectChallenge {
        let endpoint = Endpoint(
            path: "/QuickConnect/Connect",
            queryItems: [URLQueryItem(name: "secret", value: secret)],
            headers: authHeaders
        )
        do {
            let dto = try await http.decode(QuickConnectResultDTO.self, from: endpoint, baseURL: baseURL)
            return QuickConnectChallenge(secret: dto.Secret, userCode: dto.Code, isAuthenticated: dto.Authenticated)
        } catch AppError.notFound {
            throw AppError.quickConnectExpired
        }
    }

    public func authenticate(withSecret secret: String) async throws -> (token: String, userID: String, userName: String, serverID: String?) {
        var endpoint = Endpoint(method: .post, path: "/Users/AuthenticateWithQuickConnect", headers: authHeaders)
        endpoint = try endpoint.jsonBody(AuthenticateWithQuickConnectBody(Secret: secret))
        let dto = try await http.decode(AuthenticationResultDTO.self, from: endpoint, baseURL: baseURL)
        return (dto.AccessToken, dto.User.Id, dto.User.Name, dto.ServerId)
    }

    /// Password login is available when Quick Connect is disabled. Treat 401 and 403 as
    /// rejected credentials.
    public func authenticate(username: String, password: String) async throws -> (token: String, userID: String, userName: String, serverID: String?) {
        var endpoint = Endpoint(method: .post, path: "/Users/AuthenticateByName", headers: authHeaders)
        endpoint = try endpoint.jsonBody(AuthenticateByNameBody(Username: username, Pw: password))
        do {
            let dto = try await http.decode(AuthenticationResultDTO.self, from: endpoint, baseURL: baseURL)
            return (dto.AccessToken, dto.User.Id, dto.User.Name, dto.ServerId)
        } catch AppError.unauthorized {
            throw AppError.invalidCredentials
        }
    }

    // MARK: Items

    func homeDisplayPreferences(userID: String) async throws -> HomeDisplayPreferencesDto {
        let endpoint = Endpoint(
            path: "/DisplayPreferences/usersettings",
            queryItems: [
                URLQueryItem(name: "userId", value: userID),
                // Jellyfin Web still uses the legacy Emby client identifier.
                URLQueryItem(name: "client", value: "emby")
            ],
            headers: authHeaders
        )
        return try await http.decode(HomeDisplayPreferencesDto.self, from: endpoint, baseURL: baseURL)
    }

    func hideFromResume(userID: String, itemID: String) async throws {
        try await WatchMutationDeliveryAuthorization.check()
        _ = try await http.send(Endpoint(
            method: .post, path: "/Users/\(userID)/Items/\(itemID)/HideFromResume",
            queryItems: [URLQueryItem(name: "Hide", value: "true")], headers: authHeaders
        ), baseURL: baseURL)
    }

    func nativeHomeSections(userID: String) async throws -> [EmbyHomeSectionDto] {
        try await http.decode(
            [EmbyHomeSectionDto].self,
            from: Endpoint(path: "/Users/\(userID)/HomeSections", headers: authHeaders),
            baseURL: baseURL
        )
    }

    func nativeHomeItems(
        userID: String, sectionID: String, limit: Int, parentID: String?
    ) async throws -> [BaseItemDto] {
        if limit == Int.max {
            return try await exhaustiveItems { startIndex, pageSize in
                try await nativeHomeItemsPage(
                    userID: userID, sectionID: sectionID, startIndex: startIndex,
                    limit: pageSize, parentID: parentID
                )
            }
        }
        return try await nativeHomeItemsPage(
            userID: userID, sectionID: sectionID, startIndex: 0, limit: limit, parentID: parentID
        ).Items
    }

    private func nativeHomeItemsPage(
        userID: String, sectionID: String, startIndex: Int, limit: Int, parentID: String?
    ) async throws -> ItemsResponse {
        // A section ID must be a single path component, never a server-supplied URL or
        // query.
        guard !sectionID.isEmpty, !sectionID.contains("/"),
              sectionID != ".", sectionID != ".." else { throw AppError.invalidResponse }
        // Let Emby choose section filters. Overriding them can turn an audio section into a
        // duplicate video row.
        var query = [
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "Fields", value: "Overview,OriginalTitle,PrimaryImageAspectRatio,ProviderIds,\(Self.homeRowSortFields)")
        ]
        if let parentID { query.append(URLQueryItem(name: "ParentId", value: parentID)) }
        return try await http.decode(
            ItemsResponse.self,
            from: Endpoint(
                path: "/Users/\(userID)/Sections/\(sectionID)/Items",
                queryItems: query, headers: authHeaders
            ),
            baseURL: baseURL
        )
    }

    func activeHomeRecordings(userID: String, limit: Int) async throws -> [BaseItemDto] {
        let endpoint = Endpoint(
            path: "/LiveTv/Recordings",
            queryItems: [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "IsInProgress", value: "true"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
                URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,ProviderIds,\(Self.homeRowSortFields)")
            ],
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
    }

    func userViews(userID: String) async throws -> [BaseItemDto] {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Views",
            queryItems: [URLQueryItem(name: "IncludeExternalContent", value: "false")],
            headers: authHeaders,
            allowsRequestCoalescing: true
        )
        return try await userViewRequests.run(key: userID) {
            let views = try await http.decode(UserViewsResponse.self, from: endpoint, baseURL: baseURL).Items
            if providerKind == .jellyfin, views.contains(where: { $0.Remux != nil }) {
                catalogDialect.isRemux.withLock { $0 = true }
            }
            return views
        }
    }

    func resumeItems(userID: String, limit: Int, parentID: String? = nil) async throws -> [BaseItemDto] {
        let items: [BaseItemDto]
        if limit == Int.max {
            items = try await exhaustiveItems { startIndex, pageSize in
                return try await resumeItemsPage(
                    userID: userID,
                    startIndex: startIndex,
                    limit: pageSize,
                    parentID: parentID
                )
            }
        } else {
            items = try await resumeItemsPage(
                userID: userID,
                startIndex: nil,
                limit: limit,
                parentID: parentID
            ).Items
        }
        return items.filter { $0.Type != "TvChannel" }
    }

    private func resumeItemsPage(
        userID: String,
        startIndex: Int?,
        limit: Int,
        parentID: String?
    ) async throws -> ItemsResponse {
        var queryItems = [
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "MediaTypes", value: "Video"),
            URLQueryItem(name: "Fields", value: "Overview,OriginalTitle,PrimaryImageAspectRatio,ProviderIds,\(Self.homeRowSortFields)")
        ]
        if let startIndex {
            queryItems.append(URLQueryItem(name: "StartIndex", value: String(startIndex)))
            queryItems.append(URLQueryItem(name: "EnableTotalRecordCount", value: "true"))
        }
        if let parentID {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items/Resume",
            queryItems: queryItems,
            headers: authHeaders,
            allowsRequestCoalescing: true
        )
        return try await HTTPResponseDiagnostics.$route.withValue(.resumeItems) {
            try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
        }
    }

    /// Next Up complements in-progress Resume without rewatching. Include resumable episodes
    /// for series queries because some servers cannot scope Resume correctly.
    func nextUpItems(
        userID: String, limit: Int, parentID: String? = nil, seriesID: String? = nil
    ) async throws -> [BaseItemDto] {
        if limit > 100 {
            return try await exhaustiveItems(limit: limit) { startIndex, pageSize in
                return try await nextUpItemsPage(
                    userID: userID,
                    startIndex: startIndex,
                    limit: pageSize,
                    parentID: parentID,
                    seriesID: seriesID
                )
            }
        }
        return try await nextUpItemsPage(
            userID: userID,
            startIndex: nil,
            limit: limit,
            parentID: parentID,
            seriesID: seriesID
        ).Items
    }

    private func nextUpItemsPage(
        userID: String,
        startIndex: Int?,
        limit: Int,
        parentID: String?,
        seriesID: String?
    ) async throws -> ItemsResponse {
        var queryItems = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "MediaTypes", value: "Video"),
            URLQueryItem(name: "EnableResumable", value: seriesID == nil ? "false" : "true"),
            URLQueryItem(name: "EnableRewatching", value: "false"),
            URLQueryItem(name: "Fields", value: "Overview,PrimaryImageAspectRatio,ProviderIds,\(Self.homeRowSortFields)")
        ]
        if let startIndex {
            queryItems.append(URLQueryItem(name: "StartIndex", value: String(startIndex)))
            queryItems.append(URLQueryItem(name: "EnableTotalRecordCount", value: "true"))
        }
        if let parentID {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        if let seriesID {
            queryItems.append(URLQueryItem(name: "SeriesId", value: seriesID))
        }
        let endpoint = Endpoint(
            path: "/Shows/NextUp",
            queryItems: queryItems,
            headers: authHeaders,
            allowsRequestCoalescing: true
        )
        return try await HTTPResponseDiagnostics.$route.withValue(.nextUp) {
            try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
        }
    }

    /// Short pages need not be final. Advance by actual count, require an empty page without a
    /// total and reject repeated or stalled pages.
    private func exhaustiveItems(
        limit: Int = .max,
        page: (Int, Int) async throws -> ItemsResponse
    ) async throws -> [BaseItemDto] {
        let pageSize = 100
        var collected: [BaseItemDto] = []
        var seenIDs: Set<String> = []
        var startIndex = 0
        var expectedTotal: Int?

        while true {
            try Task.checkCancellation()
            let requestedCount = min(pageSize, limit - collected.count)
            let response = try await page(startIndex, requestedCount)
            guard response.Items.count <= requestedCount else {
                throw AppError.invalidResponse
            }
            if let total = response.TotalRecordCount {
                guard total >= 0 else { throw AppError.invalidResponse }
                if let expectedTotal {
                    guard total == expectedTotal else {
                        throw AppError.invalidResponse
                    }
                } else {
                    expectedTotal = total
                }
            }

            guard !response.Items.isEmpty else {
                if let expectedTotal, collected.count < expectedTotal {
                    throw AppError.invalidResponse
                }
                return collected
            }
            for item in response.Items {
                guard !item.Id.isEmpty, seenIDs.insert(item.Id).inserted else {
                    throw AppError.invalidResponse
                }
            }
            collected.append(contentsOf: response.Items)
            if let expectedTotal {
                guard collected.count <= expectedTotal else {
                    throw AppError.invalidResponse
                }
                if collected.count == expectedTotal {
                    return collected
                }
            }

            if collected.count == limit { return collected }
            let (nextStart, overflow) = startIndex.addingReportingOverflow(response.Items.count)
            guard !overflow, nextStart > startIndex else {
                throw AppError.invalidResponse
            }
            startIndex = nextStart
        }
    }

    /// Home needs only exact series IDs and external IDs. Continue Watching also needs user
    /// data for Next Up recency.
    func seriesMetadata(
        userID: String, seriesIDs: [String], includeUserData: Bool = true, includeClassification: Bool = false
    ) async throws -> [BaseItemDto] {
        let uniqueIDs = Array(Set(seriesIDs.filter { !$0.isEmpty })).sorted()
        guard !uniqueIDs.isEmpty else { return [] }

        let batchSize = 50
        var result: [BaseItemDto] = []
        var seenIDs: Set<String> = []
        for start in stride(from: 0, to: uniqueIDs.count, by: batchSize) {
            try Task.checkCancellation()
            let end = min(start + batchSize, uniqueIDs.count)
            let batch = Array(uniqueIDs[start..<end])
            let endpoint = Endpoint(
                path: "/Users/\(userID)/Items",
                queryItems: [
                    URLQueryItem(name: "Ids", value: batch.joined(separator: ",")),
                    URLQueryItem(name: "IncludeItemTypes", value: "Series"),
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "Limit", value: String(batch.count)),
                    URLQueryItem(name: "Fields", value: includeClassification ? "ProviderIds,Genres,Tags" : "ProviderIds"),
                    URLQueryItem(name: "EnableImages", value: "false"),
                    URLQueryItem(name: "EnableUserData", value: String(includeUserData)),
                    URLQueryItem(name: "EnableTotalRecordCount", value: "false")
                ],
                headers: authHeaders
            )
            let items = try await http.decode(
                ItemsResponse.self,
                from: endpoint,
                baseURL: baseURL
            ).Items
            let requestedIDs = Set(batch)
            for item in items where requestedIDs.contains(item.Id) && seenIDs.insert(item.Id).inserted {
                result.append(item)
            }
        }
        return result
    }

    /// Missing series LastPlayedDate is not proof of inactivity. Check the latest episode in
    /// that exact series.
    func lastPlayedEpisode(userID: String, seriesID: String) async throws -> BaseItemDto? {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "ParentId", value: seriesID),
                URLQueryItem(name: "IncludeItemTypes", value: "Episode"),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "SortBy", value: "DatePlayed"),
                URLQueryItem(name: "SortOrder", value: "Descending"),
                URLQueryItem(name: "Limit", value: "1"),
                URLQueryItem(name: "EnableImages", value: "false"),
                URLQueryItem(name: "EnableUserData", value: "true"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "false")
            ],
            headers: authHeaders
        )
        let items = try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
        return items.first { $0.Type == "Episode" && $0.SeriesId == seriesID }
    }

    /// Return whole titles across libraries rather than one result per episode featuring the
    /// person.
    func itemsWithPerson(
        userID: String,
        personID: String,
        limit: Int,
        parentID: String? = nil,
        includeCredits: Bool = false
    ) async throws -> [BaseItemDto] {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "PersonIds", value: personID),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series"),
                URLQueryItem(name: "SortBy", value: "PremiereDate,SortName"),
                URLQueryItem(name: "SortOrder", value: "Descending"),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
                URLQueryItem(name: "Fields", value: "Overview,OriginalTitle,ProviderIds" + seriesCountField + (includeCredits ? ",People" : ""))
            ] + (parentID.map { [URLQueryItem(name: "ParentId", value: $0)] } ?? []),
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
    }

    func itemsWithPersonNamed(
        userID: String,
        name: String,
        limit: Int
    ) async throws -> [BaseItemDto] {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "Person", value: name),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series"),
                URLQueryItem(name: "SortBy", value: "PremiereDate,SortName"),
                URLQueryItem(name: "SortOrder", value: "Descending"),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: "Overview,OriginalTitle,ProviderIds" + seriesCountField)
            ],
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
    }

    /// Pass the raw name. URLComponents encodes the path, so pre-encoding would escape spaces
    /// twice.
    func personNamed(_ name: String) async throws -> BaseItemDto {
        let endpoint = Endpoint(
            path: "/Persons/\(name)",
            queryItems: [URLQueryItem(name: "Fields", value: "Overview")],
            headers: authHeaders
        )
        return try await http.decode(BaseItemDto.self, from: endpoint, baseURL: baseURL)
    }

    func matchingPeople(_ name: String, userID: String, limit: Int) async throws -> [BaseItemDto] {
        let endpoint = Endpoint(path: "/Persons", queryItems: [
            URLQueryItem(name: "UserId", value: userID), URLQueryItem(name: "SearchTerm", value: name),
            URLQueryItem(name: "Fields", value: "ProviderIds"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
            URLQueryItem(name: "Limit", value: String(limit))
        ], headers: authHeaders)
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
    }

    private static let latestVideoTypes = ["Movie", "Series", "Season", "Episode", "Video"]

    func latestCandidateCount(userID: String, parentID: String?, videoOnly: Bool) async throws -> Int {
        let response = try await items(
            userID: userID, parentID: parentID, includeItemTypes: videoOnly ? Self.latestVideoTypes : [],
            recursive: true, startIndex: 0, limit: 1, sort: .default
        )
        guard response.Items.count <= 1, let count = response.TotalRecordCount, count >= response.Items.count else {
            throw AppError.invalidResponse
        }
        return count
    }

    func latestItems(
        userID: String, limit: Int, parentID: String? = nil, videoOnly: Bool = false
    ) async throws -> [BaseItemDto] {
        var queryItems = [
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: "Overview,OriginalTitle,ProviderIds,\(Self.homeRowSortFields)" + seriesCountField)
        ]
        if let parentID {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        if videoOnly {
            queryItems.append(URLQueryItem(name: "IncludeItemTypes", value: Self.latestVideoTypes.joined(separator: ",")))
        }
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items/Latest",
            queryItems: queryItems,
            headers: authHeaders,
            allowsRequestCoalescing: true
        )
        return try await http.decode([BaseItemDto].self, from: endpoint, baseURL: baseURL)
    }

    func movieRecommendations(userID: String, parentID: String, limit: Int) async throws -> [MovieRecommendationDto] {
        guard providerKind == .jellyfin, let scope = HomeRecommendationScope.current else {
            return try await fetchMovieRecommendations(userID: userID, parentID: parentID, limit: limit)
        }
        return try await recommendationRequests.load(
            scope: scope, user: userID, library: parentID, limit: limit,
            refresh: HomeRecommendationScope.refreshRequested
        ) {
            try await fetchMovieRecommendations(userID: userID, parentID: parentID, limit: limit)
        }
    }

    private func fetchMovieRecommendations(
        userID: String, parentID: String, limit: Int
    ) async throws -> [MovieRecommendationDto] {
        let endpoint = Endpoint(
            path: "/Movies/Recommendations",
            queryItems: [
                URLQueryItem(name: "userId", value: userID),
                URLQueryItem(name: "parentId", value: parentID),
                URLQueryItem(name: "categoryLimit", value: "5"),
                URLQueryItem(name: "itemLimit", value: String(limit)),
                URLQueryItem(name: "fields", value: "Overview,OriginalTitle,ProviderIds,\(Self.homeRowSortFields)")
            ],
            headers: authHeaders
        )
        return try await HTTPResponseDiagnostics.$route.withValue(.movieRecommendations) {
            try await http.decode(MovieRecommendationsResponse.self, from: endpoint, baseURL: baseURL).recommendations
        }
    }

    func specialSeasons(userID: String, start: Int, limit: Int) async throws -> ([SeriesSpecialsIndex.Season], Int) {
        // Jellyfin's legacy user-scoped Items route ignores IndexNumber.
        let endpoint = Endpoint(path: "/Items", queryItems: [
            .init(name: "UserId", value: userID), .init(name: "Recursive", value: "true"),
            .init(name: "IncludeItemTypes", value: "Season"), .init(name: "IndexNumber", value: "0"),
            .init(name: "Fields", value: "ParentId"), .init(name: "EnableImages", value: "false"),
            .init(name: "EnableUserData", value: "false"), .init(name: "EnableTotalRecordCount", value: "true"),
            .init(name: "StartIndex", value: String(start)), .init(name: "Limit", value: String(limit))
        ], headers: authHeaders, allowsRequestCoalescing: true)
        let response = try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
        guard let total = response.TotalRecordCount else { throw AppError.invalidResponse }
        return (try response.Items.map { season in
            guard season.Type == "Season", season.IndexNumber == 0,
                  let parent = season.SeriesId ?? season.ParentId else { throw AppError.invalidResponse }
            return .init(id: season.Id, seriesID: parent)
        }, total)
    }

    func specialSeasonCounts(userID: String, ids: [String]) async throws -> [(SeriesSpecialsIndex.Season, SeriesEpisodeCounts)] {
        let seasons = try await projectedItems(userID: userID, ids: ids,
            fields: "ParentId,SeasonUserData,RecursiveItemCount,ChildCount", imageLimit: 0, transport: http)
        return seasons.compactMap { season in
            guard season.Type == "Season", season.IndexNumber == 0, let parent = season.SeriesId ?? season.ParentId,
                  let counts = SeriesEpisodeCounts(total: season.RecursiveItemCount ?? season.ChildCount,
                                                   remaining: season.UserData?.UnplayedItemCount) else { return nil }
            return (.init(id: season.Id, seriesID: parent), counts)
        }
    }

    func libraryItems(userID: String, ids: [String], parentID: String? = nil) async throws -> [BaseItemDto] {
        try await projectedItems(userID: userID, ids: ids,
                                 fields: "Overview,OriginalTitle,ProviderIds,PrimaryImageAspectRatio,Genres,ParentId,LocationType,RunTimeTicks,\(Self.homeRowSortFields)" + seriesCountField,
                                 imageLimit: 1, transport: http, parentID: parentID)
    }

    private static let presentationFields = "Overview,OriginalTitle,ProviderIds,PrimaryImageAspectRatio,Genres,People,Studios,Tags,Taglines,ChildCount,SeasonUserData,ParentId,SortName,DateCreated,Width,Height,Etag"

    func downloadItems(userID: String, ids: [String]) async throws -> [BaseItemDto] {
        try await projectedItems(userID: userID, ids: ids,
                                 fields: "\(Self.presentationFields),MediaSources,MediaStreams",
                                 imageLimit: 4, transport: interactiveHTTP)
    }

    /// Only Jellyfin's viewer-scoped list route honors Fields. An absent or invalid ID must not
    /// trigger a full DTO fallback.
    func presentationItem(userID: String, id: String, forPlayback: Bool = false) async throws -> BaseItemDto {
        if providerKind == .emby { return try await item(userID: userID, id: id) }
        let fields = "\(Self.presentationFields),Path,MediaSourceCount"
        return try await projectedItem(userID: userID, id: id, fields: fields + (forPlayback ? ",Chapters,Trickplay" : seriesCountField))
    }

    func primaryFileStreams(userID: String, item: BaseItemDto) async throws -> [MediaStreamDto] {
        guard item.isIndexedSingleVideoFile else { return [] }
        let fields = "MediaStreams,Path,MediaSourceCount,Width,Height,Etag"
        let records = try await projectedItems(userID: userID, ids: [item.Id], fields: fields,
                                               imageLimit: 0, transport: interactiveHTTP)
        guard let current = records.first else { throw AppError.notFound }
        guard current.isIndexedSingleVideoFile, current.Path == item.Path, current.Etag == item.Etag,
              current.Type == item.Type else { return [] }
        return current.MediaStreams ?? []
    }

    private func projectedItem(userID: String, id: String, fields: String) async throws -> BaseItemDto {
        let rows = try await projectedItems(userID: userID, ids: [id], fields: fields,
                                            imageLimit: 4, transport: interactiveHTTP)
        guard let item = rows.first else { throw AppError.notFound }
        return item
    }

    private func projectedItems(userID: String, ids: [String], fields: String, imageLimit: Int,
                                transport: any HTTPClient, parentID: String? = nil) async throws -> [BaseItemDto] {
        try Task.checkCancellation()
        let requested = Set(ids)
        guard !requested.isEmpty else { return [] }
        guard requested.count <= 50,
              requested.allSatisfy({ !$0.isEmpty && !$0.contains(",") && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        else { throw AppError.invalidResponse }
        let scope = parentID.map { [URLQueryItem(name: "ParentId", value: $0), URLQueryItem(name: "Recursive", value: "true")] } ?? []
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "Ids", value: requested.sorted().joined(separator: ",")),
                URLQueryItem(name: "Limit", value: String(requested.count)),
                URLQueryItem(name: "Fields", value: fields),
                URLQueryItem(name: "EnableImages", value: imageLimit > 0 ? "true" : "false"),
                URLQueryItem(name: "ImageTypeLimit", value: String(imageLimit)),
                URLQueryItem(name: "EnableUserData", value: "true"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "false")
            ] + scope,
            headers: authHeaders
        )
        let items = try await transport.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
        try Task.checkCancellation()
        guard items.allSatisfy({ requested.contains($0.Id) }),
              Set(items.map(\.Id)).count == items.count else { throw AppError.invalidResponse }
        return items
    }

    func item(userID: String, id: String, forPlayback: Bool = false) async throws -> BaseItemDto {
        var endpoint = Endpoint(
            path: "/Users/\(userID)/Items/\(id)",
            queryItems: [
                URLQueryItem(name: "Fields", value: "Overview,OriginalTitle,MediaStreams,MediaSources,ProviderIds,Trickplay,Chapters,Genres,People,Studios,Tags,Taglines"),
                // Request alternate backdrops only on detail. Raising the per-type
                // limit on a listing would inflate every card.
                URLQueryItem(name: "ImageTypeLimit", value: "4")
            ],
            headers: authHeaders,
            // Reset arbitration needs a fresh read, not an older in-flight response.
            allowsRequestCoalescing: false
        )
        endpoint.usesPlaybackTimeout = forPlayback && providerKind == .jellyfin
        return try await HTTPResponseDiagnostics.$route.withValue(.itemDetail) {
            try await interactiveHTTP.decode(BaseItemDto.self, from: endpoint, baseURL: baseURL)
        }
    }

    func cachedServerRatings(itemID: String) async throws -> MdbListCachedRatings {
        let endpoint = Endpoint(
            path: "/Plugins/MdbListRatings/CachedByItemId",
            queryItems: [URLQueryItem(name: "itemId", value: itemID)],
            headers: authHeaders,
            redirectPolicy: .sameOrigin
        )
        return try await http.decode(MdbListCachedRatings.self, from: endpoint, baseURL: baseURL)
    }

    func themeSongs(userID: String, id: String) async throws -> ItemsResponse {
        if providerKind == .emby {
            let endpoint = Endpoint(
                path: "/Items/\(id)/ThemeMedia",
                queryItems: [
                    URLQueryItem(name: "UserId", value: userID),
                    URLQueryItem(name: "InheritFromParent", value: "true")
                ],
                headers: authHeaders
            )
            return try await http.decode(ThemeMediaResponse.self, from: endpoint, baseURL: baseURL)
                .ThemeSongsResult ?? ItemsResponse(Items: [], TotalRecordCount: 0)
        }
        let endpoint = Endpoint(
            path: "/Items/\(id)/ThemeSongs",
            queryItems: [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "InheritFromParent", value: "true")
            ],
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
    }

    /// Segment times use 100-nanosecond ticks. Servers without segment support may return 404.
    func mediaSegments(itemID: String) async throws -> [MediaSegmentDto] {
        let endpoint = Endpoint(
            path: "/MediaSegments/\(itemID)",
            queryItems: [
                URLQueryItem(name: "includeSegmentTypes", value: "Intro"),
                URLQueryItem(name: "includeSegmentTypes", value: "Outro"),
                URLQueryItem(name: "includeSegmentTypes", value: "Recap"),
                URLQueryItem(name: "includeSegmentTypes", value: "Preview"),
                URLQueryItem(name: "includeSegmentTypes", value: "Commercial")
            ],
            headers: authHeaders
        )
        return try await http.decode(MediaSegmentsResponse.self, from: endpoint, baseURL: baseURL).Items ?? []
    }

    func children(userID: String, parentID: String) async throws -> [BaseItemDto] {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "ParentId", value: parentID),
                URLQueryItem(
                    name: "SortBy",
                    value: "ParentIndexNumber,IndexNumber,SortName"
                ),
                URLQueryItem(name: "Fields", value: childFields + seriesCountField)
            ],
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
    }

    private var childFields: String {
        providerKind == .emby ? "Overview,MediaStreams,MediaSources,Genres,ProviderIds"
            : "Overview,Genres,ChildCount,SeasonUserData,ParentId,Width,Height,ProviderIds"
    }

    func firstSeasonEpisode(userID: String, seriesID: String) async throws -> BaseItemDto? {
        let endpoint = Endpoint(
            path: "/Shows/\(seriesID)/Episodes",
            queryItems: [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "Season", value: "1"),
                URLQueryItem(name: "IsMissing", value: "false"),
                URLQueryItem(name: "Limit", value: "1"),
                URLQueryItem(name: "EnableImages", value: "false"),
                URLQueryItem(name: "EnableUserData", value: "false")
            ],
            headers: authHeaders, allowsRequestCoalescing: true
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items.first
    }

    enum EpisodeWindow {
        case season(Int, offset: Int)
        case startingAt(String, extended: Bool)
    }

    func episodeWindow(userID: String, seriesID: String, _ window: EpisodeWindow) async throws -> ItemsResponse {
        var query = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "Fields", value: "Overview,ProviderIds,ParentId,LocationType,PremiereDate,RunTimeTicks")
        ]
        let limit: Int
        switch window {
        case .season(let number, let offset):
            limit = 3
            query.append(URLQueryItem(name: "Season", value: String(number)))
            query.append(URLQueryItem(name: "StartIndex", value: String(offset)))
        case .startingAt(let id, let extended):
            limit = extended ? 32 : 3
            query.append(URLQueryItem(name: "StartItemId", value: id))
        }
        query.append(URLQueryItem(name: "Limit", value: String(limit)))
        let endpoint = Endpoint(path: "/Shows/\(seriesID)/Episodes", queryItems: query,
                                headers: authHeaders, allowsRequestCoalescing: true)
        let response = try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
        guard response.Items.count <= limit, Set(response.Items.map(\.Id)).count == response.Items.count,
              response.Items.allSatisfy({
            $0.Type == "Episode" && $0.SeriesId == seriesID && !$0.Id.isEmpty &&
                ($0.ParentIndexNumber ?? -1) >= 0 && ($0.IndexNumber ?? 0) > 0
        }) else { throw AppError.invalidResponse }
        return response
    }

    func episodes(userID: String, seriesID: String, seasonID: String) async throws -> [BaseItemDto] {
        let availability = isRemuxCatalog ? [] : [URLQueryItem(name: "IsMissing", value: "false")]
        let endpoint = Endpoint(
            path: "/Shows/\(seriesID)/Episodes",
            queryItems: [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "SeasonId", value: seasonID)
            ] + availability + [URLQueryItem(name: "Fields", value: childFields)],
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
    }

    /// Preserve direct BoxSet membership and server order without a type filter.
    func collectionMembers(userID: String, collectionID: String, page: PageRequest) async throws -> ItemsResponse {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "ParentId", value: collectionID),
                URLQueryItem(name: "Recursive", value: "false"),
                URLQueryItem(name: "StartIndex", value: String(page.startIndex)),
                URLQueryItem(name: "Limit", value: String(page.limit)),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
                URLQueryItem(name: "EnableUserData", value: "true"),
                URLQueryItem(name: "Fields", value: "\(childFields),UserData,\(Self.homeRowSortFields)" + seriesCountField)
            ],
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
    }

    func cinemaIntros(userID: String, id: String) async throws -> [BaseItemDto] {
        let emby = providerKind == .emby
        let endpoint = Endpoint(
            path: emby ? "/Users/\(userID)/Items/\(id)/Intros" : "/Items/\(id)/Intros",
            queryItems: emby
                ? [URLQueryItem(name: "Fields", value: "ParentId,Path,MediaSources")]
                : [URLQueryItem(name: "userId", value: userID)],
            headers: authHeaders,
            redirectPolicy: .sameOrigin
        )
        return try await interactiveHTTP.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
    }

    /// Local trailers arrive as a bare array of playable items with their own IDs. Online links
    /// are parent metadata.
    func localTrailers(userID: String, id: String) async throws -> [BaseItemDto] {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items/\(id)/LocalTrailers",
            queryItems: [URLQueryItem(
                name: "Fields",
                value: providerKind == .emby ? "Overview,MediaStreams,MediaSources,UserData" : "Overview,Width,Height"
            )],
            headers: authHeaders, allowsRequestCoalescing: true
        )
        return try await http.decode([BaseItemDto].self, from: endpoint, baseURL: baseURL)
    }

    func specialFeatures(userID: String, id: String) async throws -> [BaseItemDto] {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items/\(id)/SpecialFeatures",
            queryItems: [URLQueryItem(
                name: "Fields",
                value: providerKind == .emby ? "Overview,MediaStreams,MediaSources,UserData" : "Overview,Width,Height"
            )],
            headers: authHeaders
        )
        return try await http.decode([BaseItemDto].self, from: endpoint, baseURL: baseURL)
    }

    /// Legacy extras endpoints ignore Fields. Read counts and remote links from a projected
    /// parent instead.
    func extraMetadata(userID: String, id: String) async throws -> BaseItemDto {
        try await extraMetadataRequests.run(key: "\(userID)/\(id)") {
            try await projectedItem(userID: userID, id: id, fields: "RemoteTrailers,LocalTrailerCount,SpecialFeatureCount")
        }
    }

    func embyRemoteTrailers(userID: String, id: String) async throws -> [MediaUrlDto] {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items/\(id)",
            queryItems: [URLQueryItem(name: "Fields", value: "RemoteTrailers")],
            headers: authHeaders
        )
        return try await http.decode(BaseItemDto.self, from: endpoint, baseURL: baseURL).RemoteTrailers ?? []
    }

    /// Typed libraries use indexed recursive queries. Folder enumeration can walk and sort the
    /// whole library before applying Limit; reserve it for direct children.
    func items(
        userID: String,
        parentID: String?,
        includeItemTypes: [String],
        recursive: Bool,
        startIndex: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor,
        fields: String = "PrimaryImageAspectRatio,ProviderIds,Genres",
        includeImages: Bool = true,
        filters: LibraryFilters = .all,
        tag: String? = nil,
        useServerCollections: Bool = false
    ) async throws -> ItemsResponse {
        let titleSort = providerKind == .jellyfin && sort.field == .name && parentID != nil
            && !includeItemTypes.isEmpty && includeItemTypes.allSatisfy { $0 == "Movie" || $0 == "Series" }
        let explicitTitle = titleSort && catalogDialect.isRemux.withLock { $0 }
        let sortBy = try sort.field == .lastPlayed && includeItemTypes == ["Series"]
            ? "SeriesDatePlayed" : Self.sortBy(for: sort.field)
        var queryItems = [
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "SortBy", value: explicitTitle ? "SeriesSortName" : sortBy),
            URLQueryItem(name: "SortOrder", value: Self.sortOrder(for: sort.direction)),
            URLQueryItem(name: "Fields", value: "\(fields),\(Self.homeRowSortFields)" +
                (includeItemTypes.isEmpty || includeItemTypes.contains("Series") ? seriesCountField : "")),
            includeImages ? URLQueryItem(name: "ImageTypeLimit", value: "1")
                : URLQueryItem(name: "EnableImages", value: "false"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true")
        ]
        if let parentID { queryItems.append(URLQueryItem(name: "ParentId", value: parentID)) }
        if recursive {
            queryItems.append(URLQueryItem(name: "Recursive", value: "true"))
        }
        if !includeItemTypes.isEmpty {
            queryItems.append(URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes.joined(separator: ",")))
        }
        queryItems += try Self.libraryFilterQuery(filters)
        if let tag { queryItems.append(URLQueryItem(name: "Tags", value: tag)) }
        if !useServerCollections {
            queryItems.append(collectionGroupingDisabled)
        }
        func fetch(_ query: [URLQueryItem]) async throws -> ItemsResponse {
            let endpoint = Endpoint(
                path: "/Users/\(userID)/Items", queryItems: query, headers: authHeaders,
                allowsRequestCoalescing: true
            )
            return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
        }
        let response = try await fetch(queryItems)
        // Restored libraries can open before Views identifies the dialect. Requery in the
        // correct order rather than sorting only the visible page.
        if titleSort, !explicitTitle, response.Items.contains(where: { $0.Remux != nil }) {
            catalogDialect.isRemux.withLock { $0 = true }
            try Task.checkCancellation()
            return try await fetch(queryItems.map {
                $0.name == "SortBy" ? URLQueryItem(name: "SortBy", value: "SeriesSortName") : $0
            })
        }
        return response
    }

    private var collectionGroupingDisabled: URLQueryItem {
        URLQueryItem(
            name: providerKind == .emby ? "GroupItemsIntoCollections" : "CollapseBoxSetItems",
            value: "false"
        )
    }

    static func libraryFilterQuery(_ filters: LibraryFilters) throws -> [URLQueryItem] {
        var query: [URLQueryItem] = []
        switch filters.filter {
        case .all: break
        case .unwatched: query.append(.init(name: "IsPlayed", value: "false"))
        case .inProgress: query.append(.init(name: "Filters", value: "IsResumable"))
        case .hdr, .dolbyVision, .hdr10Plus, .atmos, .unmatched, .duplicates:
            throw AppError.invalidResponse
        }
        if let genre = filters.genre { query.append(.init(name: "Genres", value: genre)) }
        if let year = filters.year { query.append(.init(name: "Years", value: String(year))) }
        return query
    }

    func libraryFacets(
        userID: String, parentID: String, includeItemTypes: [String], recursive: Bool
    ) async throws -> LibraryQueryFacets {
        var scope = [URLQueryItem(name: "UserId", value: userID), .init(name: "ParentId", value: parentID)]
        if !includeItemTypes.isEmpty {
            scope.append(.init(name: "IncludeItemTypes", value: includeItemTypes.joined(separator: ",")))
        }
        if providerKind == .emby {
            let query = scope + [.init(name: "Recursive", value: recursive ? "true" : "false")]
            async let genres = embyFacetNames(path: "/Genres", query: query)
            async let years = embyFacetNames(path: "/Years", query: query)
            return try await LibraryQueryFacets(genres: genres, years: years.map {
                guard let year = Int($0) else { throw AppError.invalidResponse }
                return year
            })
        }

        // Filters2 omits years. Filters supplies both facets.
        struct Response: Decodable {
            let Genres: [String]?
            let Years: [Int]?
        }
        let response = try await http.decode(
            Response.self,
            from: Endpoint(path: "/Items/Filters", queryItems: scope, headers: authHeaders),
            baseURL: baseURL
        )
        return LibraryQueryFacets(genres: response.Genres ?? [], years: response.Years ?? [])
    }

    private func embyFacetNames(path: String, query: [URLQueryItem]) async throws -> [String] {
        struct Response: Decodable {
            struct Item: Decodable { let Name: String }
            let Items: [Item]
        }
        let response = try await http.decode(
            Response.self, from: Endpoint(path: path, queryItems: query, headers: authHeaders), baseURL: baseURL
        )
        return response.Items.map(\.Name)
    }

    func collectionDirectoryHasItems(userID: String, libraryID: String?) async throws -> ItemsResponse {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "IncludeItemTypes", value: "BoxSet"),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "StartIndex", value: "0"),
                URLQueryItem(name: "Limit", value: "1"),
                URLQueryItem(name: "EnableImages", value: "false"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true")
            ] + (libraryID.map { [URLQueryItem(name: "ParentId", value: $0)] } ?? []),
            headers: authHeaders
        )
        return try await HTTPResponseDiagnostics.$route.withValue(.collectionCandidates) {
            try await readCollectionPage(endpoint)
        }
    }

    func collectionCandidates(userID: String, libraryID: String?, page: PageRequest) async throws -> ItemsResponse {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "IncludeItemTypes", value: "BoxSet"),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "StartIndex", value: String(page.startIndex)),
                URLQueryItem(name: "Limit", value: String(page.limit)),
                URLQueryItem(name: "SortBy", value: try Self.sortBy(for: page.sort.field)),
                URLQueryItem(name: "SortOrder", value: Self.sortOrder(for: page.sort.direction)),
                URLQueryItem(name: "Fields", value: "PrimaryImageAspectRatio,ProviderIds"),
                URLQueryItem(name: "ImageTypeLimit", value: "1"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true")
            ] + (libraryID.map { [URLQueryItem(name: "ParentId", value: $0)] } ?? []),
            headers: authHeaders
        )
        return try await HTTPResponseDiagnostics.$route.withValue(.collectionCandidates) {
            try await readCollectionPage(endpoint)
        }
    }

    func videoPlaylistCandidates(userID: String, start: Int, limit: Int) async throws -> ItemsResponse {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "IncludeItemTypes", value: "Playlist"),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "StartIndex", value: String(start)),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true")
            ],
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
    }

    func collectionScopeItems(
        userID: String, parentID: String, recursive: Bool, start: Int, limit: Int
    ) async throws -> ItemsResponse {
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: [
                URLQueryItem(name: "ParentId", value: parentID),
                URLQueryItem(name: "Recursive", value: recursive ? "true" : "false"),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending"),
                URLQueryItem(name: "StartIndex", value: String(start)),
                URLQueryItem(name: "Limit", value: String(limit)),
                collectionGroupingDisabled,
                URLQueryItem(name: "EnableImages", value: "false"),
                URLQueryItem(name: "EnableUserData", value: "false"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true")
            ],
            headers: authHeaders
        )
        return try await HTTPResponseDiagnostics.$route.withValue(recursive ? .collectionLibraryScope : .collectionMembers) {
            try await readCollectionPage(endpoint)
        }
    }

    private func readCollectionPage(_ endpoint: Endpoint) async throws -> ItemsResponse {
        do {
            return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
        } catch AppError.serverUnreachable {
            try Task.checkCancellation()
            PlozzLog.networking.info("Collection read lost its connection; retrying once")
            try await Task.sleep(for: .milliseconds(250))
            return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
        }
    }

    /// NameLessThan compares SortName under the browse filters, giving the exact letter offset.
    /// Nil means Limit=0 returned rows; invalid counts and failures throw.
    func itemCount(
        userID: String,
        parentID: String,
        includeItemTypes: [String],
        recursive: Bool,
        nameLessThan: String? = nil,
        nameStartsWith: String? = nil,
        filters: LibraryFilters = .all
    ) async throws -> Int? {
        var queryItems = [
            URLQueryItem(name: "ParentId", value: parentID),
            URLQueryItem(name: "StartIndex", value: "0"),
            URLQueryItem(name: "Limit", value: "0"),
            URLQueryItem(name: "EnableImages", value: "false"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true")
        ]
        if let nameLessThan, !nameLessThan.isEmpty {
            queryItems.append(URLQueryItem(name: "NameLessThan", value: nameLessThan))
        }
        if let nameStartsWith, !nameStartsWith.isEmpty {
            queryItems.append(URLQueryItem(name: "NameStartsWith", value: nameStartsWith))
        }
        if recursive {
            queryItems.append(URLQueryItem(name: "Recursive", value: "true"))
        }
        if !includeItemTypes.isEmpty {
            queryItems.append(URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes.joined(separator: ",")))
        }
        queryItems += try Self.libraryFilterQuery(filters)
        queryItems.append(collectionGroupingDisabled)
        let endpoint = Endpoint(path: "/Users/\(userID)/Items", queryItems: queryItems, headers: authHeaders)
        let response = try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
        try Task.checkCancellation()
        guard let count = response.TotalRecordCount, count >= response.Items.count else {
            PlozzLog.networking.error(
                "Library alphabet count rejected: total=\(response.TotalRecordCount.map(String.init) ?? "missing") rows=\(response.Items.count)"
            )
            throw AppError.invalidResponse
        }
        return response.Items.isEmpty ? count : nil
    }

    static func sortBy(for field: SortField) throws -> String {
        switch field {
        case .name: return "SortName"
        case .dateAdded: return "DateCreated"
        case .lastEpisodeDateAdded: return "DateLastContentAdded"
        case .releaseDate: return "PremiereDate"
        case .communityRating: return "CommunityRating"
        case .runtime: return "Runtime"
        case .random: return "Random"
        case .year: return "ProductionYear"
        case .criticRating: return "CriticRating"
        case .contentRating: return "OfficialRating"
        case .plays: return "PlayCount"
        case .lastPlayed: return "DatePlayed"
        case .progress, .userRating: throw AppError.invalidResponse
        }
    }

    static func sortOrder(for direction: SortDirection) -> String {
        switch direction {
        case .ascending: return "Ascending"
        case .descending: return "Descending"
        }
    }

    // MARK: Search

    func studioNames(userID: String, libraryID: String, prefix: String, start: Int,
                     limit: Int) async throws -> JellyfinStudioPage<NamedReferenceDto> {
        let query: [URLQueryItem] = [
            .init(name: "UserId", value: userID), .init(name: "ParentId", value: libraryID),
            .init(name: "Recursive", value: "true"), .init(name: "IncludeItemTypes", value: "Movie"),
            .init(name: "SearchTerm", value: prefix), .init(name: "NameStartsWith", value: prefix),
            .init(name: "StartIndex", value: String(start)), .init(name: "Limit", value: String(limit)),
            .init(name: "SortBy", value: "SortName,Id"), .init(name: "SortOrder", value: "Ascending")
        ]
        return try await http.decode(JellyfinStudioPage<NamedReferenceDto>.self,
            from: Endpoint(path: "/Studios", queryItems: query, headers: authHeaders), baseURL: baseURL)
    }

    func studioMovies(userID: String, libraryID: String, studioID: String, page: PageRequest,
                      limit: Int) async throws -> JellyfinStudioPage<BaseItemDto> {
        let query: [URLQueryItem] = [
            .init(name: "ParentId", value: libraryID), .init(name: "Recursive", value: "true"),
            .init(name: "IncludeItemTypes", value: "Movie"), .init(name: "StudioIds", value: studioID),
            .init(name: "Fields", value: "Studios,ParentId,ProviderIds,OriginalTitle,PrimaryImageAspectRatio"),
            .init(name: "StartIndex", value: String(page.startIndex)), .init(name: "Limit", value: String(limit)),
            .init(name: "SortBy", value: try Self.sortBy(for: page.sort.field) + ",Id"),
            .init(name: "SortOrder", value: Self.sortOrder(for: page.sort.direction)),
            .init(name: "EnableTotalRecordCount", value: "true")
        ]
        return try await http.decode(JellyfinStudioPage<BaseItemDto>.self,
            from: Endpoint(path: "/Users/\(userID)/Items", queryItems: query, headers: authHeaders), baseURL: baseURL)
    }

    func item(_ itemID: String, belongsTo libraryID: String, userID: String) async throws -> Bool {
        try await ancestorIDs(of: itemID, userID: userID).contains(libraryID)
    }

    func ancestorIDs(of itemID: String, userID: String) async throws -> Set<String> {
        struct Ancestor: Decodable { let Id: String }
        let endpoint = Endpoint(path: "/Items/\(itemID)/Ancestors", queryItems: [.init(name: "UserId", value: userID)],
                                headers: authHeaders)
        return Set(try await http.decode([Ancestor].self, from: endpoint, baseURL: baseURL).map(\.Id))
    }

    func embyCatalogCandidates(userID: String, tmdbIDs: [Int], type: String, parentID: String?) async throws -> [BaseItemDto] {
        guard providerKind == .emby, !tmdbIDs.isEmpty, tmdbIDs.count <= 20 else { throw AppError.invalidResponse }
        var query = [
            URLQueryItem(name: "AnyProviderIdEquals", value: tmdbIDs.map { "tmdb.\($0)" }.joined(separator: ",")),
            URLQueryItem(name: "IncludeItemTypes", value: type),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Fields", value: "ProviderIds"),
            URLQueryItem(name: "EnableImages", value: "false"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
            URLQueryItem(name: "Limit", value: "100")
        ]
        if let parentID { query.append(.init(name: "ParentId", value: parentID)) }
        return try await http.decode(ItemsResponse.self, from: Endpoint(
            path: "/Users/\(userID)/Items", queryItems: query, headers: authHeaders
        ), baseURL: baseURL).Items
    }

    func searchItems(
        userID: String,
        searchTerm: String,
        includeItemTypes: [String],
        limit: Int,
        parentID: String? = nil
    ) async throws -> [BaseItemDto] {
        var queryItems = [
            URLQueryItem(name: "searchTerm", value: searchTerm),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes.joined(separator: ",")),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: "Overview,OriginalTitle,ProviderIds" + seriesCountField),
            URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
            URLQueryItem(name: "ImageTypeLimit", value: "1")
        ]
        // Scope recursive search to enabled library roots when exclusions apply.
        if let parentID {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        let endpoint = Endpoint(
            path: "/Users/\(userID)/Items",
            queryItems: queryItems,
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL).Items
    }

    // MARK: Playback

    enum PlaybackStreamMode: Sendable {
        case auto
        case remux
        case transcode
    }

    var canRequestHEVC: Bool { capabilityProfile.canRequestHEVC }

    func playbackSourceInventory(
        userID: String, itemID: String, revision: String? = nil, onlyIfIdle: Bool = false
    ) async throws -> PlaybackInfoResponse {
        var endpoint = Endpoint(
            method: providerKind == .emby ? .post : .get,
            path: "/Items/\(itemID)/PlaybackInfo",
            queryItems: [URLQueryItem(name: "UserId", value: userID)],
            headers: authHeaders,
            allowsAutomaticAddressRetry: false
        )
        endpoint.usesPlaybackTimeout = providerKind == .jellyfin
        // Emby 4.11 treats a bodyless request as playback negotiation rather than
        // inventory.
        let request = providerKind == .emby
            ? try endpoint.jsonBody(["IsPlayback": false, "AutoOpenLiveStream": false])
            : endpoint
        let result = try await HTTPResponseDiagnostics.$route.withValue(.playbackInventory) {
            try await playbackRequests.inventory(
                server: playbackServerKey,
                key: .init(scope: inventoryScope, userID: userID, itemID: itemID, revision: revision),
                retryRateLimit: request.method == .get, onlyIfIdle: onlyIfIdle
            ) {
                try await interactiveHTTP.decode(PlaybackInfoResponse.self, from: request, baseURL: baseURL)
            }
        }
        try Task.checkCancellation()
        return result
    }

    func playbackInfo(
        userID: String, itemID: String, mediaSourceID: String? = nil,
        mode: PlaybackStreamMode = .auto, streaming: StreamingPlaybackOptions? = nil
    ) async throws -> PlaybackInfoResponse {
        try streaming?.quality.validate()
        var capabilityProfile = streaming.map { self.capabilityProfile.applying($0) } ?? self.capabilityProfile
        // Emby treats omitted or null limits as restrictive. Use its signed 64-bit ceiling
        // for unrestricted bitrate.
        let maximumBitrate = streaming?.quality.maximumBitrate
            ?? (providerKind == .emby ? Int(Int64.max) : nil)
        capabilityProfile.maxStreamingBitrate = maximumBitrate
        capabilityProfile.maxStaticBitrate = maximumBitrate
        var queryItems = [URLQueryItem(name: "UserId", value: userID)]
        if let streaming {
            if let track = streaming.audioTrack {
                queryItems.append(.init(name: "AudioStreamIndex", value: String(track.id)))
            }
            let burnedSubtitle = streaming.subtitlesOff ? nil : streaming.subtitleTrack.flatMap { $0.isBitmapSubtitle ? $0 : nil }
            let subtitleIndex = burnedSubtitle.map { String($0.id) } ?? "-1"
            queryItems.append(.init(name: "SubtitleStreamIndex", value: subtitleIndex))
            queryItems.append(.init(name: "SubtitleMethod", value: burnedSubtitle == nil ? "External" : "Encode"))
            if providerKind == .emby {
                queryItems.append(.init(name: "SubtitleStreamIndexes", value: subtitleIndex))
            }
            if let height = streaming.quality.maximumHeight, let width = streaming.quality.maximumWidth {
                queryItems.append(.init(name: "MaxHeight", value: String(height)))
                queryItems.append(.init(name: "MaxWidth", value: String(width)))
            }
        }
        let enableDirectPlay: Bool?
        let enableDirectStream: Bool?
        let allowStreamCopy: Bool?
        // Jellyfin negotiates even copy-only HLS via a transcoding profile; the provider
        // pins both codecs before opening. Emby negotiates direct stream separately.
        let copyOnly = providerKind == .emby && mode == .remux && streaming?.usesSystemVideoPresentation == true
        if let mediaSourceID {
            queryItems.append(URLQueryItem(name: "MediaSourceId", value: mediaSourceID))
        }
        switch mode {
        case .auto:
            enableDirectPlay = nil
            enableDirectStream = nil
            allowStreamCopy = nil
        case .remux:
            // Remux to seekable fMP4 HLS without re-encoding so AVPlayer can retain
            // Dolby Vision from Matroska.
            queryItems.append(URLQueryItem(name: "EnableDirectPlay", value: "false"))
            queryItems.append(URLQueryItem(name: "EnableDirectStream", value: "true"))
            if copyOnly { queryItems.append(.init(name: "EnableTranscoding", value: "false")) }
            enableDirectPlay = false
            enableDirectStream = true
            allowStreamCopy = nil
        case .transcode:
            queryItems.append(URLQueryItem(name: "EnableDirectPlay", value: "false"))
            queryItems.append(URLQueryItem(name: "EnableDirectStream", value: "false"))
            // Disabling DirectStream alone still allows HLS codec copy. Full fallback
            // must not reuse a failed bitstream.
            queryItems.append(URLQueryItem(name: "AllowVideoStreamCopy", value: "false"))
            queryItems.append(URLQueryItem(name: "AllowAudioStreamCopy", value: "false"))
            enableDirectPlay = false
            enableDirectStream = false
            allowStreamCopy = false
            capabilityProfile = capabilityProfile.applyingTranscodingRange(for: providerKind)
        }
        var endpoint = Endpoint(
            method: .post,
            path: "/Items/\(itemID)/PlaybackInfo",
            queryItems: queryItems,
            headers: authHeaders
        )
        endpoint.usesPlaybackTimeout = providerKind == .jellyfin
        endpoint = try endpoint.jsonBody(PlaybackInfoBody(
            UserId: userID,
            MaxStreamingBitrate: capabilityProfile.maxStreamingBitrate,
            AutoOpenLiveStream: true,
            MediaSourceId: mediaSourceID,
            EnableDirectPlay: enableDirectPlay,
            EnableDirectStream: enableDirectStream,
            EnableTranscoding: !copyOnly,
            DeviceProfile: capabilityProfile,
            AllowVideoStreamCopy: allowStreamCopy,
            AllowAudioStreamCopy: allowStreamCopy
        ))
        let request = endpoint
        return try await playbackRequests.run(server: playbackServerKey) {
            try await HTTPResponseDiagnostics.$route.withValue(.playbackNegotiation) {
                try await sendPlaybackInfo(request, streaming: streaming != nil)
            }
        }
    }

    private func sendPlaybackInfo(_ endpoint: Endpoint, streaming: Bool) async throws -> PlaybackInfoResponse {
        guard streaming else {
            return try await http.decode(PlaybackInfoResponse.self, from: endpoint, baseURL: baseURL)
        }
        let (data, response) = try await http.sendRaw(endpoint, baseURL: baseURL)
        HTTPResponseDiagnostics.recordHTTPFailure(status: response.statusCode)
        switch response.statusCode {
        case 200..<300: break
        case 401: throw AppError.unauthorized
        case 403: throw StreamingQualityError.permissionDenied
        case 429:
            throw AppError.rateLimited(retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        default:
            PlozzLog.playback.error("Streaming negotiation failed HTTP \(response.statusCode)")
            throw StreamingQualityError.serverHTTP(response.statusCode)
        }
        let info: PlaybackInfoResponse
        do { info = try JSONDecoder.plozz.decode(PlaybackInfoResponse.self, from: data) }
        catch {
            PlozzLog.playback.error("Unable to decode the server streaming decision.")
            throw StreamingQualityError.malformedResponse
        }
        return info
    }

    // MARK: Live TV

    func liveTVSend(_ request: Endpoint) async throws -> Data {
        var request = request
        request.headers.merge(authHeaders) { _, authentication in authentication }
        request.headers["Accept"] = "application/json"
        request.headers["Cache-Control"] = "no-store"
        request.redirectPolicy = .sameOrigin
        let (data, response) = try await http.sendRaw(request, baseURL: baseURL)
        switch response.statusCode {
        case 200..<300: return data
        case 401: throw AppError.unauthorized
        case 402: throw ServerLiveTVError.subscriptionRequired
        case 403: throw ServerLiveTVError.permissionDenied
        case 404: throw AppError.notFound
        case 409: throw ServerLiveTVError.tunerUnavailable
        case 429: throw AppError.rateLimited(
            retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        )
        default: throw AppError.invalidResponse
        }
    }

    func liveTVPlaybackInfo(userID: String, itemID: String) async throws -> Data {
        let endpoint = try Endpoint(
            method: .post,
            path: "/Items/\(itemID)/PlaybackInfo",
            queryItems: [URLQueryItem(name: "UserId", value: userID)]
        ).jsonBody(PlaybackInfoBody(
            UserId: userID,
            MaxStreamingBitrate: capabilityProfile.maxStreamingBitrate,
            AutoOpenLiveStream: false,
            MediaSourceId: nil,
            EnableDirectPlay: true,
            EnableDirectStream: true,
            EnableTranscoding: true,
            DeviceProfile: capabilityProfile
        ))
        return try await liveTVSend(endpoint)
    }

    func liveTVOpen(
        userID: String,
        itemID: String,
        openToken: String,
        playSessionID: String?
    ) async throws -> Data {
        let wireItemID: JellyfinLiveTVOpenItemID
        if providerKind == .emby {
            guard let value = Int64(itemID), value >= 0 else {
                throw ServerLiveTVError.invalidChannel
            }
            wireItemID = .integer(value)
        } else {
            wireItemID = .string(itemID)
        }
        let endpoint = try Endpoint(method: .post, path: "/LiveStreams/Open")
            .jsonBody(JellyfinLiveTVOpenBody(
                OpenToken: openToken,
                UserId: userID,
                ItemId: wireItemID,
                PlaySessionId: playSessionID,
                MaxStreamingBitrate: capabilityProfile.maxStreamingBitrate,
                DeviceProfile: capabilityProfile
            ))
        return try await liveTVSend(endpoint)
    }

    func liveTVClose(liveStreamID: String) async throws {
        guard !liveStreamID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppError.invalidResponse
        }
        _ = try await liveTVSend(Endpoint(
            method: .post,
            path: "/LiveStreams/Close",
            queryItems: [
                URLQueryItem(
                    name: providerKind == .emby ? "LiveStreamId" : "liveStreamId",
                    value: liveStreamID
                )
            ]
        ))
    }

    func liveTVReport(_ body: JellyfinLiveTVProgressBody, path: String) async throws {
        _ = try await liveTVSend(
            Endpoint(method: .post, path: path).jsonBody(body)
        )
    }

    func liveTVStopEncoding(playSessionID: String) async throws {
        // The legacy endpoint may be absent. Never broaden a failed session-specific
        // request to a device-wide stop.
        guard !playSessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !deviceProfile.deviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppError.invalidResponse
        }
        _ = try await liveTVSend(Endpoint(
            method: .delete,
            path: "/Videos/ActiveEncodings",
            queryItems: [
                URLQueryItem(
                    name: providerKind == .emby ? "DeviceId" : "deviceId",
                    value: deviceProfile.deviceID
                ),
                URLQueryItem(
                    name: providerKind == .emby ? "PlaySessionId" : "playSessionId",
                    value: playSessionID
                )
            ]
        ))
    }

    func reportPlaybackProgress(
        _ progress: PlaybackProgress,
        event: PlaybackEvent,
        origin: String = "provider-report"
    ) async throws {
        let path: String
        switch event {
        case .start: path = "/Sessions/Playing"
        case .stop: path = "/Sessions/Playing/Stopped"
        default: path = "/Sessions/Playing/Progress"
        }
        var endpoint = Endpoint(method: .post, path: path, headers: playbackSessionHeaders)
        endpoint = try endpoint.jsonBody(PlaybackProgressBody(
            ItemId: progress.itemID,
            PlaySessionId: progress.playSessionID,
            PositionTicks: JellyfinTicks.ticks(fromSeconds: progress.positionSeconds),
            IsPaused: progress.isPaused
        ))
        let context = playbackLifecycleContext(
            sessionID: progress.playSessionID,
            origin: origin
        ) + " item=\(HandoffDiagnostics.correlationID(progress.itemID)) event=\(event)"
            + " position=\(String(format: "%.2f", progress.positionSeconds)) paused=\(progress.isPaused)"
        HandoffDiagnostics.emit("session REPORT_BEGIN \(context)")
        do {
            try await WatchMutationDeliveryAuthorization.check()
            _ = try await http.send(endpoint, baseURL: baseURL)
            HandoffDiagnostics.emit("session REPORT_ACK \(context)")
        } catch {
            HandoffDiagnostics.emit("session REPORT_FAILED \(context) error=\(HandoffDiagnostics.errorCode((error as? AppError) ?? .unknown("")))")
            throw error
        }
    }

    func openRemoteControl() async throws -> URLRequest {
        struct Capabilities: Encodable {
            let PlayableMediaTypes: [String] = []
            let SupportedCommands: [String] = []
            let SupportsMediaControl = true
        }
        let endpoint = Endpoint(method: .post, path: "/Sessions/Capabilities/Full", headers: playbackSessionHeaders)
        _ = try await http.send(try endpoint.jsonBody(Capabilities()), baseURL: baseURL)
        let token = try await embyConnectionToken?.resolve() ?? token
        guard let token, !token.isEmpty else { throw AppError.unauthorized }
        let isEmby = providerKind == .emby
        var request = URLRequest(url: try RemoteCommandSocket.url(
            baseURL, path: isEmby ? "embywebsocket" : "socket",
            query: isEmby ? [.init(name: "api_key", value: token), .init(name: "deviceId", value: deviceProfile.deviceID)] : []
        ))
        request.setValue(deviceProfile.authorizationHeaderValue(token: token), forHTTPHeaderField: "Authorization")
        return request
    }

    /// Write user data without touching a live session. Emby resets omitted Played to false, so
    /// read and preserve it even on clears; fail if unreadable.
    func updatePlaybackPosition(_ seconds: TimeInterval, userID: String, itemID: String, lastPlayedAt: Date = Date()) async throws {
        let isEmby = providerKind == .emby
        let context = playbackLifecycleContext(sessionID: nil, origin: "resume-convergence")
            + " item=\(HandoffDiagnostics.correlationID(itemID)) route=\(isEmby ? "emby-user-data" : "jellyfin-user-data")"
        HandoffDiagnostics.emit("session RESUME_WRITE_BEGIN \(context)")
        do {
            let played: Bool?
            if isEmby {
                let current = try await http.decode(
                    EmbyPlayedStateResponse.self,
                    from: Endpoint(path: "/Users/\(userID)/Items/\(itemID)", headers: authHeaders),
                    baseURL: baseURL
                )
                played = current.UserData.Played
            } else {
                played = nil
            }
            try Task.checkCancellation()
            try await WatchMutationDeliveryAuthorization.check()
            var endpoint = Endpoint(
                method: .post,
                path: isEmby ? "/Users/\(userID)/Items/\(itemID)/UserData" : "/UserItems/\(itemID)/UserData",
                queryItems: isEmby ? [] : [URLQueryItem(name: "userId", value: userID)],
                headers: authHeaders
            )
            endpoint = try endpoint.jsonBody(UpdateUserItemDataBody(
                PlaybackPositionTicks: JellyfinTicks.ticks(fromSeconds: max(seconds, 0)),
                LastPlayedDate: JellyfinDate.iso8601(from: lastPlayedAt),
                Played: played
            ))
            _ = try await http.send(endpoint, baseURL: baseURL)
            HandoffDiagnostics.emit("session RESUME_WRITE_ACK \(context)")
        } catch {
            HandoffDiagnostics.emit("session RESUME_WRITE_FAILED \(context) error=\(HandoffDiagnostics.errorCode((error as? AppError) ?? .unknown("")))")
            throw error
        }
    }

    func watchStateEpisodes(userID: String, parentID: String, kind: MediaItemKind) async throws -> [BaseItemDto] {
        guard kind == .season || kind == .series else { throw AppError.invalidResponse }
        let episodes = try await exhaustiveItems { startIndex, limit in
            try await WatchMutationDeliveryAuthorization.check()
            return try await items(
                userID: userID, parentID: parentID, includeItemTypes: ["Episode"],
                recursive: true, startIndex: startIndex, limit: limit,
                sort: .default, fields: "UserData,ParentId"
            )
        }
        guard episodes.allSatisfy({
            $0.Type == "Episode"
                && (kind == .season ? $0.SeasonId : $0.SeriesId) == parentID
                && $0.UserData?.Played != nil
        }) else { throw AppError.invalidResponse }
        return episodes
    }

    func episodeWatchState(userID: String, itemID: String, parentID: String, kind: MediaItemKind) async throws -> UserItemDataDto {
        try Task.checkCancellation()
        try await WatchMutationDeliveryAuthorization.check()
        let item = try await http.decode(
            BaseItemDto.self,
            from: Endpoint(path: "/Users/\(userID)/Items/\(itemID)", headers: authHeaders),
            baseURL: baseURL
        )
        guard item.Id == itemID, item.Type == "Episode",
              (kind == .season ? item.SeasonId : item.SeriesId) == parentID,
              let state = item.UserData, state.Played != nil else { throw AppError.invalidResponse }
        return state
    }

    /// Jellyfin cascades changes on a season or series to its episodes.
    func setItemPlayed(_ played: Bool, userID: String, itemID: String) async throws {
        let endpoint = Endpoint(
            method: played ? .post : .delete,
            path: "/Users/\(userID)/PlayedItems/\(itemID)",
            headers: authHeaders
        )
        try await WatchMutationDeliveryAuthorization.check()
        _ = try await http.send(endpoint, baseURL: baseURL)
    }

    func setFavorite(_ favorite: Bool, userID: String, itemID: String) async throws {
        let endpoint = Endpoint(
            method: favorite ? .post : .delete,
            path: "/Users/\(userID)/FavoriteItems/\(itemID)",
            headers: authHeaders
        )
        _ = try await http.send(endpoint, baseURL: baseURL)
    }

    /// Neither server exposes when a favorite was added. DateCreated dates the library item, so
    /// preserve server order.
    func favorites(userID: String, limit: Int = 10_000) async throws -> [BaseItemDto] {
        guard limit > 0 else { throw AppError.invalidResponse }
        let maximumPages = 1_000
        var startIndex = 0
        var expectedTotal: Int?
        var seenIDs: Set<String> = []
        var collected: [BaseItemDto] = []

        for _ in 0..<maximumPages {
            let endpoint = Endpoint(
                path: "/Users/\(userID)/Items",
                queryItems: [
                    URLQueryItem(name: "Filters", value: "IsFavorite"),
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series"),
                    URLQueryItem(name: "StartIndex", value: String(startIndex)),
                    URLQueryItem(name: "Limit", value: String(limit)),
                    URLQueryItem(name: "Fields", value: "PrimaryImageAspectRatio,ProviderIds" + seriesCountField),
                    URLQueryItem(name: "ImageTypeLimit", value: "1"),
                    URLQueryItem(name: "EnableTotalRecordCount", value: "true")
                ],
                headers: authHeaders
            )
            let response = try await http.decode(
                ItemsResponse.self,
                from: endpoint,
                baseURL: baseURL
            )
            guard let total = response.TotalRecordCount,
                  total >= 0,
                  response.Items.count <= limit else {
                throw AppError.invalidResponse
            }
            if let expectedTotal {
                guard total == expectedTotal else {
                    throw AppError.invalidResponse
                }
            } else {
                expectedTotal = total
            }
            for item in response.Items {
                guard !item.Id.isEmpty, seenIDs.insert(item.Id).inserted else {
                    throw AppError.invalidResponse
                }
            }
            collected.append(contentsOf: response.Items)
            guard collected.count <= total else {
                throw AppError.invalidResponse
            }
            if collected.count == total {
                return collected
            }
            guard !response.Items.isEmpty else {
                throw AppError.invalidResponse
            }
            startIndex = collected.count
        }
        throw AppError.invalidResponse
    }


    /// Explicitly end this session's encoding job so server-side HLS processing does not
    /// continue until timeout.
    func stopActiveEncoding(playSessionID: String, origin: String = #function) async throws {
        let endpoint = Endpoint(
            method: .delete,
            path: "/Videos/ActiveEncodings",
            queryItems: [
                URLQueryItem(name: "deviceId", value: deviceProfile.deviceID),
                URLQueryItem(name: "playSessionId", value: playSessionID)
            ],
            headers: authHeaders
        )
        let context = playbackLifecycleContext(sessionID: playSessionID, origin: origin)
        HandoffDiagnostics.emit("session ENCODING_STOP_BEGIN \(context)")
        do {
            _ = try await http.send(endpoint, baseURL: baseURL)
            HandoffDiagnostics.emit("session ENCODING_STOP_ACK \(context)")
        } catch {
            HandoffDiagnostics.emit("session ENCODING_STOP_FAILED \(context) error=\(HandoffDiagnostics.errorCode((error as? AppError) ?? .unknown("")))")
            throw error
        }
    }

    private func playbackLifecycleContext(sessionID: String?, origin: String) -> String {
        "operation=\(UUID().uuidString) provider=\(providerKind.rawValue)"
            + " server=\(HandoffDiagnostics.correlationID(baseURL.absoluteString))"
            + " device=\(HandoffDiagnostics.correlationID(deviceProfile.deviceID))"
            + " session=\(HandoffDiagnostics.correlationID(sessionID)) origin=\(origin)"
    }

    // MARK: Remote subtitles

    /// Remote search requires a three-letter ISO 639-2 language code.
    func remoteSubtitleSearch(itemID: String, language: String) async throws -> [RemoteSubtitleInfoDto] {
        let lang = LanguageMatch.alpha3(language)
        let endpoint = Endpoint(
            path: "/Items/\(itemID)/RemoteSearch/Subtitles/\(lang)",
            headers: authHeaders
        )
        return try await http.decode([RemoteSubtitleInfoDto].self, from: endpoint, baseURL: baseURL)
    }

    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws {
        let endpoint = Endpoint(
            method: .post,
            path: "/Items/\(itemID)/RemoteSearch/Subtitles/\(subtitleID)",
            headers: authHeaders
        )
        _ = try await http.send(endpoint, baseURL: baseURL)
    }

    // MARK: Music

    var musicMaxStreamingBitrate: Int {
        capabilityProfile.maxStreamingBitrate ?? JellyfinCapabilityProfile.defaultMaxBitrate
    }

    /// Album order needs multiple sort keys for disc and track, beyond the single video sort
    /// field.
    func musicItems(
        userID: String,
        parentID: String?,
        includeItemTypes: [String],
        recursive: Bool,
        startIndex: Int,
        limit: Int,
        sortBy: String,
        sortOrder: String,
        artistID: String? = nil,
        searchTerm: String? = nil,
        includeTotal: Bool = true,
        filters: [String] = []
    ) async throws -> ItemsResponse {
        var queryItems = [
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: sortOrder),
            URLQueryItem(name: "Fields", value: "Genres,ChildCount,PrimaryImageAspectRatio"),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableTotalRecordCount", value: includeTotal ? "true" : "false")
        ]
        if let searchTerm {
            queryItems.append(URLQueryItem(name: "SearchTerm", value: searchTerm))
            if includeItemTypes == ["Playlist"] {
                queryItems.append(URLQueryItem(name: "MediaTypes", value: "Audio"))
            }
        }
        if let parentID, !parentID.isEmpty {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        if let artistID, !artistID.isEmpty {
            queryItems.append(URLQueryItem(name: "ArtistIds", value: artistID))
        }
        if !filters.isEmpty {
            queryItems.append(URLQueryItem(name: "Filters", value: filters.joined(separator: ",")))
        }
        if recursive {
            queryItems.append(URLQueryItem(name: "Recursive", value: "true"))
        }
        if !includeItemTypes.isEmpty {
            queryItems.append(URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes.joined(separator: ",")))
        }
        let endpoint = Endpoint(path: "/Users/\(userID)/Items", queryItems: queryItems, headers: authHeaders)
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
    }

    func artists(
        userID: String,
        parentID: String?,
        startIndex: Int,
        limit: Int,
        sortOrder: String = "Ascending",
        searchTerm: String? = nil,
        includeTotal: Bool = true
    ) async throws -> ItemsResponse {
        var queryItems = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "SortBy", value: "SortName"),
            URLQueryItem(name: "SortOrder", value: sortOrder),
            URLQueryItem(name: "Fields", value: "Genres,ChildCount"),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
            URLQueryItem(name: "EnableTotalRecordCount", value: includeTotal ? "true" : "false")
        ]
        if let searchTerm {
            queryItems.append(URLQueryItem(name: "SearchTerm", value: searchTerm))
        }
        if let parentID, !parentID.isEmpty {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        let endpoint = Endpoint(path: "/Artists", queryItems: queryItems, headers: authHeaders)
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
    }

    func musicGenres(
        userID: String,
        parentID: String?,
        startIndex: Int,
        limit: Int
    ) async throws -> ItemsResponse {
        var queryItems = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "SortBy", value: "SortName"),
            URLQueryItem(name: "SortOrder", value: "Ascending"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true")
        ]
        if let parentID, !parentID.isEmpty {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        let endpoint = Endpoint(path: "/MusicGenres", queryItems: queryItems, headers: authHeaders)
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
    }

    func playlistItems(
        userID: String, playlistID: String, start: Int? = nil, limit: Int? = nil
    ) async throws -> ItemsResponse {
        var query = [
            URLQueryItem(name: "UserId", value: userID),
            URLQueryItem(name: "Fields", value: "Genres,PrimaryImageAspectRatio,\(Self.homeRowSortFields)"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true")
        ]
        if let start { query.append(URLQueryItem(name: "StartIndex", value: String(start))) }
        if let limit { query.append(URLQueryItem(name: "Limit", value: String(limit))) }
        let endpoint = Endpoint(
            path: "/Playlists/\(playlistID)/Items",
            queryItems: query,
            headers: authHeaders
        )
        return try await http.decode(ItemsResponse.self, from: endpoint, baseURL: baseURL)
    }

    /// Keep audio stream instructions credential-free. Attach authentication and per-play
    /// session only when playback begins.
    func audioStreamResource(itemID: String, profile: JellyfinMusicDirectPlayProfile) throws -> AuthenticatedHTTPResource {
        var pathComponents = URLComponents()
        pathComponents.path = "/Audio/\(itemID)/universal"
        let query = try [
            AuthenticatedHTTPQueryItem(
                name: "DeviceId",
                value: deviceProfile.deviceID
            ),
            AuthenticatedHTTPQueryItem(
                name: "MaxStreamingBitrate",
                value: String(musicMaxStreamingBitrate)
            ),
            AuthenticatedHTTPQueryItem(
                name: "Container",
                value: profile.universalContainers
            ),
            AuthenticatedHTTPQueryItem(name: "TranscodingContainer", value: "ts"),
            AuthenticatedHTTPQueryItem(name: "TranscodingProtocol", value: "hls"),
            AuthenticatedHTTPQueryItem(name: "AudioCodec", value: "aac")
        ]
        return try AuthenticatedHTTPResource(
            pathBase: .configuredBaseURL,
            path: String(
                pathComponents.percentEncodedPath.drop(while: { $0 == "/" })
            ),
            queryItems: query
        )
    }

    /// Lyrics may be plain or timed in ticks. A 404 means the server has no lyrics.
    func lyrics(itemID: String) async throws -> LyricDto {
        let endpoint = Endpoint(path: "/Audio/\(itemID)/Lyrics", headers: authHeaders)
        return try await http.decode(LyricDto.self, from: endpoint, baseURL: baseURL)
    }

    /// Include the image revision tag in the URL so replaced artwork invalidates cached copies.
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?, tag: String? = nil, index: Int? = nil) -> URL? {
        let typeSegment: String
        switch kind {
        case .primary: typeSegment = "Primary"
        case .backdrop: typeSegment = "Backdrop"
        case .thumb: typeSegment = "Thumb"
        case .logo: typeSegment = "Logo"
        }
        return itemImageURL(itemID: itemID, typeSegment: typeSegment, maxWidth: maxWidth, tag: tag, index: index)
    }

    func chapterImageURL(itemID: String, index: Int, tag: String) -> URL? {
        itemImageURL(itemID: itemID, typeSegment: "Chapter", maxWidth: 480, tag: tag, index: index)
    }

    private func itemImageURL(
        itemID: String, typeSegment: String, maxWidth: Int?, tag: String?, index: Int?
    ) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/Items/\(itemID)/Images/\(typeSegment)"
        // Path indexes select images; tags only validate caches. Backdrop zero may omit the
        // index, but chapter zero must include it.
        if let index, index > 0 || typeSegment == "Chapter" {
            components.path += "/\(index)"
        }
        var query: [URLQueryItem] = []
        if let maxWidth {
            query.append(URLQueryItem(name: "maxWidth", value: String(maxWidth)))
        }
        if let tag, !tag.isEmpty {
            query.append(URLQueryItem(name: "tag", value: tag))
        }
        components.queryItems = query.isEmpty ? nil : query
        return components.url
    }

    func currentProfilePhoto(userID: String) async throws -> ServerProfilePhoto? {
        guard !userID.isEmpty, !userID.contains("/"), userID != ".", userID != ".." else {
            throw AppError.invalidResponse
        }
        var headers = authHeaders
        headers["Cache-Control"] = "no-cache"
        var endpoint = Endpoint(path: "/Users/\(userID)/Images/Primary",
                                queryItems: [.init(name: "maxWidth", value: "240")],
                                headers: headers, redirectPolicy: .sameOrigin)
        endpoint.maximumResponseBytes = ServerProfilePhoto.maximumBytes
        do {
            return .bytes(try await http.send(endpoint, baseURL: baseURL).0)
        } catch AppError.notFound {
            return nil
        }
    }

    /// Avatar URLs may carry a token for servers that protect user images.
    public func userAvatarURL(userID: String, maxWidth: Int?, token: String?) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/Users/\(userID)/Images/Primary"
        var queryItems: [URLQueryItem] = []
        if let maxWidth {
            queryItems.append(URLQueryItem(name: "maxWidth", value: String(maxWidth)))
        }
        if let token, !token.isEmpty {
            queryItems.append(URLQueryItem(name: "api_key", value: token))
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url
    }

}

private struct PlaybackProgressBody: Encodable {
    let ItemId: String
    let PlaySessionId: String?
    let PositionTicks: Int64
    let IsPaused: Bool
}

private struct EmbyPlayedStateResponse: Decodable {
    struct UserDataValue: Decodable {
        let Played: Bool
    }
    let UserData: UserDataValue
}

/// LastPlayedDate keeps resumed titles in the recency feed. Supply the existing Played flag only
/// for Emby.
private struct UpdateUserItemDataBody: Encodable {
    let PlaybackPositionTicks: Int64
    var LastPlayedDate: String?
    var Played: Bool?
}

// MARK: - Reachability latching

/// Share reachability across transports under a lock. Withdraw local preference when an unreachable
/// server stops answering.
final class ReachabilityLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var confirmed = false

    var isConfirmed: Bool {
        lock.lock(); defer { lock.unlock() }
        return confirmed
    }

    func confirm() {
        lock.lock(); defer { lock.unlock() }
        confirmed = true
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        confirmed = false
    }
}

/// Only transport-level unreachability clears confirmation. An HTTP error still means the server
/// answered.
struct ReachabilityObservingHTTPClient: HTTPClient {
    let wrapped: HTTPClient
    let latch: ReachabilityLatch

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        do {
            let result = try await wrapped.send(endpoint, baseURL: baseURL)
            latch.confirm()
            return result
        } catch AppError.serverUnreachable {
            latch.invalidate()
            throw AppError.serverUnreachable
        }
    }

    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        do {
            let result = try await wrapped.sendRaw(endpoint, baseURL: baseURL)
            if (200..<300).contains(result.1.statusCode) { latch.confirm() }
            return result
        } catch AppError.serverUnreachable {
            latch.invalidate()
            throw AppError.serverUnreachable
        }
    }
}
