#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct LiveTVLibraryRuntimeView<Content: View>: View {
    private let profileID: String
    private let profiles: ProfilesModel
    private let accounts: AccountsProvidersModel?
    private let content: (LiveTVLibraryRuntime) -> Content

    public init(
        profileID: String,
        profiles: ProfilesModel,
        accounts: AccountsProvidersModel?,
        @ViewBuilder content: @escaping (LiveTVLibraryRuntime) -> Content
    ) {
        self.profileID = profileID
        self.profiles = profiles
        self.accounts = accounts
        self.content = content
    }

    public var body: some View {
        LiveTVLibraryRuntimeHost(
            runtime: LiveTVLibraryStorage.runtime(profileID: profileID, profiles: profiles),
            accounts: accounts,
            content: content
        )
        .id(Scope(
            profileID: profileID,
            namespace: LiveTVLibraryStorage.preferencesNamespace(profileID: profileID, profiles: profiles),
            profiles: ObjectIdentifier(profiles)
        ))
    }

    private struct Scope: Hashable {
        let profileID: String
        let namespace: String?
        let profiles: ObjectIdentifier
    }
}

private struct LiveTVLibraryRuntimeHost<Content: View>: View {
    @State private var runtime: LiveTVLibraryRuntime
    @State private var pendingPortableChanges = false
    @State private var pendingAutomaticChanges = false
    @State private var libraryChangeRevision = 0
    @Environment(\.scenePhase) private var scenePhase
    private let accounts: AccountsProvidersModel?
    private let content: (LiveTVLibraryRuntime) -> Content

    init(
        runtime: LiveTVLibraryRuntime,
        accounts: AccountsProvidersModel?,
        @ViewBuilder content: @escaping (LiveTVLibraryRuntime) -> Content
    ) {
        _runtime = State(initialValue: runtime)
        self.accounts = accounts
        self.content = content
    }

    var body: some View {
        content(runtime)
            .task(id: refreshRequest) {
                guard refreshRequest != nil else { return }
                await runtime.refresh(accounts: accounts)
            }
            .task(id: libraryChangeRevision) {
                guard libraryChangeRevision > 0 else { return }
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
                requestAutomaticRefresh(force: true)
            }
            .task(id: AutomaticRefreshRequest(
                enabled: runtime.automaticChannelsEnabled && scenePhase == .active,
                recovering: runtime.needsAutomaticRecovery
            )) {
                guard runtime.automaticChannelsEnabled, scenePhase == .active else { return }
                requestAutomaticRefresh(force: false)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(runtime.automaticRefreshInterval)) }
                    catch { return }
                    requestAutomaticRefresh(force: false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .identityIndexDidUpdate)) { _ in
                guard runtime.automaticChannelsEnabled else { return }
                libraryChangeRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidApply)) { notification in
                guard notification.object as? String == runtime.profileID else { return }
                if LiveTVPlaybackIdentityHold.isHeld(profileID: runtime.profileID) {
                    pendingPortableChanges = true
                } else {
                    runtime.applyPortableChanges()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPlaybackIdentityDidBecomeIdle)) { notification in
                guard notification.object as? String == runtime.profileID,
                      !LiveTVPlaybackIdentityHold.isHeld(profileID: runtime.profileID) else { return }
                if pendingPortableChanges {
                    pendingPortableChanges = false
                    runtime.applyPortableChanges()
                }
                if pendingAutomaticChanges {
                    pendingAutomaticChanges = false
                    requestAutomaticRefresh(force: true)
                }
            }
    }

    private func requestAutomaticRefresh(force: Bool) {
        guard runtime.automaticChannelsEnabled, scenePhase == .active else { return }
        if LiveTVPlaybackIdentityHold.isHeld(profileID: runtime.profileID) {
            pendingAutomaticChanges = true
        } else {
            runtime.requestAutomaticRefresh(force: force)
        }
    }

    private struct Request: Hashable {
        let authorization: String
        let reload: Int
    }

    private var refreshRequest: Request? {
        #if os(iOS)
        guard scenePhase == .active, ApplicationStorageLifecycle.shared.acceptsCatalogLoads else { return nil }
        #endif
        return Request(authorization: accounts?.liveTVAuthorizationID ?? "", reload: runtime.refreshRequest)
    }

    private struct AutomaticRefreshRequest: Hashable {
        let enabled: Bool
        let recovering: Bool
    }
}
#endif
