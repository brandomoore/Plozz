import Foundation
import CoreModels

public protocol ServerDiscovering: Sendable {
    func discover(timeout: TimeInterval) -> AsyncStream<MediaServer>
}
