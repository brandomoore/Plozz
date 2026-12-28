import Foundation

/// A short lookup label, not a credential or proof of delivery.
public struct DiagnosticReference: Equatable, Sendable {
    public let code: String

    public init() {
        let alphabet = Array("23456789ABCDEFGHJKMNPQRSTUVWXYZ".utf8)
        code = String(decoding: (0..<5).map { _ in alphabet[Int.random(in: alphabet.indices)] }, as: UTF8.self)
    }

    public var issueDraftURL: URL {
        AppLinks.repository.appending(path: "issues/new").appending(queryItems: [
            URLQueryItem(name: "template", value: "bug_report.yml"),
            URLQueryItem(name: "report-code", value: code)
        ])
    }
}

/// Secret-free environment context and prefilled GitHub issue URL.
public struct DiagnosticsReport {
    public let appVersion: String
    public let appBuild: String
    public let marketingVersion: String?
    public let providers: String
    public let repoURL: String
    public let recentLogTail: String
    private let episodeRail: EpisodeRailDiagnostic?

    public init(
        appVersion: String,
        appBuild: String,
        providers: String,
        repoURL: String,
        recentLogTail: String = "",
        marketingVersion: String? = nil,
        episodeRail: EpisodeRailDiagnostic? = nil
    ) {
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.marketingVersion = marketingVersion
        self.providers = providers
        self.episodeRail = episodeRail
        self.repoURL = repoURL
        self.recentLogTail = recentLogTail.count > 400
            ? "…" + String(recentLogTail.suffix(400))
            : recentLogTail
    }

    public var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let number = version.patchVersion == 0
            ? "\(version.majorVersion).\(version.minorVersion)"
            : "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return "\(Self.platformName) \(number)"
    }

    public var deviceModel: String {  // l10n:content — developer-facing diagnostic (GitHub bug-report template)
        let model = Self.machineIdentifier
        return model.isEmpty ? "Apple device" : model
    }

    /// The hardware model identifier (for example `AppleTV6,2`), empty if unknown.
    public static let machineIdentifier: String = {
        var info = utsname()
        uname(&info)
        let bytes = Mirror(reflecting: info.machine).children
            .compactMap { $0.value as? Int8 }
            .filter { $0 != 0 }
            .map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }()

    public var environmentBlock: String {  // l10n:content — developer-facing diagnostic (GitHub bug-report template)
        let appleVersion = marketingVersion.flatMap {
            $0 == appVersion ? nil : "\n- Apple version: \($0)"
        } ?? ""
        return """
        - Plozz: \(appVersion) (build \(appBuild))
        - \(systemVersion)
        - Device: \(deviceModel)
        - Provider(s): \(providers)\(appleVersion)
        """
    }

    public var newIssueURLString: String {  // l10n:content — developer-facing diagnostic (GitHub bug-report template)
        let base = repoURL.hasSuffix("/") ? String(repoURL.dropLast()) : repoURL
        guard var components = URLComponents(string: base + "/issues/new") else {
            return base + "/issues/new"
        }
        components.queryItems = [
            URLQueryItem(name: "labels", value: "bug"),
            URLQueryItem(name: "title", value: "[Bug] "),
            URLQueryItem(name: "body", value: issueBody)
        ]
        return components.url?.absoluteString ?? (base + "/issues/new")
    }

    public var newIssueURL: URL? {
        URL(string: newIssueURLString)
    }

    public var newIssueShortURL: String {
        let base = repoURL.hasSuffix("/") ? String(repoURL.dropLast()) : repoURL
        return base.replacingOccurrences(of: "https://", with: "") + "/issues/new"
    }

    private var issueBody: String {  // l10n:content — developer-facing diagnostic (GitHub bug-report template)
        var body = """
        **What happened?**


        **Steps to reproduce**
        1.\u{0020}

        **What did you expect?**


        **Report code (if you sent diagnostics)**


        ---
        _Environment (auto-filled by Plozz — please keep):_
        \(environmentBlock)
        """
        // Use the QR's limited scan area for the relevant selection instead of a generic log tail.
        if let episodeRail {
            body += "\n\n```\n\(episodeRail.supportText)\n```"
        } else if !recentLogTail.isEmpty {
            body += """


            <details><summary>Recent activity (auto-filled)</summary>

            ```
            \(recentLogTail)
            ```
            </details>
            """
        }
        return body
    }

    private static var platformName: String {  // l10n:content — developer-facing diagnostic (GitHub bug-report template)
        #if os(tvOS)
        "tvOS"
        #elseif os(iOS)
        "iOS"
        #else
        "Apple OS"
        #endif
    }
}
