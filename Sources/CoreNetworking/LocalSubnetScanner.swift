import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum LocalSubnetScanner {
    public static let defaultMaxSweepHosts: UInt32 = 256

    /// Supply the IPv4 address and netmask in host byte order, not network byte order.
    public static func hostAddresses(
        address: UInt32,
        netmask: UInt32,
        maxSweepHosts: UInt32 = defaultMaxSweepHosts
    ) -> [String] {
        guard netmask != 0, netmask != 0xFFFF_FFFF else { return [] }
        let network = address & netmask
        let broadcast = network | ~netmask
        let span = broadcast - network // delta from network to broadcast, inclusive of broadcast
        guard span > 1 else { return [] }

        let lower: UInt32
        let upper: UInt32
        if span <= maxSweepHosts {
            lower = network
            upper = broadcast
        } else {
            let net24 = address & 0xFFFF_FF00
            lower = net24
            upper = net24 | 0x0000_00FF
        }

        var results: [String] = []
        results.reserveCapacity(Int(upper - lower - 1))
        var addr = lower + 1
        while addr < upper {
            results.append(dottedDecimal(addr))
            addr += 1
        }
        return results
    }

    static func dottedDecimal(_ addr: UInt32) -> String {
        "\((addr >> 24) & 0xFF).\((addr >> 16) & 0xFF).\((addr >> 8) & 0xFF).\(addr & 0xFF)"
    }

    #if canImport(Darwin)
    public static func localIPv4Interfaces() -> [(address: UInt32, netmask: UInt32)] {
        var result: [(UInt32, UInt32)] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return result }
        defer { freeifaddrs(head) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            defer { ptr = cur.pointee.ifa_next }
            let flags = Int32(cur.pointee.ifa_flags)
            guard let sa = cur.pointee.ifa_addr,
                  sa.pointee.sa_family == sa_family_t(AF_INET),
                  (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  (flags & IFF_POINTOPOINT) == 0,
                  let nm = cur.pointee.ifa_netmask else { continue }

            let address = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let netmask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            result.append((address, netmask))
        }
        return result
    }

    public static func allHostAddresses(maxSweepHosts: UInt32 = defaultMaxSweepHosts) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for iface in localIPv4Interfaces() {
            for host in hostAddresses(address: iface.address, netmask: iface.netmask, maxSweepHosts: maxSweepHosts) where seen.insert(host).inserted {
                ordered.append(host)
            }
        }
        return ordered
    }
    #else
    public static func localIPv4Interfaces() -> [(address: UInt32, netmask: UInt32)] { [] }
    public static func allHostAddresses(maxSweepHosts: UInt32 = defaultMaxSweepHosts) -> [String] { [] }
    #endif
}
