#if os(macOS)
import Foundation

extension LocalizedStringResource {
    /// Resolve at the AppKit or media-metadata boundary, never when storing the resource.
    package func macString(locale: Locale) -> String {
        var resource = self
        resource.locale = locale
        return String(localized: resource) // l10n:content — native labels require a String in the current locale
    }
}
#endif
