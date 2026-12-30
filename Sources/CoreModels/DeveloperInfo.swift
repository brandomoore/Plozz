import Foundation

public struct DeveloperInfoItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String   // l10n:content — developer-facing diagnostic panel, deliberately English  // l10n:content — developer-facing diagnostic (hidden Developer Mode / bug-report panel)
    public let value: String

    public init(id: String, label: String, value: String) {  // l10n:content — developer-facing diagnostic
        self.id = id
        self.label = label
        self.value = value
    }
}

public enum DeveloperInfo {
    public static let appGroupID = "group.com.thatcube.Plozz"

    public static func snapshot(
        bundle: Bundle = .main,
        fileManager: FileManager = .default,
        channel: AppReleaseChannel = .current
    ) -> [DeveloperInfoItem] {
        func string(_ key: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String) ?? "—"
        }

        let appName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "—"
        let bundleID = bundle.bundleIdentifier ?? "—"
        let versionIdentity = AppVersionIdentity(infoDictionary: bundle.infoDictionary ?? [:])

        let isBranded = bundleID != "com.plozz.app"

        let dsn = (bundle.object(forInfoDictionaryKey: "PlozzSentryDSN") as? String) ?? ""
        let trimmedDSN = dsn.trimmingCharacters(in: .whitespacesAndNewlines)
        let crashConfigured = !trimmedDSN.isEmpty && !(trimmedDSN.hasPrefix("$(") && trimmedDSN.hasSuffix(")"))

        let appGroupAvailable =
            fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil

        let channelLabel: String
        switch channel {
        case .debug: channelLabel = "Debug"
        case .testflight: channelLabel = "TestFlight"
        case .production: channelLabel = "App Store"
        }

        var items = [
            DeveloperInfoItem(id: "app", label: "App", value: appName),
            DeveloperInfoItem(id: "build-kind", label: "Build", value: isBranded ? "Branded (side-by-side)" : "Canonical"),
            DeveloperInfoItem(id: "bundle-id", label: "Bundle ID", value: bundleID),
            DeveloperInfoItem(id: "version", label: "Version", value: string("CFBundleShortVersionString")),
            DeveloperInfoItem(id: "build-number", label: "Build #", value: versionIdentity.displayBuild),
            DeveloperInfoItem(id: "channel", label: "Channel", value: channelLabel),
            DeveloperInfoItem(id: "app-group", label: "App Group", value: appGroupAvailable ? "Available" : "Unavailable (Top Shelf off)"),
            DeveloperInfoItem(id: "crash-endpoint", label: "Crash Endpoint", value: crashConfigured ? "Configured" : "Not configured"),
        ]
        if let release = versionIdentity.releaseVersion {
            items.insert(DeveloperInfoItem(id: "release-version", label: "Release", value: release), at: 3)
        }
        return items
    }

    public static func copyText(
        _ items: [DeveloperInfoItem],
        extra: [DeveloperInfoItem] = []
    ) -> String {
        (items + extra)
            .map { "\($0.label): \($0.value)" }
            .joined(separator: "\n")
    }
}
