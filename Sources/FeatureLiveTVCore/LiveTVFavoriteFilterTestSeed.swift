import CoreModels
import Foundation

#if DEBUG
enum LiveTVFavoriteFilterTestSeed {
    static let launchArgument = "-PlozzSeedTestSmartGuide"

    static var isEnabled: Bool {
        isEnabled(arguments: ProcessInfo.processInfo.arguments)
    }

    static func isEnabled(arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: launchArgument),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "1"
    }

    static let filter = LiveTVFavoriteFilter(
        id: "test-seed.canada-news",
        tagIDs: [LiveTVFilterTagCatalog.tagID("Canada"), LiveTVFilterTagCatalog.tagID("News")],
        name: "Canada News")
}
#endif
