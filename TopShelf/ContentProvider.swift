import TVServices

/// Supplies content for the tvOS Top Shelf — the banner shown above the app
/// grid when Plozz is in the top row of the Home screen.
///
/// Resolves the current Apple TV user's saved selection on every request.
/// Neither Plozz Home nor a provider session needs to be running.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(
        completionHandler: @escaping (TVTopShelfContent?) -> Void
    ) {
        completionHandler(TopShelfContentBuilder.currentContent())
    }
}
