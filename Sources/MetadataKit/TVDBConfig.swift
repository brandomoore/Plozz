import Foundation

public struct TVDBConfig: Sendable, Equatable {
    public var apiKey: String?
    public var apiBaseURL: URL

    public init(apiKey: String? = nil, apiBaseURL: URL = URL(string: "https://api4.thetvdb.com/v4")!) {
        self.apiKey = Self.sanitize(apiKey)
        self.apiBaseURL = apiBaseURL
    }

    public var isConfigured: Bool { apiKey != nil }

    public static func resolved(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TVDBConfig {
        let plistKey = bundle.object(forInfoDictionaryKey: "TVDBAPIKey") as? String
        return TVDBConfig(apiKey: sanitize(plistKey) ?? sanitize(environment["TVDB_API_KEY"]))
    }

    private static func sanitize(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, !trimmed.contains("$(")
        else { return nil }
        return trimmed
    }
}

enum TVDBLocale {
    static func languageIdentifier(_ identifier: String) -> String {
        let language = Locale.Language(identifier: identifier)
        let code = language.languageCode?.identifier
        if code == "nb" || code == "no" { return "nor" }
        if code == "pt", language.region?.identifier == "BR" { return "pt" }
        if code == "zh", language.script?.identifier == "Hant" { return "zhtw" }
        return language.languageCode?.identifier(.alpha3) ?? identifier.lowercased()
    }

    static func countryIdentifier(_ identifier: String) -> String {
        Locale(identifier: "und_\(identifier)").region?.identifier.lowercased() ?? identifier.lowercased()
    }
}
