import Foundation
import SMBClient
import CoreNetworking
import Network

public enum SMBShareEnumerator {
    public enum ListError: Error, CustomStringConvertible {
        case authenticationRequired
        case credentialsRejected
        case unreachable
        case timedOut
        case failed(String)

        public var description: String {  // l10n:content — CustomStringConvertible for logging only; no call site reads .description (all 3 consumers pattern-match the case and supply their own LocalizedStringResource copy instead — see UnifiedAddShareModel/AddShareViewModel/PlozziOSAddSMBShareView)
            switch self {
            case .authenticationRequired: return "authentication required"
            case .credentialsRejected: return "incorrect username or password"
            case .unreachable: return "couldn't connect to the server"
            case .timedOut: return "timed out"
            case .failed(let m): return m
            }
        }
    }

    private static func isTransportError(_ error: Error) -> Bool {
        if error is ErrorResponse { return false }
        if error is NWError { return true }
        if error is ConnectionError { return true }
        if error is POSIXError { return true }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain || ns.domain == NSURLErrorDomain { return true }
        if ns.domain == (kCFErrorDomainCFNetwork as String) { return true }
        return false
    }

    public static func listShares(
        host: String,
        port: Int?,
        username: String,
        password: String,
        timeout: TimeInterval = 12
    ) async throws -> [String] {
        let client = port.map { SMBClient(host: host, port: $0) } ?? SMBClient(host: host)
        let account = username.isEmpty ? nil : username
        let secret = password.isEmpty ? nil : password
        PlozzLog.boot("share-list: connecting \(host)\(port.map { ":\($0)" } ?? "") user=\(account ?? "<guest>")")

        do {
            return try await withTimeout(timeout) {
                do {
                    try await client.login(username: account ?? "guest", password: secret)
                    PlozzLog.boot("share-list: login ok (\(account ?? "guest"))")
                } catch {
                    PlozzLog.boot("share-list: login as \(account ?? "guest") failed: \(error)")
                    if isTransportError(error) {
                        throw ListError.unreachable
                    }
                    if account == nil {
                        do {
                            try await client.login(username: nil, password: nil)
                            PlozzLog.boot("share-list: anonymous login ok")
                        } catch {
                            PlozzLog.boot("share-list: anonymous login failed: \(error)")
                            if isTransportError(error) {
                                throw ListError.unreachable
                            }
                            throw ListError.authenticationRequired
                        }
                    } else {
                        throw ListError.credentialsRejected
                    }
                }

                // Samba can report a successful guest session for an unknown
                // username. Treat that as rejection unless the user explicitly
                // requested guest or anonymous access.
                if account != nil,
                   account?.lowercased() != "guest",
                   account?.lowercased() != "anonymous",
                   client.session.isGuestSession {
                    PlozzLog.boot("share-list: supplied credentials were mapped to guest — treating as rejected")
                    try? await client.logoff()
                    throw ListError.credentialsRejected
                }

                let shares: [Share]
                do {
                    shares = try await client.listShares()
                } catch {
                    PlozzLog.boot("share-list: enumerate failed: \(error)")
                    try? await client.logoff()
                    if isTransportError(error) {
                        throw ListError.unreachable
                    }
                    if account == nil {
                        throw ListError.authenticationRequired
                    }
                    throw ListError.failed("\(error)")
                }
                try? await client.logoff()
                let names = shares
                    .filter { isBrowsableDiskShare($0) }
                    .map(\.name)
                    .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                PlozzLog.boot("share-list: \(shares.count) raw, \(names.count) browsable: \(names.joined(separator: ", "))")
                return names
            }
        } catch let e as ListError {
            throw e
        } catch is TimeoutError {
            PlozzLog.boot("share-list: timed out")
            throw ListError.timedOut
        } catch {
            PlozzLog.boot("share-list: error \(error)")
            if isTransportError(error) { throw ListError.unreachable }
            throw ListError.failed("\(error)")
        }
    }

    private static func isBrowsableDiskShare(_ share: Share) -> Bool {
        let t = share.type
        if t.contains(.ipc) || t.contains(.special) || t.contains(.temporary)
            || t.contains(.printQueue) || t.contains(.device) {
            return false
        }
        if share.name.hasSuffix("$") { return false }
        return true
    }

    struct TimeoutError: Error {}

    private static func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}
