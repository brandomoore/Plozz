import CoreModels
import CoreNetworking
import FeatureLiveTVCore
import Foundation
import Observation

@MainActor
@Observable
public final class LiveTVSourcesRuntime {
    public let store: any LiveTVSourcesStoring
    public let catalog: LiveTVSourcesCatalog
    public let scanBinding: LiveTVScanCatalogBinding
    private var admissionRevision = 0
    @ObservationIgnored private let admission: LiveTVSourcesRuntimeAdmission
    @ObservationIgnored private let enrollment: LiveTVServerEnrollmentCoordinator

    public var authorityID: String? { admission.currentIdentity }
    public var isPresentationCurrent: Bool { catalog.isPresentationCurrent }
    public var isCurrent: Bool {
        _ = admissionRevision
        return catalog.isCurrent
    }

    public init(
        profileID: String,
        store: any LiveTVSourcesStoring,
        approvals: LiveTVSourceApprovalStore,
        cache: LiveTVIndexedCache,
        loader: any LiveTVSourceLoading,
        preferencesStore: any LiveTVPreferencesStoring,
        favoriteFilterStore: (any LiveTVFavoriteFilterStoring)? = nil,
        scanCoordinator: LiveTVChannelScanCoordinator,
        context: @escaping @MainActor () -> LiveTVSourceApprovalContext?,
        includesAdult: @escaping @MainActor () -> Bool = { false },
        accountAuthorizationID: @escaping @MainActor () -> String,
        serverProviderResolver: @escaping LiveTVServerProviderResolver = { _ in nil },
        serverChoices: @escaping @MainActor () -> [LiveTVServerChoice] = { [] },
        suppressedAccountIDs: @escaping @MainActor () throws -> Set<String> = { [] }
    ) {
        self.store = store
        let admission = LiveTVSourcesRuntimeAdmission(
            profileID: profileID, store: store, approvals: approvals,
            context: context, accountAuthorizationID: accountAuthorizationID
        )
        self.admission = admission
        let enrollment = LiveTVServerEnrollmentCoordinator()
        self.enrollment = enrollment
        let authorizedProviderResolver: LiveTVServerProviderResolver = { accountID in
            guard admission.isCurrent else { return nil }
            return serverProviderResolver(accountID)
        }
        let catalog = LiveTVSourcesCatalog(
            profileID: profileID, cache: cache, loader: loader,
            preferencesStore: preferencesStore,
            favoriteFilterStore: favoriteFilterStore,
            authority: admission.authority,
            presentationIsAuthorized: { admission.isCurrent },
            serverProviderResolver: authorizedProviderResolver,
            prepareSources: {
                guard admission.isCurrent else { return .accountUnavailable }
                do {
                    let configured = Set(try store.load().servers.map(\.accountID))
                    let choices = serverChoices().filter { $0.kind == .iptv && !configured.contains($0.id) }
                    guard !choices.isEmpty else { return nil }
                    await enrollment.refresh(
                        choices: choices, resolver: serverProviderResolver, store: store,
                        suppressedAccountIDs: suppressedAccountIDs,
                        isAuthorized: { admission.isCurrent }, diagnosticProfileID: profileID
                    )
                    return enrollment.statuses.compactMap(\.failure).first
                } catch {
                    PlozzLog.app.error("IPTV sources could not be prepared for Settings")
                    return .configurationNotSaved
                }
            }
        )
        self.catalog = catalog
        let binding = LiveTVScanCatalogBinding(
            profileID: profileID, model: catalog.catalog, coordinator: scanCoordinator,
            authorization: { configuration in
                guard let authority = try admission.authority(),
                      configuration == authority.authorization.filtering(authority.configuration) else {
                    throw LiveTVChannelScanError.sourceUnavailable
                }
                return authority.authorization
            },
            includesAdult: includesAdult,
            serverProviderResolver: authorizedProviderResolver,
            serverChannelReferences: { [weak catalog] in
                catalog?.imports.serverChannelReferences ?? [:]
            }
        )
        scanBinding = binding
        catalog.imports.beforeCatalogPublication = { [weak catalog, weak binding] configuration, channels in
            guard let catalog, catalog.isCurrent else {
                binding?.deactivate()
                return
            }
            binding?.updateCatalog(configuration, channels: channels)
            binding?.setActive(true)
        }
        catalog.imports.beforeSourceRefresh = { [weak binding] in binding?.invalidate($0) }
    }

    deinit {
        let cleanup: @MainActor @Sendable () -> Void = { [scanBinding, catalog] in
            scanBinding.deactivate()
            catalog.invalidate()
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { cleanup() }
        } else {
            Task { @MainActor in cleanup() }
        }
    }

    public func activate() {
        let identity = admission.currentIdentity
        guard !admission.isActive || identity != admission.acceptedIdentity else { return }
        LiveTVSourceDiagnostics.shared.record(
            .sourcesActivate, identities: [.profile: catalog.profileID],
            flags: [.authorized: identity != nil, .sameAuthority: identity == admission.acceptedIdentity]
        )
        HandoffDiagnostics.emit("SOURCES event=activate authorityPresent=\(identity != nil)")
        invalidate()
        admission.isActive = true
        admission.acceptedIdentity = identity
        admissionRevision &+= 1
    }

    public func restore() async {
        LiveTVSourceDiagnostics.shared.record(.sourcesRestore, identities: [.profile: catalog.profileID])
        activate()
        await catalog.restore()
        await scanBinding.waitUntilPrepared()
        LiveTVSourceDiagnostics.shared.record(
            .sourcesRestored, identities: [.profile: catalog.profileID],
            counts: [.channels: catalog.catalog.channels.count],
            flags: [.current: isCurrent, .failed: catalog.issue != nil, .cancelled: Task.isCancelled]
        )
    }

    public func invalidate() {
        LiveTVSourceDiagnostics.shared.record(
            .sourcesInvalidate, identities: [.profile: catalog.profileID],
            flags: [.active: admission.isActive, .hasSnapshot: admission.acceptedIdentity != nil]
        )
        HandoffDiagnostics.emit(
            "SOURCES event=invalidate active=\(admission.isActive) accepted=\(admission.acceptedIdentity != nil)"
        )
        admission.isActive = false
        admission.acceptedIdentity = nil
        enrollment.invalidate()
        scanBinding.deactivate()
        catalog.invalidate()
        admissionRevision &+= 1
    }
}

@MainActor
private final class LiveTVSourcesRuntimeAdmission {
    let profileID: String
    let store: any LiveTVSourcesStoring
    let approvals: LiveTVSourceApprovalStore
    let context: @MainActor () -> LiveTVSourceApprovalContext?
    let accountAuthorizationID: @MainActor () -> String
    var isActive = false
    var acceptedIdentity: String?

    init(
        profileID: String, store: any LiveTVSourcesStoring,
        approvals: LiveTVSourceApprovalStore,
        context: @escaping @MainActor () -> LiveTVSourceApprovalContext?,
        accountAuthorizationID: @escaping @MainActor () -> String
    ) {
        self.profileID = profileID
        self.store = store
        self.approvals = approvals
        self.context = context
        self.accountAuthorizationID = accountAuthorizationID
    }

    var currentIdentity: String? {
        guard let context = context(), context.profileID == profileID else { return nil }
        return context.identity + "|" + accountAuthorizationID()
    }

    var isCurrent: Bool {
        isActive && acceptedIdentity != nil && acceptedIdentity == currentIdentity
    }

    func authority() throws -> LiveTVSourcesCatalogAuthority? {
        guard isCurrent, let context = context(), context.profileID == profileID else { return nil }
        let configuration = try store.load()
        try configuration.validate()
        let authorization = try approvals.authorization(context: context, configuration: configuration)
        return LiveTVSourcesCatalogAuthority(configuration: configuration, authorization: authorization)
    }
}
