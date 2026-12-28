import CoreModels

public enum MediaFolderNavigation {
    /// Share folders and Emby folder listings navigate by direct parent ID.
    /// Catalog titles keep their ordinary movie/series detail routes.
    public static func library(
        for item: MediaItem,
        providerKind: ProviderKind,
        browsingKind: MediaItemKind? = nil,
        sourceAccountID: String? = nil
    ) -> MediaLibrary? {
        guard item.kind == .folder,
              providerKind == .mediaShare || (providerKind == .emby && browsingKind == .folder)
        else { return nil }
        return MediaLibrary(
            id: item.id,
            title: item.title,
            kind: .folder,
            sourceAccountID: sourceAccountID ?? item.sourceAccountID
        )
    }
}
