import Foundation

/// A `MediaLibrary` paired with the account/provider it came from.
///
/// The Home/Search aggregator builds these so a merged Libraries row can show
/// which server each library lives on, route a tapped library back to its owning
/// provider, and key the user's Home-visibility choices stably per account.
public struct AggregatedLibrary: Codable, Hashable, Identifiable, Sendable {
    /// The owning `Account.id`.
    public var accountID: String
    /// Display name of the account's user (for grouping headers).
    public var accountName: String
    /// Display name of the server the library lives on.
    public var serverName: String
    /// The backend the library came from.
    public var providerKind: ProviderKind
    /// For a media-share library, its file-share transport (SMB/WebDAV/…), so any
    /// surface that renders the share's drive icon can show the transport badge.
    /// `nil` for a dedicated media server (which shows its branded logo instead).
    public var transportKind: MediaShareTransportKind?
    /// The underlying provider-agnostic library.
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

    /// A stable key unique across every account + library, used both as the
    /// `Identifiable` id and as the persistence key for Home-visibility choices.
    /// Stable across relaunches because it is derived only from persisted ids.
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

    /// For one SMB root, prefer indexed views to the redundant file-browser
    /// shortcut. A files-only root remains selectable, including before indexing.
    public static func smbPickerChoices(_ libraries: [Self], rootName: String) -> [Self] {
        let indexed = libraries.filter { $0.library.synthesizedName != .browseFiles }
        var choices = indexed.isEmpty ? libraries : indexed
        if choices.count == 1 {
            choices[0].library.title = rootName
            choices[0].library.synthesizedName = nil
        }
        return choices
    }

    /// Older snapshots contain synthetic Plex collection libraries. Collections
    /// now live inside the real library browser instead of separate shortcuts.
    public var isRetiredCollectionShortcut: Bool {
        providerKind == .plex
            && library.kind == .collection
            && library.id.hasPrefix("plex:collections:")
    }
}
