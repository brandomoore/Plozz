import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct TMDbNetworkLogo: Codable, Equatable, Sendable {
    public let networkID: Int
    public let name: String
    public let originCountry: String?
    public let filePath: String?
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let variantPaths: [String]?

    public init(
        networkID: Int, name: String, originCountry: String?, filePath: String?,
        pixelWidth: Int? = nil, pixelHeight: Int? = nil, variantPaths: [String]? = nil
    ) {
        self.variantPaths = variantPaths
        self.networkID = networkID
        self.name = name
        self.originCountry = originCountry
        self.filePath = filePath
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    public var logoURL: URL? { filePath.flatMap(TMDbNetworkLogoClient.imageURL(filePath:)) }

    public var variantURLs: [URL] {
        ([filePath].compactMap { $0 } + (variantPaths ?? [])).compactMap(TMDbNetworkLogoClient.imageURL(filePath:)).reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        }
    }
}

public struct TMDbNetworkLogoClient: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case disabled
        case unavailable
        case invalidResponse
    }

    public static let imageBase = "https://image.tmdb.org/t/p/original"

    private let access: TMDbAccess
    private let http: MetadataDiscoveryHTTPClient
    private let limiter: RateLimiter
    private let breaker: ProviderCircuitBreaker

    public init(
        access: TMDbAccess,
        http: MetadataDiscoveryHTTPClient = MetadataDiscoveryHTTPClient(),
        limiter: RateLimiter = RateLimiter(requestsPerSecond: 10, burst: 5),
        breaker: ProviderCircuitBreaker = ProviderCircuitBreaker()
    ) {
        self.access = access
        self.http = http
        self.limiter = limiter
        self.breaker = breaker
    }

    public var isEnabled: Bool { access.isEnabled }

    public static func imageURL(filePath: String) -> URL? {
        guard filePath.hasPrefix("/"), !filePath.contains("?"), !filePath.contains("#") else { return nil }
        return URL(string: imageBase + filePath)
    }

    public func logo(forNetworkID id: Int) async throws -> TMDbNetworkLogo? {
        guard let details = try await get(DetailsResponse.self, path: "/3/network/\(id)") else { return nil }
        let images = try await get(ImagesResponse.self, path: "/3/network/\(id)/images")
        let best = Self.bestLogo(images?.logos ?? [])
        return TMDbNetworkLogo(
            networkID: id, name: details.name ?? "",
            originCountry: details.origin_country?.trimmedNonEmpty?.uppercased(),
            filePath: best?.file_path,
            pixelWidth: best?.width, pixelHeight: best?.height,
            variantPaths: Self.rankedLogos(images?.logos ?? []).prefix(Self.maximumVariants).compactMap(\.file_path)
        )
    }

    struct DetailsResponse: Decodable, Sendable {
        let name: String?
        let origin_country: String?
    }

    struct ImagesResponse: Decodable, Sendable {
        let logos: [Image]
    }

    struct Image: Decodable, Sendable, Equatable {
        let file_path: String?
        let width: Int?
        let height: Int?
        let file_type: String?
        let vote_average: Double?
    }

    static func isVector(_ image: Image) -> Bool {
        let type = image.file_type?.lowercased()
        return type == ".svg" || type == "svg"
    }

    static let panelWidth = 702, panelHeight = 248

    static func isLargeEnough(_ image: Image) -> Bool {
        (image.width ?? 0) >= panelWidth || (image.height ?? 0) >= panelHeight
    }

    static func bestLogo(_ logos: [Image]) -> Image? { rankedLogos(logos).first }

    public static let maximumVariants = 5

    static func rankedLogos(_ logos: [Image]) -> [Image] {
        logos.filter { $0.file_path.map { $0.hasPrefix("/") } ?? false }.sorted { lhs, rhs in
            func key(_ image: Image) -> (Int, Int, Double, Int) {
                (isLargeEnough(image) ? 0 : 1, isVector(image) ? 0 : 1,
                 -(image.vote_average ?? 0), -(image.width ?? 0))
            }
            let (left, right) = (key(lhs), key(rhs))
            if left != right { return left < right }
            return (lhs.file_path ?? "") < (rhs.file_path ?? "")
        }
    }

    func get<Value: Decodable & Sendable>(_ type: Value.Type, path: String) async throws -> Value? {
        guard access.isEnabled else { throw Failure.disabled }
        guard await breaker.allow() else { throw Failure.unavailable }
        let base = access.metadataAPIBaseURL.absoluteString
        guard let url = URL(string: (base.hasSuffix("/") ? String(base.dropLast()) : base) + path) else {
            throw Failure.invalidResponse
        }
        var request = URLRequest(url: url)
        for (name, value) in access.metadataAuthorizationHeaders { request.setValue(value, forHTTPHeaderField: name) }
        await limiter.acquire()
        try Task.checkCancellation()
        do {
            let value = try await http.decode(type, from: request)
            await breaker.record(.ok)
            return value
        } catch MetadataDiscoveryHTTPError.status(404, _) {
            await breaker.record(.empty)
            return nil
        } catch MetadataDiscoveryHTTPError.status(let code, let retryAfter) {
            await breaker.record(.failure(Self.failureKind(status: code, retryAfter: retryAfter)))
            throw MetadataDiscoveryHTTPError.status(code, retryAfter: retryAfter)
        } catch is CancellationError {
            throw CancellationError()
        } catch MetadataDiscoveryHTTPError.invalidResponse {
            await breaker.record(.failure(.transient))
            throw Failure.invalidResponse
        } catch {
            if Task.isCancelled { throw CancellationError() }
            await breaker.record(.failure(.transient))
            throw error
        }
    }

    static func failureKind(status: Int, retryAfter: TimeInterval?) -> ProviderFailureKind {
        switch status {
        case 401, 403: .unauthorized
        case 429: .rateLimited(retryAfter: retryAfter)
        default: .transient
        }
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
