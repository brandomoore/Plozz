import Foundation

// MARK: - Shared content category

public typealias ContentCategory = SubtitleContentCategory

// MARK: - Audio language preference

public enum AudioLanguagePreference: Codable, Equatable, Hashable, Sendable {
    case original
    case device
    case language(String)

    public static let pickerOptions: [Self] = [.original, .device] +
        SubtitleLanguageCatalog.languages.flatMap { language -> [Self] in
            let codes: [String] = switch language.code {
            case "fr": ["fr", "fr-FR", "fr-CA"]
            case "es": ["es", "es-ES", "es-419"]
            case "pt": ["pt", "pt-BR", "pt-PT"]
            case "zh": ["zh", "cmn", "yue"]
            default: [language.code]
            }
            return codes.map(Self.language)
        }

    private static let originalToken = "original"
    private static let deviceToken = "device"
    private static let languagePrefix = "lang:"

    public var explicitLanguageCode: String? {
        if case let .language(code) = self { return code }
        return nil
    }

    // MARK: Token (de)serialization

    public var token: String {
        switch self {
        case .original: return Self.originalToken
        case .device: return Self.deviceToken
        case .language(let code): return Self.languagePrefix + code
        }
    }

    public init(token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == Self.originalToken {
            self = .original
        } else if trimmed == Self.deviceToken {
            self = .device
        } else if trimmed.hasPrefix(Self.languagePrefix) {
            let code = String(trimmed.dropFirst(Self.languagePrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self = code.isEmpty ? .original : .language(code)
        } else if !trimmed.isEmpty {
            self = .language(trimmed)
        } else {
            self = .original
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(token: try container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(token)
    }
}

// MARK: - Policy

public struct AudioPolicy: Codable, Equatable, Sendable {
    public var basePreference: AudioLanguagePreference
    public var overrides: [ContentCategory: AudioLanguagePreference]

    public init(
        basePreference: AudioLanguagePreference = .original,
        overrides: [ContentCategory: AudioLanguagePreference] = [:]
    ) {
        self.basePreference = basePreference
        self.overrides = overrides
    }

    public func effectivePreference(for category: ContentCategory) -> AudioLanguagePreference {
        overrides[category] ?? basePreference
    }

    // MARK: Seeds

    public static func inheriting(from settings: PlaybackSettings) -> AudioPolicy {
        AudioPolicy(basePreference: settings.audioLanguagePreference)
    }

    public static func resolved(
        base: AudioLanguagePreference,
        overrides: [ContentCategory: AudioLanguagePreference]
    ) -> AudioPolicy {
        AudioPolicy(basePreference: base, overrides: overrides)
    }

    public static func smartDefaultOverrides() -> [ContentCategory: AudioLanguagePreference] {
        [
            .anime: .original,
            .movie: .device,
            .tvShow: .device
        ]
    }
}
