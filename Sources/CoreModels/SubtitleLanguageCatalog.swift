import Foundation

public enum SubtitleLanguageCatalog {
    public static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
        ("it", "Italian"), ("pt", "Portuguese"), ("nl", "Dutch"), ("sv", "Swedish"),
        ("no", "Norwegian"), ("da", "Danish"), ("fi", "Finnish"), ("pl", "Polish"),
        ("ru", "Russian"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"),
        ("ar", "Arabic"), ("tr", "Turkish"), ("el", "Greek")
    ]

    public static func displayName(
        forCode code: String?,
        in locale: Locale = .current
    ) -> String? {
        guard let normalized = LanguageMatch.normalized(code) else { return nil }
        return locale.localizedString(forLanguageCode: normalized)
            ?? languages.first { $0.code == normalized }?.name
    }
}
