import Foundation

public struct AggregatedLibrary: Codable, Hashable, Identifiable, Sendable {
    public var accountID: String
    public var accountName: String
    public var serverName: String
    public var providerKind: ProviderKind
    public var transportKind: MediaShareTransportKind?
    public var library: MediaLibrary

    public init(
        accountID: String,
        accountName: String,
        serverName: String,
        providerKind: ProviderKind,
        transportKind: MediaShareTransportKind? = nil,
        library: MediaLibrary
    ) {
        self.accountID = accountID
        self.accountName = accountName
        self.serverName = serverName
        self.providerKind = providerKind
        self.transportKind = transportKind
        self.library = library
    }

    /// Home visibility preferences persist this exact account and library key across launches.
    public var key: String { "\(accountID):\(library.id)" }

    public var id: String { key }

    public init(library: MediaLibrary, account: Account, sourceName: String? = nil) {
        self.init(accountID: account.id, accountName: account.userName, serverName: sourceName ?? account.server.name,
                  providerKind: account.server.provider,
                  transportKind: MediaShareTransportKind(mediaShareScheme: account.server.baseURL.scheme),
                  library: library.taggingSource(account.id))
    }

    public static func sourceChoices(for account: Account, in libraries: [Self]) -> [Self] {
        let available = libraries.filter { $0.accountID == account.id && !$0.isRetiredCollectionShortcut }
        return account.server.baseURL.scheme?.lowercased() == "smb"
            ? smbPickerChoices(available, rootName: account.server.name) : available
    }

    public static func smbPickerChoices(_ libraries: [Self], rootName: String) -> [Self] {
        let indexed = libraries.filter { $0.library.synthesizedName != .browseFiles }
        var choices = indexed.isEmpty ? libraries : indexed
        if choices.count == 1 {
            choices[0].library.title = rootName
            choices[0].library.synthesizedName = nil
        }
        return choices
    }

    public var isRetiredCollectionShortcut: Bool {
        providerKind == .plex
            && library.kind == .collection
            && library.id.hasPrefix("plex:collections:")
    }
}
