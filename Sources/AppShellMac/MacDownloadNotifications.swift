#if os(macOS)
import DownloadRuntime
import Foundation

extension MacSession {
    public static func activateDownloadNotifications() {
        DownloadNotificationBridge.activate()
    }

    public var downloadNotificationID: UUID? {
        downloadNotifications.pending?.id ?? downloadNotifications.presentation?.id
    }

    var downloadPresentationID: UUID? { downloadNotifications.presentation?.id }

    var downloadNotificationContext: DownloadNotificationNavigation.Context? {
        guard let request = downloadNotifications.pending else { return nil }
        let target = request.target
        let source = library?.downloadSources.first { $0.catalog == target.catalog }
        let authorized = viewer?.profileID == profileID && !switchingProfile && !needsUnlock
        let canBrowse = player == nil || (player?.isMusic == true && authorized && profileID == target.profileID)
        return .init(
            requestID: request.id,
            targetExists: selectableProfiles.contains { $0.id == target.profileID && !$0.isKids },
            activeProfileID: profileID,
            canEnterApp: store != nil && !needsSetup && (cloud.service == nil || cloud.restoration.phase == .hidden),
            profileIsAuthorized: authorized,
            profileGateIsPresented: switchingProfile,
            downloadsAreReady: source.map { !$0.available || $0.hasLoadedRecords } ?? true,
            presentationIsAvailable: !switchingProfile && !choosingServer && !importing && !busy &&
                canBrowse && musicPanel == nil && failure == nil
        )
    }

    func advanceDownloadNotification() {
        guard let context = downloadNotificationContext else { return }
        downloadNotifications.advance(context: context, selectProfile: { select(profile: $0) }) { target in
            guard let source = library?.downloadSources.first(where: { $0.catalog == target.catalog }),
                  source.available else { return .unavailable }
            downloadNotificationGeneration = source.generation
            return .resolve(target, records: source.records)
        }
        if downloadNotifications.profileUnavailable {
            failure = "This profile is no longer available."
        } else if downloadNotifications.presentation?.destination == .unavailable {
            downloadNotifications.cancelPending()
            failure = "This download has been removed or replaced."
        }
    }

    private var admittedDownload: MacDownloadRoute? {
        guard let presentation = downloadNotifications.presentation, let generation = downloadNotificationGeneration else {
            return nil
        }
        let route = MacDownloadRoute(target: presentation.target, generation: generation, destination: presentation.destination)
        return route.source(in: self) == nil ? nil : route
    }

    func claimDownloadTab(in root: MacLibrary) -> UUID? {
        guard library === root, !needsSetup, admittedDownload != nil,
              downloadNotifications.claimTabSelection(profileID: profileID) else { return nil }
        return downloadPresentationID
    }

    func claimDownloadRoute(_ id: UUID) -> MacDownloadRoute? {
        guard downloadPresentationID == id, let route = admittedDownload,
              let destination = downloadNotifications.claimDestination(profileID: profileID),
              destination != .library else { return nil }
        return route
    }
}

struct MacDownloadRoute: Hashable {
    let target: DownloadNotificationTarget
    let generation: UUID
    let destination: DownloadNotificationDestination

    @MainActor
    func source(in session: MacSession) -> MacDownloads? {
        guard session.profileID == target.profileID, !session.switchingProfile,
              let source = session.library?.downloadSources.first(where: { $0.catalog == target.catalog }),
              source.generation == generation, source.available,
              DownloadNotificationDestination.resolve(target, records: source.records) == destination else { return nil }
        return source
    }
}
#endif
