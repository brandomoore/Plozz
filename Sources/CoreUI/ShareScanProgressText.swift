#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public func scanProgressDetailText(_ detail: ScanProgressDetail) -> Text {
    switch detail {
    case let .foldersAndItems(folders, items):
        return Text(
            "\(folders) folders · \(items) items",
            comment: "Share scan progress: directories walked and media items found so far, while scanning."
        )
    case let .folders(count):
        return Text(
            "\(count) folders",
            comment: "Share scan progress: directories walked so far, while scanning (shown before any media item has been found yet)."
        )
    case let .items(count):
        return Text(
            "\(count) items",
            comment: "Share scan progress: media items found so far, while scanning (shown once at least one directory or item is known)."
        )
    case let .enriching(done, total):
        return Text(
            "\(done) of \(total, format: .number.grouping(.never))",
            comment: "Share enrichment progress: items enriched so far out of the pass's total. `done` arrives pre-padded to a fixed width; `total` must stay ungrouped to match."
        )
    }
}
#endif
