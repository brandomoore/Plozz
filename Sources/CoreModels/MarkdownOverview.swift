import Foundation

public extension String {
    var overviewMarkdown: AttributedString? {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: self, options: options) else { return nil }
        guard contains("<") else { return parsed }
        return parsed.resolvingOverviewItalics()
    }

    var overviewPlainText: String {
        String(overviewWithoutLinks.characters)
    }

    var overviewWithoutLinks: AttributedString {
        let deAniDB = Self.flattenedAniDBLinks(self)
        var attributed = deAniDB.overviewMarkdown ?? AttributedString(deAniDB)
        attributed.link = nil
        return attributed
    }

    /// Exclude parentheses from AniDB URLs so a Markdown link cannot consume its closing
    /// parenthesis and the next link's label.
    private static func flattenedAniDBLinks(_ text: String) -> String {
        guard !text.isEmpty, let regex = aniDBLink else { return text }
        let range = NSRange(text.startIndex..., in: text)
        guard regex.firstMatch(in: text, options: [], range: range) != nil else { return text }
        return regex
            .stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "$1")
            .replacingOccurrences(of: "[ \t]{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let aniDBLink = try? NSRegularExpression(
        pattern: #"https?://[^\s\[\]()]+[ \t]*\[([^\]]+)\]"#,
        options: []
    )
}

private extension AttributedString {
    func resolvingOverviewItalics() -> AttributedString {
        let text = String(characters)
        var result = AttributedString()
        var pending = AttributedString()
        var tags: [String] = []
        var cursor = startIndex
        for match in text.matches(of: #/<(\/?)(i|em)\s*>/#.ignoresCase()) {
            guard let range = Range(match.range, in: self),
                  self[range].inlinePresentationIntent?.contains(.inlineHTML) == true || self[range].link != nil
            else { continue }
            if tags.isEmpty { result.append(self[cursor..<range.lowerBound]) }
            else { pending.append(self[cursor..<range.lowerBound]) }
            cursor = range.upperBound
            let tag = match.2.lowercased()
            if match.1.isEmpty {
                tags.append(tag)
            } else if tags.last == tag {
                tags.removeLast()
                if tags.isEmpty {
                    for run in pending.runs {
                        pending[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(.emphasized)
                    }
                    result.append(pending)
                    pending = AttributedString()
                }
            }
        }
        guard cursor != startIndex else { return self }
        result.append(pending)
        result.append(self[cursor...])
        return result
    }
}
