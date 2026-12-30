#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public extension AttributedString {
    func legibleLinks(color: Color, underline: Bool = true) -> AttributedString {
        var copy = self
        let linkRanges = copy.runs.filter { $0.link != nil }.map(\.range)
        for range in linkRanges {
            copy[range].foregroundColor = color
            if underline {
                copy[range].underlineStyle = .single
            }
        }
        return copy
    }
}

public extension String {
    func overviewMarkdownWithLegibleLinks(
        textColor: Color,
        accent: Color
    ) -> AttributedString {
        let linkColor = textColor
            .mix(with: accent, by: 0.38)
            .opacity(0.9)
        return (overviewMarkdown ?? AttributedString(self)).legibleLinks(color: linkColor)
    }
}
#endif
