import Foundation
import CloudKit
import CoreModels

// MARK: - CloudKit schema + SyncLedger <-> CKRecord mapping

public struct CloudSyncSchemaDescriptor: Sendable, Equatable {
    public enum KindDerivation: Sendable, Equatable {
        case syncRecordKey
        case prefixBeforeFirstColon
    }

    public let recordType: String
    public let encryptsValue: Bool
    public let zoneName: String
    public let fieldKind: String
    public let fieldValue: String
    public let fieldEditedAt: String
    public let legacyZoneNames: [String]
    public let kindDerivation: KindDerivation
    public let maximumPayloadBytes: Int?

    public init(
        recordType: String,
        encryptsValue: Bool = false,
        zoneName: String,
        fieldKind: String = "kind",
        fieldValue: String = "value",
        fieldEditedAt: String = "editedAt",
        legacyZoneNames: [String] = [],
        kindDerivation: KindDerivation = .prefixBeforeFirstColon,
        maximumPayloadBytes: Int? = nil
    ) {
        self.recordType = recordType
        self.encryptsValue = encryptsValue
        self.zoneName = zoneName
        self.fieldKind = fieldKind
        self.fieldValue = fieldValue
        self.fieldEditedAt = fieldEditedAt
        self.legacyZoneNames = legacyZoneNames
        self.kindDerivation = kindDerivation
        self.maximumPayloadBytes = maximumPayloadBytes
    }

    public static let configV3 = CloudSyncSchemaDescriptor(
        recordType: "PlozzSyncV3",
        zoneName: "PlozzSyncV3Zone",
        legacyZoneNames: ["PlozzConfig", "PlozzConfigV2"],
        kindDerivation: .syncRecordKey
    )

    public static let trackerTokensV1 = CloudSyncSchemaDescriptor(
        recordType: "PlozzTrackerTokensV1Record",
        encryptsValue: true,
        zoneName: "PlozzTrackerTokensV1Zone",
        kindDerivation: .prefixBeforeFirstColon
    )

    public static let providerCredentialsV1 = CloudSyncSchemaDescriptor(
        recordType: "PlozzProviderCredentialsV1Record",
        encryptsValue: true,
        zoneName: "PlozzProviderCredentialsV1Zone",
        maximumPayloadBytes: 512 * 1_024
    )

    public static let seerCredentialsV1 = CloudSyncSchemaDescriptor(
        recordType: providerCredentialsV1.recordType,
        encryptsValue: true,
        zoneName: "PlozzSeerCredentialsV1Zone",
        maximumPayloadBytes: providerCredentialsV1.maximumPayloadBytes
    )

    public static let mediaStateV1 = CloudSyncSchemaDescriptor(
        recordType: "PlozzMediaStateV1Record",
        zoneName: "PlozzMediaStateV1Zone",
        kindDerivation: .prefixBeforeFirstColon
    )

    public var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName)
    }

    public func scoped(to installation: AppInstallation) -> Self {
        guard installation.firstRunCaseID != nil else { return self }
        return Self(
            recordType: recordType, encryptsValue: encryptsValue,
            zoneName: installation.cloudZoneName(zoneName),
            fieldKind: fieldKind, fieldValue: fieldValue, fieldEditedAt: fieldEditedAt,
            legacyZoneNames: [], kindDerivation: kindDerivation,
            maximumPayloadBytes: maximumPayloadBytes
        )
    }

    public var legacyZoneIDs: [CKRecordZone.ID] {
        legacyZoneNames.map { CKRecordZone.ID(zoneName: $0) }
    }

    public func recordID(forRecordName name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    public func contains(_ recordID: CKRecord.ID) -> Bool {
        recordID.zoneID.zoneName == zoneName
    }

    public func matches(_ record: CKRecord) -> Bool {
        record.recordType == recordType && contains(record.recordID)
    }

    /// Ignore retired settings rather than deleting them from iCloud because older clients
    /// still use those preferences.
    func isRetiredProfileSetting(_ name: String) -> Bool {
        guard kindDerivation == .syncRecordKey, name.hasPrefix("setting:"),
              let key = SyncRecordKey.parse(name) else { return false }
        return key.subkey == NightShiftSettingsStore.storageKey
    }

    public func kind(forRecordName name: String) -> String {
        switch kindDerivation {
        case .syncRecordKey:
            return SyncRecordKey.parse(name)?.kind.rawValue ?? "unknown"
        case .prefixBeforeFirstColon:
            guard let separator = name.firstIndex(of: ":"), separator != name.startIndex else {
                return "unknown"
            }
            return String(name[..<separator])
        }
    }

    func userDefaultsKey(prefix: String, containerIdentifier: String) -> String {
        let base = "\(prefix).\(containerIdentifier)"
        guard self != .configV3 else { return base }
        return "\(base).\(zoneName).\(recordType)"
    }

    public func int64(_ value: Any?) -> Int64? {
        (value as? Int64) ?? (value as? Int).map(Int64.init) ?? (value as? NSNumber)?.int64Value
    }
}

enum CloudSyncSchema {
    private static let descriptor = CloudSyncSchemaDescriptor.configV3

    static let recordType = descriptor.recordType
    static let zoneName = descriptor.zoneName
    static var zoneID: CKRecordZone.ID { descriptor.zoneID }
    static let legacyZoneNames = descriptor.legacyZoneNames
    static var legacyZoneIDs: [CKRecordZone.ID] { descriptor.legacyZoneIDs }
    static let fieldKind = descriptor.fieldKind
    static let fieldValue = descriptor.fieldValue
    static let fieldEditedAt = descriptor.fieldEditedAt

    static func recordID(forRecordName name: String) -> CKRecord.ID {
        descriptor.recordID(forRecordName: name)
    }

    static func int64(_ value: Any?) -> Int64? {
        descriptor.int64(value)
    }
}

extension SyncUpload {
    public func populate(
        _ record: CKRecord,
        schema: CloudSyncSchemaDescriptor
    ) {
        record[schema.fieldKind] = schema.kind(forRecordName: recordName) as CKRecordValue
        if schema.encryptsValue {
            record.encryptedValues[schema.fieldValue] = value as CKRecordValue
        } else {
            record[schema.fieldValue] = value as CKRecordValue
        }
        record[schema.fieldEditedAt] = editedAt as CKRecordValue
    }

    func populate(_ record: CKRecord) {
        populate(record, schema: .configV3)
    }
}

extension SyncRemoteRecord {
    public init?(
        ckRecord record: CKRecord,
        schema: CloudSyncSchemaDescriptor
    ) {
        let payload: Data? = schema.encryptsValue
            ? record.encryptedValues[schema.fieldValue] as? Data
            : record[schema.fieldValue] as? Data
        guard schema.matches(record),
              let value = payload,
              let editedAt = schema.int64(record[schema.fieldEditedAt])
        else { return nil }
        self.init(
            recordName: record.recordID.recordName,
            value: value, editedAt: editedAt,
            systemFields: CloudSyncSystemFields.archive(record))
    }

    init?(ckRecord record: CKRecord) {
        self.init(ckRecord: record, schema: .configV3)
    }
}

// MARK: - CKRecord system-field archiving (change-tag persistence)

enum CloudSyncSystemFields {
    static func archive(_ record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    static func record(from data: Data?) -> CKRecord? {
        guard let data else { return nil }
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        let record = CKRecord(coder: coder)
        coder.finishDecoding()
        return record
    }
}
