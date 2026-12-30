#if canImport(Foundation)
import Foundation
import CoreModels
import CoreNetworking

public protocol PersonBiographyProvider: Sendable {
    var id: MetadataSource { get }

    func biography(for name: String, role: String?) async -> String?
    func biography(for name: String, role: String?, language: String) async -> String?
}

public extension PersonBiographyProvider {
    func biography(for name: String, role: String?, language: String) async -> String? {
        await biography(for: name, role: role)
    }
}

public struct WikipediaPersonBiographyProvider: PersonBiographyProvider {
    public let id = MetadataSource.wikipedia

    private let language: String
    private let http: MetadataDiscoveryHTTPClient
    private let maximumCandidates: Int
    private let maximumLength: Int

    public init(language: String = "en", maximumCandidates: Int = 5, maximumLength: Int = 1200,
                http: MetadataDiscoveryHTTPClient = .init()) {
        self.language = language
        self.http = http
        self.maximumCandidates = maximumCandidates
        self.maximumLength = maximumLength
    }

    public func biography(for name: String, role: String?) async -> String? {
        await biography(for: name, role: role, language: language)
    }

    public func biography(for name: String, role: String?, language: String) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let url = searchURL(for: trimmed, language: language) else { return nil }
        let started = Date()
        let response: SearchResponse
        do {
            response = try await http.decode(SearchResponse.self, from: URLRequest(url: url))
        } catch is CancellationError {
            return nil
        } catch {
            PlozzLog.networking.error("Wikipedia biography lookup failed.")
            PersonDiagnostics.emit(
                "wiki.http name=\(trimmed) result=FAILED ms=\(Int(Date().timeIntervalSince(started) * 1000))"
            )
            return nil
        }
        let httpMS = Int(Date().timeIntervalSince(started) * 1000)

        let candidates = (response.query?.pages ?? [])
            .enumerated()
            .sorted {
                ($0.element.index ?? $0.offset, $0.offset) < ($1.element.index ?? $1.offset, $1.offset)
            }
            .map(\.element)

        for page in candidates {
            guard Self.isPlausiblePerson(page: page, name: trimmed) else { continue }
            guard let extract = page.extract?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !extract.isEmpty
            else { continue }
            PersonDiagnostics.emit(
                "wiki.http name=\(trimmed) result=hit title=\(page.title ?? "?") "
                + "candidates=\(candidates.count) ms=\(httpMS)"
            )
            if !LanguageMatch.matches(language, "en") {
                do {
                    if let localized = try await WikipediaLocalizedText.extract(
                        links: page.langlinks ?? [], language: language, http: http
                    ) {
                        return Self.trimmed(localized.text, to: maximumLength)
                    }
                } catch is CancellationError {
                    return nil
                } catch {
                    PlozzLog.networking.error("Wikipedia biography translation failed; retaining available biography.")
                }
            }
            guard !Task.isCancelled else { return nil }
            return Self.trimmed(extract, to: maximumLength)
        }
        PersonDiagnostics.emit(
            "wiki.http name=\(trimmed) result=REJECTED candidates=\(candidates.count) "
            + "titles=[\(candidates.prefix(4).map { $0.title ?? "?" }.joined(separator: "|"))] "
            + "descs=[\(candidates.prefix(4).map { $0.description ?? "-" }.joined(separator: "|"))] "
            + "ms=\(httpMS)"
        )
        return nil
    }

    private func searchURL(for name: String, language: String) -> URL? {
        var components = URLComponents(string: "https://en.wikipedia.org/w/api.php")
        components?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch", value: name),
            URLQueryItem(name: "gsrlimit", value: String(maximumCandidates)),
            URLQueryItem(name: "prop", value: "extracts|description|langlinks"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "exlimit", value: String(maximumCandidates)),
            URLQueryItem(name: "redirects", value: "1"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2")
        ]
        components?.queryItems?.append(contentsOf: WikipediaLocalizedText.linkParameters(language: language))
        return components?.url
    }

    static func isPlausiblePerson(page: SearchResponse.Page, name: String) -> Bool {
        let title = page.title ?? ""
        guard !title.isEmpty else { return false }
        let titleTokens = tokens(of: title.replacingOccurrences(
            of: "\\([^)]*\\)", with: " ", options: .regularExpression
        ))
        let nameTokens = tokens(of: name)
        guard !nameTokens.isEmpty else { return false }
        guard Set(nameTokens) == Set(titleTokens) else { return false }

        let description = (page.description ?? "").lowercased()
        guard !description.isEmpty else { return false }
        guard !description.contains("disambiguation"),
              !description.contains("referred to by the same term")
        else { return false }
        return screenOccupations.contains { description.contains($0) }
    }

    private static let screenOccupations = [
        "actor", "actress", "voice art", "seiyu", "seiyū",
        "director", "filmmaker", "screenwriter", "producer",
        "comedian", "singer", "musician", "presenter", "television"
    ]

    private static func tokens(of value: String) -> [String] {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    static func trimmed(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let clipped = String(text.prefix(limit))
        if let lastStop = clipped.lastIndex(where: { ".!?".contains($0) }) {
            let sentence = String(clipped[...lastStop])
            if sentence.count > limit / 2 { return sentence }
        }
        return clipped.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    struct SearchResponse: Decodable, Sendable {
        struct Page: Decodable, Sendable {
            let title: String?
            let extract: String?
            let description: String?
            let index: Int?
            var langlinks: [WikipediaLocalizedText.Link]? = nil
        }
        struct Query: Decodable, Sendable {
            let pages: [Page]?

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if let list = try? container.decode([Page].self, forKey: .pages) {
                    pages = list
                } else if let map = try? container.decode([String: Page].self, forKey: .pages) {
                    pages = map.values.sorted { ($0.index ?? .max) < ($1.index ?? .max) }
                } else {
                    pages = nil
                }
            }

            private enum CodingKeys: String, CodingKey { case pages }
        }
        let query: Query?
    }
}
#endif
