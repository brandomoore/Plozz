import Foundation
import CoreModels
import CoreNetworking
#if canImport(Darwin)
import Darwin

/// A UDP NWConnection to a broadcast address filters out unicast replies from individual servers.
/// An unconnected socket accepts them.
public final class UDPServerDiscovery: ServerDiscovering, @unchecked Sendable {
    private let maxSweepHosts: UInt32

    private let validator: ServerValidator
    private let provider: ProviderKind

    public init(
        provider: ProviderKind = .jellyfin,
        maxSweepHosts: UInt32 = 1024,
        validator: ServerValidator? = nil
    ) {
        self.provider = provider
        self.maxSweepHosts = maxSweepHosts
        self.validator = validator ?? ServerValidator(
            provider: provider,
            http: URLSessionHTTPClient(session: .plozzDiscovery)
        )
    }

    public func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
        let maxSweepHosts = self.maxSweepHosts
        let validator = self.validator
        let provider = self.provider

        return AsyncStream { continuation in
            let cancelled = AtomicFlag()

            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    let stream = Self.announcements(
                        timeout: timeout,
                        maxSweepHosts: maxSweepHosts,
                        provider: provider,
                        cancelled: cancelled
                    )
                    for await announcement in stream {
                        if Task.isCancelled { break }
                        group.addTask {
                            if let server = await Self.resolve(announcement, validator: validator) {
                                continuation.yield(server)
                            }
                        }
                    }
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                cancelled.set()
                task.cancel()
            }
        }
    }

    // MARK: - Candidate resolution

    private static func resolve(
        _ announcement: JellyfinAnnouncement,
        validator: ServerValidator
    ) async -> MediaServer? {
        for url in announcement.candidateURLs {
            if Task.isCancelled { return nil }
            if let server = try? await validator.validate(rawURL: url.absoluteString) {
                PlozzLog.discovery.info("Validated \(server.name) at \(server.baseURL.absoluteString)")
                return server
            }
        }
        if let server = announcement.primaryServer {
            PlozzLog.discovery.info("No candidate validated; surfacing best-effort \(server.name)")
            return server
        }
        return nil
    }

    // MARK: - Announcement stream

    private static func announcements(
        timeout: TimeInterval,
        maxSweepHosts: UInt32,
        provider: ProviderKind,
        cancelled: AtomicFlag
    ) -> AsyncStream<JellyfinAnnouncement> {
        AsyncStream { continuation in
            let queue = DispatchQueue(label: "com.plozz.discovery.socket")
            queue.async {
                Self.run(
                    timeout: timeout,
                    maxSweepHosts: maxSweepHosts,
                    provider: provider,
                    cancelled: cancelled
                ) { announcement in
                    continuation.yield(announcement)
                }
                continuation.finish()
            }
        }
    }

    // MARK: - Socket loop

    private static func run(
        timeout: TimeInterval,
        maxSweepHosts: UInt32,
        provider: ProviderKind,
        cancelled: AtomicFlag,
        yield: (JellyfinAnnouncement) -> Void
    ) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            PlozzLog.discovery.error("Discovery socket() failed (errno \(errno))")
            return
        }
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var local = sockaddr_in()
        local.sin_family = sa_family_t(AF_INET)
        local.sin_addr.s_addr = INADDR_ANY
        local.sin_port = 0
        _ = withUnsafePointer(to: &local) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        let targets = Self.probeTargets(maxSweepHosts: maxSweepHosts)
        let probe = Array(JellyfinDiscoveryParser.probeMessage(for: provider).utf8)
        PlozzLog.discovery.info("Discovery probing \(targets.count) target(s)")

        func sendProbes() {
            for target in targets {
                var dst = sockaddr_in()
                dst.sin_family = sa_family_t(AF_INET)
                dst.sin_port = JellyfinDiscoveryParser.discoveryPort.bigEndian
                dst.sin_addr.s_addr = target
                _ = probe.withUnsafeBytes { raw in
                    withUnsafePointer(to: &dst) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }

        var seen = Set<String>()
        let deadline = Date().addingTimeInterval(timeout)
        var lastProbe = Date()
        sendProbes()

        var buffer = [UInt8](repeating: 0, count: 8192)
        while Date() < deadline && !cancelled.isSet {
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buffer, buffer.count, 0, $0, &fromLen)
                }
            }

            if n > 0 {
                let data = Data(buffer[0..<n])
                let sourceIP = Self.ipString(from: from)
                if let announcement = JellyfinDiscoveryParser.parse(
                    data,
                    sourceIP: sourceIP,
                    provider: provider
                ),
                   seen.insert(announcement.id).inserted {
                    PlozzLog.discovery.info(
                        "Announce \(announcement.name) — \(announcement.candidateURLs.count) candidate(s)"
                    )
                    yield(announcement)
                }
            }

            if Date().timeIntervalSince(lastProbe) > 1 {
                sendProbes()
                lastProbe = Date()
            }
        }
    }

    // MARK: - Targets

    private static func probeTargets(maxSweepHosts: UInt32) -> [in_addr_t] {
        var targets: [in_addr_t] = []
        var seen = Set<in_addr_t>()
        func append(_ addr: in_addr_t) {
            if seen.insert(addr).inserted { targets.append(addr) }
        }

        for iface in LANIPv4Interface.active() {
            let host = UInt32(bigEndian: iface.address)
            let mask = UInt32(bigEndian: iface.netmask)
            guard mask != 0 else { continue }
            let network = host & mask
            let broadcast = network | ~mask
            let hostCount = broadcast - network  // excludes network + broadcast

            if hostCount > 1 && hostCount <= maxSweepHosts {
                var addr = network + 1
                while addr < broadcast {
                    append(in_addr_t(addr).bigEndian)
                    addr += 1
                }
            } else if hostCount > maxSweepHosts {
                let net24 = host & 0xFFFF_FF00
                let bcast24 = net24 | 0x0000_00FF
                var addr = net24 + 1
                while addr < bcast24 {
                    append(in_addr_t(addr).bigEndian)
                    addr += 1
                }
            }
            append(in_addr_t(broadcast).bigEndian)
        }

        append(INADDR_BROADCAST)  // 255.255.255.255 (byte-order agnostic)
        return targets
    }

    private static func ipString(from addr: sockaddr_in) -> String {
        var sin = addr.sin_addr
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &sin, &buffer, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buffer)
    }
}

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

#endif
