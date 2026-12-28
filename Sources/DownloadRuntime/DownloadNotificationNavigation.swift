#if os(iOS) || os(macOS)
import CoreNetworking
import Foundation
import MediaDownloads
import Observation
import UserNotifications

package struct DownloadNotificationTarget: Hashable, Sendable {
    package let profileID: String
    package let identityKey: String
    package let recordCreatedAt: Date
    package let batchID: String?
    package let catalog: String?

    package init(profileID: String, notice: DownloadNotification, catalog: String? = nil) {
        self.profileID = profileID
        self.catalog = catalog
        identityKey = notice.identityKey
        recordCreatedAt = notice.recordCreatedAt
        batchID = notice.kind == .batchCompleted ? notice.batchID : nil
    }

    package init?(userInfo: [AnyHashable: Any]) {
        guard let payload = userInfo["plozz.download"] as? [String: Any],
              payload["version"] as? Int == 1,
              let profileID = payload["profile"] as? String, !profileID.isEmpty,
              let identityKey = payload["item"] as? String, !identityKey.isEmpty,
              let createdAt = payload["createdAt"] as? Double, createdAt.isFinite,
              payload["batch"] == nil || payload["batch"] is String,
              payload["catalog"] == nil || payload["catalog"] is String else { return nil }
        let batchID = payload["batch"] as? String
        catalog = payload["catalog"] as? String
        guard batchID?.isEmpty != true, catalog?.isEmpty != true else { return nil }
        self.profileID = profileID
        self.identityKey = identityKey
        recordCreatedAt = Date(timeIntervalSinceReferenceDate: createdAt)
        self.batchID = batchID
    }

    package var userInfo: [AnyHashable: Any] {
        var payload: [String: Any] = [
            "version": 1,
            "profile": profileID,
            "item": identityKey,
            // Reference-date seconds preserve the registry's exact Date value.
            "createdAt": recordCreatedAt.timeIntervalSinceReferenceDate,
        ]
        if let batchID { payload["batch"] = batchID }
        if let catalog { payload["catalog"] = catalog }
        return ["plozz.download": payload]
    }
}

package enum DownloadNotificationDestination: Hashable, Sendable {
    case library
    case item(identityKey: String, createdAt: Date)
    case show(id: String, seasonID: String?)
    case unavailable

    package static func resolve(
        _ target: DownloadNotificationTarget,
        records: [DownloadedMediaRecord]
    ) -> Self {
        if let batchID = target.batchID {
            let batch = records.filter { $0.batchID == batchID && $0.status == .completed }
            guard !batch.isEmpty else { return .unavailable }
            let shows = DownloadLibrary.make(from: records).shows.filter { show in
                show.records.contains { $0.batchID == batchID && $0.status == .completed }
            }
            guard shows.count == 1, let show = shows.first else { return .library }
            let seasons = show.seasons.filter { season in
                season.records.contains { $0.batchID == batchID && $0.status == .completed }
            }
            return .show(id: show.id, seasonID: seasons.count == 1 ? seasons.first?.id : nil)
        }
        guard records.contains(where: {
            $0.identityKey == target.identityKey && $0.createdAt == target.recordCreatedAt
                && $0.status == .completed
        }) else { return .unavailable }
        return .item(identityKey: target.identityKey, createdAt: target.recordCreatedAt)
    }
}

@MainActor
@Observable
package final class DownloadNotificationNavigation {
    package struct Request {
        package let id = UUID()
        package let target: DownloadNotificationTarget
    }

    package struct Presentation {
        package let id: UUID
        package let target: DownloadNotificationTarget
        package var profileID: String { target.profileID }
        package let destination: DownloadNotificationDestination
    }

    package struct Context: Equatable {
        package let requestID: UUID?
        package let targetExists: Bool
        package let activeProfileID: String
        package let canEnterApp: Bool
        package let profileIsAuthorized: Bool
        package let profileGateIsPresented: Bool
        package let downloadsAreReady: Bool
        package let presentationIsAvailable: Bool

        package init(requestID: UUID?, targetExists: Bool, activeProfileID: String, canEnterApp: Bool,
                     profileIsAuthorized: Bool, profileGateIsPresented: Bool, downloadsAreReady: Bool,
                     presentationIsAvailable: Bool) {
            self.requestID = requestID
            self.targetExists = targetExists
            self.activeProfileID = activeProfileID
            self.canEnterApp = canEnterApp
            self.profileIsAuthorized = profileIsAuthorized
            self.profileGateIsPresented = profileGateIsPresented
            self.downloadsAreReady = downloadsAreReady
            self.presentationIsAvailable = presentationIsAvailable
        }
    }

    package init() {}
    package static let shared = DownloadNotificationNavigation()
    package private(set) var pending: Request?
    package private(set) var presentation: Presentation?
    package var profileUnavailable = false
    @ObservationIgnored private var activationRequestedFor: UUID?
    @ObservationIgnored private var selectedTabFor: UUID?
    @ObservationIgnored private var openedDestinationFor: UUID?

    package func receive(_ target: DownloadNotificationTarget) {
        presentation = nil
        pending = Request(target: target)
        profileUnavailable = false
    }

    package func cancelPending() {
        pending = nil
        presentation = nil
    }

    package func advance(
        context: Context,
        selectProfile: (String) -> Void,
        resolve: (DownloadNotificationTarget) -> DownloadNotificationDestination
    ) {
        guard let request = pending, context.requestID == request.id,
              context.canEnterApp else { return }
        guard context.presentationIsAvailable else { return }
        guard context.targetExists else {
            PlozzLog.app.info("Download notification target profile no longer exists")
            pending = nil
            profileUnavailable = true
            return
        }
        guard context.activeProfileID == request.target.profileID, context.profileIsAuthorized else {
            guard !context.profileGateIsPresented,
                  activationRequestedFor != request.id else { return }
            activationRequestedFor = request.id
            selectProfile(request.target.profileID)
            return
        }
        guard context.downloadsAreReady else { return }
        let destination = resolve(request.target)
        if destination == .unavailable {
            PlozzLog.app.info("Download notification target no longer matches a completed download")
        }
        presentation = Presentation(id: request.id, target: request.target, destination: destination)
        pending = nil
    }

    package func claimTabSelection(profileID: String) -> Bool {
        guard let presentation, presentation.profileID == profileID,
              selectedTabFor != presentation.id else { return false }
        selectedTabFor = presentation.id
        return true
    }

    package func claimDestination(profileID: String) -> DownloadNotificationDestination? {
        guard let presentation, presentation.profileID == profileID,
              selectedTabFor == presentation.id,
              openedDestinationFor != presentation.id else { return nil }
        openedDestinationFor = presentation.id
        return presentation.destination
    }
}

public enum DownloadNotificationBridge {
    @MainActor
    public static func activate() {
        UNUserNotificationCenter.current().delegate = DownloadNotificationDelegate.shared
    }

    package static func target(
        actionIdentifier: String, requestIdentifier: String, userInfo: [AnyHashable: Any]
    ) -> DownloadNotificationTarget? {
        guard actionIdentifier == UNNotificationDefaultActionIdentifier,
              requestIdentifier.hasPrefix("plozz.download.") else { return nil }
        guard userInfo["plozz.download"] != nil else {
            PlozzLog.app.info("Download notification has no navigation metadata")
            return nil
        }
        guard let target = DownloadNotificationTarget(userInfo: userInfo) else {
            PlozzLog.app.error("Download notification navigation payload is missing or invalid")
            return nil
        }
        #if os(macOS)
        guard target.catalog != nil else { return nil }
        #endif
        return target
    }
}

@MainActor
package final class DownloadNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    package static let shared = DownloadNotificationDelegate()

    package nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let target = DownloadNotificationBridge.target(
            actionIdentifier: response.actionIdentifier,
            requestIdentifier: response.notification.request.identifier,
            userInfo: response.notification.request.content.userInfo
        )
        Self.complete(target: target, completionHandler: completionHandler)
    }

    package nonisolated static func complete(
        target: DownloadNotificationTarget?,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        // The OS may snapshot immediately after completion, including ignored notifications.
        Task { @MainActor in
            if let target { DownloadNotificationNavigation.shared.receive(target) }
            completionHandler()
        }
    }
}
#endif
