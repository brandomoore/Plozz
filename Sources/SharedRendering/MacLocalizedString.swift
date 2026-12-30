#if os(macOS)
import Foundation

extension LocalizedStringResource {
    package func macString(locale: Locale) -> String {
        var resource = self
        resource.locale = locale
        return String(localized: resource) // l10n:content — native labels require a String in the current locale
    }
}
#endif
