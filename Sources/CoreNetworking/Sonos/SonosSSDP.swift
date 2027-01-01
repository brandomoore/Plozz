import Foundation
#if canImport(Darwin)
import Darwin
#endif

enum SonosNetworkPolicy {
    static let upnpPort = 1400

    static func isPrivateOrLinkLocalIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.count <= 3,
                  !(part.count > 1 && part.first == "0"),
                  let value = UInt8(part) else { return false }
            octets.append(value)
        }
        switch (octets[0], octets[1]) {
        case (10, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (169, 254): return true
        default: return false
        }
    }

    static func validatedHost(fromLocation location: String?, expectedIP: String? = nil) -> String? {
        guard let location, let url = URL(string: location),
              url.scheme?.lowercased() == "http",
              let host = url.host,
              (url.port ?? upnpPort) == upnpPort,
              isPrivateOrLinkLocalIPv4(host) else { return nil }
        if let expectedIP, host != expectedIP { return nil }
        return "\(host):\(upnpPort)"
    }
}

enum SonosSSDP {
    static let multicastAddress = "239.255.255.250"
    static let port: UInt16 = 1900
    static let searchTarget = "urn:schemas-upnp-org:device:ZonePlayer:1"

    static let searchMessage =
        "M-SEARCH * HTTP/1.1\r\n" +
        "HOST: \(multicastAddress):\(port)\r\n" +
        "MAN: \"ssdp:discover\"\r\n" +
        "MX: 1\r\n" +
        "ST: \(searchTarget)\r\n\r\n"

    private static let socketQueue = DispatchQueue(label: "com.plozz.sonos.ssdp", qos: .utility)

    static func host(fromResponse response: String, expectedIP: String? = nil) -> String? {
        var location: String?
        var isSonos = false
        for line in response.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch name {
            case "location": location = value
            case "server": isSonos = isSonos || value.localizedCaseInsensitiveContains("sonos")
            case "st": isSonos = isSonos || value.contains("ZonePlayer")
            default: break
            }
        }
        guard isSonos else { return nil }
        return SonosNetworkPolicy.validatedHost(fromLocation: location, expectedIP: expectedIP)
    }

    #if canImport(Darwin)
    private final class SearchHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var fd: Int32 = -1

        var isCancelled: Bool { lock.withLock { cancelled } }

        func register(fd: Int32) -> Bool {
            lock.withLock {
                if cancelled { return false }
                self.fd = fd
                return true
            }
        }

        func cancel() {
            let fdToClose = lock.withLock { () -> Int32 in
                cancelled = true
                let current = fd
                fd = -1
                return current
            }
            if fdToClose >= 0 {
                _ = Darwin.shutdown(fdToClose, SHUT_RDWR)
                _ = Darwin.close(fdToClose)
            }
        }

        func finish() {
            let fdToClose = lock.withLock { () -> Int32 in
                let current = fd
                fd = -1
                return current
            }
            if fdToClose >= 0 {
                _ = Darwin.close(fdToClose)
            }
        }
    }

    static func searchAsync(timeout: TimeInterval) async -> [String] {
        guard !Task.isCancelled else { return [] }
        let handle = SearchHandle()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                socketQueue.async {
                    let result = runBlockingSearch(timeout: timeout, handle: handle)
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    private static func runBlockingSearch(timeout: TimeInterval, handle: SearchHandle) -> [String] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        guard handle.register(fd: fd) else {
            _ = Darwin.close(fd)
            return []
        }
        defer { handle.finish() }

        var slice = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &slice, socklen_t(MemoryLayout<timeval>.size))
        var ttl: UInt8 = 4
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = port.bigEndian
        inet_pton(AF_INET, multicastAddress, &destination.sin_addr)

        let message = Array(searchMessage.utf8)
        func sendSearch() {
            withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(fd, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var found: [String] = []
        var buffer = [UInt8](repeating: 0, count: 2048)
        let deadline = Date().addingTimeInterval(timeout)
        var nextSend = Date()
        var sends = 0
        while Date() < deadline && !handle.isCancelled {
            if sends < 3, Date() >= nextSend {
                sendSearch()
                sends += 1
                nextSend = Date().addingTimeInterval(0.6)
            }
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buffer, buffer.count, 0, $0, &senderLen)
                }
            }
            guard count > 0, !handle.isCancelled else { continue }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var addr = sender.sin_addr
            guard inet_ntop(AF_INET, &addr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let senderIP = String(cString: ipBuf)
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            if let host = host(fromResponse: text, expectedIP: senderIP), !found.contains(host) {
                found.append(host)
            }
        }
        return found
    }
    #else
    static func searchAsync(timeout: TimeInterval) async -> [String] { [] }
    #endif
}
