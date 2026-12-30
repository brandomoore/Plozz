import CoreModels
import CoreNetworking
import Foundation

/// Only bare-origin probes can race. Opening media streams in parallel can exceed an account's
/// single-stream limit.
actor IPTVPortalPool {
    struct ProbeResult: Sendable {
        let portal: URL
        let rtt: TimeInterval?
        let allowedOutputFormats: [String]?
        let failed: Bool
        let reason: String?

        init(
            portal: URL, rtt: TimeInterval?, allowedOutputFormats: [String]?,
            failed: Bool, reason: String? = nil
        ) {
            self.portal = portal
            self.rtt = rtt
            self.allowedOutputFormats = allowedOutputFormats
            self.failed = failed
            self.reason = reason
        }
    }

    private struct PortalHealth {
        var measuredRTT: TimeInterval?
        var degradedUntil: TimeInterval?
        var lastFailedAt: TimeInterval?
    }

    static let defaultCooldownSeconds: TimeInterval = 60
    static let preferredHysteresisSeconds: TimeInterval = 0.025

    let portals: [URL]
    private let cooldownSeconds: TimeInterval
    private let uptime: @Sendable () -> TimeInterval
    private var health: [URL: PortalHealth] = [:]
    private var preferredPortal: URL?

    init(
        portals: [URL],
        cooldownSeconds: TimeInterval = IPTVPortalPool.defaultCooldownSeconds,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        precondition(!portals.isEmpty)
        self.portals = portals
        self.cooldownSeconds = cooldownSeconds
        self.uptime = uptime
    }

    var hasAlternates: Bool { portals.count > 1 }

    func index(of portal: URL) -> Int? {
        portals.firstIndex(of: portal)
    }

    func activePortal() -> URL {
        orderedPortals().first ?? portals[0]
    }

    func orderedPortals() -> [URL] {
        guard portals.count > 1 else { return portals }
        let now = uptime()
        var measuredHealthy: [(portal: URL, rtt: TimeInterval, order: Int)] = []
        var unmeasuredHealthy: [(portal: URL, order: Int)] = []
        var degraded: [(portal: URL, failedAt: TimeInterval, order: Int)] = []

        for (order, portal) in portals.enumerated() {
            let entry = health[portal]
            if let until = entry?.degradedUntil, until > now {
                degraded.append((portal, entry?.lastFailedAt ?? 0, order))
            } else if let rtt = entry?.measuredRTT {
                measuredHealthy.append((portal, rtt, order))
            } else {
                unmeasuredHealthy.append((portal, order))
            }
        }

        measuredHealthy.sort { lhs, rhs in
            if lhs.rtt != rhs.rtt { return lhs.rtt < rhs.rtt }
            return lhs.order < rhs.order
        }

        var ordered: [URL] = measuredHealthy.map(\.portal) + unmeasuredHealthy.map(\.portal)

        if let preferred = preferredPortal, let prefIndex = ordered.firstIndex(of: preferred), prefIndex > 0 {
            if let prefRTT = health[preferred]?.measuredRTT,
               let bestRTT = measuredHealthy.first?.rtt {
                if prefRTT - bestRTT <= Self.preferredHysteresisSeconds {
                    ordered.remove(at: prefIndex)
                    ordered.insert(preferred, at: 0)
                }
            } else if measuredHealthy.isEmpty {
                ordered.remove(at: prefIndex)
                ordered.insert(preferred, at: 0)
            }
        }

        degraded.sort { lhs, rhs in
            if lhs.failedAt != rhs.failedAt { return lhs.failedAt < rhs.failedAt }
            return lhs.order < rhs.order
        }
        ordered += degraded.map(\.portal)
        return ordered
    }

    func recordSuccess(_ portal: URL, rtt: TimeInterval? = nil, promote: Bool = true) {
        guard portals.contains(portal) else { return }
        var entry = health[portal] ?? PortalHealth()
        entry.degradedUntil = nil
        entry.lastFailedAt = nil
        if let rtt, rtt.isFinite, rtt >= 0 {
            entry.measuredRTT = rtt
        }
        health[portal] = entry
        if promote { preferredPortal = portal }
    }

    func recordFailure(_ portal: URL) {
        guard portals.contains(portal) else { return }
        let now = uptime()
        var entry = health[portal] ?? PortalHealth()
        entry.degradedUntil = now + cooldownSeconds
        entry.lastFailedAt = now
        entry.measuredRTT = nil
        health[portal] = entry
        if preferredPortal == portal { preferredPortal = nil }
    }

    func applyProbeResults(_ results: [ProbeResult]) -> URL? {
        for result in results {
            if result.failed {
                recordFailure(result.portal)
            } else {
                recordSuccess(result.portal, rtt: result.rtt, promote: false)
            }
        }
        let best = orderedPortals().first
        if let best, health[best]?.degradedUntil == nil {
            preferredPortal = best
        }
        return best
    }

    static func rewriting(_ url: URL, from sourcePortal: URL, to targetPortal: URL) -> URL? {
        guard IPTVCredential.sameOrigin(sourcePortal, url),
              let urlParts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let sourceParts = URLComponents(url: sourcePortal, resolvingAgainstBaseURL: false),
              var targetParts = URLComponents(url: targetPortal, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var sourceBase = sourceParts.percentEncodedPath
        while sourceBase.hasSuffix("/") { sourceBase.removeLast() }
        let urlPath = urlParts.percentEncodedPath
        let suffix: String
        if sourceBase.isEmpty {
            suffix = urlPath
        } else if urlPath == sourceBase {
            suffix = ""
        } else if urlPath.hasPrefix(sourceBase + "/") {
            suffix = String(urlPath.dropFirst(sourceBase.count))
        } else {
            return nil
        }
        var targetBase = targetParts.percentEncodedPath
        while targetBase.hasSuffix("/") { targetBase.removeLast() }
        targetParts.percentEncodedPath = targetBase + suffix
        targetParts.percentEncodedQuery = urlParts.percentEncodedQuery
        targetParts.fragment = nil
        return targetParts.url
    }

    static func shouldFailOver(after error: any Error, httpStatus: Int? = nil) -> Bool {
        if error is CancellationError { return false }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return false }

        switch error {
        case IPTVError.authentication, IPTVError.expired, IPTVError.unsupported,
             AppError.unauthorized, AppError.notFound, AppError.conflict,
             AppError.rateLimited, AppError.accessRestricted:
            return false
        case AppError.serverUnreachable:
            return true
        case IPTVError.httpStatus(let status):
            return status == 408 || ((500...599).contains(status) && status != 501 && status != 509)
        default:
            break
        }

        if let httpStatus {
            if [401, 403, 404, 405, 429, 451, 501, 509].contains(httpStatus) { return false }
            if httpStatus == 408 || (500...599).contains(httpStatus) { return true }
        }

        if nsError.domain == NSURLErrorDomain {
            return [
                NSURLErrorTimedOut,
                NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost,
                NSURLErrorNetworkConnectionLost,
                NSURLErrorDNSLookupFailed,
                NSURLErrorCannotLoadFromNetwork,
                NSURLErrorSecureConnectionFailed,
                NSURLErrorServerCertificateHasBadDate,
                NSURLErrorServerCertificateUntrusted,
                NSURLErrorServerCertificateHasUnknownRoot,
                NSURLErrorServerCertificateNotYetValid,
                NSURLErrorCannotParseResponse
            ].contains(nsError.code)
        }
        return false
    }
}
