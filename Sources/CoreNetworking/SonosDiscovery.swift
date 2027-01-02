#if os(tvOS)
import CoreModels
import Foundation
import Synchronization

public enum SonosDiscovery {
    private static let timeout: TimeInterval = 5

    @MainActor
    public static func speakers() -> AsyncStream<SonosSpeaker> {
        let addresses = LocalServiceBrowser<String>.browse(type: "_sonos._tcp.", timeout: timeout) { service in
            for data in service.addresses ?? [] where data.count >= MemoryLayout<sockaddr_in>.size {
                let socket = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
                guard socket.sin_family == AF_INET else { continue }
                let address = LocalSubnetScanner.dottedDecimal(UInt32(bigEndian: socket.sin_addr.s_addr))
                if SourceLocalityClassifier.classify(host: address) == .local, !address.hasPrefix("127.") {
                    return address
                }
            }
            return nil
        }
        return speakers(at: addresses)
    }

    static func speakers(at addresses: AsyncStream<String>, http: (any HTTPClient)? = nil) -> AsyncStream<SonosSpeaker> {
        localDiscoveryStream(timeout: timeout) { output in
            let seen = Mutex(Set<String>())
            await probeBonjourCandidates(addresses, limit: 16) { address in
                let reader = try SonosReader(address: address, http: http)
                let speaker = try await reader.speaker(homeTheaterOnly: true)
                if !Task.isCancelled, seen.withLock({ $0.insert(speaker.id).inserted }) {
                    output.yield(speaker)
                }
            }
        }
    }
}
#endif
