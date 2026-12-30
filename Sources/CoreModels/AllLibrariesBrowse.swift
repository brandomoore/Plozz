import Foundation

public enum AllLibrariesBrowse {
    public static let containerID = "plozz.allLibraries"

    public static let sortKeySuffix = "allLibraries"

    public static let title = LocalizedStringResource(
        "allLibraries.title",
        defaultValue: "All Libraries",
        comment: "Title of the grid that browses every library at once."
    )

    public static let emptyTitle = LocalizedStringResource(
        "allLibraries.empty.title",
        defaultValue: "Nothing to browse",
        comment: "Shown when the combined All Libraries grid has no libraries to page."
    )

    public static let emptyMessage = LocalizedStringResource(
        "allLibraries.empty.message",
        defaultValue: "Turn on a server or a library in Settings to see everything here.",
        comment: "Guidance under the empty state of the combined All Libraries grid."
    )
}
