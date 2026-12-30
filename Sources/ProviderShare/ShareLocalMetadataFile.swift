import Foundation

struct PendingLocalMetadataFile: Sendable, Equatable {
    var relPath: String
    var parentDir: String
    var kind: LocalSidecarKind
    var size: Int64
    var associatedVideoRelPath: String?
    var processedItemID: String?
    var fingerprint: String?
    var scanGenerationBound: Bool
    var status: String
    var attempts: Int
}
