import Foundation

public extension CloudSyncSchemaDescriptor {
    static let liveTVSourcesV1 = CloudSyncSchemaDescriptor(
        recordType: "PlozzTrackerTokensV1Record", encryptsValue: true,
        zoneName: "PlozzLiveTVSourcesV1Zone", maximumPayloadBytes: 256 * 1_024 * 1_024
    )

    static let liveTVStateV1 = CloudSyncSchemaDescriptor(
        recordType: "PlozzMediaStateV1Record",
        zoneName: "PlozzLiveTVStateV1Zone",
        kindDerivation: .prefixBeforeFirstColon
    )

    static let liveTVLogosV1 = CloudSyncSchemaDescriptor(
        recordType: "PlozzMediaStateV1Record",
        zoneName: "PlozzLiveTVLogosV1Zone",
        kindDerivation: .prefixBeforeFirstColon
    )

    static let droppedShowsV1 = CloudSyncSchemaDescriptor(
        recordType: "PlozzMediaStateV1Record",
        zoneName: "PlozzDroppedShowsV1Zone",
        kindDerivation: .prefixBeforeFirstColon
    )
}
