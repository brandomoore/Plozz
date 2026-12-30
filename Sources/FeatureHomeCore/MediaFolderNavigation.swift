import CoreModels

public enum MediaFolderNavigation {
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
