import CoreModels

final class CloudSyncPersistenceState {
    private var persistedLedger: SyncLedger?
    private var persistedEngineRevision: UInt64?
    private var persistedAuthority: String?

    func markRestored(ledger: SyncLedger, engineRevision: UInt64?, authority: String?) {
        persistedLedger = ledger
        persistedEngineRevision = engineRevision
        persistedAuthority = authority
    }

    @discardableResult
    func writeIfChanged(
        ledger: SyncLedger,
        engineRevision: UInt64?,
        authority: String? = nil,
        write: () throws -> Void
    ) rethrows -> Bool {
        if let persistedLedger,
           persistedEngineRevision == engineRevision,
           persistedAuthority == authority,
           ledger.hasSamePersistedState(as: persistedLedger) {
            return false
        }
        try write()
        persistedLedger = ledger
        persistedEngineRevision = engineRevision
        persistedAuthority = authority
        return true
    }
}
