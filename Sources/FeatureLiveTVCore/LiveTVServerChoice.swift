import Foundation

public struct LiveTVServerChoice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let userName: String
    public let kind: LiveTVSource

    public init(id: String, name: String, userName: String, kind: LiveTVSource) {
        self.id = id
        self.name = name
        self.userName = userName
        self.kind = kind
    }
}
