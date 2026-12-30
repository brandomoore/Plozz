#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public extension MediaLibrary {
    var displayName: Text {
        guard let localizedTitle else { return Text(verbatim: title) }
        return Text(localizedTitle)
    }

    func displayName(in locale: Locale) -> String {
        guard var resource = synthesizedName?.title else { return title }
        resource.locale = locale
        return String(localized: resource) // l10n:content — UIKit boundary for an existing localized library name
    }
}

public extension LibrarySection {
    var displayName: Text {
        guard let localizedTitle else { return Text(verbatim: title) }
        let heading = Text(localizedTitle)
        guard let localizedTitleSuffix else { return heading }
        return heading + Text(verbatim: localizedTitleSuffix)
    }
}
#endif
