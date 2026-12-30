import Foundation
import Observation
import AppRuntime
import CoreModels
import CoreNetworking
import FeatureHome
import MediaTransportCore
import ProviderShare

@MainActor
@Observable
public final class MediaShareRuntimeFacet {
    public private(set) var activeShareAccounts: Set<String> = []

    public let scanStatus: ShareScanStatusModel

    @ObservationIgnored
    public let runtime: any MediaShareRuntime

    @ObservationIgnored
    let accountService: MediaShareAccountService

    @ObservationIgnored
    private let accountsProviders: AccountsProvidersModel
    @ObservationIgnored
    private let rescanService: MediaShareRescanService

    @ObservationIgnored
    private var sharePriorityRevision: UInt64 = 0
    @ObservationIgnored
    private var backgroundWorkRevision: UInt64 = 0

    public var networkFileResolver: any MediaTransportNetworkFileResolving {
        runtime.networkFileResolver
    }

    public init(
        runtime: any MediaShareRuntime,
        accountsProviders: AccountsProvidersModel,
        scanStatus: ShareScanStatusModel? = nil
    ) {
        self.runtime = runtime
        self.accountsProviders = accountsProviders
        self.rescanService = MediaShareRescanService(
            accountsProviders: accountsProviders
        )
        let resolvedScanStatus = scanStatus ?? ShareScanStatusModel()
        self.scanStatus = resolvedScanStatus
        self.accountService = MediaShareAccountService(runtime: runtime)
        let reporter = resolvedScanStatus.reporter()
        Task { [runtime] in await runtime.configure(reporter: reporter) }
    }

    public func setActiveShareAccounts(_ resolved: Set<String>, accounts: [Account]) {
        sharePriorityRevision &+= 1
        let priorityRevision = sharePriorityRevision
        let preferredShareIDs = Set(
            accounts
                .filter {
                    resolved.contains($0.id)
                        && $0.server.provider == .mediaShare
                }
                .map(\.id)
        )
        activeShareAccounts = preferredShareIDs
        Task { [runtime] in
            await runtime.setPreferredAccountKeys(
                preferredShareIDs,
                revision: priorityRevision
            )
        }
    }

    public func pollSharesForChanges() {
        let runtime = runtime
        Task { await runtime.pollForChanges() }
    }

    public func setBackgroundWorkAllowed(_ allowed: Bool) {
        backgroundWorkRevision &+= 1
        let revision = backgroundWorkRevision
        let runtime = runtime
        Task { await runtime.setBackgroundWorkAllowed(allowed, revision: revision) }
    }

    public func rescanShare(accountID: String) {
        rescanService.rescan(accountID: accountID)
    }

    // MARK: - Metadata settings surface (Step 6)

    public func metadataDiagnosticsSnapshot() async -> MetadataEnrichmentDiagnosticsSnapshot {
        await runtime.metadataDiagnosticsSnapshot()
    }

    public func applyCacheBudgets(_ settings: CacheBudgetSettings) async {
        await runtime.applyCacheBudgets(settings)
    }

    public func clearMetadataCaches() async {
        await runtime.clearMetadataCaches()
    }

    public func validateTMDBUserKey(_ token: String) async -> TMDBKeyValidationResult {
        await runtime.validateTMDBUserKey(token)
    }

    public func invalidateTMDBCredential(forToken token: String) async {
        await runtime.invalidateTMDBCredential(forToken: token)
    }
}
