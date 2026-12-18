import UserNotifications
@testable import DownloadRuntime

@MainActor
final class DownloadNotificationClientStub: DownloadNotificationClient {
    struct Failure: Error {}
    var authorization: UNAuthorizationStatus
    var existing: Set<String> = []
    var requests: [UNNotificationRequest] = []
    var attemptedIdentifiers: [String] = []
    var permissionRequests = 0
    var failsNextAdd = false
    var beforeAdd: (() async -> Void)?
    var beforeAuthorization: (() async -> Void)?
    var beforeDecision: (() async throws -> Void)?
    var grantsPermission = true

    init(authorization: UNAuthorizationStatus = .authorized) { self.authorization = authorization }
    func authorizationStatus() async -> UNAuthorizationStatus {
        let status = authorization
        await beforeAuthorization?()
        return status
    }
    func requestAuthorization() async throws -> Bool {
        permissionRequests += 1
        try await beforeDecision?()
        authorization = grantsPermission ? .authorized : .denied
        return grantsPermission
    }
    func existingIdentifiers() async -> Set<String> { existing }
    func add(_ request: UNNotificationRequest) async throws {
        attemptedIdentifiers.append(request.identifier)
        await beforeAdd?()
        if failsNextAdd {
            failsNextAdd = false
            throw Failure()
        }
        requests.append(request)
        existing.insert(request.identifier)
    }
}
