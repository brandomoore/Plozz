import CoreModels
import CoreNetworking
import Foundation

public actor CommonsArtwork {
    public static let shared = CommonsArtwork()

    struct Credit: Codable, Equatable {
        let file: String
        let author: String?
        let license: String
        let terms: URL?
        let checked: Date

        var attribution: PlozzAttribution {
            let source = URL(string: "https://commons.wikimedia.org/wiki/")!.appendingPathComponent("File:" + file)
            let details = [author, license, terms?.absoluteString, source.absoluteString].compactMap { $0 }
            return PlozzAttribution(title: file, detail: details.joined(separator: "\n"))
        }
    }

    private let directory: URL
    private let http: MetadataDiscoveryHTTPClient
    private let limiter = RateLimiter(requestsPerSecond: 2, burst: 2)
    private var credits: [String: Credit]?
    private var requests: [String: Task<Credit?, Never>] = [:]

    init(
        directory: URL = URL.cachesDirectory.appending(path: "Plozz/Commons"),
        http: MetadataDiscoveryHTTPClient = .init()
    ) {
        self.directory = directory
        self.http = http
    }

    public func attributions() -> [PlozzAttribution] {
        load()
        return (credits ?? [:]).values.sorted { $0.file < $1.file }.map(\.attribution)
    }

    private var fileURL: URL { directory.appending(path: "credits.json") }

    private func load() {
        guard credits == nil else { return }
        credits = [:]
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            credits = try JSONDecoder().decode([String: Credit].self, from: Data(contentsOf: fileURL))
        } catch {
            PlozzLog.networking.error("Could not read Commons credits. Rechecking artwork.")
        }
    }

    static func fileName(for url: URL) -> String? {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil else { return nil }
        let path = url.pathComponents
        switch url.host {
        case "commons.wikimedia.org":
            guard path.count == 4, path[1] == "wiki", path[2] == "Special:FilePath" else { return nil }
        case "upload.wikimedia.org":
            guard path.count == 6, path[1] == "wikipedia", path[2] == "commons" else { return nil }
        default: return nil
        }
        let file = url.lastPathComponent.replacingOccurrences(of: "_", with: " ")
        guard !file.isEmpty, file.utf8.count <= 255, !file.contains("|"), !file.contains("/"),
              file.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return file
    }

    func approved(_ url: URL?) async -> URL? {
        guard let url, let file = Self.fileName(for: url), !Task.isCancelled else { return nil }
        load()
        if let credit = credits?[file], Date().timeIntervalSince(credit.checked) < 30 * 86_400 { return url }
        if let pending = requests[file] {
            let result = await pending.value
            return result != nil && !Task.isCancelled ? url : nil
        }
        let request = Task { await fetchAndRecord(file) }
        requests[file] = request
        let result = await request.value
        requests[file] = nil
        return result != nil && !Task.isCancelled ? url : nil
    }

    private func fetchAndRecord(_ file: String) async -> Credit? {
        guard let title = ("File:" + file).addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "https://commons.wikimedia.org/w/api.php?action=query&format=json&formatversion=2&prop=imageinfo&iiprop=extmetadata&titles=\(title)") else { return nil }
        await limiter.acquire()
        do {
            let data = try await http.data(for: URLRequest(url: url))
            guard let credit = Self.credit(for: file, data: data) else { return nil }
            var updated = credits ?? [:]
            updated[file] = credit
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: fileURL, options: .atomic)
            credits = updated
            return credit
        } catch {
            if !Task.isCancelled { PlozzLog.networking.error("Could not verify or save Commons artwork credit.") }
            return nil
        }
    }

    static func credit(for file: String, data: Data) -> Credit? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = root["query"] as? [String: Any], let pages = query["pages"] as? [[String: Any]],
              pages.count == 1, let page = pages.first, page["title"] as? String == "File:" + file,
              let info = (page["imageinfo"] as? [[String: Any]])?.first,
              let metadata = info["extmetadata"] as? [String: Any] else { return nil }
        func text(_ key: String) -> String? {
            guard let raw = (metadata[key] as? [String: Any])?["value"] as? String else { return nil }
            let value = raw.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        guard let license = text("LicenseShortName"), text("Restrictions") == nil,
              text("NonFree") != "true" else { return nil }
        let author = text("Attribution") ?? text("Artist")
        if ["Public domain", "CC0", "CC0 1.0"].contains(license), text("AttributionRequired") != "true" {
            return Credit(file: file, author: author, license: license, terms: nil, checked: Date())
        }
        guard let author, author.lowercased() != "unknown author",
              let version = license.split(separator: " ").last,
              ["1.0", "2.0", "2.5", "3.0", "4.0"].contains(version),
              license == "CC BY \(version)" || license == "CC BY-SA \(version)",
              let stated = text("LicenseUrl") else { return nil }
        let kind = license.contains("-SA") ? "by-sa" : "by"
        let terms = "https://creativecommons.org/licenses/\(kind)/\(version)/"
        guard stated.replacingOccurrences(of: "http://", with: "https://") == terms else { return nil }
        return Credit(file: file, author: author, license: license, terms: URL(string: terms), checked: Date())
    }
}
