#if os(iOS) || os(macOS)
import CoreNetworking
import Foundation
import MediaDownloads
import UserNotifications

@MainActor
package protocol DownloadNotificationClient {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func existingIdentifiers() async -> Set<String>
    func add(_ request: UNNotificationRequest) async throws
}

@MainActor
package struct SystemDownloadNotificationClient: DownloadNotificationClient {
    package nonisolated init() {}

    package func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    package func requestAuthorization() async throws -> Bool {
        #if os(macOS)
        try await UNUserNotificationCenter.current().requestAuthorization(options: .alert)
        #else
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        #endif
    }

    package func existingIdentifiers() async -> Set<String> {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        return Set(pending.map(\.identifier) + delivered.map(\.request.identifier))
    }

    package func add(_ request: UNNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(request)
    }
}

@MainActor
package final class DownloadNotifications {
    private let profileID: String
    private let catalog: String?
    private let registry: DownloadedMediaRegistry
    package let client: any DownloadNotificationClient
    private let preferences: @MainActor () -> DownloadPreferences
    private let isCurrent: @MainActor () -> Bool
    private var delivering = false
    private var needsDrain = false
    private var deliveryWaiters: [CheckedContinuation<Void, Never>] = []
    #if os(iOS)
    private var requestingPermission = false
    #endif
    private var retired = false
    private var active: Bool { !retired && !Task.isCancelled && isCurrent() }

    package init(
        profileID: String,
        registry: DownloadedMediaRegistry,
        client: any DownloadNotificationClient = SystemDownloadNotificationClient(),
        catalog: String? = nil,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        preferences: @escaping @MainActor () -> DownloadPreferences
    ) {
        self.profileID = profileID
        self.catalog = catalog
        self.registry = registry
        self.client = client
        self.isCurrent = isCurrent
        self.preferences = preferences
    }

    package func retire() { retired = true }

    #if os(iOS)
    package func requestPermissionIfNeeded() async {
        guard active, !requestingPermission, preferences().notificationsEnabled else { return }
        requestingPermission = true
        defer { requestingPermission = false }
        guard await client.authorizationStatus() == .notDetermined, active, preferences().notificationsEnabled else { return }
        do {
            _ = try await client.requestAuthorization()
            await deliverPending()
        } catch {
            log(error, operation: "authorization")
        }
    }
    #endif

    package func deliverPending() async {
        guard active else { return }
        if delivering {
            // The permission decision may race an earlier, still-undecided status read.
            needsDrain = true
            await withCheckedContinuation { deliveryWaiters.append($0) }
            return
        }
        delivering = true
        defer {
            delivering = false
            let waiters = deliveryWaiters
            deliveryWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        repeat {
            needsDrain = false
            await drain()
        } while needsDrain && active
    }

    private func drain() async {
        var pending = await registry.pendingNotifications()
        guard !pending.isEmpty, active else { return }
        var existing = await client.existingIdentifiers()
        while !pending.isEmpty {
            var awaitingDecision = false
            for notice in pending {
                guard active else { return }
                do {
                    guard preferences().allows(notice.kind) else {
                        try await registry.acknowledgeNotification(notice.id)
                        continue
                    }
                    let authorization = awaitingDecision ? .notDetermined : await client.authorizationStatus()
                    let current = await registry.notificationIsCurrent(notice)
                    guard active else { return }
                    guard current, preferences().allows(notice.kind) else {
                        try await registry.acknowledgeNotification(notice.id)
                        continue
                    }
                    guard authorization != .notDetermined else {
                        awaitingDecision = true
                        continue
                    }
                    guard Self.permitsDelivery(authorization) else {
                        try await registry.acknowledgeNotification(notice.id)
                        continue
                    }
                    let request = request(for: notice)
                    if !existing.contains(request.identifier) {
                        try await client.add(request)
                        existing.insert(request.identifier)
                    }
                    guard active else { return }
                    try await registry.acknowledgeNotification(notice.id)
                } catch {
                    log(error, operation: "delivery")
                    return
                }
            }
            if awaitingDecision { return }
            pending = await registry.pendingNotifications()
        }
    }

    private static func permitsDelivery(_ status: UNAuthorizationStatus) -> Bool {
        #if os(iOS)
        status == .authorized || status == .provisional || status == .ephemeral
        #else
        status == .authorized
        #endif
    }

    package func request(for notice: DownloadNotification) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        #if os(macOS)
        content.title = String(localized: notice.kind == .failed ? "Download Failed" : "Download Complete")
        #else
        let title: LocalizedStringResource
        let body: LocalizedStringResource
        switch notice.kind {
        case .failed:
            title = "Download Failed"
            body = "\(notice.title ?? "") could not be downloaded."
        case .completed, .batchCompleted:
            title = "Download Complete"
            if let title = notice.title {
                body = "\(title) is available offline."
            } else {
                body = "Downloads are available offline."
            }
        }
        content.title = String(localized: title) // l10n:content — notification API requires resolved text.
        content.body = String(localized: body) // l10n:content — notification API requires resolved text.
        content.sound = .default
        #endif
        if notice.kind != .failed {
            content.userInfo = DownloadNotificationTarget(profileID: profileID, notice: notice, catalog: catalog).userInfo
        }
        return UNNotificationRequest(identifier: "plozz.download.\(notice.id.uuidString)", content: content, trigger: nil)
    }

    private func log(_ error: any Error, operation: String) {
        let failure = error as NSError
        PlozzLog.app.error("Download notification \(operation) failed: \(failure.domain) (\(failure.code))")
    }
}
#endif
