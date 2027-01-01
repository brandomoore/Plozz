import Foundation

public enum SavedGuideRefreshTrigger: Sendable, Equatable {
    case scheduled
    case manual
}

public struct SavedGuideSourceChange: Sendable, Hashable {
    public let sourceKey: String
    public let contentRevision: String
    public let changedStationIDs: [String]

    public init(sourceKey: String, contentRevision: String, changedStationIDs: [String]) {
        self.sourceKey = sourceKey
        self.contentRevision = contentRevision
        self.changedStationIDs = changedStationIDs
    }
}

public struct SavedGuideCommittedInputs: Sendable, Hashable {
    public var lineupRevision: String?
    public var changedLineupChannelIDs: [String]
    public var guideChanges: [SavedGuideSourceChange]

    public init(
        lineupRevision: String? = nil, changedLineupChannelIDs: [String] = [], guideChanges: [SavedGuideSourceChange] = []
    ) {
        self.lineupRevision = lineupRevision
        self.changedLineupChannelIDs = changedLineupChannelIDs
        self.guideChanges = guideChanges
    }

    public var isEmpty: Bool { changedLineupChannelIDs.isEmpty && guideChanges.isEmpty }

    public func merged(with later: SavedGuideCommittedInputs) -> SavedGuideCommittedInputs {
        var guides = Dictionary(uniqueKeysWithValues: guideChanges.map { ($0.sourceKey, $0) })
        for change in later.guideChanges {
            let stations = Set(guides[change.sourceKey]?.changedStationIDs ?? []).union(change.changedStationIDs)
            guides[change.sourceKey] = SavedGuideSourceChange(
                sourceKey: change.sourceKey, contentRevision: change.contentRevision, changedStationIDs: stations.sorted()
            )
        }
        return SavedGuideCommittedInputs(
            lineupRevision: later.lineupRevision ?? lineupRevision,
            changedLineupChannelIDs: Set(changedLineupChannelIDs).union(later.changedLineupChannelIDs).sorted(),
            guideChanges: guides.values.sorted { $0.sourceKey < $1.sourceKey }
        )
    }
}

public struct SavedGuideRefreshReport: Sendable, Equatable {
    public let nextDue: Date?
    public let transferredGuides: Int
    public let committedInputs: SavedGuideCommittedInputs

    public init(nextDue: Date?, transferredGuides: Int, committedInputs: SavedGuideCommittedInputs = .init()) {
        self.nextDue = nextDue
        self.transferredGuides = transferredGuides
        self.committedInputs = committedInputs
    }
}

@MainActor
public protocol SavedGuideRefreshControlling: AnyObject {
    var isAvailable: Bool { get }
    var isRefreshing: Bool { get }
    func requestManualRefresh()
}
