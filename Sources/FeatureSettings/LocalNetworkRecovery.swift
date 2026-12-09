#if os(iOS)
import CoreModels
import CoreUI
import Network
import SwiftUI
import UIKit

/// Run only on a visible, failed Plex library load, after the provider's normal failover.
/// A private address identifies a candidate, not the user's permission or current LAN.
enum PlexLocalNetworkCheck {
    enum Result: Sendable { case denied, timedOut, reachable, other }

    static func endpoints(server: MediaServer, failure: AppError?) -> [NWEndpoint] {
        guard failure == .serverUnreachable, server.provider == .plex else { return [] }
        var endpoints: [NWEndpoint] = []
        for url in [server.baseURL] + (server.connectionURLs ?? []) + (server.alternateConnectionURLs ?? []) {
            guard SourceLocalityClassifier.classify(url: url) == .local,
                  let host = url.host(percentEncoded: false)?.lowercased()
                    .trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
                  host != "localhost", host != "::1",
                  let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  let number = UInt16(exactly: url.port ?? (scheme == "https" ? 443 : 80)),
                  number != 0, let port = NWEndpoint.Port(rawValue: number) else { continue }
            // Plex's TLS hostname encodes the LAN address. This is a TCP-only check,
            // not an HTTP request: no DNS rebinding dependency, credentials or payload.
            let ip = SourceLocalityClassifier.leadingIPv4(host)
            guard ip?.first != 127 else { continue }
            let endpoint = NWEndpoint.hostPort(host: .init(ip?.map(String.init).joined(separator: ".") ?? host), port: port)
            if !endpoints.contains(endpoint) { endpoints.append(endpoint) }
        }
        return endpoints
    }

    static func probe(_ endpoint: NWEndpoint) async -> Result {
        let connection = NWConnection(to: endpoint, using: .tcp)
        let (events, result) = AsyncStream<Result>.makeStream(bufferingPolicy: .bufferingOldest(1))
        connection.stateUpdateHandler = { state in
            switch state {
            case .waiting(let error), .failed(let error):
                result.yield(classify(error: error, reason: connection.currentPath?.unsatisfiedReason))
            case .ready: result.yield(.reachable)
            case .cancelled: result.yield(.other)
            default: return
            }
            result.finish()
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(2))
            result.yield(.timedOut)
            result.finish()
        }
        defer {
            deadline.cancel()
            connection.cancel()
        }
        connection.start(queue: .global(qos: .utility))
        for await outcome in events { return outcome }
        return .other
    }

    static func classify(error: NWError, reason: NWPath.UnsatisfiedReason?) -> Result {
        if reason == .localNetworkDenied { return .denied }
        return error == .posix(.ETIMEDOUT) ? .timedOut : .other
    }

    static func guidance(for endpoints: [NWEndpoint], probe: (NWEndpoint) async -> Result) async -> Result {
        var guidance = Result.other
        for endpoint in endpoints {
            guard !Task.isCancelled else { return .other }
            switch await probe(endpoint) {
            case .reachable: return .other
            case .denied: guidance = .denied
            case .timedOut where guidance != .denied: guidance = .timedOut
            default: break
            }
        }
        return guidance
    }
}

extension EnvironmentValues {
    @Entry var plexLocalNetworkProbe: @Sendable (NWEndpoint) async -> PlexLocalNetworkCheck.Result = PlexLocalNetworkCheck.probe
}

package struct PlozziOSPlexNetworkRecovery: View {
    let server: MediaServer
    let failure: AppError
    let retry: () async -> Void
    @Environment(\.plexLocalNetworkProbe) private var probe
    @State private var outcome = PlexLocalNetworkCheck.Result.other
    @State private var revision = 0

    package init(server: MediaServer, failure: AppError, retry: @escaping () async -> Void) {
        self.server = server
        self.failure = failure
        self.retry = retry
    }

    package var body: some View {
        let endpoints = PlexLocalNetworkCheck.endpoints(server: server, failure: failure)
        VStack(alignment: .leading, spacing: 0) {
            if !endpoints.isEmpty, outcome != .other {
                PlozziOSLocalNetworkRecovery(message: outcome == .denied
                    ? "Turn on Local Network in Settings so Plozz can connect to your Plex server over Wi-Fi."
                    : "If you’re on your Plex server’s Wi-Fi, check that Local Network is on in Plozz’s settings.") {
                    outcome = .other
                    Task { await retry(); revision += 1 }
                }
            }
        }
        .task(id: Check(endpoints: endpoints, revision: revision)) {
            outcome = .other
            guard !ProcessInfo.processInfo.isiOSAppOnMac else { return }
            let result = await PlexLocalNetworkCheck.guidance(for: endpoints, probe: probe)
            if !Task.isCancelled { outcome = result }
        }
    }

    private struct Check: Equatable { let endpoints: [NWEndpoint]; let revision: Int }
}

enum LocalNetworkSettingsTrip {
    case idle, opening, away

    mutating func returned(in phase: ScenePhase) -> Bool {
        switch (self, phase) {
        // Settings can take focus without backgrounding Plozz in iPad multitasking.
        case (.opening, .inactive), (.opening, .background): self = .away
        case (.away, .active):
            self = .idle
            return true
        default: break
        }
        return false
    }
}

package struct PlozziOSLocalNetworkRecovery: View {
    let message: LocalizedStringResource
    let retry: (() -> Void)?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var settingsTrip = LocalNetworkSettingsTrip.idle
    @State private var showSettingsPath = false

    package init(message: LocalizedStringResource = "Turn on Local Network in Settings so Plozz can connect to your other device.",
                 retry: (() -> Void)? = nil) {
        self.message = message
        self.retry = retry
    }

    package var body: some View {
        VStack(spacing: 10) {
            Text(message)
            if showSettingsPath {
                Text("Go to Settings → Privacy & Security → Local Network and turn on Plozz.")
            }
            Button("Open Settings") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                settingsTrip = .opening
                openURL(url) { opened in
                    if !opened {
                        settingsTrip = .idle
                        showSettingsPath = true
                    }
                }
            }
            .plozzInlineActionButton()
        }
        .onChange(of: scenePhase) { _, current in
            if settingsTrip.returned(in: current) { retry?() }
        }
    }
}
#endif
