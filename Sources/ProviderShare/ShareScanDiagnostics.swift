import Foundation
import CoreModels
import CoreNetworking

enum ShareScanCancellationOwner: String, Sendable, Equatable {
    case rescanSuperseded
    case credentialChange
    case accountInvalidation
    case playbackAdmission
    case applicationInactive
    case profileScopeChanged
    case scannerGenerationReplaced
    case supersededCompletion
    case unattributed
}

struct ShareScanCancellationRecord: Sendable, Equatable {
    let accountKey: String
    let owner: ShareScanCancellationOwner
    let scannerGeneration: UUID?
    let credentialRevision: UUID?
    let outcome: String
}

protocol ShareScanDiagnostics: Sendable {
    func recordCancellation(_ record: ShareScanCancellationRecord)
}

struct DefaultShareScanDiagnostics: ShareScanDiagnostics {
    func recordCancellation(_ record: ShareScanCancellationRecord) {
        let scanner = record.scannerGeneration?.uuidString ?? "none"
        let revision = record.credentialRevision?.uuidString ?? "none"
        PlozzLog.boot(
            "share.scan noncompletion owner=\(record.owner.rawValue) "
            + "outcome=\(record.outcome) account=\(record.accountKey) "
            + "scannerGen=\(scanner) credRev=\(revision)"
        )
        BrowseDiagnostics.event(
            "scan! \(record.accountKey) owner=\(record.owner.rawValue) outcome=\(record.outcome)"
        )
    }
}
