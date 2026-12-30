import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// SSDP search for Sonos `ZonePlayer`s. Pure helpers plus one blocking socket search.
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

    /// `ip:port` from an SSDP response's `LOCATION` header, or `nil` if it isn't a Sonos reply.
    static func host(fromResponse response: String) -> String? {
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
        guard isSonos, let location, let url = URL(string: location), let host = url.host else { return nil }
        return "\(host):\(url.port ?? 1400)"
    }

    #if canImport(Darwin)
    /// Blocks for roughly `timeout` seconds collecting replies. Run off the main actor.
    static func search(timeout: TimeInterval) -> [String] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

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
        while Date() < deadline {
            if sends < 3, Date() >= nextSend {
                sendSearch()
                sends += 1
                nextSend = Date().addingTimeInterval(0.6)
            }
            let count = recv(fd, &buffer, buffer.count, 0)
            guard count > 0 else { continue }
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            if let host = host(fromResponse: text), !found.contains(host) { found.append(host) }
        }
        return found
    }
    #else
    static func search(timeout: TimeInterval) -> [String] { [] }
    #endif
}
