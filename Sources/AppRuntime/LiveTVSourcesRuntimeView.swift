#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import CoreSecureStore
import FeatureLiveTVCore
import SwiftUI
import UIKit

public struct LiveTVSourcesRuntimeView<Content: View>: View {
    private let profileID: String
    private let namespace: String?
    private let profiles: ProfilesModel
    private let accounts: AccountsProvidersModel
    private let cache: LiveTVIndexedCache
    private let isPresented: Bool
    private let isProfileAuthorized: @MainActor () -> Bool
    private let content: (LiveTVSourcesRuntime) -> Content

    public init(
        profileID: String,
        namespace: String?,
        profiles: ProfilesModel,
        accounts: AccountsProvidersModel,
        cache: LiveTVIndexedCache,
        isPresented: Bool = true,
        isProfileAuthorized: @escaping @MainActor () -> Bool = { true },
        @ViewBuilder content: @escaping (LiveTVSourcesRuntime) -> Content
    ) {
        self.profileID = profileID
        self.namespace = namespace
        self.profiles = profiles
        self.accounts = accounts
        self.cache = cache
        self.isPresented = isPresented
        self.isProfileAuthorized = isProfileAuthorized
        self.content = content
    }

    public var body: some View {
        LiveTVSourcesRuntimeHost(
            profileID: profileID, namespace: namespace, profiles: profiles,
            accounts: accounts, cache: cache, isPresented: isPresented,
            isProfileAuthorized: isProfileAuthorized, content: content
        )
        .id(Scope(
            profileID: profileID, namespace: namespace,
            profiles: ObjectIdentifier(profiles), accounts: ObjectIdentifier(accounts),
            lockRevision: profiles.activeProfile.effectiveLockRevision
        ))
    }

    private struct Scope: Hashable {
        let profileID: String
        let namespace: String?
        let profiles: ObjectIdentifier
        let accounts: ObjectIdentifier
        let lockRevision: ProfileLockRevision?
    }
}

struct LiveTVSourcesRuntimeHost<Content: View>: View {
    let profileID: String
    let namespace: String?
    let profiles: ProfilesModel
    let accounts: AccountsProvidersModel
    let cache: LiveTVIndexedCache
    let isPresented: Bool
    let isProfileAuthorized: @MainActor () -> Bool
    let content: (LiveTVSourcesRuntime) -> Content
    @State var runtime: LiveTVSourcesRuntime?
    @State private var sourceRevision = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let runtime {
                content(runtime)
                    .background(LiveTVSourcesLifetime(runtime: runtime).frame(width: 0, height: 0))
                    .onChange(of: runtime.scanBinding.coordinator.scanHiddenChannelIDs) { _, _ in
                        runtime.scanBinding.synchronizeVisibility()
                    }
                    .onChange(of: runtime.authorityID) { previous, current in
                        LiveTVSourceDiagnostics.shared.record(
                            .authorityChanged, identities: [.profile: profileID],
                            flags: [.present: current != nil, .sameAuthority: previous == current]
                        )
                        HandoffDiagnostics.emit(
                            "SOURCES event=authorityChanged previousPresent=\(previous != nil) currentPresent=\(current != nil)"
                        )
                        runtime.invalidate()
                    }
                    .task(id: AdmissionRequest(
                        identity: runtime.authorityID,
                        isPresented: isPresented,
                        isSceneActive: scenePhase == .active,
                        sourceRevision: sourceRevision
                    )) {
                        LiveTVSourceDiagnostics.shared.record(
                            .sourcesRestore, identities: [
                                .profile: profileID, .activeProfile: profiles.activeProfileID,
                                .namespace: namespace ?? "default",
                                .storageNamespace: LiveTVLibraryStorage.preferencesNamespace(
                                    profileID: profileID, profiles: profiles
                                ) ?? "default"
                            ],
                            flags: [
                                .active: isPresented, .sceneActive: scenePhase == .active,
                                .authorized: isProfileAuthorized(), .profileMatches: profiles.activeProfileID == profileID,
                                .namespaceMatches: profiles.activeNamespace == namespace,
                                .identityPending: profiles.activeProfile.awaitsIdentity(amongAccounts: accounts.activeAccountIDs),
                                .actionableIdentityPending: accounts.activeProfileAwaitsIdentity
                            ]
                        )
                        HandoffDiagnostics.emit(
                            "SOURCES event=restoreRequested presented=\(isPresented) active=\(scenePhase == .active)"
                            + " profileAuthorized=\(isProfileAuthorized()) profileMatches=\(profiles.activeProfileID == profileID)"
                            + " namespaceMatches=\(profiles.activeNamespace == namespace)"
                            + " storageNamespaceMatches=\(LiveTVLibraryStorage.preferencesNamespace(profileID: profileID, profiles: profiles) == namespace)"
                            + " identityPending=\(profiles.activeProfile.awaitsIdentity(amongAccounts: accounts.activeAccountIDs))"
                            + " actionableIdentityPending=\(accounts.activeProfileAwaitsIdentity)"
                        )
                        guard isPresented, scenePhase == .active else {
                            runtime.invalidate()
                            return
                        }
                        await runtime.restore()
                        HandoffDiagnostics.emit(
                            "SOURCES event=restoreFinished cancelled=\(Task.isCancelled) current=\(runtime.isCurrent)"
                            + " issue=\(runtime.catalog.issue != nil)"
                        )
                    }
            } else {
                ProgressView("Loading sources")
            }
        }
        .task {
            guard runtime == nil else { return }
            let expectedLock = profiles.activeProfile.effectiveLockRevision
            let enrollmentSuppression = LiveTVServerEnrollmentSuppressionStore(
                profileID: profileID, namespace: namespace
            )
            let instance = LiveTVSourcesRuntime(
                profileID: profileID,
                store: LiveTVSourceStorage.approvalAwareStore(profileID: profileID, namespace: namespace),
                approvals: LiveTVSourceApprovalStore(profileID: profileID, namespace: namespace),
                cache: cache,
                loader: LiveTVCatalogStorage.loader(profileID: profileID, namespace: namespace),
                preferencesStore: LiveTVPreferencesStore(namespace: namespace),
                favoriteFilterStore: LiveTVFavoriteFilterStore(namespace: namespace),
                scanCoordinator: LiveTVChannelScanCoordinator(
                    store: LiveTVChannelHealthStore(namespace: profileID)
                ),
                context: { [profiles, accounts, profileID, namespace, isProfileAuthorized, expectedLock] in
                    guard isProfileAuthorized(),
                          profiles.activeProfileID == profileID,
                          profiles.activeNamespace == namespace,
                          profiles.activeProfile.effectiveLockRevision == expectedLock,
                          LiveTVLibraryStorage.preferencesNamespace(
                            profileID: profileID, profiles: profiles
                          ) == namespace,
                          !accounts.activeProfileAwaitsIdentity
                    else { return nil }
                    return LiveTVSourceApprovalContext(profiles: profiles)
                },
                includesAdult: { [profiles, profileID, namespace, isProfileAuthorized] in
                    guard isProfileAuthorized(), profiles.activeProfileID == profileID,
                          profiles.activeNamespace == namespace,
                          let saved = try? LiveTVLineupStore(namespace: namespace).load() else { return false }
                    return saved.lineup.allowing(LiveTVAdultAccess(profiles: profiles)).includesAdult
                },
                accountAuthorizationID: { [accounts] in accounts.liveTVAuthorizationID },
                serverProviderResolver: { [accounts] id in accounts.liveTVProviderResolver()(id) },
                serverChoices: { [accounts] in accounts.liveTVServerChoices },
                suppressedAccountIDs: { try enrollmentSuppression.suppressedAccountIDs() }
            )
            if isPresented, scenePhase == .active { instance.activate() }
            runtime = instance
        }
        .onChange(of: isPresented) { _, presented in
            if !presented { runtime?.invalidate() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { runtime?.invalidate() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidChange)
            .receive(on: DispatchQueue.main), perform: restoreChangedSources)
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidApply)
            .receive(on: DispatchQueue.main), perform: restoreChangedSources)
    }

    private func restoreChangedSources(_ notification: Notification) {
        LiveTVSourceDiagnostics.shared.record(
            .sourceNotification, identities: [.profile: profileID],
            flags: [
                .profileMatches: notification.object as? String == profileID, .active: isPresented,
                .sceneActive: scenePhase == .active, .current: runtime?.isCurrent == true
            ]
        )
        guard notification.object as? String == profileID,
              isPresented, scenePhase == .active, let runtime, !runtime.isCurrent else { return }
        runtime.invalidate()
        HandoffDiagnostics.emit("SOURCES event=sourceConfigurationChanged")
        sourceRevision &+= 1
    }

    private struct AdmissionRequest: Hashable {
        let identity: String?
        let isPresented: Bool
        let isSceneActive: Bool
        let sourceRevision: Int
    }
}

/// Pushing an editor triggers onDisappear even though the editor still needs the importer. Release
/// it only when the presentation is dismantled.
private struct LiveTVSourcesLifetime: UIViewRepresentable {
    let runtime: LiveTVSourcesRuntime

    func makeCoordinator() -> Coordinator { Coordinator(runtime: runtime) }
    func makeUIView(context: Context) -> UIView { UIView(frame: .zero) }
    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        HandoffDiagnostics.emit("SOURCES event=presentationRemoved")
        coordinator.runtime?.invalidate()
    }

    final class Coordinator {
        weak var runtime: LiveTVSourcesRuntime?
        init(runtime: LiveTVSourcesRuntime) { self.runtime = runtime }
    }
}
#endif
