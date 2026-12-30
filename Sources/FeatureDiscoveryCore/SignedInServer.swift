import Foundation
import CoreModels

public struct SignedInServer: Equatable, Sendable {
    public let server: MediaServer
    public let userNames: [String]

    public init(server: MediaServer, userNames: [String]) {
        self.server = server
        self.userNames = userNames
    }
}
