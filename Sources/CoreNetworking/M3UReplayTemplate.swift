import CoreModels
import Foundation

/// Source-private delivery information; persist only inside an authenticated, encrypted record.
public struct M3UReplayTemplate: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private enum Mode: String, Codable { case `default`, append }
    private let mode: Mode
    private let template: String
    public let availability: LiveTVReplayAvailability
    public var description: String { "M3UReplayTemplate(redacted)" }
    public var debugDescription: String { description }

    init?(attributes: [String: String], liveURL: URL) {
        guard let mode = attributes["catchup"].flatMap({ Mode(rawValue: $0.lowercased()) }),
              let days = attributes["catchup-days"].flatMap(Int.init),
              let availability = LiveTVReplayAvailability(retentionDays: days),
              attributes["catchup-correction"].map({ Double($0) == 0 }) != false,
              let template = attributes["catchup-source"] else { return nil }
        self.mode = mode
        self.template = template
        self.availability = availability
        guard render(liveURL: liveURL, start: 946_684_800, end: 946_688_400) != nil else { return nil }
    }

    public func url(liveURL: URL, start: Date, end: Date, at now: Date) -> URL? {
        guard let interval = availability.playableInterval(start: start, end: end, at: now) else { return nil }
        return render(liveURL: liveURL, start: Int64(interval.start.timeIntervalSince1970),
                      end: Int64(interval.end.timeIntervalSince1970))
    }

    private func render(liveURL: URL, start: Int64, end: Int64) -> URL? {
        guard template.utf8.count <= 4_096,
              template.utf8.allSatisfy({ (33...126).contains($0) }),
              !template.contains(where: { "\\|#".contains($0) }),
              template.contains("{utc}") || template.contains("{start}"),
              template.contains("{duration}") || template.contains("{utcend}") || template.contains("{end}"),
              liveURL.fragment == nil else { return nil }
        var text = template
        for (token, value) in [("${start}", start), ("${end}", end), ("${duration}", end - start),
                               ("{utc}", start), ("{start}", start), ("{utcend}", end),
                               ("{end}", end), ("{duration}", end - start)] {
            text = text.replacingOccurrences(of: token, with: String(value))
        }
        guard let decoded = text.removingPercentEncoding,
              !decoded.contains(where: { "\\{}$".contains($0) }),
              !decoded.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        let url: URL?
        switch mode {
        case .default:
            guard (text.hasPrefix("/") && !text.hasPrefix("//")) || text.lowercased().hasPrefix("https://")
                    || text.lowercased().hasPrefix("http://") else { return nil }
            if let schemeEnd = template.range(of: "://"), !template.hasPrefix("/") {
                let authority = template[schemeEnd.upperBound...].prefix { $0 != "/" && $0 != "?" }
                guard !authority.contains("{"), !authority.contains("}") else { return nil }
            }
            url = URL(string: text, relativeTo: liveURL)?.absoluteURL
        case .append:
            guard text.first == "?" || text.first == "&", text.count > 1,
                  var parts = URLComponents(url: liveURL, resolvingAgainstBaseURL: false) else { return nil }
            let suffix = String(text.dropFirst())
            guard !suffix.contains("?"), let query = URLComponents(string: "?" + suffix),
                  let appended = query.queryItems, !appended.isEmpty,
                  appended.allSatisfy({ !$0.name.isEmpty && $0.value != nil }),
                  Set(appended.map(\.name)).count == appended.count,
                  Set(appended.map(\.name)).isDisjoint(with: (parts.queryItems ?? []).map(\.name)),
                  let encoded = query.percentEncodedQuery else { return nil }
            // Preserve signed query item order and encoding.
            let prefix = parts.percentEncodedQuery.flatMap { $0.isEmpty ? nil : $0 + "&" } ?? ""
            parts.percentEncodedQuery = prefix + encoded
            url = parts.url
        }
        guard let url, url.absoluteString.utf8.count <= 16_384, url != liveURL, LiveTVPlaylistSource.isSupportedURL(url),
              IPTVCredential.sameOrigin(liveURL, url) else { return nil }
        return url
    }
}
